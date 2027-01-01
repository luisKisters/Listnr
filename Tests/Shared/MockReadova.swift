import Foundation
import Network

/// A small Readova server for the tests: real HTTP on localhost, the rules of
/// `spec/positions` version 1. The newest `ts` wins, the list has an ETag, and
/// every failure the app has to survive can be switched on.
final class MockReadova: @unchecked Sendable {
    enum Failure: Equatable {
        case status(Int, code: String, retryAfter: Int? = nil)
        case brokenJSON
        case html
        case redirect(String)
        /// Accepts the request and never answers.
        case silence
    }

    struct Request {
        var method: String
        var path: String
        var body: [String: Any]
        var status: Int
    }

    let token: String
    private let lock = NSRecursiveLock()
    private let queue = DispatchQueue(label: "mock-readova")
    private var listener: NWListener?
    private var _books: [[String: Any]] = []
    private var _requests: [Request] = []
    private var _failure: Failure?
    private var _writeFailure: Failure?
    private var _listFailure: Failure?
    private var _delay: TimeInterval = 0
    private var _losesWriteAnswer = false
    private var _clock: () -> Date = Date.init
    private var _tokenIsValid = true
    private var _codes: Set<String> = []
    private var _beforeWrite: (() -> Void)?
    private(set) var port: UInt16 = 0

    init(token: String = "rdv_" + String(repeating: "ab", count: 32)) { self.token = token }

    var address: String { "http://127.0.0.1:\(port)" }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: switches

    var failure: Failure? {
        get { locked { _failure } }
        set { locked { _failure = newValue } }
    }
    /// Fails only the PUT, so the list still arrives.
    var writeFailure: Failure? {
        get { locked { _writeFailure } }
        set { locked { _writeFailure = newValue } }
    }
    /// Fails only the GET, so pairing still works.
    var listFailure: Failure? {
        get { locked { _listFailure } }
        set { locked { _listFailure = newValue } }
    }
    /// Stores the PUT, but the answer never arrives.
    var losesWriteAnswer: Bool {
        get { locked { _losesWriteAnswer } }
        set { locked { _losesWriteAnswer = newValue } }
    }
    var delay: TimeInterval {
        get { locked { _delay } }
        set { locked { _delay = newValue } }
    }
    var clock: () -> Date {
        get { locked { _clock } }
        set { locked { _clock = newValue } }
    }
    var tokenIsValid: Bool {
        get { locked { _tokenIsValid } }
        set { locked { _tokenIsValid = newValue } }
    }
    /// Runs right before a PUT is judged: another device is faster.
    var beforeWrite: (() -> Void)? {
        get { locked { _beforeWrite } }
        set { locked { _beforeWrite = newValue } }
    }
    var requests: [Request] { locked { _requests } }
    var writes: [Request] { requests.filter { $0.method == "PUT" } }
    func forgetRequests() { locked { _requests = [] } }

    /// A code that works once, as the website shows it.
    func offer(code: String) { locked { _ = _codes.insert(code.filter { $0 != "-" }) } }

    // MARK: books

    func add(id: Int, _ title: String, _ authors: [String] = [], isbn13: String? = nil) {
        locked {
            _books.append([
                "id": id, "title": title, "authors": authors, "language": NSNull(),
                "isbn13": isbn13 ?? NSNull(), "pages": NSNull(), "cover_url": NSNull(),
                "state": "unread", "position": NSNull(),
            ])
        }
    }

    func remove(id: Int) { locked { _books.removeAll { $0["id"] as? Int == id } } }

    func position(of id: Int) -> [String: Any]? {
        locked { _books.first { $0["id"] as? Int == id }?["position"] as? [String: Any] }
    }

    /// The Kindle was there, `ago` seconds before the server's now.
    func read(
        _ id: Int, fraction: Double, ago: TimeInterval = 0, text: String? = nil,
        chapter: [String: Any]? = nil
    ) {
        locked {
            guard let i = _books.firstIndex(where: { $0["id"] as? Int == id }) else { return }
            let ts = Int(_clock().timeIntervalSince1970 - ago)
            let position: [String: Any] = [
                "ts": ts, "saved_at": ts, "source": "kindle", "device": "Kindle Paperwhite 2",
                "fraction": fraction, "chapter": chapter ?? NSNull(), "text": text ?? NSNull(),
                "page": NSNull(),
            ]
            _books[i]["position"] = position
        }
    }

    // MARK: server

    func start() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(
            host: "127.0.0.1", port: port == 0 ? .any : NWEndpoint.Port(rawValue: port) ?? .any)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.receive(connection, Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let bound = listener.port else {
            throw URLError(.cannotConnectToHost)
        }
        port = bound.rawValue
        self.listener = listener
    }

    /// `start()` afterwards comes back on the same port.
    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func receive(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
            guard let self else { return }
            let buffer = buffer + (data ?? Data())
            if let (head, body) = Self.split(buffer) {
                self.queue.asyncAfter(deadline: .now() + self.delay) {
                    self.answer(connection, head: head, body: body)
                }
            } else if done || error != nil {
                connection.cancel()
            } else {
                self.receive(connection, buffer)
            }
        }
    }

    /// Head lines and body once the whole request is there.
    private static func split(_ buffer: Data) -> ([String], Data)? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let length = header("content-length", in: head).flatMap(Int.init) ?? 0
        let body = buffer[end.upperBound...]
        return body.count >= length ? (head, Data(body)) : nil
    }

    private static func header(_ name: String, in head: [String]) -> String? {
        head.first { $0.lowercased().hasPrefix(name + ":") }
            .map { $0.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces) }
    }

    private typealias Reply = (status: Int, headers: [String: String], body: Data)

    private func answer(_ connection: NWConnection, head: [String], body: Data) {
        let line = head[0].components(separatedBy: " ")
        let (method, path) = (line[0], line.count > 1 ? line[1] : "/")
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let reply: Reply? = locked {
            let reply: Reply?
            if let failure = _failure ?? (method == "PUT" ? _writeFailure : method == "GET" ? _listFailure : nil) {
                reply = fail(failure)
            } else {
                if method == "PUT" { _beforeWrite?() }
                reply = route(method, path, head, json)
            }
            _requests.append(Request(method: method, path: path, body: json, status: reply?.status ?? 0))
            return method == "PUT" && _losesWriteAnswer ? nil : reply
        }
        guard let reply else { return }
        var text = "HTTP/1.1 \(reply.status) X\r\nContent-Length: \(reply.body.count)\r\nConnection: close\r\n"
        for (name, value) in reply.headers { text += "\(name): \(value)\r\n" }
        connection.send(content: Data((text + "\r\n").utf8) + reply.body, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func reply(_ status: Int, _ object: [String: Any], _ headers: [String: String] = [:]) -> Reply {
        (status, headers.merging(["Content-Type": "application/json"]) { a, _ in a },
         (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)) ?? Data())
    }

    private func error(_ status: Int, _ code: String) -> Reply {
        reply(status, ["error": "Mock says \(code)", "code": code])
    }

    private func fail(_ failure: Failure) -> Reply? {
        switch failure {
        case .status(let status, let code, let retryAfter):
            var reply = error(status, code)
            if let retryAfter { reply.headers["Retry-After"] = "\(retryAfter)" }
            return reply
        case .brokenJSON:
            return (200, ["Content-Type": "application/json"], Data(#"{"protocol":1,"books":[{"id":"#.utf8))
        case .html: return (200, ["Content-Type": "text/html"], Data("<html>Welcome to nginx</html>".utf8))
        case .redirect(let target): return (302, ["Location": target], Data())
        case .silence: return nil
        }
    }

    private func route(_ method: String, _ path: String, _ head: [String], _ json: [String: Any]) -> Reply {
        if method == "POST", path == "/api/v1/pair" {
            let code = (json["code"] as? String ?? "").uppercased().filter { $0.isLetter || $0.isNumber }
            guard _codes.remove(code) != nil else { return error(404, "code") }
            return reply(200, ["token": token, "name": json["device"] as? String ?? "Kindle"])
        }
        guard _tokenIsValid, Self.header("authorization", in: head) == "Bearer \(token)"
        else { return error(401, "token") }
        let now = Int(_clock().timeIntervalSince1970)
        if method == "GET", path == "/api/v1/positions" { return list(head, now: now) }
        guard method == "PUT", path.hasPrefix("/api/v1/positions/"),
              let id = Int(path.split(separator: "/").last ?? ""),
              let i = _books.firstIndex(where: { $0["id"] as? Int == id })
        else { return error(404, "book") }
        guard let ts = json["ts"] as? Int, let fraction = json["fraction"] as? Double, (0...1).contains(fraction)
        else { return error(400, "invalid") }
        guard ts <= now + 600 else { return error(400, "clock") }

        let held = _books[i]["position"] as? [String: Any]
        let heldTs = held?["ts"] as? Int ?? 0
        let isOwn = held?["source"] as? String == "app"
        var answer: [String: Any] = ["applied": ts > heldTs || (ts == heldTs && isOwn)]
        if let base = json["base_ts"] as? Int, heldTs > base, !isOwn {
            answer["conflict"] = true
            answer["other"] = held
        }
        if ts > heldTs {
            let position: [String: Any] = [
                "ts": ts, "saved_at": now, "source": "app", "device": "Listnr on iPhone",
                "fraction": fraction, "chapter": json["chapter"] ?? NSNull(),
                "text": json["text"] ?? NSNull(), "page": NSNull(),
            ]
            _books[i]["position"] = position
        }
        answer["position"] = _books[i]["position"]
        return reply(200, answer)
    }

    private func list(_ head: [String], now: Int) -> Reply {
        // The tag covers the books only, or "now" would change it each second.
        let data = (try? JSONSerialization.data(withJSONObject: _books, options: .sortedKeys)) ?? Data()
        let hash = data.reduce(UInt64(5381)) { ($0 << 5) &+ $0 &+ UInt64($1) }
        let tag = "\"\(String(hash, radix: 16))\""
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let headers = ["ETag": tag, "Date": formatter.string(from: _clock())]
        if Self.header("if-none-match", in: head) == tag { return (304, headers, Data()) }
        return reply(200, ["protocol": 1, "now": now, "books": _books], headers)
    }
}
