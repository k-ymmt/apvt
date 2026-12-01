import APVTCore
import APVTModel
import Foundation
import Testing

/// The apps of Benchmarks/agent-debugging, as an agent meets them: a ScrollView pushed wider
/// than the screen, `apvt verify` after a fix, and `--source` pointing at the lines to change.
///
/// Fixtures recorded on an iPhone 17 Pro (iOS 27.2) simulator and macOS 27.0 from the
/// templates (`bench-*.json`; `bench-checkout-fixed.json` after an agent's fix):
///
///     apvt launch ShopApp.app -- -screen checkout && apvt inspect --save bench-checkout.json
@Suite("Agent loop: scroll overflow, verify, source hints")
struct AgentLoopTests {
    static func snapshot(_ name: String) throws -> IndexedSnapshot {
        let data = try Data(contentsOf: Fixture.url(name))
        return IndexedSnapshot(try JSONDecoder().decode(Snapshot.self, from: data))
    }

    static func issues(_ s: IndexedSnapshot) -> [APVTCore.Issue] { Analyzer(for: s.snapshot).analyze(s) }

    /// The template sources the fixtures were recorded from.
    static func sources(_ template: String) -> SourceIndex {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Benchmarks/agent-debugging/templates/\(template)")
        return SourceIndex(root: root.standardizedFileURL.path, currentDirectory: root.standardizedFileURL.path)
    }

    @Test func aScrollViewWiderThanTheScreenIsReportedWithItsCause() throws {
        let s = try Self.snapshot("bench-checkout")
        let issues = Self.issues(s)
        let wide = try #require(issues.first { $0.rule == .widerThanScreen })
        #expect(wide.message.hasPrefix("@14 .frame"))
        // The long product name's .fixedSize() comes first among the suspects.
        #expect(wide.related.first == 24)
        // Content inside the vertical ScrollView is cut off at the left and right edges only.
        let offscreen = issues.filter { $0.rule == .offscreen }
        #expect(offscreen.count == 27)
        #expect(offscreen.allSatisfy { !$0.message.contains("top edge") && !$0.message.contains("bottom edge") })
        // The text report puts them on one line under their container.
        let text = InspectReport(s, issues: issues).text(limit: 40)
        #expect(text.contains("E offscreen: 27 elements inside @14 are cut off by the edge"))
        #expect(!text.contains("E offscreen: @21"))
    }

    @Test func theFixedScreenAndTheCleanFeedReportNothing() throws {
        #expect(Self.issues(try Self.snapshot("bench-checkout-fixed")).isEmpty)
        #expect(try Fixture.issues("feed").isEmpty)
    }

    @Test func verifySaysWhatTheFixChanged() throws {
        let before = try Self.snapshot("bench-checkout"), after = try Self.snapshot("bench-checkout-fixed")
        let report = VerifyReport(before: before, beforeIssues: Self.issues(before), after: after, afterIssues: Self.issues(after))
        #expect(report.fixed.count == 35)
        #expect(report.remaining.isEmpty && report.new.isEmpty)
        let price = try #require(report.moved.first { $0.node.contains("\"$34.50\"") })
        #expect(abs((price.after?.width ?? 0) - 50.3) < 0.1)
        let text = report.text(limit: 40)
        #expect(text.contains("✓ fixed offscreen ×27"))
        #expect(text.hasSuffix("result: no issues left"))
    }

    @Test func verifyAgainstItselfLeavesEverything() throws {
        let s = try Self.snapshot("bench-checkout")
        let issues = Self.issues(s)
        let report = VerifyReport(before: s, beforeIssues: issues, after: s, afterIssues: issues)
        #expect(report.fixed.isEmpty && report.new.isEmpty)
        #expect(report.remaining.count == issues.count)
        #expect(report.moved.isEmpty)
        #expect(report.text(limit: 40).contains("E still offscreen ×27"))
    }

    @Test func sourceHintsPointAtSwiftUIModifiers() throws {
        let s = try Self.snapshot("bench-checkout")
        let issues = Self.sources("ios").annotate(Self.issues(s), in: s)
        func lines(_ rule: Rule, _ prefix: String) -> [String] {
            issues.first { $0.rule == rule && $0.message.hasPrefix(prefix) }?.sources?.map { "\($0.file):\($0.line) \($0.code)" } ?? []
        }
        #expect(lines(.widerThanScreen, "@14").first == "Sources/CheckoutView.swift:49 .fixedSize()")
        #expect(lines(.truncated, "@77").first == "Sources/CheckoutView.swift:94 .frame(width: 170, alignment: .leading)")
        #expect(lines(.truncated, "@92").contains("Sources/CheckoutView.swift:121 .clipped()"))
        #expect(lines(.overlap, "@25").contains("Sources/CheckoutView.swift:57 .offset(x: 48, y: 2)"))
        #expect(lines(.smallTarget, "@36") == ["Sources/CheckoutView.swift:76 .frame(width: 14, height: 14)"])
    }

    @Test func sourceHintsPointAtUIKitConstraints() throws {
        let s = try Self.snapshot("bench-order")
        let issues = Self.sources("ios2").annotate(Self.issues(s), in: s)
        func codes(_ rule: Rule, _ part: String) -> [String] {
            issues.first { $0.rule == rule && $0.message.contains(part) }?.sources?.map(\.code) ?? []
        }
        #expect(codes(.brokenConstraint, "status.height == 30").contains("title.heightAnchor.constraint(equalToConstant: 30),"))
        #expect(codes(.truncated, "#status-detail").contains("subtitle.widthAnchor.constraint(equalToConstant: 220),"))
        #expect(codes(.truncated, "#total").contains("totalValue.widthAnchor.constraint(equalToConstant: 80),"))
        #expect(codes(.clipped, "#gift-note").contains("card.clipsToBounds = true"))
    }

    @Test func sourceHintsPointAtAppKitConstraints() throws {
        let s = try Self.snapshot("bench-prefs")
        let issues = Self.sources("mac").annotate(Self.issues(s), in: s)
        func codes(_ rule: Rule, _ part: String) -> [String] {
            issues.first { $0.rule == rule && $0.message.contains(part) }?.sources?.map(\.code) ?? []
        }
        #expect(codes(.offscreen, "#choose").contains("chooseButton.leadingAnchor.constraint(equalTo: folderPath.trailingAnchor, constant: 150),"))
        #expect(codes(.truncated, "#folder-path").contains("folderPath.widthAnchor.constraint(equalToConstant: 110),"))
        #expect(codes(.overlap, "#reset").contains("resetButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -60),"))
    }
}
