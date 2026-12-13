import SwiftUI

/// Lightweight, dependency-free syntax highlighting for the formats an API client
/// actually shows: JSON, YAML, XML/HTML. Renders an AttributedString with semantic
/// colors so light/dark mode both stay correct.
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
        switch language {
        case .json: highlightJSON(text, into: &attributed)
        case .yaml: highlightYAML(text, into: &attributed)
        case .xml: highlightXML(text, into: &attributed)
        case .plain: break
        }
        return attributed
    }

    // MARK: Palette (semantic, adapts to appearance)

    static let keyColor = Color.purple
    static let stringColor = Color.green
    static let numberColor = Color.orange
    static let literalColor = Color.blue
    static let tagColor = Color.blue
    static let commentColor = Color.secondary
    static let punctuationColor = Color.secondary

    private static func paint(_ attributed: inout AttributedString, _ range: Range<String.Index>, _ color: Color) {
        guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
              let upper = AttributedString.Index(range.upperBound, within: attributed) else { return }
        attributed[lower..<upper].foregroundColor = color
    }

    // MARK: JSON

    private static func highlightJSON(_ text: String, into attributed: inout AttributedString) {
        let scalars = Array(text.unicodeScalars)
        var i = 0
        func index(_ offset: Int) -> String.Index {
            String.Index(utf16Offset: offset, in: text)
        }
        while i < scalars.count {
            let c = scalars[i]
            if c == "\"" {
                let start = i
                i += 1
                while i < scalars.count {
                    if scalars[i] == "\\" { i += 2; continue }
                    if scalars[i] == "\"" { i += 1; break }
                    i += 1
                }
                // Key if the next non-space character is a colon.
                var j = i
                while j < scalars.count, scalars[j] == " " || scalars[j] == "\t" || scalars[j] == "\n" || scalars[j] == "\r" { j += 1 }
                let isKey = j < scalars.count && scalars[j] == ":"
                paint(&attributed, index(start)..<index(min(i, scalars.count)), isKey ? keyColor : stringColor)
            } else if c == "-" || (c >= "0" && c <= "9") {
                let start = i
                while i < scalars.count, isNumberScalar(scalars[i]) { i += 1 }
                paint(&attributed, index(start)..<index(i), numberColor)
            } else if c == "t" || c == "f" || c == "n" {
                let start = i
                while i < scalars.count, scalars[i] >= "a" && scalars[i] <= "z" { i += 1 }
                let word = String(String.UnicodeScalarView(scalars[start..<i]))
                if word == "true" || word == "false" || word == "null" {
                    paint(&attributed, index(start)..<index(i), literalColor)
                }
            } else if c == "{" || c == "}" || c == "[" || c == "]" || c == ":" || c == "," {
                paint(&attributed, index(i)..<index(i + 1), punctuationColor)
                i += 1
            } else {
                i += 1
            }
        }
    }

    private static func isNumberScalar(_ s: Unicode.Scalar) -> Bool {
        (s >= "0" && s <= "9") || s == "." || s == "e" || s == "E" || s == "+" || s == "-"
    }

    // MARK: YAML (line-oriented)

    private static func highlightYAML(_ text: String, into attributed: inout AttributedString) {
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
                    let color: Color? = yamlScalarColor(value)
                    if let color {
                        paint(&attributed,
                              text.index(text.startIndex, offsetBy: vStart)..<text.index(text.startIndex, offsetBy: lineStart + line.count),
                              color)
                    }
                }
            }
        }
    }

    private static func yamlScalarColor(_ value: String) -> Color? {
        if value.hasPrefix("\"") || value.hasPrefix("'") { return stringColor }
        if value == "true" || value == "false" || value == "null" || value == "~" { return literalColor }
        if Double(value) != nil { return numberColor }
        return nil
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
                    paint(&attributed, nameStart..<eq.lowerBound, keyColor)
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