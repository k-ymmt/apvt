import APVTModel
import Foundation

/// `--ignore 'truncated:#title'`: issues of one rule, on the nodes a selector matches, that are
/// meant to be there. The rule is right to report them; this is the answer.
public struct IgnoredIssue: Sendable, CustomStringConvertible {
    public var rule: Rule
    public var selector: NodeSelector
    public var description: String

    public init(_ string: String) throws {
        let example = "--ignore 'truncated:#title'   # a rule, a colon, a selector as in apvt query"
        guard let colon = string.firstIndex(of: ":") else {
            throw APVTError(.usage, "--ignore \(string): no selector", why: "it takes a rule and the nodes it is about; --rule chooses whole rules", fix: [example])
        }
        let name = String(string[..<colon])
        guard let rule = Rule(rawValue: name) else {
            throw APVTError(.usage, "--ignore \(string): unknown rule \"\(name)\"",
                            fix: ["rules: " + Rule.allCases.map(\.rawValue).joined(separator: ", "), example])
        }
        self.rule = rule
        selector = try NodeSelector(String(string[string.index(after: colon)...]))
        description = string
    }

    /// An overlap is about two nodes: naming either one is enough.
    func matches(_ issue: Issue, in s: IndexedSnapshot) -> Bool {
        guard issue.rule == rule else { return false }
        let refs = [issue.ref].compactMap { $0 } + (rule == .overlap ? issue.related : [])
        return refs.contains { s.entry($0).map(selector.matches) ?? false }
    }

    /// The issues that count, and those one of `ignored` answers.
    public static func split(_ issues: [Issue], by ignored: [IgnoredIssue], in s: IndexedSnapshot) -> (kept: [Issue], ignored: [Issue]) {
        var kept: [Issue] = [], dropped: [Issue] = []
        for issue in issues {
            if ignored.contains(where: { $0.matches(issue, in: s) }) { dropped.append(issue) } else { kept.append(issue) }
        }
        return (kept, dropped)
    }

    /// What `inspect` says about them: how many it left out, and which `--ignore` left out none.
    public static func notes(_ ignored: [IgnoredIssue], dropped: [Issue], in s: IndexedSnapshot) -> [String] {
        var notes: [String] = []
        if !dropped.isEmpty {
            let rules = Rule.allCases.compactMap { rule in
                let count = dropped.filter { $0.rule == rule }.count
                return count > 0 ? "\(rule.rawValue) ×\(count)" : nil
            }
            notes.append("ignored by --ignore: \(rules.joined(separator: ", "))")
        }
        for one in ignored where !dropped.contains(where: { one.matches($0, in: s) }) {
            notes.append("--ignore '\(one)' matched no issue on this screen")
        }
        return notes
    }
}
