@testable import APVTCore
@testable import APVTModel
import Foundation
import Testing

/// Issues #15–#22: what the tree says a screen shows, and what a tap picks.
@Suite("Reading screens and picking taps")
struct ReadingAndTapTests {
    // MARK: - Raw SwiftUI debug data

    func raw(_ type: String, frame: [Double]? = nil, value: [String: Any]? = nil, _ children: [[String: Any]] = []) -> [String: Any] {
        var properties: [[String: Any]] = [["id": 0, "attribute": ["readableType": type, "type": "SwiftUI.\(type)", "flags": 0]]]
        if let value { properties.append(["id": 1, "attribute": value]) }
        if let frame {
            properties.append(["id": 3, "attribute": ["value": [frame[0], frame[1]]]])
            properties.append(["id": 4, "attribute": ["value": [frame[2], frame[3]]]])
        }
        return ["properties": properties, "children": Array(children.reversed())]
    }

    func text(_ value: [String: Any], frame: [Double], _ children: [[String: Any]] = []) -> [String: Any] {
        raw("Text", frame: frame, value: ["readableType": "Text", "subattributes": [value]], children)
    }

    func verbatim(_ string: String) -> [String: Any] {
        ["name": "storage", "readableType": "Text.Storage", "subattributes": [["name": "verbatim", "readableType": "String", "value": string]]]
    }

    /// What `StyledTextContentView` records: the attributed string as UIKit describes it.
    func styled(_ runs: [String], style: String = "Body") -> [String: Any] {
        let attributes = "{\n    NSColor = \"UIExtendedSRGBColorSpace 0 0 0 1\";\n    NSFont = \"<UICTFont: 0x1> font-family: \\\"UICTFontTextStyle\(style)\\\"; font-weight: normal; font-style: normal; font-size: 16.00pt\";\n}"
        let string: [String: Any] = ["name": "string", "readableType": "NSConcreteMutableAttributedString",
                                     "value": runs.map { $0 + attributes }.joined()]
        return raw("StyledTextContentView", value: ["readableType": "StyledTextContentView", "subattributes": [string]])
    }

    func all(_ nodes: [Node]) -> [Node] {
        nodes.flatMap { [$0] + all($0.children) }
    }

    /// #22: the base of a type name is read without splitting its arguments, and splitting is
    /// unchanged.
    @Test func genericBaseAgreesWithSplitGeneric() {
        let names = ["_ShapeView<Circle, Color>", "Text", "Foo<Bar>.Baz", "ModifiedContent<A<B, (C, D)>, E>", "Pack{A<B>}", "X<>", "Ä<ö, ü>"]
        for name in names {
            #expect(SwiftUIDebugParser.genericBase(name) == SwiftUIDebugParser.splitGeneric(name).base)
        }
        #expect(SwiftUIDebugParser.splitGeneric("ModifiedContent<A<B, (C, D)>, E>").arguments == ["A<B, (C, D)>", "E"])
        #expect(SwiftUIDebugParser.splitGeneric("Ä<ö, ü>").arguments == ["ö", "ü"])
        #expect(SwiftUIDebugParser.modifierName("_TraitWritingModifier<LayoutPriorityTraitKey>") == "layoutPriority")
    }

    /// #21: a button style's body laid out with no action above it (a ContentUnavailableView's
    /// actions) is the button; one under a button's action stays inside that button.
    @Test func aButtonStylesBodyWithoutAnActionIsTheButton() {
        let body = "VStack<ResolvedButtonStyleBody<BorderlessButtonStyleBase>>"
        let alone = SwiftUIDebugParser.parse(nodes: [
            raw("VStack<TupleView>", frame: [0, 0, 100, 60], [raw(body, frame: [10, 10, 32, 18], [text(verbatim("Stop"), frame: [10, 10, 32, 18])])]),
        ])
        let stop = all(alone).first { $0.detail == body }
        #expect(stop?.type == "Button" && stop?.role == .control && stop?.has("interactive") == true)

        let action: [String: Any] = raw("ButtonActionModifier<Gesture>", [raw(body, frame: [10, 10, 32, 18], [text(verbatim("Go"), frame: [10, 10, 32, 18])])])
        let pressed = SwiftUIDebugParser.parse(nodes: [raw("AccessibilityAttachmentModifier", frame: [0, 0, 100, 60], [action])])
        #expect(all(pressed).filter { $0.type == "Button" }.count == 1)
    }

    /// #20: the text style UIKit resolved names the font, where nothing else in the data does
    /// (a List row's `.font(.callout)`).
    @Test func theResolvedTextStyleNamesTheFont() {
        #expect(ResolvedText.textStyle(in: "直す{\n    NSFont = \"<UICTFont: 0x1> font-family: \\\"UICTFontTextStyleCallout\\\"; font-size: 16.00pt\";\n}")?.style == "callout")
        let emphasized = ResolvedText.textStyle(in: "a{\n    NSFont = \"<UICTFont: 0x1> font-family: \\\"UICTFontTextStyleEmphasizedSubhead\\\"\";\n}")
        #expect(emphasized?.style == "subheadline" && emphasized?.bold == true)
        #expect(ResolvedText.textStyle(in: "a{\n    NSFont = \"<UICTFont: 0x1> font-family: \\\".SFUI-Regular\\\"\";\n}") == nil)

        // A bordered button's label: its Text is not laid out on its own (no frame).
        let unframed = raw("Text", value: ["readableType": "Text", "subattributes": [verbatim("直す")]], [styled(["直す"], style: "Callout")])
        let nodes = SwiftUIDebugParser.parse(nodes: [raw("ModifiedContent", frame: [0, 0, 100, 40], [
            raw("ButtonActionModifier<Gesture>", [raw("HStack<ButtonStyleConfiguration.Label>", frame: [48, 119, 30, 19.3], [unframed])]),
        ])])
        let owner = all(nodes).first { $0.text?.string == "直す" }
        #expect(owner?.has("textNotLaidOut") == true && owner?.text?.textStyle == "callout")
    }

    /// #15: the string a Text shows is the one it was drawn with, not the one formatting its
    /// value again gives (a date relative to now).
    @Test func aTextReadsAsItWasDrawn() {
        #expect(ResolvedText.drawnString(in: "50 秒前{\n    NSFont = \"x\";\n}に校正{\n    NSLanguage = en;\n}") == "50 秒前に校正")
        #expect(ResolvedText.drawnString(in: "Use {name}{\n    NSFont = \"x\";\n}") == "Use {name}")
        #expect(ResolvedText.drawnString(in: "no attributes") == nil)
        // A brace in the text is text.
        #expect(ResolvedText.drawnString(in: "f() {\n    print(1)\n}{\n    NSFont = \"x\";\n}") == "f() {\n    print(1)\n}")

        let nodes = SwiftUIDebugParser.parse(nodes: [
            text(verbatim("2 分前に校正"), frame: [148.8, 440.8, 104.3, 20.3], [styled(["50 秒前", "に校正"])]),
        ])
        let shown = nodes.first?.text
        #expect(shown?.string == "50 秒前に校正" && shown?.drawn == true)
    }

    // MARK: - Snapshots

    func node(_ type: String, _ source: NodeSource = .swiftui, role: Role = .container, frame: Rect, identifier: String? = nil,
              label: String? = nil, text: String? = nil, modifiers: [String]? = nil, traits: [String] = [], scroll: ScrollInfo? = nil,
              _ children: [Node] = []) -> Node {
        var n = Node(source: source, type: type, role: role, frame: frame, identifier: identifier, label: label,
                     text: text.map(TextInfo.init(string:)), modifiers: modifiers, scroll: scroll, children: children)
        traits.forEach { n.addTrait($0) }
        return n
    }

    func snapshot(_ children: [Node]) -> IndexedSnapshot {
        let window = node("UIWindow", .uikit, role: .window, frame: Rect(x: 0, y: 0, width: 402, height: 874), children)
        return IndexedSnapshot(Snapshot(platform: Snapshot.iOSSimulator, app: AppInfo(bundleId: "x", name: "X", pid: 1, osVersion: "27.0"),
                                        screen: ScreenInfo(width: 402, height: 874, scale: 3, safeArea: .zero), windows: [window]))
    }

    /// #17: an identifier the app set reaches a toolbar button in the navigation bar; a text
    /// does not, and the tap's error says how to reach it.
    @Test func anIdentifierReachesSystemChrome() throws {
        let bar = node("UINavigationBar", .uikit, frame: Rect(x: 0, y: 62, width: 402, height: 44), traits: ["system"], [
            node("_UIButtonBarButton", .uikit, frame: Rect(x: 346, y: 66, width: 36, height: 36), identifier: "add", label: "Add", traits: ["internal"]),
        ])
        let s = snapshot([node("Text", role: .text, frame: Rect(x: 0, y: 400, width: 60, height: 20), text: "taps: 0"), bar])
        #expect(try NodeSelector("#add").select(in: s).map(\.node.type) == ["_UIButtonBarButton"])
        #expect(try NodeSelector("text:Add").select(in: s).isEmpty)
        #expect(try NodeSelector("text:Add").systemOnly(in: s).count == 1)
        // An identifier the app's own content has keeps to it.
        let both = snapshot([node("Button", role: .control, frame: Rect(x: 0, y: 400, width: 60, height: 20), identifier: "add"), bar])
        #expect(try NodeSelector("#add").select(in: both).map(\.node.type) == ["Button"])
    }

    /// #18: a segmented Picker's option is a 0x0 Text; the UISegment that draws it is tapped.
    @Test func aTextSwiftUIDidNotLayOutIsTappedWhereItIsDrawn() throws {
        let zero = Rect(x: 0, y: 0, width: 0, height: 0)
        let s = snapshot([
            node("SegmentedControl", role: .control, frame: Rect(x: 16, y: 415, width: 370, height: 31), [
                node("Text", role: .text, frame: zero, text: "First"), node("Text", role: .text, frame: zero, text: "Second"),
            ]),
            node("UISegmentedControl", .uikit, role: .control, frame: Rect(x: 16, y: 415, width: 370, height: 32), traits: ["internal"], [
                node("UISegment", .uikit, frame: Rect(x: 201, y: 415, width: 185, height: 32), label: "Second", [
                    node("UISegmentLabel", .uikit, role: .text, frame: Rect(x: 270, y: 423, width: 46, height: 15), text: "Second"),
                ]),
                node("UISegment", .uikit, frame: Rect(x: 16, y: 415, width: 185, height: 32), label: "First"),
            ]),
        ])
        let second = try #require(NodeSelector("text:Second").select(in: s).first)
        #expect(Session.drawnBy(second, in: s)?.node.type == "UISegment")
        #expect(Session.drawnBy(second, in: s)?.frame.x == 201)
        let segment = try #require(s.entries.first { $0.node.type == "UISegment" })
        #expect(Session.drawnBy(segment, in: s) == nil)
        // Outside a control, a native view with the same text is someone else's.
        let loose = snapshot([node("VStack", frame: Rect(x: 0, y: 0, width: 402, height: 874), [
            node("Text", role: .text, frame: zero, identifier: "title", text: "Delete"),
            node("UIButton", .uikit, role: .control, frame: Rect(x: 10, y: 10, width: 80, height: 40), identifier: "remove", label: "Delete"),
        ])])
        #expect(Session.drawnBy(try #require(NodeSelector("#title").select(in: loose).first), in: loose) == nil)
    }

    /// #16: a List cell kept hidden for reuse folds what it holds in the tree.
    @Test func aHiddenSubtreeIsFolded() {
        let frame = Rect(x: 16, y: 97, width: 370, height: 64)
        let s = snapshot([
            node("ListCollectionViewCell", .uikit, frame: frame, traits: ["hidden", "clips"], [node("Text", role: .text, frame: frame, text: "Alpha")]),
            node("ListCollectionViewCell", .uikit, frame: frame, traits: ["clips"], [node("Text", role: .text, frame: frame, text: "Beta")]),
        ])
        let tree = TreeFormatter().format(s, issues: [])
        #expect(!tree.contains("Alpha") && tree.contains("Beta"))
        #expect(tree.contains("{hidden, clips, 1 node inside folded; --all shows them}"))
        var all = TreeFormatter()
        all.showAll = true
        #expect(all.format(s, issues: []).contains("Alpha"))
        // Under a visible wrapper of the same frame, and under a private view left out.
        let wrapped = snapshot([node("Wrapper", frame: frame, [
            node("ListCollectionViewCell", .uikit, frame: frame, traits: ["hidden"], [node("Text", role: .text, frame: frame, text: "Alpha")]),
        ])])
        #expect(!TreeFormatter().format(wrapped, issues: []).contains("Alpha"))
        let underPrivate = snapshot([node("_UIPrivate", .uikit, frame: frame, traits: ["hidden", "internal"], [
            node("Text", role: .text, frame: Rect(x: 20, y: 100, width: 40, height: 20), text: "Alpha"),
        ])])
        #expect(TreeFormatter().format(underPrivate, issues: []).contains("Alpha"))
        #expect(TreeFormatter().format(underPrivate, issues: []).contains("{hidden}"))
    }

    /// #19: a bar with a background of its own over a list's rows scrolled under it.
    @Test func contentScrolledUnderABarIsNotAnOverlap() {
        let row = Rect(x: 16, y: 810, width: 285, height: 20)
        func screen(background: Bool) -> IndexedSnapshot {
            snapshot([
                node("_UIHostingView", .swiftui, role: .hosting, frame: Rect(x: 0, y: 0, width: 402, height: 874), [
                    node(".background", frame: Rect(x: 0, y: 795, width: 402, height: 44), modifiers: background ? ["background", "padding"] : ["padding"], [
                        node("Button", role: .control, frame: Rect(x: 294, y: 807, width: 96, height: 20), label: "もう一度校正", modifiers: ["button"], traits: ["interactive"]),
                    ]),
                ]),
                node("UICollectionView", .uikit, role: .scroll, frame: Rect(x: 0, y: 0, width: 402, height: 874),
                     scroll: ScrollInfo(contentWidth: 402, contentHeight: 981, offsetX: 0, offsetY: -62, enabled: true), [
                         node("Text", role: .text, frame: row, text: "指摘 8：本文の説明がここに入ります。"),
                     ]),
            ])
        }
        let covered = screen(background: true)
        #expect(Analyzer(for: covered.snapshot).analyze(covered).filter { $0.rule == .overlap }.isEmpty)
        let bare = screen(background: false)
        #expect(Analyzer(for: bare.snapshot).analyze(bare).contains { $0.rule == .overlap })
        // A background behind the scroll view too separates nothing.
        var behind = bare.snapshot
        behind.windows[0].children = [node("ZStack", frame: Rect(x: 0, y: 0, width: 402, height: 874), modifiers: ["background"], behind.windows[0].children)]
        #expect(Analyzer(for: behind).analyze(IndexedSnapshot(behind)).contains { $0.rule == .overlap })
    }
}
