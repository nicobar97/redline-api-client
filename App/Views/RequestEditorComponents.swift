import SwiftUI
import ContractKit

/// Editable header list, shared by the contract and draft editors.
///
/// Rows are keyed by header name. (They used to be keyed by array offset with a
/// `headers[index]` read inside the binding, which could index out of range
/// while a removed row was still animating out.)
struct HeaderListEditor: View {
    @Binding var headers: [String: String]
    @State private var newName = ""
    @State private var newValue = ""

    private var trimmedName: String { newName.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            ForEach(headers.keys.sorted(), id: \.self) { name in
                HStack(spacing: DS.space2) {
                    MonoText(name, size: 11).frame(width: 180, alignment: .leading)
                    VariableTextField("value", text: Binding(
                        get: { headers[name] ?? "" },
                        set: { headers[name] = $0 }))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                    Button { headers.removeValue(forKey: name) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove header \(name)")
                }
            }
            HStack(spacing: DS.space2) {
                TextField("Header name", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 180)
                    .onSubmit(add)
                VariableTextField("Value", text: $newValue)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .onSubmit(add)
                Button(action: add) { Image(systemName: "plus.circle") }
                    .buttonStyle(.borderless)
                    .disabled(trimmedName.isEmpty)
                    .accessibilityLabel("Add header")
            }
        }
        .contentCard()
    }

    private func add() {
        guard !trimmedName.isEmpty else { return }
        headers[trimmedName] = newValue
        newName = ""
        newValue = ""
    }
}

/// Auth for a request or a collection. The form is loaded *from the model* whenever
/// the key changes, so the editor always shows what Send will use. A request can
/// inherit its collection's auth (the default) or override it; a collection's auth
/// is what its inheriting requests send.
struct AuthEditor: View {
    enum Scope: Equatable {
        /// `legacyKey`: the operation id older versions stored a request's token under.
        case request(key: String, legacyKey: String?)
        case collection(String)
    }

    @Environment(AppModel.self) private var model
    let scope: Scope
    @State private var form = AuthForm()
    @State private var loadedKey: String?

    init(authKey: String, legacyKey: String? = nil) {
        scope = .request(key: authKey, legacyKey: legacyKey)
    }

    init(collectionId: String) {
        scope = .collection(collectionId)
    }

    private var authKey: String {
        switch scope {
        case .request(let key, _): return key
        case .collection(let id): return AuthKey.collection(id)
        }
    }

    private var kinds: [AuthForm.Kind] {
        if case .collection = scope { return AuthForm.Kind.allCases.filter { $0 != .inherit } }
        return AuthForm.Kind.allCases
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space3) {
            Picker("Type", selection: $form.kind) {
                ForEach(kinds) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)

            switch form.kind {
            case .bearer:
                SecretField("Token", text: $form.token)
            case .basic:
                VariableTextField("Username", text: $form.username).textFieldStyle(.roundedBorder)
                SecretField("Password", text: $form.password)
            case .apiKey:
                VariableTextField("Header name (e.g. X-API-Key)", text: $form.apiKeyHeader).textFieldStyle(.roundedBorder)
                SecretField("Value", text: $form.apiKeyValue)
            case .inherit:
                Text(inheritedSummary).font(.callout).foregroundStyle(.secondary)
            case .none:
                if case .request = scope {
                    Text("No auth for this request, even if the collection has some.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(scopeNote)
                .font(.caption).foregroundStyle(.secondary)
        }
        .contentCard()
        .task(id: authKey) { load() }
        .onChange(of: form) { _, newForm in
            guard loadedKey == authKey else { return }
            model.setAuth(forKey: authKey, newForm.setting, persist: false)
        }
        // Keychain writes are debounced: one write after typing pauses, not one per keystroke.
        .task(id: PersistIntent(key: authKey, form: form)) {
            guard loadedKey == authKey else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            model.persistAuth(forKey: authKey)
        }
        // Leaving the tab mid-debounce must not lose the last keystrokes.
        .onDisappear { if loadedKey == authKey { model.persistAuth(forKey: authKey) } }
        // Same when the view is reused for another collection/request: the key change
        // restarts (cancels) the debounce task above, so write the previous key now.
        .onChange(of: authKey) { old, _ in if loadedKey == old { model.persistAuth(forKey: old) } }
    }

    private func load() {
        switch scope {
        case .request(let key, let legacyKey): form = AuthForm(model.requestAuth(forKey: key, legacyKey: legacyKey))
        case .collection(let id): form = AuthForm(.custom(model.collectionAuth(id)))
        }
        loadedKey = authKey
    }

    private var inheritedSummary: String {
        guard case .request(let key, _) = scope, let collectionId = model.collectionId(forRequestKey: key) else {
            return "Uses the collection's auth."
        }
        let inherited = AuthForm(.custom(model.collectionAuth(collectionId)))
        let name = model.clientData.collections.first { $0.id == collectionId }?.name ?? "the collection"
        return inherited.kind == .none
            ? "Uses \(name)'s auth — none is set. Set it in the collection's overview."
            : "Uses \(name)'s auth: \(inherited.kind.label)."
    }

    private var scopeNote: String {
        if case .collection = scope {
            return "Every request in this collection uses this unless it sets its own. Secrets are stored in the Keychain; use {{name}} to take a value from a variable, secret or not."
        }
        return "Saved with this request; secrets are stored in the Keychain. Use {{name}} to take a value from a variable, secret or not."
    }

    private struct PersistIntent: Equatable {
        let key: String
        let form: AuthForm
    }
}

/// Value-type form state for `AuthEditor`, convertible to and from `AuthProfile`.
struct AuthForm: Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case inherit, none, bearer, basic, apiKey
        var id: String { rawValue }
        var label: String {
            switch self {
            case .inherit: return "Inherit"
            case .none: return "None"
            case .bearer: return "Bearer token"
            case .basic: return "Basic"
            case .apiKey: return "API key (header)"
            }
        }
    }

    var kind = Kind.none
    var token = ""
    var username = ""
    var password = ""
    var apiKeyHeader = ""
    var apiKeyValue = ""

    init() {}

    init(_ setting: RequestAuth) {
        switch setting {
        case .inherit: self.init(); kind = .inherit
        case .custom(let profile): self.init(profile)
        }
    }

    var setting: RequestAuth {
        kind == .inherit ? .inherit : .custom(profile)
    }

    init(_ profile: AuthProfile) {
        switch profile {
        case .none: kind = .none
        case .bearer(let token): kind = .bearer; self.token = token
        case .basic(let username, let password): kind = .basic; self.username = username; self.password = password
        case .apiKey(let header, let value): kind = .apiKey; apiKeyHeader = header; apiKeyValue = value
        }
    }

    var profile: AuthProfile {
        switch kind {
        case .none, .inherit: return .none
        case .bearer: return .bearer(token: token)
        case .basic: return .basic(username: username, password: password)
        case .apiKey: return .apiKey(header: apiKeyHeader, value: apiKeyValue)
        }
    }
}
