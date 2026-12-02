import SwiftUI
import UIKit

/// Where `apvt key` and `apvt tap --modifiers / --double` are tried out. Not a layout fixture:
/// every label says what the last key or tap did.
/// - ⌘S presses `Save` (`.keyboardShortcut`), a UIKeyCommand of the hosting controller.
/// - The `last key` row takes focus and reports keys through `.onKeyPress`.
/// - `UIKit tap` reads the touch event's and the gesture recognizer's `modifierFlags`;
///   `double` counts double taps. (SwiftUI's `TapGesture.modifiers` is macOS-only.)
@MainActor
final class KeysModel: ObservableObject {
    static let shared = KeysModel()
    @Published var saves = 0
    @Published var lastKey = "none"
    @Published var doubleTaps = 0
}

struct KeysScreen: View {
    @ObservedObject private var model = KeysModel.shared
    @State private var name = ""
    @State private var email = ""
    @FocusState private var padFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Save") { model.saves += 1 }
                    .keyboardShortcut("s", modifiers: .command)
                    .accessibilityIdentifier("keys-save")
                Text("saved \(model.saves)").accessibilityIdentifier("keys-saves")
            }
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                .onKeyPress(.upArrow) {
                    model.lastKey = "up in Name"
                    return .handled
                }
                .accessibilityIdentifier("keys-name")
            TextField("Email", text: $email).textFieldStyle(.roundedBorder).autocorrectionDisabled().textInputAutocapitalization(.never).accessibilityIdentifier("keys-email")
            Text("last key: \(model.lastKey)")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .focusable()
                .focused($padFocused)
                .onKeyPress { press in
                    model.lastKey = KeysScreen.describe(press)
                    return .handled
                }
                .accessibilityIdentifier("keys-pad")
            ModifierTapView()
                .frame(height: 44)
                .accessibilityIdentifier("keys-uikit-tap")
            Button("Focus the key pad") { padFocused = true }
                .accessibilityIdentifier("keys-focus-pad")
            Text("double \(model.doubleTaps)")
                .padding(8)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.doubleTaps += 1 }
                .accessibilityIdentifier("keys-double")
            Spacer()
        }
        .padding()
    }

    static func describe(_ press: KeyPress) -> String {
        let names: [KeyEquivalent: String] = [.upArrow: "up", .downArrow: "down", .leftArrow: "left", .rightArrow: "right",
                                              .return: "return", .escape: "esc", .tab: "tab", .delete: "delete", .space: "space",
                                              .home: "home", .end: "end", .pageUp: "page-up", .pageDown: "page-down", .deleteForward: "forward-delete"]
        var s = ""
        if press.modifiers.contains(.control) { s += "⌃" }
        if press.modifiers.contains(.option) { s += "⌥" }
        if press.modifiers.contains(.shift) { s += "⇧" }
        if press.modifiers.contains(.command) { s += "⌘" }
        return s + (names[press.key] ?? press.characters)
    }
}

/// A UIKit label that says which modifier keys its last tap carried: the touch event's
/// `modifierFlags` and the tap gesture recognizer's.
struct ModifierTapView: UIViewRepresentable {
    func makeUIView(context: Context) -> ModifierTapLabel { ModifierTapLabel() }
    func updateUIView(_ view: ModifierTapLabel, context: Context) {}
}

final class ModifierTapLabel: UILabel {
    private var eventFlags: UIKeyModifierFlags = []
    private var last = "none"
    private var doubles = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        text = "UIKit tap: none · double 0"
        isUserInteractionEnabled = true
        accessibilityIdentifier = "keys-uikit-label"
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        double.numberOfTapsRequired = 2
        double.cancelsTouchesInView = false
        addGestureRecognizer(double)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        eventFlags = event?.modifierFlags ?? []
        super.touchesBegan(touches, with: event)
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        last = "event \(Self.symbols(eventFlags)) · gesture \(Self.symbols(recognizer.modifierFlags))"
        text = "UIKit tap: \(last) · double \(doubles)"
    }

    @objc private func doubleTapped() {
        doubles += 1
        text = "UIKit tap: \(last) · double \(doubles)"
    }

    static func symbols(_ flags: UIKeyModifierFlags) -> String {
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.alternate) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        return s.isEmpty ? "plain" : s
    }
}
