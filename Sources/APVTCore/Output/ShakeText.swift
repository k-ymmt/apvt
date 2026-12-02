import APVTModel
import Foundation

/// The lines `apvt shake` prints: where the shake went, which of the app's handlers got it,
/// and a warning when none did.
public enum ShakeText {
    public static func lines(_ report: Session.ShakeReport) -> [String] {
        var lines: [String] = []
        let how = report.method == "direct" ? "sent a shake inside the app (--direct)" : "shook the simulator (Device › Shake)"
        let kind = report.targetKind == "window" ? "the key window: nothing in it is first responder" : "the key window's first responder"
        lines.append("\(how) → \(report.target ?? "?") (\(kind))")
        let app = report.appDeliveries
        for (responder, owner, image, phases) in grouped(app) {
            let whose = responder == short(owner) ? "its own override" : "\(short(owner))'s override"
            lines.append("got it: \(responder) — \(phases.joined(separator: ", ")) (\(whose), in \((image as NSString).lastPathComponent))")
        }
        let system = grouped(report.delivered.filter { Session.ShakeReport.isSystem($0.image) })
        if !system.isEmpty {
            lines.append("UIKit got it too: " + system.map { "\(short($0.1)) \($0.3.joined(separator: ", "))" }.joined(separator: "; "))
        }
        if let after = report.targetAfter {
            lines.append("note: the first responder changed to \(after) while the shake went in; its handlers were not watched, so what it did is not listed · run apvt shake again")
        }
        if app.isEmpty, report.targetAfter == nil {
            let chain = report.chain.count > 6 ? report.chain.prefix(5).joined(separator: " › ") + " › …" : report.chain.joined(separator: " › ")
            if report.appHandlers.isEmpty {
                lines.append("warning: nothing of the app's handles a shake on the chain it went up (\(chain)): no motionBegan / motionEnded override there")
                lines.append("why: UIKit gives the shake to the first responder and passes it up to the window and the app; an override on a view controller that is not first responder, or not on screen, never sees it. Shakes detected from CoreMotion's accelerometer are not reached in the simulator.")
            } else {
                let names = report.appHandlers.map { short($0.implementedBy) }.joined(separator: ", ")
                lines.append("warning: \(names) override\(report.appHandlers.count == 1 ? "s" : "") the motion methods but got no shake")
                if report.method != "direct" { lines.append("fix: apvt shake --direct   # send it inside the app, to the first responder") }
            }
        }
        if let after = report.settledAfter {
            lines.append("the screen settled \(String(format: "%.1f", after))s later · next: apvt inspect · apvt tree")
        } else {
            lines.append("the screen had not settled 5s later (loading, or animating) · next: apvt inspect --settle")
        }
        return lines
    }

    /// `APVTSample.ShakeCounterController` → `ShakeCounterController`.
    static func short(_ className: String) -> String {
        className.split(separator: ".").last.map(String.init) ?? className
    }

    /// Deliveries by responder and implementing class, in order, with their phases.
    static func grouped(_ deliveries: [AgentShakeResponse.Delivery]) -> [(String, String, String, [String])] {
        var groups: [(String, String, String, [String])] = []
        for d in deliveries {
            let phase = d.phase == "began" ? "motionBegan" : d.phase == "ended" ? "motionEnded" : "motion\(d.phase.capitalized)"
            if let i = groups.firstIndex(where: { $0.0 == d.responder && $0.1 == d.implementedBy }) {
                if !groups[i].3.contains(phase) { groups[i].3.append(phase) }
            } else {
                groups.append((d.responder, d.implementedBy, d.image, [phase]))
            }
        }
        return groups
    }
}
