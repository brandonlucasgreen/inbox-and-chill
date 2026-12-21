import SwiftUI

/// Which Buffer organization a source watches: one choice among the orgs the
/// key can see. The single-choice counterpart of `TodoProjectPicker`, and
/// for the same reason **it is also the token check** — listing the orgs is
/// the cheapest call that proves the key works, so a bad key fails here, in
/// front of the user, instead of producing a source that looks quiet.
///
/// Stores the organization's **id**: an org can be renamed, and the API takes
/// the id. The name is only what the picker shows.
struct BufferOrganizationPicker: View {
    @Binding var value: String
    var typedToken: String
    /// nil while adding a source that has never been saved.
    var sourceID: String?

    @State private var state: LoadState = .idle

    enum LoadState: Equatable {
        case idle
        case loading
        case loaded([BufferAPI.Organization])
        case failed(String)
    }

    /// What is typed, falling back to the saved key — in edit mode the
    /// secret field is blank on purpose, and blank means "keep the saved one".
    private var token: String {
        let typed = typedToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        guard let sourceID, !sourceID.isEmpty else { return "" }
        return Keychain.get("\(sourceID).token") ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch state {
            case .idle:
                if token.isEmpty {
                    Text("Paste your API key above to choose an organization.")
                        .foregroundStyle(.secondary)
                } else {
                    Button("Load Organizations") { loadNow() }
                }

            case .loading:
                // A static glyph rather than a ProgressView, as in
                // `TodoProjectPicker`: the offscreen renderer draws a
                // ProgressView as a prohibition sign.
                Label("Asking Buffer…", systemImage: "hourglass")
                    .foregroundStyle(.secondary)

            case .loaded(let orgs):
                if orgs.isEmpty {
                    Text("That key belongs to no organization.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Organization", selection: $value) {
                        if !orgs.contains(where: { $0.id == value }) {
                            Text(value.isEmpty ? "Choose…" : "Not on this account")
                                .tag(value)
                        }
                        ForEach(orgs) { org in
                            Text(org.name).tag(org.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.radioGroup)
                    if !value.isEmpty, !orgs.contains(where: { $0.id == value }) {
                        // An org that was chosen and has since gone — kept
                        // visible, so the source's failure has a cause on
                        // screen (the orphaned-project argument).
                        Label(
                            "The organization this source watched isn't on this key's account any more. Pick another.",
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }

            case .failed(let message):
                Text(message)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { loadNow() }
            }
        }
        // Keyed on the token and debounced by cancellation, as in
        // `TodoProjectPicker`: a pasted-in key arrives in one change, a typed
        // one a character at a time.
        .task(id: token) { await reload() }
    }

    private func reload() async {
        let token = token
        guard !token.isEmpty else {
            state = .idle
            return
        }
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        await load(token: token)
    }

    private func loadNow() {
        let token = token
        guard !token.isEmpty else { return }
        Task { await load(token: token) }
    }

    private func load(token: String) async {
        state = .loading
        do {
            let orgs = try await BufferConnector.organizations(token: token)
            guard !Task.isCancelled else { return }
            state = .loaded(orgs)
            // One org is the common case, and a radio group of one is a
            // question with one answer — choose it.
            if value.isEmpty, orgs.count == 1 { value = orgs[0].id }
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(String(describing: error))
        }
    }
}
