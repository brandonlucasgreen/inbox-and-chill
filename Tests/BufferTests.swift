import AppKit
import Foundation
import SwiftData
import Testing

@testable import InboxAndChill

/// Buffer's Engagements API as a queue.
///
/// **No live response yet** (2026-12-20). Two things make these tests worth
/// more than a read-through: every query the connector sends was validated
/// against Buffer's live schema (introspected from `api.buffer.com`, which
/// answers `__schema` without credentials), and the 401 bodies below are the
/// ones that endpoint actually returned to a missing and a junk key that day.
@Suite("Buffer engagements")
struct BufferTests {
    private func node(_ raw: String) throws -> BufferAPI.Engagement {
        try JSONDecoder().decode(BufferAPI.Engagement.self, from: Data(raw.utf8))
    }

    private let channels: [String: BufferAPI.Channel] = [
        "ch1": .init(id: "ch1", name: "buffer", displayName: "Buffer", service: "instagram"),
        "ch2": .init(id: "ch2", name: "buffer", displayName: nil, service: "threads"),
    ]

    /// A third-party comment, with the field names and nesting the schema's
    /// `Comment` type declares.
    private let comment = #"""
        {
          "__typename": "Comment",
          "id": "c-123",
          "channelId": "ch1",
          "text": "Is this available in Spain yet?",
          "publicUrl": "https://instagram.com/p/xyz/c/123",
          "publishedAt": "2026-12-19T10:00:00.000Z",
          "createdAt": "2026-12-19T10:01:00.000Z",
          "isOwnEngagement": false,
          "status": "unreplied",
          "serviceType": "instagram",
          "contentType": "text",
          "author": { "name": "Ada Lovelace", "username": "ada" },
          "postId": "p-9"
        }
        """#

    private let mention = #"""
        {
          "__typename": "Mention",
          "id": "m-7",
          "channelId": "ch2",
          "text": "@buffer saved my week",
          "publicUrl": "https://threads.net/@grace/post/1",
          "publishedAt": "2026-12-18T08:00:00Z",
          "isOwnEngagement": false,
          "status": "unreplied",
          "serviceType": "threads",
          "contentType": "text",
          "author": { "name": "Grace Hopper", "username": "grace" },
          "mentionType": "post"
        }
        """#

    // MARK: Mapping

    @Test("A comment becomes a low-signal row folded under its post")
    func mapsAComment() throws {
        let item = try #require(
            BufferAPI.item(
                from: try node(comment), type: .comment, channels: channels,
                postTexts: ["p-9": "Our spring launch is here\nMore below"]))
        #expect(item.externalID == "comment:c-123")
        #expect(item.kind == "buffer_comment")
        #expect(item.title == "@ada commented on your Instagram post")
        #expect(item.snippet == "Is this available in Spain yet?")
        #expect(item.url == "https://instagram.com/p/xyz/c/123")
        #expect(item.actorName == "Ada Lovelace")
        #expect(item.occurredAt == ISO8601Timestamp.date(from: "2026-12-19T10:00:00.000Z"))
        #expect(!item.highSignal)
        #expect(item.groupKey == "post:p-9")
        #expect(item.groupLabel == "Our spring launch is here")
    }

    @Test("A mention is high-signal and folds by channel")
    func mapsAMention() throws {
        let item = try #require(
            BufferAPI.item(
                from: try node(mention), type: .mention, channels: channels,
                postTexts: [:]))
        #expect(item.externalID == "mention:m-7")
        #expect(item.kind == "buffer_mention")
        #expect(item.title == "@grace mentioned you on Threads")
        #expect(item.highSignal)
        #expect(item.groupKey == "channel:ch2")
        // No displayName: the handle stands in.
        #expect(item.groupLabel == "Mentions of buffer (Threads)")
    }

    @Test("Own replies and anything already handled stay out of the queue")
    func filtersWhatIsNotWaiting() throws {
        var own = try node(comment)
        own.isOwnEngagement = true
        #expect(BufferAPI.item(from: own, type: .comment, channels: [:], postTexts: [:]) == nil)
        for status in ["replied", "replying", "dismissed"] {
            var handled = try node(comment)
            handled.status = status
            #expect(
                BufferAPI.item(from: handled, type: .comment, channels: [:], postTexts: [:]) == nil,
                "\(status)")
        }
    }

    @Test("A missing status stays out of the queue too, not just a named one")
    func missingStatusIsDropped() throws {
        let bare = #"""
            {"__typename":"Comment","id":"c-9","channelId":"ch1","postId":"p-1"}
            """#
        let decoded = try node(bare)
        #expect(decoded.status == nil)
        #expect(BufferAPI.item(from: decoded, type: .comment, channels: [:], postTexts: [:]) == nil)
    }

    @Test("Mention titles name where the mention was, with the right article")
    func mentionTitles() {
        #expect(
            BufferAPI.title(type: .mention, who: "@a", service: "Instagram", mentionType: "story")
                == "@a mentioned you in an Instagram story")
        #expect(
            BufferAPI.title(type: .mention, who: "@a", service: "Threads", mentionType: "comment")
                == "@a mentioned you in a Threads comment")
        #expect(
            BufferAPI.title(type: .mention, who: "@a", service: "", mentionType: "post")
                == "@a mentioned you")
        #expect(BufferAPI.serviceName("twitter") == "X")
        #expect(BufferAPI.serviceName("googlebusiness") == "Google Business")
        #expect(BufferAPI.serviceName("bluesky") == "Bluesky")
    }

    @Test("A media-only engagement still has a body for D, and a long one is capped")
    func snippets() {
        var media = BufferAPI.Engagement(typename: "Comment", id: "x")
        media.contentType = "image"
        #expect(BufferAPI.snippet(for: media) == "Sent an image")
        media.text = "   "
        #expect(BufferAPI.snippet(for: media) == "Sent an image")

        let long = BufferAPI.Engagement(
            typename: "Comment", id: "x",
            text: String(repeating: "a", count: BufferAPI.snippetLimit + 50))
        #expect(BufferAPI.snippet(for: long)?.count == BufferAPI.snippetLimit + 1)
    }

    @Test("A missing URL, author or timestamp degrades the row, not the poll")
    func degradesGracefully() throws {
        let bare = BufferAPI.Engagement(
            typename: "Comment", id: "x", publicUrl: "", status: "unreplied",
            postId: "p-gone")
        let item = try #require(
            BufferAPI.item(from: bare, type: .comment, channels: [:], postTexts: [:]))
        #expect(item.url == nil)
        #expect(item.title == "Someone commented on your post")
        // `.distantPast`, never `.now`, or a dismissed row revives every poll.
        #expect(item.occurredAt == .distantPast)
        #expect(item.groupLabel == "Post on your channel")

        // `username` falls back to "unknown" on Buffer's side.
        #expect(BufferAPI.handle(.init(name: "Deleted User", username: "unknown")) == "Deleted User")
        #expect(BufferAPI.handle(.init(name: nil, username: "@already")) == "@already")
    }

    @Test("Post labels are the first line, cut at a word")
    func postLabels() throws {
        #expect(BufferAPI.postLabel("Short one") == "Short one")
        #expect(BufferAPI.postLabel("\n\n") == nil)
        let long = try #require(
            BufferAPI.postLabel(
                "We rebuilt the whole composer from scratch and here is everything that changed for you"))
        #expect(long.hasSuffix("…"))
        #expect(long.count <= 61)
        #expect(!long.dropLast().hasSuffix(" "))
    }

    // MARK: Ids

    @Test("The engagement type rides in the external id, because the ids look alike")
    func externalIDs() {
        let id = BufferAPI.externalID(type: .mention, id: "abc:def")
        #expect(id == "mention:abc:def")
        let parsed = BufferAPI.parse(externalID: id)
        #expect(parsed?.type == .mention)
        #expect(parsed?.id == "abc:def")
        #expect(BufferAPI.parse(externalID: "abc") == nil)
        #expect(BufferAPI.parse(externalID: "story:abc") == nil)
        #expect(BufferAPI.parse(externalID: "comment:") == nil)
    }

    // MARK: Requests

    @Test("The inbox asks for unreplied items from the last 30 days only")
    func inboxVariables() throws {
        let now = try #require(ISO8601Timestamp.date(from: "2026-12-20T12:00:00.000Z"))
        let variables = BufferAPI.inboxVariables(
            organizationID: "org", type: .comment, after: "cursor", now: now)
        let input = try #require(variables["input"] as? [String: Any])
        #expect(input["organizationId"] as? String == "org")
        #expect(input["engagementType"] as? String == "comment")
        let filters = try #require(input["filters"] as? [String: Any])
        #expect(filters["status"] as? String == "unreplied")
        let range = try #require(filters["publishedAt"] as? [String: Any])
        #expect(range["from"] as? String == "2026-11-20T12:00:00.000Z")
        #expect(variables["after"] as? String == "cursor")
        // No cursor on the first page, rather than an explicit null.
        #expect(
            BufferAPI.inboxVariables(organizationID: "o", type: .mention, after: nil, now: now)["after"]
                == nil)
    }

    @Test("The posts query mirrors the inbox's shape for the fold labels")
    func postsVariables() throws {
        let now = try #require(ISO8601Timestamp.date(from: "2026-12-20T12:00:00.000Z"))
        let variables = BufferAPI.postsVariables(
            organizationID: "org", after: "cursor", now: now)
        let input = try #require(variables["input"] as? [String: Any])
        #expect(input["organizationId"] as? String == "org")
        #expect(input["engagementType"] as? String == "comment")
        let filters = try #require(input["filters"] as? [String: Any])
        #expect(filters["status"] as? String == "unreplied")
        let range = try #require(filters["publishedAt"] as? [String: Any])
        // `start`, not the inbox's `from` — see the comment on `postsVariables`.
        #expect(range["start"] as? String == "2026-11-20T12:00:00.000Z")
        #expect(variables["after"] as? String == "cursor")
        // No cursor on the first page, rather than an explicit null.
        #expect(
            BufferAPI.postsVariables(organizationID: "o", after: nil, now: now)["after"]
                == nil)
    }

    @Test("The key goes in a Bearer header and never in the URL")
    func requestShape() {
        let request = BufferConnector.request(token: "secret-key", body: Data("{}".utf8))
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret-key")
        #expect(request.url?.absoluteString.contains("secret") == false)
    }

    // MARK: Failures (rule 5)

    @Test("A missing and a wrong key both name the fix, from the bodies Buffer sent")
    func rejectedKeys() throws {
        // Verbatim from api.buffer.com, 2026-12-20, HTTP 401.
        let missing = #"{"errors":[{"message":"An authentication JWT or Access Token is required","extensions":{"code":"UNAUTHENTICATED"}}]}"#
        let junk = #"{"errors":[{"message":"Access token is not valid","extensions":{"code":"UNAUTHENTICATED"}}]}"#
        for body in [missing, junk] {
            let error = #expect(throws: BufferConnector.BufferError.self) {
                _ = try BufferAPI.decode(
                    BufferAPI.AccountData.self, status: 401, data: Data(body.utf8),
                    action: "listing your organizations")
            }
            let text = error?.errorDescription ?? ""
            #expect(text.contains("rejected the API key"))
            #expect(text.contains("Settings → API"))
        }
    }

    @Test("A key without the engagement scopes says to make a new one")
    func forbidden() {
        let text = BufferAPI.explain(
            status: 200,
            errors: [.init(message: "Missing scope", extensions: .init(code: "FORBIDDEN"))],
            action: "reading your comments")
        #expect(text.contains("engagements scopes"))
        #expect(text.contains("Missing scope"))
    }

    @Test("Rate limiting arrives as HTTP 200, and says how long")
    func rateLimited() {
        let text = BufferAPI.explain(
            status: 200,
            errors: [.init(
                message: "Too many", extensions: .init(code: "RATE_LIMIT_EXCEEDED", retryAfterSeconds: 42))],
            action: "reading your comments")
        #expect(text.contains("42s"))
        #expect(text.contains("next poll"))
    }

    @Test("A payload in an unexpected shape is named as such, not as silence")
    func unexpectedShape() {
        let error = #expect(throws: BufferConnector.BufferError.self) {
            _ = try BufferAPI.decode(
                BufferAPI.InboxData.self, status: 200,
                data: Data(#"{"data":{"engagementInboxByChannelIds":{"nodes":[]}}}"#.utf8),
                action: "reading your comments")
        }
        #expect(error?.errorDescription?.contains("experimental") == true)
    }

    @Test("A well-formed page decodes")
    func decodesAPage() throws {
        let page = #"""
            {"data":{"engagementInboxByChannelIds":{
              "edges":[{"node":\#(comment)}],
              "pageInfo":{"hasNextPage":true,"endCursor":"abc"}}}}
            """#
        let data = try BufferAPI.decode(
            BufferAPI.InboxData.self, status: 200, data: Data(page.utf8),
            action: "reading your comments")
        #expect(data.engagementInboxByChannelIds.edges.count == 1)
        #expect(data.engagementInboxByChannelIds.pageInfo.endCursor == "abc")
    }

    // MARK: Pagination

    /// The `.remoteTruth` invariant: a snapshot may claim complete only when
    /// Buffer said the page ended **and** handed back the cursor that proves
    /// it. `endCursor` is optional on the wire, so `hasNextPage` with nothing
    /// to follow is a truncated page — calling it an end would archive every
    /// row past the cut as if handled in Buffer.
    @Test("A page that promises more but offers no cursor cuts the snapshot")
    func paginationCompleteness() {
        func page(_ hasNext: Bool, _ cursor: String?) -> BufferAPI.PageInfo {
            .init(hasNextPage: hasNext, endCursor: cursor)
        }
        // A real end is complete, cursor present or not.
        #expect(BufferConnector.snapshotCompletes(after: page(false, "c"), on: 0))
        #expect(BufferConnector.snapshotCompletes(after: page(false, nil), on: 0))
        // More pages in reach and a cursor to follow them with.
        #expect(BufferConnector.snapshotCompletes(after: page(true, "c"), on: 0))
        // The page allowance ran out while Buffer says there are more.
        #expect(
            !BufferConnector.snapshotCompletes(
                after: page(true, "c"), on: BufferAPI.maxPages - 1))
        // "More" with no cursor to ask for it: truncated, never an end.
        #expect(!BufferConnector.snapshotCompletes(after: page(true, nil), on: 0))
    }

    @Test("A transport failure never carries the request URL")
    func transportError() {
        let leaky = URLError(
            .notConnectedToInternet,
            userInfo: [NSURLErrorFailingURLStringErrorKey: "https://api.buffer.com/?token=leak"])
        let text = BufferAPI.explain(transport: leaky, action: "reading your comments")
        #expect(!text.contains("leak"))
        #expect(!text.contains("api.buffer.com"))
    }

    @Test("A refused dismiss explains the usual cause: someone already replied")
    func refusals() {
        #expect(
            BufferConnector.refusal(name: "dismissEngagement", message: "Cannot dismiss.")
                .contains("already replied"))
        #expect(
            BufferConnector.refusal(name: "undismissEngagement", message: "Cannot undismiss.")
                .contains("since been replied"))
    }

    // MARK: Registration

    @Test("Buffer is registered, folds by default, and undoes a dismissal remotely")
    func catalogEntry() throws {
        let buffer = try #require(ConnectorCatalog.descriptor(for: "buffer"))
        #expect(buffer.fields.contains { $0.key == "token" && $0.isSecret })
        #expect(buffer.fields.contains { $0.key == "organization" && !$0.isSecret })
        #expect(buffer.fields.contains { $0.key == "comments" && $0.isToggle && $0.defaultOn })
        #expect(buffer.fields.contains { $0.key == "mentions" && $0.isToggle && $0.defaultOn })
        #expect(buffer.setupURL.contains("buffer.com"))
        #expect(buffer.grouping?.defaultOn == true)

        let connector = BufferConnector(sourceID: "b", organizationID: "o")
        #expect(connector.capabilities.contains(.markDone))
        #expect(connector.capabilities.contains(.remoteTruth))
        #expect(connector.capabilities.contains(.undoesDone))
        #expect(!connector.capabilities.contains(.completesTask))
    }

    @Test("Both kinds unticked is an error, not an empty queue that archives everything")
    func nothingToWatch() async throws {
        // Checked before the key is read, so no Keychain item is needed.
        let connector = BufferConnector(
            sourceID: "b", organizationID: "o", comments: false, mentions: false)
        let error = await #expect(throws: BufferConnector.BufferError.self) {
            _ = try await connector.fetch()
        }
        #expect(error?.errorDescription?.contains("both off") == true)
    }
}

/// ⌘Z after `E` reverses the dismissal remotely — only for a source that
/// declares `.undoesDone`, and only for a row the user dismissed.
/// A source icon is an SF Symbol name or a custom symbol in the asset
/// catalog, and a name that is neither draws *nothing* — no warning, no
/// placeholder. Buffer's mark was the first custom one.
@Suite("Source icons resolve")
struct SourceSymbolTests {
    @Test func everyKindsIconResolves() {
        for kind in ConnectorCatalog.all {
            let name = kind.systemImage
            let image: NSImage? =
                SourceSymbol.custom.contains(name)
                ? NSImage(symbolName: name, bundle: .main, variableValue: 0)
                : NSImage(systemSymbolName: name, accessibilityDescription: nil)
            #expect(image != nil, "\(kind.id)'s icon \"\(name)\" does not resolve")
        }
    }

    /// Merged before Buffer's API is public (2026-12-21). Delete this test
    /// in the commit that drops `isExperimental` from the Buffer descriptor.
    @Test func bufferIsHiddenUntilItsAPIIsPublic() {
        let hidden = ConnectorCatalog.offered(showExperimental: false).map(\.id)
        let shown = ConnectorCatalog.offered(showExperimental: true).map(\.id)
        #expect(!hidden.contains("buffer"))
        #expect(shown.contains("buffer"))
        #expect(!FirstRun.sourceRoster(
            from: ConnectorCatalog.offered(showExperimental: false)).contains("Buffer"))
        // Hiding must not orphan a source someone already added.
        #expect(ConnectorCatalog.descriptor(for: "buffer") != nil)
        // Buffer is the only experimental kind; everything else is offered.
        #expect(Set(ConnectorCatalog.all.map(\.id)).subtracting(hidden) == ["buffer"])
    }

    @Test func bufferUsesItsOwnMark() {
        #expect(ConnectorCatalog.descriptor(for: "buffer")?.systemImage == "buffer")
        #expect(SourceSymbol.custom.contains("buffer"))
    }
}

@Suite("Undo writes through for .undoesDone")
@MainActor
struct UndoesDoneTests {
    actor Recorder: Connector {
        nonisolated let sourceID: String
        nonisolated let sourceKind = "test"
        nonisolated let capabilities: ConnectorCapabilities
        private(set) var undone: [String] = []
        /// When on, `E`'s write-through fails — the way Buffer refuses a
        /// dismissal a teammate got to first, or the network dropped.
        private var dismissFails = false

        init(
            sourceID: String, capabilities: ConnectorCapabilities,
            dismissFails: Bool = false
        ) {
            self.sourceID = sourceID
            self.capabilities = capabilities
            self.dismissFails = dismissFails
        }
        func fetch() async throws -> [RemoteItem] { [] }
        // Parks rather than returning, so the engine never restarts it.
        func run(emit: @escaping @Sendable (ConnectorEvent) -> Void) async {
            try? await Task.sleep(for: .seconds(3600))
        }
        func markDone(externalID: String, payload: Data?) async throws {
            events.append("dismiss-start")
            if isHolding {
                await withCheckedContinuation { gate = $0 }
            }
            events.append("dismiss-end")
            if dismissFails { throw DismissRefused() }
        }
        func unmarkDone(externalID: String, payload: Data?) async throws {
            events.append("undo")
            undone.append(externalID)
        }
        func failDismissals(_ on: Bool) { dismissFails = on }

        /// Order of write-throughs as the source saw them.
        private(set) var events: [String] = []
        /// When on, a dismissal parks mid-request until `release` — the
        /// window in which ⌘Z can arrive while `dismissEngagement` is
        /// still on the wire.
        private var isHolding = false
        private var gate: CheckedContinuation<Void, Never>?
        func hold() { isHolding = true }
        var isParked: Bool { gate != nil }
        func release() {
            isHolding = false
            gate?.resume()
            gate = nil
        }
    }

    private struct DismissRefused: Error {}

    private func setUp(
        capabilities: ConnectorCapabilities,
        dismissFails: Bool = false
    ) async throws -> (SyncEngine, Store, Recorder) {
        let container = try ModelContainer(
            for: Item.self, SourceConfig.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let store = Store(modelContainer: container)
        let engine = SyncEngine(store: store, onChange: { _ in })
        let recorder = Recorder(
            sourceID: "s", capabilities: capabilities, dismissFails: dismissFails)
        await engine.register(recorder)
        _ = try await store.reconcile(
            snapshot: [RemoteItem(externalID: "e1", kind: "k", title: "T", occurredAt: .now)],
            sourceID: "s", sourceKind: "test", remoteTruth: false)
        return (engine, store, recorder)
    }

    @Test func undoAfterDismissCallsUnmarkDone() async throws {
        let (engine, _, recorder) = try await setUp(capabilities: [.push, .markDone, .undoesDone])
        await engine.markDone(uid: "test:e1", sourceID: "s", externalID: "e1", payload: nil)
        await engine.undoDone(uid: "test:e1", sourceID: "s", externalID: "e1")
        #expect(await recorder.undone == ["e1"])

        // The batch path (topics, multi-select) too.
        await engine.markDone(uid: "test:e1", sourceID: "s", externalID: "e1", payload: nil)
        await engine.undoDone(batch: [.init(uid: "test:e1", sourceID: "s", externalID: "e1")])
        #expect(await recorder.undone == ["e1", "e1"])
        await engine.unregisterAll()
    }

    @Test func sourcesWithoutTheCapabilityAreLeftAlone() async throws {
        let (engine, _, recorder) = try await setUp(capabilities: [.push, .markDone])
        await engine.markDone(uid: "test:e1", sourceID: "s", externalID: "e1", payload: nil)
        await engine.undoDone(uid: "test:e1", sourceID: "s", externalID: "e1")
        await engine.undoDone(batch: [.init(uid: "test:e1", sourceID: "s", externalID: "e1")])
        #expect(await recorder.undone.isEmpty)
        await engine.unregisterAll()
    }

    /// A dismissal whose write-through failed was never dismissed remotely, so
    /// ⌘Z has nothing to undo — sending `unmarkDone` anyway earns Buffer's
    /// "has since been replied to" refusal for an action that never happened.
    @Test func undoAfterAFailedDismissDoesNotWriteThrough() async throws {
        let (engine, _, recorder) = try await setUp(
            capabilities: [.push, .markDone, .undoesDone], dismissFails: true)
        await engine.markDone(uid: "test:e1", sourceID: "s", externalID: "e1", payload: nil)
        await engine.undoDone(uid: "test:e1", sourceID: "s", externalID: "e1")
        #expect(await recorder.undone.isEmpty)

        // The batch path (topics, multi-select) honours the same record.
        await engine.markDone(uid: "test:e1", sourceID: "s", externalID: "e1", payload: nil)
        await engine.undoDone(batch: [.init(uid: "test:e1", sourceID: "s", externalID: "e1")])
        #expect(await recorder.undone.isEmpty)
        await engine.unregisterAll()
    }

    /// ⌘Z straight after E: the undo must wait for the dismissal still on
    /// the wire. Racing it sends `undismissEngagement` first — refused, since
    /// nothing is dismissed yet — and then the dismissal lands, leaving the
    /// row active here and dismissed in Buffer until the next poll archives
    /// it. Found in review, 2026-12-21.
    @Test func undoWaitsForADismissStillInFlight() async throws {
        let (engine, _, recorder) = try await setUp(
            capabilities: [.push, .markDone, .undoesDone])
        await recorder.hold()
        let dismiss = Task {
            await engine.markDone(uid: "test:e1", sourceID: "s", externalID: "e1", payload: nil)
        }
        while !(await recorder.isParked) { await Task.yield() }
        let undo = Task {
            await engine.undoDone(uid: "test:e1", sourceID: "s", externalID: "e1")
        }
        // Long enough for an undo that does not wait to reach the source.
        try await Task.sleep(for: .milliseconds(200))
        #expect(await recorder.events == ["dismiss-start"])
        await recorder.release()
        await dismiss.value
        await undo.value
        #expect(await recorder.events == ["dismiss-start", "dismiss-end", "undo"])
        await engine.unregisterAll()
    }

    /// The same wait, when the dismissal in flight then fails: the undo must
    /// see the failure and send nothing. The batch paths share the record.
    @Test func undoOfAFailingInFlightDismissSendsNothing() async throws {
        let (engine, _, recorder) = try await setUp(
            capabilities: [.push, .markDone, .undoesDone], dismissFails: true)
        await recorder.hold()
        let target = SyncEngine.Target(uid: "test:e1", sourceID: "s", externalID: "e1")
        let dismiss = Task { await engine.markDone(batch: [target]) }
        while !(await recorder.isParked) { await Task.yield() }
        let undo = Task { await engine.undoDone(batch: [target]) }
        try await Task.sleep(for: .milliseconds(200))
        await recorder.release()
        await dismiss.value
        await undo.value
        #expect(await recorder.undone.isEmpty)
        await engine.unregisterAll()
    }

    @Test func aSuccessfulDismissClearsAFailedOne() async throws {
        let (engine, _, recorder) = try await setUp(
            capabilities: [.push, .markDone, .undoesDone], dismissFails: true)
        await engine.markDone(uid: "test:e1", sourceID: "s", externalID: "e1", payload: nil)
        await engine.undoDone(uid: "test:e1", sourceID: "s", externalID: "e1")
        #expect(await recorder.undone.isEmpty)

        // The next dismiss is attempted fresh: one failure must not silence
        // a later undo whose write-through landed.
        await recorder.failDismissals(false)
        await engine.markDone(uid: "test:e1", sourceID: "s", externalID: "e1", payload: nil)
        await engine.undoDone(uid: "test:e1", sourceID: "s", externalID: "e1")
        #expect(await recorder.undone == ["e1"])
        await engine.unregisterAll()
    }
}
