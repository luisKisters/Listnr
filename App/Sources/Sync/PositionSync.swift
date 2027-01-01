import Foundation
import UIKit

/// Which book on the server an audiobook belongs to, and what is still open
/// between the two.
struct BookLink: Codable, Equatable, Sendable {
    var remoteID: Int
    var title: String
    var author: String
    /// Chosen by the user; the matcher never touches it again.
    var byHand: Bool
    /// The newest server `ts` Listnr has dealt with; `base_ts` of the contract.
    var seen: Int?
    /// The `ts` this phone wrote last, kept before the answer: a lost answer
    /// must not make the phone's own place look like another device's.
    var sent: Int?
    var offer: Offer?
    /// The server no longer has this book.
    var isGone = false

    /// Another device is somewhere else. Waits here until the user decides,
    /// also when this phone has overwritten it on the server since.
    struct Offer: Codable, Equatable, Sendable {
        var position: RemotePosition
        /// Read there and listened here since the last sync.
        var bothMoved: Bool
    }
}

/// Keeps the audio and the e-reader on the same page through a Readova server
/// the user runs. It never moves the audio: it only offers.
///
/// There is no separate queue. A book whose `positionAt` is newer than what
/// the server holds is unsent, so the library itself is the queue: one entry
/// per book, the newest, with its true time, and it survives a restart.
@MainActor
final class PositionSync: ObservableObject {
    enum Status: Equatable {
        case off, ready, syncing
        case failed(ReadovaError)
    }

    /// The last jump of a book, so "Back" can undo it.
    struct Back: Codable, Equatable, Sendable {
        var from: TimeInterval
        var to: TimeInterval
    }

    struct State: Codable, Sendable {
        var server: URL?
        var links: [UUID: BookLink] = [:]
        /// Books the user wants without a link; never matched again.
        var unlinked: Set<UUID> = []
        var back: [UUID: Back] = [:]
        var books: [RemoteBook] = []
        var etag: String?
        var lastSync: Date?
        /// Server clock minus phone clock, only when it is worth correcting.
        var clockOffset: TimeInterval = 0
    }

    @Published private(set) var state: State
    @Published private(set) var status: Status = .off
    /// Matches that need a yes from the user.
    @Published private(set) var suggestions: [UUID: RemoteBook] = [:]
    /// Where the open offer of the current book leads in its audio.
    @Published private(set) var target: Target?

    struct Target: Equatable {
        var bookID: UUID
        var ts: Int
        var audio: AudioTarget
    }

    /// The book in the player; its offer is the one that gets located.
    private(set) var currentBookID: UUID?

    private let store: ListnrStore
    private let file: URL?
    private let keychain: TokenKeychain
    private let timeout: TimeInterval
    private var client: ReadovaClient?
    private var blockedUntil: Date?
    private var running: Task<Void, Never>?
    private var runAgain = false
    /// Goes up with every try to connect and with "Disconnect", so a late
    /// answer cannot bring back what the user has ended.
    private var attempt = 0
    private var lastQuestion: [String] = []
    private var transcript: (bookID: UUID, words: [TranscriptWord])?

    /// `file` nil keeps everything in memory, for the UI suite.
    init(
        store: ListnrStore, file: URL? = PositionSync.defaultFile,
        keychain: TokenKeychain = TokenKeychain(), timeout: TimeInterval = 15
    ) {
        self.store = store
        self.file = file
        self.keychain = keychain
        self.timeout = timeout
        let data = file.flatMap { try? Data(contentsOf: $0) }
        state = data.flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
        if let server = state.server, let token = keychain.read() {
            client = ReadovaClient(base: server, token: token, timeout: timeout)
            status = .ready
        }
    }

    nonisolated static var defaultFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("readova.json")
    }

    var isConnected: Bool { client != nil }

    // MARK: connection

    /// Takes the short code of the website or a whole token. A token is tested
    /// first and stored only when it works. The links stay when the server is
    /// the same one, so connecting again costs nothing.
    func connect(address: String, credential: String) async -> ReadovaError? {
        let typed = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let base = ReadovaClient.address(from: address) else { return .address }
        guard base.scheme == "https" || ReadovaClient.isHome(base.host ?? "") else { return .needsHTTPS }
        attempt += 1
        let mine = attempt
        do {
            if typed.lowercased().hasPrefix("rdv_") {
                let fresh = ReadovaClient(base: base, token: typed, timeout: timeout)
                _ = try await fresh.list()
                guard mine == attempt else { return nil }
                adopt(fresh)
            } else if let code = ReadovaClient.code(from: typed) {
                let token = try await ReadovaClient.pair(
                    code: code, device: UIDevice.current.name, base: base, timeout: timeout)
                guard mine == attempt else { return nil }
                // The code is used up now, so the token is kept whatever
                // happens to the first sync.
                adopt(ReadovaClient(base: base, token: token, timeout: timeout))
            } else {
                return .credential
            }
        } catch {
            return error as? ReadovaError ?? .unreachable
        }
        await syncNow()
        return nil
    }

    private func adopt(_ fresh: ReadovaClient) {
        if state.server != fresh.base {
            state = State()
            suggestions = [:]
            target = nil
            lastQuestion = []
        }
        state.server = fresh.base
        keychain.write(fresh.token)
        client = fresh
        blockedUntil = nil
        status = .ready
        save()
    }

    /// Nil when everything works.
    func test() async -> ReadovaError? {
        guard let client else { return .address }
        do {
            _ = try await client.list()
            return nil
        } catch {
            return error as? ReadovaError ?? .unreachable
        }
    }

    /// Forgets the token. The links wait for the same server to come back.
    func disconnect() {
        attempt += 1
        client = nil
        keychain.write(nil)
        status = .off
        suggestions = [:]
        target = nil
        state.books = []
        state.etag = nil
        lastQuestion = []
        save()
    }

    // MARK: links

    func link(_ bookID: UUID, to remote: RemoteBook) {
        // One book on the server follows one audiobook, or two would fight.
        for (id, link) in state.links where link.remoteID == remote.id && id != bookID {
            state.links[id] = nil
            state.unlinked.insert(id)
        }
        setLink(bookID, to: remote, byHand: true)
        save()
        sync()
    }

    func unlink(_ bookID: UUID) {
        state.links[bookID] = nil
        state.back[bookID] = nil
        state.unlinked.insert(bookID)
        suggestions[bookID] = nil
        if target?.bookID == bookID { target = nil }
        save()
    }

    private func setLink(_ bookID: UUID, to remote: RemoteBook, byHand: Bool) {
        state.unlinked.remove(bookID)
        suggestions[bookID] = nil
        state.back[bookID] = nil
        if target?.bookID == bookID { target = nil }
        state.links[bookID] = BookLink(
            remoteID: remote.id, title: remote.title, author: remote.author, byHand: byHand)
    }

    // MARK: the offer

    /// The offer the player shows, once it is known where it leads.
    func offer(for bookID: UUID) -> (offer: BookLink.Offer, target: AudioTarget)? {
        guard isConnected, let offer = state.links[bookID]?.offer,
              let target, target.bookID == bookID, target.ts == offer.position.ts
        else { return nil }
        return (offer, target.audio)
    }

    /// "Kindle at 44 %" while an offer is open; the library says it quietly.
    func readerPlace(_ bookID: UUID) -> String? {
        guard isConnected, let offer = state.links[bookID]?.offer?.position else { return nil }
        let device = offer.source == "kindle" ? "Kindle" : offer.device ?? "other device"
        return "\(device) at \(SyncText.percent(offer.fraction))"
    }

    /// The user went there: the audio now stands where the reader stood then.
    func accepted(_ bookID: UUID, from old: TimeInterval, to time: TimeInterval) {
        guard let offer = state.links[bookID]?.offer, let book = book(bookID) else { return }
        // Overwritten on the server meanwhile, or about to be: then this is a
        // new decision.
        let newest = max(state.links[bookID]?.seen ?? 0, book.positionAt.map(serverSeconds) ?? 0)
        let isNewest = offer.position.ts >= newest
        store.updatePosition(
            bookID: bookID, position: time, speed: book.speed,
            at: isNewest ? phoneDate(offer.position.ts) : store.now())
        state.back[bookID] = Back(from: old, to: time)
        close(offerOf: bookID)
    }

    /// "Stay here": this place is confirmed as of now, and the reader hears it.
    func declined(_ bookID: UUID) {
        guard let book = book(bookID) else { return }
        store.updatePosition(
            bookID: bookID, position: book.position, speed: book.speed, at: store.now())
        close(offerOf: bookID)
    }

    /// Returns the place before the jump, confirmed as of now.
    func goBack(_ bookID: UUID) -> TimeInterval? {
        guard let old = state.back[bookID]?.from, let book = book(bookID) else { return nil }
        store.updatePosition(bookID: bookID, position: old, speed: book.speed, at: store.now())
        forgetBack(bookID)
        sync()
        return old
    }

    func forgetBack(_ bookID: UUID) {
        state.back[bookID] = nil
        save()
    }

    /// Called once a minute while playing. Ten minutes past the jump nobody
    /// asks for the old place any more, and an offer the audio has just played
    /// through (a minute at double speed) has answered itself.
    func listened(_ bookID: UUID, at position: TimeInterval) {
        if let back = state.back[bookID], abs(position - back.to) > 600 { forgetBack(bookID) }
        if let target, target.bookID == bookID, (0...120).contains(position - target.audio.time) {
            state.links[bookID]?.offer = nil
            self.target = nil
        }
    }

    private func close(offerOf bookID: UUID) {
        state.links[bookID]?.offer = nil
        if target?.bookID == bookID { target = nil }
        save()
        sync()
    }

    // MARK: syncing

    /// The player holds another book now. An offer that already waits is shown
    /// without the network.
    func open(_ bookID: UUID?) {
        currentBookID = bookID
        guard isConnected else { return }
        Task { await locateOffer(of: bookID) }
        sync()
    }

    /// Starts a sync, or notes that the running one has to go again.
    func sync() {
        guard isConnected else { return }
        if running != nil {
            runAgain = true
            return
        }
        running = Task { [weak self] in
            repeat {
                self?.runAgain = false
                await self?.run()
            } while self?.runAgain == true
            self?.running = nil
        }
    }

    /// Starts a sync and waits until everything asked for so far is through.
    func syncNow() async {
        sync()
        await running?.value
    }

    private func run() async {
        guard let client else { return }
        if let blockedUntil, store.now() < blockedUntil { return }
        status = .syncing
        do {
            let listing = try await client.list(etag: state.books.isEmpty ? nil : state.etag)
            guard isCurrent(client) else { return }
            take(listing)
            endFuture()
            await match(with: client)
            guard isCurrent(client) else { return }
            readOffers()
            var refusal: ReadovaError?
            for bookID in state.links.keys {
                do {
                    try await send(bookID, with: client)
                } catch let error as ReadovaError where error.isAboutOneBook {
                    refusal = error
                }
                guard isCurrent(client) else { return }
            }
            await locateOffer(of: currentBookID)
            guard isCurrent(client) else { return }
            state.lastSync = store.now()
            status = refusal.map(Status.failed) ?? .ready
        } catch {
            guard isCurrent(client) else { return }
            let failure = error as? ReadovaError ?? .unreachable
            status = error is CancellationError ? .ready : .failed(failure)
            if case .busy(let seconds) = failure {
                blockedUntil = store.now().addingTimeInterval(Double(seconds))
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(seconds + 1))
                    self?.sync()
                }
            }
            // What is known already still counts: an old offer stays usable.
            await locateOffer(of: currentBookID)
        }
        save()
    }

    /// False once the user disconnected or changed the server or the token.
    private func isCurrent(_ used: ReadovaClient) -> Bool {
        client?.base == used.base && client?.token == used.token
    }

    private func take(_ listing: ReadovaClient.Listing) {
        if let books = listing.books { state.books = books }
        state.etag = listing.etag
        if let now = listing.now {
            let offset = now.timeIntervalSince(store.now())
            // Only a real change counts, or every sync would shift by a second.
            if abs(offset - state.clockOffset) > 30 {
                state.clockOffset = abs(offset) > 60 ? offset : 0
            }
        }
        for (id, link) in state.links {
            state.links[id]?.isGone = !state.books.contains { $0.id == link.remoteID }
        }
    }

    /// Links what is certain, suggests what is likely. Runs only over books
    /// that have no link; a dead automatic link is matched again.
    private func match(with client: ReadovaClient) async {
        for (id, link) in state.links where link.isGone && !link.byHand { state.links[id] = nil }
        let open = store.books.filter {
            $0.hasAudio && !$0.isMissing && state.links[$0.id] == nil && !state.unlinked.contains($0.id)
        }
        let taken = Set(state.links.values.map(\.remoteID))
        let free = state.books.filter { !taken.contains($0.id) }
        // The same books as last time give the same answer.
        let question = open.map { "\($0.id)\($0.title)\($0.author)\($0.isbn ?? "")" }
            + free.map { "\($0.id)\($0.title)\($0.author)\($0.isbn13 ?? "")" }
        guard question != lastQuestion else { return }
        let verdicts = await Task.detached {
            let candidates = free.map(BookMatcher.Candidate.init)
            return open.map { book in
                (book.id, BookMatcher.verdict(
                    title: book.title, author: book.author, isbn: book.isbn, among: candidates))
            }
        }.value
        guard isCurrent(client) else { return }
        lastQuestion = question

        // Two audiobooks that are both certain about one e-book are a question.
        var claims: [Int: Int] = [:]
        for case (_, .sure(let remote)) in verdicts { claims[remote, default: 0] += 1 }
        var found: [UUID: RemoteBook] = [:]
        for (id, verdict) in verdicts where state.links[id] == nil && !state.unlinked.contains(id) {
            switch verdict {
            case .sure(let remoteID):
                guard let remote = free.first(where: { $0.id == remoteID }) else { continue }
                if claims[remoteID] == 1, !state.links.values.contains(where: { $0.remoteID == remoteID }) {
                    setLink(id, to: remote, byHand: false)
                } else {
                    found[id] = remote
                }
            case .unsure(let remoteID):
                found[id] = free.first { $0.id == remoteID }
            case .none:
                break
            }
        }
        suggestions = found
    }

    /// Compares what the server holds with what this phone knows.
    private func readOffers() {
        for (id, link) in state.links {
            guard let remote = state.books.first(where: { $0.id == link.remoteID })?.position
            else { continue }
            consider(remote, for: id)
        }
    }

    private func consider(_ remote: RemotePosition, for bookID: UUID) {
        guard let link = state.links[bookID], remote.ts > link.seen ?? 0 else { return }
        if remote.ts == link.sent {
            state.links[bookID]?.seen = remote.ts
            return
        }
        let own = book(bookID)?.positionAt.map(serverSeconds) ?? 0
        let bothMoved = link.seen.map { own > $0 } ?? false
        state.links[bookID]?.seen = remote.ts
        // Same second: the same place, seen from both sides. Listened later
        // and nothing known before: the audio is simply the newer one.
        guard remote.ts != own, remote.ts > own || bothMoved else { return }
        state.links[bookID]?.offer = .init(position: remote, bothMoved: bothMoved)
    }

    /// Sends this phone's place when it is newer than the server's.
    private func send(_ bookID: UUID, with client: ReadovaClient) async throws {
        guard let link = state.links[bookID], !link.isGone,
              let book = book(bookID), let at = book.positionAt, book.duration > 0
        else { return }
        let ts = serverSeconds(at)
        let held = state.books.first { $0.id == link.remoteID }?.position?.ts
        guard ts > held ?? 0 else { return }

        let words = await words(of: bookID)
        // Unlinked or disconnected while the transcript was read.
        guard isCurrent(client), state.links[bookID]?.remoteID == link.remoteID else { return }
        let write = PositionMapper.write(
            position: book.position, chapters: book.chapters, duration: book.duration,
            words: words, ts: ts, baseTs: link.seen)
        state.links[bookID]?.sent = ts
        save()
        do {
            let reply = try await client.write(write, bookID: link.remoteID)
            guard isCurrent(client), state.links[bookID]?.remoteID == link.remoteID else { return }
            if let i = state.books.firstIndex(where: { $0.id == link.remoteID }) {
                state.books[i].position = reply.position ?? state.books[i].position
            }
            if reply.applied {
                state.links[bookID]?.seen = max(link.seen ?? 0, ts)
                if let other = reply.other {
                    state.links[bookID]?.offer = .init(position: other, bothMoved: true)
                }
            } else if let newer = reply.position {
                consider(newer, for: bookID)
            }
        } catch ReadovaError.bookGone {
            guard isCurrent(client), state.links[bookID]?.remoteID == link.remoteID else { return }
            state.links[bookID]?.isGone = true
        }
    }

    // MARK: finding the place

    /// Finds the audio for the open offer of a book. Closes it silently when
    /// the audio already stands there.
    func locateOffer(of bookID: UUID?) async {
        guard let bookID, let offer = state.links[bookID]?.offer, let book = book(bookID),
              book.duration > 0 else { return }
        if target?.bookID != bookID || target?.ts != offer.position.ts {
            let words = await words(of: bookID)
            let found = await Task.detached {
                PositionMapper.target(
                    for: offer.position, chapters: book.chapters, duration: book.duration, words: words)
            }.value
            guard state.links[bookID]?.offer == offer, let found else { return }
            target = Target(bookID: bookID, ts: offer.position.ts, audio: found)
        }
        guard let now = self.book(bookID)?.position, let target, target.bookID == bookID else { return }
        if abs(target.audio.time - now) < min(30, book.duration * 0.01) {
            state.links[bookID]?.offer = nil
            self.target = nil
            save()
        }
    }

    /// The transcript of one book, also a half finished one. Kept for the
    /// book in use: a long one takes a second to read.
    private func words(of bookID: UUID) async -> [TranscriptWord] {
        if let transcript, transcript.bookID == bookID { return transcript.words }
        let (words, isWhole) = await Task.detached { () -> ([TranscriptWord], Bool) in
            if let whole = Transcript.load(bookID: bookID) { return (whole.words, true) }
            return (TranscriptCheckpoint.load(bookID: bookID)?.words ?? [], false)
        }.value
        if isWhole { transcript = (bookID, words) }
        return words
    }

    // MARK: clocks

    /// A phone clock that is off is corrected by the server's, and nothing is
    /// ever sent from the future.
    private func serverSeconds(_ date: Date) -> Int {
        let now = store.now().addingTimeInterval(state.clockOffset)
        return Int(min(date.addingTimeInterval(state.clockOffset), now).timeIntervalSince1970)
    }

    /// A place from a time when this phone's clock was ahead counts as of now,
    /// once. Otherwise it would be news again at every sync.
    private func endFuture() {
        let now = store.now()
        for id in state.links.keys {
            guard let book = book(id), let at = book.positionAt, at > now else { continue }
            store.updatePosition(bookID: id, position: book.position, speed: book.speed, at: now)
        }
    }

    private func phoneDate(_ ts: Int) -> Date {
        Date(timeIntervalSince1970: Double(ts) - state.clockOffset)
    }

    // MARK: bits

    private func book(_ id: UUID) -> Book? { store.books.first { $0.id == id } }

    /// True while a place of this book has not reached the server.
    func isUnsent(_ bookID: UUID) -> Bool {
        guard let link = state.links[bookID], let at = book(bookID)?.positionAt else { return false }
        return serverSeconds(at) > state.books.first { $0.id == link.remoteID }?.position?.ts ?? 0
    }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
