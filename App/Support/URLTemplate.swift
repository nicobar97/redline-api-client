import Foundation

/// The URL field shows a request with its parameters and `{{variables}}` filled in, so
/// an edited URL has to be turned back into the template it came from before saving:
/// otherwise changing one word wrote every resolved value, secrets included, into the
/// Overlay.
enum URLTemplate {
    /// `edited` with the segments the user didn't touch put back as `template` has them.
    /// `resolved` is `template` as the field showed it. Segments are matched from both
    /// ends, so one inserted or removed in the middle keeps the rest.
    static func restoring(_ edited: String, template: String, resolved: String) -> String {
        if edited == resolved { return template }
        let raw = segments(template), shown = segments(resolved)
        // A value with a slash in it: the segments don't line up, keep what was typed.
        guard raw.count == shown.count else { return edited }
        var result = segments(edited)
        var head = 0
        while head < min(result.count, shown.count), result[head] == shown[head] {
            result[head] = raw[head]
            head += 1
        }
        var tail = 1
        while tail <= min(result.count, shown.count) - head,
              result[result.count - tail] == shown[shown.count - tail] {
            result[result.count - tail] = raw[raw.count - tail]
            tail += 1
        }
        return result.joined(separator: "/")
    }

    /// `text` with each secret's value replaced by its `{{name}}`. Values under four
    /// characters are left: they'd match ordinary text.
    static func namingSecrets(in text: String, secrets: [String: String]) -> String {
        var text = text
        for (name, value) in secrets.sorted(by: { ($0.value.count, $1.key) > ($1.value.count, $0.key) })
        where value.count >= 4 {
            text = text.replacingOccurrences(of: value, with: "{{\(name)}}")
            if let encoded = value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), encoded != value {
                text = text.replacingOccurrences(of: encoded, with: "{{\(name)}}")
            }
        }
        return text
    }

    private static func segments(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    }
}
