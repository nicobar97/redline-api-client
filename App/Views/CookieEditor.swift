import SwiftUI
import ContractKit

/// A request's cookies, in its Headers tab: the ones set on the request, and the ones
/// servers set earlier that its URL gets too. Both are credentials, kept in the
/// Keychain, so (like Auth) they are stored as they change, not with ⌘S.
struct CookieEditor: View {
    @Environment(AppModel.self) private var model
    @Preference(PreferenceKey.automaticCookies) private var automatic = true
    let requestKey: String
    /// The request's URL as Send resolves it.
    let url: String

    @State private var own: [CookiePair] = []
    @State private var loadedKey: String?
    @State private var newName = ""
    @State private var newValue = ""

    private var trimmedName: String { newName.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        let stored = automatic ? model.storedCookies(forKey: requestKey, url: url) : []
        VStack(alignment: .leading, spacing: DS.space2) {
            Text("Cookies").sectionHeader()
            VStack(alignment: .leading, spacing: DS.space2) {
                ForEach(own, id: \.name) { cookie in
                    HStack(spacing: DS.space2) {
                        MonoText(cookie.name, size: 11).frame(width: 180, alignment: .leading)
                        SecretField("value", text: value(of: cookie.name))
                            .font(.system(.caption, design: .monospaced))
                        Button { own.removeAll { $0.name == cookie.name } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove cookie \(cookie.name)")
                    }
                }
                HStack(spacing: DS.space2) {
                    TextField("Cookie name", text: $newName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                        .frame(width: 180)
                        .onSubmit(add)
                    VariableTextField("Value, or paste a=1; b=2", text: $newValue)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                        .onSubmit(add)
                    Button(action: add) { Image(systemName: "plus.circle") }
                        .buttonStyle(.borderless)
                        .disabled(trimmedName.isEmpty && CookiePair.parse(newValue).isEmpty)
                        .accessibilityLabel("Add cookie")
                }
                if !stored.isEmpty { storedList(stored) }
            }
            .contentCard()
            Text("Cookies are kept in the Keychain, not in the Overlay. One you set here replaces a stored one with the same name.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .task(id: requestKey) { load() }
        // A cURL command pasted into the URL field adds cookies behind this editor.
        .onChange(of: model.cookieRevision) { _, _ in
            if loadedKey == requestKey, model.ownCookies(forKey: requestKey) != own, saved == own { load() }
        }
        // One Keychain write after typing pauses, not one per keystroke.
        .task(id: PersistIntent(key: requestKey, own: own)) {
            guard loadedKey == requestKey, own != saved else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            persist(requestKey)
        }
        .onDisappear { if let loadedKey { persist(loadedKey) } }
    }

    /// What the Keychain held when last read or written here.
    @State private var saved: [CookiePair] = []

    @ViewBuilder private func storedList(_ stored: [HTTPCookie]) -> some View {
        Divider()
        HStack {
            Text("Set by the server, sent with this request").font(.caption).foregroundStyle(.secondary)
            Spacer()
            if let collectionId = model.collectionId(forRequestKey: requestKey) {
                Button("Clear All in Collection") { model.clearStoredCookies(collectionId) }
                    .controlSize(.small)
                    .help("Deletes every cookie this collection's servers set")
            }
        }
        ForEach(Array(stored.enumerated()), id: \.offset) { _, cookie in
            let replaced = own.contains { $0.name == cookie.name }
            HStack(spacing: DS.space2) {
                MonoText(cookie.name, size: 11).frame(width: 180, alignment: .leading)
                    .strikethrough(replaced)
                Text("\(cookie.domain)\(cookie.path) · \(expiry(cookie.expiresDate))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button { Pasteboard.copy(cookie.value) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless)
                    .help("Copy value")
                    .accessibilityLabel("Copy the value of \(cookie.name)")
                Button {
                    if let collectionId = model.collectionId(forRequestKey: requestKey) {
                        model.removeStoredCookie(cookie, collectionId: collectionId)
                    }
                } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("Delete this stored cookie")
                    .accessibilityLabel("Delete stored cookie \(cookie.name)")
            }
            .help(replaced ? "This request sets its own \(cookie.name)" : "")
        }
    }

    private func expiry(_ date: Date?) -> String {
        date.map { "expires \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "session"
    }

    private func value(of name: String) -> Binding<String> {
        Binding {
            own.first { $0.name == name }?.value ?? ""
        } set: { newValue in
            if let i = own.firstIndex(where: { $0.name == name }) { own[i].value = newValue }
        }
    }

    private func add() {
        let added = trimmedName.isEmpty ? CookiePair.parse(newValue)
            : [CookiePair(name: trimmedName, value: newValue.trimmingCharacters(in: .whitespaces))]
        guard !added.isEmpty else { return }
        own = CookiePair.merging(own + added)
        newName = ""
        newValue = ""
        persist(requestKey)
    }

    private func load() {
        own = model.ownCookies(forKey: requestKey)
        saved = own
        loadedKey = requestKey
    }

    private func persist(_ key: String) {
        guard own != saved else { return }
        saved = own
        model.setOwnCookies(own, forKey: key)
    }

    private struct PersistIntent: Equatable {
        let key: String
        let own: [CookiePair]
    }
}
