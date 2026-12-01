import Foundation

/// An edit to a JSON document, as `apvt net rewrite --set` takes it:
///
/// - `items[0].title="A very long title"` sets a value (JSON, or a bare string: `name=Ann`)
/// - `items[*].price=0` sets it in every element
/// - `items+={"id":9}` appends to an array
/// - `-user.avatar` removes a key (or an array element: `-items[0]`)
/// - `.=[]` replaces the whole document
public struct JSONEdit: Sendable, Equatable {
    public enum Step: Sendable, Equatable {
        case key(String)
        case index(Int)
        case all
    }

    public enum Op: Sendable, Equatable {
        case set, append, remove
    }

    public var path: [Step]
    public var op: Op
    /// The value as JSON text (nil for remove).
    public var value: String?

    public struct ParseError: Error, CustomStringConvertible {
        public var description: String
    }

    public init(_ text: String) throws {
        let s = Substring(text.trimmingCharacters(in: .whitespaces))
        if s.hasPrefix("-") {
            op = .remove
            path = try Self.parsePath(s.dropFirst())
            value = nil
            guard !path.isEmpty else { throw ParseError(description: "\"\(text)\": nothing to remove") }
            return
        }
        guard let eq = Self.assignment(in: s) else {
            throw ParseError(description: "\"\(text)\" is not path=value, path+=value or -path")
        }
        var lhs = s[s.startIndex..<eq]
        let rhs = s[s.index(after: eq)...]
        if lhs.hasSuffix("+") {
            op = .append
            lhs = lhs.dropLast()
        } else {
            op = .set
        }
        path = try Self.parsePath(lhs)
        let raw = String(rhs)
        // JSON if it parses as JSON; otherwise the text itself, as a string.
        if (try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: [.fragmentsAllowed])) != nil {
            value = raw
        } else {
            let quoted = try JSONSerialization.data(withJSONObject: raw, options: [.fragmentsAllowed])
            value = String(decoding: quoted, as: UTF8.self)
        }
    }

    /// The `=` that separates path and value: the first one outside brackets and quotes.
    private static func assignment(in s: Substring) -> Substring.Index? {
        var depth = 0
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "[" { depth += 1 } else if c == "]" { depth -= 1 } else if c == "=", depth == 0 { return i }
            i = s.index(after: i)
        }
        return nil
    }

    static func parsePath(_ text: Substring) throws -> [Step] {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t == "." || t == "$" { return [] }
        var steps: [Step] = []
        var current = ""
        var i = t.startIndex
        func flush() {
            if !current.isEmpty { steps.append(.key(current)); current = "" }
        }
        while i < t.endIndex {
            let c = t[i]
            if c == "." {
                flush()
            } else if c == "[" {
                flush()
                guard let close = t[i...].firstIndex(of: "]") else {
                    throw ParseError(description: "\"\(text)\": [ without ]")
                }
                let inner = t[t.index(after: i)..<close].trimmingCharacters(in: .whitespaces)
                if inner == "*" {
                    steps.append(.all)
                } else if let n = Int(inner) {
                    steps.append(.index(n))
                } else {
                    // ["a key with.dots"]
                    steps.append(.key(inner.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))))
                }
                i = close
            } else {
                current.append(c)
            }
            i = t.index(after: i)
        }
        flush()
        return steps
    }

    /// Applies the edits to a JSON body. Throws when the body is not JSON or a path does not
    /// lead anywhere, so a typo does not pass silently.
    public static func apply(_ edits: [JSONEdit], to data: Data) throws -> Data {
        var root: Any = data.isEmpty ? NSNull() : try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed, .mutableContainers])
        for edit in edits {
            let value: Any? = try edit.value.map { try JSONSerialization.jsonObject(with: Data($0.utf8), options: [.fragmentsAllowed]) }
            root = try edit.apply(to: root, path: edit.path[...], value: value)
        }
        return try JSONSerialization.data(withJSONObject: root, options: [.fragmentsAllowed, .withoutEscapingSlashes])
    }

    private func apply(to node: Any, path: ArraySlice<Step>, value: Any?) throws -> Any {
        guard let step = path.first else {
            switch op {
            case .set: return value ?? NSNull()
            case .append:
                guard var array = node as? [Any] else { throw ParseError(description: "+= needs an array at \(describe())") }
                array.append(value ?? NSNull())
                return array
            case .remove: return node
            }
        }
        let rest = path.dropFirst()
        let last = rest.isEmpty && op == .remove
        switch step {
        case .key(let key):
            guard var object = node as? [String: Any] else {
                throw ParseError(description: "\(describe()): \"\(key)\" is not in an object here")
            }
            if last {
                guard object[key] != nil else { throw ParseError(description: "\(describe()): no key \"\(key)\"") }
                object[key] = nil
                return object
            }
            let child: Any
            if let existing = object[key] {
                child = existing
            } else if rest.isEmpty || op != .remove {
                // Setting a new key (or a path through one) creates it.
                child = rest.first.map { if case .key = $0 { return [String: Any]() as Any } else { return [Any]() as Any } } ?? NSNull()
            } else {
                throw ParseError(description: "\(describe()): no key \"\(key)\"")
            }
            object[key] = try apply(to: child, path: rest, value: value)
            return object
        case .index(let index):
            guard var array = node as? [Any] else { throw ParseError(description: "\(describe()): [\(index)] is not in an array here") }
            let i = index < 0 ? array.count + index : index
            guard i >= 0, i < array.count else {
                throw ParseError(description: "\(describe()): index \(index) is out of range (\(array.count) elements)")
            }
            if last {
                array.remove(at: i)
                return array
            }
            array[i] = try apply(to: array[i], path: rest, value: value)
            return array
        case .all:
            guard var array = node as? [Any] else { throw ParseError(description: "\(describe()): [*] is not on an array here") }
            if last { return [Any]() }
            for i in array.indices { array[i] = try apply(to: array[i], path: rest, value: value) }
            return array
        }
    }

    func describe() -> String {
        var s = ""
        for step in path {
            switch step {
            case .key(let k): s += s.isEmpty ? k : "." + k
            case .index(let i): s += "[\(i)]"
            case .all: s += "[*]"
            }
        }
        return s.isEmpty ? "." : s
    }
}
