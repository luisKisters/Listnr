import Foundation

/// The wire format of `spec/positions` in the Readova repository, version 1.
struct RemoteChapter: Codable, Hashable, Sendable {
    /// Starts at 1.
    var index: Int?
    var count: Int?
    var title: String?
    var fraction: Double?
}

struct RemotePosition: Codable, Hashable, Sendable {
    /// When the reader was there, UTC epoch seconds on the server's clock.
    var ts: Int
    var source: String?
    var device: String?
    var fraction: Double
    var chapter: RemoteChapter?
    var text: String?
    var page: Int?
}

struct RemoteBook: Codable, Hashable, Sendable, Identifiable {
    var id: Int
    var title: String
    var authors: [String]?
    var isbn13: String?
    var position: RemotePosition?

    var author: String { (authors ?? []).joined(separator: ", ") }
}

struct PositionWrite: Codable, Hashable, Sendable {
    struct Audio: Codable, Hashable, Sendable {
        var positionS: Double
        var durationS: Double
    }

    var ts: Int
    var fraction: Double
    var chapter: RemoteChapter?
    var text: String?
    var audio: Audio?
    var baseTs: Int?
}

/// Everything that can go wrong, each with one sentence a person can act on.
enum ReadovaError: Error, Equatable {
    case address, offline, unreachable, slow, needsHTTPS, certificate
    case redirect(String)
    case notReadova, token, kind, bookGone, clock
    /// Neither a code nor a token was typed.
    case credential
    case code
    case tooManyCodes(retryAfter: Int)
    case busy(retryAfter: Int)
    case server
    case refused(String)

    /// The other books can still be sent.
    var isAboutOneBook: Bool {
        if case .refused = self { return true }
        return self == .clock
    }

    var message: String {
        switch self {
        case .address:
            return "That is not a server address. It looks like readova.example.com."
        case .offline:
            return "No internet connection. Your place is kept and sent later."
        case .unreachable:
            return "The server cannot be reached. Check the address and that Readova is running."
        case .slow:
            return "The server took too long to answer. Listnr tries again later."
        case .needsHTTPS:
            return "This address needs https://. Plain http only works in your home network."
        case .certificate:
            return "The server's certificate is not valid, so the connection was stopped."
        case .redirect(let host):
            return "The server sends you on to \(host). Enter that address instead."
        case .notReadova:
            return "Something answered, but it is not a Readova server. Check the address."
        case .token:
            return "The token is wrong or was removed. Make a new code in Readova under Settings, Devices."
        case .kind:
            return "This token is for another kind of device. Make a code for Listnr."
        case .credential:
            return "That is not a code from Readova. It has 8 letters and digits, like K7QM-4XRD."
        case .code:
            return "This code is wrong or older than 10 minutes. Make a new one in Readova."
        case .tooManyCodes(let seconds):
            return "Too many wrong codes. Wait \((seconds + 59) / 60) min, then make a new one."
        case .bookGone:
            return "This book is no longer on the server."
        case .clock:
            return "The clock of this phone is wrong. Set date and time to automatic."
        case .busy(let seconds):
            return "The server is busy. Listnr tries again in \(max(1, seconds)) s."
        case .server:
            return "The server has a problem right now. Your place is kept and sent later."
        case .refused(let reason):
            return reason
        }
    }
}

struct ReadovaClient: Sendable {
    struct Listing: Sendable {
        /// Nil when the server said "not modified".
        var books: [RemoteBook]?
        var etag: String?
        /// The server's clock at the answer.
        var now: Date?
    }

    struct WriteReply: Codable, Sendable {
        var applied: Bool
        var position: RemotePosition?
        /// Another device wrote between our reading and our writing: the place
        /// this write has replaced.
        var other: RemotePosition?
    }

    let base: URL
    let token: String
    var timeout: TimeInterval = 15

    /// "readova.example.com/" becomes "https://readova.example.com". A private
    /// IP address or a `.local` name gets http, because that is a home server.
    static func address(from typed: String) -> URL? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.contains("://") {
            let host = text.prefix { $0 != "/" && $0 != ":" }
            text = (isHome(String(host)) ? "http://" : "https://") + text
        }
        guard var parts = URLComponents(string: text),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host, !host.isEmpty,
              host.contains(".") || host == "localhost" || parts.port != nil
        else { return nil }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = host.lowercased()
        parts.query = nil
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        if let api = parts.path.range(of: "/api/v1") { parts.path.removeSubrange(api.lowerBound...) }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        return parts.url
    }

    /// True for an address that no stranger's network lies in front of: this
    /// phone, a `.local` or one-word name, and the private IPv4 ranges with Tailscale's.
    /// Only there may a code or a token travel without encryption.
    static func isHome(_ host: String) -> Bool {
        let host = host.lowercased()
        if host.hasSuffix(".local") || host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil
        else { return false }
        switch (a, b) {
        case (10, _), (127, _), (192, 168), (169, 254), (172, 16...31), (100, 64...127): return true
        default: return false
        }
    }

    func list(etag: String? = nil) async throws -> Listing {
        struct Body: Decodable {
            var now: Int
            var books: [RemoteBook]
        }
        var request = request("api/v1/positions")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, response) = try await Self.send(request)
        let newTag = response.value(forHTTPHeaderField: "ETag")
        if response.statusCode == 304 {
            let date = response.value(forHTTPHeaderField: "Date").flatMap(Self.httpDate)
            return Listing(books: nil, etag: newTag ?? etag, now: date)
        }
        let body = try Self.decode(Body.self, from: data)
        return Listing(
            books: body.books, etag: newTag, now: Date(timeIntervalSince1970: Double(body.now)))
    }

    func write(_ write: PositionWrite, bookID: Int) async throws -> WriteReply {
        var request = request("api/v1/positions/\(bookID)")
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        request.httpBody = try? encoder.encode(write)
        let (data, _) = try await Self.send(request)
        return try Self.decode(WriteReply.self, from: data)
    }

    // MARK: pairing

    /// "k7qm 4xrd" as "K7QM4XRD"; nil when it cannot be a code.
    static func code(from typed: String) -> String? {
        let code = typed.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return code.count == 8 ? code : nil
    }

    /// Trades the short code for this phone's own token. A code works once.
    static func pair(
        code: String, device: String, base: URL, timeout: TimeInterval = 15
    ) async throws -> String {
        struct Reply: Decodable { var token: String }
        var request = URLRequest(
            url: base.appendingPathComponent("api/v1/pair"),
            cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["code": code, "device": device])
        do {
            let (data, _) = try await send(request)
            return try decode(Reply.self, from: data).token
        } catch ReadovaError.busy(let seconds) {
            throw ReadovaError.tooManyCodes(retryAfter: seconds)
        }
    }

    // MARK: plumbing

    /// A redirect is refused: following one would either lose the token or
    /// hand it to a server the user never typed.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }

    private static let session = URLSession(
        configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)

    private func request(_ path: String) -> URLRequest {
        var request = URLRequest(
            url: base.appendingPathComponent(path),
            cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw Self.error(for: error)
        }
        guard let http = response as? HTTPURLResponse else { throw ReadovaError.notReadova }
        if http.statusCode == 200 || http.statusCode == 304 { return (data, http) }
        throw Self.error(for: http, body: data)
    }

    private static func error(for error: URLError) -> any Error {
        switch error.code {
        case .cancelled: return CancellationError()
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
             .internationalRoamingOff: return ReadovaError.offline
        case .timedOut: return ReadovaError.slow
        case .appTransportSecurityRequiresSecureConnection: return ReadovaError.needsHTTPS
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            return ReadovaError.certificate
        case .badServerResponse, .cannotParseResponse, .cannotDecodeContentData:
            return ReadovaError.notReadova
        default: return ReadovaError.unreachable
        }
    }

    private static func error(for response: HTTPURLResponse, body: Data) -> ReadovaError {
        struct Body: Decodable {
            var error: String?
            var code: String?
        }
        let body = try? JSONDecoder().decode(Body.self, from: body)
        switch response.statusCode {
        case 300..<400:
            let target = response.value(forHTTPHeaderField: "Location").flatMap(URL.init(string:))
            return target?.host.map { .redirect($0) } ?? .notReadova
        case 401: return .token
        case 403: return body?.code == "kind" ? .kind : .notReadova
        case 404: return body?.code == "book" ? .bookGone : body?.code == "code" ? .code : .notReadova
        case 429:
            let seconds = response.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init) ?? 60
            return .busy(retryAfter: min(max(seconds, 1), 3600))
        case 500...: return .server
        default:
            if body?.code == "clock" { return .clock }
            return body?.error.map { .refused($0) } ?? .notReadova
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw ReadovaError.notReadova
        }
    }

    private static func httpDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text)
    }
}

/// The device token. It lives in the keychain and nowhere else, readable after
/// the first unlock because a locked phone still plays and still syncs.
struct TokenKeychain: Sendable {
    var service = "com.luisKisters.Listnr.readova"

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "token"]
    }

    func read() -> String? {
        var query = query
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func write(_ token: String?) -> Bool {
        SecItemDelete(query as CFDictionary)
        guard let token else { return true }
        var query = query
        query[kSecValueData] = Data(token.utf8)
        query[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }
}
