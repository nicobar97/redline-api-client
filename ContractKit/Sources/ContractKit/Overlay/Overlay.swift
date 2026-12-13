import Foundation

/// An OpenAPI Overlay document (spec 1.2.0).
/// https://spec.openapis.org/overlay/latest.html
///
/// The Overlay is the persistence/interchange format for user-owned contract
/// customizations (brief §3.2, §5). It is a transformation document, not a workspace
/// database.
public struct OverlayDocument: Equatable, Sendable {
    public static let supportedVersion = "1.2.0"

    public var overlay: String
    public var info: Info
    public var extends: String?
    public var actions: [Action]
    /// Unrecognized top-level fields are preserved (losslessness, brief §2).
    public var extraFields: JSONObject

    public struct Info: Equatable, Sendable {
        public var title: String
        public var version: String
        public var extraFields: JSONObject
        public init(title: String, version: String, extraFields: JSONObject = JSONObject()) {
            self.title = title
            self.version = version
            self.extraFields = extraFields
        }
    }

    public struct Action: Equatable, Sendable {
        public var target: String
        public var description: String?
        public var update: JSONValue?
        /// JSONPath into the target document whose selected nodes are copied into targets.
        public var copy: String?
        public var remove: Bool?
        public var extraFields: JSONObject

        public init(target: String, description: String? = nil, update: JSONValue? = nil,
                    copy: String? = nil, remove: Bool? = nil, extraFields: JSONObject = JSONObject()) {
            self.target = target
            self.description = description
            self.update = update
            self.copy = copy
            self.remove = remove
            self.extraFields = extraFields
        }

        /// Per spec, `remove: true` makes update/copy inert.
        public var isRemoval: Bool { remove == true }
    }

    public init(overlay: String = OverlayDocument.supportedVersion,
                info: Info,
                extends: String? = nil,
                actions: [Action] = [],
                extraFields: JSONObject = JSONObject()) {
        self.overlay = overlay
        self.info = info
        self.extends = extends
        self.actions = actions
        self.extraFields = extraFields
    }

    public static func empty(title: String) -> OverlayDocument {
        OverlayDocument(info: Info(title: title, version: "1.0.0"))
    }

    // MARK: Validation

    public enum ValidationError: Error, Equatable, CustomStringConvertible {
        case missingField(String)
        case wrongType(field: String, expected: String)
        case mutuallyExclusive(String)
        case invalidRemoveValue
        case emptyTarget(actionIndex: Int)

        public var description: String {
            switch self {
            case .missingField(let f): return "Overlay is missing required field '\(f)'"
            case .wrongType(let f, let t): return "Overlay field '\(f)' must be \(t)"
            case .mutuallyExclusive(let m): return "Overlay action invalid: \(m)"
            case .invalidRemoveValue: return "Overlay action 'remove' must be boolean true when present"
            case .emptyTarget(let i): return "Overlay action \(i) has an empty target"
            }
        }
    }

    public func validate() throws {
        if overlay.isEmpty { throw ValidationError.missingField("overlay") }
        if info.title.isEmpty { throw ValidationError.missingField("info.title") }
        if info.version.isEmpty { throw ValidationError.missingField("info.version") }
        for (i, action) in actions.enumerated() {
            if action.target.isEmpty { throw ValidationError.emptyTarget(actionIndex: i) }
            if action.update != nil && action.copy != nil {
                throw ValidationError.mutuallyExclusive("action \(i) has both 'update' and 'copy'")
            }
            if let remove = action.remove, remove != true {
                throw ValidationError.invalidRemoveValue
            }
            if action.update == nil && action.copy == nil && action.remove != true {
                // Spec allows a target-only action (no-op); keep it, but it is inert.
            }
        }
    }

    // MARK: Parsing / serialization (lossless)

    public static func parse(_ value: JSONValue) throws -> OverlayDocument {
        guard let obj = value.objectValue else {
            throw ValidationError.wrongType(field: "(root)", expected: "an object")
        }
        guard let overlay = obj["overlay"]?.stringValue else { throw ValidationError.missingField("overlay") }
        guard let infoObj = obj["info"]?.objectValue else { throw ValidationError.missingField("info") }
        guard let title = infoObj["title"]?.stringValue else { throw ValidationError.missingField("info.title") }
        guard let version = infoObj["version"]?.stringValue else { throw ValidationError.missingField("info.version") }

        var infoExtra = infoObj
        infoExtra.remove("title"); infoExtra.remove("version")

        var actions: [Action] = []
        if let actionsValue = obj["actions"] {
            guard let items = actionsValue.arrayValue else {
                throw ValidationError.wrongType(field: "actions", expected: "an array")
            }
            for item in items {
                guard let a = item.objectValue else {
                    throw ValidationError.wrongType(field: "actions[]", expected: "objects")
                }
                guard let target = a["target"]?.stringValue else { throw ValidationError.missingField("actions[].target") }
                var extra = a
                extra.remove("target"); extra.remove("description"); extra.remove("update")
                extra.remove("copy"); extra.remove("remove")
                var remove: Bool? = nil
                if let r = a["remove"] {
                    guard let b = r.boolValue else { throw ValidationError.invalidRemoveValue }
                    remove = b
                }
                actions.append(Action(
                    target: target,
                    description: a["description"]?.stringValue,
                    update: a["update"],
                    copy: a["copy"]?.stringValue,
                    remove: remove,
                    extraFields: extra
                ))
            }
        }

        var extra = obj
        extra.remove("overlay"); extra.remove("info"); extra.remove("extends"); extra.remove("actions")

        let doc = OverlayDocument(
            overlay: overlay,
            info: Info(title: title, version: version, extraFields: infoExtra),
            extends: obj["extends"]?.stringValue,
            actions: actions,
            extraFields: extra
        )
        try doc.validate()
        return doc
    }

    public static func parseJSON(_ text: String) throws -> OverlayDocument {
        try parse(try JSONValue.parse(text))
    }

    public static func parseYAML(_ text: String) throws -> OverlayDocument {
        try parse(try YAMLBridge.parse(text))
    }

    public func toJSONValue() -> JSONValue {
        var infoObj = info.extraFields
        infoObj.set("title", .string(info.title))
        infoObj.set("version", .string(info.version))

        var root = extraFields
        root.set("overlay", .string(overlay))
        root.set("info", .object(infoObj))
        if let extends { root.set("extends", .string(extends)) }

        var actionValues: [JSONValue] = []
        for action in actions {
            var a = action.extraFields
            a.set("target", .string(action.target))
            if let description = action.description { a.set("description", .string(description)) }
            if let update = action.update { a.set("update", update) }
            if let copy = action.copy { a.set("copy", .string(copy)) }
            if let remove = action.remove { a.set("remove", .bool(remove)) }
            actionValues.append(.object(a))
        }
        root.set("actions", .array(actionValues))
        return .object(root)
    }

    public func serializedJSON(pretty: Bool = true) -> String {
        toJSONValue().serialized(pretty: pretty)
    }

    public func serializedYAML() throws -> String {
        try YAMLBridge.serialize(toJSONValue())
    }
}