import Foundation

// MARK: - Address model

/// A concrete location of a node inside a JSON tree. JSONPath queries return nodes
/// together with their addresses so the Overlay engine can mutate precisely, and so
/// diagnostics can report *where* a customization landed.
public enum AddressStep: Hashable, Sendable, CustomStringConvertible {
    case key(String)
    case index(Int)

    public var description: String {
        switch self {
        case .key(let k): return "['\(k)']"
        case .index(let i): return "[\(i)]"
        }
    }
}

public typealias JSONAddress = [AddressStep]

public func formatAddress(_ address: JSONAddress) -> String {
    "$" + address.map(\.description).joined()
}

extension JSONValue {
    public func value(at address: JSONAddress) -> JSONValue? {
        var current = self
        for step in address {
            switch step {
            case .key(let k):
                guard let next = current[k] else { return nil }
                current = next
            case .index(let i):
                guard let next = current[i] else { return nil }
                current = next
            }
        }
        return current
    }

    /// Replace the node at `address`. Returns false if the address no longer resolves.
    @discardableResult
    public mutating func setValue(at address: JSONAddress, to newValue: JSONValue) -> Bool {
        guard let last = address.last else { self = newValue; return true }
        let parentAddress = address.dropLast()
        guard var parent = value(at: Array(parentAddress)) else { return false }
        switch (last, parent) {
        case (.key(let k), .object(var obj)):
            obj.set(k, newValue)
            parent = .object(obj)
        case (.index(let i), .array(var items)):
            guard items.indices.contains(i) else { return false }
            items[i] = newValue
            parent = .array(items)
        default:
            return false
        }
        if parentAddress.isEmpty { self = parent; return true }
        return setValue(at: Array(parentAddress), to: parent)
    }

    /// Changes the node at `address` in place. Unlike `value(at:)` + `setValue`, the
    /// containers above it aren't copied. False if the address doesn't resolve.
    @discardableResult
    mutating func modify(at address: ArraySlice<AddressStep>, _ change: (inout JSONValue) -> Void) -> Bool {
        guard let step = address.first else { change(&self); return true }
        let rest = address.dropFirst()
        var found = false
        // The payload is taken out of `self` first, so that it is uniquely referenced.
        switch (step, self) {
        case (.key(let key), .object(var object)):
            self = .null
            object.modify(key) { found = $0.modify(at: rest, change) }
            self = .object(object)
        case (.index(let index), .array(var items)):
            guard items.indices.contains(index) else { return false }
            self = .null
            found = items[index].modify(at: rest, change)
            self = .array(items)
        default: break
        }
        return found
    }

    /// Remove the node at `address` from its parent container.
    @discardableResult
    public mutating func removeValue(at address: JSONAddress) -> Bool {
        guard let last = address.last else { return false } // cannot remove root
        let parentAddress = Array(address.dropLast())
        guard var parent = value(at: parentAddress) else { return false }
        switch (last, parent) {
        case (.key(let k), .object(var obj)):
            guard obj.remove(k) != nil else { return false }
            parent = .object(obj)
        case (.index(let i), .array(var items)):
            guard items.indices.contains(i) else { return false }
            items.remove(at: i)
            parent = .array(items)
        default:
            return false
        }
        if parentAddress.isEmpty { self = parent; return true }
        return setValue(at: parentAddress, to: parent)
    }
}

// MARK: - Errors

public enum JSONPathError: Error, Equatable, CustomStringConvertible {
    case syntax(String)
    /// A syntactically valid RFC 9535 feature this implementation does not support yet.
    /// Must always surface as a diagnostic — never a silent no-op (brief §5).
    case unsupported(String)

    public var description: String {
        switch self {
        case .syntax(let m): return "Invalid JSONPath: \(m)"
        case .unsupported(let m): return "Unsupported JSONPath feature: \(m)"
        }
    }
}

// MARK: - AST

public struct JSONPathQuery: Sendable {
    public let segments: [Segment]
    public let source: String

    public enum Segment: Sendable {
        case child([Selector])
        case descendant([Selector])
    }

    public enum Selector: Sendable {
        case name(String)
        case wildcard
        case index(Int)
        case slice(start: Int?, end: Int?, step: Int?)
        case filter(FilterExpr)
    }

    public indirect enum FilterExpr: Sendable {
        case literal(JSONValue)
        case relativeQuery([Segment])   // @ ...
        case rootQuery(JSONPathQuery)   // $ ... inside filter
        case not(FilterExpr)
        case and(FilterExpr, FilterExpr)
        case or(FilterExpr, FilterExpr)
        case comparison(FilterExpr, ComparisonOp, FilterExpr)
        case function(name: String, args: [FilterExpr])
        case paren(FilterExpr)
    }

    public enum ComparisonOp: String, Sendable {
        case eq = "==", ne = "!=", lt = "<", le = "<=", gt = ">", ge = ">="
    }

    public func evaluate(on document: JSONValue) -> [(address: JSONAddress, value: JSONValue)] {
        var nodes: [(address: JSONAddress, value: JSONValue)] = [(address: [], value: document)]
        for segment in segments {
            nodes = Self.apply(segment, to: nodes, root: document)
        }
        // RFC 9535 union segments can revisit nodes; the Overlay engine needs each
        // node once. Dedupe by address, preserving first-seen (document) order.
        var seen = Set<JSONAddress>()
        return nodes.filter { seen.insert($0.address).inserted }
    }

    static func apply(_ segment: Segment, to nodes: [(address: JSONAddress, value: JSONValue)], root: JSONValue) -> [(address: JSONAddress, value: JSONValue)] {
        var result: [(address: JSONAddress, value: JSONValue)] = []
        for node in nodes {
            switch segment {
            case .child(let selectors):
                for selector in selectors { select(selector, from: node, root: root, into: &result) }
            case .descendant(let selectors):
                // Visit node and every descendant in pre-order; apply selectors at each.
                var stack: [(JSONAddress, JSONValue)] = [node]
                while let (addr, value) = stack.popLast() {
                    for selector in selectors { select(selector, from: (addr, value), root: root, into: &result) }
                    switch value {
                    case .object(let obj):
                        for entry in obj.entries.reversed() { stack.append((addr + [.key(entry.key)], entry.value)) }
                    case .array(let items):
                        for (i, item) in items.enumerated().reversed() { stack.append((addr + [.index(i)], item)) }
                    default: break
                    }
                }
            }
        }
        return result
    }

    static func select(_ selector: Selector, from node: (address: JSONAddress, value: JSONValue), root: JSONValue, into result: inout [(address: JSONAddress, value: JSONValue)]) {
        switch selector {
        case .name(let name):
            if case .object(let obj) = node.value, let v = obj[name] {
                result.append((node.address + [.key(name)], v))
            }
        case .wildcard:
            switch node.value {
            case .object(let obj):
                for entry in obj.entries { result.append((node.address + [.key(entry.key)], entry.value)) }
            case .array(let items):
                for (i, item) in items.enumerated() { result.append((node.address + [.index(i)], item)) }
            default: break
            }
        case .index(let i):
            if case .array(let items) = node.value {
                let normalized = i < 0 ? items.count + i : i
                if items.indices.contains(normalized) {
                    result.append((node.address + [.index(normalized)], items[normalized]))
                }
            }
        case .slice(let start, let end, let step):
            guard case .array(let items) = node.value else { return }
            let n = items.count
            // Clamped: past the array's length every step is the same, and adding a huge
            // one to an index would overflow.
            let stepValue = min(max(step ?? 1, -n - 1), n + 1)
            guard stepValue != 0 else { return }
            let lower = 0, upper = n
            func normalize(_ v: Int) -> Int { v < 0 ? max(n + v, 0) : min(v, n) }
            if stepValue > 0 {
                let s = start.map(normalize) ?? lower
                let e = end.map(normalize) ?? upper
                var i = s
                while i < e {
                    if i >= 0 && i < n { result.append((node.address + [.index(i)], items[i])) }
                    i += stepValue
                }
            } else {
                // RFC 9535 negative-step defaults and bounds.
                let s = start.map { $0 < 0 ? max(n + $0, -1) : min($0, n - 1) } ?? (n - 1)
                let e = end.map { $0 < 0 ? max(n + $0, -1) : min($0, n - 1) } ?? -1
                var i = s
                while i > e {
                    if i >= 0 && i < n { result.append((node.address + [.index(i)], items[i])) }
                    i += stepValue
                }
            }
        case .filter(let expr):
            switch node.value {
            case .object(let obj):
                for entry in obj.entries {
                    if FilterEvaluator(expr: expr, root: root, current: entry.value).isTrue() {
                        result.append((node.address + [.key(entry.key)], entry.value))
                    }
                }
            case .array(let items):
                for (i, item) in items.enumerated() {
                    if FilterEvaluator(expr: expr, root: root, current: item).isTrue() {
                        result.append((node.address + [.index(i)], item))
                    }
                }
            default: break
            }
        }
    }
}

// MARK: - Filter evaluation

/// RFC 9535 filter semantics: three-valued logic (true / false / Nothing).
struct FilterEvaluator {
    let expr: JSONPathQuery.FilterExpr
    let root: JSONValue
    let current: JSONValue

    enum Result {
        case logical(Bool)
        case value(JSONValue)
        case nodes([(address: JSONAddress, value: JSONValue)])
        case nothing
    }

    func isTrue() -> Bool {
        switch evaluate(expr) {
        case .logical(let b): return b
        case .nodes(let nodes): return !nodes.isEmpty   // existence test
        case .value: return true                        // value existence (incl. null)
        case .nothing: return false
        }
    }

    func evaluate(_ e: JSONPathQuery.FilterExpr) -> Result {
        switch e {
        case .literal(let v): return .value(v)
        case .relativeQuery(let segments):
            return .nodes(Self.run(segments: segments, from: current, root: root))
        case .rootQuery(let q):
            return .nodes(q.evaluate(on: root))
        case .paren(let inner): return evaluate(inner)
        case .not(let inner):
            switch evaluate(inner) {
            case .logical(let b): return .logical(!b)
            case .nodes(let n): return .logical(n.isEmpty)
            case .value: return .logical(false)
            case .nothing: return .logical(true)
            }
        case .and(let l, let r):
            let lb = truth(evaluate(l)); let rb = truth(evaluate(r))
            return .logical(lb && rb)
        case .or(let l, let r):
            let lb = truth(evaluate(l)); let rb = truth(evaluate(r))
            return .logical(lb || rb)
        case .comparison(let l, let op, let r):
            return .logical(compare(evaluate(l), op, evaluate(r)))
        case .function(let name, let args):
            return function(name, args)
        }
    }

    func truth(_ r: Result) -> Bool {
        switch r {
        case .logical(let b): return b
        case .nodes(let n): return !n.isEmpty
        case .value: return true
        case .nothing: return false
        }
    }

    func singularValue(_ r: Result) -> JSONValue? {
        switch r {
        case .value(let v): return v
        case .nodes(let n): return n.count == 1 ? n[0].value : nil
        default: return nil
        }
    }

    func compare(_ l: Result, _ op: JSONPathQuery.ComparisonOp, _ r: Result) -> Bool {
        // Existence comparisons: Nothing == Nothing is true; Nothing vs anything else false.
        // `<=` and `>=` hold whenever `==` does (RFC 9535 §2.3.5.2.2).
        let lv = singularValue(l)
        let rv = singularValue(r)
        let lNothing = isNothing(l), rNothing = isNothing(r)
        if lNothing || rNothing {
            switch op {
            case .eq, .le, .ge: return lNothing && rNothing
            case .ne: return !(lNothing && rNothing)
            default: return false
            }
        }
        guard let a = lv, let b = rv else { return op == .ne }
        switch op {
        case .eq: return jsonEqual(a, b)
        case .ne: return !jsonEqual(a, b)
        case .lt, .le, .gt, .ge:
            if case .number(let na) = a, case .number(let nb) = b,
               let da = Double(na), let db = Double(nb) {
                switch op { case .lt: return da < db; case .le: return da <= db; case .gt: return da > db; default: return da >= db }
            }
            if case .string(let sa) = a, case .string(let sb) = b {
                switch op { case .lt: return sa < sb; case .le: return sa <= sb; case .gt: return sa > sb; default: return sa >= sb }
            }
            return (op == .le || op == .ge) && jsonEqual(a, b)
        }
    }

    func isNothing(_ r: Result) -> Bool {
        switch r {
        case .nothing: return true
        case .nodes(let n): return n.isEmpty
        default: return false
        }
    }

    func jsonEqual(_ a: JSONValue, _ b: JSONValue) -> Bool {
        // RFC 9535: numbers compare by mathematical value, objects regardless of member order.
        a.semanticallyEquals(b)
    }

    func function(_ name: String, _ args: [JSONPathQuery.FilterExpr]) -> Result {
        switch name {
        case "length":
            guard args.count == 1, let v = singularValue(evaluate(args[0])) else { return .nothing }
            switch v {
            case .string(let s): return .value(.number(String(s.unicodeScalars.count)))
            case .array(let a): return .value(.number(String(a.count)))
            case .object(let o): return .value(.number(String(o.count)))
            default: return .nothing
            }
        case "count":
            guard args.count == 1 else { return .nothing }
            if case .nodes(let n) = evaluate(args[0]) { return .value(.number(String(n.count))) }
            return .nothing
        case "value":
            guard args.count == 1 else { return .nothing }
            if case .nodes(let n) = evaluate(args[0]), n.count == 1 { return .value(n[0].value) }
            return .nothing
        default:
            return .nothing
        }
    }

    static func run(segments: [JSONPathQuery.Segment], from node: JSONValue, root: JSONValue) -> [(address: JSONAddress, value: JSONValue)] {
        var nodes: [(address: JSONAddress, value: JSONValue)] = [(address: [], value: node)]
        for segment in segments { nodes = JSONPathQuery.apply(segment, to: nodes, root: root) }
        return nodes
    }
}

// MARK: - Parser

extension JSONPathQuery {
    public static func parse(_ query: String) throws -> JSONPathQuery {
        var parser = JSONPathParser(scalars: Array(query.unicodeScalars), source: query)
        return try parser.parseQuery()
    }
}

private struct JSONPathParser {
    let scalars: [Unicode.Scalar]
    let source: String
    var pos = 0

    init(scalars: [Unicode.Scalar], source: String) {
        self.scalars = scalars
        self.source = source
    }

    mutating func parseQuery() throws -> JSONPathQuery {
        skipWS()
        guard peek() == "$" else { throw JSONPathError.syntax("query must start with '$'") }
        pos += 1
        let segments = try parseSegments()
        skipWS()
        guard pos == scalars.count else { throw JSONPathError.syntax("unexpected trailing characters") }
        return JSONPathQuery(segments: segments, source: source)
    }

    mutating func parseSegments() throws -> [JSONPathQuery.Segment] {
        var segments: [JSONPathQuery.Segment] = []
        while true {
            skipWS()
            guard let c = peek() else { break }
            if c == "." {
                pos += 1
                if peek() == "." {
                    pos += 1
                    segments.append(.descendant(try parseDescendantSelectors()))
                } else {
                    segments.append(.child([try parseDotSelector()]))
                }
            } else if c == "[" {
                segments.append(.child(try parseBracketSelectors()))
            } else {
                break
            }
        }
        return segments
    }

    mutating func parseDescendantSelectors() throws -> [JSONPathQuery.Selector] {
        skipWS()
        switch peek() {
        case "[": return try parseBracketSelectors()
        case "*": pos += 1; return [.wildcard]
        default: return [.name(try parseMemberName())]
        }
    }

    mutating func parseDotSelector() throws -> JSONPathQuery.Selector {
        skipWS()
        if peek() == "*" { pos += 1; return .wildcard }
        return .name(try parseMemberName())
    }

    mutating func parseMemberName() throws -> String {
        let start = pos
        while let c = peek() {
            if c.isASCII {
                if ("a"..."z").contains(c) || ("A"..."Z").contains(c) || ("0"..."9").contains(c) || c == "_" || c == "-" {
                    pos += 1
                } else { break }
            } else if c.value >= 0x80 {
                pos += 1 // RFC 9535 allows non-ASCII name characters
            } else { break }
        }
        guard pos > start else { throw JSONPathError.syntax("expected member name") }
        return String(String.UnicodeScalarView(scalars[start..<pos]))
    }

    mutating func parseBracketSelectors() throws -> [JSONPathQuery.Selector] {
        pos += 1 // [
        var selectors: [JSONPathQuery.Selector] = []
        while true {
            skipWS()
            selectors.append(try parseSelector())
            skipWS()
            switch peek() {
            case ",": pos += 1
            case "]": pos += 1; return selectors
            default: throw JSONPathError.syntax("expected ',' or ']' in bracket selection")
            }
        }
    }

    mutating func parseSelector() throws -> JSONPathQuery.Selector {
        skipWS()
        guard let c = peek() else { throw JSONPathError.syntax("unterminated bracket") }
        switch c {
        case "*": pos += 1; return .wildcard
        case "'", "\"": return .name(try parseQuotedString(quote: c))
        case "?":
            pos += 1
            skipWS()
            let expr = try parseFilterExpr()
            return .filter(expr)
        case ":", "-", "0"..."9":
            return try parseIndexOrSlice()
        default:
            throw JSONPathError.syntax("unexpected character '\(c)' in selector")
        }
    }

    mutating func parseIndexOrSlice() throws -> JSONPathQuery.Selector {
        var first: Int? = nil
        if peek() != ":" { first = try parseInt() }
        skipWS()
        if peek() != ":" {
            guard let first else { throw JSONPathError.syntax("expected index") }
            return .index(first)
        }
        pos += 1 // :
        skipWS()
        var end: Int? = nil
        if let c = peek(), c == "-" || ("0"..."9").contains(c) { end = try parseInt() }
        skipWS()
        var step: Int? = nil
        if peek() == ":" {
            pos += 1
            skipWS()
            if let c = peek(), c == "-" || ("0"..."9").contains(c) { step = try parseInt() }
        }
        return .slice(start: first, end: end, step: step)
    }

    mutating func parseInt() throws -> Int {
        let start = pos
        if peek() == "-" { pos += 1 }
        guard let c = peek(), ("0"..."9").contains(c) else { throw JSONPathError.syntax("expected integer") }
        while let c = peek(), ("0"..."9").contains(c) { pos += 1 }
        let text = String(String.UnicodeScalarView(scalars[start..<pos]))
        guard let value = Int(text) else { throw JSONPathError.syntax("integer out of range: \(text)") }
        return value
    }

    mutating func parseQuotedString(quote: Unicode.Scalar) throws -> String {
        pos += 1
        var result = ""
        while let c = peek() {
            pos += 1
            if c == quote { return result }
            if c == "\\" {
                guard let esc = peek() else { throw JSONPathError.syntax("unterminated escape") }
                pos += 1
                switch esc {
                case "n": result.append("\n")
                case "r": result.append("\r")
                case "t": result.append("\t")
                case "b": result.append("\u{08}")
                case "f": result.append("\u{0C}")
                case "\\": result.append("\\")
                case "/": result.append("/")
                case "'": result.append("'")
                case "\"": result.append("\"")
                case "u":
                    var value = 0
                    for _ in 0..<4 {
                        guard let h = peek(), let d = hexDigit(h) else { throw JSONPathError.syntax("invalid \\u escape") }
                        pos += 1
                        value = value * 16 + d
                    }
                    if (0xD800...0xDBFF).contains(value) {
                        guard peek() == "\\", scalars.count > pos + 1, scalars[pos + 1] == "u" else {
                            throw JSONPathError.syntax("expected low surrogate")
                        }
                        pos += 2
                        var lo = 0
                        for _ in 0..<4 {
                            guard let h = peek(), let d = hexDigit(h) else { throw JSONPathError.syntax("invalid \\u escape") }
                            pos += 1
                            lo = lo * 16 + d
                        }
                        guard (0xDC00...0xDFFF).contains(lo),
                              let scalar = Unicode.Scalar(0x10000 + ((value - 0xD800) << 10) + (lo - 0xDC00)) else {
                            throw JSONPathError.syntax("invalid surrogate pair")
                        }
                        result.unicodeScalars.append(scalar)
                    } else {
                        guard let scalar = Unicode.Scalar(value) else { throw JSONPathError.syntax("invalid \\u escape") }
                        result.unicodeScalars.append(scalar)
                    }
                default: throw JSONPathError.syntax("invalid escape '\\\(esc)'")
                }
            } else {
                result.unicodeScalars.append(c)
            }
        }
        throw JSONPathError.syntax("unterminated string literal")
    }

    // MARK: Filter expressions (precedence: or < and < not < comparison < primary)

    mutating func parseFilterExpr() throws -> JSONPathQuery.FilterExpr {
        try parseOr()
    }

    mutating func parseOr() throws -> JSONPathQuery.FilterExpr {
        var left = try parseAnd()
        while true {
            skipWS()
            if match("||") { left = .or(left, try parseAnd()) } else { break }
        }
        return left
    }

    mutating func parseAnd() throws -> JSONPathQuery.FilterExpr {
        var left = try parseNot()
        while true {
            skipWS()
            if match("&&") { left = .and(left, try parseNot()) } else { break }
        }
        return left
    }

    mutating func parseNot() throws -> JSONPathQuery.FilterExpr {
        skipWS()
        if peek() == "!" && !matchAhead("!=") {
            pos += 1
            return .not(try parseNot())
        }
        return try parseComparison()
    }

    mutating func parseComparison() throws -> JSONPathQuery.FilterExpr {
        let left = try parsePrimary()
        skipWS()
        for op in ["==", "!=", "<=", ">=", "<", ">"] {
            if match(op) {
                let right = try parsePrimary()
                return .comparison(left, JSONPathQuery.ComparisonOp(rawValue: op)!, right)
            }
        }
        return left
    }

    mutating func parsePrimary() throws -> JSONPathQuery.FilterExpr {
        skipWS()
        guard let c = peek() else { throw JSONPathError.syntax("unexpected end of filter") }
        switch c {
        case "(":
            pos += 1
            let inner = try parseFilterExpr()
            skipWS()
            guard peek() == ")" else { throw JSONPathError.syntax("expected ')'") }
            pos += 1
            return .paren(inner)
        case "@":
            pos += 1
            let segments = try parseSegments()
            return .relativeQuery(segments)
        case "$":
            pos += 1
            let segments = try parseSegments()
            return .rootQuery(JSONPathQuery(segments: segments, source: source))
        case "'", "\"":
            return .literal(.string(try parseQuotedString(quote: c)))
        case "-", "0"..."9":
            return .literal(.number(try parseNumberLiteral()))
        default:
            // true / false / null / function call
            let word = try parseIdentifier()
            switch word {
            case "true": return .literal(.bool(true))
            case "false": return .literal(.bool(false))
            case "null": return .literal(.null)
            default:
                skipWS()
                guard peek() == "(" else { throw JSONPathError.syntax("unexpected token '\(word)' in filter") }
                pos += 1
                var args: [JSONPathQuery.FilterExpr] = []
                skipWS()
                if peek() != ")" {
                    while true {
                        args.append(try parseFilterExpr())
                        skipWS()
                        if peek() == "," { pos += 1; continue }
                        break
                    }
                }
                guard peek() == ")" else { throw JSONPathError.syntax("expected ')' after function arguments") }
                pos += 1
                guard ["length", "count", "value"].contains(word) else {
                    throw JSONPathError.unsupported("function '\(word)()' (RFC 9535 match/search are not implemented yet)")
                }
                return .function(name: word, args: args)
            }
        }
    }

    mutating func parseIdentifier() throws -> String {
        let start = pos
        while let c = peek(), ("a"..."z").contains(c) || ("A"..."Z").contains(c) || c == "_" { pos += 1 }
        guard pos > start else { throw JSONPathError.syntax("expected identifier") }
        return String(String.UnicodeScalarView(scalars[start..<pos]))
    }

    mutating func parseNumberLiteral() throws -> String {
        let start = pos
        if peek() == "-" { pos += 1 }
        while let c = peek(), ("0"..."9").contains(c) { pos += 1 }
        if peek() == "." {
            pos += 1
            while let c = peek(), ("0"..."9").contains(c) { pos += 1 }
        }
        if peek() == "e" || peek() == "E" {
            pos += 1
            if peek() == "+" || peek() == "-" { pos += 1 }
            while let c = peek(), ("0"..."9").contains(c) { pos += 1 }
        }
        let text = String(String.UnicodeScalarView(scalars[start..<pos]))
        guard Double(text) != nil else { throw JSONPathError.syntax("invalid number literal '\(text)'") }
        return text
    }

    // MARK: Utilities

    func hexDigit(_ s: Unicode.Scalar) -> Int? {
        switch s {
        case "0"..."9": return Int(s.value - 48)
        case "a"..."f": return Int(s.value - 87)
        case "A"..."F": return Int(s.value - 55)
        default: return nil
        }
    }

    func peek() -> Unicode.Scalar? { pos < scalars.count ? scalars[pos] : nil }

    func matchAhead(_ s: String) -> Bool {
        let chars = Array(s.unicodeScalars)
        guard pos + chars.count <= scalars.count else { return false }
        return Array(scalars[pos..<pos + chars.count]) == chars
    }

    mutating func match(_ s: String) -> Bool {
        if matchAhead(s) { pos += s.unicodeScalars.count; return true }
        return false
    }

    mutating func skipWS() {
        while let c = peek(), c == " " || c == "\t" || c == "\n" || c == "\r" { pos += 1 }
    }
}