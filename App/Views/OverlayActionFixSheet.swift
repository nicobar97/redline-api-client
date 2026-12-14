import SwiftUI
import ContractKit

/// Repair one Overlay action: retarget it (with a live match count against the
/// source), edit its update payload, or delete it outright.
struct OverlayActionFixSheet: View {
    @Environment(AppModel.self) private var model
    let index: Int
    @State private var target = ""
    @State private var payload = ""
    @State private var payloadError = false
    @State private var matches = 0

    private var action: OverlayDocument.Action? { model.overlayAction(at: index) }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space3) {
            Text("Fix Overlay Action \(index)").font(.headline)
            if let action {
                if let description = action.description {
                    Text(description).font(.caption).foregroundStyle(.secondary)
                }
                GroupBox("Retarget") {
                    VStack(alignment: .leading, spacing: DS.space2) {
                        TextField("$.paths['/payments'].post", text: $target)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.caption, design: .monospaced))
                        HStack {
                            Text("\(matches) node(s) match in the source")
                                .font(.caption)
                                .foregroundStyle(matches > 0 ? Color.green : Color.orange)
                            Spacer()
                            Button("Apply Target") {
                                model.retargetOverlayAction(at: index, to: target)
                            }
                            .disabled(target.isEmpty || matches == 0)
                        }
                    }
                    .padding(DS.space1)
                }
                GroupBox("Update payload (JSON)") {
                    VStack(alignment: .leading, spacing: DS.space2) {
                        TextEditor(text: $payload)
                            .font(.system(.caption, design: .monospaced))
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 120)
                        HStack {
                            if payloadError {
                                Text("Invalid JSON").font(.caption).foregroundStyle(.red)
                            }
                            Spacer()
                            Button("Apply Payload") {
                                payloadError = !model.setOverlayActionUpdate(at: index, jsonText: payload)
                            }
                        }
                    }
                    .padding(DS.space1)
                }
                HStack {
                    Button("Delete Action", role: .destructive) {
                        model.deleteOverlayAction(at: index)
                    }
                    Spacer()
                    Button("Done") { model.fixingAction = nil }
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                Text("This action no longer exists.").foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Close") { model.fixingAction = nil }
                }
            }
        }
        .padding(DS.space4)
        .frame(width: 560)
        .onAppear {
            target = action?.target ?? ""
            payload = action?.update?.serialized() ?? ""
        }
        // Evaluate the JSONPath once typing pauses, not on every render.
        .task(id: target) {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            matches = model.matchCount(forTarget: target)
        }
    }
}