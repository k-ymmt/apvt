import APVTModel
import Foundation

/// `apvt net save` / `apvt net replay`: the app's requests as a HAR file (HTTP Archive 1.2, what
/// browsers, Proxyman and Charles export), and a HAR file as mock rules, so a screen can be
/// brought back with the same data without the server: for a bug that needs one response, for
/// a check that must not depend on the network, or with a HAR a person exported from a proxy.
public enum HAR {
    static let secretValue = "(hidden by apvt; apvt net save --reveal keeps it)"

    // MARK: - Save

    public static func encode(_ exchanges: [NetExchange], reveal: Bool, version: String) throws -> Data {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func headers(_ h: [String: String]?) -> [[String: Any]] {
            (h ?? [:]).sorted { $0.key.lowercased() < $1.key.lowercased() }.map { key, value in
                ["name": key, "value": !reveal && NetFormatter.secretHeaders.contains(key.lowercased()) ? secretValue : value]
            }
        }
        func query(_ url: String) -> [[String: Any]] {
            (URLComponents(string: url)?.queryItems ?? []).map { ["name": $0.name, "value": $0.value ?? ""] }
        }
        let entries: [[String: Any]] = exchanges.filter(\.finished).map { e in
            var request: [String: Any] = [
                "method": e.method, "url": e.url, "httpVersion": "HTTP/1.1", "headers": headers(e.requestHeaders),
                "queryString": query(e.url), "cookies": [], "headersSize": -1, "bodySize": e.requestBody?.size ?? 0,
            ]
            if let body = e.requestBody {
                var post: [String: Any] = ["mimeType": body.contentType ?? ""]
                if let text = body.text { post["text"] = text }
                request["postData"] = post
            }
            var content: [String: Any] = ["size": e.responseBody?.size ?? 0, "mimeType": e.responseBody?.contentType ?? e.responseHeaders?.first { $0.key.lowercased() == "content-type" }?.value ?? ""]
            if let body = e.responseBody {
                if let text = body.text { content["text"] = text }
                if body.truncated {
                    content["comment"] = "apvt: the body is cut after \(body.text?.utf8.count ?? 0) of \(body.size) bytes"
                } else if body.text == nil, body.size > 0 {
                    content["comment"] = "apvt: a binary body, not kept"
                }
            }
            var response: [String: Any] = [
                "status": e.status ?? 0, "statusText": e.status.flatMap(NetFormatter.reason) ?? "", "httpVersion": "HTTP/1.1",
                "headers": headers(e.responseHeaders), "cookies": [], "content": content, "redirectURL": "",
                "headersSize": -1, "bodySize": e.responseBody?.size ?? 0,
            ]
            if let error = e.error { response["_error"] = error }
            var entry: [String: Any] = [
                "startedDateTime": iso.string(from: e.start), "time": e.ms ?? 0, "request": request, "response": response,
                "cache": [String: Any](), "timings": ["send": 0, "wait": e.ms ?? 0, "receive": 0],
            ]
            if let rule = e.rule { entry["comment"] = "apvt: answered or changed by rule \(rule) (\(e.ruleAction ?? "?"))" }
            return entry
        }
        let log: [String: Any] = ["log": ["version": "1.2", "creator": ["name": "apvt", "version": version], "entries": entries]]
        return try JSONSerialization.data(withJSONObject: log, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    // MARK: - Replay

    public struct Entry: Sendable, Equatable {
        public var method: String
        public var url: String
        public var status: Int
        public var headers: [String: String]
        public var text: String?
        public var ms: Int?
        /// Why it cannot be replayed (binary, cut, no response); nil: it can.
        public var skip: String?
        /// The request failed: no status, `_error`.
        public var failed: Bool
    }

    public enum ReadError: Error, CustomStringConvertible {
        case notHAR(String)
        public var description: String {
            switch self { case .notHAR(let why): return why }
        }
    }

    public static func read(_ data: Data) throws -> [Entry] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ReadError.notHAR("the file is not JSON")
        }
        guard let log = json["log"] as? [String: Any], let entries = log["entries"] as? [[String: Any]] else {
            throw ReadError.notHAR("no log.entries: not a HAR file")
        }
        return entries.compactMap { entry in
            guard let request = entry["request"] as? [String: Any], let response = entry["response"] as? [String: Any],
                  let method = request["method"] as? String, let url = request["url"] as? String else { return nil }
            let status = (response["status"] as? Int) ?? 0
            var headers: [String: String] = [:]
            for h in response["headers"] as? [[String: Any]] ?? [] {
                guard let name = h["name"] as? String, let value = h["value"] as? String, !name.hasPrefix(":") else { continue }
                // The body is given decoded and whole: the transfer headers would lie about it.
                if ["content-length", "content-encoding", "transfer-encoding", "connection"].contains(name.lowercased()) { continue }
                headers[name] = value
            }
            let content = response["content"] as? [String: Any] ?? [:]
            var text = content["text"] as? String
            var skip: String?
            if let t = text, (content["encoding"] as? String)?.lowercased() == "base64" {
                if let data = Data(base64Encoded: t, options: .ignoreUnknownCharacters), let s = String(data: data, encoding: .utf8) {
                    text = s
                } else {
                    text = nil
                    skip = "binary body"
                }
            }
            let size = (content["size"] as? Int) ?? 0
            let comment = content["comment"] as? String ?? ""
            let failed = status == 0 || response["_error"] != nil
            if failed {
                skip = nil
            } else if comment.hasPrefix("apvt: the body is cut") {
                skip = "body cut when it was saved"
            } else if comment.hasPrefix("apvt: a binary body") || (text == nil && size > 0 && skip == nil) {
                skip = skip ?? "binary body, or the body was not saved"
            }
            let ms = (entry["time"] as? Double).map { Int($0.rounded()) } ?? (entry["time"] as? Int)
            return Entry(method: method.uppercased(), url: url, status: status, headers: headers, text: text, ms: ms, skip: skip, failed: failed)
        }
    }

    /// The URL as a regular expression that matches only it, still readable (`/` is not escaped).
    static func escaped(_ url: String) -> String {
        var out = ""
        for c in url {
            if "\\^$.|?*+()[]{}".contains(c) { out.append("\\") }
            out.append(c)
        }
        return out
    }

    public struct Plan: Sendable {
        public var rules: [NetRule]
        public var skipped: [(entry: Entry, why: String)]
        public var urls: Int
    }

    /// Mock rules for the entries: one per entry, matched on the method and the whole URL. A URL
    /// answered several times gets its answers in order (each once), the last one from then on.
    /// `strict`: a last rule fails every other request, so nothing reaches the network.
    public static func plan(_ entries: [Entry], only: String?, timing: Bool, strict: Bool) -> Plan {
        var skipped: [(Entry, String)] = []
        var kept: [Entry] = []
        for e in entries {
            if let only, !NetRule.match(pattern: only, url: e.url) { continue }
            if let why = e.skip { skipped.append((e, why)); continue }
            kept.append(e)
        }
        var groups: [String: [Entry]] = [:]
        var order: [String] = []
        for e in kept {
            let key = e.method + " " + e.url
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(e)
        }
        var rules: [NetRule] = []
        for key in order {
            let list = groups[key]!
            for (i, e) in list.enumerated() {
                let pattern = "re:^" + escaped(e.url) + "$"
                var rule = NetRule(id: 0, action: e.failed ? .fail : .mock, url: pattern, method: e.method)
                if e.failed {
                    rule.error = "lost"
                } else {
                    rule.status = e.status
                    rule.headers = e.headers.isEmpty ? nil : e.headers
                    rule.body = e.text ?? ""
                }
                if i < list.count - 1 { rule.times = 1 }
                if timing, let ms = e.ms, ms > 0 { rule.delayMs = ms }
                rules.append(rule)
            }
        }
        if strict {
            var rule = NetRule(id: 0, action: .fail, url: only ?? "*")
            rule.error = "offline"
            rules.append(rule)
        }
        return Plan(rules: rules, skipped: skipped, urls: order.count)
    }
}
