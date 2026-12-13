import Foundation

/// Turns what `_UIHostingView.makeViewDebugData()` returns into `Node`s.
///
/// SwiftUI records this only when `SWIFTUI_VIEW_DEBUG` is set before a view graph is created
/// (measured on iOS 27.0: setting `_ViewDebug.properties` later does not reach existing graphs).
/// Each raw node carries properties by id — 0 type, 1 value, 2 transform, 3 position, 4 size —
/// where position and size are the layout frame in the hosting view's coordinate space.
///
/// Every raw node with a position and a size becomes a `Node`. The raw nodes between two such
/// nodes are modifiers and SwiftUI internals: the ones a developer would recognise are kept as
/// `modifiers` (`clipped`, `offset`, `button`, …), the rest are dropped. Children come out in
/// declaration order (the raw data lists them last-first).
public enum SwiftUIDebugParser {
    public struct ParseError: Error, CustomStringConvertible {
        public var description: String
    }

    /// Nodes in the hosting view's coordinate space.
    /// `localize` turns a `LocalizedStringKey` into what the app shows (the agent asks the
    /// app's bundles); without it, keys are shown as they are.
    public static func parse(_ data: Data, localize: ((String) -> String?)? = nil) throws -> [Node] {
        let json = try JSONSerialization.jsonObject(with: data)
        guard let roots = json as? [[String: Any]] else {
            throw ParseError(description: "view debug data is not an array of nodes")
        }
        return parse(nodes: roots, localize: localize)
    }

    /// The same, from data already read as JSON objects.
    public static func parse(nodes roots: [[String: Any]], localize: ((String) -> String?)? = nil) -> [Node] {
        // The data is hundreds of levels deep and is walked recursively: more stack than a
        // secondary thread has (512 KB). The agent parses on the main thread, which has enough.
        if Thread.isMainThread { return parseHere(roots, localize: localize) }
        nonisolated(unsafe) let input = roots
        nonisolated(unsafe) let localize = localize
        nonisolated(unsafe) var output: [Node] = []
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            output = parseHere(input, localize: localize)
            done.signal()
        }
        thread.stackSize = 64 << 20
        thread.start()
        done.wait()
        return output
    }

    private static func parseHere(_ roots: [[String: Any]], localize: ((String) -> String?)?) -> [Node] {
        var state = State()
        state.localize = localize
        var nodes: [Node] = []
        for root in roots {
            nodes += convert(root, font: nil, space: nil, inButton: false, state: &state)
        }
        return nodes
    }

    // MARK: - Raw access

    private static func attribute(_ raw: [String: Any], _ id: Int) -> [String: Any]? {
        guard let properties = raw["properties"] as? [[String: Any]] else { return nil }
        for p in properties where (p["id"] as? Int) == id {
            return p["attribute"] as? [String: Any]
        }
        return nil
    }

    private static func pair(_ attr: [String: Any]?) -> (Double, Double)? {
        guard let v = attr?["value"] as? [Any], v.count == 2,
              let a = number(v[0]), let b = number(v[1]) else { return nil }
        return (a, b)
    }

    /// JSON numbers arrive as NSNumber, and an NSNumber 0 or 1 also casts to Bool: ask CF.
    static func number(_ any: Any) -> Double? {
        guard let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.doubleValue
    }

    private static func children(_ raw: [String: Any]) -> [[String: Any]] {
        (raw["children"] as? [[String: Any]] ?? []).reversed()
    }

    /// `_ShapeView<Circle, Color>` → `_ShapeView`: `splitGeneric(type).base` without reading the
    /// arguments. Type names run to thousands of characters on macOS 27 and every frameless node
    /// asks for its base several times, so this stops at the first `<` (issue #22).
    static func genericBase(_ type: String) -> String {
        let utf8 = type.utf8
        guard let open = utf8.firstIndex(of: UInt8(ascii: "<")), utf8.last == UInt8(ascii: ">") else { return type }
        return String(type[..<open])
    }

    /// `_ShapeView<Circle, Color>` → (`_ShapeView`, [`Circle`, `Color`]).
    static func splitGeneric(_ type: String) -> (base: String, arguments: [String]) {
        let utf8 = type.utf8
        guard let open = utf8.firstIndex(of: UInt8(ascii: "<")), utf8.last == UInt8(ascii: ">") else { return (type, []) }
        let base = String(type[..<open])
        // Scanned as UTF-8 bytes: the delimiters are ASCII, and a Character walk costs far more.
        var args: [String] = []
        var depth = 0
        var start = utf8.index(after: open)
        let end = utf8.index(before: utf8.endIndex)
        var i = start
        while i < end {
            switch utf8[i] {
            case UInt8(ascii: "<"), UInt8(ascii: "("): depth += 1
            case UInt8(ascii: ">"), UInt8(ascii: ")"): depth -= 1
            case UInt8(ascii: ",") where depth == 0:
                args.append(String(type[start..<i]).trimmingCharacters(in: .whitespaces))
                start = utf8.index(after: i)
            default: break
            }
            i = utf8.index(after: i)
        }
        if start < end { args.append(String(type[start..<end]).trimmingCharacters(in: .whitespaces)) }
        return (base, args)
    }

    // MARK: - Conversion

    /// Numbering of ScrollView content coordinate spaces.
    struct State {
        var nextSpace = 1
        var localize: ((String) -> String?)?
    }

    /// `inButton`: a button's action is on the chain above (its style's body is then its own).
    private static func convert(_ raw: [String: Any], font: FontHint?, space: Int?, inButton: Bool, state: inout State) -> [Node] {
        let readable = attribute(raw, 0)?["readableType"] as? String ?? "?"
        let value = attribute(raw, 1)
        var font = font
        if readable.hasPrefix("_EnvironmentKeyWritingModifier<Optional<Font>>"), let value {
            font = FontHint(value) ?? font
        }
        guard let position = pair(attribute(raw, 3)), let size = pair(attribute(raw, 4)) else {
            var result: [Node] = []
            for child in children(raw) { result += convert(child, font: font, space: space, inButton: inButton, state: &state) }
            return result
        }

        let frame = Rect(x: position.0, y: position.1, width: size.0, height: size.1)
        var modifierNames: [String] = []
        var kids: [Node] = []
        var childFont = font
        // Content SwiftUI did not lay out on its own (a Text inside a collapsed label, a
        // button's background shape): it still belongs to this node.
        var looseText: TextInfo?
        var looseShape: String?
        // Below a SystemScrollView, frames are in the scroll content's coordinates.
        var childSpace = space
        var contentSpace: Int?
        var contentSize: (Double, Double)?
        // A control SwiftUI builds without a framed node of its own (macOS): named on the chain.
        var chainControl: String?
        // What SwiftUI resolved the first text of the chain to: its font and line limit.
        var resolved: ResolvedText?
        // `.opacity(…)` below 1 met on the frameless chain: it dims the framed nodes below that
        // point of the chain, or this node's own content when the chain ends without one.
        var ownOpacity: Double?
        // `.onTapGesture` met on the frameless chain: likewise the framed nodes' below it.
        var ownTapGesture = false
        // Walk the frameless chain under this node: its modifiers, then the next framed nodes.
        func descend(_ list: [[String: Any]], opacity: Double?, tapGesture: Bool, button: Bool) {
            for child in list {
                if pair(attribute(child, 3)) != nil, let childSize = pair(attribute(child, 4)) {
                    if contentSpace != nil, contentSize == nil { contentSize = childSize }
                    var converted = convert(child, font: childFont, space: childSpace,
                                            inButton: inButton || button, state: &state)
                    if let opacity {
                        for i in converted.indices { converted[i].alpha = min(converted[i].alpha ?? 1, opacity) }
                    }
                    if tapGesture { for i in converted.indices { converted[i].addTrait("tapGesture") } }
                    kids += converted
                } else {
                    let name = attribute(child, 0)?["readableType"] as? String ?? ""
                    let base = genericBase(name)
                    if base == "SystemScrollView", contentSpace == nil {
                        contentSpace = state.nextSpace
                        state.nextSpace += 1
                        childSpace = contentSpace
                    }
                    if name.hasPrefix("_EnvironmentKeyWritingModifier<Optional<Font>>"),
                       let v = attribute(child, 1), let f = FontHint(v) {
                        childFont = f
                    }
                    var opacity = opacity
                    if base == "_OpacityEffect", let v = attribute(child, 1), let o = scalar(named: "opacity", in: v), o < 1 {
                        opacity = min(opacity ?? 1, o)
                        ownOpacity = min(ownOpacity ?? 1, o)
                    }
                    var tapGesture = tapGesture
                    if isTapGesture(name, base: base) { (tapGesture, ownTapGesture) = (true, true) }
                    let modifier = modifierName(name, base: base)
                    let button = button || modifier == "button"
                    if let m = modifier {
                        // Keep the arguments that explain a size: frame(width: 150), padding(…), offset(…).
                        if ["frame", "padding", "offset"].contains(m), let v = attribute(child, 1), let summary = scalarSummary(v) {
                            modifierNames.append("\(m)(\(summary))")
                        } else {
                            modifierNames.append(m)
                        }
                    }
                    if base == "Text", looseText == nil, let v = attribute(child, 1) {
                        var info = TextInfo(string: textString(v, localize: state.localize))
                        let hint = FontHint(v) ?? childFont
                        info.textStyle = hint?.style
                        info.fontSize = hint?.size
                        info.bold = hint?.bold
                        if !info.string.isEmpty { looseText = info }
                    } else if base == "_ShapeView" || base == "StrokeShapeView", looseShape == nil {
                        looseShape = shapeName(splitGeneric(name).arguments.first)
                    }
                    if chainControl == nil { chainControl = chainControls[base] }
                    if base == "StyledTextContentView", resolved == nil, let v = attribute(child, 1) {
                        resolved = ResolvedText(v)
                    }
                    descend(children(child), opacity: opacity, tapGesture: tapGesture, button: button)
                }
            }
        }
        descend(children(raw), opacity: nil, tapGesture: false, button: false)

        var node = makeNode(readable: readable, value: value, frame: frame, font: font, localize: state.localize)
        node.space = space
        if resolved == nil, node.type == "Text" { resolved = ResolvedText.first(below: raw) }
        if let resolved {
            if node.type == "Text" { resolved.apply(to: &node.text) } else if looseText != nil { resolved.apply(to: &looseText) }
            if resolved.shrinks, node.type == "Text" || looseText != nil { node.addTrait("shrinksToFit") }
        }
        if let contentSpace {
            node.type = "ScrollView"
            node.role = .scroll
            node.traits?.removeAll { $0 == "wrapper" }
            node.contentSpace = contentSpace
            node.scroll = ScrollInfo(contentWidth: contentSize?.0 ?? 0, contentHeight: contentSize?.1 ?? 0,
                                     offsetX: 0, offsetY: 0, enabled: true)
        }
        var seen = Set<String>()
        let modifiers = modifierNames.filter { seen.insert($0).inserted }
        if !modifiers.isEmpty { node.modifiers = modifiers }
        node.children = kids
        // A button style's body with a frame of its own and no action on the chain above it
        // (the actions of a ContentUnavailableView): the button itself, as SwiftUI does not
        // record one (issue #21).
        if modifiers.contains("button") || (!inButton && isButtonStyleBody(readable) && !kids.contains(where: { $0.role == .control })) {
            node.type = "Button"
            node.role = .control
            node.addTrait("interactive")
            node.traits?.removeAll { $0 == "wrapper" }
        }
        // Not where a framed control of its own follows below (iOS records those).
        if let chainControl, node.has("wrapper"), node.role != .control, !kids.contains(where: { $0.role == .control }) {
            node.type = chainControl
            node.role = .control
            node.addTrait("interactive")
            node.traits?.removeAll { $0 == "wrapper" }
        }
        // A text field's insides (its placeholder ZStack, …) are drawn by the UIKit / AppKit view
        // it hosts, which the native walk reports; SwiftUI does not lay them out.
        if node.role == .control, node.type.hasSuffix("Field") || bridgedControls.contains(node.type) {
            node.children = node.children.map(markInternal)
        }
        if modifiers.contains("clipped") { node.addTrait("clips") }
        if modifiers.contains("hidden") { node.addTrait("hidden") }
        if let ownOpacity, kids.isEmpty { node.alpha = ownOpacity }
        if isTapGesture(readable) || (ownTapGesture && kids.isEmpty) { node.addTrait("tapGesture") }
        if kids.isEmpty, node.has("wrapper"), node.role != .control, let looseShape {
            node.type = looseShape
            node.role = .shape
            node.traits?.removeAll { $0 == "wrapper" }
        }
        if kids.isEmpty, node.has("wrapper"), node.role != .control, let looseText {
            // A Text whose frame SwiftUI recorded on the modifier around it.
            node.type = "Text"
            node.role = .text
            node.text = looseText
            node.traits?.removeAll { $0 == "wrapper" }
        } else if node.text == nil, let looseText, kids.allSatisfy({ $0.text == nil }) {
            // Owned, not laid out: measuring it against this node's frame tells whether it fits.
            node.text = looseText
            node.addTrait("textNotLaidOut")
        }

        // A wrapper (AccessibilityAttachmentModifier, ModifiedContent, …) that holds exactly one
        // node with the same frame says nothing on its own: fold it into that node.
        if node.has("wrapper"), node.role != .control, node.contentSpace == nil, kids.count == 1, sameFrame(kids[0].frame, frame) {
            var only = kids[0]
            if let mods = node.modifiers {
                var merged = mods
                for m in only.modifiers ?? [] where !merged.contains(m) { merged.append(m) }
                only.modifiers = merged
                if merged.contains("clipped") { only.addTrait("clips") }
                if merged.contains("hidden") { only.addTrait("hidden") }
            }
            if node.has("tapGesture") { only.addTrait("tapGesture") }
            return [only]
        }
        if node.has("wrapper"), node.role != .control {
            node.type = wrapperName(node.modifiers ?? [], fallback: node.type)
        }
        return [node]
    }

    private static func markInternal(_ node: Node) -> Node {
        var node = node
        node.addTrait("internal")
        node.children = node.children.map(markInternal)
        return node
    }

    private static func sameFrame(_ a: Rect, _ b: Rect) -> Bool {
        abs(a.x - b.x) < 0.5 && abs(a.y - b.y) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }

    private static func wrapperName(_ modifiers: [String], fallback: String) -> String {
        for preferred in ["clipped", "offset", "overlay", "background", "mask", "padding", "frame"]
        where modifiers.contains(where: { $0 == preferred || $0.hasPrefix(preferred + "(") }) {
            return "." + preferred
        }
        return fallback
    }

    /// Frameless types that say what control the framed wrapper above them is.
    private static let chainControls: [String: String] = [
        "PrimitiveSystemTextField": "TextField", "ResolvedSystemTextField": "TextField",
        "MenuButtonInteractionModifier": "PopUpButton",
        "_SegmentedControl": "SegmentedControl", "ResolvedSegmentedControl": "SegmentedControl",
        "AppKitDatePicker": "DatePicker", "BridgedColorPicker": "ColorPicker", "AppKitTextEditor": "TextEditor",
    ]

    /// Controls an AppKit view draws entirely.
    private static let bridgedControls: Set<String> = ["DatePicker", "ColorPicker", "TextEditor", "Stepper"]

    private static let containers: Set<String> = [
        "HStack", "VStack", "ZStack", "LazyHStack", "LazyVStack", "LazyHGrid", "LazyVGrid",
        "Grid", "GridRow", "ViewThatFits", "Group", "Form", "Section",
    ]

    private static let layoutModifiers: [String: String] = [
        "_FrameLayout": ".frame", "_FlexFrameLayout": ".frame", "_PaddingLayout": ".padding",
        "_FixedSizeLayout": ".fixedSize", "_AspectRatioLayout": ".aspectRatio", "_OffsetEffect": ".offset",
        "_BackgroundModifier": ".background", "_BackgroundStyleModifier": ".background",
        "_OverlayModifier": ".overlay", "_PositionLayout": ".position", "_SafeAreaInsetsModifier": ".safeArea",
    ]

    private static func makeNode(readable: String, value: [String: Any]?, frame: Rect, font: FontHint?,
                                 localize: ((String) -> String?)?) -> Node {
        let base = genericBase(readable)
        func node(_ type: String, _ role: Role, traits: [String]? = nil) -> Node {
            Node(source: .swiftui, type: type, detail: readable == type ? nil : readable, role: role, frame: frame, traits: traits)
        }
        switch base {
        case "Text":
            var n = node("Text", .text)
            var info = TextInfo(string: value.map { textString($0, localize: localize) } ?? "")
            let hint = value.flatMap(FontHint.init) ?? font
            info.textStyle = hint?.style
            info.fontSize = hint?.size
            info.bold = hint?.bold
            n.text = info
            return n
        case "Image", "_ImageView", "ImageLayout":
            return node("Image", .image)
        case "_ShapeView":
            return node(shapeName(splitGeneric(readable).arguments.first), .shape)
        case "StrokeShapeView", "_StrokedShape":
            return node(shapeName(splitGeneric(readable).arguments.first) + ".stroke", .shape)
        case "Color", "_ColorView":
            return node("Color", .shape)
        case "Spacer":
            return node("Spacer", .spacer)
        case "ConditionalSpacer":
            return node("Spacer", .spacer, traits: ["internal"])
        case "SystemTextField", "TextField", "SystemSecureField", "SecureField":
            return node(base.replacingOccurrences(of: "System", with: ""), .control, traits: ["interactive"])
        case "Divider":
            return node("Divider", .shape)
        case "Switch":
            return node("Switch", .control, traits: ["interactive"])
        case "AppKitStepper":
            return node("Stepper", .control, traits: ["interactive"])
        default:
            if containers.contains(base) { return node(base, .container) }
            if let name = layoutModifiers[base] {
                var n = node(name, .container)
                if let value, let summary = scalarSummary(value) { n.detail = "\(name)(\(summary))" }
                return n
            }
            let cleaned = base.hasPrefix("_") ? String(base.drop(while: { $0 == "_" })) : base
            return node(cleaned, .container, traits: ["wrapper"])
        }
    }

    private static func shapeName(_ arg: String?) -> String {
        guard let arg else { return "Shape" }
        let base = genericBase(arg)
        return base.split(separator: ".").last.map(String.init) ?? base
    }

    /// `VStack<ResolvedButtonStyleBody<BorderlessButtonStyleBase>>`: what a button style's body
    /// lays out.
    static func isButtonStyleBody(_ readable: String) -> Bool {
        guard let open = readable.utf8.firstIndex(of: UInt8(ascii: "<")) else { return false }
        return readable[readable.index(after: open)...].hasPrefix("ResolvedButtonStyleBody<")
    }

    /// The modifiers a reader of SwiftUI code would recognise, by the name they write.
    /// `.onTapGesture` or `.gesture(TapGesture()…)`, not the gestures a button is made of.
    static func isTapGesture(_ readable: String, base: String? = nil) -> Bool {
        guard (base ?? genericBase(readable)) == "AddGestureModifier" else { return false }
        return ["TapGesture", "SpatialTapGesture"].contains { readable.contains("<\($0)>") || readable.contains("<\($0),") }
    }

    static func modifierName(_ readable: String, base: String? = nil) -> String? {
        let base = base ?? genericBase(readable)
        // Only two cases read an argument: split the name for those alone.
        var args: [String] { splitGeneric(readable).arguments }
        switch base {
        case "ButtonActionModifier": return "button"
        case "_ClipEffect": return "clipped"
        case "_OffsetEffect": return "offset"
        case "_BackgroundModifier", "_BackgroundStyleModifier", "_BackgroundShapeModifier": return "background"
        case "_OverlayModifier", "_OverlayStyleModifier", "_OverlayShapeModifier": return "overlay"
        case "_PaddingLayout": return "padding"
        case "_FrameLayout", "_FlexFrameLayout": return "frame"
        case "_FixedSizeLayout": return "fixedSize"
        case "_AspectRatioLayout": return "aspectRatio"
        case "_OpacityEffect": return "opacity"
        case "_SafeAreaRegionsIgnoringLayout", "_SafeAreaIgnoringLayout": return "ignoresSafeArea"
        case "_RotationEffect", "_Rotation3DEffect": return "rotationEffect"
        case "_ScaleEffect": return "scaleEffect"
        case "_ShadowEffect": return "shadow"
        case "_MaskEffect": return "mask"
        // HiddenForLayoutModifier: the copy a macOS control lays out only to size itself.
        case "_HiddenModifier", "HiddenForLayoutModifier": return "hidden"
        case "_PositionLayout": return "position"
        case "_AllowsHitTestingModifier": return "allowsHitTesting"
        case "_TraitWritingModifier":
            let first = args.first
            if first?.contains("LayoutPriority") == true { return "layoutPriority" }
            if first?.contains("ZIndex") == true { return "zIndex" }
            return nil
        case "_EnvironmentKeyWritingModifier":
            if args.first == "Optional<Font>" { return "font" }
            return nil
        default: return nil
        }
    }

    // MARK: - Values

    /// The string a `Text` shows: its `verbatim` / localized `key` values, joined.
    static func textString(_ value: [String: Any], localize: ((String) -> String?)? = nil) -> String {
        var parts: [String] = []
        func walk(_ attr: [String: Any]) {
            let subs = attr["subattributes"] as? [[String: Any]] ?? []
            // A LocalizedStringKey: its key, with interpolated arguments put back in.
            if attr["readableType"] as? String == "LocalizedStringKey",
               let key = subs.first(where: { $0["name"] as? String == "key" })?["value"] as? String {
                let args = subs.first(where: { $0["name"] as? String == "arguments" })?["subattributes"] as? [[String: Any]] ?? []
                parts.append(format(localize?(key) ?? key, arguments: args.map(argumentValue)))
                return
            }
            if let name = attr["name"] as? String, name == "key" || name == "verbatim" || name == "string",
               let s = attr["value"] as? String {
                parts.append(s)
                return
            }
            for sub in subs { walk(sub) }
        }
        walk(value)
        return parts.joined()
    }

    /// `value(25, nil)` → `25`; `value("Ann", nil)` → `Ann`.
    private static func argumentValue(_ argument: [String: Any]) -> String {
        var found: String?
        func walk(_ attr: [String: Any]) {
            if found == nil, let v = attr["value"] as? String, v.hasPrefix("value(") {
                var inner = v.dropFirst("value(".count)
                if let comma = inner.lastIndex(of: ",") { inner = inner[..<comma] } else if inner.hasSuffix(")") { inner = inner.dropLast() }
                var text = String(inner).trimmingCharacters(in: .whitespaces)
                if text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") { text = String(text.dropFirst().dropLast()) }
                found = text
            }
            for sub in attr["subattributes"] as? [[String: Any]] ?? [] { walk(sub) }
        }
        walk(argument)
        return found ?? "…"
    }

    /// Replaces printf-style specifiers (%lld, %@, %.2f, %1$@ …) in order.
    static func format(_ key: String, arguments: [String]) -> String {
        guard !arguments.isEmpty else { return key }
        let pattern = #"%%|%(?:(\d+)\$)?[-+ #0]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j|L)?[@dDiuUxXoOfeEgGcCsSpaA]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return key }
        let ns = key as NSString
        var result = ""
        var last = 0
        var next = 0
        for match in regex.matches(in: key, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            last = match.range.location + match.range.length
            if ns.substring(with: match.range) == "%%" { result += "%"; continue }
            var index = next
            if match.range(at: 1).location != NSNotFound, let n = Int(ns.substring(with: match.range(at: 1))) { index = n - 1 } else { next += 1 }
            result += index < arguments.count ? arguments[index] : ns.substring(with: match.range)
        }
        result += ns.substring(from: last)
        return result
    }

    /// `width: 150, height: 140` from a layout modifier's value.
    /// A number stored directly in a modifier's value: `_OpacityEffect(opacity: 0)`.
    private static func scalar(named name: String, in value: [String: Any]) -> Double? {
        for sub in value["subattributes"] as? [[String: Any]] ?? [] where sub["name"] as? String == name {
            return sub["value"].flatMap(number)
        }
        return nil
    }

    private static func scalarSummary(_ value: [String: Any]) -> String? {
        var parts: [String] = []
        for sub in value["subattributes"] as? [[String: Any]] ?? [] {
            guard let name = sub["name"] as? String else { continue }
            if let v = sub["value"], let n = number(v) {
                parts.append("\(name): \(format(n))")
            } else if let inner = sub["subattributes"] as? [[String: Any]], name == "insets" || name == "edges" {
                let vals = inner.compactMap { s -> String? in
                    guard let n = s["name"] as? String, let v = s["value"], let d = number(v) else { return nil }
                    return "\(n): \(format(d))"
                }
                if !vals.isEmpty { parts.append(vals.joined(separator: ", ")) }
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    static func format(_ v: Double) -> String {
        if v == v.rounded() { return String(Int(v)) }
        return String(format: "%.1f", v)
    }
}

/// The text SwiftUI laid out (`StyledTextContentView`): the attributed string with its real font
/// and line height, and the line limit. Present for texts SwiftUI has measured; newer systems
/// record more of it. A text laid out with TextKit 2 (`.lineHeight(…)`, a selectable text) has
/// no string in the debug data: the agent reads the text storage the data names, and puts the
/// font's name and size and the paragraph style's description below it (`TextStorage`).
struct ResolvedText {
    /// The string as laid out and drawn. A Text that formats a date relative to now is formatted
    /// again whenever its value is read, but redrawn only when SwiftUI updates it: what the
    /// screen shows is this (issue #15).
    var string: String?
    /// UIKit: the text style its font was made from (`UICTFontTextStyleCallout` → `callout`).
    var textStyle: String?
    var fontName: String?
    var fontSize: Double?
    var bold: Bool?
    var lineLimit: Int?
    var shrinks = false
    /// The distance between baselines the text was given (`.lineHeight(…)`), in points.
    var lineHeight: Double?

    init?(_ value: [String: Any]) {
        var found = false
        var fontName: String?, fontSize: Double?, bold: Bool?, lineLimit: Int?, shrinks = false
        var described: String?
        var textStyle: String?
        // What the agent read from the text storage of a text laid out with TextKit 2.
        var storedName: String?, storedSize: Double?, storedStyle: String?
        func walk(_ attr: [String: Any], depth: Int) {
            let name = attr["name"] as? String
            if name == "string", let string = attr["value"] as? String, let font = Self.font(in: string) {
                (fontName, fontSize, bold) = font
                described = string
                found = true
                if let style = Self.textStyle(in: string) { (textStyle, bold) = (style.style, style.bold) }
            } else if attr["readableType"] as? String == "NSTextContentStorage" {
                for sub in attr["subattributes"] as? [[String: Any]] ?? [] {
                    if sub["name"] as? String == "fontName", let value = sub["value"] as? String, !value.isEmpty { storedName = value }
                    if sub["name"] as? String == "fontSize", let value = sub["value"], let size = SwiftUIDebugParser.number(value), size > 0 { storedSize = size }
                    if sub["name"] as? String == "paragraphStyle", let value = sub["value"] as? String { storedStyle = value }
                }
            } else if name == "lineLimit", let v = attr["value"], let n = SwiftUIDebugParser.number(v), n >= 1 {
                lineLimit = Int(n)
            } else if name == "minScaleFactor", let v = attr["value"], let n = SwiftUIDebugParser.number(v), n < 1 {
                shrinks = true
            }
            guard depth < 4 else { return }
            for sub in attr["subattributes"] as? [[String: Any]] ?? [] { walk(sub, depth: depth + 1) }
        }
        walk(value, depth: 0)
        if let storedName, let storedSize {
            (fontName, fontSize, bold) = (storedName, storedSize, Self.isHeavy(storedName))
            found = true
        }
        guard found else { return nil }
        (self.fontName, self.fontSize, self.bold, self.lineLimit, self.shrinks) = (fontName, fontSize, bold, lineLimit, shrinks)
        if storedName == nil { self.textStyle = textStyle }
        self.string = described.flatMap { Self.drawnString(in: $0) }
        if let storedStyle {
            self.lineHeight = Self.lineHeight(inParagraphStyle: storedStyle[...], fontSize: fontSize)
        } else {
            self.lineHeight = described.flatMap { Self.lineHeight(in: $0, fontSize: fontSize) }
        }
    }

    /// `.SFNS-Semibold`, `.SFUI-Bold`: a weight the text styles' bold has.
    static func isHeavy(_ fontName: String) -> Bool {
        ["Semibold", "Bold", "Heavy", "Black"].contains { fontName.hasSuffix("-" + $0) }
    }

    /// The first `StyledTextContentView` below a node, framed nodes included: a selectable text
    /// (`.textSelection(.enabled)`) keeps it under framed nodes of its own (macOS: the selection
    /// highlight's), where the frameless chain does not reach.
    static func first(below raw: [String: Any], depth: Int = 0) -> ResolvedText? {
        guard depth < 24 else { return nil }
        for child in raw["children"] as? [[String: Any]] ?? [] {
            let properties = child["properties"] as? [[String: Any]] ?? []
            func attribute(_ id: Int) -> [String: Any]? {
                properties.first { $0["id"] as? Int == id }?["attribute"] as? [String: Any]
            }
            if attribute(0)?["readableType"] as? String == "StyledTextContentView", let value = attribute(1), let resolved = ResolvedText(value) {
                return resolved
            }
            if let resolved = first(below: child, depth: depth + 1) { return resolved }
        }
        return nil
    }

    /// `.lineHeight(…)` as a paragraph style's description has it, in points between baselines:
    /// `BaselineInterval Multiple 1.6` is that many times the font's size (measured: 13pt text is
    /// 20.8pt a line, not 1.6 of its 16pt line), `Leading 6` the size plus 6pt, `Exact 30` 30pt.
    ///
    /// Read in the paragraph style's own line only: the description starts with the text that
    /// is shown, which may say anything.
    static func lineHeight(in description: String, fontSize: Double?) -> Double? {
        guard let style = description.range(of: "\n    NSParagraphStyle = \"") else { return nil }
        return lineHeight(inParagraphStyle: description[style.upperBound...], fontSize: fontSize)
    }

    /// The same, in a paragraph style's own description (its first line: the tab stops follow).
    static func lineHeight(inParagraphStyle style: Substring, fontSize: Double?) -> Double? {
        let line = style.prefix(while: { $0 != "\n" })
        guard let start = line.range(of: "BaselineInterval ") else { return nil }
        let words = line[start.upperBound...].prefix(48).split(separator: " ")
        guard words.count >= 2, let value = Double(words[1]) else { return nil }
        let height: Double? = switch words[0] {
        case "Exact": value
        case "Multiple": fontSize.map { $0 * value }
        case "Leading": fontSize.map { $0 + value }
        default: nil
        }
        return height.flatMap { $0 > 0 ? $0 : nil }
    }

    /// The font in an attributed string's description.
    /// AppKit: `NSFont = "\".SFNS-Regular 13.00 pt. P [] (0x…) …\""` — the exact font;
    /// UIKit: `NSFont = "<UICTFont: 0x…> font-family: \"…\"; font-weight: bold; …; font-size: 22.00pt"`.
    ///
    /// Read where an attribute starts a line: the description begins with the text that is
    /// shown, which may say `NSFont = "` itself.
    static func font(in description: String) -> (name: String?, size: Double?, bold: Bool?)? {
        guard let start = description.range(of: "\n    NSFont = \"") else { return nil }
        let line = description[start.upperBound...].prefix(while: { $0 != "\n" })
        // UIKit's description gives a family, "normal" or "bold" and a size: not enough to measure
        // with (a semibold reads "bold"), so the text style and the frame stay the source there.
        if line.contains("font-size: ") { return (nil, nil, nil) }
        guard let end = line.range(of: " pt.") else { return nil }
        let words = line[..<end.lowerBound].split(separator: " ")
        guard words.count >= 2, let size = Double(words[words.count - 1]) else { return nil }
        let name = words.dropLast().joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "\\\""))
        return (name.isEmpty ? nil : name, size, isHeavy(name))
    }

    /// UIKit's description of a text-style font: `font-family: "UICTFontTextStyleCallout"`, or
    /// `…EmphasizedCallout` for a bold one. The style is what SwiftUI resolved (a `.font(.callout)`
    /// on a List row's content leaves no trace elsewhere in the debug data: issue #20).
    static func textStyle(in description: String) -> (style: String, bold: Bool?)? {
        guard let start = description.range(of: "\n    NSFont = \"") else { return nil }
        let line = description[start.upperBound...].prefix(while: { $0 != "\n" })
        guard let family = line.range(of: "UICTFontTextStyle") else { return nil }
        var name = String(line[family.upperBound...].prefix(while: { $0.isLetter || $0.isNumber }))
        var bold: Bool?
        for prefix in ["Emphasized", "Italic", "Short", "Tall"] where name.hasPrefix(prefix) {
            if prefix == "Emphasized" { bold = true }
            name.removeFirst(prefix.count)
        }
        let styles = ["Title0": "largeTitle", "LargeTitle": "largeTitle", "Title1": "title", "Title2": "title2", "Title3": "title3",
                      "Headline": "headline", "Body": "body", "Callout": "callout", "Subhead": "subheadline",
                      "Subheadline": "subheadline", "Footnote": "footnote", "Caption1": "caption", "Caption2": "caption2"]
        guard let style = styles[name] else { return nil }
        return (style, bold)
    }

    /// The text of an attributed string's description: each run is its text, then its
    /// attributes as `{\n    Key = value;\n}`. nil when the description is not in that form.
    static func drawnString(in description: String) -> String? {
        var result = ""
        var rest = description[...]
        var any = false
        while !rest.isEmpty {
            guard let open = rest.range(of: "{\n    ") else {
                // Text after the last run's attributes: not this form.
                return nil
            }
            // Attributes are `    Key = value;` lines; a brace in the text itself ("{\n    print(1)\n}") is text.
            guard let close = rest[open.upperBound...].range(of: "\n}"),
                  rest[open.lowerBound..<close.lowerBound].dropFirst(2).split(separator: "\n").allSatisfy(isAttributeLine) else {
                result += rest[..<open.upperBound]
                rest = rest[open.upperBound...]
                continue
            }
            result += rest[..<open.lowerBound]
            rest = rest[close.upperBound...]
            any = true
        }
        return any && !result.isEmpty ? result : nil
    }

    /// `    NSFont = "…";`
    private static func isAttributeLine(_ line: Substring) -> Bool {
        guard line.hasPrefix("    "), line.hasSuffix(";"), let eq = line.range(of: " = ") else { return false }
        let key = line[line.index(line.startIndex, offsetBy: 4)..<eq.lowerBound]
        return !key.isEmpty && key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }
    }

    func apply(to info: inout TextInfo?) {
        guard info != nil else { return }
        if let string, !string.contains("\u{FFFC}") {
            info?.string = string
            info?.drawn = true
        }
        if let textStyle { info?.textStyle = textStyle }
        if let fontName { info?.fontName = fontName }
        if let fontSize { info?.fontSize = fontSize }
        if let bold { info?.bold = bold }
        if let lineLimit { info?.maxLines = lineLimit }
        if let lineHeight { info?.lineHeight = lineHeight }
    }
}

/// What the debug data says about a font. SwiftUI serializes fonts only partly: a `.bold()`
/// font loses its base style, so this is a hint the agent completes or guesses.
struct FontHint {
    var style: String?
    var size: Double?
    var bold: Bool

    init?(_ value: [String: Any]) {
        var style: String?
        var size: Double?
        var bold = false
        var sawFont = false
        func walk(_ attr: [String: Any]) {
            let readable = attr["readableType"] as? String ?? ""
            if readable == "Font" || readable.hasPrefix("FontBox") { sawFont = true }
            if readable.contains("BoldModifier") { bold = true }
            if readable == "Font.TextStyle", let v = attr["value"] as? [String: Any], let key = v.keys.first {
                style = key
            }
            if attr["name"] as? String == "size", readable == "CGFloat", let v = attr["value"], let n = SwiftUIDebugParser.number(v) {
                size = n
            }
            if readable == "Font.Weight" || readable.hasSuffix("Weight"), let sub = attr["subattributes"] as? [[String: Any]],
               let v = sub.first?["value"], let n = SwiftUIDebugParser.number(v), n >= 0.3 {
                bold = true
            }
            for sub in attr["subattributes"] as? [[String: Any]] ?? [] { walk(sub) }
        }
        walk(value)
        guard sawFont else { return nil }
        self.style = style
        self.size = size
        self.bold = bold
    }
}
