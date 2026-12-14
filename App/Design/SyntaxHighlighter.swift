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
    static func highlight(_ text: String, language: SyntaxLanguage, fontSize: CGFloat = 11) -> AttributedString {
        var attributed = AttributedString(text)
        attributed.font = .system(size: fontSize, design: .monospaced)
        let bold = Font.system(size: fontSize, weight: .semibold, design: .monospaced)
        switch language {
        case .json: highlightJSON(text, into: &attributed, bold: bold)
        case .yaml: highlightYAML(text, into: &attributed, bold: bold)
        case .xml: highlightXML(text, into: &attributed)
        case .plain: break
        }
        return attributed
    }

    // MARK: Palette (Xcode's Default theme, light / dark)

    /// Object keys and YAML keys (Xcode: "Other Properties").
    static let keyColor = dynamic(light: 0x326D74, dark: 0x67B7A4)
    static let stringColor = dynamic(light: 0xC41A16, dark: 0xFC6A5D)
    static let numberColor = dynamic(light: 0x1C00CF, dark: 0xD0BF69)
    /// `true`, `false`, `null` (Xcode: "Keywords", bold).
    static let literalColor = dynamic(light: 0x9B2393, dark: 0xFC5FA3)
    static let tagColor = dynamic(light: 0x0B4F79, dark: 0x5DD8FF)
    static let attributeColor = dynamic(light: 0x815F03, dark: 0xBF8555)
    static let commentColor = dynamic(light: 0x5D6C79, dark: 0x6C7986)
    static let punctuationColor = Color.secondary

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }

    private static func paint(_ attributed: inout AttributedString, _ range: Range<String.Index>, _ color: Color,
                              bold: Font? = nil) {
        guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
              let upper = AttributedString.Index(range.upperBound, within: attributed) else { return }
        attributed[lower..<upper].foregroundColor = color
        if let bold { attributed[lower..<upper].font = bold }
    }

    // MARK: JSON

    private static func highlightJSON(_ text: String, into attributed: inout AttributedString, bold: Font) {
        // UTF-16 code units, so offsets match `String.Index(utf16Offset:)` even with
        // emoji (scalars would shift every color after one). JSON's syntax is ASCII.
        let scalars = Array(text.utf16)
        var i = 0
        func index(_ offset: Int) -> String.Index {
            String.Index(utf16Offset: offset, in: text)
        }
        func ch(_ c: Character) -> UInt16 { UInt16(c.asciiValue!) }
        while i < scalars.count {
            let c = scalars[i]
            if c == ch("\"") {
                let start = i
                i += 1
                while i < scalars.count {
                    if scalars[i] == ch("\\") { i += 2; continue }
                    if scalars[i] == ch("\"") { i += 1; break }
                    i += 1
                }
                // Key if the next non-space character is a colon.
                var j = i
                while j < scalars.count, scalars[j] == ch(" ") || scalars[j] == ch("\t") || scalars[j] == ch("\n") || scalars[j] == ch("\r") { j += 1 }
                let isKey = j < scalars.count && scalars[j] == ch(":")
                paint(&attributed, index(start)..<index(min(i, scalars.count)), isKey ? keyColor : stringColor)
            } else if c == ch("-") || (c >= ch("0") && c <= ch("9")) {
                let start = i
                while i < scalars.count, isNumberScalar(scalars[i]) { i += 1 }
                paint(&attributed, index(start)..<index(i), numberColor)
            } else if c == ch("t") || c == ch("f") || c == ch("n") {
                let start = i
                while i < scalars.count, scalars[i] >= ch("a") && scalars[i] <= ch("z") { i += 1 }
                let word = String(decoding: scalars[start..<i], as: UTF16.self)
                if word == "true" || word == "false" || word == "null" {
                    paint(&attributed, index(start)..<index(i), literalColor, bold: bold)
                }
            } else if c == ch("{") || c == ch("}") || c == ch("[") || c == ch("]") || c == ch(":") || c == ch(",") {
                paint(&attributed, index(i)..<index(i + 1), punctuationColor)
                i += 1
            } else {
                i += 1
            }
        }
    }

    private static func isNumberScalar(_ s: UInt16) -> Bool {
        (s >= 0x30 && s <= 0x39) || s == 0x2E || s == 0x65 || s == 0x45 || s == 0x2B || s == 0x2D
    }

    // MARK: YAML (line-oriented)

    private static func highlightYAML(_ text: String, into attributed: inout AttributedString, bold: Font) {
        var offset = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let lineStart = offset
            let lineText = String(line)
            offset += line.count + 1
            let trimmed = lineText.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                paint(&attributed, text.index(text.startIndex, offsetBy: lineStart)..<text.index(text.startIndex, offsetBy: lineStart + line.count), commentColor)
                continue
            }
            // Comments after content.
            if let hash = lineText.firstIndex(of: "#") {
                let col = lineText.distance(from: lineText.startIndex, to: hash)
                paint(&attributed,
                      text.index(text.startIndex, offsetBy: lineStart + col)..<text.index(text.startIndex, offsetBy: lineStart + line.count),
                      commentColor)
            }
            // Key: indentation + name + colon.
            if let colon = lineText.firstIndex(of: ":") {
                let before = String(lineText[lineText.startIndex..<colon])
                let indent = before.prefix(while: { $0 == " " || $0 == "-" || $0 == " " })
                let name = before.dropFirst(indent.count)
                if !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." || $0 == "/" || $0 == "'" || $0 == "\"" }) {
                    let keyStart = lineStart + indent.count
                    paint(&attributed,
                          text.index(text.startIndex, offsetBy: keyStart)..<text.index(text.startIndex, offsetBy: lineStart + before.count),
                          keyColor)
                }
                // Scalar value after colon.
                let valueStart = lineText.distance(from: lineText.startIndex, to: colon) + 1
                let value = String(lineText.dropFirst(valueStart)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty, !value.hasPrefix("#") {
                    let vStart = lineStart + valueStart + (String(lineText.dropFirst(valueStart)).prefix(while: { $0 == " " }).count)
                    let (color, isBold) = yamlScalarColor(value)
                    paint(&attributed,
                          text.index(text.startIndex, offsetBy: vStart)..<text.index(text.startIndex, offsetBy: lineStart + line.count),
                          color, bold: isBold ? bold : nil)
                }
            }
        }
    }

    /// Every scalar gets a color, as in Xcode: unquoted text is a string too.
    private static func yamlScalarColor(_ value: String) -> (Color, bold: Bool) {
        if value == "true" || value == "false" || value == "null" || value == "~" { return (literalColor, true) }
        if Double(value) != nil { return (numberColor, false) }
        if value.hasPrefix("|") || value.hasPrefix(">") || value.hasPrefix("&") || value.hasPrefix("*") { return (punctuationColor, false) }
        return (stringColor, false)
    }

    // MARK: XML / HTML

    private static func highlightXML(_ text: String, into attributed: inout AttributedString) {
        var searchStart = text.startIndex
        while let open = text.range(of: "<", range: searchStart..<text.endIndex) {
            guard let close = text.range(of: ">", range: open.upperBound..<text.endIndex) else { break }
            let tagRange = open.lowerBound..<close.upperBound
            let tag = String(text[tagRange])
            if tag.hasPrefix("<!--") {
                if let end = text.range(of: "-->", range: open.lowerBound..<text.endIndex) {
                    paint(&attributed, open.lowerBound..<end.upperBound, commentColor)
                    searchStart = end.upperBound
                    continue
                }
            }
            paint(&attributed, tagRange, tagColor)
            // Attribute names and quoted values inside the tag.
            var cursor = open.upperBound
            let inner = text[open.upperBound..<close.lowerBound]
            var innerCursor = inner.startIndex
            while let quote = inner.range(of: "\"", range: innerCursor..<inner.endIndex) {
                guard let endQuote = inner.range(of: "\"", range: quote.upperBound..<inner.endIndex) else { break }
                // Attribute name = word before '=' preceding the quote.
                if let eq = inner.range(of: "=", options: .backwards, range: innerCursor..<quote.lowerBound) {
                    var nameStart = eq.lowerBound
                    while nameStart > inner.startIndex {
                        let prev = inner.index(before: nameStart)
                        let ch = inner[prev]
                        if ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == ":" {
                            nameStart = prev
                        } else { break }
                    }
                    paint(&attributed, nameStart..<eq.lowerBound, attributeColor)
                }
                paint(&attributed, quote.lowerBound..<endQuote.upperBound, stringColor)
                innerCursor = endQuote.upperBound
                cursor = endQuote.upperBound
            }
            _ = cursor
            searchStart = close.upperBound
        }
    }
}