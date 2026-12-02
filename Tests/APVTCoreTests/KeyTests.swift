@testable import APVTCore
@testable import APVTModel
import Foundation
import Testing

@Suite("apvt key and tap --modifiers: key combos, modifier words, the codes each platform gets")
struct KeyTests {
    @Test func combosParseAsPeopleWriteThem() throws {
        #expect(try KeyCombo.parse("cmd+s") == KeyCombo(key: "s", modifiers: [.command]))
        #expect(try KeyCombo.parse("Command+S") == KeyCombo(key: "s", modifiers: [.command, .shift]))
        #expect(try KeyCombo.parse("⌘⇧Z") == KeyCombo(key: "z", modifiers: [.command, .shift]))
        #expect(try KeyCombo.parse("cmd+shift+z") == KeyCombo(key: "z", modifiers: [.shift, .command]))
        #expect(try KeyCombo.parse("ctrl-a") == KeyCombo(key: "a", modifiers: [.control]))
        #expect(try KeyCombo.parse("alt+opt+left") == KeyCombo(key: "left", modifiers: [.option]))
        #expect(try KeyCombo.parse("shift+tab") == KeyCombo(key: "tab", modifiers: [.shift]))
        #expect(try KeyCombo.parse("Escape").key == "esc")
        #expect(try KeyCombo.parse("enter").key == "return")
        #expect(try KeyCombo.parse("backspace").key == "delete")
        #expect(try KeyCombo.parse("page-down").key == "page-down")
        #expect(try KeyCombo.parse("shift+pgup") == KeyCombo(key: "page-up", modifiers: [.shift]))
        #expect(try KeyCombo.parse("F5").key == "f5")
        #expect(try KeyCombo.parse("space").key == "space")
        #expect(try KeyCombo.parse("-").key == "-")
    }

    @Test func shiftedCharactersNameTheirKeyWithShift() throws {
        #expect(try KeyCombo.parse("?") == KeyCombo(key: "/", modifiers: [.shift]))
        #expect(try KeyCombo.parse("cmd+?") == KeyCombo(key: "/", modifiers: [.command, .shift]))
        #expect(try KeyCombo.parse("cmd++") == KeyCombo(key: "=", modifiers: [.command, .shift]))
        #expect(try KeyCombo.parse("cmd+plus") == KeyCombo(key: "=", modifiers: [.command, .shift]))
        #expect(try KeyCombo.parse("cmd+-") == KeyCombo(key: "-", modifiers: [.command]))
        #expect(try KeyCombo.parse("A") == KeyCombo(key: "a", modifiers: [.shift]))
    }

    @Test func mistakesSayWhatIsWrong() {
        #expect(throws: KeyCombo.ParseError.self) { try KeyCombo.parse("") }
        #expect(throws: KeyCombo.ParseError.self) { try KeyCombo.parse("cmd") }
        #expect(throws: KeyCombo.ParseError.self) { try KeyCombo.parse("cmd+shift") }
        #expect(throws: KeyCombo.ParseError.self) { try KeyCombo.parse("hyper+s") }
        #expect(throws: KeyCombo.ParseError.self) { try KeyCombo.parse("f13") }
        #expect(throws: KeyCombo.ParseError.self) { try KeyCombo.parse("é") }
        do {
            _ = try KeyCombo.parse("cmd+frobnicate")
            Issue.record("no error")
        } catch {
            #expect("\(error)".contains("is not a key"))
        }
    }

    @Test func modifierListsForTap() throws {
        #expect(try KeyCombo.parseModifiers("cmd,shift") == [.shift, .command])
        #expect(try KeyCombo.parseModifiers("command+alt") == [.option, .command])
        #expect(try KeyCombo.parseModifiers("⌘⇧") == [.shift, .command])
        #expect(try KeyCombo.parseModifiers("control") == [.control])
        #expect(throws: KeyCombo.ParseError.self) { try KeyCombo.parseModifiers("cmd,s") }
        #expect(throws: KeyCombo.ParseError.self) { try KeyCombo.parseModifiers("") }
    }

    @Test func namesAndSymbols() throws {
        let undo = try KeyCombo.parse("⇧⌘z")
        #expect(undo.description == "cmd+shift+z")
        #expect(undo.symbol == "⇧⌘Z")
        #expect(try KeyCombo.parse("ctrl+option+shift+cmd+k").symbol == "⌃⌥⇧⌘K")
        #expect(try KeyCombo.parse("shift+tab").symbol == "⇧⇥")
        // A description parses back to the same combo (the agent gets it so).
        for text in ["cmd+s", "shift+tab", "esc", "cmd+?", "ctrl+a", "f12", "option+left", "cmd++"] {
            let combo = try KeyCombo.parse(text)
            #expect(try KeyCombo.parse(combo.description) == combo)
        }
    }

    @Test func macOSKeyCodesAndCharacters() throws {
        let s = try KeyCombo.parse("cmd+s")
        #expect(s.macKeyCode == 1 && s.macCharacters == "s" && s.macCharactersIgnoringModifiers == "s")
        // AppKit matches the menu item `k` + ⌘⇧ only with a lowercase letter here.
        let k = try KeyCombo.parse("cmd+shift+k")
        #expect(k.macCharacters == "K" && k.macCharactersIgnoringModifiers == "k")
        let plus = try KeyCombo.parse("cmd++")
        #expect(plus.macKeyCode == 24 && plus.macCharactersIgnoringModifiers == "+")
        #expect(try KeyCombo.parse("ctrl+a").macCharacters == "\u{01}")
        #expect(try KeyCombo.parse("return").macCharacters == "\r")
        #expect(try KeyCombo.parse("shift+tab").macCharacters == "\u{19}")
        let up = try KeyCombo.parse("up")
        #expect(up.macKeyCode == 126 && up.macCharacters.unicodeScalars.first?.value == 0xF700 && up.macFunctionKey && up.macNumericPad)
        #expect(try KeyCombo.parse("f5").macKeyCode == 96)
        #expect(try KeyCombo.parse("esc").macKeyCode == 53 && !(try KeyCombo.parse("esc").macFunctionKey))
        #expect(KeyCombo.Modifier.command.macKeyCode == 55)
    }

    @Test func hidUsagesForTheSimulator() throws {
        #expect(try KeyCombo.parse("a").hidUsage == 0x04)
        #expect(try KeyCombo.parse("z").hidUsage == 0x1D)
        #expect(try KeyCombo.parse("1").hidUsage == 0x1E)
        #expect(try KeyCombo.parse("0").hidUsage == 0x27)
        #expect(try KeyCombo.parse("return").hidUsage == 0x28)
        #expect(try KeyCombo.parse("up").hidUsage == 0x52)
        #expect(try KeyCombo.parse("f1").hidUsage == 0x3A)
        #expect(try KeyCombo.parse("f12").hidUsage == 0x45)
        #expect(KeyCombo.Modifier.command.hidUsage == 0xE3 && KeyCombo.Modifier.shift.hidUsage == 0xE1)
        // Every key the parser accepts has both codes.
        for key in KeyCombo.usKeys.keys { #expect(KeyCombo(key: key).hidUsage > 0) }
    }

    @Test func tapStyles() {
        #expect(Session.TapStyle().isPlain)
        #expect(!Session.TapStyle(modifiers: [.command]).isPlain)
        #expect(!Session.TapStyle(clicks: 2).isPlain)
        #expect(!Session.TapStyle(right: true).isPlain)
    }

    @Test func keyIsAFlowStepThatGetsTheTarget() throws {
        let flow = try Flow.parse("app: a\nplatform: macos\nsteps:\n  - key cmd+s tab\n  - tap '#row' --modifiers cmd\n")
        #expect(flow.arguments(for: flow.steps[0]) == ["key", "cmd+s", "tab", "--app", "a", "--platform", "macos"])
        #expect(flow.arguments(for: flow.steps[1]) == ["tap", "#row", "--modifiers", "cmd", "--app", "a", "--platform", "macos"])
    }
}
