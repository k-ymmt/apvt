import Darwin
import Foundation

/// Crashes and hangs, recorded where the host can read them after the app is gone.
///
/// The agent keeps a flight file per process, `/tmp/apvt-<uid>/flight-<pid>.log`, one event per
/// line: what the app printed, each finished request, each hang of the main thread with its
/// stack. On a crash (a signal: Swift's runtime errors, bad memory, abort; or an uncaught
/// NSException) the handler adds what killed it and the crashed thread's frames, then lets the
/// crash go on as it would have (the handlers before ours run too, and the system still writes
/// its crash report). `apvt crash` reads the file and the system's report.
///
///     apvt-flight 1
///     app dev.example.app
///     pid 123
///     start 1764600000.123
///     out 1.204 loaded 12 items
///     net 2.310 4 GET 503 120 https://example.com/api/feed
///     hang 5.002 1830 MyApp`ProfileView.body.getter + 120 | MyApp`… (main thread blocked 1830 ms)
///     exception 7.500 NSInvalidArgumentException: -[__NSArrayM objectAtIndex:]: index 3 beyond bounds
///     signal 7.501 6 SIGABRT
///     frames
///     0   MyApp   0x0000000100a1b2c3 $s5MyApp…  + 44
///
/// `APVT_CRASH=0` in the app's environment leaves signals and exceptions alone.
enum CrashMonitor {
    /// A main thread that has not answered for this long is hung.
    static let hangThreshold: Double = {
        if let v = getenv("APVT_HANG_MS"), let ms = Double(String(cString: v)), ms > 0 { return ms / 1000 }
        return 1.0
    }()
    static let fileLimit = 4 * 1024 * 1024

    private static let lock = NSLock()
    nonisolated(unsafe) private static var fd: Int32 = -1
    nonisolated(unsafe) private static var written = 0
    nonisolated(unsafe) private static var pending: [String] = []
    nonisolated(unsafe) private static var hangs = 0
    nonisolated(unsafe) private static var longestHangMs = 0
    /// While the agent itself works on the main thread (a snapshot), the main thread is busy on
    /// purpose: not a hang of the app's. Seconds of it since the watchdog last looked.
    nonisolated(unsafe) private static var agentSeconds = 0.0

    static var path: String { "\(AgentWire.directory(uid: getuid()))/flight-\(getpid()).log" }

    static func install() {
        let start = LogMonitor.startedAt.timeIntervalSince1970
        pending = ["apvt-flight 1", "app \(Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName)",
                   "exe \(Bundle.main.executableURL?.lastPathComponent ?? ProcessInfo.processInfo.processName)",
                   "pid \(getpid())", "start \(String(format: "%.3f", start))"]
        openFile()
        if getenv("APVT_CRASH").map({ String(cString: $0) }) != "0" {
            Signals.stderrReader = LogMonitor.stderrReader
            Signals.install()
            Exceptions.install()
        }
        // The agent starts before main(), on the main thread.
        Watchdog.start(main: Thread.isMainThread ? mach_thread_self() : 0)
        atexit { CrashMonitor.event("exit", "") }
    }

    /// Opens the flight file; again once a sandboxed app may write there.
    static func openFile() {
        lock.lock(); defer { lock.unlock() }
        guard fd < 0 else { return }
        let dir = AgentWire.directory(uid: getuid())
        mkdir(dir, 0o700)
        let opened = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0o600)
        guard opened >= 0 else { return }
        fd = opened
        Signals.fd = opened
        let text = pending.map { $0 + "\n" }.joined()
        pending.removeAll()
        writeLocked(text)
        cleanUp(dir)
    }

    /// Flight files of other processes older than a day go.
    private static func cleanUp(_ dir: String) {
        let fm = FileManager.default
        let old = Date().addingTimeInterval(-86400)
        for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasPrefix("flight-") {
            let file = dir + "/" + name
            if let date = (try? fm.attributesOfItem(atPath: file))?[.modificationDate] as? Date, date < old {
                unlink(file)
            }
        }
    }

    private static func writeLocked(_ text: String) {
        guard fd >= 0 else { return }
        var bytes = Array(text.utf8)
        if written + bytes.count > fileLimit {
            // Full: only what explains a crash or a hang still goes in.
            guard text.hasPrefix("hang") || text.hasPrefix("exception") || text.hasPrefix("exit") else { return }
        }
        written += bytes.count
        _ = bytes.withUnsafeMutableBytes { write(fd, $0.baseAddress, $0.count) }
    }

    static func event(_ kind: String, _ text: String) {
        let t = Date().timeIntervalSince(LogMonitor.startedAt)
        let line = "\(kind) \(String(format: "%.3f", t)) \(text.replacingOccurrences(of: "\n", with: " ⏎ "))"
        lock.lock(); defer { lock.unlock() }
        if fd < 0 {
            if pending.count < 500 { pending.append(line) }
        } else {
            writeLocked(line + "\n")
        }
    }

    static func output(_ level: String, _ text: String) {
        event(level == "stderr" ? "err" : "out", text)
    }

    static func request(_ e: NetExchange) {
        let status = e.error != nil ? "failed" : e.status.map(String.init) ?? "-"
        event("net", "\(e.id) \(e.method) \(status) \(e.ms ?? 0) \(e.url)\(e.error.map { " " + $0 } ?? "")")
    }

    static func summary() -> (hangs: Int, longestMs: Int) {
        lock.lock(); defer { lock.unlock() }
        return (hangs, longestHangMs)
    }

    // MARK: - The agent on the main thread

    /// The agent's own work kept the main thread busy this long.
    static func agentWorked(_ seconds: Double) {
        lock.lock(); agentSeconds += seconds; lock.unlock()
    }

    // MARK: - Hangs

    fileprivate static func hang(ms: Int, frames: [String]) {
        lock.lock()
        // Mostly the agent's own work: not the app's hang.
        let mine = agentSeconds * 1000 >= Double(ms) / 2
        if !mine {
            hangs += 1
            longestHangMs = max(longestHangMs, ms)
        }
        lock.unlock()
        guard !mine else { return }
        let where_ = frames.isEmpty ? "no stack" : frames.joined(separator: " | ")
        event("hang", "\(ms) \(where_)")
        let exe = Bundle.main.executableURL?.lastPathComponent ?? ""
        // A Debug build's code is in `<App>.debug.dylib`.
        let top = frames.first { $0.hasPrefix(exe + "`") || $0.hasPrefix(exe + ".debug.dylib`") } ?? frames.first { !$0.hasPrefix("libsystem") && !$0.hasPrefix("libdispatch") } ?? frames.first ?? "?"
        LogMonitor.note(level: "hang", "main thread blocked for \(String(format: "%.1f", Double(ms) / 1000))s in \(top)")
    }

    fileprivate static func resetAgentTime() {
        lock.lock(); agentSeconds = 0; lock.unlock()
    }
}

/// Pings the main thread; when it does not answer within the threshold, takes its stack (once
/// per hang) and records the hang when it ends.
private enum Watchdog {
    static func start(main: thread_t) {
        let thread = Thread {
            // Hangs count from when the main run loop first turns: launch is its own matter.
            let first = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { first.signal() }
            first.wait()
            while true {
                Thread.sleep(forTimeInterval: 0.25)
                CrashMonitor.resetAgentTime()
                let answered = DispatchSemaphore(value: 0)
                let sent = Date()
                DispatchQueue.main.async { answered.signal() }
                if answered.wait(timeout: .now() + CrashMonitor.hangThreshold) == .success { continue }
                let frames = main == 0 ? [] : Stack.of(main)
                answered.wait()
                let ms = Int(Date().timeIntervalSince(sent) * 1000)
                CrashMonitor.hang(ms: ms, frames: frames)
            }
        }
        thread.name = "apvt-watchdog"
        thread.qualityOfService = QualityOfService.utility
        thread.start()
    }
}

/// Another thread's stack, by walking its frame pointers while it is suspended.
enum Stack {
    static func of(_ thread: thread_t) -> [String] {
        #if arch(arm64)
        guard thread_suspend(thread) == KERN_SUCCESS else { return [] }
        var addresses: [UInt] = []
        var state = arm_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let got = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) {
                thread_get_state(thread, ARM_THREAD_STATE64, $0, &count)
            }
        }
        if got == KERN_SUCCESS {
            addresses.append(UInt(state.__pc))
            addresses.append(strip(UInt(state.__lr)))
            var fp = UInt(state.__fp)
            while fp != 0, fp % 8 == 0, addresses.count < 48 {
                var pair: (UInt, UInt) = (0, 0)
                var size: vm_size_t = 0
                let r = withUnsafeMutablePointer(to: &pair) {
                    vm_read_overwrite(mach_task_self_, vm_address_t(fp), vm_size_t(MemoryLayout<(UInt, UInt)>.size),
                                      vm_address_t(UInt(bitPattern: $0)), &size)
                }
                guard r == KERN_SUCCESS else { break }
                let (next, ret) = pair
                if ret != 0 { addresses.append(strip(ret)) }
                guard next > fp else { break }
                fp = next
            }
        }
        thread_resume(thread)
        return symbolize(addresses)
        #else
        return []
        #endif
    }

    /// Pointer authentication bits off a return address.
    static func strip(_ address: UInt) -> UInt { address & 0x0000_7FFF_FFFF_FFFF }

    /// `image`symbol + offset`, Swift names demangled; consecutive repeats dropped.
    static func symbolize(_ addresses: [UInt]) -> [String] {
        var out: [String] = []
        for address in addresses {
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0 else { continue }
            let image = info.dli_fname.map { String(cString: $0).split(separator: "/").last.map(String.init) ?? "?" } ?? "?"
            var symbol = info.dli_sname.map { demangle(String(cString: $0)) } ?? "?"
            if symbol.count > 160 { symbol = String(symbol.prefix(160)) + "…" }
            let offset = info.dli_saddr.map { Int(address) - Int(bitPattern: $0) } ?? 0
            let line = "\(image)`\(symbol) + \(offset)"
            if out.last != line { out.append(line) }
        }
        return out
    }

    typealias Demangle = @convention(c) (UnsafePointer<CChar>?, Int, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?, UInt32) -> UnsafeMutablePointer<CChar>?
    nonisolated(unsafe) static let swiftDemangle: Demangle? = {
        guard let s = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "swift_demangle") else { return nil }
        return unsafeBitCast(s, to: Demangle.self)
    }()

    static func demangle(_ name: String) -> String {
        guard name.hasPrefix("$s") || name.hasPrefix("_$s"), let swiftDemangle else { return name }
        return name.withCString { c in
            guard let out = swiftDemangle(c, strlen(c), nil, nil, 0) else { return name }
            defer { free(out) }
            return String(cString: out)
        }
    }
}

/// The signal handlers: they write with `write(2)` and `backtrace_symbols_fd` only, then put
/// back the handler that was there before and raise the signal again.
private enum Signals {
    nonisolated(unsafe) static var fd: Int32 = -1
    /// The handlers before ours, by signal number (no dictionary in a signal handler).
    nonisolated(unsafe) static let previous = UnsafeMutablePointer<sigaction>.allocate(capacity: 32)
    nonisolated(unsafe) static var hadPrevious = [Bool](repeating: false, count: 32)
    /// The read end of the pipe in front of stderr: what the runtime wrote just before dying
    /// (Swift's "Fatal error: …") may still be in it.
    nonisolated(unsafe) static var stderrReader: Int32 = -1
    static let signals: [(Int32, StaticString)] = [(SIGSEGV, "SIGSEGV"), (SIGBUS, "SIGBUS"), (SIGILL, "SIGILL"),
                                                   (SIGTRAP, "SIGTRAP"), (SIGABRT, "SIGABRT"), (SIGFPE, "SIGFPE")]
    nonisolated(unsafe) static var altStack: UnsafeMutableRawPointer?

    static func install() {
        // A stack overflow leaves no stack to handle it on: the main thread gets another one.
        let size = 64 * 1024
        altStack = malloc(size)
        var stack = stack_t(ss_sp: altStack, ss_size: size, ss_flags: 0)
        sigaltstack(&stack, nil)
        for (number, _) in signals {
            var action = sigaction()
            action.__sigaction_u.__sa_sigaction = handler
            action.sa_flags = SA_SIGINFO | SA_ONSTACK
            sigemptyset(&action.sa_mask)
            if sigaction(number, &action, previous + Int(number)) == 0 { hadPrevious[Int(number)] = true }
        }
    }

    static let handler: @convention(c) (Int32, UnsafeMutablePointer<__siginfo>?, UnsafeMutableRawPointer?) -> Void = { number, _, _ in
        let fd = Signals.fd
        if fd >= 0 {
            var name: StaticString = "SIG?"
            for (n, s) in Signals.signals where n == number { name = s }
            // "signal <t> <n> <name>": t is filled by the host from the file's time.
            Signals.put(fd, "signal - ")
            Signals.putNumber(fd, Int(number))
            Signals.put(fd, " ")
            name.withUTF8Buffer { _ = write(fd, $0.baseAddress, $0.count) }
            Signals.put(fd, "\n")
            let reader = Signals.stderrReader
            if reader >= 0 {
                _ = fcntl(reader, F_SETFL, O_NONBLOCK)
                var buffer = (UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0),
                              UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0))
                let n = withUnsafeMutableBytes(of: &buffer) { read(reader, $0.baseAddress, $0.count) }
                if n > 0 {
                    Signals.put(fd, "errtail\n")
                    withUnsafeBytes(of: &buffer) { _ = write(fd, $0.baseAddress, n) }
                    Signals.put(fd, "\n")
                }
            }
            Signals.put(fd, "frames\n")
            var frames = [UnsafeMutableRawPointer?](repeating: nil, count: 64)
            let count = backtrace(&frames, 64)
            backtrace_symbols_fd(&frames, count, fd)
        }
        if number >= 0, number < 32, Signals.hadPrevious[Int(number)] {
            sigaction(number, Signals.previous + Int(number), nil)
        } else {
            signal(number, SIG_DFL)
        }
        raise(number)
    }

    static func put(_ fd: Int32, _ s: StaticString) {
        s.withUTF8Buffer { _ = write(fd, $0.baseAddress, $0.count) }
    }

    static func putNumber(_ fd: Int32, _ value: Int) {
        var digits = [UInt8](repeating: 0, count: 20)
        var v = value, i = digits.count
        repeat { i -= 1; digits[i] = UInt8(48 + v % 10); v /= 10 } while v > 0 && i > 0
        digits.withUnsafeBufferPointer { _ = write(fd, $0.baseAddress! + i, digits.count - i) }
    }
}

/// Uncaught Objective-C exceptions: their name, reason and the stack they were raised on.
private enum Exceptions {
    nonisolated(unsafe) static var previous: (@convention(c) (NSException) -> Void)?

    static func install() {
        previous = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler { exception in
            CrashMonitor.event("exception", "\(exception.name.rawValue): \(exception.reason ?? "")")
            CrashMonitor.event("stack", exception.callStackSymbols.joined(separator: " | "))
            Exceptions.previous?(exception)
        }
    }
}
