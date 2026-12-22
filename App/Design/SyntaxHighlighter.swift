import SwiftUI
import AppKit

/// Lightweight, dependency-free syntax highlighting for the formats an API client
/// actually shows: JSON, YAML, XML/HTML. Renders an AttributedString in the palette
/// of Xcode's Default theme, with separate light and dark values.
enum SyntaxLanguage: String {
    case json = "JSON"
    case yaml = "YAML"
    case xml = "XML"
    case plain = "Text"

    static func detect(contentType: String?, text: String) -> SyntaxLanguage {
        if let contentType {
            let ct = contentType.lowercased()
            if ct.contains("json") { return .json }
            if ct.contains("yaml") || ct.contains("yml") { return .yaml }
            if ct.contains("html") || ct.contains("xml") { return .xml }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") { return .json }
        if trimmed.hasPrefix("<") { return .xml }
        if trimmed.contains(": ") || trimmed.hasPrefix("---") { return .yaml }
        return .plain
    }
}

enum SyntaxHighlighter {
    /// One colored run, in UTF-16 offsets (what `NSString`, and so AppKit text, uses).
    struct Token: Sendable, Equatable {
        enum Kind: Sendable { case key, string, number, literal, tag, attribute, comment, punctuation }
        var kind: Kind
        var range: NSRange
    }

    static func tokens(_ text: String, language: SyntaxLanguage) -> [Token] {
        let units = Array(text.utf16)
        switch language {
        case .json: return json(units)
        case .yaml: return yaml(units)
        case .xml: return xml(units)
        case .plain: return []
        }
    }

    /// For small texts shown in SwiftUI; a response body colors its tokens in `CodeTextView`.
    static func highlight(_ text: String, language: SyntaxLanguage, fontSize: CGFloat = 11) -> AttributedString {
        var attributed = AttributedString(text)
        attributed.font = .system(size: fontSize, design: .monospaced)
        let bold = Font.system(size: fontSize, weight: .semibold, design: .monospaced)
        for token in tokens(text, language: language) {
            guard let range = Range(token.range, in: text), let bounds = Range(range, in: attributed) else { continue }
            attributed[bounds].foregroundColor = Color(nsColor: color(token.kind))
            if token.kind == .literal { attributed[bounds].font = bold }
        }
        return attributed
    }

    // MARK: Palette (Xcode's Default theme, light / dark)

    static func color(_ kind: Token.Kind) -> NSColor {
        switch kind {
        case .key: keyColor
        case .string: stringColor
        case .number: numberColor
        case .literal: literalColor
        case .tag: tagColor
        case .attribute: attributeColor
        case .comment: commentColor
        case .punctuation: .secondaryLabelColor
        }
    }

    /// Object keys and YAML keys (Xcode: "Other Properties").
    private static let keyColor = dynamic(light: 0x326D74, dark: 0x67B7A4)
    private static let stringColor = dynamic(light: 0xC41A16, dark: 0xFC6A5D)
    private static let numberColor = dynamic(light: 0x1C00CF, dark: 0xD0BF69)
    /// `true`, `false`, `null` (Xcode: "Keywords", bold).
    private static let literalColor = dynamic(light: 0x9B2393, dark: 0xFC5FA3)
    private static let tagColor = dynamic(light: 0x0B4F79, dark: 0x5DD8FF)
    private static let attributeColor = dynamic(light: 0x815F03, dark: 0xBF8555)
    private static let commentColor = dynamic(light: 0x5D6C79, dark: 0x6C7986)

    private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
    }

    // MARK: Scanning (one pass over the UTF-16 units; the syntax itself is ASCII)

    private static func ch(_ c: Unicode.Scalar) -> UInt16 { UInt16(c.value) }

    private static func token(_ kind: Token.Kind, _ start: Int, _ end: Int) -> Token {
        Token(kind: kind, range: NSRange(location: start, length: end - start))
    }

    private static func isBlank(_ c: UInt16) -> Bool { c == 0x20 || c == 0x09 || c == 0x0D }

    private static func isDigit(_ c: UInt16) -> Bool { c >= 0x30 && c <= 0x39 }

    private static func json(_ s: [UInt16]) -> [Token] {
        var tokens: [Token] = []
        var i = 0
        while i < s.count {
            let c = s[i], start = i
            if c == ch("\"") {
                i += 1
                while i < s.count {
                    if s[i] == ch("\\") { i += 2; continue }
                    i += 1
                    if s[i - 1] == ch("\"") { break }
                }
                i = min(i, s.count)
                // A key if the next non-space character is a colon.
                var j = i
                while j < s.count, isBlank(s[j]) || s[j] == 0x0A { j += 1 }
                tokens.append(token(j < s.count && s[j] == ch(":") ? .key : .string, start, i))
            } else if c == ch("-") || isDigit(c) {
                while i < s.count, isDigit(s[i]) || [0x2E, 0x65, 0x45, 0x2B, 0x2D].contains(s[i]) { i += 1 }
                tokens.append(token(.number, start, i))
            } else if c >= ch("a"), c <= ch("z") {
                while i < s.count, s[i] >= ch("a"), s[i] <= ch("z") { i += 1 }
                if ["true", "false", "null"].contains(String(decoding: s[start..<i], as: UTF16.self)) {
                    tokens.append(token(.literal, start, i))
                }
            } else {
                i += 1
                if [ch("{"), ch("}"), ch("["), ch("]"), ch(":"), ch(",")].contains(c) {
                    tokens.append(token(.punctuation, start, i))
                }
            }
        }
        return tokens
    }

    /// Line by line. (It used to find each line by counting characters from the start
    /// of the text, which took minutes on a large document.)
    private static func yaml(_ s: [UInt16]) -> [Token] {
        var tokens: [Token] = []
        var line = 0
        while line < s.count {
            var end = line
            while end < s.count, s[end] != 0x0A { end += 1 }
            yamlLine(s, line, end, &tokens)
            line = end + 1
        }
        return tokens
    }

    private static func yamlLine(_ s: [UInt16], _ lineStart: Int, _ lineEnd: Int, _ tokens: inout [Token]) {
        var start = lineStart, end = lineEnd
        // A comment starts at a `#` outside quotes, first on the line or after a space.
        var quote: UInt16?
        for i in start..<end {
            if let open = quote {
                if s[i] == open { quote = nil }
            } else if s[i] == ch("\"") || s[i] == ch("'") {
                if i == start || isBlank(s[i - 1]) || s[i - 1] == ch("[") || s[i - 1] == ch(",") { quote = s[i] }
            } else if s[i] == ch("#"), i == start || isBlank(s[i - 1]) {
                tokens.append(token(.comment, i, end))
                end = i
                break
            }
        }
        while start < end, isBlank(s[start]) || (s[start] == ch("-") && (start + 1 >= end || isBlank(s[start + 1]))) { start += 1 }
        while end > start, isBlank(s[end - 1]) { end -= 1 }
        guard start < end else { return }
        // A key ends at a colon followed by a space or the end of the line.
        var valueStart = start
        quote = nil
        for i in start..<end {
            if let open = quote {
                if s[i] == open { quote = nil }
            } else if i == start, s[i] == ch("\"") || s[i] == ch("'") {
                quote = s[i]
            } else if s[i] == ch(":"), i + 1 == end || isBlank(s[i + 1]) {
                tokens.append(token(.key, start, i))
                valueStart = i + 1
                break
            }
        }
        while valueStart < end, isBlank(s[valueStart]) { valueStart += 1 }
        guard valueStart < end else { return }
        tokens.append(token(yamlScalar(String(decoding: s[valueStart..<end], as: UTF16.self)), valueStart, end))
    }

    /// Every scalar gets a color, as in Xcode: unquoted text is a string too.
    private static func yamlScalar(_ value: String) -> Token.Kind {
        if ["true", "false", "null", "~"].contains(value) { return .literal }
        if Double(value) != nil { return .number }
        if let first = value.first, "|>&*".contains(first) { return .punctuation }
        return .string
    }

    private static func xml(_ s: [UInt16]) -> [Token] {
        var tokens: [Token] = []
        func matches(_ text: StaticString, at i: Int) -> Bool {
            i + text.utf8CodeUnitCount <= s.count
                && (0..<text.utf8CodeUnitCount).allSatisfy { s[i + $0] == UInt16(text.utf8Start[$0]) }
        }
        func isName(_ c: UInt16) -> Bool {
            isDigit(c) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c > 0x7F
                || [ch("-"), ch("_"), ch(":"), ch(".")].contains(c)
        }
        var i = 0
        while i < s.count {
            guard s[i] == ch("<") else { i += 1; continue }
            let start = i
            if matches("<!--", at: i) {
                while i < s.count, !matches("-->", at: i) { i += 1 }
                i = min(i + 3, s.count)
                tokens.append(token(.comment, start, i))
                continue
            }
            // The tag, then attribute names and quoted values over it.
            var inner: [Token] = []
            i += 1
            while i < s.count, s[i] != ch(">") {
                if s[i] == ch("\"") || s[i] == ch("'") {
                    let open = i
                    i += 1
                    while i < s.count, s[i] != s[open] { i += 1 }
                    i = min(i + 1, s.count)
                    inner.append(token(.string, open, i))
                } else if s[i] == ch("=") {
                    var name = i
                    while name > start + 1, isName(s[name - 1]) { name -= 1 }
                    if name < i { inner.append(token(.attribute, name, i)) }
                    i += 1
                } else {
                    i += 1
                }
            }
            i = min(i + 1, s.count)
            tokens.append(token(.tag, start, i))
            tokens += inner
        }
        return tokens
    }
}
