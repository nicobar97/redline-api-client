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
                    TextField("value", text: Binding(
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
                TextField("Value", text: $newValue)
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

/// Auth for one request key. The form is loaded *from the model* whenever the key
/// changes, so the editor always shows what Send will use. (It used to start at
/// "None" every time the Auth tab appeared, and could write request A's fields
/// under request B's key when the selection changed underneath it.)
struct AuthEditor: View {
    @Environment(AppModel.self) private var model
    let authKey: String
    @State private var form = AuthForm()
    @State private var rememberToken = false
    @State private var loadedKey: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space3) {
            Picker("Type", selection: $form.kind) {
                ForEach(AuthForm.Kind.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)

            switch form.kind {
            case .bearer:
                SecureField("Token", text: $form.token)
                    .textFieldStyle(.roundedBorder)
                Toggle("Remember in Keychain", isOn: $rememberToken)
            case .basic:
                TextField("Username", text: $form.username).textFieldStyle(.roundedBorder)
                SecureField("Password", text: $form.password).textFieldStyle(.roundedBorder)
            case .apiKey:
                TextField("Header name (e.g. X-API-Key)", text: $form.apiKeyHeader).textFieldStyle(.roundedBorder)
                SecureField("Value", text: $form.apiKeyValue).textFieldStyle(.roundedBorder)
            case .none:
                EmptyView()
            }
            Text("Secrets are stored in the Keychain.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .contentCard()
        .task(id: authKey) { load() }
        .onChange(of: form) { _, newForm in
            guard loadedKey == authKey else { return }
            model.setAuth(forKey: authKey, newForm.profile)
        }
        // Keychain writes are debounced: one write after typing pauses, not one per keystroke.
        .task(id: KeychainIntent(key: authKey, remember: rememberToken, token: form.token, kind: form.kind)) {
            guard loadedKey == authKey else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let keep = rememberToken && form.kind == .bearer
            model.rememberAuthToken(keep ? form.token : nil, forKey: authKey)
        }
    }

    private func load() {
        form = AuthForm(model.auth(forKey: authKey))
        rememberToken = model.isAuthTokenRemembered(forKey: authKey)
        loadedKey = authKey
    }

    private struct KeychainIntent: Equatable {
        let key: String
        let remember: Bool
        let token: String
        let kind: AuthForm.Kind
    }
}

/// Value-type form state for `AuthEditor`, convertible to and from `AuthProfile`.
struct AuthForm: Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case none, bearer, basic, apiKey
        var id: String { rawValue }
        var label: String {
            switch self {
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
        case .none: return .none
        case .bearer: return .bearer(token: token)
        case .basic: return .basic(username: username, password: password)
        case .apiKey: return .apiKey(header: apiKeyHeader, value: apiKeyValue)
        }
    }
}
