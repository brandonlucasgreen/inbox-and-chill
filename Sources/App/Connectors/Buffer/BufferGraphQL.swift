import Foundation

/// The wire shapes and the pure mapping for `BufferConnector` (rule 6).
///
/// **Every field name here was checked against Buffer's live schema**, read
/// by introspection on 2026-12-20. `api.buffer.com` answers `__schema`
/// without credentials, so the decoding types below were written against the
/// real types, not against the docs. That is the one live fact this source
/// had before anyone pointed a key at it. What introspection cannot show is
/// what a real response holds, so the decoding is lenient where the schema
/// allows null.
enum BufferAPI {
    static let endpoint = URL(string: "https://api.buffer.com")!

    /// The queue reaches back this far. Buffer keeps unreplied engagements
    /// for 12 months, which on a busy account is hundreds of rows on the
    /// first poll. 30 days was Brandon's call, 2026-12-20. An item older than
    /// this drops out of the snapshot and archives as if handled in Buffer,
    /// which is the price of the window and the reason it is not 7.
    static let window: TimeInterval = 30 * 24 * 60 * 60

    /// Buffer refuses `first` above 100.
    static let pageSize = 100
    /// 500 unreplied of one kind in 30 days is far past anything a person
    /// triages one row at a time. Past this, the snapshot reports itself
    /// incomplete rather than letting `.remoteTruth` archive the rest.
    static let maxPages = 5

    enum EngagementType: String, Sendable, CaseIterable {
        case comment, mention
    }

    // MARK: Queries

    /// One kind per call: the API takes a single `engagementType`. `status:
    /// unreplied` is the whole queue — Buffer has no read state, so
    /// "unreplied" is the only meaning "needs you" can have here.
    static let inboxQuery = """
        query Inbox($input: EngagementInboxByChannelIdsInput!, $after: String) {
          engagementInboxByChannelIds(first: \(pageSize), after: $after, input: $input) {
            edges {
              node {
                __typename
                id
                channelId
                text
                publicUrl
                publishedAt
                createdAt
                isOwnEngagement
                status
                serviceType
                contentType
                author { name username }
                ... on Comment { postId }
                ... on Mention { mentionType }
              }
            }
            pageInfo { hasNextPage endCursor }
          }
        }
        """

    static let channelsQuery = """
        query Channels($input: ChannelsInput!) {
          channels(input: $input) { id name displayName service }
        }
        """

    /// The posts that have unreplied comments, for the fold labels. One paged
    /// call instead of a `post(id:)` lookup per post — and not an aliased
    /// batch of those, because `post` returns `Post!`, so a single deleted
    /// post would null the whole response.
    static let postsQuery = """
        query Posts($input: PostsWithEngagementsInput!, $after: String) {
          postsWithEngagements(first: \(pageSize), after: $after, input: $input) {
            edges { node { id text } }
            pageInfo { hasNextPage endCursor }
          }
        }
        """

    static let organizationsQuery = """
        query { account { organizations { id name } } }
        """

    /// The two mutations share a shape, and both answer with a union whose
    /// failure arm is a `MutationError` — an HTTP 200 carrying a refusal.
    static func mutation(_ name: String) -> String {
        """
        mutation M($input: \(name.prefix(1).uppercased() + name.dropFirst())Input!) {
          \(name)(input: $input) {
            __typename
            ... on MutationError { message }
          }
        }
        """
    }

    // MARK: Variables

    static func inboxVariables(
        organizationID: String, type: EngagementType, after: String?, now: Date
    ) -> [String: Any] {
        var variables: [String: Any] = [
            "input": [
                "organizationId": organizationID,
                "engagementType": type.rawValue,
                "filters": [
                    "status": "unreplied",
                    "publishedAt": [
                        "from": ISO8601Timestamp.string(
                            from: now.addingTimeInterval(-window))
                    ],
                ],
            ] as [String: Any]
        ]
        if let after { variables["after"] = after }
        return variables
    }

    /// The same shape the inbox takes, because posts are filtered by their
    /// engagements' properties. The date key is `start` here where the inbox
    /// takes `from` — the two inputs declare different filter types, and both
    /// variable sets were coerced against the live schema (graphql-js
    /// `getVariableValues`) before a key existed. This call is best-effort
    /// (`try?` in `postTexts`), so a wrong key would only ever show as folds
    /// reading "Post on <channel>"; if every fold reads that way, check this
    /// key against `PostsWithEngagementsInput` before suspecting scopes.
    static func postsVariables(
        organizationID: String, after: String?, now: Date
    ) -> [String: Any] {
        var variables: [String: Any] = [
            "input": [
                "organizationId": organizationID,
                "engagementType": "comment",
                "filters": [
                    "status": "unreplied",
                    "publishedAt": [
                        "start": ISO8601Timestamp.string(
                            from: now.addingTimeInterval(-window))
                    ],
                ],
            ] as [String: Any]
        ]
        if let after { variables["after"] = after }
        return variables
    }

    static func body(query: String, variables: [String: Any]? = nil) throws -> Data {
        var object: [String: Any] = ["query": query]
        if let variables { object["variables"] = variables }
        return try JSONSerialization.data(withJSONObject: object)
    }

    // MARK: Response shapes

    struct Response<T: Decodable>: Decodable {
        var data: T?
        var errors: [GraphQLError]?
    }

    struct GraphQLError: Decodable, Sendable {
        struct Extensions: Decodable, Sendable {
            var code: String?
            var retryAfterSeconds: Int?
        }
        var message: String
        var extensions: Extensions?
    }

    struct PageInfo: Decodable, Sendable {
        var hasNextPage: Bool
        var endCursor: String?
    }

    struct InboxData: Decodable, Sendable {
        struct Connection: Decodable, Sendable {
            struct Edge: Decodable, Sendable { var node: Engagement }
            var edges: [Edge]
            var pageInfo: PageInfo
        }
        var engagementInboxByChannelIds: Connection
    }

    /// One `Comment` or `Mention`. Every property past `id` defaults, so a
    /// test can build a node from only the fields it is about.
    struct Engagement: Decodable, Sendable {
        struct Author: Decodable, Sendable {
            var name: String?
            var username: String?
        }
        var typename: String = ""
        var id: String
        var channelId: String = ""
        var text: String?
        var publicUrl: String?
        var publishedAt: String?
        var createdAt: String?
        var isOwnEngagement: Bool = false
        /// nil when absent — an unknown status is dropped, never assumed
        /// to be waiting on you (see `item`).
        var status: String?
        var serviceType: String = ""
        var contentType: String?
        var author: Author?
        /// Comment only.
        var postId: String?
        /// Mention only: `post`, `comment` or `story`.
        var mentionType: String?

        enum CodingKeys: String, CodingKey {
            case typename = "__typename"
            case id, channelId, text, publicUrl, publishedAt, createdAt
            case isOwnEngagement, status, serviceType, contentType, author
            case postId, mentionType
        }

        init(
            typename: String, id: String, channelId: String = "",
            text: String? = nil, publicUrl: String? = nil,
            publishedAt: String? = nil, status: String? = nil,
            serviceType: String = "", author: Author? = nil,
            postId: String? = nil, mentionType: String? = nil
        ) {
            self.typename = typename
            self.id = id
            self.channelId = channelId
            self.text = text
            self.publicUrl = publicUrl
            self.publishedAt = publishedAt
            self.status = status
            self.serviceType = serviceType
            self.author = author
            self.postId = postId
            self.mentionType = mentionType
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            typename = try c.decodeIfPresent(String.self, forKey: .typename) ?? ""
            id = try c.decode(String.self, forKey: .id)
            channelId = try c.decodeIfPresent(String.self, forKey: .channelId) ?? ""
            text = try c.decodeIfPresent(String.self, forKey: .text)
            publicUrl = try c.decodeIfPresent(String.self, forKey: .publicUrl)
            publishedAt = try c.decodeIfPresent(String.self, forKey: .publishedAt)
            createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
            isOwnEngagement =
                try c.decodeIfPresent(Bool.self, forKey: .isOwnEngagement) ?? false
            status = try c.decodeIfPresent(String.self, forKey: .status)
            serviceType = try c.decodeIfPresent(String.self, forKey: .serviceType) ?? ""
            contentType = try c.decodeIfPresent(String.self, forKey: .contentType)
            author = try c.decodeIfPresent(Author.self, forKey: .author)
            postId = try c.decodeIfPresent(String.self, forKey: .postId)
            mentionType = try c.decodeIfPresent(String.self, forKey: .mentionType)
        }
    }

    struct Channel: Decodable, Sendable, Equatable {
        var id: String
        var name: String = ""
        var displayName: String?
        var service: String = ""
    }

    struct ChannelsData: Decodable, Sendable {
        var channels: [Channel]
    }

    struct PostsData: Decodable, Sendable {
        struct Connection: Decodable, Sendable {
            struct Edge: Decodable, Sendable {
                struct Node: Decodable, Sendable {
                    var id: String
                    var text: String?
                }
                var node: Node
            }
            var edges: [Edge]
            var pageInfo: PageInfo
        }
        var postsWithEngagements: Connection
    }

    struct Organization: Decodable, Sendable, Equatable, Identifiable {
        var id: String
        var name: String
    }

    struct AccountData: Decodable, Sendable {
        struct Account: Decodable, Sendable {
            var organizations: [Organization]
        }
        var account: Account
    }

    /// A mutation answers `{ "<name>": { "__typename": …, "message"? } }`.
    struct MutationResult: Decodable, Sendable {
        var typename: String
        var message: String?
        enum CodingKeys: String, CodingKey {
            case typename = "__typename"
            case message
        }
    }

    // MARK: External ids

    /// `comment:<id>` / `mention:<id>`. Buffer's own docs warn that "comment
    /// and mention ids look alike", and both mutations need the type — so it
    /// rides in the id rather than being guessed back.
    static func externalID(type: EngagementType, id: String) -> String {
        "\(type.rawValue):\(id)"
    }

    static func parse(externalID: String) -> (type: EngagementType, id: String)? {
        guard let colon = externalID.firstIndex(of: ":"),
            let type = EngagementType(rawValue: String(externalID[..<colon]))
        else { return nil }
        let id = String(externalID[externalID.index(after: colon)...])
        return id.isEmpty ? nil : (type, id)
    }

    // MARK: Mapping

    /// Slack's and Linear's cap, for the same reason: D shows the whole
    /// message, and a cap at the visible line would reveal whitespace.
    static let snippetLimit = 4000

    /// nil for anything that is not waiting on you: the account's own replies
    /// (which always read `unreplied`, per the schema) and anything already
    /// handled. The query filters on status; this is the second gate, because
    /// the filter's behaviour on a mention thread's context items is not
    /// something introspection can show. A node without a `status` decodes
    /// nil and drops too: defaulting absent to `unreplied` would let a shape
    /// change feed already-handled items back into the queue.
    static func item(
        from node: Engagement, type: EngagementType,
        channels: [String: Channel], postTexts: [String: String]
    ) -> RemoteItem? {
        guard !node.isOwnEngagement, node.status == "unreplied" else { return nil }
        let channel = channels[node.channelId]
        let service = serviceName(node.serviceType.nonEmpty ?? channel?.service ?? "")
        let who = handle(node.author)
        let grouping = grouping(
            for: node, type: type, channel: channel, service: service,
            postTexts: postTexts)
        return RemoteItem(
            externalID: externalID(type: type, id: node.id),
            kind: "buffer_\(type.rawValue)",
            title: title(type: type, who: who, service: service,
                mentionType: node.mentionType),
            snippet: snippet(for: node),
            url: node.publicUrl?.nonEmpty,
            actorName: node.author?.name?.nonEmpty ?? node.author?.username?.nonEmpty,
            // `.distantPast`, never `.now`, for the reason Trello gives: a
            // `.now` fallback beats every `doneAt`, so the row would revive
            // on every poll and could never be dismissed.
            occurredAt: (node.publishedAt ?? node.createdAt)
                .flatMap(ISO8601Timestamp.date(from:)) ?? .distantPast,
            // Brandon, 2026-12-20: mentions are high-signal, comments never.
            // A comment under your own post is expected traffic; someone
            // naming you somewhere else is the thing you'd want to know.
            highSignal: type == .mention,
            groupKey: grouping?.key,
            groupLabel: grouping?.label)
    }

    /// "@ada commented on your Instagram post", "@ada mentioned you in a
    /// Threads comment". The text is the snippet, never the title — the one
    /// kind that put its text in the title was the one D could not open.
    static func title(
        type: EngagementType, who: String, service: String, mentionType: String?
    ) -> String {
        switch type {
        case .comment:
            return service.isEmpty
                ? "\(who) commented on your post"
                : "\(who) commented on your \(service) post"
        case .mention:
            let on = service.isEmpty ? "" : " \(service)"
            switch mentionType {
            case "comment": return "\(who) mentioned you in a\(article(on)) comment"
            case "story": return "\(who) mentioned you in a\(article(on)) story"
            default:
                return service.isEmpty
                    ? "\(who) mentioned you" : "\(who) mentioned you on \(service)"
            }
        }
    }

    /// "a Threads comment" but "an Instagram comment".
    private static func article(_ service: String) -> String {
        guard let first = service.trimmingCharacters(in: .whitespaces).first
        else { return "" }
        return ("AEIOU".contains(first) ? "n" : "") + service
    }

    static func handle(_ author: Engagement.Author?) -> String {
        if let username = author?.username?.nonEmpty, username != "unknown" {
            return username.hasPrefix("@") ? username : "@\(username)"
        }
        return author?.name?.nonEmpty ?? "Someone"
    }

    /// The text, or what kind of media it was — a media-only comment has
    /// null text, and an empty body would make D look broken.
    static func snippet(for node: Engagement) -> String? {
        if let text = node.text?.nonEmpty {
            return text.count > snippetLimit
                ? String(text.prefix(snippetLimit)) + "…" : text
        }
        switch node.contentType {
        case "image": return "Sent an image"
        case "video": return "Sent a video"
        case "gif": return "Sent a GIF"
        case "audio": return "Sent an audio message"
        case "carousel": return "Sent a carousel"
        case "document": return "Sent a document"
        default: return nil
        }
    }

    /// Comments fold by **post** — the thing people are replying to — and
    /// mentions by **channel**, since a mention belongs to no post of yours
    /// (Brandon, 2026-12-20). The key is the stable id; the label is the
    /// post's opening words, falling back to the channel when Buffer would
    /// not say (`postsWithEngagements` also needs `posts:read`).
    static func grouping(
        for node: Engagement, type: EngagementType, channel: Channel?,
        service: String, postTexts: [String: String]
    ) -> (key: String, label: String)? {
        switch type {
        case .comment:
            guard let postID = node.postId?.nonEmpty else { return nil }
            let label =
                postTexts[postID].flatMap(postLabel)
                ?? "Post on \(channelLabel(channel, service: service))"
            return ("post:\(postID)", label)
        case .mention:
            guard let channelID = node.channelId.nonEmpty else { return nil }
            return ("channel:\(channelID)",
                "Mentions of \(channelLabel(channel, service: service))")
        }
    }

    /// The first line of a post, cut at a word near 60 characters.
    static func postLabel(_ text: String) -> String? {
        let firstLine =
            text.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard !firstLine.isEmpty else { return nil }
        guard firstLine.count > 60 else { return firstLine }
        let cut = firstLine.prefix(60)
        let atWord = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return atWord.trimmingCharacters(in: .whitespaces) + "…"
    }

    /// "Buffer (Instagram)", or just the network when the channel list
    /// could not be read.
    static func channelLabel(_ channel: Channel?, service: String) -> String {
        guard let channel,
            let name = channel.displayName?.nonEmpty ?? channel.name.nonEmpty
        else { return service.isEmpty ? "your channel" : "your \(service) channel" }
        return service.isEmpty ? name : "\(name) (\(service))"
    }

    /// Buffer's `Service` enum, as people say it.
    static func serviceName(_ raw: String) -> String {
        switch raw {
        case "twitter": return "X"
        case "googlebusiness": return "Google Business"
        case "linkedin": return "LinkedIn"
        case "tiktok": return "TikTok"
        case "youtube": return "YouTube"
        case "whatsapp": return "WhatsApp"
        case "startPage": return "Start Page"
        case "": return ""
        default: return raw.prefix(1).uppercased() + raw.dropFirst()
        }
    }

    // MARK: Failures (rule 5)

    /// One sentence per way a call can fail. Buffer reports most failures
    /// as HTTP 200 with an `errors` array, so the code in `extensions` is
    /// read first and the status second.
    ///
    /// Two were verified live with no account (2026-12-20): a missing key
    /// answers **401** `UNAUTHENTICATED` "An authentication JWT or Access
    /// Token is required"; a wrong one **401** `UNAUTHENTICATED` "Access
    /// token is not valid". The rest are from the docs' error guide.
    static func explain(
        status: Int, errors: [GraphQLError], action: String
    ) -> String {
        let first = errors.first
        let said = first.map { " Buffer said: \($0.message)" } ?? ""
        switch first?.extensions?.code {
        case "UNAUTHENTICATED", "UNAUTHORIZED":
            return "Buffer rejected the API key while \(action). It may be mistyped or revoked — create a new one under Settings → API in Buffer."
        case "FORBIDDEN":
            return "Buffer refused this key while \(action). A key keeps the scopes it was created with, so a key made before the Engagements API can't read comments: create a new one with the engagements scopes.\(said)"
        case "RATE_LIMIT_EXCEEDED":
            let wait = first?.extensions?.retryAfterSeconds.map { " for \($0)s" } ?? ""
            return "Buffer is rate-limiting this key\(wait). It shares one allowance with every other app using your key; it will try again on the next poll."
        case "NOT_FOUND":
            return "Buffer couldn't find what this source asked for while \(action) — the organization may have been removed from your account. Pick it again in the source's settings.\(said)"
        default:
            break
        }
        switch status {
        case 401:
            return "Buffer rejected the API key while \(action). Create a new one under Settings → API in Buffer."
        case 429:
            return "Buffer is rate-limiting this key (429). It will try again on the next poll."
        case 500...599:
            return "Buffer returned a server error (\(status)) while \(action). Nothing is wrong with your setup; it will retry."
        case 200:
            return "Buffer couldn't complete the request while \(action).\(said.isEmpty ? " It sent no explanation." : said)"
        default:
            return "Buffer returned an unexpected status (\(status)) while \(action).\(said)"
        }
    }

    /// The payload, or the sentence that explains why there isn't one.
    ///
    /// A body that is valid JSON with no errors but doesn't decode is its
    /// own case, named as such: the API is experimental, and "Buffer sent
    /// no explanation" would hide the one failure that is this app's to fix.
    static func decode<T: Decodable>(
        _ type: T.Type, status: Int, data: Data, action: String
    ) throws -> T {
        let decoded: Response<T>
        do {
            decoded = try JSONDecoder().decode(Response<T>.self, from: data)
        } catch {
            // Errors still decode on their own when the payload doesn't.
            let errors = (try? JSONDecoder().decode(
                Response<Empty>.self, from: data))?.errors ?? []
            if status == 200, errors.isEmpty {
                throw BufferConnector.BufferError(
                    "Buffer's answer while \(action) wasn't in the shape this app expects. The Engagements API is experimental and may have changed; please report it.")
            }
            throw BufferConnector.BufferError(
                explain(status: status, errors: errors, action: action))
        }
        if status == 200, decoded.errors?.isEmpty ?? true, let payload = decoded.data {
            return payload
        }
        throw BufferConnector.BufferError(
            explain(status: status, errors: decoded.errors ?? [], action: action))
    }

    struct Empty: Decodable {}

    /// Built from `localizedDescription`, never `String(describing:)`, which
    /// would append the request URL — Trello's lesson, applied up front.
    static func explain(transport error: any Error, action: String) -> String {
        "Buffer couldn't be reached while \(action): \(error.localizedDescription) It will try again on the next poll."
    }
}

extension String {
    fileprivate var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
