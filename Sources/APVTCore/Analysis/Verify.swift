import APVTModel
import Foundation

/// What changed between a snapshot taken before a fix and one taken after it (`apvt verify`):
/// which issues went away, which are still there, which are new, and how the nodes the old
/// issues were about moved. `@N` numbers change between snapshots, so issues and nodes are
/// matched by what they are (type, identifier, text), not by number.
public struct VerifyReport: Codable, Sendable {
    public struct Change: Codable, Sendable {
        public var rule: Rule
        public var severity: Severity
        /// The node as it was (fixed) or is (remaining, new), without its frame.
        public var node: String
        public var message: String
        /// For a remaining issue: what it said before.
        public var before: String?
        public var sources: [SourceHint]?
    }

    public struct Move: Codable, Sendable {
        public var node: String
        public var before: Rect
        /// nil: the node is gone.
        public var after: Rect?
    }

    public var fixed: [Change]
    public var remaining: [Change]
    public var new: [Change]
    public var moved: [Move]
    public var errors: Int
    public var warnings: Int
    /// What `--ignore` left out of the screen's issues now; nil: none was asked for.
    public var notes: [String]?

    public init(before: IndexedSnapshot, beforeIssues: [Issue], after: IndexedSnapshot, afterIssues: [Issue]) {
        let oldKeys = NodeKeys(before), newKeys = NodeKeys(after)
        func key(_ issue: Issue, _ keys: NodeKeys) -> String {
            if let ref = issue.ref { return issue.rule.rawValue + "|" + keys[ref] }
            // An issue on no node (a broken constraint apvt could not place): its words.
            return issue.rule.rawValue + "|" + Describe.constraint(issue.message)
        }
        func name(_ issue: Issue, _ s: IndexedSnapshot) -> String {
            issue.ref.flatMap { s.entry($0) }.map { Describe.node($0) } ?? "-"
        }
        var waiting: [String: [Issue]] = [:]
        for issue in beforeIssues { waiting[key(issue, oldKeys), default: []].append(issue) }
        var remaining: [Change] = [], new: [Change] = []
        for issue in afterIssues {
            let k = key(issue, newKeys)
            let change = Change(rule: issue.rule, severity: issue.severity, node: name(issue, after), message: issue.message, sources: issue.sources)
            if var olds = waiting[k], !olds.isEmpty {
                var c = change
                c.before = olds.removeFirst().message
                waiting[k] = olds
                remaining.append(c)
            } else {
                new.append(change)
            }
        }
        // What is left waiting was fixed, in the order it was reported.
        var left = waiting.mapValues { $0.count }
        var fixed: [Change] = []
        for issue in beforeIssues.reversed() {
            let k = key(issue, oldKeys)
            guard let n = left[k], n > 0 else { continue }
            left[k] = n - 1
            fixed.append(Change(rule: issue.rule, severity: issue.severity, node: name(issue, before), message: issue.message, sources: nil))
        }
        self.fixed = fixed.reversed()
        self.remaining = remaining
        self.new = new

        // The nodes the old issues were about: where they are now.
        var seen = Set<String>()
        var moved: [Move] = []
        let byKey = Dictionary(after.entries.map { (newKeys[$0.ref], $0) }, uniquingKeysWith: { a, _ in a })
        for issue in beforeIssues {
            for ref in [issue.ref].compactMap({ $0 }) + issue.related {
                guard let old = before.entry(ref) else { continue }
                let k = oldKeys[ref]
                // Only nodes with a name of their own can be told apart after a rebuild.
                guard NodeKeys.isNamed(k), seen.insert(k).inserted else { continue }
                if let now = byKey[k] {
                    if !Self.same(old.frame, now.frame) {
                        moved.append(Move(node: Describe.node(now), before: old.frame, after: now.frame))
                    }
                } else {
                    moved.append(Move(node: Describe.node(old), before: old.frame, after: nil))
                }
            }
        }
        self.moved = moved
        errors = afterIssues.filter { $0.severity == .error }.count
        warnings = afterIssues.filter { $0.severity == .warning }.count
    }

    static func same(_ a: Rect, _ b: Rect) -> Bool {
        abs(a.x - b.x) < 0.5 && abs(a.y - b.y) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }

    public func text(limit: Int?) -> String {
        var lines: [String] = []
        func tag(_ c: Change) -> String { c.severity == .error ? "E" : "W" }
        lines.append("fixed \(fixed.count), still there \(remaining.count), new \(new.count)")
        // Fixed: one line per rule, a few of its nodes.
        var order: [Rule] = []
        var byRule: [Rule: [Change]] = [:]
        for c in fixed {
            if byRule[c.rule] == nil { order.append(c.rule) }
            byRule[c.rule, default: []].append(c)
        }
        for rule in order {
            let list = byRule[rule]!
            let names = list.prefix(3).map(\.node).joined(separator: ", ")
            lines.append("✓ fixed \(rule.rawValue) ×\(list.count): \(names)\(list.count > 3 ? ", …" : "")")
        }
        // Still there and new: in full, but many offscreen elements in one line.
        for (word, list) in [("still", remaining), ("NEW", new)] {
            let offscreen = list.filter { $0.rule == .offscreen }
            let fold = offscreen.count >= 4
            var shown = 0
            for c in list where !(fold && c.rule == .offscreen) {
                if let limit, shown >= limit { lines.append("… \(list.count - shown) more (--limit 0 shows all)"); break }
                lines.append("\(tag(c)) \(word) \(c.rule.rawValue): \(c.message)")
                lines += SourceHint.lines(c.sources)
                shown += 1
            }
            if fold {
                lines.append("E \(word) offscreen ×\(offscreen.count): \(offscreen.prefix(4).map(\.node).joined(separator: ", ")), … (--rule offscreen lists each)")
            }
        }
        // Where the old issues' nodes went: the ones that changed size first, then moved ones.
        if !moved.isEmpty {
            let resized = moved.filter { m in m.after.map { abs($0.width - m.before.width) >= 0.5 || abs($0.height - m.before.height) >= 0.5 } ?? true }
            let rest = moved.filter { m in !resized.contains { $0.node == m.node && $0.before == m.before } }
            let cap = limit.map { min($0, 12) } ?? Int.max
            let shownMoves = Array((resized + rest).prefix(cap))
            lines.append("nodes of the old issues now (\(resized.count) resized, \(rest.count) only moved):")
            for m in shownMoves {
                lines.append("  \(m.node) \(Describe.frame(m.before)) → " + (m.after.map(Describe.frame) ?? "gone"))
            }
            if shownMoves.count < moved.count { lines.append("  … \(moved.count - shownMoves.count) more (--json lists all)") }
        }
        if errors == 0 && warnings == 0 {
            lines.append("result: no issues left")
        } else {
            lines.append("result: \(errors) error\(errors == 1 ? "" : "s"), \(warnings) warning\(warnings == 1 ? "" : "s") left")
        }
        return lines.joined(separator: "\n")
    }
}

/// A name for every node that survives a rebuild: its type, identifier and text, plus its
/// place among nodes with the same name (the second "Divider" stays the second).
struct NodeKeys {
    private var keys: [String]

    init(_ s: IndexedSnapshot) {
        var counts: [String: Int] = [:]
        keys = s.entries.map { e in
            let n = e.node
            var base = n.type
            if let id = n.identifier { base += "#" + id }
            if let text = n.text?.string, !text.isEmpty { base += "\"" + text + "\"" } else if let label = n.label { base += "label:" + label }
            let i = counts[base, default: 0]
            counts[base] = i + 1
            return i == 0 ? base : base + "[\(i)]"
        }
    }

    /// Has an identifier, text or label, not just a type and a position.
    static func isNamed(_ key: String) -> Bool {
        key.contains("#") || key.contains("\"") || key.contains("label:")
    }

    subscript(ref: Int) -> String { ref >= 1 && ref <= keys.count ? keys[ref - 1] : "@\(ref)" }
}
