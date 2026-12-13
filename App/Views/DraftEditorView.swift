import SwiftUI
import ContractKit

/// Editor for workspace-owned draft requests: fully editable method/URL/headers/body.
/// Client data only — drafts never touch the contract or Overlay.
struct DraftEditorView: View {
    @EnvironmentObject var model: AppModel
    let draft: ClientData.DraftRequest
    @State private var tab = Tab.body
    @State private var urlDraft = ""
    @State private var nameDraft = ""

    enum Tab: String, CaseIterable, Identifiable {
        case body = "Body"
        case headers = "Headers"
        case auth = "Auth"
        var id: String { rawValue }
    }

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
                        case .auth: AuthEditor(authKey: "draft:\(draft.id)")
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
        .onAppear { syncDrafts() }
        .onChange(of: draft.id) { _, _ in syncDrafts() }
    }

    private func syncDrafts() {
        urlDraft = draft.url
        nameDraft = draft.name
    }

    private var requestLine: some View {
        HStack(spacing: DS.space3) {
            Menu {
                ForEach(["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"], id: \.self) { method in
                    Button(method) {
                        model.updateDraft(draft.id) { $0.method = method }
                    }
                }
            } label: {
                Badge(draft.method.uppercased(), DS.methodColor(draft.method), prominent: true)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("HTTP method")

            TextField("Request name", text: $nameDraft)
                .textFieldStyle(.plain)
                .font(.title3.weight(.semibold))
                .onSubmit { model.updateDraft(draft.id) { $0.name = nameDraft } }
            Spacer()
            if model.activeDraftIsDirty {
                Button {
                    model.saveDraft(draft.id)
                } label: {
                    Label("Save", systemImage: "square.and.arrow.down")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .help("Save draft to collection (⌘S)")
            }
            if model.isExecuting { ProgressView().controlSize(.small) }
            Menu {
                Button("Duplicate") {
                    if let collectionId = model.selectedCollectionId {
                        model.duplicateDraft(draft.id, collectionId: collectionId)
                    }
                }
                Button("Copy URL") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(draft.url, forType: .string)
                    model.statusMessage = "URL copied"
                }
                Button("Copy as cURL") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(
                        model.cURL(method: draft.method, url: draft.url, headers: draft.headers, body: draft.body),
                        forType: .string)
                    model.statusMessage = "cURL copied"
                }
                Divider()
                Button("Delete", role: .destructive) {
                    if let collectionId = model.selectedCollectionId {
                        model.removeDraft(draft.id, collectionId: collectionId)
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
            Image(systemName: "globe")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("https://api.example.com/path?query={{variable}}", text: $urlDraft)
                .textFieldStyle(.plain)
                .font(.system(.caption, design: .monospaced))
                .onSubmit { model.updateDraft(draft.id) { $0.url = urlDraft } }
            Button {
                model.updateDraft(draft.id) { $0.url = urlDraft }
            } label: {
                Image(systemName: "checkmark.circle")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .disabled(urlDraft == draft.url)
            .help("Apply URL")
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
            HeaderListEditor(headers: Binding {
                draft.headers.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
            } set: { pairs in
                model.updateDraft(draft.id) {
                    $0.headers = Dictionary(pairs, uniquingKeysWith: { _, last in last })
                }
            })
        }
    }
}