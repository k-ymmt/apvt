import AppKit
import SwiftUI

/// Where `apvt key` and `apvt tap --modifiers / --double / --right` are tried out. Not a layout
/// fixture: every label says what the last key or click did.
/// - ⌘S presses `Save` (`.keyboardShortcut`); ⇧⌘K is the `Keys › Clear Counters` menu item,
///   ⌘+ (⇧⌘= on a US keyboard) `Keys › Bigger`.
/// - The `last key` row takes focus and reports keys through `.onKeyPress`.
/// - `modifier tap` reads `NSEvent.modifierFlags`; `⌘ tap` counts `TapGesture().modifiers(.command)`.
/// - The list selects with ⌘-click (add) and ⇧-click (extend); `double` counts double clicks;
///   `context` has a context menu (right click).
@MainActor
final class KeysModel: ObservableObject {
    static let shared = KeysModel()
    @Published var saves = 0
    @Published var cleared = 0
    @Published var lastKey = "none"
    @Published var lastTap = "none"
    @Published var commandTaps = 0
    @Published var doubleTaps = 0
    @Published var contextAction = "none"
    @Published var bigger = 0

    func clear() {
        saves = 0
        commandTaps = 0
        doubleTaps = 0
        cleared += 1
    }
}

struct KeysScreen: View {
    @ObservedObject private var model = KeysModel.shared
    @State private var selection: Set<Int> = []
    @State private var name = ""
    @State private var email = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Save") { model.saves += 1 }
                    .keyboardShortcut("s", modifiers: .command)
                    .accessibilityIdentifier("keys-save")
                Text("saved \(model.saves)").accessibilityIdentifier("keys-saves")
                Text("cleared \(model.cleared)").accessibilityIdentifier("keys-cleared")
                Text("bigger \(model.bigger)").accessibilityIdentifier("keys-bigger")
            }
            TextField("Name", text: $name).accessibilityIdentifier("keys-name")
            TextField("Email", text: $email).accessibilityIdentifier("keys-email")
            Text("last key: \(model.lastKey)")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
                .focusable()
                .onKeyPress { press in
                    model.lastKey = KeysScreen.describe(press)
                    return .handled
                }
                .accessibilityIdentifier("keys-pad")
            HStack(spacing: 16) {
                Text("modifier tap: \(model.lastTap)")
                    .padding(4)
                    .contentShape(Rectangle())
                    .onTapGesture { model.lastTap = KeysScreen.symbols(NSEvent.modifierFlags) }
                    .accessibilityIdentifier("keys-tap")
                Text("⌘ tap \(model.commandTaps)")
                    .padding(4)
                    .contentShape(Rectangle())
                    .gesture(TapGesture().modifiers(.command).onEnded { model.commandTaps += 1 })
                    .accessibilityIdentifier("keys-command-tap")
            }
            HStack(spacing: 16) {
                Text("double \(model.doubleTaps)")
                    .padding(4)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { model.doubleTaps += 1 }
                    .accessibilityIdentifier("keys-double")
                Text("context: \(model.contextAction)")
                    .padding(4)
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button("Rename") { model.contextAction = "Rename" }
                        Button("Duplicate") { model.contextAction = "Duplicate" }
                    }
                    .accessibilityIdentifier("keys-context")
            }
            Text("selected: \(selection.sorted().map(String.init).joined(separator: " "))")
                .accessibilityIdentifier("keys-selected")
            List(1...5, id: \.self, selection: $selection) { n in
                Text("Row \(n)")
            }
            .frame(height: 140)
            .accessibilityIdentifier("keys-list")
        }
        .padding()
    }

    static func symbols(_ flags: NSEvent.ModifierFlags) -> String {
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        return s.isEmpty ? "plain" : s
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
