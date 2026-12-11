import APVTCore
import APVTModel
import Foundation
import Testing

/// Every defect Examples/APVTSample plants is found, and nothing else: the clean screens
/// (a Form and a scrolling feed) report no issue.
@Suite("Analyzer on the sample app's screens")
struct AnalyzerTests {
    /// (rule, text the message starts with) per screen.
    static let expected: [String: [(Rule, String)]] = [
        "profile": [
            (.widerThanScreen, "@14 .frame"),
            (.squeezed, "@27 HStack \"Follow\""),
            (.offscreen, "@29 RoundedRectangle"),
            (.offscreen, "@30 Text \"Recent posts\""),
        ],
        "pricing": [
            (.widerThanScreen, "@14 .frame"),
            (.offscreen, "@24 RoundedRectangle.stroke"),
            (.offscreen, "@38 RoundedRectangle.stroke"),
        ],
        "badge": [
            (.truncated, "@22 Text #description"),
            (.overlap, "@18 Text \"Inbox messages\""),
        ],
        "header": [(.unsafeArea, "@21 Text #header-title \"Today\"")],
        "form": [(.smallTarget, "@22 Button #help")],
        "divider": [(.loneDivider, "@23 DividerShape")],
        "uikit": [
            (.offscreen, "@20 UILabel #uikit-title"),
            (.truncated, "@21 UILabel #uikit-subtitle"),
            (.clipped, "@23 UILabel #uikit-footer"),
            (.brokenConstraint, "UIKit broke <uikit-manage.width == 200"),
            (.overlap, "@24 UIButton #uikit-manage"),
        ],
        "settings": [],
        "feed": [],
    ]

    /// The same for Examples/APVTMacSample: judged against the window, with macOS's rules.
    static let macExpected: [String: [(Rule, String)]] = [
        "profile": [
            (.widerThanScreen, "@9 .padding"),
            (.offscreen, "@14 Circle"),
            (.offscreen, "@19 Button #follow"),
            (.squeezed, "@22 HStack \"Follow\""),
            (.offscreen, "@27 RoundedRectangle"),
            (.offscreen, "@28 Text \"Recent posts\""),
        ],
        "pricing": [
            (.widerThanScreen, "@9 .padding"),
            (.offscreen, "@18 RoundedRectangle.stroke"),
            (.offscreen, "@32 RoundedRectangle.stroke"),
        ],
        "badge": [
            (.truncated, "@17 Text #description"),
            (.overlap, "@12 Text \"Inbox messages\""),
        ],
        "header": [(.truncated, "@11 Text #header-title")],
        "form": [(.squeezed, "@14 Text #hint")],
        "divider": [(.loneDivider, "@15 DividerShape")],
        "appkit": [
            (.offscreen, "@12 NSTextField #appkit-title"),
            (.truncated, "@14 NSTextField #appkit-subtitle"),
            (.clipped, "@19 NSTextField #appkit-footer"),
            (.brokenConstraint, "AppKit broke <NSButton.width == 200"),
            (.overlap, "@21 NSButton #appkit-manage"),
        ],
        "settings": [],
        "feed": [],
    ]

    @Test(arguments: ["profile", "pricing", "badge", "header", "form", "divider", "appkit", "settings", "feed"])
    func findsWhatTheMacScreenPlants(screen: String) throws {
        let issues = try Fixture.macIssues(screen)
        let expected = Self.macExpected[screen]!
        #expect(issues.count == expected.count, "\(issues.summary)")
        for (rule, prefix) in expected {
            #expect(issues.contains { $0.rule == rule && $0.message.hasPrefix(prefix) }, "missing \(rule.rawValue) \(prefix) in \(issues.summary)")
        }
    }

    /// A window has no status bar and a pointer needs no 44pt target: both rules are off on
    /// macOS, and what is cut off is cut off by the window.
    @Test func macOSJudgesAgainstTheWindow() throws {
        #expect(!Rule.defaults(for: Snapshot.macOS).contains(.unsafeArea))
        #expect(!Rule.defaults(for: Snapshot.macOS).contains(.smallTarget))
        #expect(Rule.defaults(for: Snapshot.iOSSimulator) == Set(Rule.allCases))
        let issues = try Fixture.macIssues("profile")
        #expect(issues.contains { $0.message.contains("the window is 420pt") })
        #expect(!issues.contains { $0.message.contains("screen") })
    }

    /// Rows scrolled out of a scroll view are not drawn: they overlap nothing below it.
    @Test func scrolledOutContentOverlapsNothing() {
        func text(_ string: String, y: Double) -> Node {
            Node(source: .swiftui, type: "Text", role: .text, frame: Rect(x: 20, y: y, width: 100, height: 20), text: TextInfo(string: string))
        }
        let scroll = Node(source: .swiftui, type: "ScrollView", role: .scroll, frame: Rect(x: 0, y: 0, width: 300, height: 100),
                          scroll: ScrollInfo(contentWidth: 300, contentHeight: 400, offsetX: 0, offsetY: 0, enabled: true),
                          children: [text("Row 1", y: 10), text("Row 6", y: 110)])
        let below = text("Caption", y: 110)
        let window = Node(source: .appkit, type: "NSWindow", role: .window, frame: Rect(x: 0, y: 0, width: 300, height: 300), children: [scroll, below])
        let snapshot = Snapshot(platform: Snapshot.macOS, app: AppInfo(bundleId: "x", name: "X", pid: 1, osVersion: "27.0"),
                                screen: ScreenInfo(width: 300, height: 300, scale: 2, safeArea: .zero), windows: [window])
        let indexed = IndexedSnapshot(snapshot)
        #expect(indexed.entries.first { $0.node.text?.string == "Row 6" }?.drawnFrame == nil)
        #expect(Analyzer(for: snapshot).analyze(indexed).isEmpty)
    }

    @Test(arguments: ["profile", "pricing", "badge", "header", "form", "divider", "uikit", "settings", "feed"])
    func findsWhatTheScreenPlants(screen: String) throws {
        let issues = try Fixture.issues(screen)
        let expected = Self.expected[screen]!
        #expect(issues.count == expected.count, "\(issues.summary)")
        for (rule, prefix) in expected {
            #expect(issues.contains { $0.rule == rule && $0.message.hasPrefix(prefix) }, "missing \(rule.rawValue) \(prefix) in \(issues.summary)")
        }
    }

    @Test func widerThanScreenNamesTheFixedSizeChild() throws {
        let profile = try Fixture.issues("profile").first { $0.rule == .widerThanScreen }!
        #expect(profile.message.contains("@22 .fixedSize 279.3pt"))
        let pricing = try Fixture.issues("pricing").first { $0.rule == .widerThanScreen }!
        #expect(pricing.message.contains("frame(width: 150, height: 140)"))
        #expect(pricing.related.count == 3)
    }

    @Test func squeezedTextSaysWhichWordDoesNotFit() throws {
        let issue = try Fixture.issues("profile").first { $0.rule == .squeezed }!
        #expect(issue.message.contains("inside @25 Button #follow"))
        #expect(issue.message.contains("the word \"Follow\""))
    }

    /// What a word needs is measured with a font: with a guessed one the report is a warning
    /// that says so, as for truncated. A word that would not fit in the smallest text style
    /// either (10pt on macOS, 11pt on iOS) is squeezed whatever its font: still an error.
    @Test func squeezedWithAGuessedFontIsAWarning() {
        func issues(width: Double, guessed: Bool, platform: String = Snapshot.macOS) -> [APVTCore.Issue] {
            var info = TextInfo(string: "a")
            info.fontGuessed = guessed ? true : nil
            // Measured at 17pt, the word needs 9pt: about 5.3pt at 10pt.
            (info.fontSize, info.lineHeight, info.singleLineWidth, info.requiredHeight, info.longestWordWidth, info.longestWord) = (17, 22, 9, 22, 9, "a")
            let text = Node(source: .swiftui, type: "Text", role: .text, frame: Rect(x: 20, y: 20, width: width, height: 21), text: info)
            let window = Node(source: .appkit, type: "NSWindow", role: .window, frame: Rect(x: 0, y: 0, width: 300, height: 300), children: [text])
            let snapshot = Snapshot(platform: platform, app: AppInfo(bundleId: "x", name: "X", pid: 1, osVersion: "27.0"),
                                    screen: ScreenInfo(width: 300, height: 300, scale: 2, safeArea: .zero), windows: [window])
            return Analyzer(for: snapshot).analyze(IndexedSnapshot(snapshot)).filter { $0.rule == .squeezed }
        }
        // At 10pt the word needs about 5.3pt, at 11pt about 5.8pt: 4.5pt (+1) holds the first only.
        #expect(issues(width: 4.5, guessed: true).map(\.severity) == [.warning])
        #expect(issues(width: 4.5, guessed: true, platform: Snapshot.iOSSimulator).map(\.severity) == [.error])
        let guessed = issues(width: 7.5, guessed: true)
        #expect(guessed.map(\.severity) == [.warning])
        #expect(guessed.first?.message.hasSuffix("(font guessed from the frame)") == true)
        let read = issues(width: 7.5, guessed: false)
        #expect(read.map(\.severity) == [.error])
        #expect(read.first?.message.contains("guessed") == false)
        #expect(issues(width: 3, guessed: true).map(\.severity) == [.error])
        #expect(issues(width: 3, guessed: true).first?.message.contains("guessed") == false)
        #expect(issues(width: 0, guessed: true).map(\.severity) == [.error])
    }

    @Test func clippedNamesTheClippingAncestor() throws {
        let issue = try Fixture.issues("uikit").first { $0.rule == .clipped }!
        #expect(issue.related == [22])
        #expect(issue.message.contains("entirely hidden"))
    }

    @Test func rulesCanBeSelected() throws {
        var analyzer = Analyzer()
        analyzer.rules = [.overlap]
        let issues = analyzer.analyze(try Fixture.snapshot("uikit"))
        #expect(issues.map(\.rule) == [.overlap])
    }

    @Test func smallTargetThresholdIsConfigurable() throws {
        var analyzer = Analyzer()
        analyzer.minimumTarget = 10
        #expect(!analyzer.analyze(try Fixture.snapshot("form")).contains { $0.rule == .smallTarget })
    }

    @Test func errorsComeBeforeWarnings() throws {
        let issues = try Fixture.issues("uikit")
        let firstWarning = issues.firstIndex { $0.severity == .warning } ?? issues.count
        #expect(issues[firstWarning...].allSatisfy { $0.severity == .warning })
    }
}

@Suite("Things that look wrong but are not")
struct NotIssuesTests {
    /// "Montgomery-Williamson" wraps at the hyphen: the longest unbreakable piece is "Montgomery".
    @Test func aHyphenatedNameWrappingAtTheHyphenIsNotSqueezed() throws {
        let s = try Fixture.snapshot("feed")
        let author = try #require(try NodeSelector("#author").select(in: s).first)
        #expect(author.node.text?.longestWord == "Montgomery")
        #expect(author.frame.width < (author.node.text?.singleLineWidth ?? 0))
        #expect(Analyzer().analyze(s).isEmpty)
    }

    /// Texts laid out with TextKit 2 (a line height; selectable cells of a Grid): the font is the
    /// one their storage holds, not one guessed from the taller line, and nothing is squeezed.
    @Test func aOneCharacterTextInATallerLineIsNotSqueezed() throws {
        let s = try Fixture.snapshot("feed")
        let count = try #require(try NodeSelector("#post-count").select(in: s).first)
        #expect(count.node.text?.fontSize == 17 && count.node.text?.fontGuessed != true)
        #expect(abs((count.node.text?.lineHeight ?? 0) - 17 * 1.6) < 0.01)
        #expect((count.node.text?.longestWordWidth ?? .infinity) <= count.frame.width + 1)
        let cell = try #require(s.entries.first { $0.node.type == "Text" && $0.node.text?.string == "値" })
        #expect(cell.node.text?.fontSize == 15 && cell.node.text?.lineHeight == 24 && cell.node.text?.fontGuessed != true)
    }

    /// `.background(…).accessibilityIdentifier(…)` names the decorated column, not its content.
    @Test func anIdentifierOnADecoratedContainerNamesTheContainer() throws {
        let s = try Fixture.snapshot("pricing")
        let column = try #require(try NodeSelector("#plan-free").select(in: s).first)
        #expect(column.node.type == ".background")
        #expect(column.frame.width == 150)
    }
}

/// `--ignore rule:selector` (issue #9).
@Suite("Issues that are meant to be there")
struct IgnoredIssueTests {
    func split(_ screen: String, _ ignore: String...) throws -> (kept: [APVTCore.Issue], ignored: [APVTCore.Issue]) {
        let s = try Fixture.snapshot(screen)
        return IgnoredIssue.split(Analyzer().analyze(s), by: try ignore.map(IgnoredIssue.init), in: s)
    }

    @Test func anIssueOfTheRuleOnTheNodeIsLeftOut() throws {
        let badge = try split("badge", "truncated:#description")
        #expect(badge.kept.map(\.rule) == [.overlap] && badge.ignored.map(\.rule) == [.truncated])
        // Another rule, or another node: it stays.
        #expect(try split("badge", "squeezed:#description", "truncated:#other").ignored.isEmpty)
        #expect(try split("uikit", "truncated:type:UILabel,text:renews").ignored.count == 1)
    }

    @Test func anOverlapIsIgnoredByEitherNode() throws {
        #expect(try split("badge", "overlap:text=99+").ignored.map(\.rule) == [.overlap])
        #expect(try split("badge", "overlap:text:Inbox").ignored.map(\.rule) == [.overlap])
    }

    @Test func theNotesSayWhatWasLeftOutAndWhatMatchedNothing() throws {
        let s = try Fixture.snapshot("badge")
        let ignored = try [IgnoredIssue("truncated:#description"), IgnoredIssue("clipped:#gone")]
        let dropped = IgnoredIssue.split(Analyzer().analyze(s), by: ignored, in: s).ignored
        #expect(IgnoredIssue.notes(ignored, dropped: dropped, in: s)
            == ["ignored by --ignore: truncated ×1", "--ignore 'clipped:#gone' matched no issue on this screen"])
    }

    @Test func aBadIgnoreSaysHowToWriteIt() {
        #expect(throws: APVTError.self) { try IgnoredIssue("truncated") }
        #expect(throws: APVTError.self) { try IgnoredIssue("trunc:#title") }
        #expect(throws: APVTError.self) { try IgnoredIssue("truncated:") }
    }
}

/// Text drawn across a control's border is an error; text wholly inside a control may be meant.
@Suite("Overlap of text and controls")
struct OverlapSeverityTests {
    /// The form screen with one extra Text placed next to `#help`, at `frame`.
    func formWithText(at frame: (Rect) -> Rect) throws -> (IndexedSnapshot, Rect) {
        let data = try Data(contentsOf: Fixture.url("sample-form"))
        var snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        var helpFrame: Rect?
        func insert(_ nodes: inout [Node]) -> Bool {
            if let i = nodes.firstIndex(where: { $0.identifier == "help" && $0.role == .control }) {
                helpFrame = nodes[i].frame
                nodes.insert(Node(source: nodes[i].source, type: "Text", role: .text, frame: frame(nodes[i].frame),
                                  text: TextInfo(string: "Enter a valid email address.")), at: i + 1)
                return true
            }
            for j in nodes.indices where insert(&nodes[j].children) { return true }
            return false
        }
        #expect(insert(&snapshot.windows))
        return (IndexedSnapshot(snapshot), try #require(helpFrame))
    }

    @Test func textAcrossAControlsEdgeIsAnError() throws {
        let (s, _) = try formWithText { b in Rect(x: b.x - 10, y: b.y + b.height / 2, width: 200, height: 20) }
        let overlap = try #require(Analyzer().analyze(s).first { $0.rule == .overlap })
        #expect(overlap.severity == .error)
        #expect(overlap.message.contains("across the control's edge"))
    }

    @Test func textWhollyInsideAControlStaysAWarning() throws {
        let (s, _) = try formWithText { b in Rect(x: b.x + 1, y: b.y + 1, width: max(1.5, b.width - 2), height: max(1.5, b.height - 2)) }
        let overlap = try #require(Analyzer().analyze(s).first { $0.rule == .overlap })
        #expect(overlap.severity == .warning)
    }
}
