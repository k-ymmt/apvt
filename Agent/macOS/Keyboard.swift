import AppKit
import Foundation

/// `apvt key` on macOS: key-down and key-up events with the key code, characters and modifier
/// flags a US keyboard gives, put in the app's own event queue as `Tapper` puts clicks. AppKit
/// then does what it does with a real key: menu key equivalents, SwiftUI `.keyboardShortcut`
/// and `.onKeyPress`, the first responder's `keyDown` and the field editor's key bindings.
/// The events are handled after the agent answers; the host waits for the screen to settle.
@MainActor
enum Keyboard {
    static func press(_ request: AgentRequest) -> AgentKeyResponse {
        let combo: KeyCombo
        do { combo = try KeyCombo.parse(request.key ?? "") } catch {
            return AgentKeyResponse(ok: false, error: "\(error)")
        }
        let window: NSWindow
        do { window = try Windows.select(request.window).window } catch {
            return AgentKeyResponse(ok: false, error: (error as? AgentFailure)?.message ?? "\(error)")
        }
        let focused = Typer.focused(in: window)
        if request.method == "state" {
            return AgentKeyResponse(ok: true, method: "state", focused: focused.map(Typer.describe), value: focused.flatMap(Typer.value))
        }
        // Keys go to the key window. A window of an app in the background is not key: it is
        // made key (without bringing the app to the front) so the key reaches it.
        if !window.isKeyWindow { window.makeKey() }
        var receiver: String
        if NSApp.windows.contains(where: { $0.isVisible && NSStringFromClass(type(of: $0)).contains("MenuWindow") }) {
            // A menu that is open (a context menu, a pop-up button's) tracks the keys itself.
            receiver = "the open menu (it takes the keys while it is open)"
        } else if let (item, path) = menuItem(for: combo) {
            receiver = "menu item \"\(item.title)\"" + (path.isEmpty ? "" : " (\(path))")
        } else if combo.has(.command) || combo.has(.control) {
            // No menu item: the window's own key equivalents (SwiftUI .keyboardShortcut, a
            // button's key equivalent) come first, then the focused view.
            receiver = "the window's shortcuts (no menu item has \(combo.symbol)), else " + (focused.map(Typer.describe) ?? "nothing (no focus)")
        } else if let focused {
            receiver = Typer.describe(focused)
        } else {
            receiver = "the window \"\(window.title)\" (nothing in it has keyboard focus)"
        }
        guard post(combo, in: window) else { return AgentKeyResponse(ok: false, error: "could not make a key event for \(combo)") }
        if !window.isKeyWindow { receiver += "; the window is not key, so the key may go nowhere" }
        return AgentKeyResponse(ok: true, method: "key event", receiver: receiver, focused: focused.map(Typer.describe))
    }

    static func flags(_ combo: KeyCombo) -> NSEvent.ModifierFlags {
        var flags = Modifiers.flags(combo.modifiers)
        if combo.macFunctionKey { flags.insert(.function) }
        if combo.macNumericPad { flags.insert(.numericPad) }
        return flags
    }

    private static func post(_ combo: KeyCombo, in window: NSWindow) -> Bool {
        let flags = flags(combo)
        let time = ProcessInfo.processInfo.systemUptime
        var events: [NSEvent] = []
        for (type, offset) in [(NSEvent.EventType.keyDown, 0.0), (.keyUp, 0.03)] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: time + offset,
                                               windowNumber: window.windowNumber, context: nil,
                                               characters: combo.macCharacters, charactersIgnoringModifiers: combo.macCharactersIgnoringModifiers,
                                               isARepeat: false, keyCode: combo.macKeyCode) else { return false }
            events.append(event)
        }
        Modifiers.hold(combo.modifiers, in: window)
        events.forEach { NSApp.postEvent($0, atStart: false) }
        Modifiers.release(combo.modifiers, in: window)
        return true
    }

    /// The enabled main-menu item the key is the key equivalent of, and its menu path.
    static func menuItem(for combo: KeyCombo) -> (NSMenuItem, String)? {
        guard let menu = NSApp.mainMenu else { return nil }
        let wanted = Modifiers.flags(combo.modifiers)
        let characters = combo.unmodifiedCharacters
        func matches(_ item: NSMenuItem) -> Bool {
            guard !item.keyEquivalent.isEmpty, !item.isHidden, item.isEnabled else { return false }
            var equivalent = item.keyEquivalent
            var mask = item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])
            if equivalent.count == 1, let c = equivalent.first, c.isLetter, c.isUppercase {
                mask.insert(.shift)
                equivalent = equivalent.lowercased()
            }
            if equivalent == "\u{8}" { equivalent = "\u{7f}" }
            if equivalent.lowercased() == characters.lowercased(), mask == wanted { return true }
            // `?` with ⌘ is ⌘⇧/ on a US keyboard: the shift is in the character.
            if !combo.key.first!.isLetter, combo.isCharacter, equivalent == characters, mask.union(.shift) == wanted { return true }
            return false
        }
        func search(_ menu: NSMenu, path: [String]) -> (NSMenuItem, String)? {
            menu.update()
            for item in menu.items {
                if let sub = item.submenu {
                    if let found = search(sub, path: path + [item.title]) { return found }
                } else if matches(item) {
                    return (item, path.filter { !$0.isEmpty }.joined(separator: " › "))
                }
            }
            return nil
        }
        return search(menu, path: [])
    }
}

/// Modifier keys held around a synthesized click or key: flagsChanged events before and after,
/// and `NSEvent.modifierFlags` (the class property, which asks the window server, not the
/// event) answering with them until the app has handled the events — SwiftUI and AppKit code
/// that checks it while handling the click sees the keys down.
@MainActor
enum Modifiers {
    nonisolated(unsafe) static var held: NSEvent.ModifierFlags?
    private static var installed = false
    private static let marker = 0x4150_5654
    private static var generation = 0

    static func flags(_ modifiers: [KeyCombo.Modifier]) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        for m in modifiers {
            switch m {
            case .command: flags.insert(.command)
            case .shift: flags.insert(.shift)
            case .option: flags.insert(.option)
            case .control: flags.insert(.control)
            }
        }
        return flags
    }

    /// Posts a flagsChanged per modifier, as each key goes down.
    static func hold(_ modifiers: [KeyCombo.Modifier], in window: NSWindow) {
        guard !modifiers.isEmpty else { return }
        install()
        held = flags(modifiers)
        generation += 1
        var down: [KeyCombo.Modifier] = []
        for m in modifiers {
            down.append(m)
            postFlags(flags(down), keyCode: m.macKeyCode, in: window)
        }
    }

    /// Posts the modifiers going up, then a marker: when the app reaches it, every event
    /// before it has been handled and `NSEvent.modifierFlags` tells the truth again.
    static func release(_ modifiers: [KeyCombo.Modifier], in window: NSWindow) {
        guard !modifiers.isEmpty else { return }
        var down = modifiers
        for m in modifiers.reversed() {
            down.removeAll { $0 == m }
            postFlags(flags(down), keyCode: m.macKeyCode, in: window)
        }
        if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, subtype: 0, data1: marker, data2: generation) {
            NSApp.postEvent(event, atStart: false)
        }
        // In case the marker never arrives (a modal loop that drops it).
        let mine = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            MainActor.assumeIsolated { if generation == mine { held = nil } }
        }
    }

    private static func postFlags(_ flags: NSEvent.ModifierFlags, keyCode: UInt16, in window: NSWindow) {
        guard let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    /// `+[NSEvent modifierFlags]` answers `held` while it is set. Installed on first use only.
    private static func install() {
        guard !installed else { return }
        installed = true
        NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { event in
            guard event.data1 == marker else { return event }
            MainActor.assumeIsolated { if event.data2 == generation { held = nil } }
            return nil
        }
        let selector = NSSelectorFromString("modifierFlags")
        guard let method = class_getClassMethod(NSEvent.self, selector) else { return }
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt
        let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        let replacement: @convention(block) (AnyObject) -> UInt = { cls in
            if let held = Modifiers.held { return held.rawValue | (original(cls, selector) & ~NSEvent.ModifierFlags.deviceIndependentFlagsMask.rawValue) }
            return original(cls, selector)
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }
}
