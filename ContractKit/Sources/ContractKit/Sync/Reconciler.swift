import Foundation

/// Identity-based reconciliation between source snapshots (brief §9).
///
/// JSONPath is the Overlay's targeting mechanism but NOT the identity model: paths,
/// schema names and parameter name+location are. Renames are *suggested* for the user
/// to resolve — never silently auto-applied.
public enum Reconciler {

    // MARK: Identity

    public enum NodeIdentity: Hashable, Sendable, CustomStringConvertible {
        case operation(method: String, path: String)
        case schema(name: String)
        case parameter(method: String, path: String, location: String, name: String)
        case root
        case unknown(target: String)

        public var description: String {
            switch self {
            case .operation(let m, let p): return "\(OperationLocation.wireMethod(m)) \(p)"
            case .schema(let n): return "schema \(n)"
            case .parameter(let m, let p, let loc, let n): return "\(OperationLocation.wireMethod(m)) \(p) \(loc):\(n)"
            case .root: return "document root"
            case .unknown(let t): return t
            }
        }
    }

    /// Extract a stable identity from an Overlay target when its shape is recognized.
    public static func identity(ofTarget target: String) -> NodeIdentity {
        guard let query = try? JSONPathQuery.parse(target) else { return .unknown(target: target) }
        // Recognize $.paths['<path>'].<method>… and $.components.schemas['<name>']…
        var steps: [AddressStep] = []
        for segment in query.segments {
            guard case .child(let selectors) = segment, selectors.count == 1 else { return .unknown(target: target) }
            switch selectors[0] {
            case .name(let n): steps.append(.key(n))
            case .filter:
                // parameter filter: [?@.name == 'x' && @.in == 'y']
                if let (name, location) = parameterFilterIdentity(selectors[0]),
                   let (method, path, rest) = operationSteps(steps), rest == [.key("parameters")] {
                    return .parameter(method: method, path: path, location: location, name: name)
                }
                // Any other filter below an operation still belongs to that operation.
                if let (method, path, _) = operationSteps(steps) { return .operation(method: method, path: path) }
                return .unknown(target: target)
            default: return .unknown(target: target)
            }
        }
        if let (method, path, _) = operationSteps(steps) {
            return .operation(method: method, path: path)
        }
        if steps.count >= 3, steps[0] == .key("components"), steps[1] == .key("schemas"),
           case .key(let name) = steps[2] {
            return .schema(name: name)
        }
        if steps.isEmpty { return .root }
        return .unknown(target: target)
    }

    /// `paths/<path>/<method>/…` or `paths/<path>/additionalOperations/<METHOD>/…`
    /// (OpenAPI 3.2): the operation's identity and the steps below it.
    static func operationSteps(_ steps: [AddressStep]) -> (method: String, path: String, rest: [AddressStep])? {
        guard steps.count >= 3, steps[0] == .key("paths"), case .key(let path) = steps[1],
              case .key(let field) = steps[2] else { return nil }
        if Projector.httpMethods.contains(field) { return (field, path, Array(steps.dropFirst(3))) }
        if field == OperationLocation.additionalOperationsKey, steps.count >= 4,
           case .key(let method) = steps[3], !OperationLocation.isStandard(method) {
            return (method, path, Array(steps.dropFirst(4)))
        }
        return nil
    }

    static func parameterFilterIdentity(_ selector: JSONPathQuery.Selector) -> (name: String, location: String)? {
        guard case .filter(let expr) = selector else { return nil }
        var name: String?
        var location: String?
        func walk(_ e: JSONPathQuery.FilterExpr) {
            switch e {
            case .and(let l, let r): walk(l); walk(r)
            case .comparison(let l, .eq, let r):
                if case .relativeQuery(let segs) = l, case .literal(.string(let value)) = r,
                   let field = singleName(segs) {
                    if field == "name" { name = value }
                    if field == "in" { location = value }
                }
            default: break
            }
        }
        walk(expr)
        if let name, let location { return (name, location) }
        return nil
    }

    static func singleName(_ segments: [JSONPathQuery.Segment]) -> String? {
        guard segments.count == 1, case .child(let sels) = segments[0], sels.count == 1,
              case .name(let n) = sels[0] else { return nil }
        return n
    }

    // MARK: Document diff

    public struct OperationKey: Hashable, Sendable {
        public let method: String
        public let path: String
    }

    public struct SourceDiff: Sendable {
        public var addedOperations: [OperationKey] = []
        public var removedOperations: [OperationKey] = []
        public var changedOperations: [OperationKey] = []
        public var addedSchemas: [String] = []
        public var removedSchemas: [String] = []
        public var changedSchemas: [String] = []
        /// operationId preserved across a path change → rename candidates (suggestions only).
        public var renameCandidates: [(from: OperationKey, to: OperationKey, operationId: String)] = []

        public var isEmpty: Bool {
            addedOperations.isEmpty && removedOperations.isEmpty && changedOperations.isEmpty &&
            addedSchemas.isEmpty && removedSchemas.isEmpty && changedSchemas.isEmpty
        }
    }

    public static func diff(old: JSONValue, new: JSONValue) -> SourceDiff {
        var result = SourceDiff()
        // Results are listed in document order.
        let oldOps = operations(old), newOps = operations(new)
        let oldValues = Dictionary(oldOps, uniquingKeysWith: { first, _ in first })
        let newValues = Dictionary(newOps, uniquingKeysWith: { first, _ in first })
        result.addedOperations = newOps.map(\.0).filter { oldValues[$0] == nil }
        result.removedOperations = oldOps.map(\.0).filter { newValues[$0] == nil }
        result.changedOperations = oldOps.filter { newValues[$0.0]?.semanticallyEquals($0.1) == false }.map(\.0)

        // Rename candidates: same operationId, different path/method.
        var removedById: [String: OperationKey] = [:]
        for key in result.removedOperations {
            if let id = oldValues[key]?["operationId"]?.stringValue { removedById[id] = key }
        }
        for key in result.addedOperations {
            if let id = newValues[key]?["operationId"]?.stringValue, let oldKey = removedById[id] {
                result.renameCandidates.append((from: oldKey, to: key, operationId: id))
            }
        }

        let oldSchemas = schemas(old), newSchemas = schemas(new)
        let oldByName = Dictionary(oldSchemas, uniquingKeysWith: { first, _ in first })
        let newByName = Dictionary(newSchemas, uniquingKeysWith: { first, _ in first })
        result.addedSchemas = newSchemas.map(\.0).filter { oldByName[$0] == nil }
        result.removedSchemas = oldSchemas.map(\.0).filter { newByName[$0] == nil }
        result.changedSchemas = oldSchemas.filter { newByName[$0.0]?.semanticallyEquals($0.1) == false }.map(\.0)
        return result
    }

    private static func operations(_ doc: JSONValue) -> [(OperationKey, JSONValue)] {
        (doc["paths"]?.objectValue?.entries ?? []).flatMap { path, item in
            item.objectValue.map(OperationLocation.operations)?.map { (OperationKey(method: $0.method, path: path), $0.value) } ?? []
        }
    }

    private static func schemas(_ doc: JSONValue) -> [(String, JSONValue)] {
        (doc.value(atKeyPath: ["components", "schemas"])?.objectValue?.entries ?? []).map { ($0.key, $0.value) }
    }

    // MARK: Action reconciliation

    public enum ActionStatus: Equatable, Sendable {
        /// Target matches in the new source, and what the action touches is unchanged.
        case intact
        /// Target matches but the provider changed what the action touches — the
        /// customization is reapplied over new content; review for conflicts.
        case targetChanged
        /// Target no longer matches: node deleted, renamed or restructured.
        case orphaned(reason: String)
        /// Target syntax unsupported/invalid — cannot evaluate.
        case unevaluable(String)
    }

    public struct ActionReconciliation: Sendable {
        public let actionIndex: Int
        public let target: String
        public let identity: NodeIdentity
        public let status: ActionStatus
        public let renameSuggestions: [(from: OperationKey, to: OperationKey, operationId: String)]
    }

    public struct ReconciliationReport: Sendable {
        public let diff: SourceDiff
        public let actions: [ActionReconciliation]
        public var orphaned: [ActionReconciliation] {
            actions.filter { if case .orphaned = $0.status { return true }; return false }
        }
        public var changed: [ActionReconciliation] { actions.filter { $0.status == .targetChanged } }
    }

    public static func reconcile(overlay: OverlayDocument, oldSource: JSONValue, newSource: JSONValue) -> ReconciliationReport {
        let sourceDiff = diff(old: oldSource, new: newSource)
        // An action can target what an earlier one added (`$` adds `servers`, then
        // `$.servers[0].url` edits it), so each is checked against both documents as the
        // actions before it left them.
        var oldDocument = oldSource
        var newDocument = newSource
        var reports: [ActionReconciliation] = []

        for (index, action) in overlay.actions.enumerated() {
            let identity = identity(ofTarget: action.target)
            defer {
                _ = OverlayEngine.apply(action, index: index, to: &oldDocument)
                _ = OverlayEngine.apply(action, index: index, to: &newDocument)
            }
            let status: ActionStatus
            var suggestions: [(from: OperationKey, to: OperationKey, operationId: String)] = []

            guard let query = try? JSONPathQuery.parse(action.target) else {
                status = .unevaluable("target is not valid supported JSONPath")
                reports.append(ActionReconciliation(actionIndex: index, target: action.target,
                                                    identity: identity, status: status, renameSuggestions: []))
                continue
            }

            let oldMatches = query.evaluate(on: oldDocument)
            let newMatches = query.evaluate(on: newDocument)

            if newMatches.isEmpty {
                var reason = "target matches no nodes in the new source"
                switch identity {
                case .operation(let m, let p), .parameter(let m, let p, _, _):
                    let key = OperationKey(method: m, path: p)
                    if sourceDiff.removedOperations.contains(key) { reason = "operation was removed by the provider" }
                    suggestions = sourceDiff.renameCandidates.filter { $0.from == key }
                    if !suggestions.isEmpty { reason += "; possible rename detected (review, not auto-applied)" }
                case .schema(let name):
                    if sourceDiff.removedSchemas.contains(name) { reason = "schema was removed by the provider" }
                default: break
                }
                status = .orphaned(reason: reason)
            } else if oldMatches.isEmpty {
                status = .targetChanged // previously orphaned, now matches again
            } else {
                let oldValues = oldMatches.map(\.value)
                let newValues = newMatches.map(\.value)
                let touched = action.isRemoval ? nil : action.update
                let same = oldValues.count == newValues.count &&
                    zip(oldValues, newValues).allSatisfy { unchanged($0, $1, whereTouchedBy: touched) }
                status = same ? .intact : .targetChanged
            }

            reports.append(ActionReconciliation(actionIndex: index, target: action.target,
                                                identity: identity, status: status, renameSuggestions: suggestions))
        }

        return ReconciliationReport(diff: sourceDiff, actions: reports)
    }

    /// Whether `old` and `new` agree on the members `update` writes to. Without an
    /// update (a removal or a copy) the whole node counts. An unrelated change next to a
    /// customization isn't a conflict: `$.paths` changes in almost every release.
    private static func unchanged(_ old: JSONValue?, _ new: JSONValue?, whereTouchedBy update: JSONValue?) -> Bool {
        if let members = update?.objectValue, old == nil || old?.objectValue != nil, new == nil || new?.objectValue != nil {
            return members.entries.allSatisfy { unchanged(old?[$0.key], new?[$0.key], whereTouchedBy: $0.value) }
        }
        guard let old, let new else { return old == nil && new == nil }
        return old.semanticallyEquals(new)
    }
}
