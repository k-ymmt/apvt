import APVTModel
import Foundation

/// A snapshot with every node numbered (`@N`, pre-order over all windows) and the context
/// each node lives in: ancestors, clipping, scrolling, visibility, system chrome.
public struct IndexedSnapshot: Sendable {
    public struct Entry: Sendable {
        public var ref: Int
        /// The node without its children (they are entries of their own).
        public var node: Node
        public var parent: Int?
        public var ancestors: [Int]
        public var depth: Int
        public var childRefs: [Int]
        /// The visible area left after clipping ancestors that are not scroll views and do
        /// not cover the whole screen or window (those are the screen's job). nil = not clipped.
        /// A clip outside a scroll view is open in the directions that one scrolls: what lies
        /// past it there can be scrolled to.
        public var clipRect: Rect?
        /// The nearest clipping ancestor that produced `clipRect`.
        public var clipper: Int?
        /// The nearest ancestor that scrolls (a UIScrollView that is not a text view).
        public var scrollAncestor: Int?
        /// What the scrolling ancestors show of their content: the intersection of their frames
        /// and of what clips them.
        /// nil = not inside a scroll view.
        public var viewport: Rect?
        /// Hidden, or fully transparent, itself or through an ancestor.
        public var hidden: Bool
        /// System chrome (bars, keyboard) or a framework's private view.
        public var system: Bool
        public var `internal`: Bool
        /// The nearest ancestor that is a control (a text inside a button is the button's).
        public var controlAncestor: Int?
        /// A scrolling ancestor's content is wider than it is: this node can be scrolled to sideways.
        public var sidewaysScroll: Bool = false

        public var frame: Rect { node.frame }
        public var isAppContent: Bool { !system && !`internal` && !hidden }
        public var visibleFrame: Rect? {
            guard let clipRect else { return node.frame }
            return node.frame.intersection(clipRect)
        }
        /// The part on show right now: `visibleFrame` without what is scrolled out of view.
        public var drawnFrame: Rect? {
            guard let visible = visibleFrame else { return nil }
            guard let viewport else { return visible }
            return visible.intersection(viewport)
        }
    }

    public var snapshot: Snapshot
    public var entries: [Entry]

    public init(_ snapshot: Snapshot) {
        var numbered = snapshot
        var entries: [Entry] = []
        var counter = 0
        let screen = snapshot.screen.bounds

        func visit(_ node: inout Node, parent: Int?, ancestors: [Int], clip: Rect?, clipper: Int?, scroll: Int?, viewport: Rect?,
                   hidden: Bool, system: Bool, internalFlag: Bool, control: Int?, sideways: Bool) {
            counter += 1
            let ref = counter
            node.ref = ref
            let isHidden = hidden || node.has("hidden") || (node.alpha ?? 1) < 0.01
            let isSystem = system || node.has("system")
            // A private UIKit / AppKit view hides its native insides, not the SwiftUI content it
            // hosts (SwiftUI lists live in private collection view cells).
            let isInternal = node.has("internal") || (internalFlag && node.source.isNative)
            var entry = Entry(ref: ref, node: node, parent: parent, ancestors: ancestors, depth: ancestors.count,
                              childRefs: [], clipRect: clip, clipper: clipper, scrollAncestor: scroll, viewport: viewport, hidden: isHidden,
                              system: isSystem, internal: isInternal, controlAncestor: control, sidewaysScroll: sideways)
            entry.node.children = []
            let index = entries.count
            entries.append(entry)
            if let parent { entries[parent - 1].childRefs.append(ref) }

            // What this node imposes on its descendants.
            var childClip = clip
            var childClipper = clipper
            var childScroll = scroll
            var childViewport = viewport
            if let scroll = node.scroll {
                childScroll = ref
                childViewport = viewport.map { $0.intersection(node.frame) ?? .zero } ?? node.frame
                if let outer = clip {
                    childViewport = childViewport?.intersection(outer) ?? .zero
                    childClip = IndexedSnapshot.reachable(outer, through: scroll, frame: node.frame)
                }
            } else if node.has("clips"), !node.frame.contains(screen, tolerance: 1) {
                childClip = clip.flatMap { $0.intersection(node.frame) } ?? (clip == nil ? node.frame : Rect.zero)
                childClipper = ref
            }
            let childControl = node.role == .control ? ref : control
            let childSideways = sideways || node.scroll.map { $0.contentWidth > node.frame.width + 0.5 } ?? false
            for i in node.children.indices {
                visit(&node.children[i], parent: ref, ancestors: ancestors + [ref], clip: childClip, clipper: childClipper,
                      scroll: childScroll, viewport: childViewport, hidden: isHidden, system: isSystem, internalFlag: isInternal, control: childControl, sideways: childSideways)
            }
            entries[index].node.ref = ref
        }
        for i in numbered.windows.indices {
            visit(&numbered.windows[i], parent: nil, ancestors: [], clip: nil, clipper: nil, scroll: nil, viewport: nil,
                  hidden: false, system: false, internalFlag: false, control: nil, sideways: false)
        }
        self.snapshot = numbered
        self.entries = entries
    }

    /// What can be brought inside `clip` by scrolling a scroll view in it: the clip, open in the
    /// directions that scrolls. Where the clip cuts the scroll view itself, only as far as there
    /// is content left to scroll: the last rows stay behind the cut.
    private static func reachable(_ clip: Rect, through scroll: ScrollInfo, frame: Rect) -> Rect {
        guard scroll.enabled else { return clip }
        func span(_ clipMin: Double, _ clipMax: Double, _ frameMin: Double, _ frameMax: Double, content: Double, offset: Double) -> (Double, Double) {
            let range = content - (frameMax - frameMin)
            guard range > 0.5 else { return (clipMin, clipMax) }
            let far = 1e9
            let low = frameMin >= clipMin - 1 ? -far : clipMin - max(0, offset)
            let high = frameMax <= clipMax + 1 ? far : clipMax + max(0, range - offset)
            return (low, high)
        }
        let (left, right) = span(clip.minX, clip.maxX, frame.minX, frame.maxX, content: scroll.contentWidth, offset: scroll.offsetX)
        let (top, bottom) = span(clip.minY, clip.maxY, frame.minY, frame.maxY, content: scroll.contentHeight, offset: scroll.offsetY)
        return Rect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// iOS: the presentation a node belongs to (the screen, a sheet over it): each is a
    /// `UITransitionView` right under the window. nil for anything else.
    public func presentation(of e: Entry) -> Int? {
        // ancestors: the window, then its child.
        guard let top = e.ancestors.dropFirst().first, self[top].node.type == "UITransitionView" else { return nil }
        return top
    }

    public subscript(ref: Int) -> Entry {
        entries[ref - 1]
    }

    public func entry(_ ref: Int) -> Entry? {
        ref >= 1 && ref <= entries.count ? entries[ref - 1] : nil
    }

    public func isAncestor(_ a: Int, of b: Int) -> Bool {
        self[b].ancestors.contains(a)
    }

    public func descendants(of ref: Int) -> [Entry] {
        var result: [Entry] = []
        var stack = self[ref].childRefs.reversed().map { $0 }
        while let next = stack.popLast() {
            result.append(self[next])
            stack.append(contentsOf: self[next].childRefs.reversed())
        }
        return result
    }
}
