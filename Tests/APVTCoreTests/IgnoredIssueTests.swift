import APVTCore
import APVTModel
import Foundation
import Testing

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
