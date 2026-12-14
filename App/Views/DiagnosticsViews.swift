import SwiftUI
import ContractKit

/// Overlay application diagnostics: orphaned and failed actions, projection issues,
/// external refs. Brief §5: successful application is NOT proof every customization
/// landed — this sheet is where that truth surfaces.
struct DiagnosticsSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Diagnostics").font(.title2.bold())
                Spacer()
                Button("Close") { model.showDiagnostics = false }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(DS.sheetPadding)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: DS.space4) {
                    if let report = model.applicationReport {
                        if report.isClean {
                            Label("All Overlay actions matched their targets.", systemImage: "checkmark.seal.fill")
                                .foregroundStyle(.green)
                        }
                        actionSection("Orphaned customizations (matched zero nodes)",
                                      color: .orange, reports: report.orphanedActions)
                        actionSection("Failed / unsupported actions",
                                      color: .red, reports: report.failedActions)
                    }
                    if let projection = model.projection {
                        section("Projection notes", color: .secondary, items: projection.diagnostics)
                        section("External $refs (not fetched; review manually)",
                                color: .blue, items: projection.externalRefs)
                    }
                    if model.diagnosticCount == 0 {
                        Text("No issues detected.").foregroundStyle(.secondary)
                    }
                }
                .padding(DS.sheetPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: 640, height: 480)
        // Presented from here, stacked on Diagnostics: a second sheet on the same
        // parent as Diagnostics cannot appear while Diagnostics is showing.
        .sheet(item: Bindable(model).fixingAction) { target in
            OverlayActionFixSheet(index: target.id)
        }
    }

    @ViewBuilder
    private func actionSection(_ title: String, color: Color, reports: [OverlayEngine.ActionReport]) -> some View {
        if !reports.isEmpty {
            VStack(alignment: .leading, spacing: DS.space2) {
                Text(title).font(.headline).foregroundStyle(color)
                ForEach(reports, id: \.actionIndex) { report in
                    HStack(alignment: .top, spacing: DS.space2) {
                        VStack(alignment: .leading, spacing: DS.space0) {
                            MonoText("Action \(report.actionIndex): \(report.target)")
                            if let description = report.description {
                                Text(description).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Fix…") { model.fixingAction = .init(id: report.actionIndex) }
                            .font(.caption)
                    }
                    .padding(DS.space2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: DS.cornerSmall))
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, color: Color, items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: DS.space2) {
                Text(title).font(.headline).foregroundStyle(color)
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Text(item)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(DS.space2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }
}

/// Post-sync reconciliation report (brief §9): what changed in the source, and what
/// happened to every user customization. Nothing is silently discarded.
struct SyncReportSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Source changed — reconciliation report").font(.title2.bold())
                Spacer()
                Button("Close") { model.showSyncReport = false }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(DS.sheetPadding)
            Divider()
            if let report = model.syncReport {
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.space4) {
                        diffSection(report.diff)
                        VStack(alignment: .leading, spacing: DS.space2) {
                            Text("Your customizations").font(.headline)
                            ForEach(Array(report.actions.enumerated()), id: \.offset) { _, action in
                                HStack(alignment: .top, spacing: DS.space2) {
                                    statusIcon(action.status)
                                    VStack(alignment: .leading, spacing: DS.space0) {
                                        Text(action.identity.description)
                                            .font(.system(.caption, design: .monospaced).bold())
                                        Text(statusText(action.status))
                                            .font(.caption).foregroundStyle(.secondary)
                                        ForEach(Array(action.renameSuggestions.enumerated()), id: \.offset) { _, suggestion in
                                            Text("Possible rename: \(suggestion.from.method.uppercased()) \(suggestion.from.path) → \(suggestion.to.method.uppercased()) \(suggestion.to.path) (same operationId '\(suggestion.operationId)'). Review and retarget manually — nothing was changed automatically.")
                                                .font(.caption2).foregroundStyle(.blue)
                                        }
                                    }
                                }
                                .padding(DS.space2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                            }
                            if report.actions.isEmpty {
                                Text("No customizations to reconcile.").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(DS.sheetPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(width: 680, height: 540)
    }

    @ViewBuilder
    private func diffSection(_ diff: Reconciler.SourceDiff) -> some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            Text("Provider changes").font(.headline)
            if diff.isEmpty {
                Text("No structural differences detected.").font(.caption).foregroundStyle(.secondary)
            }
            diffLine("Added operations", diff.addedOperations.map { "\($0.method.uppercased()) \($0.path)" }, .green)
            diffLine("Removed operations", diff.removedOperations.map { "\($0.method.uppercased()) \($0.path)" }, .red)
            diffLine("Changed operations", diff.changedOperations.map { "\($0.method.uppercased()) \($0.path)" }, .orange)
            diffLine("Added schemas", diff.addedSchemas, .green)
            diffLine("Removed schemas", diff.removedSchemas, .red)
            diffLine("Changed schemas", diff.changedSchemas, .orange)
        }
    }

    @ViewBuilder
    private func diffLine(_ title: String, _ items: [String], _ color: Color) -> some View {
        if !items.isEmpty {
            HStack(alignment: .top) {
                Text("\(title):").font(.caption.bold()).foregroundStyle(color).frame(width: 150, alignment: .leading)
                Text(items.joined(separator: ", ")).font(.system(.caption, design: .monospaced))
            }
        }
    }

    private func statusIcon(_ status: Reconciler.ActionStatus) -> some View {
        switch status {
        case .intact:
            return Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .targetChanged:
            return Image(systemName: "arrow.triangle.2.circlepath.circle.fill").foregroundStyle(.orange)
        case .orphaned:
            return Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case .unevaluable:
            return Image(systemName: "questionmark.circle.fill").foregroundStyle(.red)
        }
    }

    private func statusText(_ status: Reconciler.ActionStatus) -> String {
        switch status {
        case .intact: return "Preserved — target unchanged in the new source."
        case .targetChanged: return "Reapplied over changed provider content — review for conflicts."
        case .orphaned(let reason): return "Orphaned: \(reason). Your customization is kept, not deleted."
        case .unevaluable(let reason): return "Cannot evaluate: \(reason)"
        }
    }
}