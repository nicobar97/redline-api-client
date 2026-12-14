import Foundation

/// Path parameter syntax support: OpenAPI `{name}` and Postman-style `:name`.
/// Both forms are recognized for runtime substitution; the contract itself is
/// never rewritten — this is execution-time behavior only.
public enum PathSyntax {
    /// `{name}` tokens, in order of appearance (deduplicated). `{{name}}` is a
    /// variable placeholder, not a path parameter, and is skipped.
    public static func braceParameterNames(in path: String) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        let pattern = #"(?<!\{)\{([A-Za-z_][A-Za-z0-9_\-]*)\}(?!\})"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(path.startIndex..<path.endIndex, in: path)
        for match in regex.matches(in: path, range: range) {
            if let r = Range(match.range(at: 1), in: path) {
                let name = String(path[r])
                if seen.insert(name).inserted { names.append(name) }
            }
        }
        return names
    }

    /// `:name` tokens (Postman style). A colon starts a parameter at the beginning
    /// of the path or after '/', and the name runs until a non-name character.
    public static func colonParameterNames(in path: String) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        let scalars = Array(path.unicodeScalars)
        var i = 0
        while i < scalars.count {
            if scalars[i] == ":" && (i == 0 || scalars[i - 1] == "/") {
                var j = i + 1
                let start = j
                while j < scalars.count && isNameScalar(scalars[j]) { j += 1 }
                if j > start {
                    let name = String(String.UnicodeScalarView(scalars[start..<j]))
                    if seen.insert(name).inserted { names.append(name) }
                }
                i = j
            } else {
                i += 1
            }
        }
        return names
    }

    /// All path parameter names, both syntaxes, in order of appearance.
    public static func parameterNames(in path: String) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        // Merge by position: scan braces and colons together via a simple walk.
        for name in braceParameterNames(in: path) + colonParameterNames(in: path) {
            if seen.insert(name).inserted { names.append(name) }
        }
        return names
    }

    /// Replace `:name` with a value, respecting name boundaries (`:id` must not
    /// match the prefix of `:idLong`).
    public static func replacingColonParameter(_ name: String, with value: String, in path: String) -> String {
        let pattern = ":\(NSRegularExpression.escapedPattern(for: name))(?![A-Za-z0-9_\\-])"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return path }
        let range = NSRange(path.startIndex..<path.endIndex, in: path)
        return regex.stringByReplacingMatches(in: path, range: range,
                                              withTemplate: NSRegularExpression.escapedTemplate(for: value))
    }

    /// Replace `{name}` with a value, leaving `{{name}}` variable placeholders intact.
    public static func replacingBraceParameter(_ name: String, with value: String, in path: String) -> String {
        let pattern = "(?<!\\{)\\{\(NSRegularExpression.escapedPattern(for: name))\\}(?!\\})"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return path }
        let range = NSRange(path.startIndex..<path.endIndex, in: path)
        return regex.stringByReplacingMatches(in: path, range: range,
                                              withTemplate: NSRegularExpression.escapedTemplate(for: value))
    }

    static func isNameScalar(_ s: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(s) || ("A"..."Z").contains(s) || ("0"..."9").contains(s) || s == "_" || s == "-"
    }
}