import Foundation
#if canImport(UIKit)
import UIKit
typealias PlatformFont = UIFont
#else
import AppKit
typealias PlatformFont = NSFont
#endif

/// The font and paragraph style of a text SwiftUI lays out with TextKit 2.
///
/// A `Text` with `.lineHeight(…)`, and a selectable one, is laid out by an `NSTextLayoutManager`,
/// and its debug data has no attributed string for it (the other texts have one, with the font,
/// under `text/cache/string`): only `"<NSTextContentStorage: 0x…>"`, the description of the
/// storage that holds it (measured on macOS 27 and iOS 27). The storage is read here, and what
/// the parser needs is put below that attribute: `fontName`, `fontSize` and `paragraphStyle`
/// (its description, where the line height is). Not the string's own description: that starts
/// with the text that is shown, which may read like an attribute.
///
/// The font itself is kept for `TextMeasure` to measure that text with: a name and a size do
/// not say everything about a font (italic, a width, a face of its own).
///
/// A string in more than one font is left as it was: one font does not measure it.
@MainActor
enum TextStorage {
    private static let type = "NSTextContentStorage"

    /// The nodes of a hosting view, with the string of every text storage they name. The fonts
    /// kept are those of this hosting view: its texts are measured before the next one is read.
    static func completed(_ nodes: [[String: Any]]) -> [[String: Any]] {
        fonts.removeAll(keepingCapacity: true)
        return nodes.map { changed($0) ?? $0 }
    }

    /// The font of the text storage that held this string in a font of this name and size. nil
    /// when two storages held it in fonts that differ in something else (tabular digits): which
    /// one a node is cannot be told.
    static func font(of string: String, named name: String, size: Double) -> PlatformFont? {
        fonts[Key(string: string, name: name, size: size)] ?? nil
    }

    private struct Key: Hashable {
        var string: String
        var name: String
        var size: Double
    }

    private static var fonts: [Key: PlatformFont?] = [:]

    /// nil: nothing below this node names a text storage (most nodes: they are not copied).
    private static func changed(_ node: [String: Any]) -> [String: Any]? {
        var result: [String: Any]?
        if var properties = node["properties"] as? [[String: Any]],
           let index = properties.firstIndex(where: { $0["id"] as? Int == 1 }),
           let value = properties[index]["attribute"] as? [String: Any],
           (value["readableType"] as? String)?.contains("StyledTextContentView") == true,
           let completed = changed(attribute: value, depth: 0) {
            properties[index]["attribute"] = completed
            result = node
            result?["properties"] = properties
        }
        if var children = node["children"] as? [[String: Any]] {
            var any = false
            for index in children.indices {
                if let child = changed(children[index]) {
                    children[index] = child
                    any = true
                }
            }
            if any {
                result = result ?? node
                result?["children"] = children
            }
        }
        return result
    }

    private static func changed(attribute: [String: Any], depth: Int) -> [String: Any]? {
        if attribute["readableType"] as? String == type {
            guard let description = attribute["value"] as? String, let storage = storage(description),
                  let below = attributes(of: storage) else { return nil }
            var attribute = attribute
            attribute["subattributes"] = below
            return attribute
        }
        guard depth < 4, var subattributes = attribute["subattributes"] as? [[String: Any]] else { return nil }
        var any = false
        for index in subattributes.indices {
            if let sub = changed(attribute: subattributes[index], depth: depth + 1) {
                subattributes[index] = sub
                any = true
            }
        }
        guard any else { return nil }
        var attribute = attribute
        attribute["subattributes"] = subattributes
        return attribute
    }

    /// What goes below the storage's attribute. nil when the string is not in one font from
    /// end to end.
    private static func attributes(of storage: NSTextContentStorage) -> [[String: Any]]? {
        guard let string = storage.attributedString, string.length > 0 else { return nil }
        let whole = NSRange(location: 0, length: string.length)
        var run = NSRange()
        guard let font = string.attribute(.font, at: 0, longestEffectiveRange: &run, in: whole) as? PlatformFont,
              run.length == whole.length else { return nil }
        var (name, size) = (font.fontName, Double(font.pointSize))
        #if !canImport(UIKit)
        // AppKit's `fontName` of a system font has no weight (".AppleSystemUIFont"); its
        // description has (".SFNS-Semibold 13.00 pt. …"), and is what the parser reads for the
        // other texts.
        if let described = ResolvedText.font(in: "\n    NSFont = \"" + font.description), let exact = described.name {
            name = exact
            size = described.size ?? size
        }
        #endif
        var result: [[String: Any]] = [
            ["name": "fontName", "readableType": "String", "flags": 0, "value": name],
            ["name": "fontSize", "readableType": "CGFloat", "flags": 0, "value": size],
        ]
        if let style = string.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle {
            result.append(["name": "paragraphStyle", "readableType": "NSParagraphStyle", "flags": 0, "value": style.description])
        }
        let key = Key(string: string.string, name: name, size: size)
        if let kept = fonts[key] {
            if kept?.isEqual(font) != true { fonts[key] = .some(nil) }
        } else {
            fonts[key] = font
        }
        return result
    }

    /// `<NSTextContentStorage: 0x7ac304e700>` → that storage.
    ///
    /// The address was written while this debug data was made, on this thread and with nothing
    /// run since, and the view graph keeps the storage. It is still only followed when it is a
    /// live allocation large enough for one and its class is exactly the storage's — read from
    /// the memory itself, since taking a reference to something that is not an object would
    /// retain it.
    private static func storage(_ description: String) -> NSTextContentStorage? {
        let prefix = "<\(type): 0x"
        guard description.hasPrefix(prefix), description.hasSuffix(">"),
              let address = UInt(description.dropFirst(prefix.count).dropLast(), radix: 16),
              address % UInt(MemoryLayout<UInt>.alignment) == 0,
              let pointer = UnsafeRawPointer(bitPattern: address),
              let storageClass = NSClassFromString(type), let classMask,
              malloc_size(pointer) >= class_getInstanceSize(storageClass),
              pointer.load(as: UInt.self) & classMask == UInt(bitPattern: Unmanaged.passUnretained(storageClass as AnyObject).toOpaque())
        else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? NSTextContentStorage
    }

    /// The bits of an object's first word that are its class (`objc_debug_isa_class_mask`,
    /// which the Objective-C runtime exports for debuggers).
    private static let classMask: UInt? = {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_debug_isa_class_mask")?.load(as: UInt.self)
    }()
}
