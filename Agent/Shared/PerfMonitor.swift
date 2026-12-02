import Foundation
import MachO
import QuartzCore

/// `apvt perf`: between `start` and `stop`, AttributeGraph's profiler counts every SwiftUI
/// attribute update (bodies among them) and a display link records the interval before each
/// frame. Nothing runs and nothing is loaded until the first `start`.
///
/// AttributeGraph is private: `AGGraphResetProfile`, `AGGraphStartProfiling`,
/// `AGGraphStopProfiling` (nil: every graph) and `AGGraphArchiveJSON` (writes
/// `$TMPDIR/<name>`, the app container's tmp in a sandbox or the simulator) are looked up with
/// dlsym. The archive holds the app's data in node values: only type names, counts and a row
/// number leave this file, and the file is deleted as soon as it is read.
enum PerfMonitor {
    private typealias GraphFunction = @convention(c) (UnsafeRawPointer?) -> Void
    private typealias ArchiveFunction = @convention(c) (UnsafePointer<CChar>) -> Void

    private struct Symbols {
        var reset: GraphFunction
        var start: GraphFunction
        var stop: GraphFunction
        var archive: ArchiveFunction
    }

    nonisolated(unsafe) private static var link: CADisplayLink?
    nonisolated(unsafe) private static var startedAt: Date?
    nonisolated(unsafe) private static var sequence = 0
    nonisolated(unsafe) private static let frames = FrameRecorder()

    /// The clock of frames and agent work (the display link's).
    static func now() -> CFTimeInterval { CACurrentMediaTime() }

    /// The agent held the main thread from `start` until now (a snapshot for --settle or
    /// inspect): the frames it delayed are apvt's, not the app's.
    @MainActor static func agentWorked(from start: CFTimeInterval) {
        guard startedAt != nil else { return }
        let end = now()
        frames.agentWork.append(PerfFrame(t: end - frames.startedAt, ms: (end - start) * 1000))
    }

    static func handle(_ command: PerfCommand) -> PerfResponse {
        switch command.action {
        case "start":
            switch onMain({ try start() }) {
            case .success: return PerfResponse(running: true, startedAt: startedAt)
            case .failure(let failure): return PerfResponse(running: false, error: failure.message)
            }
        case "stop":
            switch onMain({ try stopAndArchive() }) {
            case .failure(let failure): return PerfResponse(running: false, error: failure.message)
            case .success(let (file, seconds, began, frameList, agentWork, archiveStart)):
                defer { try? FileManager.default.removeItem(atPath: file) }
                var response = PerfResponse(running: false, startedAt: began)
                do {
                    let data = try Data(contentsOf: URL(fileURLWithPath: file))
                    let (bodies, totals) = try read(data)
                    response.bodies = bodies
                    response.totals = totals
                } catch {
                    return PerfResponse(running: false, error: "could not read AttributeGraph's archive \(file): \(error)")
                }
                response.seconds = seconds
                response.frames = frameList
                response.agentWork = agentWork
                response.archiveMs = Int(Date().timeIntervalSince(archiveStart) * 1000)
                return response
            }
        case "status":
            return PerfResponse(running: startedAt != nil, startedAt: startedAt)
        default:
            return PerfResponse(running: startedAt != nil, error: "perf: unknown action \(command.action) (start, stop, status)")
        }
    }

    private static func onMain<T: Sendable>(_ body: @MainActor @Sendable () throws -> T) -> Result<T, AgentFailure> {
        DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                let start = Date()
                defer { CrashMonitor.agentWorked(Date().timeIntervalSince(start)) }
                do { return .success(try body()) } catch let failure as AgentFailure { return .failure(failure) } catch {
                    return .failure(AgentFailure("\(error)"))
                }
            }
        }
    }

    nonisolated(unsafe) private static let symbols: Result<Symbols, AgentFailure> = {
        let path = "/System/Library/PrivateFrameworks/AttributeGraph.framework/AttributeGraph"
        guard let handle = dlopen(path, RTLD_NOW | RTLD_NOLOAD) ?? dlopen(path, RTLD_NOW) else {
            return .failure(AgentFailure("AttributeGraph is not loaded in this app (no SwiftUI?): \(String(cString: dlerror()))"))
        }
        var missing: [String] = []
        func find<T>(_ name: String, _ type: T.Type) -> T? {
            guard let symbol = dlsym(handle, name) else { missing.append(name); return nil }
            return unsafeBitCast(symbol, to: type)
        }
        let reset = find("AGGraphResetProfile", GraphFunction.self)
        let start = find("AGGraphStartProfiling", GraphFunction.self)
        let stop = find("AGGraphStopProfiling", GraphFunction.self)
        let archive = find("AGGraphArchiveJSON", ArchiveFunction.self)
        guard let reset, let start, let stop, let archive else {
            return .failure(AgentFailure("this OS's AttributeGraph has no \(missing.joined(separator: ", ")) (private API, looked up by name)"))
        }
        return .success(Symbols(reset: reset, start: start, stop: stop, archive: archive))
    }()

    @MainActor private static func start() throws {
        let ag = try symbols.get()
        if startedAt != nil {
            ag.stop(nil)
            link?.invalidate()
        }
        ag.reset(nil)
        ag.start(nil)
        frames.reset()
        link = PerfPlatform.displayLink(target: frames, selector: #selector(FrameRecorder.tick(_:)))
        link?.add(to: .main, forMode: .common)
        startedAt = Date()
        frames.startedAt = CACurrentMediaTime()
    }

    @MainActor private static func stopAndArchive() throws -> (String, Double, Date, [PerfFrame]?, [PerfFrame], Date) {
        let ag = try symbols.get()
        guard let began = startedAt else {
            throw AgentFailure("no perf window is open")
        }
        ag.stop(nil)
        let hadLink = link != nil
        link?.invalidate()
        link = nil
        startedAt = nil
        let seconds = Date().timeIntervalSince(began)
        let archiveStart = Date()
        sequence += 1
        let name = "apvt-perf-\(getpid())-\(sequence).json"
        name.withCString { ag.archive($0) }
        let file = (NSTemporaryDirectory() as NSString).appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file) else {
            throw AgentFailure("AttributeGraph wrote no archive at \(file)")
        }
        return (file, seconds, began, hadLink ? frames.list : nil, frames.agentWork, archiveStart)
    }

    // MARK: - The archive

    /// `{graphs: [{types: [{name}], nodes: [{type: <index into types>, profile?}], edges: [{src, dst}]}]}`
    /// (edges and node types are indices). Body nodes are typed
    /// `DynamicBody<ViewBodyAccessor<X>, …>` or `StaticBody<ModifierBodyAccessor<X>, …>`.
    static func read(_ data: Data) throws -> ([PerfBody], PerfGraphTotals) {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let graphs = root["graphs"] as? [[String: Any]] else {
            throw AgentFailure("no graphs in the archive")
        }
        var bodies: [PerfBody] = []
        var totals = PerfGraphTotals(graphs: graphs.count, updates: 0, changes: 0, ms: 0)
        var moduleCache: [String: String?] = [:]
        for graph in graphs {
            // The graph's own update_count is not reset with the profile: the nodes' are.
            totals.ms += (graph["update_total"] as? Double ?? 0) * 1000
            let types = (graph["types"] as? [[String: Any]] ?? []).map { $0["name"] as? String ?? "" }
            let nodes = graph["nodes"] as? [[String: Any]] ?? []
            for node in nodes {
                guard let profile = node["profile"] as? [String: Any] else { continue }
                totals.updates += profile["update_count"] as? Int ?? 0
                totals.changes += profile["change_count"] as? Int ?? 0
            }
            // Which types are bodies, once per type.
            var accessor: [Int: (name: String, modifier: Bool)] = [:]
            for (i, name) in types.enumerated() {
                if let parsed = bodyType(name) { accessor[i] = parsed }
            }
            guard !accessor.isEmpty else { continue }
            var bodyNodes = Set<Int>()
            for (index, node) in nodes.enumerated() {
                if let type = node["type"] as? Int, accessor[type] != nil { bodyNodes.insert(index) }
            }
            // A ForEach row's input: the row view's value, from which only a number is taken.
            var hints: [Int: String] = [:]
            for edge in graph["edges"] as? [[String: Any]] ?? [] {
                guard let dst = edge["dst"] as? Int, bodyNodes.contains(dst), hints[dst] == nil,
                      let src = edge["src"] as? Int, src < nodes.count,
                      let type = nodes[src]["type"] as? Int, type < types.count,
                      types[type].hasPrefix("ForEachChild"),
                      let value = nodes[src]["value"] as? String else { continue }
                hints[dst] = rowNumber(value)
            }
            for (index, node) in nodes.enumerated() {
                guard let type = node["type"] as? Int, let body = accessor[type] else { continue }
                let profile = node["profile"] as? [String: Any]
                let base = String(body.name.prefix { $0 != "<" })
                let module: String?
                if let cached = moduleCache[base] { module = cached } else {
                    module = Self.module(of: base)
                    moduleCache[base] = module
                }
                bodies.append(PerfBody(type: body.name, modifier: body.modifier, module: module, hint: hints[index],
                                       updates: profile?["update_count"] as? Int ?? 0,
                                       changes: profile?["change_count"] as? Int ?? 0,
                                       ms: (profile?["update_total"] as? Double ?? 0) * 1000))
            }
        }
        return (bodies, totals)
    }

    /// `DynamicBody<ViewBodyAccessor<RowView>, MainThreadFlags>` → (`RowView`, false).
    static func bodyType(_ name: String) -> (name: String, modifier: Bool)? {
        let prefixes = [("DynamicBody<ViewBodyAccessor<", false), ("StaticBody<ViewBodyAccessor<", false),
                        ("DynamicBody<ModifierBodyAccessor<", true), ("StaticBody<ModifierBodyAccessor<", true)]
        guard let (prefix, modifier) = prefixes.first(where: { name.hasPrefix($0.0) }) else { return nil }
        // The accessor's argument ends at its matching ">".
        var depth = 1
        var inner = ""
        for c in name.dropFirst(prefix.count) {
            if c == "<" { depth += 1 }
            if c == ">" { depth -= 1; if depth == 0 { break } }
            inner.append(c)
        }
        return (inner, modifier)
    }

    /// `RowView(_model: …, index: 3)` → `index 3`. Only a number: values are the app's data.
    static func rowNumber(_ value: String) -> String? {
        let pattern = #"\b(index|row|offset|position|number|id|i)\s*:\s*(-?\d{1,9})\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let label = Range(match.range(at: 1), in: value), let number = Range(match.range(at: 2), in: value) else { return nil }
        return "\(value[label]) \(value[number])"
    }

    /// `app`: a type defined in the app bundle (its executable, its debug dylib, its
    /// frameworks); `swiftui`: SwiftUI's own (non-generic) type; nil: not told.
    static func module(of type: String) -> String? {
        let name = String(type.split(separator: ".").last ?? Substring(type))
        if appTypes.contains(name) { return "app" }
        guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return nil }
        for module in ["SwiftUI", "SwiftUICore"] {
            if _typeByName("\(module.utf8.count)\(module)\(name.utf8.count)\(name)V") != nil { return "swiftui" }
        }
        return nil
    }

    /// The names of the Swift types defined in the images loaded from the app bundle, from
    /// their `__swift5_types` records (generic and nested types included).
    nonisolated(unsafe) static let appTypes: Set<String> = {
        var names = Set<String>()
        let bundle = Bundle.main.bundlePath + "/"
        for i in 0..<_dyld_image_count() {
            guard let path = _dyld_get_image_name(i).map({ String(cString: $0) }), path.hasPrefix(bundle),
                  let header = _dyld_get_image_header(i) else { continue }
            var size: UInt = 0
            let image = UnsafeRawPointer(header).assumingMemoryBound(to: mach_header_64.self)
            guard let section = getsectiondata(image, "__TEXT", "__swift5_types", &size) else { continue }
            let records = UnsafeRawPointer(section)
            for k in 0..<Int(size) / 4 {
                let record = records + k * 4
                let offset = record.load(as: Int32.self)
                // The low bits: 0 a direct descriptor, 1 an indirect one; others are ObjC.
                var descriptor = record + Int(offset & ~3)
                switch offset & 3 {
                case 0: break
                case 1: descriptor = descriptor.load(as: UnsafeRawPointer.self)
                default: continue
                }
                // flags (4 bytes), parent (relative, 4), name (relative, 4).
                let nameField = descriptor + 8
                let name = nameField + Int(nameField.load(as: Int32.self))
                names.insert(String(cString: name.assumingMemoryBound(to: CChar.self)))
            }
        }
        return names
    }()
}

/// The time between frames, as a display link on the main run loop sees it: a body that
/// blocks the main thread for 30 ms delays the next callback by as much.
final class FrameRecorder: NSObject {
    nonisolated(unsafe) var startedAt: CFTimeInterval = 0
    nonisolated(unsafe) private var last: CFTimeInterval = 0
    nonisolated(unsafe) private(set) var list: [PerfFrame] = []
    /// When the agent itself held the main thread: t is the end, ms the length.
    nonisolated(unsafe) var agentWork: [PerfFrame] = []

    func reset() {
        last = 0
        list = []
        agentWork = []
    }

    @objc func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        if last > 0 { list.append(PerfFrame(t: now - startedAt, ms: (now - last) * 1000)) }
        last = now
    }
}
