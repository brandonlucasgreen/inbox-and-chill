import Foundation

/// Buffer's Engagements API: unreplied comments on your posts and mentions of
/// your channels, for one Buffer organization.
///
/// **The API is marked experimental**, and this connector was written against
/// its live schema (read by introspection, 2026-12-20) but not against a live
/// response. The mapping in `BufferAPI` is pure and tested; the failure paths
/// are pinned as hard, because they are the half nobody can watch.
///
/// The decisions, all Brandon's (2026-12-20):
///
/// - **`E` dismisses in Buffer** (`dismissEngagement`), and Buffer's inbox
///   is shared, so the dismissal is your whole team's. That's what makes the
///   two inboxes agree. **⌘Z undismisses** — the one source that declares
///   `.undoesDone`, because Buffer has an exact inverse and most sources
///   don't.
/// - **There is no read state.** The queue is `status: unreplied`, so a
///   reply sent from Buffer, or a teammate's dismissal, clears the row
///   through `.remoteTruth`.
/// - **One organization per source**, chosen in the editor. A key spans
///   every org on the account, with no per-org scoping.
/// - **The last 30 days** (`BufferAPI.window`), not Buffer's 12 months.
/// - **Mentions are high-signal, comments never.**
/// - **Comments fold by post, mentions by channel.**
///
/// **A personal API key, never OAuth, and not by choice.** Buffer's auth
/// guide says app clients "can't request `engagements:read` or
/// `engagements:write`. The Engagement API needs a personal API key."
/// (checked 2026-12-20). Its OAuth redirects must also be HTTPS, even on
/// localhost. Full verdict in PLAN §6.9; recheck there before offering
/// "Sign in with Buffer".
///
/// Rate limits are worth knowing: engagement reads are capped at 100 a
/// minute per organization, and the plan allowance (150 per 15 minutes on
/// Free) is shared with every other app using the key. Two kinds at one
/// page each, plus the post labels and an hourly channel list, every two
/// minutes, is about 25 requests per 15 minutes.
actor BufferConnector: Connector {
    nonisolated let sourceID: String
    nonisolated let sourceKind = "buffer"
    nonisolated let capabilities: ConnectorCapabilities = [
        .markDone, .remoteTruth, .undoesDone,
    ]
    nonisolated let pollInterval: TimeInterval = 120

    private let organizationID: String
    private let types: [BufferAPI.EngagementType]
    private var snapshotComplete = true

    /// Channel names change rarely and are only labels, so they are fetched
    /// once an hour rather than every poll.
    private var channels: [String: BufferAPI.Channel] = [:]
    private var channelsFetchedAt: Date?

    init(
        sourceID: String = "buffer", organizationID: String = "",
        comments: Bool = true, mentions: Bool = true
    ) {
        self.sourceID = sourceID
        self.organizationID = organizationID.trimmingCharacters(in: .whitespaces)
        var types: [BufferAPI.EngagementType] = []
        if comments { types.append(.comment) }
        if mentions { types.append(.mention) }
        self.types = types
    }

    private func token() throws -> String {
        guard let token = Keychain.get("\(sourceID).token")?
            .trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty
        else {
            throw BufferError("Buffer: no API key configured for this source.")
        }
        return token
    }

    // MARK: Fetch

    func fetch() async throws -> [RemoteItem] {
        // Settings first, then the key: a setting is the more specific fix.
        guard !organizationID.isEmpty else {
            throw BufferError(
                "Buffer: no organization chosen. Open this source's settings and pick one.")
        }
        // Throwing rather than returning []: with `.remoteTruth` an empty
        // snapshot archives every row, and "both boxes unticked" is a
        // setting to fix, not a queue you emptied.
        guard !types.isEmpty else {
            throw BufferError(
                "Buffer: Comments and Mentions are both off, so there is nothing to watch. Turn one on in this source's settings.")
        }
        let token = try token()
        let now = Date.now
        await refreshChannelsIfStale(token: token, now: now)
        let postTexts =
            types.contains(.comment) ? await postTexts(token: token, now: now) : [:]

        var items: [RemoteItem] = []
        var complete = true
        for type in types {
            var after: String?
            for page in 0..<BufferAPI.maxPages {
                let data: BufferAPI.InboxData = try await send(
                    query: BufferAPI.inboxQuery,
                    variables: BufferAPI.inboxVariables(
                        organizationID: organizationID, type: type,
                        after: after, now: now),
                    action: "reading your \(type.rawValue)s",
                    token: token)
                let connection = data.engagementInboxByChannelIds
                items += connection.edges.compactMap {
                    BufferAPI.item(
                        from: $0.node, type: type, channels: channels,
                        postTexts: postTexts)
                }
                if !Self.snapshotCompletes(after: connection.pageInfo, on: page) {
                    complete = false
                }
                guard connection.pageInfo.hasNextPage,
                    let cursor = connection.pageInfo.endCursor
                else { break }
                after = cursor
            }
        }
        snapshotComplete = complete
        return items
    }

    func snapshotWasComplete() async -> Bool { snapshotComplete }

    /// Whether a fetched page leaves the snapshot complete, or cuts it.
    ///
    /// The only safe end is Buffer saying there is nothing more **and**
    /// handing back the cursor that proves it. `hasNextPage` alone is
    /// nothing: `endCursor` is optional on the wire, and an experimental
    /// API can promise more while offering no way to ask for it. Treating
    /// that as an ended snapshot would let `.remoteTruth` archive every
    /// engagement past the cut as if the user had handled them in Buffer —
    /// so only `hasNextPage == false` is an end, and running out of allowed
    /// pages with more in reach cuts it too.
    nonisolated static func snapshotCompletes(
        after pageInfo: BufferAPI.PageInfo, on page: Int
    ) -> Bool {
        guard pageInfo.hasNextPage else { return true }
        guard pageInfo.endCursor != nil else { return false }
        return page < BufferAPI.maxPages - 1
    }

    /// Labels only, so a failure costs the fold its channel name and not
    /// the source. The engagement query that follows is the one that
    /// reports a bad key.
    private func refreshChannelsIfStale(token: String, now: Date) async {
        if let fetched = channelsFetchedAt, now.timeIntervalSince(fetched) < 3600 {
            return
        }
        guard let data: BufferAPI.ChannelsData = try? await send(
            query: BufferAPI.channelsQuery,
            variables: ["input": ["organizationId": organizationID]],
            action: "reading your channels", token: token)
        else { return }
        channels = Dictionary(
            data.channels.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        channelsFetchedAt = now
    }

    /// Post text for the comment folds. Best-effort like the channels: this
    /// call also needs `posts:read`, which a key made for engagements alone
    /// may lack, and then the folds read "Post on Buffer (Instagram)".
    private func postTexts(token: String, now: Date) async -> [String: String] {
        var texts: [String: String] = [:]
        var after: String?
        for _ in 0..<BufferAPI.maxPages {
            guard let data: BufferAPI.PostsData = try? await send(
                query: BufferAPI.postsQuery,
                variables: BufferAPI.postsVariables(
                    organizationID: organizationID, after: after, now: now),
                action: "reading your posts", token: token)
            else { break }
            let connection = data.postsWithEngagements
            for edge in connection.edges {
                if let text = edge.node.text { texts[edge.node.id] = text }
            }
            guard connection.pageInfo.hasNextPage,
                let cursor = connection.pageInfo.endCursor
            else { break }
            after = cursor
        }
        return texts
    }

    // MARK: Write-back

    /// `E`: dismiss in Buffer, for the whole team.
    func markDone(externalID: String, payload: Data?) async throws {
        try await mutate("dismissEngagement", externalID: externalID)
    }

    /// ⌘Z after `E`: put it back to unreplied in Buffer, so the next poll
    /// keeps the row rather than archiving it again.
    func unmarkDone(externalID: String, payload: Data?) async throws {
        try await mutate("undismissEngagement", externalID: externalID)
    }

    private func mutate(_ name: String, externalID: String) async throws {
        guard let (type, id) = BufferAPI.parse(externalID: externalID) else {
            throw BufferError("Buffer: \(externalID) isn't an engagement id this source wrote.")
        }
        let verb = name == "dismissEngagement" ? "dismissing" : "restoring"
        let action = "\(verb) a \(type.rawValue)"
        let data: [String: BufferAPI.MutationResult] = try await send(
            query: BufferAPI.mutation(name),
            variables: [
                "input": ["engagementId": id, "engagementType": type.rawValue]
            ],
            action: action, token: try token())
        guard let result = data[name] else {
            throw BufferError("Buffer sent no answer while \(action).")
        }
        if let message = result.message {
            throw BufferError(Self.refusal(name: name, message: message))
        }
    }

    /// A refused dismiss or undismiss. Buffer refuses both for anything
    /// already replied to, which here most often means a teammate got there
    /// first — so the sentence says so rather than only reporting a failure.
    nonisolated static func refusal(name: String, message: String) -> String {
        if name == "dismissEngagement" {
            return "Buffer wouldn't dismiss this: \(message) If someone already replied to it in Buffer, there is nothing left to dismiss."
        }
        return "Buffer wouldn't restore this: \(message) Buffer can't undismiss an item that has since been replied to."
    }

    // MARK: Organizations (the editor's picker)

    /// The orgs the key can see. Also the editor's token check: a bad key
    /// fails here, in front of the user, rather than as a silent empty
    /// source — the `TodoProjectPicker` argument.
    static func organizations(token: String) async throws -> [BufferAPI.Organization] {
        let body = try BufferAPI.body(query: BufferAPI.organizationsQuery)
        let data: BufferAPI.AccountData = try await perform(
            body: body, action: "listing your organizations", token: token)
        return data.account.organizations
    }

    // MARK: Transport

    /// Serialises here, inside the actor, so only `Data` crosses into the
    /// network call — `[String: Any]` is not `Sendable`.
    private func send<T: Decodable & Sendable>(
        query: String, variables: [String: Any], action: String, token: String
    ) async throws -> T {
        let body = try BufferAPI.body(query: query, variables: variables)
        return try await Self.perform(body: body, action: action, token: token)
    }

    nonisolated static func request(token: String, body: Data) -> URLRequest {
        var request = URLRequest(url: BufferAPI.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        return request
    }

    private static func perform<T: Decodable & Sendable>(
        body: Data, action: String, token: String
    ) async throws -> T {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(
                for: request(token: token, body: body))
        } catch {
            throw BufferError(BufferAPI.explain(transport: error, action: action))
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return try BufferAPI.decode(T.self, status: status, data: data, action: action)
    }

    struct BufferError: LocalizedError, CustomStringConvertible {
        var errorDescription: String?
        init(_ message: String) { errorDescription = message }
        var description: String { errorDescription ?? "Buffer connector error" }
    }
}
