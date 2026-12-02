import Foundation
import Network

/// Loopback-only header bridge for HLS and direct media. The path holds a random token and registered resource IDs.
final class HeaderProxy: @unchecked Sendable {
    private let token = UUID().uuidString
    private let lock = NSLock()
    private var entries: [String: URL] = [:]
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var headers: [String: String] = [:]
    private var origin: String = ""
    private var connections: [UUID: NWConnection] = [:]
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private let queue = DispatchQueue(label: "moviebox.playback.proxy")
    private let redirects = HeaderRedirects()
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.timeoutIntervalForRequest = 30
        return URLSession(configuration: c, delegate: redirects, delegateQueue: nil)
    }()
    func start(source: PlaybackSource) async throws -> URL {
        guard let url = Net.httpURL(source.url) else { throw AppError.message("This stream cannot use playback headers.") }
        headers = source.headerMap
        guard headers.allSatisfy({ !$0.key.contains("\r") && !$0.key.contains("\n") && !$0.value.contains("\r") && !$0.value.contains("\n") }) else { throw AppError.message("Invalid playback headers.") }
        origin = url.host?.lowercased() ?? ""
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try NWListener(using: params)
        listener = server
        server.newConnectionHandler = { [weak self] c in self?.accept(c) }
        try await withTaskCancellationHandler(operation: {
          try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var done = false
            server.stateUpdateHandler = { [weak self] state in
                guard !done else { return }
                if case .ready = state { done = true; self?.port = server.port?.rawValue ?? 0; continuation.resume() }
                else if case .failed(let e) = state { done = true; continuation.resume(throwing: e) }
                else if case .cancelled = state { done = true; continuation.resume(throwing: CancellationError()) }
            }
            server.start(queue: queue)
          }
        }, onCancel: { server.cancel() })
        return register(url)
    }
    private func register(_ url: URL) -> URL {
        lock.lock(); defer { lock.unlock() }
        let key: String
        if let hit = entries.first(where: { $0.value == url }) { key = hit.key }
        else { key = UUID().uuidString + "." + (url.pathExtension.isEmpty ? "bin" : url.pathExtension); entries[key] = url }
        return URL(string: "http://127.0.0.1:\(port)/\(token)/\(key)")!
    }
    func lookup(_ path: String) -> URL? {
        lock.lock(); defer { lock.unlock() }
        let p = path.split(separator: "/", omittingEmptySubsequences: true)
        guard p.count >= 2, p[0] == token, let base = entries[String(p[1])] else { return nil }
        if p.count == 2 { return base }
        guard base.absoluteString.hasSuffix("/"), let target = URL(string: p.dropFirst(2).joined(separator: "/"), relativeTo: base)?.absoluteURL,
              target.host == base.host, target.scheme == base.scheme, target.port == base.port else { return nil }
        return target
    }
    func manifestURL(_ raw: String, base: URL) -> String? {
        guard let target = URL(string: raw, relativeTo: base)?.absoluteURL, ["http", "https"].contains(target.scheme ?? "") else { return nil }
        var directory = URLComponents(url: target.deletingLastPathComponent(), resolvingAgainstBaseURL: true)!
        directory.query = nil; directory.fragment = nil
        guard var dir = directory.url else { return nil }
        while dir.absoluteString.contains("$") {
            let parent = dir.deletingLastPathComponent()
            guard parent != dir else { return nil }
            dir = parent
        }
        if !dir.absoluteString.hasSuffix("/") { dir.appendPathComponent("") }
        let key = UUID().uuidString
        lock.lock(); entries[key] = dir; lock.unlock()
        // Keep DASH template placeholders in the path; VLC expands them before requesting segments.
        let absolute = target.absoluteString
        let suffix = absolute.hasPrefix(dir.absoluteString) ? String(absolute.dropFirst(dir.absoluteString.count)) : target.lastPathComponent
        return "http://127.0.0.1:\(port)/\(token)/\(key)/" + suffix
    }
    private func accept(_ c: NWConnection) {
        let id = UUID(); lock.lock(); connections[id] = c; lock.unlock()
        c.start(queue: queue)
        let task = Task { [weak self] in
            guard let self else { c.cancel(); return }
            defer { self.lock.lock(); self.connections.removeValue(forKey: id); self.tasks.removeValue(forKey: id); self.lock.unlock(); c.cancel() }
            do { try await self.serve(c) } catch { c.cancel() }
        }
        lock.lock(); tasks[id] = task; lock.unlock()
    }
    private func serve(_ c: NWConnection) async throws {
        var data = Data()
        while data.range(of: Data("\r\n\r\n".utf8)) == nil {
            let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { bytes, _, complete, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let bytes, !bytes.isEmpty { continuation.resume(returning: bytes) }
                    else { continuation.resume(throwing: AppError.message("Connection closed")) }
                }
            }
            data.append(chunk); guard data.count <= 16384 else { return }
        }
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2, ["GET", "HEAD"].contains(String(first[0])), let url = lookup(String(first[1])) else { try await send(c, Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)); return }
        var request = URLRequest(url: url); request.httpMethod = String(first[0]); request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (key, value) in headers where url.host?.lowercased() == origin || ["user-agent", "referer", "origin"].contains(key.lowercased()) { request.setValue(value, forHTTPHeaderField: key) }
        if let range = lines.first(where: { $0.lowercased().hasPrefix("range:") }) { request.setValue(String(range.dropFirst(6)).trimmingCharacters(in: .whitespaces), forHTTPHeaderField: "Range") }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { return }
        var fields = "Content-Type: \(http.mimeType ?? "application/octet-stream")\r\nConnection: close\r\n"
        for key in ["Content-Range", "Accept-Ranges"] { if let v = http.value(forHTTPHeaderField: key), !v.contains("\r"), !v.contains("\n") { fields += "\(key): \(v)\r\n" } }
        if request.httpMethod == "HEAD" { fields += "Content-Length: \(max(0, http.expectedContentLength))\r\n"; try await send(c, Data("HTTP/1.1 \(http.statusCode) Response\r\n\(fields)\r\n".utf8)); return }
        let isHLS = url.pathExtension.lowercased() == "m3u8" || (http.mimeType?.lowercased().contains("mpegurl") ?? false)
        let isDASH = url.pathExtension.lowercased() == "mpd" || (http.mimeType?.lowercased().contains("dash+xml") ?? false)
        if (isHLS || isDASH) && (200..<300).contains(http.statusCode) {
            var body = Data()
            for try await byte in bytes { body.append(byte); guard body.count <= 5 * 1024 * 1024 else { throw AppError.message("Playlist too large") }; try Task.checkCancellation() }
            let base = http.url ?? url
            let text = String(decoding: body, as: UTF8.self)
            let rewritten: String
            if isHLS { rewritten = rewriteHLS(text, base: base) }
            else { rewritten = try DASHBridge.rewrite(text, base: base) { self.manifestURL($0, base: $1) } }
            let output = Data(rewritten.utf8)
            let mime = isHLS ? "application/vnd.apple.mpegurl" : "application/dash+xml"
            try await send(c, Data("HTTP/1.1 200 OK\r\nContent-Type: \(mime)\r\nContent-Length: \(output.count)\r\nConnection: close\r\n\r\n".utf8) + output)
        } else {
            fields += "Transfer-Encoding: chunked\r\n"
            try await send(c, Data("HTTP/1.1 \(http.statusCode) Response\r\n\(fields)\r\n".utf8))
            var chunk = Data()
            for try await byte in bytes {
                chunk.append(byte)
                if chunk.count >= 65536 { try Task.checkCancellation(); try await sendChunk(c, chunk); chunk.removeAll(keepingCapacity: true) }
            }
            if !chunk.isEmpty { try await sendChunk(c, chunk) }
            try await send(c, Data("0\r\n\r\n".utf8))
        }
    }
    func rewriteHLS(_ text: String, base: URL) -> String {
        let regex = try! NSRegularExpression(pattern: #"URI="([^"]+)""#)
        return text.components(separatedBy: .newlines).map { line in
            if !line.isEmpty && !line.hasPrefix("#"), let u = URL(string: line, relativeTo: base)?.absoluteURL, ["http", "https"].contains(u.scheme ?? "") { return register(u).absoluteString }
            var out = line
            for match in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)).reversed() {
                guard let range = Range(match.range(at: 1), in: line), let u = URL(string: String(line[range]), relativeTo: base)?.absoluteURL, ["http", "https"].contains(u.scheme ?? "") else { continue }
                if let r = Range(match.range(at: 1), in: out) { out.replaceSubrange(r, with: register(u).absoluteString) }
            }
            return out
        }.joined(separator: "\n")
    }
    private func sendChunk(_ c: NWConnection, _ data: Data) async throws { try await send(c, Data((String(data.count, radix: 16) + "\r\n").utf8) + data + Data("\r\n".utf8)) }
    private func send(_ c: NWConnection, _ data: Data) async throws { try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in c.send(content: data, completion: .contentProcessed { error in if let error { continuation.resume(throwing: error) } else { continuation.resume() } }) } }
    func stop() { listener?.cancel(); listener = nil; session.invalidateAndCancel(); lock.lock(); let cs = Array(connections.values), ts = Array(tasks.values); connections.removeAll(); tasks.removeAll(); entries.removeAll(); lock.unlock(); ts.forEach { $0.cancel() }; cs.forEach { $0.cancel() } }
}
private final class HeaderRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var next = request
        if request.url?.host != task.originalRequest?.url?.host {
            for key in next.allHTTPHeaderFields?.keys.map({ $0 }) ?? [] where !["user-agent", "referer", "origin", "accept", "accept-encoding", "range"].contains(key.lowercased()) { next.setValue(nil, forHTTPHeaderField: key) }
        }
        completionHandler(next)
    }
}
