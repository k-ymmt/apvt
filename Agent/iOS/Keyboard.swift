import Foundation
import UIKit

/// `apvt key` on iOS: what a hardware keyboard sends. Each key goes down and up as a keyboard
/// event of UIKit's own hardware keyboard (`PhysicalKey`), so UIKit does what it does with a
/// real keyboard in the simulator: key commands (SwiftUI
/// `.keyboardShortcut`), `pressesBegan`, SwiftUI `.onKeyPress`, focus movement with Tab and
/// arrows, and text editing in the focused field. Modifier keys go down before the key and
/// up after it, as fingers press them.
///
/// Where UIKit's hardware keyboard is missing (a future iOS), or with `method: keycommand`, the agent does
/// what the key would do with public API: the matching key command along the responder chain,
/// or the edit a text field makes for it.
@MainActor
enum Keyboard {
    static func press(_ request: AgentRequest) -> AgentKeyResponse {
        let combo: KeyCombo
        do { combo = try KeyCombo.parse(request.key ?? "") } catch {
            return AgentKeyResponse(ok: false, error: "\(error)")
        }
        FocusKeeper.restore()
        let focused = Typer.firstResponder()
        if request.method == "state" {
            return AgentKeyResponse(ok: true, method: "state", focused: focused.map(Typer.describe), value: focused.flatMap { Typer.value(of: $0) })
        }
        let command = keyCommand(for: combo)
        let receiver = command.map { "key command \(title($0.0)) \(combo.symbol) of \(describe($0.1))" } ?? focused.map(Typer.describe)
            ?? "the key window (nothing has keyboard focus)"
        let direct = request.method == "keycommand" || !PhysicalKey.available
        // In a focused text field, text keys (characters, space, delete, return) are made as the
        // edits they stand for, through UIKeyInput: the keyboard's input queue applies
        // synthesized keys late and out of order there (iOS 27.2 simulator: a space lands after
        // the next character, delete and return are lost). The key's presses still go to the
        // responders first (.onKeyPress, pressesBegan). Shortcuts, arrows, Tab and Esc are
        // hardware keys.
        let editKeys: Set<String> = ["space", "delete", "forward-delete", "return"]
        if !direct, command == nil, combo.isCharacter || editKeys.contains(combo.key), combo.modifiers.allSatisfy({ $0 == .shift }),
           let input = focused as? (UIResponder & UIKeyInput) {
            for (usage, down) in steps(combo) { _ = PhysicalKey.send(usage: usage, down: down, keyEvent: usage != combo.hidUsage) }
            if edit(input, combo) {
                settle()
                return AgentKeyResponse(ok: true, method: "text input", receiver: Typer.describe(input), focused: Typer.describe(input),
                                        value: Typer.value(of: input))
            }
        }
        if !direct {
            press(combo, presses: command == nil)
            return AgentKeyResponse(ok: true, method: "hardware key event", receiver: receiver,
                                    focused: focused.map(Typer.describe), value: focused.flatMap { Typer.value(of: $0) })
        }
        // Public API: what the key would have done.
        if let (command, responder) = command, let action = command.action {
            let target = responder.target(forAction: action, withSender: command) as? NSObject ?? responder
            _ = target.perform(action, with: command)
            settle()
            return AgentKeyResponse(ok: true, method: "key command", receiver: receiver, focused: focused.map(Typer.describe),
                                    value: Typer.firstResponder().flatMap { Typer.value(of: $0) })
        }
        if let input = focused as? (UIResponder & UIKeyInput), combo.modifiers.allSatisfy({ $0 == .shift }), edit(input, combo) {
            settle()
            return AgentKeyResponse(ok: true, method: "text input", receiver: Typer.describe(input), focused: Typer.describe(input), value: Typer.value(of: input))
        }
        return AgentKeyResponse(ok: false, error: "no key command for \(combo) along the responder chain\(focused.map { " from \(Typer.describe($0))" } ?? ""), and nothing focused takes it as text",
                                receiver: receiver, focused: focused.map(Typer.describe))
    }

    /// Modifier keys down (for a tap that holds them). UIKit's hardware keyboard keeps track
    /// of them, so the touch that follows carries their flags.
    static func hold(_ modifiers: [KeyCombo.Modifier]) -> Bool {
        guard PhysicalKey.available else { return false }
        for m in modifiers { _ = PhysicalKey.send(usage: m.hidUsage, down: true) }
        return true
    }

    static func release(_ modifiers: [KeyCombo.Modifier]) {
        for m in modifiers.reversed() { _ = PhysicalKey.send(usage: m.hidUsage, down: false) }
    }

    /// The modifiers down, the key down and up, the modifiers up.
    private static func steps(_ combo: KeyCombo) -> [(Int, Bool)] {
        combo.modifiers.map { ($0.hidUsage, true) } + [(combo.hidUsage, true), (combo.hidUsage, false)]
            + combo.modifiers.reversed().map { ($0.hidUsage, false) }
    }

    /// Each step as its own main-queue turn 30 ms apart, after the agent has answered: UIKit's
    /// keyboard handles text on the main queue too, and delivering everything in one turn
    /// would leave that work for after it, out of order. `presses`: the responders get the
    /// key's presses too (not when a key command takes it: commands come first).
    private static func press(_ combo: KeyCombo, presses: Bool) {
        for (i, step) in steps(combo).enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03 * Double(i)) {
                MainActor.assumeIsolated { _ = PhysicalKey.send(usage: step.0, down: step.1, presses: presses) }
            }
        }
    }

    private static func settle() { RunLoop.current.run(until: Date().addingTimeInterval(0.15)) }

    // MARK: - Key commands

    static func flags(_ modifiers: [KeyCombo.Modifier]) -> UIKeyModifierFlags {
        var flags: UIKeyModifierFlags = []
        for m in modifiers {
            switch m {
            case .command: flags.insert(.command)
            case .shift: flags.insert(.shift)
            case .option: flags.insert(.alternate)
            case .control: flags.insert(.control)
            }
        }
        return flags
    }

    /// UIKeyCommand's input for the key.
    static func input(_ combo: KeyCombo) -> String {
        switch combo.key {
        case "return": return "\r"
        case "tab": return "\t"
        case "space": return " "
        case "esc": return UIKeyCommand.inputEscape
        case "delete": return "\u{8}"
        case "forward-delete": return UIKeyCommand.inputDelete
        case "up": return UIKeyCommand.inputUpArrow
        case "down": return UIKeyCommand.inputDownArrow
        case "left": return UIKeyCommand.inputLeftArrow
        case "right": return UIKeyCommand.inputRightArrow
        case "home": return UIKeyCommand.inputHome
        case "end": return UIKeyCommand.inputEnd
        case "page-up": return UIKeyCommand.inputPageUp
        case "page-down": return UIKeyCommand.inputPageDown
        default:
            if combo.isFunctionKey { return "UIKeyInput" + combo.key.uppercased() }
            return combo.key
        }
    }

    /// The key command the key triggers: along the responder chain from the focused responder
    /// (or, with nothing focused, from the key window's front view controller), as UIKit looks.
    static func keyCommand(for combo: KeyCombo) -> (UIKeyCommand, UIResponder)? {
        let wanted = flags(combo.modifiers)
        let key = input(combo)
        let mask: UIKeyModifierFlags = [.command, .shift, .alternate, .control]
        func matches(_ command: UIKeyCommand) -> Bool {
            guard let commandInput = command.input, !command.attributes.contains(.disabled) else { return false }
            let have = command.modifierFlags.intersection(mask)
            if commandInput.lowercased() == key.lowercased(), have == wanted { return true }
            // `?` with ⌘ is ⌘⇧/ on a US keyboard.
            if combo.isCharacter, commandInput == combo.unmodifiedCharacters, have.union(.shift) == wanted { return true }
            if commandInput.count == 1, commandInput.first!.isUppercase, commandInput.lowercased() == key, have.union(.shift) == wanted { return true }
            return false
        }
        var start: UIResponder? = Typer.firstResponder()
        if start == nil {
            let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow)
            var controller = window?.rootViewController
            while let presented = controller?.presentedViewController { controller = presented }
            start = deepest(controller) ?? window
        }
        var responder = start
        var seen = 0
        while let current = responder, seen < 60 {
            for command in current.keyCommands ?? [] where matches(command) {
                if let action = command.action, current.target(forAction: action, withSender: command) == nil, !current.canPerformAction(action, withSender: command) { continue }
                return (command, current)
            }
            responder = current.next
            seen += 1
        }
        return nil
    }

    /// The deepest visible child view controller: key commands of a hosting controller inside a
    /// navigation or split controller are found from it upwards.
    private static func deepest(_ controller: UIViewController?) -> UIResponder? {
        guard var c = controller else { return nil }
        while let child = c.children.last(where: { $0.isViewLoaded && $0.view.window != nil && !$0.view.isHidden }) { c = child }
        return c
    }

    private static func title(_ command: UIKeyCommand) -> String {
        let t = command.discoverabilityTitle ?? (command.title.isEmpty ? nil : command.title)
        return t.map { "\"\($0)\"" } ?? NSStringFromSelector(command.action ?? Selector(("?")))
    }

    private static func describe(_ responder: UIResponder) -> String {
        if let view = responder as? UIView { return Typer.describe(view) }
        return String(describing: type(of: responder))
    }

    /// What a text field does with the key, through UIKeyInput / UITextInput.
    private static func edit(_ input: UIResponder & UIKeyInput, _ combo: KeyCombo) -> Bool {
        if combo.isCharacter { input.insertText(combo.unmodifiedCharacters); return true }
        switch combo.key {
        case "space": input.insertText(" ")
        case "return": input.insertText("\n")
        case "tab": input.insertText("\t")
        case "delete": input.deleteBackward()
        case "forward-delete":
            guard let text = input as? UITextInput, let range = text.selectedTextRange else { return false }
            if range.isEmpty, let end = text.position(from: range.start, offset: 1), let next = text.textRange(from: range.start, to: end) {
                text.selectedTextRange = next
            }
            input.deleteBackward()
        case "left", "right", "up", "down", "home", "end":
            guard let text = input as? UITextInput, let range = text.selectedTextRange else { return false }
            let position: UITextPosition?
            switch combo.key {
            case "left": position = range.isEmpty ? text.position(from: range.start, offset: -1) : range.start
            case "right": position = range.isEmpty ? text.position(from: range.end, offset: 1) : range.end
            case "up", "home": position = text.beginningOfDocument
            default: position = text.endOfDocument
            }
            guard let position else { return true }
            text.selectedTextRange = text.textRange(from: position, to: position)
        case "esc":
            input.resignFirstResponder()
        default:
            return false
        }
        return true
    }
}

/// One key of a hardware keyboard going down or up, as UIKit gets it in the simulator: an IOKit
/// keyboard event, read by UIKit's hardware keyboard (layout, modifier state) into a
/// `UIPhysicalKeyboardEvent`, handed to `UIApplication handleKeyUIEvent:`. UIKit then routes it
/// as a real key: key commands, presses, focus, the text input system.
@MainActor
enum PhysicalKey {
    typealias CreateKeyboard = @convention(c) (CFAllocator?, UInt64, UInt32, UInt32, Bool, UInt32) -> UnsafeMutableRawPointer?
    typealias SetSender = @convention(c) (UnsafeMutableRawPointer, UInt64) -> Void
    typealias HardwareKeyboard = @convention(c) (AnyObject, Selector, Bool) -> UnsafeMutableRawPointer?

    nonisolated(unsafe) static let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
    nonisolated(unsafe) static let create: CreateKeyboard? = symbol("IOHIDEventCreateKeyboardEvent")
    nonisolated(unsafe) static let setSender: SetSender? = symbol("IOHIDEventSetSenderID")
    static let senderID: UInt64 = 0x0000_0001_2345_678A

    static var available: Bool {
        create != nil
            && Private.responds(UIApplication.self, ["_physicalKeyboardEventForWindow:", "_hardwareKeyboard:", "handleKeyUIEvent:"])
            && NSClassFromString("UIPhysicalKeyboardEvent").map { Private.responds($0, ["_setHIDEvent:keyboard:"]) } == true
    }

    nonisolated static func symbol<T>(_ name: String) -> T? {
        guard let s = dlsym(handle ?? UnsafeMutableRawPointer(bitPattern: -2), name) ?? dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(s, to: T.self)
    }

    /// A key of the keyboard usage page (7) going down or up. `presses`: also as a presses
    /// event to the focused responder; `keyEvent`: also as a key event (key commands, focus,
    /// text). false: nothing to send it to.
    static func send(usage: Int, down: Bool, presses: Bool = true, keyEvent: Bool = true) -> Bool {
        let app = UIApplication.shared
        guard available, let create,
              let window = app.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: \.isKeyWindow),
              let event = app.perform(NSSelectorFromString("_physicalKeyboardEventForWindow:"), with: window)?.takeUnretainedValue() as? UIEvent,
              let hid = create(kCFAllocatorDefault, mach_absolute_time(), 7, UInt32(usage), down, 0) else { return false }
        defer { Unmanaged<AnyObject>.fromOpaque(hid).release() }
        setSender?(hid, senderID)
        let selector = NSSelectorFromString("_hardwareKeyboard:")
        guard let method = class_getInstanceMethod(UIApplication.self, selector),
              let keyboard = unsafeBitCast(method_getImplementation(method), to: HardwareKeyboard.self)(app, selector, true) else { return false }
        // The hardware keyboard reads the key (layout, modifier state) into the event.
        Private.callPointerPointer(event, "_setHIDEvent:keyboard:", hid, keyboard)
        if presses { sendPress(event, usage: usage, down: down, window: window) }
        if keyEvent { Private.call(app, "handleKeyUIEvent:", event) }
        return true
    }

    private static var pressed: [Int: UIPress] = [:]

    /// The key as a presses event, began then ended, from the focused responder up its chain:
    /// pressesBegan / pressesEnded, SwiftUI .onKeyPress.
    private static func sendPress(_ keyEvent: UIEvent, usage: Int, down: Bool, window: UIWindow) {
        let app = UIApplication.shared
        guard Private.responds(UIApplication.self, ["_pressInfoForPhysicalKeyboardEvent:", "_pressesEventForWindow:"]),
              Private.responds(UIPress.self, ["_loadStateFromPressInfo:", "setWindow:", "setResponder:", "setPhase:", "setTimestamp:"]),
              let info = app.perform(NSSelectorFromString("_pressInfoForPhysicalKeyboardEvent:"), with: keyEvent)?.takeUnretainedValue(),
              let presses = app.perform(NSSelectorFromString("_pressesEventForWindow:"), with: window)?.takeUnretainedValue() as? UIEvent else { return }
        let press: UIPress
        if down {
            press = UIPress()
            pressed[usage] = press
        } else {
            guard let p = pressed.removeValue(forKey: usage) else { return }
            press = p
        }
        Private.call(press, "_loadStateFromPressInfo:", info)
        Private.call(press, "setWindow:", window)
        if let responder = Typer.firstResponder() ?? window.rootViewController { Private.call(press, "setResponder:", responder) }
        Private.callInt(press, "setPhase:", down ? UIPress.Phase.began.rawValue : UIPress.Phase.ended.rawValue)
        Private.callDouble(press, "setTimestamp:", ProcessInfo.processInfo.systemUptime)
        if down { Private.callObjectBool(presses, "_addPress:forDelayedDelivery:", press, false) }
        app.sendEvent(presses)
        if !down { Private.call(presses, "_removePress:", press) }
    }
}
