import Foundation

/// A key and the modifier keys held with it, as `apvt key` and `apvt tap --modifiers` take them:
/// `cmd+s`, `shift+tab`, `esc`, `up`, `f5`, `cmd+shift+z`, `ctrl+a`.
///
/// Keys are the keys of a US keyboard. A shifted character names its key with shift held:
/// `Z` is `shift+z`, `?` is `shift+/`, so `cmd+?` and `cmd+shift+/` are the same press.
/// The tables here are data the host can test; each agent turns them into its platform's
/// events (macOS virtual key codes, iOS HID usages).
public struct KeyCombo: Codable, Sendable, Equatable, CustomStringConvertible {
    public enum Modifier: String, Codable, Sendable, CaseIterable, Comparable {
        // In the order macOS menus show them: ⌃⌥⇧⌘.
        case control, option, shift, command

        public var name: String {
            switch self {
            case .control: "ctrl"
            case .option: "option"
            case .shift: "shift"
            case .command: "cmd"
            }
        }

        public var symbol: String {
            switch self {
            case .control: "⌃"
            case .option: "⌥"
            case .shift: "⇧"
            case .command: "⌘"
            }
        }

        public static func < (a: Modifier, b: Modifier) -> Bool {
            allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
        }

        /// `cmd`, `command`, `⌘`, `meta`… nil when the word is not a modifier.
        public init?(word: String) {
            switch word.lowercased() {
            case "cmd", "command", "⌘", "meta", "super": self = .command
            case "shift", "⇧": self = .shift
            case "option", "opt", "alt", "⌥": self = .option
            case "ctrl", "control", "ctl", "⌃": self = .control
            default: return nil
            }
        }

        /// HID usages (page 7) of the left-hand modifier keys.
        public var hidUsage: Int {
            switch self {
            case .control: 0xE0
            case .shift: 0xE1
            case .option: 0xE2
            case .command: 0xE3
            }
        }

        /// macOS virtual key codes of the left-hand modifier keys (for flagsChanged events).
        public var macKeyCode: UInt16 {
            switch self {
            case .command: 55
            case .shift: 56
            case .option: 58
            case .control: 59
            }
        }
    }

    /// Sorted, no duplicates.
    public var modifiers: [Modifier]
    /// A key name (`return`, `tab`, `esc`, `up`, `f5`…) or one unshifted character (`s`, `/`, `1`).
    public var key: String

    public init(key: String, modifiers: [Modifier] = []) {
        self.key = key
        self.modifiers = Array(Set(modifiers)).sorted()
    }

    public struct ParseError: Error, CustomStringConvertible, Equatable {
        public var message: String
        public var description: String { message }
    }

    /// `cmd+s`, `Shift+Tab`, `⌘⇧Z`, `ctrl-a`, `cmd++` (the + key), `space`.
    public static func parse(_ text: String) throws -> KeyCombo {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { throw ParseError(message: "an empty key") }
        var parts: [String]
        if trimmed.count == 1 {
            parts = [trimmed]
        } else if trimmed.hasSuffix("++") || trimmed.hasSuffix("-+") {
            parts = splitParts(String(trimmed.dropLast(2))) + ["+"]
        } else {
            parts = splitParts(trimmed)
        }
        // Symbols written together: ⌘⇧Z.
        if parts.count == 1, let first = parts.first, first.count > 1, let symbolic = splitSymbols(first) { parts = symbolic }
        guard let last = parts.last, !last.isEmpty else { throw ParseError(message: "\"\(text)\" has no key after the modifiers: cmd+s") }
        var modifiers: [Modifier] = []
        for word in parts.dropLast() {
            guard let modifier = Modifier(word: word) else {
                throw ParseError(message: "\"\(word)\" in \"\(text)\" is not a modifier: \(Self.modifierWords)")
            }
            modifiers.append(modifier)
        }
        if parts.count > 1, Modifier(word: last) != nil {
            throw ParseError(message: "\"\(text)\" ends with a modifier; name the key too: \(text)+s")
        }
        if let alone = Modifier(word: last), parts.count == 1 {
            throw ParseError(message: "\"\(last)\" is a modifier, not a key: \(alone.name)+<key>, or apvt tap --modifiers \(alone.name)")
        }
        let (key, shifted) = try canonicalKey(last, in: text)
        if shifted { modifiers.append(.shift) }
        return KeyCombo(key: key, modifiers: modifiers)
    }

    /// `cmd,shift`, `cmd+shift`, `⌘⇧`: for `apvt tap --modifiers`.
    public static func parseModifiers(_ text: String) throws -> [Modifier] {
        var words = text.split(whereSeparator: { $0 == "," || $0 == "+" || $0 == " " }).map(String.init)
        if words.count == 1, let symbolic = splitSymbols(words[0], allModifiers: true) { words = symbolic }
        var out: [Modifier] = []
        for word in words {
            guard let m = Modifier(word: word) else {
                throw ParseError(message: "\"\(word)\" is not a modifier: \(modifierWords)")
            }
            out.append(m)
        }
        guard !out.isEmpty else { throw ParseError(message: "no modifiers in \"\(text)\": \(modifierWords)") }
        return Array(Set(out)).sorted()
    }

    static let modifierWords = "cmd (command, ⌘), shift (⇧), option (opt, alt, ⌥), ctrl (control, ⌃)"

    private static func splitParts(_ s: String) -> [String] {
        // `+` separates; `-` too when every part before it is a modifier (ctrl-a), not in `page-down`.
        let plus = s.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        if plus.count > 1 { return plus }
        let dash = s.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        if dash.count > 1, dash.dropLast().allSatisfy({ Modifier(word: $0) != nil }) { return dash }
        return [s]
    }

    private static func splitSymbols(_ s: String, allModifiers: Bool = false) -> [String]? {
        let symbols: Set<Character> = ["⌘", "⇧", "⌥", "⌃"]
        guard let first = s.first, symbols.contains(first) else { return nil }
        var parts: [String] = []
        var rest = Substring(s)
        while let c = rest.first, symbols.contains(c) {
            parts.append(String(c))
            rest = rest.dropFirst()
        }
        if !rest.isEmpty { parts.append(String(rest)) } else if !allModifiers { return nil }
        return parts
    }

    /// Named keys and their aliases.
    static let names: [String: String] = [
        "return": "return", "enter": "return", "ret": "return", "↩": "return", "⏎": "return",
        "tab": "tab", "⇥": "tab",
        "space": "space", "spacebar": "space",
        "esc": "esc", "escape": "esc", "⎋": "esc",
        "delete": "delete", "backspace": "delete", "bksp": "delete", "⌫": "delete",
        "forward-delete": "forward-delete", "forwarddelete": "forward-delete", "fwd-delete": "forward-delete", "del": "forward-delete", "⌦": "forward-delete",
        "up": "up", "arrowup": "up", "uparrow": "up", "↑": "up",
        "down": "down", "arrowdown": "down", "downarrow": "down", "↓": "down",
        "left": "left", "arrowleft": "left", "leftarrow": "left", "←": "left",
        "right": "right", "arrowright": "right", "rightarrow": "right", "→": "right",
        "home": "home", "end": "end",
        "pageup": "page-up", "page-up": "page-up", "pgup": "page-up",
        "pagedown": "page-down", "page-down": "page-down", "pgdn": "page-down",
        "plus": "=", "minus": "-", "comma": ",", "period": ".", "slash": "/", "backslash": "\\",
        "semicolon": ";", "quote": "'", "backtick": "`", "grave": "`", "equals": "=",
    ]

    /// The key every named key or character means, and whether it needs shift (`Z`, `?`, `plus`).
    static func canonicalKey(_ word: String, in text: String) throws -> (String, Bool) {
        let lower = word.lowercased()
        if lower == "plus" { return ("=", true) }
        if let name = names[lower] { return (name, false) }
        if lower.count >= 2, lower.first == "f", let n = Int(lower.dropFirst()), (1...12).contains(n) { return (lower, false) }
        guard word.count == 1, let c = word.first else {
            throw ParseError(message: "\"\(word)\" in \"\(text)\" is not a key: a character (s, 1, /) or \(namedList)")
        }
        if c.isLetter, c.isASCII {
            return (String(c).lowercased(), c.isUppercase)
        }
        if let base = shiftedSymbols[c] { return (String(base), true) }
        if c == " " { return ("space", false) }
        guard Self.usKeys[String(c)] != nil else {
            throw ParseError(message: "\"\(word)\" is not on a US keyboard; for text use apvt type \"\(word)\"")
        }
        return (String(c), false)
    }

    static let namedList = "return, tab, space, esc, delete, forward-delete, up, down, left, right, home, end, page-up, page-down, f1…f12"

    /// The characters a shifted key types on a US keyboard, and the key.
    static let shiftedSymbols: [Character: Character] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
    ]

    /// Key → (macOS virtual key code, HID usage), US ANSI layout.
    static let usKeys: [String: (mac: UInt16, hid: Int)] = {
        var table: [String: (mac: UInt16, hid: Int)] = [:]
        let letters: [(String, UInt16)] = [("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6), ("x", 7), ("c", 8), ("v", 9),
                                           ("b", 11), ("q", 12), ("w", 13), ("e", 14), ("r", 15), ("y", 16), ("t", 17), ("o", 31), ("u", 32),
                                           ("i", 34), ("p", 35), ("l", 37), ("j", 38), ("k", 40), ("n", 45), ("m", 46)]
        for (letter, mac) in letters {
            table[letter] = (mac, 0x04 + Int(letter.unicodeScalars.first!.value - 97))
        }
        let digits: [(String, UInt16)] = [("1", 18), ("2", 19), ("3", 20), ("4", 21), ("5", 23), ("6", 22), ("7", 26), ("8", 28), ("9", 25), ("0", 29)]
        for (digit, mac) in digits {
            table[digit] = (mac, digit == "0" ? 0x27 : 0x1E + Int(digit)! - 1)
        }
        let others: [(String, UInt16, Int)] = [
            ("-", 27, 0x2D), ("=", 24, 0x2E), ("[", 33, 0x2F), ("]", 30, 0x30), ("\\", 42, 0x31), (";", 41, 0x33),
            ("'", 39, 0x34), ("`", 50, 0x35), (",", 43, 0x36), (".", 47, 0x37), ("/", 44, 0x38),
            ("return", 36, 0x28), ("esc", 53, 0x29), ("delete", 51, 0x2A), ("tab", 48, 0x2B), ("space", 49, 0x2C),
            ("home", 115, 0x4A), ("page-up", 116, 0x4B), ("forward-delete", 117, 0x4C), ("end", 119, 0x4D), ("page-down", 121, 0x4E),
            ("right", 124, 0x4F), ("left", 123, 0x50), ("down", 125, 0x51), ("up", 126, 0x52),
        ]
        for (key, mac, hid) in others { table[key] = (mac, hid) }
        let fMac: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for n in 1...12 { table["f\(n)"] = (fMac[n - 1], 0x3A + n - 1) }
        return table
    }()

    // MARK: - What the key is

    /// `cmd+shift+z`: modifiers in the order people write them.
    public var description: String {
        let written: [Modifier] = [.command, .shift, .option, .control]
        return (written.filter(has).map(\.name) + [key]).joined(separator: "+")
    }

    /// `⌘⇧Z`, `⇥`.
    public var symbol: String {
        let keySymbols: [String: String] = ["return": "↩", "tab": "⇥", "esc": "⎋", "delete": "⌫", "forward-delete": "⌦",
                                            "up": "↑", "down": "↓", "left": "←", "right": "→", "space": "Space"]
        if modifiers.isEmpty, isCharacter { return key }
        return modifiers.map(\.symbol).joined() + (keySymbols[key] ?? key.uppercased())
    }

    public var isCharacter: Bool { key.count == 1 }
    public var isArrow: Bool { ["up", "down", "left", "right"].contains(key) }
    public var isFunctionKey: Bool { key.count >= 2 && key.first == "f" && Int(key.dropFirst()) != nil }
    public func has(_ modifier: Modifier) -> Bool { modifiers.contains(modifier) }

    public var hidUsage: Int { Self.usKeys[key]!.hid }
    public var macKeyCode: UInt16 { Self.usKeys[key]!.mac }

    /// The character the key types with shift applied (a US keyboard): `s`, `S`, `?`; for named
    /// keys the control character AppKit uses (`\r`, `\t`, U+F700 for up). nil: none.
    public var unmodifiedCharacters: String {
        if isCharacter {
            guard has(.shift) else { return key }
            if let c = key.first, c.isLetter { return key.uppercased() }
            if let shifted = Self.shiftedSymbols.first(where: { String($0.value) == key })?.key { return String(shifted) }
            return key
        }
        switch key {
        case "return": return "\r"
        case "tab": return has(.shift) ? "\u{19}" : "\t"
        case "space": return " "
        case "esc": return "\u{1b}"
        case "delete": return "\u{7f}"
        case "forward-delete": return Self.scalar(0xF728)
        case "up": return Self.scalar(0xF700)
        case "down": return Self.scalar(0xF701)
        case "left": return Self.scalar(0xF702)
        case "right": return Self.scalar(0xF703)
        case "home": return Self.scalar(0xF729)
        case "end": return Self.scalar(0xF72B)
        case "page-up": return Self.scalar(0xF72C)
        case "page-down": return Self.scalar(0xF72D)
        default:
            if isFunctionKey, let n = Int(key.dropFirst()) { return Self.scalar(0xF704 + n - 1) }
            return ""
        }
    }

    /// What NSEvent.characters holds: the control character for ctrl+letter, else the above.
    /// (Option's characters depend on the layout; the unmodified one is used.)
    public var macCharacters: String {
        if has(.control), isCharacter, let scalar = key.unicodeScalars.first, scalar.value >= 97, scalar.value <= 122 {
            return Self.scalar(Int(scalar.value) - 96)
        }
        return unmodifiedCharacters
    }

    /// What NSEvent.charactersIgnoringModifiers holds. With ⌘ or ⌃ a letter stays lowercase
    /// (AppKit matches the menu item `k` + ⌘⇧ only so); a shifted symbol stays shifted (`+`).
    public var macCharactersIgnoringModifiers: String {
        if isCharacter, key.first!.isLetter, has(.command) || has(.control) { return key }
        return unmodifiedCharacters
    }

    /// Arrow, function and navigation keys carry these flags on a Mac keyboard.
    public var macFunctionKey: Bool { !isCharacter && !["return", "tab", "space", "esc", "delete"].contains(key) }
    public var macNumericPad: Bool { isArrow }

    private static func scalar(_ value: Int) -> String { String(Character(Unicode.Scalar(UInt32(value))!)) }
}
