@testable import APVTCore
import APVTModel
import Foundation
import Testing

@Suite("apvt shake: which deliveries are the app's, and what it prints")
struct ShakeTests {
    static let app = "/Users/me/Library/Developer/CoreSimulator/Devices/X/data/Containers/Bundle/Application/Y/APVTSample.app/APVTSample.debug.dylib"
    static let uikit = "/Library/Developer/CoreSimulator/Volumes/iOS_24B8117/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 27.2.simruntime/Contents/Resources/RuntimeRoot/System/Library/PrivateFrameworks/UIKitCore.framework/UIKitCore"

    @Test func systemImagesAreTheOSs() {
        #expect(Session.ShakeReport.isSystem(Self.uikit))
        #expect(Session.ShakeReport.isSystem("/usr/lib/libobjc.A.dylib"))
        #expect(Session.ShakeReport.isSystem("?"))
        #expect(!Session.ShakeReport.isSystem(Self.app))
    }

    @Test func theAppsHandlersAreNamedOnePerLine() {
        let report = Session.ShakeReport(
            method: "simulator", target: "ShakeCounterController", targetKind: "first responder",
            chain: ["ShakeCounterController", "UIView", "UIWindow", "UIWindowScene", "UIApplication"],
            handlers: [.init(responder: "ShakeCounterController", implementedBy: "APVTSample.ShakeCounterController", image: Self.app),
                       .init(responder: "UIWindow", implementedBy: "UIWindow", image: Self.app),
                       .init(responder: "UIApplication", implementedBy: "UIApplication", image: Self.uikit)],
            delivered: [.init(phase: "began", responder: "UIApplication", implementedBy: "UIApplication", image: Self.uikit),
                        .init(phase: "ended", responder: "ShakeCounterController", implementedBy: "APVTSample.ShakeCounterController", image: Self.app),
                        .init(phase: "ended", responder: "UIWindow", implementedBy: "UIWindow", image: Self.app),
                        .init(phase: "ended", responder: "UIApplication", implementedBy: "UIApplication", image: Self.uikit)],
            settledAfter: 0.4)
        #expect(ShakeText.lines(report) == [
            "shook the simulator (Device › Shake) → ShakeCounterController (the key window's first responder)",
            "got it: ShakeCounterController — motionEnded (its own override, in APVTSample.debug.dylib)",
            "got it: UIWindow — motionEnded (its own override, in APVTSample.debug.dylib)",
            "UIKit got it too: UIApplication motionBegan, motionEnded",
            "the screen settled 0.4s later · next: apvt inspect · apvt tree",
        ])
    }

    @Test func noHandlerOfTheAppIsAWarningWithTheChain() {
        let report = Session.ShakeReport(
            method: "simulator", target: "UIWindow", targetKind: "window", chain: ["UIWindow", "UIWindowScene", "UIApplication"],
            handlers: [.init(responder: "UIApplication", implementedBy: "UIApplication", image: Self.uikit)],
            delivered: [.init(phase: "ended", responder: "UIApplication", implementedBy: "UIApplication", image: Self.uikit)],
            settledAfter: nil)
        let lines = ShakeText.lines(report)
        #expect(lines[0] == "shook the simulator (Device › Shake) → UIWindow (the key window: nothing in it is first responder)")
        #expect(lines.contains("warning: nothing of the app's handles a shake on the chain it went up (UIWindow › UIWindowScene › UIApplication): no motionBegan / motionEnded override there"))
        #expect(lines.contains { $0.hasPrefix("why: ") && $0.contains("CoreMotion") })
        #expect(lines.last == "the screen had not settled 5s later (loading, or animating) · next: apvt inspect --settle")
    }

    @Test func aHandlerThatGotNothingSuggestsDirect() {
        let report = Session.ShakeReport(
            method: "simulator", target: "MyController", targetKind: "first responder", chain: ["MyController", "UIWindow"],
            handlers: [.init(responder: "MyController", implementedBy: "MyApp.MyController", image: Self.app)],
            delivered: [], settledAfter: 0.2)
        let lines = ShakeText.lines(report)
        #expect(lines.contains("warning: MyController overrides the motion methods but got no shake"))
        #expect(lines.contains("fix: apvt shake --direct   # send it inside the app, to the first responder"))
        var direct = report
        direct.method = "direct"
        #expect(!ShakeText.lines(direct).contains { $0.hasPrefix("fix:") })
        #expect(ShakeText.lines(direct)[0].hasPrefix("sent a shake inside the app (--direct) → MyController"))
    }

    @Test func shakeIsAFlowStepThatGetsTheTarget() throws {
        let flow = try Flow.parse("app: dev.apvt.sample\ndevice: iPhone\nsteps:\n  - shake\n  - shake --direct\n")
        #expect(flow.arguments(for: flow.steps[0]) == ["shake", "--app", "dev.apvt.sample", "--device", "iPhone"])
        #expect(flow.arguments(for: flow.steps[1]) == ["shake", "--direct", "--app", "dev.apvt.sample", "--device", "iPhone"])
    }
}

extension ShakeTests {
    @Test func aFirstResponderThatChangedIsANoteNotAWarning() {
        var report = Session.ShakeReport(method: "simulator", target: "UIWindow", targetKind: "window", chain: ["UIWindow"],
                                         handlers: [], delivered: [], settledAfter: 0.3)
        report.targetAfter = "ShakeCounterController"
        let lines = ShakeText.lines(report)
        #expect(lines.contains { $0.hasPrefix("note: the first responder changed to ShakeCounterController") })
        #expect(!lines.contains { $0.hasPrefix("warning:") })
    }
}
