import Foundation

/// Applies an Overlay to a source snapshot, producing the effective document plus a
/// per-action diagnostic report.
///
/// Spec semantics implemented (Overlay 1.2.0):
/// - Actions apply in order, each against the current document state.
/// - `update`: object+object recursive merge, array+array concatenation,
///   primitive+primitive replacement; other combinations are errors.
/// - `copy`: JSONPath evaluated against the current document; selected values merge
///   into each target with the same rules.
/// - `remove: true`: matched nodes are deleted from their parent containers.
/// - Zero-match targets succeed without change — which is exactly why this engine
///   *also* reports them as orphaned (brief §5 diagnostic caveat).
public enum OverlayEngine {

    // MARK: Report types

    public enum ActionOutcome: Equatable, Sendable {
        case applied(matchedNodes: Int)
        /// Target matched zero nodes. Spec-legal, but the customization did nothing.
        case orphaned
        /// JSONPath syntax the engine cannot evaluate; nothing was applied.
        case unsupported(String)
        /// Invalid target syntax.
        case invalidTarget(String)
        /// Spec-defined error (e.g. incompatible update combination).
        case failed(String)
        /// Action has neither update, copy nor remove — inert by definition.
        case inert
    }

    public struct ActionReport: Equatable, Sendable {
        public let actionIndex: Int
        public let target: String
        public let description: String?
        public let outcome: ActionOutcome
        /// Concrete addresses the action matched (empty for orphaned/unsupported).
        public let matchedAddresses: [String]
    }

    public struct ApplicationReport: Equatable, Sendable {
        public let overlayVersion: String
        public let actions: [ActionReport]

        public var orphanedActions: [ActionReport] { actions.filter { $0.outcome == .orphaned } }
        public var failedActions: [ActionReport] {
            actions.filter {
                switch $0.outcome { case .failed, .invalidTarget, .unsupported: return true; default: return false }
            }
        }
        public var hasErrors: Bool { !failedActions.isEmpty }
        /// True when every action either applied or was inert; no orphans, no errors.
        public var isClean: Bool { orphanedActions.isEmpty && failedActions.isEmpty }
    }

    public enum EngineError: Error, CustomStringConvertible {
        case incompatibleUpdate(target: String, targetType: String, updateType: String)
        case invalidCopyQuery(String)

        public var description: String {
            switch self {
            case .incompatibleUpdate(let t, let a, let b):
                return "Overlay update at \(t): cannot merge \(b) into \(a) (spec: incompatible combination)"
            case .invalidCopyQuery(let m): return "Overlay copy query invalid: \(m)"
            }
        }
    }

    // MARK: Application

    public static func apply(_ overlay: OverlayDocument, to source: JSONValue) -> (document: JSONValue, report: ApplicationReport) {
        var document = source
        var reports: [ActionReport] = []

        for (index, action) in overlay.actions.enumerated() {
            let query: JSONPathQuery
            do {
                query = try JSONPathQuery.parse(action.target)
            } catch let error as JSONPathError {
                let outcome: ActionOutcome
                switch error {
                case .syntax(let m): outcome = .invalidTarget(m)
                case .unsupported(let m): outcome = .unsupported(m)
                }
                reports.append(ActionReport(actionIndex: index, target: action.target,
                                            description: action.description, outcome: outcome, matchedAddresses: []))
                continue
            } catch {
                reports.append(ActionReport(actionIndex: index, target: action.target,
                                            description: action.description,
                                            outcome: .invalidTarget(String(describing: error)), matchedAddresses: []))
                continue
            }

            let matches = query.evaluate(on: document)
            let addresses = matches.map { formatAddress($0.address) }

            if matches.isEmpty {
                reports.append(ActionReport(actionIndex: index, target: action.target,
                                            description: action.description, outcome: .orphaned, matchedAddresses: []))
                continue
            }

            if action.isRemoval {
                removeNodes(at: matches.map(\.address), from: &document)
                reports.append(ActionReport(actionIndex: index, target: action.target,
                                            description: action.description,
                                            outcome: .applied(matchedNodes: matches.count), matchedAddresses: addresses))
                continue
            }

            if let updateValue = action.update {
                do {
                    for match in matches {
                        let merged = try merge(target: match.value, update: updateValue, targetDescription: formatAddress(match.address))
                        document.setValue(at: match.address, to: merged)
                    }
                    reports.append(ActionReport(actionIndex: index, target: action.target,
                                                description: action.description,
                                                outcome: .applied(matchedNodes: matches.count), matchedAddresses: addresses))
                } catch {
                    reports.append(ActionReport(actionIndex: index, target: action.target,
                                                description: action.description,
                                                outcome: .failed(String(describing: error)), matchedAddresses: addresses))
                }
                continue
            }

            if let copyPath = action.copy {
                do {
                    let copyQuery = try JSONPathQuery.parse(copyPath)
                    let copied = copyQuery.evaluate(on: document).map(\.value)
                    for match in matches {
                        var merged = match.value
                        for copiedValue in copied {
                            merged = try merge(target: merged, update: copiedValue, targetDescription: formatAddress(match.address))
                        }
                        document.setValue(at: match.address, to: merged)
                    }
                    reports.append(ActionReport(actionIndex: index, target: action.target,
                                                description: action.description,
                                                outcome: .applied(matchedNodes: matches.count), matchedAddresses: addresses))
                } catch let error as JSONPathError {
                    reports.append(ActionReport(actionIndex: index, target: action.target,
                                                description: action.description,
                                                outcome: .invalidTarget("copy: \(error.description)"), matchedAddresses: addresses))
                } catch {
                    reports.append(ActionReport(actionIndex: index, target: action.target,
                                                description: action.description,
                                                outcome: .failed(String(describing: error)), matchedAddresses: addresses))
                }
                continue
            }

            reports.append(ActionReport(actionIndex: index, target: action.target,
                                        description: action.description, outcome: .inert, matchedAddresses: addresses))
        }

        return (document, ApplicationReport(overlayVersion: overlay.overlay, actions: reports))
    }

    // MARK: Merge semantics (spec-exact)

    static func merge(target: JSONValue, update: JSONValue, targetDescription: String) throws -> JSONValue {
        switch (target, update) {
        case (.object(let a), .object(let b)):
            var result = a
            for (key, updateValue) in b.entries {
                if let existing = a[key] {
                    result.set(key, try merge(target: existing, update: updateValue, targetDescription: targetDescription + "['\(key)']"))
                } else {
                    result.set(key, updateValue) // update adds new members
                }
            }
            return .object(result)
        case (.array(let a), .array(let b)):
            return .array(a + b)
        case (.null, .null), (.null, .bool), (.null, .number), (.null, .string),
             (.bool, .null), (.bool, .bool), (.bool, .number), (.bool, .string),
             (.number, .null), (.number, .bool), (.number, .number), (.number, .string),
             (.string, .null), (.string, .bool), (.string, .number), (.string, .string):
            return update
        default:
            throw EngineError.incompatibleUpdate(
                target: targetDescription,
                targetType: typeName(target),
                updateType: typeName(update)
            )
        }
    }

    static func typeName(_ v: JSONValue) -> String {
        switch v {
        case .null: return "null"
        case .bool: return "boolean"
        case .number: return "number"
        case .string: return "string"
        case .array: return "array"
        case .object: return "object"
        }
    }

    // MARK: Removal

    /// Remove matched nodes. Addresses are processed deepest-first and, within one
    /// parent array, highest-index-first, so earlier removals never invalidate later
    /// addresses. Ancestors removed by the same action make descendant addresses
    /// unresolvable; those are skipped (the node is already gone).
    static func removeNodes(at addresses: [JSONAddress], from document: inout JSONValue) {
        let sorted = addresses.sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            // Same depth: compare lexicographically with indices descending so that
            // siblings in the same array are removed from the back.
            for (x, y) in zip(a, b) {
                switch (x, y) {
                case (.index(let i), .index(let j)):
                    if i != j { return i > j }
                case (.key(let k1), .key(let k2)):
                    if k1 != k2 { return k1 < k2 }
                default:
                    break
                }
            }
            return false
        }
        for address in sorted {
            document.removeValue(at: address)
        }
    }
}

// MARK: - Structured authoring (brief §8)

/// Compiles structured user edits into Overlay actions. The UI never hand-writes
/// JSONPath strings; it describes *what* it wants changed against a stable identity,
/// and the author finds-or-creates the matching action.
public struct OverlayAuthor {
    public var document: OverlayDocument

    public init(document: OverlayDocument) { self.document = document }

    /// Upsert an update action for an exact target. Existing user actions for the same
    /// target are merged into one so repeated edits don't pile up duplicate actions.
    public mutating func setUpdate(target: String, value: JSONValue, description: String? = nil) {
        if let i = document.actions.firstIndex(where: { $0.target == target && !$0.isRemoval && $0.copy == nil }) {
            let existing = document.actions[i].update ?? .object(JSONObject())
            document.actions[i].update = (try? OverlayEngine.merge(target: existing, update: value, targetDescription: target)) ?? value
            if let description { document.actions[i].description = description }
        } else {
            document.actions.append(OverlayDocument.Action(target: target, description: description, update: value))
        }
    }

    public mutating func setRemoval(target: String, description: String? = nil) {
        document.actions.removeAll { $0.target == target && !$0.isRemoval }
        if !document.actions.contains(where: { $0.target == target && $0.isRemoval }) {
            document.actions.append(OverlayDocument.Action(target: target, description: description, remove: true))
        }
    }

    /// Undo a customization: drop all actions for the target (restores source value).
    public mutating func clearCustomizations(target: String) {
        document.actions.removeAll { $0.target == target }
    }

    // MARK: Identity-based targets

    /// `$.paths['/p'].get`, or `$.paths['/p'].additionalOperations['COPY']` for a
    /// method without a fixed path-item field (OpenAPI 3.2).
    public static func operationTarget(method: String, path: String) -> String {
        guard !OperationLocation.isStandard(method) else {
            return "$.paths['\(escape(path))'].\(method.lowercased())"
        }
        return "$.paths['\(escape(path))'].\(OperationLocation.additionalOperationsKey)['\(escape(method))']"
    }

    public static func operationPropertyTarget(method: String, path: String, property: [String]) -> String {
        operationTarget(method: method, path: path) + property.map { "['\(escape($0))']" }.joined()
    }

    public static func schemaTarget(name: String) -> String {
        "$.components.schemas['\(escape(name))']"
    }

    public static func parameterTarget(method: String, path: String, parameterName: String, location: String) -> String {
        // Targets the parameter by name+in via a filter so array ordering never matters.
        let op = operationTarget(method: method, path: path)
        return "\(op).parameters[?@.name == '\(escape(parameterName))' && @.in == '\(escape(location))']"
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
         .replacingOccurrences(of: "'", with: "\\'")
    }
}