import APVTCore
import APVTModel
import Foundation
import Testing

@Suite("apvt crash: the flight file, the system's report, what is printed")
struct CrashTests {
    /// As Agent/Shared/CrashMonitor.swift writes it for a Swift runtime error.
    static let flight = """
    apvt-flight 1
    app dev.apvt.sample
    exe APVTSample
    pid 7113
    start 1000.000
    out 9.583 froze for 2 s
    hang 9.588 1610 APVTSample.debug.dylib`TroubleScreen.freeze() + 52 | SwiftUI`ButtonAction.callAsFunction() + 308
    net 10.100 3 GET 503 120 https://x.dev/api/feed
    out 12.382 about to read item 5
    signal - 5 SIGTRAP
    errtail
    Swift/ContiguousArrayBuffer.swift:695: Fatal error: Index out of range
    frames
    0   APVTAgent.dylib   0x0000000100001000 $s9APVTAgent7Signals + 12
    1   APVTSample.debug.dylib   0x0000000100a1b2c3 $s10APVTSample12TroubleScreenV4bodyQrvg + 356

    """

    /// The parts of an .ips report apvt reads: a header line, then the report.
    static let report = """
    {"app_name":"APVTSample","bug_type":"309"}
    {"pid":7113,"procName":"APVTSample","procPath":"/Sim/APVTSample.app/APVTSample","faultingThread":0,
     "exception":{"type":"EXC_BREAKPOINT","signal":"SIGTRAP"},
     "usedImages":[{"name":"libswiftCore.dylib","path":"/usr/lib/swift/libswiftCore.dylib"},
                   {"name":"APVTSample.debug.dylib","path":"/Sim/APVTSample.app/APVTSample.debug.dylib"}],
     "threads":[{"triggered":true,"queue":"com.apple.main-thread","frames":[
       {"imageIndex":0,"symbol":"_assertionFailure(_:_:file:line:flags:)","symbolLocation":196},
       {"imageIndex":1,"symbol":"closure #2 in TroubleScreen.body.getter","symbolLocation":356,"sourceFile":"TroubleScreen.swift","sourceLine":15}]}]}
    """

    @Test func theFlightFileSaysWhatKilledTheApp() throws {
        let flight = try #require(Flight.parse(Self.flight, path: "/tmp/f", modified: Date(timeIntervalSince1970: 1012.4)))
        #expect(flight.app == "dev.apvt.sample" && flight.executable == "APVTSample" && flight.pid == 7113)
        #expect(flight.crashed && flight.signal?.name == "SIGTRAP" && flight.signal?.number == 5)
        #expect(flight.runtimeMessage == "Swift/ContiguousArrayBuffer.swift:695: Fatal error: Index out of range")
        #expect(flight.cause == "Swift/ContiguousArrayBuffer.swift:695: Fatal error: Index out of range (SIGTRAP)")
        #expect(flight.frames.count == 2 && flight.events.map(\.kind) == ["out", "hang", "net", "out"])
        #expect(flight.title == "APVTSample (dev.apvt.sample, pid 7113)")
        #expect(flight.matches("dev.apvt.sample") && flight.matches("7113") && !flight.matches("other"))
        // A run that was killed (a relaunch) is not a crash.
        let killed = try #require(Flight.parse("apvt-flight 1\napp a\npid 1\nstart 1\nout 0.1 hi\n", path: "/tmp/g", modified: Date()))
        #expect(!killed.crashed && killed.cause == "no crash recorded")
        #expect(Flight.parse("something else", path: "/tmp/h", modified: Date()) == nil)
    }

    @Test func anUncaughtExceptionIsTheCause() throws {
        let text = "apvt-flight 1\napp a\nexe A\npid 2\nstart 1\nexception 3.000 NSRangeException: index 7 beyond bounds\nstack 3.000 0 CoreFoundation __boundsFail | 1 A closure\nsignal - 6 SIGABRT\nframes\n"
        let flight = try #require(Flight.parse(text, path: "/tmp/e", modified: Date()))
        #expect(flight.cause == "uncaught exception NSRangeException: index 7 beyond bounds")
        #expect(flight.exceptionStack == ["0 CoreFoundation __boundsFail", "1 A closure"])
    }

    @Test func theSystemReportGivesTheAppsLine() throws {
        let (pid, report) = try #require(CrashReport.parse(Self.report, path: "/r.ips", appImage: "APVTSample"))
        #expect(pid == 7113 && report.exceptionType == "EXC_BREAKPOINT" && report.queue == "com.apple.main-thread")
        #expect(report.frames.map(\.app) == [false, true])
        #expect(report.frames[1].file == "TroubleScreen.swift" && report.frames[1].line == 15)

        let flight = try #require(Flight.parse(Self.flight, path: "/tmp/f", modified: Date()))
        let text = CrashFormatter.text(flight, report: report)
        #expect(text.hasPrefix("APVTSample (dev.apvt.sample, pid 7113) crashed 0s ago, "))
        #expect(text.contains("cause: Swift/ContiguousArrayBuffer.swift:695: Fatal error: Index out of range (SIGTRAP) · EXC_BREAKPOINT"))
        #expect(text.contains("where: APVTSample.debug.dylib`closure #2 in TroubleScreen.body.getter + 356 (TroubleScreen.swift:15)"))
        #expect(text.contains("  ▸ 1 APVTSample.debug.dylib`closure #2"))
        #expect(text.contains("+9.588s HANG main thread blocked 1610ms in APVTSample.debug.dylib`TroubleScreen.freeze() + 52"))
        #expect(text.contains("+10.100s net #3 GET 503 120ms https://x.dev/api/feed"))
    }

    @Test func withoutTheSystemReportTheAgentsFramesAreUsed() throws {
        let flight = try #require(Flight.parse(Self.flight, path: "/tmp/f", modified: Date()))
        let text = CrashFormatter.text(flight, report: nil)
        #expect(text.contains("where: APVTSample.debug.dylib`$s10APVTSample12TroubleScreenV4bodyQrvg + 356"))
        #expect(text.contains("the system's report is not written yet"))
    }

    @Test func swiftUIButtonsOnIOSArePressedThroughAccessibility() throws {
        let profile = try Fixture.snapshot("profile")
        let buttons = profile.entries.filter { $0.node.type == "Button" && $0.node.source == .swiftui }
        #expect(!buttons.isEmpty)
        for button in buttons {
            #expect(Session.pressedThroughAccessibility(button, in: profile))
            #expect(Session.unreachedNote(button, in: profile, requested: "activate", method: "accessibility activation") == nil)
            #expect(Session.unreachedNote(button, in: profile, requested: "activate", method: "touch")?.contains("not pressed") == true)
            // --modifiers asks for a touch: accessibility was not tried.
            #expect(Session.unreachedNote(button, in: profile, requested: "touch", method: "touch") == nil)
        }
        let mac = try Fixture.macSnapshot("profile")
        #expect(mac.entries.allSatisfy { !Session.pressedThroughAccessibility($0, in: mac) && Session.unreachedNote($0, in: mac, requested: nil, method: "click") == nil })
    }

    /// Issue #3: in a list too. A view with only .onTapGesture gets a touch its gesture sees, and
    /// a tap that could not be sent that way says so.
    @Test func controlsAndGesturesInAListCell() throws {
        func node(_ type: String, _ source: NodeSource, traits: [String] = [], _ children: [Node] = []) -> Node {
            var n = Node(source: source, type: type, role: .container, frame: Rect(x: 0, y: 0, width: 100, height: 40), children: children)
            traits.forEach { n.addTrait($0) }
            return n
        }
        func cell(_ content: Node) -> Node { node("ListCollectionViewCell", .uikit, [node("CellHostingView", .uikit, [content])]) }
        let window = node("UIWindow", .uikit, [
            cell(node("Button", .swiftui)), cell(node("Text", .swiftui)), cell(node("HStack", .swiftui, traits: ["tapGesture"], [node("Image", .swiftui)])),
        ])
        let s = IndexedSnapshot(Snapshot(platform: Snapshot.iOSSimulator, app: AppInfo(bundleId: "x", name: "X", pid: 1, osVersion: "27.0"),
                                         screen: ScreenInfo(width: 100, height: 200, scale: 2, safeArea: .zero), windows: [window]))
        func entry(_ type: String) throws -> IndexedSnapshot.Entry { try #require(s.entries.first { $0.node.type == type }) }
        #expect(Session.pressedThroughAccessibility(try entry("Button"), in: s))
        // An automatic-style button's row: pressed by the touch, nothing to warn of.
        #expect(!Session.pressedThroughAccessibility(try entry("Text"), in: s))
        #expect(Session.unreachedNote(try entry("Text"), in: s, requested: nil, method: "touch") == nil)
        #expect(Session.reachesTapGesture(try entry("Image"), in: s))
        #expect(try !Session.reachesTapGesture(entry("Text"), in: s) && !Session.reachesTapGesture(entry("Button"), in: s))
        #expect(Session.unreachedNote(try entry("Image"), in: s, requested: "gesture", method: "HID touch event") == nil)
        #expect(Session.unreachedNote(try entry("Image"), in: s, requested: "gesture", method: "touch")?.contains("this iOS takes no") == true)
        #expect(Session.unreachedNote(try entry("Image"), in: s, requested: "touch", method: "touch")?.contains("a plain apvt tap") == true)
        #expect(Session.unreachedNote(try entry("Image"), in: s, requested: nil, method: "focus") == nil)
        #expect(Session.unreachedNote(try entry("Image"), in: s, requested: "fallback", method: "collection selection") != nil)
        // The nearest one is meant: a gesture inside a button, a button inside a row with one.
        func snapshot(_ node: Node) -> IndexedSnapshot {
            IndexedSnapshot(Snapshot(platform: Snapshot.iOSSimulator, app: s.snapshot.app, screen: s.snapshot.screen, windows: [window0(node)]))
        }
        func window0(_ child: Node) -> Node { node("UIWindow", .uikit, [child]) }
        var button = node("Button", .swiftui, [node("Label", .swiftui, traits: ["tapGesture"])])
        button.role = .control
        let inner = snapshot(button)
        #expect(Session.reachesTapGesture(try #require(inner.entries.first { $0.node.type == "Label" }), in: inner))
        button.children = [node("Label", .swiftui)]
        let padded = snapshot(node(".padding", .swiftui, [node("Text", .swiftui, traits: ["tapGesture"])]))
        #expect(Session.reachesTapGesture(try #require(padded.entries.first { $0.node.type == ".padding" }), in: padded))
        // Where the tap lands is the middle of what is on the screen, under what lets taps through.
        var overlay = node("Image", .swiftui)
        overlay.modifiers = ["allowsHitTesting"]
        var wide = node("ZStack", .swiftui, [node("Text", .swiftui, traits: ["tapGesture"]), overlay])
        wide.frame = Rect(x: -300, y: 0, width: 400, height: 40)
        let cut = snapshot(wide)
        #expect(Session.reachesTapGesture(try #require(cut.entries.first { $0.node.type == "ZStack" }), in: cut))
        // A button with a double-tap gesture of its own: pressed for one tap, not for two.
        var twice = button
        twice.addTrait("tapGesture")
        let both = snapshot(twice), twin = try #require(both.entries.first { $0.node.type == "Button" })
        #expect(!Session.reachesTapGesture(twin, in: both) && Session.reachesTapGesture(twin, in: both, clicks: 2))
        let outer = snapshot(node("HStack", .swiftui, traits: ["tapGesture"], [button]))
        #expect(!Session.reachesTapGesture(try #require(outer.entries.first { $0.node.type == "Label" }), in: outer))
    }
}
