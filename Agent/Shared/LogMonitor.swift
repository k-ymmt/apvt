import Foundation
import MachO
import OSLog

/// What the app logs: `os_log` / `Logger` / `NSLog` come from the process's own log store
/// (`OSLogStore(scope: .currentProcessIdentifier)`); `print` and anything else written to
/// stdout / stderr is copied on its way out (the agent puts a pipe in front of both and passes
/// every byte on, so Xcode's console still shows it).
///
/// `APVT_LOGS=0` in the app's environment leaves stdout and stderr alone.
enum LogMonitor {
    static let keep = 3000
    static let lineLimit = 4000
    /// When the process started (not when the agent was asked): log lines from before the
    /// agent loaded count too.
    static let startedAt: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date() }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }()

    private static let lock = NSLock()
    nonisolated(unsafe) private static var lines: [LogLine] = []
    /// The read end of the pipe in front of stderr (-1: not copied).
    nonisolated(unsafe) static var stderrReader: Int32 = -1

    static func install() {
        _ = startedAt
        scheduleFirstCount()
        guard getenv("APVT_LOGS").map({ String(cString: $0) }) != "0" else { return }
        // A pipe is not a terminal: without this, print's output would wait in a 4 KB buffer.
        setvbuf(stdout, nil, _IOLBF, 0)
        tee(fd: STDOUT_FILENO, level: "stdout")
        tee(fd: STDERR_FILENO, level: "stderr")
    }

    private static func tee(fd: Int32, level: String) {
        let original = dup(fd)
        guard original >= 0 else { return }
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { close(original); return }
        guard dup2(ends[1], fd) >= 0 else { close(original); close(ends[0]); close(ends[1]); return }
        close(ends[1])
        let reader = ends[0]
        if fd == STDERR_FILENO { stderrReader = reader }
        let thread = Thread {
            var pending = Data()
            var buffer = [UInt8](repeating: 0, count: 16384)
            while true {
                let n = read(reader, &buffer, buffer.count)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { break }
                // Passed on first: the app's console must not wait for the agent.
                var offset = 0
                while offset < n {
                    let w = buffer.withUnsafeBytes { write(original, $0.baseAddress! + offset, n - offset) }
                    if w < 0, errno == EINTR { continue }
                    if w <= 0 { break }
                    offset += w
                }
                pending.append(contentsOf: buffer[0..<n])
                while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                    let line = pending[pending.startIndex..<newline]
                    pending = Data(pending[pending.index(after: newline)...])
                    record(String(decoding: line.prefix(lineLimit), as: UTF8.self), level: level)
                }
                if pending.count > lineLimit {
                    record(String(decoding: pending.prefix(lineLimit), as: UTF8.self), level: level)
                    pending.removeAll()
                }
            }
        }
        thread.name = "apvt-\(level)"
        thread.start()
    }

    /// A line of the agent's own: a hang of the main thread.
    static func note(level: String, _ text: String) {
        lock.lock(); defer { lock.unlock() }
        lines.append(LogLine(date: Date(), level: level, message: text))
        if lines.count > keep { lines.removeFirst(lines.count - keep) }
    }

    private static func record(_ text: String, level: String) {
        guard !text.isEmpty, !text.contains("[apvt-agent]") else { return }
        // The runtime's notes about duplicate classes in system frameworks are not the app's.
        if !text.hasPrefix("objc[") { CrashMonitor.output(level, text) }
        lock.lock(); defer { lock.unlock() }
        lines.append(LogLine(date: Date(), level: level, message: text))
        if lines.count > keep { lines.removeFirst(lines.count - keep) }
    }

    /// NSLog writes its line to stderr as well as to the log store; the store's copy is kept.
    private static let nslogPrefix = try! NSRegularExpression(pattern: #"^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d[.:]\d+[+-]\d{4} [^\[]+\[\d+:[0-9a-fx]+\] "#)

    static func entries(_ command: LogsCommand) -> LogsResponse {
        let since = command.since ?? startedAt
        var out: [LogLine] = []
        var storeError: String?
        do {
            out = try storeEntries(since: since, system: command.system ?? false)
        } catch {
            storeError = "\(error)"
        }
        lock.lock()
        var copied = lines.filter { $0.date >= since }
        lock.unlock()
        copied = copied.filter { line in
            let range = NSRange(location: 0, length: (line.message as NSString).length)
            if storeError == nil, nslogPrefix.firstMatch(in: line.message, range: range) != nil { return false }
            if !(command.system ?? false), systemStderr.firstMatch(in: line.message, range: range) != nil { return false }
            return true
        }
        out += copied
        out.sort { $0.date < $1.date }
        return LogsResponse(lines: out, storeError: storeError, startedAt: startedAt)
    }

    /// The names of the loaded images inside the app's bundle (the executable, its debug
    /// dylib, embedded frameworks): what `OSLogEntryLog.sender` names.
    private static var appImages: Set<String> {
        let bundle = Bundle.main.bundlePath
        var names = Set<String>()
        for i in 0..<_dyld_image_count() {
            guard let cPath = _dyld_get_image_name(i) else { continue }
            let path = String(cString: cPath)
            if path.hasPrefix(bundle) { names.insert((path as NSString).lastPathComponent) }
        }
        return names
    }

    /// stderr lines the Objective-C runtime and the system write for every app.
    private static let systemStderr = try! NSRegularExpression(pattern: #"^objc\[\d+\]: |^\[apvt"#)

    private static func storeEntries(since: Date, system: Bool) throws -> [LogLine] {
        storeLock.lock()
        let cached = openStore
        storeLock.unlock()
        let store = try cached ?? OSLogStore(scope: .currentProcessIdentifier)
        storeLock.lock()
        openStore = store
        storeLock.unlock()
        let position = store.position(date: since)
        var out: [LogLine] = []
        for entry in try store.getEntries(at: position) {
            guard let log = entry as? OSLogEntryLog, log.date >= since else { continue }
            let subsystem = log.subsystem
            // The app's own lines: logged from its executable or a framework in its bundle.
            if !system, !appImages.contains(log.sender) || subsystem.hasPrefix("com.apple.") { continue }
            let message = log.composedMessage
            if message.contains("[apvt-agent]") { continue }
            out.append(LogLine(date: log.date, level: level(log.level), subsystem: subsystem.isEmpty ? nil : subsystem,
                               category: log.category.isEmpty ? nil : log.category,
                               message: message.count > lineLimit ? String(message.prefix(lineLimit)) + "…" : message))
        }
        return out
    }

    private static func level(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: return "debug"
        case .info: return "info"
        case .notice: return "notice"
        case .error: return "error"
        case .fault: return "fault"
        default: return "default"
        }
    }

    /// Errors and faults the app logged since it started, for the snapshot's summary: only the
    /// app's own (not Apple's frameworks); stderr lines are not guessed at.
    ///
    /// A log store query costs about a second whatever it asks for, too much for every
    /// snapshot: the count is kept up to date on a background queue (a few seconds after
    /// launch, then after each snapshot) and the snapshot takes the latest.
    static func errorCount() -> Int {
        lock.lock()
        let noted = lines.filter { $0.level == "error" }.count
        lock.unlock()
        countLock.lock(); defer { countLock.unlock() }
        refreshCount()
        return countedErrors + noted
    }

    /// Call with countLock held.
    private static func refreshCount() {
        guard !counting else { return }
        counting = true
        countQueue.async {
            let now = Date()
            countLock.lock()
            let from = countedUntil
            countLock.unlock()
            let new = (try? storeEntries(since: from, system: false))?.filter { $0.isError && $0.date < now }.count
            countLock.lock()
            if let new {
                countedErrors += new
                countedUntil = now
            }
            counting = false
            countLock.unlock()
        }
    }

    static func scheduleFirstCount() {
        countQueue.asyncAfter(deadline: .now() + 3) {
            countLock.lock(); defer { countLock.unlock() }
            refreshCount()
        }
    }

    private static let countLock = NSLock()
    private static let countQueue = DispatchQueue(label: "apvt-log-count", qos: .utility)
    nonisolated(unsafe) private static var counting = false
    nonisolated(unsafe) private static var countedErrors = 0
    nonisolated(unsafe) private static var countedUntil = startedAt
    nonisolated(unsafe) private static var openStore: OSLogStore?
    private static let storeLock = NSLock()
}
