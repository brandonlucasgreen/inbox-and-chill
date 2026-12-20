import Foundation

/// Builds a connector from a stored config.
enum ConnectorFactory {
    /// The Linear categories the user has unticked, as Linear's own
    /// `NotificationCategory` raw values.
    ///
    /// Reads the checkboxes the catalog declares rather than a second list of
    /// category names, so the two cannot drift; `boolValue(in:)` resolves an
    /// absent or empty key to `defaultOn`, which is how a source configured
    /// before these existed comes out with nothing excluded.
    static func linearExcludedCategories(settings: [String: String]) -> Set<String> {
        let fields = ConnectorCatalog.descriptor(for: "linear")?.fields ?? []
        let prefix = ConnectorCatalog.linearCategoryPrefix
        return Set(
            fields.lazy
                .filter { $0.isToggle && $0.key.hasPrefix(prefix) }
                .filter { !$0.boolValue(in: settings) }
                .map { String($0.key.dropFirst(prefix.count)) })
    }

    static func make(config: SourceConfig) -> (any Connector)? {
        let settings = config.settings
        switch config.kind {
        case "fake":
            return FakeConnector(sourceID: config.id)
        case "linear":
            return LinearConnector(
                sourceID: config.id,
                excludedCategories: linearExcludedCategories(settings: settings))
        case "github":
            let field = ConnectorCatalog.descriptor(for: "github")?
                .fields.first { $0.key == "participating" }
            return GitHubConnector(
                sourceID: config.id,
                participating: field?.boolValue(in: settings) ?? true)
        case "gitlab":
            return GitLabConnector(
                sourceID: config.id, host: settings["host"] ?? "")
        case "trello":
            return TrelloConnector(
                sourceID: config.id, apiKey: settings["apiKey"] ?? "")
        case "buffer":
            let fields = ConnectorCatalog.descriptor(for: "buffer")?.fields ?? []
            func bufferToggle(_ key: String) -> Bool {
                fields.first { $0.key == key }?.boolValue(in: settings) ?? true
            }
            return BufferConnector(
                sourceID: config.id,
                organizationID: settings["organization"] ?? "",
                comments: bufferToggle("comments"),
                mentions: bufferToggle("mentions"))
        #if !APP_STORE
        case "local":
            return LocalConnector(sourceID: config.id)
        #endif
        case "ntfy":
            return NtfyConnector(
                sourceID: config.id, server: settings["server"] ?? "",
                topics: settings["topics"] ?? "",
                username: settings["username"] ?? "")
        case "jsonPoller":
            return JSONPollerConnector(
                sourceID: config.id, urlString: settings["url"] ?? "",
                mapping: settings["mapping"] ?? "")
        case "sentry":
            let field = ConnectorCatalog.descriptor(for: "sentry")?
                .fields.first { $0.key == "resolveOnDone" }
            return SentryConnector(
                sourceID: config.id,
                org: settings["org"] ?? "",
                query: settings["query"] ?? "",
                resolveOnDone: field?.boolValue(in: settings) ?? false)
        #if !APP_STORE
        case "appleMail":
            let fields = ConnectorCatalog.descriptor(for: "appleMail")?.fields ?? []
            func toggle(_ key: String) -> Bool {
                fields.first { $0.key == key }?.boolValue(in: settings) ?? false
            }
            return AppleMailConnector(
                sourceID: config.id,
                scope: .init(
                    flagged: toggle("flagged"), unread: toggle("unread"),
                    mailbox: settings["mailbox"] ?? ""))
        #endif
        case "reminders":
            let fields = ConnectorCatalog.descriptor(for: "reminders")?.fields ?? []
            func toggle(_ key: String) -> Bool {
                fields.first { $0.key == key }?.boolValue(in: settings) ?? false
            }
            return RemindersConnector(
                sourceID: config.id,
                scope: .init(
                    includesDueWindow: toggle("dueToday"),
                    listNames: TodoScope.parseListNames(settings["lists"] ?? ""),
                    listsIncludeUndated: toggle("listsIncludeUndated")))
        case "todoist":
            let fields = ConnectorCatalog.descriptor(for: "todoist")?.fields ?? []
            func todoistToggle(_ key: String) -> Bool {
                fields.first { $0.key == key }?.boolValue(in: settings) ?? false
            }
            return TodoistConnector(
                sourceID: config.id,
                scope: .init(
                    includesDueWindow: todoistToggle("dueToday"),
                    listNames: TodoScope.parseListNames(settings["projects"] ?? ""),
                    listsIncludeUndated: todoistToggle("projectsIncludeUndated")))
        case "asana":
            let fields = ConnectorCatalog.descriptor(for: "asana")?.fields ?? []
            func asanaToggle(_ key: String) -> Bool {
                fields.first { $0.key == key }?.boolValue(in: settings) ?? false
            }
            return AsanaConnector(
                sourceID: config.id,
                scope: .init(
                    includesDueWindow: asanaToggle("dueToday"),
                    listNames: TodoScope.parseListNames(settings["projects"] ?? ""),
                    listsIncludeUndated: asanaToggle("projectsIncludeUndated")))
        case "slack":
            return SlackConnector(
                sourceID: config.id,
                saveEmoji: settings["saveEmoji"].flatMap {
                    $0.isEmpty ? nil : $0
                } ?? "pushpin",
                searchTerms: settings["searchTerms"] ?? "",
                mutedChannels: settings["mutedChannels"] ?? "")
        default:
            return nil
        }
    }
}
