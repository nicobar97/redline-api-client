import SwiftUI
import ContractKit

/// Editor for workspace-owned draft requests: fully editable method/URL/headers/body.
/// Client data only — drafts never touch the contract or Overlay.
///
/// Every field writes straight into the draft's working copy. (Name and URL used
/// to commit only on Enter, so ⌘↩ sent the stale URL and the tab title lagged.)
struct DraftEditorView: View {
    @Environment(AppModel.self) private var model
    let draft: ClientData.DraftRequest
    @State private var tab = Tab.body

    enum Tab: String, CaseIterable, Identifiable {
        case body = "Body"
        case headers = "Headers"
        case auth = "Auth"
        var id: String { rawValue }
    }

    private var key: String { RequestKey.draft(draft.id) }

    var body: some View {
        VSplitView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 0) {
                    requestLine
                    urlLine
                }
                .glassPanel(cornerRadius: 0, interactive: false)
                Divider()
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, DS.gutter)
                .padding(.vertical, DS.space2)

                ScrollView {
                    Group {
                        switch tab {
                        case .body: bodyTab
                        case .headers: headersTab
                        case .auth: AuthEditor(authKey: key)
                        }
                    }
                    .padding(.horizontal, DS.gutter)
                    .padding(.bottom, DS.space5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(minHeight: 320)

            ResponseView()
                .frame(minHeight: 160)
        }
    }

    /// A two-way binding to one field of the draft's working copy.
    private func field<Value>(_ keyPath: WritableKeyPath<ClientData.DraftRequest, Value>) -> Binding<Value> {
        Binding {
            draft[keyPath: keyPath]
        } set: { newValue in
            model.updateDraft(draft.id) { $0[keyPath: keyPath] = newValue }
        }
    }

    private var requestLine: some View {
        HStack(spacing: DS.space3) {
            MethodPill(method: draft.method)

            TextField("Request name", text: field(\.name))
                .textFieldStyle(.plain)
                .font(.title3.weight(.semibold))
            Spacer()
            if model.isDirty(key) {
                Button {
                    model.saveDraft(draft.id)
                } label: {
                    Label("Save", systemImage: "square.and.arrow.down")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .help("Save draft to collection (⌘S)")
            }
            if model.executingKeys.contains(key) { ProgressView().controlSize(.small) }
            Menu {
                Button("Duplicate") {
                    if let collectionId = model.selectedCollectionId {
                        model.duplicateDraft(draft.id, collectionId: collectionId)
                    }
                }
                Button("Copy URL") {
                    Pasteboard.copy(draft.url)
                    model.statusMessage = "URL copied"
                }
                Button("Copy as cURL") {
                    Pasteboard.copy(CurlFormatter.command(method: draft.method, url: draft.url,
                                                          headers: draft.headers, body: draft.body))
                    model.statusMessage = "cURL copied"
                }
                Divider()
                Button("Delete", role: .destructive) {
                    if let collectionId = model.clientData.collections.collection(containing: draft.id)?.id {
                        model.removeDraft(draft.id, collectionId: collectionId)
                    } else {
                        model.performClose([key])
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Request actions")
            Button {
                model.sendDraft(draft)
            } label: {
                Label("Send", systemImage: "paperplane.fill")
            }
            .buttonStyle(.borderedProminent)
            .help("Send request (⌘↩)")
        }
        .padding(.horizontal, DS.gutter)
        .padding(.top, DS.space3)
        .padding(.bottom, DS.space2)
    }

    private var urlLine: some View {
        HStack(spacing: DS.space2) {
            Menu {
                ForEach(HTTPMethod.all, id: \.self) { method in
                    Button(method) { model.updateDraft(draft.id) { $0.method = method } }
                }
            } label: {
                MethodPill(method: draft.method, compact: true)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("HTTP method")
            TextField("https://api.example.com/path?query={{variable}}", text: field(\.url))
                .textFieldStyle(.plain)
                .font(.system(.caption, design: .monospaced))
                .onSubmit { model.sendDraft(draft) }
            Spacer()
        }
        .padding(.horizontal, DS.gutter)
        .padding(.bottom, DS.space2)
    }

    private var bodyTab: some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            Text("Body").sectionHeader()
            TextEditor(text: Binding {
                draft.body ?? ""
            } set: { newValue in
                model.updateDraft(draft.id) { $0.body = newValue.isEmpty ? nil : newValue }
            })
            .font(.system(.body, design: .monospaced))
            .scrollContentBackground(.hidden)
            .writingToolsBehavior(.disabled)
            .frame(minHeight: 180)
            .contentCard()
        }
    }

    private var headersTab: some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            Text("Headers").sectionHeader()
            HeaderListEditor(headers: field(\.headers))
        }
    }
}
