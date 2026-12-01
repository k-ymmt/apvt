import Foundation

/// Records the app's HTTP(S) requests and applies `apvt net` rules (mock, fail, rewrite) to them.
///
/// A URLProtocol sees every request of `URLSession.shared` (registered) and of sessions made
/// from `URLSessionConfiguration.default` / `.ephemeral` (the agent puts it first in their
/// `protocolClasses`; it is loaded before the app's main(), so before the app makes any).
/// It sends the request on with a session of its own and passes everything back. Background
/// sessions, WebSocket and stream tasks are not seen.
///
/// `APVT_NET=0` in the app's environment turns all of this off.
enum NetworkMonitor {
    static let handledKey = "apvt.net.handled"
    static let requestBodyLimit = 64 * 1024
    static let responseBodyLimit = 256 * 1024
    static let keep = 300

    private static let lock = NSLock()
    nonisolated(unsafe) private static var exchanges: [NetExchange] = []
    nonisolated(unsafe) private static var nextId = 1
    nonisolated(unsafe) private static var nextRuleId = 1
    nonisolated(unsafe) private static var rules: [NetRule] = []
    nonisolated(unsafe) static var recording = true
    nonisolated(unsafe) private static var installed = false
    nonisolated(unsafe) private static var rulesLoaded = false

    static func install() {
        guard getenv("APVT_NET").map({ String(cString: $0) }) != "0" else {
            return APVTAgent.log("APVT_NET=0: network requests are not recorded")
        }
        installed = true
        URLProtocol.registerClass(APVTURLProtocol.self)
        for name in ["defaultSessionConfiguration", "ephemeralSessionConfiguration"] {
            addProtocol(toConfigurationsMadeBy: NSSelectorFromString(name))
        }
        loadSavedRules()
    }

    /// Wraps `+[NSURLSessionConfiguration <selector>]` so the configurations it returns list
    /// the agent's protocol first.
    private static func addProtocol(toConfigurationsMadeBy selector: Selector) {
        guard let meta = object_getClass(URLSessionConfiguration.self),
              let method = class_getInstanceMethod(meta, selector) else {
            return APVTAgent.log("URLSessionConfiguration lacks +\(NSStringFromSelector(selector)); its sessions are not recorded")
        }
        typealias Original = @convention(c) (AnyClass, Selector) -> URLSessionConfiguration
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let replacement: @convention(block) (AnyClass) -> URLSessionConfiguration = { cls in
            let configuration = original(cls, selector)
            var classes = configuration.protocolClasses ?? []
            if !classes.contains(where: { $0 == APVTURLProtocol.self }) {
                classes.insert(APVTURLProtocol.self, at: 0)
                configuration.protocolClasses = classes
            }
            return configuration
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }

    // MARK: - Rules

    /// Rules survive a relaunch of the app: they are kept next to the agent's socket, per
    /// bundle id, and read again at start (and once the sandbox lets the agent read there).
    static var rulesPath: String {
        "\(AgentWire.directory(uid: getuid()))/net-\(Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName).json"
    }

    static func loadSavedRules() {
        guard installed else { return }
        lock.lock(); defer { lock.unlock() }
        guard !rulesLoaded, let data = FileManager.default.contents(atPath: rulesPath) else { return }
        guard let saved = try? JSONDecoder().decode([NetRule].self, from: data) else { return }
        rulesLoaded = true
        rules = saved
        nextRuleId = (saved.map(\.id).max() ?? 0) + 1
        if !saved.isEmpty { APVTAgent.log("\(saved.count) network rule(s) from \(rulesPath)") }
    }

    /// Call with the lock held.
    private static func saveRules() {
        rulesLoaded = true
        if rules.isEmpty {
            unlink(rulesPath)
        } else if let data = try? JSONEncoder().encode(rules) {
            FileManager.default.createFile(atPath: rulesPath, contents: data)
        }
    }

    /// The first rule for this request, counted as used.
    static func takeRule(method: String, url: String) -> NetRule? {
        lock.lock(); defer { lock.unlock() }
        guard let i = rules.firstIndex(where: { ($0.times ?? 1) > 0 && $0.matches(method: method, url: url) }) else { return nil }
        let rule = rules[i]
        if let times = rule.times {
            rules[i].times = times - 1
            if times - 1 <= 0 { rules.remove(at: i) }
            saveRules()
        }
        return rule
    }

    static var active: Bool {
        lock.lock(); defer { lock.unlock() }
        return installed && (recording || !rules.isEmpty)
    }

    // MARK: - Recording

    static func begin(_ request: URLRequest, body: Data?) -> Int {
        var headers = request.allHTTPHeaderFields ?? [:]
        if headers["Content-Type"] == nil, body != nil, let type = request.value(forHTTPHeaderField: "Content-Type") { headers["Content-Type"] = type }
        let exchange = NetExchange(
            id: 0, start: Date(), method: request.httpMethod ?? "GET", url: request.url?.absoluteString ?? "",
            requestHeaders: headers,
            requestBody: body.map { NetBody($0, contentType: request.value(forHTTPHeaderField: "Content-Type"), limit: requestBodyLimit) })
        lock.lock(); defer { lock.unlock() }
        var e = exchange
        e.id = nextId
        nextId += 1
        if recording {
            exchanges.append(e)
            if exchanges.count > keep { exchanges.removeFirst(exchanges.count - keep) }
        }
        return e.id
    }

    static func update(_ id: Int, _ change: (inout NetExchange) -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard let i = exchanges.lastIndex(where: { $0.id == id }) else { return }
        change(&exchanges[i])
    }

    static func finish(_ id: Int, response: URLResponse?, data: Data?, error: Error?) {
        var finished: NetExchange?
        defer { finished.map(CrashMonitor.request) }
        update(id) { e in
            defer { finished = e }
            e.ms = Int(Date().timeIntervalSince(e.start) * 1000)
            if let http = response as? HTTPURLResponse {
                e.status = http.statusCode
                e.responseHeaders = headers(of: http)
            }
            if let data, response != nil {
                e.responseBody = NetBody(data, contentType: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? response?.mimeType,
                                         limit: responseBodyLimit)
            }
            if let error { e.error = describe(error) }
        }
    }

    static func headers(of response: HTTPURLResponse) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in response.allHeaderFields { out["\(k)"] = "\(v)" }
        return out
    }

    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        return "\(ns.domain) \(ns.code): \(ns.localizedDescription)"
    }

    // MARK: - Requests from the host

    static func handle(_ command: NetCommand) -> NetResponse {
        lock.lock(); defer { lock.unlock() }
        func answer(_ error: String? = nil) -> NetResponse {
            let list = command.after.map { after in exchanges.filter { $0.id > after } } ?? exchanges
            return NetResponse(exchanges: list, rules: rules, total: nextId - 1, recording: recording && installed, error: error)
        }
        guard installed else { return answer("network recording is off: the app was started with APVT_NET=0") }
        switch command.action {
        case "list":
            return answer()
        case "clear":
            exchanges.removeAll()
            return answer()
        case "add":
            let added = (command.rule.map { [$0] } ?? []) + (command.rules ?? [])
            guard !added.isEmpty else { return answer("add: no rule") }
            for var rule in added {
                rule.id = nextRuleId
                nextRuleId += 1
                rules.append(rule)
            }
            saveRules()
            return answer()
        case "remove":
            let ids = command.ids ?? []
            let before = rules.count
            rules.removeAll { ids.isEmpty || ids.contains($0.id) }
            if !ids.isEmpty, before - rules.count < Set(ids).count {
                saveRules()
                return answer("no rule \(ids.filter { id in !rules.contains { $0.id == id } }.map { "\($0)" }.joined(separator: ", ")) (rules: \(rules.map { "\($0.id)" }.joined(separator: ", ")))")
            }
            saveRules()
            return answer()
        case "record":
            recording = command.on ?? true
            return answer()
        default:
            return answer("unknown net action \(command.action) (list, clear, add, remove, record)")
        }
    }

    static func summary() -> (requests: Int, failed: Int, httpErrors: Int, pending: Int, rules: Int) {
        lock.lock(); defer { lock.unlock() }
        return (nextId - 1, exchanges.filter(\.failed).count, exchanges.filter(\.httpError).count,
                exchanges.filter { !$0.finished }.count, rules.count)
    }
}

/// The protocol itself: one instance per request.
final class APVTURLProtocol: URLProtocol, @unchecked Sendable {
    private var exchangeId = 0
    private var forwardedTask: URLSessionDataTask?
    private var received = Data()
    private var response: URLResponse?
    private var rule: NetRule?
    private var stopped = false
    /// URLProtocol's client wants to be called on the thread that started loading.
    private var clientThread: Thread?
    private var modes: [String] = [RunLoop.Mode.default.rawValue]

    override class func canInit(with request: URLRequest) -> Bool {
        guard let scheme = request.url?.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        guard URLProtocol.property(forKey: NetworkMonitor.handledKey, in: request) == nil else { return false }
        return NetworkMonitor.active
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        clientThread = Thread.current
        if let mode = RunLoop.current.currentMode, mode != .default { modes.append(mode.rawValue) }
        var request = self.request
        let body = request.httpBody ?? request.httpBodyStream.map(Self.readAll)
        exchangeId = NetworkMonitor.begin(request, body: body)
        rule = NetworkMonitor.takeRule(method: request.httpMethod ?? "GET", url: request.url?.absoluteString ?? "")
        if let rule {
            NetworkMonitor.update(exchangeId) { $0.rule = rule.id; $0.ruleAction = rule.action.rawValue }
            for (k, v) in rule.requestHeaders ?? [:] { request.setValue(v, forHTTPHeaderField: k) }
        }
        let go = { [self] in
            guard !stopped else { return }
            switch rule?.action {
            case .mock?: answerWithMock()
            case .fail?: failWithRuleError()
            default: send(request, body: body)
            }
        }
        if let delay = rule?.delayMs, delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(delay), execute: go)
        } else {
            go()
        }
    }

    override func stopLoading() {
        stopped = true
        if let task = forwardedTask, task.state == .running {
            task.cancel()
            NetworkMonitor.update(exchangeId) { e in
                if e.ms == nil { e.ms = Int(Date().timeIntervalSince(e.start) * 1000); e.error = "cancelled by the app" }
            }
        }
    }

    private static func readAll(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }

    // MARK: Talking to the client on its thread

    private final class Call: NSObject {
        let body: () -> Void
        init(_ body: @escaping () -> Void) { self.body = body }
        @objc func run() { body() }
    }

    private func onClientThread(_ body: @escaping () -> Void) {
        guard let thread = clientThread, thread != Thread.current else { return body() }
        let call = Call(body)
        call.perform(#selector(Call.run), on: thread, with: nil, waitUntilDone: false, modes: modes)
    }

    private func deliver(_ response: URLResponse, _ data: Data) {
        onClientThread { [self] in
            guard !stopped else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    // MARK: Rules

    private func answerWithMock() {
        guard let rule, let url = request.url else { return }
        var data = Data((rule.body ?? "").utf8)
        if let edits = rule.jsonEdits, !edits.isEmpty {
            do { data = try JSONEdit.apply(try edits.map(JSONEdit.init), to: data) } catch {
                NetworkMonitor.update(exchangeId) { $0.ruleAction = "mock (edits failed: \(error))" }
            }
        }
        var headers = rule.headers ?? [:]
        if !headers.keys.contains(where: { $0.lowercased() == "content-type" }) {
            let isJSON = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil && !data.isEmpty
            headers["Content-Type"] = isJSON ? "application/json" : "text/plain; charset=utf-8"
        }
        headers["Content-Length"] = "\(data.count)"
        let response = HTTPURLResponse(url: url, statusCode: rule.status ?? 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        NetworkMonitor.finish(exchangeId, response: response, data: data, error: nil)
        deliver(response, data)
    }

    private func failWithRuleError() {
        let code = rule?.error.flatMap(NetRule.errorCode) ?? URLError.notConnectedToInternet.rawValue
        let messages = [
            -1009: "The Internet connection appears to be offline.", -1001: "The request timed out.",
            -1003: "A server with the specified hostname could not be found.", -1004: "Could not connect to the server.",
            -1005: "The network connection was lost.", -999: "cancelled",
            -1200: "An SSL error has occurred and a secure connection to the server cannot be made.",
            -1011: "The server returned a bad response.",
        ]
        var info: [String: Any] = [NSURLErrorFailingURLErrorKey: request.url as Any, NSURLErrorFailingURLStringErrorKey: request.url?.absoluteString ?? ""]
        if let message = messages[code] { info[NSLocalizedDescriptionKey] = message }
        let error = URLError(URLError.Code(rawValue: code), userInfo: info)
        NetworkMonitor.finish(exchangeId, response: nil, data: nil, error: error)
        onClientThread { [self] in
            guard !stopped else { return }
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    /// Does the rule change the response, so it must be read whole before the app sees it?
    private var rewritesResponse: Bool {
        guard let rule, rule.action == .rewrite else { return false }
        return rule.status != nil || rule.headers != nil || rule.body != nil || !(rule.jsonEdits ?? []).isEmpty
    }

    // MARK: Sending on

    private func send(_ original: URLRequest, body: Data?) {
        let mutable = (original as NSURLRequest).mutableCopy() as! NSMutableURLRequest
        URLProtocol.setProperty(true, forKey: NetworkMonitor.handledKey, in: mutable)
        var request = mutable as URLRequest
        if request.httpBody == nil, let body { request.httpBodyStream = nil; request.httpBody = body }
        let task = Forwarder.shared.session.dataTask(with: request)
        forwardedTask = task
        Forwarder.shared.attach(self, to: task)
        task.resume()
    }

    fileprivate func forwarder(received response: URLResponse) {
        self.response = response
        guard !rewritesResponse else { return }
        onClientThread { [self] in
            guard !stopped else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
    }

    fileprivate func forwarder(received data: Data) {
        // Past the limit only the size of the body is counted (a rewrite needs all of it).
        if rewritesResponse || received.count < NetworkMonitor.responseBodyLimit { received.append(data) } else { overflow += data.count }
        guard !rewritesResponse else { return }
        onClientThread { [self] in
            guard !stopped else { return }
            client?.urlProtocol(self, didLoad: data)
        }
    }

    private var overflow = 0

    fileprivate func forwarder(redirectedBy response: HTTPURLResponse, to newRequest: URLRequest) {
        // The client follows the redirect itself; the new request comes back through here.
        NetworkMonitor.finish(exchangeId, response: response, data: nil, error: nil)
        NetworkMonitor.update(exchangeId) { $0.error = nil; $0.ruleAction = ($0.ruleAction.map { $0 + ", " } ?? "") + "redirect → \(newRequest.url?.absoluteString ?? "?")" }
        var next = newRequest
        let mutable = (next as NSURLRequest).mutableCopy() as! NSMutableURLRequest
        URLProtocol.removeProperty(forKey: NetworkMonitor.handledKey, in: mutable)
        next = mutable as URLRequest
        forwardedTask?.cancel()
        onClientThread { [self] in
            guard !stopped else { return }
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            client?.urlProtocol(self, didFailWithError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
        }
        stopped = true
    }

    fileprivate func forwarder(completedWith error: Error?) {
        if stopped { return }
        if let error {
            NetworkMonitor.finish(exchangeId, response: response, data: nil, error: error)
            onClientThread { [self] in
                guard !stopped else { return }
                client?.urlProtocol(self, didFailWithError: error)
            }
            return
        }
        guard rewritesResponse, let rule, let http = response as? HTTPURLResponse, let url = http.url ?? request.url else {
            NetworkMonitor.finish(exchangeId, response: response, data: received, error: nil)
            if overflow > 0 {
                let extra = overflow
                NetworkMonitor.update(exchangeId) { $0.responseBody?.size += extra; $0.responseBody?.truncated = true }
            }
            onClientThread { [self] in
                guard !stopped else { return }
                client?.urlProtocolDidFinishLoading(self)
            }
            return
        }
        var data = received
        if let body = rule.body { data = Data(body.utf8) }
        if let edits = rule.jsonEdits, !edits.isEmpty {
            do { data = try JSONEdit.apply(try edits.map(JSONEdit.init), to: data) } catch {
                NetworkMonitor.update(exchangeId) { $0.ruleAction = "rewrite failed: \(error) — the response was passed on unchanged" }
                data = received
            }
        }
        var headers = NetworkMonitor.headers(of: http)
        for key in headers.keys where ["content-length", "content-encoding", "transfer-encoding"].contains(key.lowercased()) { headers[key] = nil }
        for (k, v) in rule.headers ?? [:] { headers[k] = v }
        headers["Content-Length"] = "\(data.count)"
        let changed = HTTPURLResponse(url: url, statusCode: rule.status ?? http.statusCode, httpVersion: "HTTP/1.1", headerFields: headers)!
        NetworkMonitor.finish(exchangeId, response: changed, data: data, error: nil)
        deliver(changed, data)
    }
}

/// The agent's own session, which sends the requests on. Its configuration does not list the
/// agent's protocol, and every request it sends is marked as handled.
private final class Forwarder: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = Forwarder()
    private let lock = NSLock()
    private var protocols: [Int: APVTURLProtocol] = [:]
    lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.protocolClasses = (configuration.protocolClasses ?? []).filter { $0 != APVTURLProtocol.self }
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "apvt-net"
        return URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }()

    func attach(_ p: APVTURLProtocol, to task: URLSessionTask) {
        lock.lock(); defer { lock.unlock() }
        protocols[task.taskIdentifier] = p
    }

    private func owner(_ task: URLSessionTask, remove: Bool = false) -> APVTURLProtocol? {
        lock.lock(); defer { lock.unlock() }
        return remove ? protocols.removeValue(forKey: task.taskIdentifier) : protocols[task.taskIdentifier]
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        owner(dataTask)?.forwarder(received: response)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        owner(dataTask)?.forwarder(received: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        owner(task)?.forwarder(redirectedBy: response, to: request)
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        owner(task, remove: true)?.forwarder(completedWith: error)
    }
}
