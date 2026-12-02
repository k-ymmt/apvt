import SwiftUI
import UIKit

/// Where `apvt shake` is tried out. Not a layout fixture: the labels count the shakes each
/// handler saw.
/// - SwiftUI: the common pattern, a `UIWindow` override of `motionEnded` that posts a
///   notification, and `.onShake` on the view.
/// - UIKit: a view controller that becomes first responder and overrides `motionEnded`, then
///   passes the event on (`super`), so the window sees it too.
extension UIWindow {
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake {
            NotificationCenter.default.post(name: .sampleDeviceDidShake, object: nil)
        }
        super.motionEnded(motion, with: event)
    }
}

extension Notification.Name {
    static let sampleDeviceDidShake = Notification.Name("SampleDeviceDidShake")
}

extension View {
    func onShake(perform action: @escaping () -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: .sampleDeviceDidShake)) { _ in action() }
    }
}

struct ShakeScreen: View {
    @State private var shakes = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("SwiftUI shakes: \(shakes)")
                .accessibilityIdentifier("shake-swiftui")
            ShakeCounterView()
                .frame(height: 44)
                .accessibilityIdentifier("shake-uikit")
            Text("Shake the device (Device › Shake, or apvt shake).")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding()
        .onShake { shakes += 1 }
    }
}

private struct ShakeCounterView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> ShakeCounterController { ShakeCounterController() }
    func updateUIViewController(_ controller: ShakeCounterController, context: Context) {}
}

final class ShakeCounterController: UIViewController {
    private let label = UILabel()
    private var shakes = 0

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.accessibilityIdentifier = "shake-uikit-label"
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        update()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake {
            shakes += 1
            update()
        }
        super.motionEnded(motion, with: event)
    }

    private func update() {
        label.text = "UIKit shakes: \(shakes)"
    }
}
