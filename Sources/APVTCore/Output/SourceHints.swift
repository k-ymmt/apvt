import APVTModel
import Foundation

/// A line of the app's source that an issue probably comes from (`--source <dir>`).
public struct SourceHint: Codable, Sendable, Equatable {
    /// Relative to the current directory when the file is under it.
    public var file: String
    public var line: Int
    public var code: String
    /// Why this line: the identifier or text found there, or the modifier / constraint.
    public var why: String

    /// `  src Sources/CheckoutView.swift:52  .fixedSize()  — .fixedSize on @24 .fixedSize`.
    public static func lines(_ hints: [SourceHint]?) -> [String] {
        (hints ?? []).map { "    src \($0.file):\($0.line)  \($0.code)  — \($0.why)" }
    }
}

extension SourceIndex {
    /// The issues with `sources` filled in.
    public func annotate(_ issues: [Issue], in s: IndexedSnapshot) -> [Issue] {
        issues.map { issue in
            var i = issue
            let hints = hints(for: issue, in: s)
            i.sources = hints.isEmpty ? nil : hints
            return i
        }
    }
}

/// Finds the source lines behind issues by what the snapshot knows about a node: its
/// accessibility identifier and text are string literals in the code, its SwiftUI modifiers
/// (`.fixedSize()`, `.frame(width: 170)`, `.offset`) sit a few lines from them, and a UIKit /
/// AppKit view's fixed-size constraints name the variable its identifier is set on.
/// A guess, not a proof: it names lines to read first.
public struct SourceIndex: Sendable {
    struct File: Sendable {
        var path: String
        var lines: [String]
    }

    var files: [File]

    /// Directories never searched: build output, dependencies, version control.
    static let skipped: Set<String> = [".build", "build", "DerivedData", "Pods", "Carthage", ".git", "node_modules", ".swiftpm"]

    public init(root: String, currentDirectory: String = FileManager.default.currentDirectoryPath) {
        let base = URL(fileURLWithPath: root).standardizedFileURL
        let cwd = URL(fileURLWithPath: currentDirectory).standardizedFileURL.path + "/"
        var files: [File] = []
        let enumerator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let url = enumerator?.nextObject() as? URL {
            let name = url.lastPathComponent
            if Self.skipped.contains(name) || name.hasSuffix(".xcodeproj") || name.hasSuffix(".xcworkspace") {
                enumerator?.skipDescendants()
                continue
            }
            guard url.pathExtension == "swift", let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let full = url.standardizedFileURL.path
            let path = full.hasPrefix(cwd) ? String(full.dropFirst(cwd.count)) : full
            files.append(File(path: path, lines: text.components(separatedBy: "\n")))
            if files.count >= 5000 { break }
        }
        self.files = files.sorted { $0.path < $1.path }
    }

    init(files: [File]) {
        self.files = files
    }

    public var fileCount: Int { files.count }

    /// The lines to read first for `issue`, at most `limit`.
    public func hints(for issue: Issue, in s: IndexedSnapshot, limit: Int = 4) -> [SourceHint] {
        var refs: [Int] = []
        switch issue.rule {
        // The suspects are the cause; the container is only where it shows.
        case .widerThanScreen: refs = issue.related.isEmpty ? [issue.ref].compactMap { $0 } : issue.related
        case .brokenConstraint: refs = [issue.ref].compactMap { $0 }
        default: refs = [issue.ref].compactMap { $0 } + issue.related
        }
        var result: [SourceHint] = []
        func add(_ h: SourceHint) {
            if !result.contains(where: { $0.file == h.file && $0.line == h.line }) { result.append(h) }
        }
        for ref in refs {
            guard let e = s.entry(ref) else { continue }
            guard let anchor = anchor(for: e, in: s) else {
                // Nothing to start from (text built from data, no identifier): a modifier with
                // its numbers, or a rare one, can still be found in the whole project.
                modifiers(anywhereFor: e, in: s).forEach(add)
                if result.count >= limit { break }
                continue
            }
            var modifierHits = modifiers(near: anchor, for: e, in: s)
            if modifierHits.isEmpty { modifierHits = modifiers(anywhereFor: e, in: s) }
            modifierHits.forEach(add)
            if e.node.source.isNative || anchor.why.hasPrefix("identifier") || modifierHits.isEmpty { add(anchor.hint) }
            if e.node.source.isNative {
                constraints(near: anchor, rule: issue.rule, message: issue.message).forEach(add)
                if issue.rule == .clipped, issue.related.allSatisfy({ s.entry($0)?.node.identifier == nil }) { clipper(near: anchor).forEach(add) }
            }
            if result.count >= limit { break }
        }
        return Array(result.prefix(limit))
    }

    // MARK: - Anchors: where a node is made

    struct Anchor {
        var file: Int
        var line: Int
        var why: String
        /// The variable a UIKit / AppKit view is held in (`subtitle` of `subtitle.accessibilityIdentifier = …`).
        var variable: String?
        var hint: SourceHint
    }

    /// The node's identifier or text as a string literal; failing that, the nearest ancestor's.
    func anchor(for e: IndexedSnapshot.Entry, in s: IndexedSnapshot) -> Anchor? {
        var chain = [e.ref] + e.ancestors.reversed()
        chain = Array(chain.prefix(8))
        // A modifier node (`.fixedSize > Text`) is made where the view it wraps is.
        if e.node.type.hasPrefix(".") || e.node.has("wrapper"),
           let inner = s.descendants(of: e.ref).prefix(4).first(where: { $0.node.identifier != nil || $0.node.text != nil }) {
            chain.insert(inner.ref, at: 0)
        }
        for ref in chain {
            let n = s[ref].node
            if let id = n.identifier, let a = find(literal: id, why: "identifier \"\(id)\"", prefer: ["accessibilityIdentifier", "AccessibilityIdentifier"]) {
                return a
            }
            if let text = n.text?.string ?? n.label, text.count >= 2 {
                let literal = text.count > 40 ? String(text.prefix(30)) : text
                if let a = find(literal: literal, why: "text \(Describe.quoted(text))", exact: text.count <= 40, prefer: []) { return a }
            }
            // Leave the node's own group: a stack or a screen's text is not this node's.
            if ref != e.ref, !(n.has("wrapper") || n.type.hasPrefix(".") || n.type == "ModifiedContent") { break }
        }
        return nil
    }

    private func find(literal: String, why: String, exact: Bool = true, prefer: [String]) -> Anchor? {
        let needle = "\"" + literal.replacingOccurrences(of: "\"", with: "\\\"") + (exact ? "\"" : "")
        var best: (Int, Int, Int)?  // file, line, score
        for (fi, f) in files.enumerated() {
            for (li, line) in f.lines.enumerated() where line.contains(needle) {
                let score = prefer.contains(where: line.contains) ? 2 : (line.contains("Text(") || line.contains("Label(") || line.contains("Button(") ? 1 : 0)
                if best == nil || score > best!.2 { best = (fi, li, score) }
            }
        }
        guard let (fi, li, _) = best else { return nil }
        let line = files[fi].lines[li]
        return Anchor(file: fi, line: li, why: why, variable: Self.variable(in: line),
                      hint: SourceHint(file: files[fi].path, line: li + 1, code: Self.trim(line), why: why))
    }

    /// `subtitle.accessibilityIdentifier = "x"` / `subtitle.setAccessibilityIdentifier("x")` → `subtitle`.
    static func variable(in line: String) -> String? {
        guard let range = line.range(of: #"([A-Za-z_][A-Za-z0-9_]*)\.(setA|a)ccessibilityIdentifier"#, options: .regularExpression) else { return nil }
        return String(line[range].prefix { $0 != "." })
    }

    // MARK: - Near an anchor: modifiers and constraints

    /// SwiftUI modifiers on the node, or on the wrapper nodes just above it, written within a
    /// few lines of where the node is made.
    static let interesting: Set<String> = ["fixedSize", "frame", "offset", "clipped", "lineLimit", "position", "layoutPriority",
                                           "ignoresSafeArea", "clipShape", "minimumScaleFactor"]

    /// Modifiers seldom written without a reason: worth finding even with no numbers to match.
    static let rare: Set<String> = ["fixedSize", "clipped", "offset", "ignoresSafeArea", "layoutPriority", "minimumScaleFactor", "clipShape", "position"]

    /// Modifiers that pin a size or move a view, found anywhere in the project: those with
    /// numbers when every number is on the line, others when the project has 3 or fewer.
    func modifiers(anywhereFor e: IndexedSnapshot.Entry, in s: IndexedSnapshot) -> [SourceHint] {
        guard e.node.source == .swiftui else { return [] }
        var hits: [SourceHint] = []
        for m in wantedModifiers(for: e, in: s) {
            let name = String(m.prefix { $0 != "(" })
            guard Self.interesting.contains(name) else { continue }
            let numbers = Self.numbers(in: m)
            // `.frame(` alone is everywhere: only with its numbers.
            guard !numbers.isEmpty || Self.rare.contains(name) else { continue }
            var found: [SourceHint] = []
            for f in files {
                for (li, line) in f.lines.enumerated() where line.contains(".\(name)(") && numbers.allSatisfy({ line.contains($0) }) {
                    found.append(SourceHint(file: f.path, line: li + 1, code: Self.trim(line), why: ".\(m) on \(Describe.node(e)) (searched the project)"))
                }
            }
            if !found.isEmpty, found.count <= 3 { hits += found }
        }
        return hits
    }

    func wantedModifiers(for e: IndexedSnapshot.Entry, in s: IndexedSnapshot) -> [String] {
        var wanted: [String] = []
        var refs = [e.ref]
        // Wrappers above the node (`.fixedSize > Text`) carry its modifiers.
        for ref in e.ancestors.reversed().prefix(4) {
            let n = s[ref].node
            guard n.type.hasPrefix(".") || n.type == "ModifiedContent" || n.has("wrapper") else { break }
            refs.append(ref)
        }
        // And wrappers below it (`.frame` around a shape).
        for d in s.descendants(of: e.ref).prefix(3) where d.node.type.hasPrefix(".") { refs.append(d.ref) }
        for ref in refs {
            let n = s[ref].node
            if n.type.hasPrefix(".") { wanted.append(String(n.type.dropFirst()) + (n.detail.map { Self.arguments(of: $0) } ?? "")) }
            wanted += (n.modifiers ?? [])
        }
        var seen = Set<String>()
        return wanted.filter { seen.insert($0).inserted }
    }

    func modifiers(near anchor: Anchor, for e: IndexedSnapshot.Entry, in s: IndexedSnapshot) -> [SourceHint] {
        guard e.node.source == .swiftui else { return [] }
        let wanted = wantedModifiers(for: e, in: s)
        let interesting = Self.interesting
        let file = files[anchor.file]
        var hits: [SourceHint] = []
        for m in wanted {
            let name = String(m.prefix { $0 != "(" })
            guard interesting.contains(name) else { continue }
            let numbers = Self.numbers(in: m)
            // The closest line (after the anchor first: modifiers follow the view) that names it.
            var bestLine: Int?
            var bestScore = Int.min
            let lo = max(0, anchor.line - 4), hi = min(file.lines.count - 1, anchor.line + 14)
            guard lo <= hi else { continue }
            for li in lo...hi where file.lines[li].contains(".\(name)(") {
                let line = file.lines[li]
                var score = -abs(li - anchor.line) - (li < anchor.line ? 6 : 0)
                if !numbers.isEmpty, numbers.allSatisfy({ line.contains($0) }) { score += 20 }
                if score > bestScore { bestScore = score; bestLine = li }
            }
            if let li = bestLine, !hits.contains(where: { $0.line == li + 1 }) {
                hits.append(SourceHint(file: file.path, line: li + 1, code: Self.trim(file.lines[li]), why: ".\(m) on \(Describe.node(s[e.ref]))"))
            }
        }
        return hits
    }

    /// Constraints and settings on a UIKit / AppKit view's variable, in the file it is made in:
    /// fixed sizes always, positions with a constant where the view ended up in the wrong place.
    func constraints(near anchor: Anchor, rule: Rule, message: String) -> [SourceHint] {
        guard let v = anchor.variable else { return [] }
        return constraints(of: v, in: anchor.file, rule: rule, message: message)
    }

    func constraints(of v: String, in fileIndex: Int, rule: Rule, message: String) -> [SourceHint] {
        let file = files[fileIndex]
        let placed = rule == .offscreen || rule == .overlap || rule == .widerThanScreen
        var hits: [SourceHint] = []
        for (li, line) in file.lines.enumerated() where line.contains("\(v).") {
            let fixed = line.contains("\(v).widthAnchor.constraint(equalToConstant") || line.contains("\(v).heightAnchor.constraint(equalToConstant")
            let position = placed && line.contains("constant:")
                && ["leadingAnchor", "trailingAnchor", "topAnchor", "bottomAnchor", "centerXAnchor", "leftAnchor", "rightAnchor"].contains { line.contains("\(v).\($0)") }
            let setting = rule != .brokenConstraint && rule != .overlap
                && (line.contains("\(v).numberOfLines") || line.contains("\(v).lineBreakMode") || line.contains("\(v).clipsToBounds"))
            guard fixed || position || setting else { continue }
            // A broken constraint: the line whose constant the message names.
            if rule == .brokenConstraint, !Self.numbers(in: line).contains(where: { message.contains("== \($0)") }) { continue }
            hits.append(SourceHint(file: file.path, line: li + 1, code: Self.trim(line), why: setting ? "set on \(v)" : "constraint on \(v)"))
            if hits.count == 3 { break }
        }
        return hits
    }

    /// The view that clips, when it has no identifier: the variable set to clip in the file
    /// the clipped view is made in, and its fixed size.
    func clipper(near anchor: Anchor) -> [SourceHint] {
        let file = files[anchor.file]
        for (li, line) in file.lines.enumerated() {
            guard let r = line.range(of: #"([A-Za-z_][A-Za-z0-9_]*)\.(clipsToBounds|layer\.masksToBounds)\s*=\s*true"#, options: .regularExpression) else { continue }
            let v = String(line[r].prefix { $0 != "." })
            guard v != anchor.variable else { continue }
            let set = SourceHint(file: file.path, line: li + 1, code: Self.trim(line), why: "\(v) clips")
            return [set] + constraints(of: v, in: anchor.file, rule: .truncated, message: "").filter { $0.code.contains("Anchor") }
        }
        return []
    }

    // MARK: - Text helpers

    static func trim(_ line: String) -> String {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.count > 100 ? String(t.prefix(99)) + "…" : t
    }

    /// `.frame(width: 170, alignment: …)` → `(width: 170, alignment: …)`.
    static func arguments(of detail: String) -> String {
        guard let open = detail.firstIndex(of: "(") else { return "" }
        return String(detail[open...])
    }

    static func numbers(in s: String) -> [String] {
        var result: [String] = []
        var current = ""
        for c in s {
            if c.isNumber || (c == "." && !current.isEmpty) { current.append(c) } else {
                if !current.isEmpty { result.append(current.hasSuffix(".") ? String(current.dropLast()) : current) }
                current = ""
            }
        }
        if !current.isEmpty { result.append(current) }
        return result.filter { $0 != "0" }
    }
}
