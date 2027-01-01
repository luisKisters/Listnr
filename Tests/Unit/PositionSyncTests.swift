import XCTest
@testable import Listnr

/// The sync against a real HTTP server on localhost, one test per situation.
@MainActor
final class PositionSyncTests: XCTestCase {
    /// The phone's clock. The server has its own (`mock.clock`).
    private final class Clock: @unchecked Sendable {
        var date = Date(timeIntervalSince1970: 1_798_160_400)
    }

    private var mock: MockReadova!
    private var phone: Clock!
    private var server: Clock!
    private var folder: URL!
    private var keychain: TokenKeychain!

    override func setUp() async throws {
        mock = MockReadova()
        phone = Clock()
        server = Clock()
        mock.clock = { [server] in server!.date }
        try mock.start()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        keychain = TokenKeychain(service: "test.\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        mock.stop()
        keychain.write(nil)
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: helpers

    private func makeStore(samples: Bool = false, onDisk: Bool = false) -> ListnrStore {
        let store = ListnrStore(
            inMemory: true, seedSamples: samples,
            url: onDisk ? folder.appendingPathComponent("library.store") : nil)
        store.now = { [phone] in phone!.date }
        return store
    }

    private func makeSync(_ store: ListnrStore) -> PositionSync {
        PositionSync(
            store: store, file: folder.appendingPathComponent("readova.json"), keychain: keychain, timeout: 1)
    }

    /// 1000 seconds long, two chapters.
    @discardableResult
    private func add(_ title: String, _ author: String = "Susanna Clarke", to store: ListnrStore) -> UUID {
        let id = UUID()
        store.apply(
            Reconciliation(added: [IndexedBook(
                id: id, relativePath: "\(id).m4b", fileSize: 1, title: title, author: author, duration: 1000,
                chapters: [Chapter(id: 0, title: "Chapter 1", start: 0, duration: 400),
                           Chapter(id: 1, title: "Chapter 2", start: 400, duration: 600)])]),
            folderID: UUID())
        return id
    }

    private func listen(_ store: ListnrStore, _ id: UUID, to position: TimeInterval, ago: TimeInterval = 0) {
        store.updatePosition(
            bookID: id, position: position, speed: 1, at: phone.date.addingTimeInterval(-ago))
    }

    private func pass(_ seconds: TimeInterval) {
        phone.date += seconds
        server.date += seconds
    }

    private func position(_ store: ListnrStore, _ id: UUID) -> TimeInterval? {
        store.books.first { $0.id == id }?.position
    }

    /// One audiobook, linked and in sync at `position`, with nothing open.
    private func settled(at position: TimeInterval = 100) async -> (ListnrStore, PositionSync, UUID) {
        let store = makeStore()
        let id = add("Piranesi", to: store)
        mock.add(id: 7, "Piranesi", ["Susanna Clarke"])
        listen(store, id, to: position)
        let sync = makeSync(store)
        sync.open(id)
        let problem = await sync.connect(address: mock.address, credential: mock.token)
        XCTAssertNil(problem)
        XCTAssertEqual(sync.state.links[id]?.remoteID, 7)
        XCTAssertNil(sync.offer(for: id))
        mock.forgetRequests()
        pass(3600)
        return (store, sync, id)
    }

    // MARK: connection

    func testAWrongTokenStoresNothing() async {
        let sync = makeSync(makeStore())
        let problem = await sync.connect(address: mock.address, credential: "rdv_wrong")
        XCTAssertEqual(problem, .token)
        XCTAssertFalse(sync.isConnected)
        XCTAssertNil(keychain.read())
        XCTAssertNil(sync.state.server)
    }

    func testTheTokenSurvivesARestartAndGoesOnDisconnect() async throws {
        let (store, sync, id) = await settled()
        XCTAssertEqual(keychain.read(), mock.token)
        let file = try String(contentsOf: folder.appendingPathComponent("readova.json"), encoding: .utf8)
        XCTAssertFalse(file.contains(mock.token), "the token belongs into the keychain only")

        XCTAssertTrue(makeSync(store).isConnected)
        sync.disconnect()
        XCTAssertNil(keychain.read())
        XCTAssertFalse(makeSync(store).isConnected)
        XCTAssertNotNil(sync.state.links[id], "the link waits for the same server")
    }

    func testAddresses() {
        let table: [(String, String?)] = [
            ("readova.example.com", "https://readova.example.com"),
            (" https://Readova.Example.com/ ", "https://readova.example.com"),
            ("https://example.com/readova/api/v1/positions", "https://example.com/readova"),
            ("192.168.1.20:3000", "http://192.168.1.20:3000"), ("nas.local", "http://nas.local"),
            ("localhost:3000", "http://localhost:3000"), ("nas:3000", "http://nas:3000"),
            ("100.73.39.27:3100", "http://100.73.39.27:3100"), ("172.16.0.9", "http://172.16.0.9"),
            ("172.32.0.9", "https://172.32.0.9"), ("203.0.113.7:3000", "https://203.0.113.7:3000"),
            ("http://readova.example.com", "http://readova.example.com"),
            ("", nil), ("readova", nil), ("my server", nil), ("ftp://example.com", nil),
        ]
        for (typed, expected) in table {
            XCTAssertEqual(ReadovaClient.address(from: typed)?.absoluteString, expected, typed)
        }
    }

    func testEveryFailureHasItsOwnSentence() async {
        let sync = makeSync(makeStore())
        let table: [(MockReadova.Failure, ReadovaError)] = [
            (.status(401, code: "token"), .token), (.status(403, code: "kind"), .kind),
            (.status(404, code: "nothing"), .notReadova), (.status(429, code: "rate", retryAfter: 7), .busy(retryAfter: 7)),
            (.status(503, code: "database"), .server), (.brokenJSON, .notReadova), (.html, .notReadova),
            (.redirect("https://login.example.com/x"), .redirect("login.example.com")), (.silence, .slow),
        ]
        for (failure, expected) in table {
            mock.failure = failure
            let problem = await sync.connect(address: mock.address, credential: mock.token)
            XCTAssertEqual(problem, expected, "\(failure)")
        }
        mock.failure = nil
        mock.stop()
        let gone = await sync.connect(address: mock.address, credential: mock.token)
        XCTAssertEqual(gone, .unreachable)
        let plain = await sync.connect(address: "http://readova.example.com", credential: "rdv_x")
        XCTAssertEqual(plain, .needsHTTPS, "no token leaves over plain http")
        let publicIP = await sync.connect(address: "http://203.0.113.7:3000", credential: "K7QM-4XRD")
        XCTAssertEqual(publicIP, .needsHTTPS, "an address without a name is not a home network")
        let nonsense = await sync.connect(address: "hm", credential: "rdv_x")
        XCTAssertEqual(nonsense, .address)
        let messages = Set(table.map(\.1.message))
        XCTAssertGreaterThanOrEqual(messages.count, 7)
    }

    func testACodeInAnySpellingBecomesAToken() async {
        for typed in ["K7QM-4XRD", " k7qm4xrd ", "K7QM 4XRD", "k7qm–4xrd\n"] {
            mock.offer(code: "K7QM-4XRD")
            let sync = makeSync(makeStore())
            let problem = await sync.connect(address: mock.address, credential: typed)
            XCTAssertNil(problem, typed)
            XCTAssertEqual(keychain.read(), mock.token, typed)
            XCTAssertEqual(sync.status, .ready)
            sync.disconnect()
        }
        XCTAssertEqual(mock.requests.first?.body["code"] as? String, "K7QM4XRD")
        XCTAssertFalse((mock.requests.first?.body["device"] as? String ?? "").isEmpty)
    }

    func testCodesThatDoNotWork() async {
        let sync = makeSync(makeStore())
        for typed in ["", "K7QM", "K7QM-4XRD-9", "hello world"] {
            let problem = await sync.connect(address: mock.address, credential: typed)
            XCTAssertEqual(problem, .credential, typed)
        }
        XCTAssertTrue(mock.requests.isEmpty, "a typing mistake costs no try")
        let wrong = await sync.connect(address: mock.address, credential: "AAAA-AAAA")
        XCTAssertEqual(wrong, .code)
        mock.failure = .status(429, code: "rate", retryAfter: 1800)
        let blocked = await sync.connect(address: mock.address, credential: "AAAA-AAAA")
        XCTAssertEqual(blocked, .tooManyCodes(retryAfter: 1800))
        XCTAssertTrue(blocked?.message.contains("30 min") == true)
        mock.failure = .status(404, code: "nothing")
        let old = await sync.connect(address: mock.address, credential: "AAAA-AAAA")
        XCTAssertEqual(old, .notReadova, "a server without pairing is not a wrong code")
        XCTAssertFalse(sync.isConnected)
        XCTAssertNil(keychain.read())
    }

    /// The code is gone after one use, so its token must outlive a bad moment.
    func testATokenFromACodeIsKeptWhenTheFirstSyncFails() async {
        mock.offer(code: "K7QM-4XRD")
        mock.listFailure = .status(503, code: "database")
        let sync = makeSync(makeStore())
        let problem = await sync.connect(address: mock.address, credential: "K7QM-4XRD")
        XCTAssertNil(problem)
        XCTAssertEqual(keychain.read(), mock.token)
        XCTAssertEqual(sync.status, .failed(.server))
        mock.listFailure = nil
        await sync.syncNow()
        XCTAssertEqual(sync.status, .ready)
    }

    // MARK: who is newer

    func testKindleNewerIsOfferedAndMovesNothing() async {
        let (store, sync, id) = await settled(at: 100)
        mock.read(7, fraction: 0.5, ago: 60, chapter: ["index": 9, "count": 30, "title": "2", "fraction": 0.25])
        await sync.syncNow()
        XCTAssertEqual(sync.offer(for: id)?.target, AudioTarget(time: 550, way: .chapter))
        XCTAssertEqual(sync.offer(for: id)?.offer.bothMoved, false)
        XCTAssertEqual(position(store, id), 100)
        XCTAssertTrue(mock.writes.isEmpty)
        XCTAssertEqual(sync.readerPlace(id), "Kindle at 50 %")
    }

    func testAudioNewerIsSentWithoutAQuestion() async throws {
        let (store, sync, id) = await settled(at: 100)
        listen(store, id, to: 700, ago: 30)
        await sync.syncNow()
        XCTAssertNil(sync.offer(for: id))
        let sent = try XCTUnwrap(mock.writes.last?.body)
        XCTAssertEqual(sent["ts"] as? Int, Int(phone.date.timeIntervalSince1970) - 30)
        XCTAssertEqual(try XCTUnwrap(sent["fraction"] as? Double), 0.7, accuracy: 0.0001)
        XCTAssertEqual((sent["chapter"] as? [String: Any])?["index"] as? Int, 2)
        XCTAssertEqual((sent["audio"] as? [String: Any])?["position_s"] as? Double, 700)
        XCTAssertNotNil(sent["base_ts"])

        mock.forgetRequests()
        await sync.syncNow()
        XCTAssertTrue(mock.writes.isEmpty, "the same place is sent once")
        XCTAssertFalse(sync.isUnsent(id))
    }

    func testTheSameSecondIsTheSamePlace() async {
        let (store, sync, id) = await settled()
        listen(store, id, to: 300, ago: 10)
        mock.read(7, fraction: 0.8, ago: 10)
        await sync.syncNow()
        XCTAssertNil(sync.offer(for: id))
        XCTAssertTrue(mock.writes.isEmpty)
    }

    func testTheReaderAtTheSamePlaceIsNoQuestion() async {
        let (_, sync, id) = await settled(at: 505)
        mock.read(7, fraction: 0.5, ago: 5)
        await sync.syncNow()
        XCTAssertNil(sync.offer(for: id))
        XCTAssertNil(sync.state.links[id]?.offer)
    }

    func testBothMovedAndTheAudioIsNewer() async throws {
        let (store, sync, id) = await settled(at: 100)
        mock.read(7, fraction: 0.5, ago: 600)
        listen(store, id, to: 300, ago: 60)
        await sync.syncNow()
        // The newest wins on the server, and the reader's place is not lost.
        XCTAssertEqual(mock.position(of: 7)?["source"] as? String, "app")
        let open = try XCTUnwrap(sync.offer(for: id))
        XCTAssertTrue(open.offer.bothMoved)
        XCTAssertEqual(open.target.time, 500)

        // Going there after all is a new decision: it has to reach the reader.
        sync.accepted(id, from: 300, to: 500)
        await sync.syncNow()
        XCTAssertEqual(mock.position(of: 7)?["fraction"] as? Double, 0.5)
        XCTAssertEqual(mock.position(of: 7)?["ts"] as? Int, Int(phone.date.timeIntervalSince1970))
    }

    func testBothMovedAndTheKindleIsNewer() async {
        let (store, sync, id) = await settled(at: 100)
        listen(store, id, to: 300, ago: 600)
        mock.read(7, fraction: 0.5, ago: 60)
        await sync.syncNow()
        XCTAssertEqual(sync.offer(for: id)?.offer.bothMoved, true)
        XCTAssertTrue(mock.writes.isEmpty, "an older place is not sent")

        // "Stay here" confirms the audio as of now, and the reader hears it.
        sync.declined(id)
        await sync.syncNow()
        XCTAssertNil(sync.offer(for: id))
        XCTAssertEqual(mock.position(of: 7)?["fraction"] as? Double, 0.3)
    }

    func testAnotherDeviceIsFasterThanTheWrite() async {
        let (store, sync, id) = await settled(at: 100)
        listen(store, id, to: 300, ago: 60)
        mock.beforeWrite = { [mock] in mock!.read(7, fraction: 0.8, ago: 1) }
        await sync.syncNow()
        XCTAssertEqual(sync.offer(for: id)?.offer.position.fraction, 0.8, "applied: false is an offer")
        XCTAssertEqual(position(store, id), 300)
    }

    /// The server has the place, the phone never heard back and listened on.
    func testTheOwnPlaceIsNoOfferAfterALostAnswer() async {
        let (store, sync, id) = await settled()
        listen(store, id, to: 300)
        mock.losesWriteAnswer = true
        await sync.syncNow()
        XCTAssertEqual(sync.status, .failed(.slow))
        XCTAssertEqual(mock.position(of: 7)?["fraction"] as? Double, 0.3)
        mock.losesWriteAnswer = false
        pass(600)
        listen(store, id, to: 800)
        await sync.syncNow()
        XCTAssertNil(sync.state.links[id]?.offer)
        XCTAssertEqual(mock.position(of: 7)?["fraction"] as? Double, 0.8)
    }

    /// The jump is newer than the write that is still on its way.
    func testAJumpDuringAWriteIsSentToo() async {
        let (store, sync, id) = await settled()
        mock.read(7, fraction: 0.5)
        await sync.syncNow()
        XCTAssertNotNil(sync.offer(for: id))
        pass(60)
        listen(store, id, to: 110)
        mock.delay = 0.2
        async let running: Void = sync.syncNow()
        try? await Task.sleep(for: .milliseconds(300))
        pass(5)
        sync.accepted(id, from: 110, to: 500)
        mock.delay = 0
        await running
        await sync.syncNow()
        XCTAssertEqual(mock.position(of: 7)?["fraction"] as? Double, 0.5)
    }

    /// The reader wrote after our GET, and our own later place replaced it: the
    /// server hands the replaced place back in `other`.
    func testAPlaceReplacedDuringTheWriteIsStillOffered() async throws {
        let (store, sync, id) = await settled(at: 100)
        listen(store, id, to: 300, ago: 60)
        mock.beforeWrite = { [mock] in mock!.read(7, fraction: 0.8, ago: 120) }
        await sync.syncNow()
        mock.beforeWrite = nil
        XCTAssertEqual(mock.position(of: 7)?["source"] as? String, "app", "the newest place won")
        let open = try XCTUnwrap(sync.offer(for: id))
        XCTAssertEqual(open.offer.position.fraction, 0.8)
        XCTAssertTrue(open.offer.bothMoved)
        sync.accepted(id, from: 300, to: 800)
        await sync.syncNow()
        XCTAssertEqual(mock.position(of: 7)?["fraction"] as? Double, 0.8, "going there reaches the reader")
    }

    /// Positions from before the update have no time; none may be invented.
    func testAPlaceWithoutATimeIsNeverSent() async {
        let store = makeStore(samples: true)
        mock.add(id: 1, "Project Hail Mary", ["Andy Weir"])
        let sync = makeSync(store)
        _ = await sync.connect(address: mock.address, credential: mock.token)
        XCTAssertEqual(sync.state.links.count, 1)
        XCTAssertTrue(mock.writes.isEmpty)
    }

    func testFirstLinkWithANewerAudiobookAsksNothing() async {
        let store = makeStore()
        let id = add("Piranesi", to: store)
        mock.add(id: 7, "Piranesi", ["Susanna Clarke"])
        mock.read(7, fraction: 0.2, ago: 9000)
        listen(store, id, to: 700)
        let sync = makeSync(store)
        sync.open(id)
        _ = await sync.connect(address: mock.address, credential: mock.token)
        XCTAssertNil(sync.offer(for: id))
        XCTAssertEqual(mock.position(of: 7)?["fraction"] as? Double, 0.7)
    }

    func testBothEnds() async {
        let (_, sync, id) = await settled(at: 400)
        mock.read(7, fraction: 1, ago: 5, text: "ISBN and other words from the last page of it")
        await sync.syncNow()
        XCTAssertEqual(sync.offer(for: id)?.target.time, 1000)
        pass(60)
        mock.read(7, fraction: 0, ago: 5)
        await sync.syncNow()
        XCTAssertEqual(sync.offer(for: id)?.target.time, 0, "a newer place replaces the open offer")
    }

    // MARK: the network

    func testTheQueueSurvivesARestartAndKeepsTheTrueTime() async throws {
        var id = UUID()
        do {
            let store = makeStore(onDisk: true)
            id = add("Piranesi", to: store)
            mock.add(id: 7, "Piranesi", ["Susanna Clarke"])
            let sync = makeSync(store)
            _ = await sync.connect(address: mock.address, credential: mock.token)
            mock.stop()
            listen(store, id, to: 200)
            await sync.syncNow()
            XCTAssertEqual(sync.status, .failed(.unreachable))
            pass(60)
            listen(store, id, to: 260)
            await sync.syncNow()
            XCTAssertTrue(sync.isUnsent(id))
        }
        let spoken = Int(phone.date.timeIntervalSince1970)
        pass(86_400)
        try mock.start()
        mock.forgetRequests()

        let store = makeStore(onDisk: true)
        XCTAssertEqual(position(store, id), 260)
        let sync = makeSync(store)
        await sync.syncNow()
        XCTAssertEqual(mock.writes.count, 1, "only the newest place of a book is sent")
        XCTAssertEqual(mock.position(of: 7)?["ts"] as? Int, spoken, "with the time it was heard")
        XCTAssertFalse(sync.isUnsent(id))
    }

    func testABusyServerIsLeftAlone() async {
        let (_, sync, _) = await settled()
        mock.failure = .status(429, code: "rate", retryAfter: 90)
        await sync.syncNow()
        XCTAssertEqual(sync.status, .failed(.busy(retryAfter: 90)))
        mock.failure = nil
        mock.forgetRequests()
        pass(30)
        await sync.syncNow()
        XCTAssertTrue(mock.requests.isEmpty, "no request before Retry-After")
        pass(61)
        await sync.syncNow()
        XCTAssertEqual(sync.status, .ready)
    }

    func testFailuresKeepEverything() async {
        let (store, sync, id) = await settled()
        listen(store, id, to: 800)
        for failure in [MockReadova.Failure.brokenJSON, .html, .status(503, code: "database"), .silence] {
            mock.failure = failure
            await sync.syncNow()
            guard case .failed = sync.status else { return XCTFail("\(failure) went unnoticed") }
            XCTAssertTrue(sync.isUnsent(id))
            XCTAssertEqual(sync.state.links[id]?.remoteID, 7)
        }
        mock.failure = nil
        await sync.syncNow()
        XCTAssertEqual(mock.position(of: 7)?["fraction"] as? Double, 0.8)
    }

    func testARevokedTokenAndItsReplacement() async {
        let (store, sync, id) = await settled()
        mock.tokenIsValid = false
        listen(store, id, to: 640)
        await sync.syncNow()
        XCTAssertEqual(sync.status, .failed(.token))
        mock.tokenIsValid = true
        let problem = await sync.connect(address: mock.address, credential: mock.token)
        XCTAssertNil(problem)
        XCTAssertEqual(sync.state.links[id]?.remoteID, 7, "a new token keeps the links")
        XCTAssertEqual(mock.position(of: 7)?["fraction"] as? Double, 0.64)
    }

    func testAnUnchangedListIsNotSentAgain() async {
        let (_, sync, id) = await settled()
        await sync.syncNow()
        mock.forgetRequests()
        await sync.syncNow()
        XCTAssertEqual(mock.requests.map(\.status), [304])
        XCTAssertEqual(sync.status, .ready)
        XCTAssertEqual(sync.state.books.count, 1)
        XCTAssertEqual(sync.state.links[id]?.isGone, false)
    }

    func testOneRefusedBookDoesNotStopTheOthers() async {
        let (store, sync, id) = await settled()
        let other = add("Der Schwarm", "Frank Schätzing", to: store)
        mock.add(id: 8, "Der Schwarm", ["Frank Schätzing"])
        listen(store, id, to: 300)
        listen(store, other, to: 300)
        mock.writeFailure = .status(400, code: "invalid")
        await sync.syncNow()
        XCTAssertEqual(sync.status, .failed(.refused("Mock says invalid")))
        XCTAssertEqual(mock.writes.count, 2)
    }

    // MARK: clocks

    func testAWrongPhoneClockIsCorrected() async {
        for error in [86_400.0, -86_400] {
            mock.stop()
            try? await setUp()
            phone.date += error
            let (store, sync, id) = await settled(at: 100)
            listen(store, id, to: 500, ago: 20)
            await sync.syncNow()
            XCTAssertEqual(sync.status, .ready)
            XCTAssertEqual(
                Double(mock.position(of: 7)?["ts"] as? Int ?? 0), server.date.timeIntervalSince1970 - 20, accuracy: 2)

            pass(600)
            mock.read(7, fraction: 0.9, ago: 60)
            await sync.syncNow()
            XCTAssertNotNil(sync.offer(for: id), "the reader is newer in spite of the phone's date")
        }
    }

    /// The clock jumped back between listening and sending: the stamp would
    /// lie in the future and the server would refuse it forever.
    func testNothingIsSentFromTheFuture() async {
        let (store, sync, id) = await settled()
        listen(store, id, to: 500, ago: -7200)
        await sync.syncNow()
        XCTAssertEqual(sync.status, .ready)
        XCTAssertEqual(mock.position(of: 7)?["ts"] as? Int, Int(server.date.timeIntervalSince1970))

        pass(60)
        await sync.syncNow()
        XCTAssertEqual(mock.writes.count, 1, "nobody listened, so nothing is new")
    }

    // MARK: links

    func testAnISBNFoundByARescanLinksTheBook() async {
        let store = makeStore()
        let id = add("Der Marsianer", "Andy Weir", to: store)
        mock.add(id: 7, "The Martian", ["Andy Weir"], isbn13: "9780553418026")
        let sync = makeSync(store)
        _ = await sync.connect(address: mock.address, credential: mock.token)
        XCTAssertNil(sync.state.links[id])

        store.apply(
            Reconciliation(updated: [.init(id: id, book: IndexedBook(
                id: id, relativePath: "\(id).m4b", fileSize: 2, title: "Der Marsianer", author: "Andy Weir",
                duration: 1000, isbn: "9780553418026"), moved: false)]),
            folderID: UUID())
        await sync.syncNow()
        XCTAssertEqual(sync.state.links[id]?.remoteID, 7)
    }

    func testTwoAudiobooksWithOneTitleAreAQuestion() async {
        let store = makeStore()
        let (a, b) = (add("Piranesi", to: store), add("Piranesi (Unabridged)", to: store))
        mock.add(id: 7, "Piranesi", ["Susanna Clarke"])
        let sync = makeSync(store)
        _ = await sync.connect(address: mock.address, credential: mock.token)
        XCTAssertTrue(sync.state.links.isEmpty)
        XCTAssertEqual(sync.suggestions[a]?.id, 7)
        XCTAssertEqual(sync.suggestions[b]?.id, 7)

        sync.link(b, to: sync.state.books[0])
        await sync.syncNow()
        XCTAssertEqual(sync.state.links[b]?.byHand, true)
        XCTAssertNil(sync.state.links[a])
        XCTAssertNil(sync.suggestions[a], "the book is taken")

        sync.link(a, to: sync.state.books[0])
        await sync.syncNow()
        XCTAssertNil(sync.state.links[b], "one e-book follows one audiobook")
        XCTAssertNotNil(sync.state.links[a])
    }

    func testAChoiceByHandIsNeverOverwritten() async {
        let store = makeStore()
        let id = add("Piranesi", to: store)
        mock.add(id: 1, "The Martian", ["Andy Weir"])
        let sync = makeSync(store)
        _ = await sync.connect(address: mock.address, credential: mock.token)
        sync.link(id, to: sync.state.books[0])
        mock.add(id: 7, "Piranesi", ["Susanna Clarke"])
        await sync.syncNow()
        XCTAssertEqual(sync.state.links[id]?.remoteID, 1)

        sync.unlink(id)
        await sync.syncNow()
        XCTAssertNil(sync.state.links[id], "a removed link does not come back by itself")
        XCTAssertNil(sync.suggestions[id])
    }

    func testABookDeletedOnTheServer() async {
        let (store, sync, id) = await settled()
        mock.remove(id: 7)
        listen(store, id, to: 900)
        await sync.syncNow()
        XCTAssertNil(sync.state.links[id], "an automatic link goes with its book")
        XCTAssertTrue(mock.writes.isEmpty)

        mock.add(id: 9, "Something Else", ["Nobody"])
        await sync.syncNow()
        sync.link(id, to: sync.state.books[0])
        await sync.syncNow()
        mock.remove(id: 9)
        await sync.syncNow()
        XCTAssertEqual(sync.state.links[id]?.isGone, true, "a choice by hand stays and says what is wrong")
        XCTAssertEqual(sync.status, .ready)
    }

    func testABookDeletedBetweenListAndWrite() async {
        let (store, sync, id) = await settled()
        listen(store, id, to: 900)
        mock.beforeWrite = { [mock] in mock!.remove(id: 7) }
        await sync.syncNow()
        XCTAssertEqual(sync.state.links[id]?.isGone, true)
        XCTAssertEqual(sync.status, .ready)
    }

    func testAnotherServerStartsWithoutLinks() async throws {
        let (_, sync, id) = await settled()
        let second = MockReadova()
        try second.start()
        defer { second.stop() }
        _ = await sync.connect(address: second.address, credential: second.token)
        XCTAssertNil(sync.state.links[id], "book 7 is another book over there")
    }

    // MARK: things that happen during a request

    func testDisconnectingDuringARequestLeavesNothingBehind() async {
        let (_, sync, id) = await settled()
        mock.read(7, fraction: 0.9)
        mock.delay = 0.3
        async let running: Void = sync.syncNow()
        try? await Task.sleep(for: .milliseconds(100))
        sync.disconnect()
        await running
        XCTAssertEqual(sync.status, .off)
        XCTAssertNil(sync.state.links[id]?.offer)
        XCTAssertTrue(sync.state.books.isEmpty)
    }

    func testDisconnectingWhileConnectingStaysDisconnected() async {
        mock.offer(code: "K7QM-4XRD")
        let address = mock.address
        for credential in [mock.token, "K7QM-4XRD"] {
            let sync = makeSync(makeStore())
            mock.delay = 0.3
            async let connecting = sync.connect(address: address, credential: credential)
            try? await Task.sleep(for: .milliseconds(100))
            sync.disconnect()
            _ = await connecting
            XCTAssertFalse(sync.isConnected)
            XCTAssertNil(keychain.read())
        }
    }

    func testAnotherEbookChosenDuringAFailingWriteIsNotGone() async {
        let (store, sync, id) = await settled()
        mock.add(id: 8, "Piranesi (Illustrated)", ["Susanna Clarke"])
        await sync.syncNow()
        listen(store, id, to: 300)
        mock.writeFailure = .status(404, code: "book")
        mock.delay = 0.2
        async let running: Void = sync.syncNow()
        try? await Task.sleep(for: .milliseconds(300))
        sync.link(id, to: sync.state.books.first { $0.id == 8 }!)
        mock.writeFailure = nil
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(sync.state.links[id]?.isGone, false)
        await running
    }

    func testListeningOnDuringARequestIsSentAfterwards() async {
        let (store, sync, id) = await settled()
        listen(store, id, to: 300)
        mock.delay = 0.2
        async let running: Void = sync.syncNow()
        try? await Task.sleep(for: .milliseconds(300))
        pass(10)
        listen(store, id, to: 310)
        sync.sync()
        await running
        XCTAssertEqual(mock.position(of: 7)?["fraction"] as? Double, 0.31)
    }

    // MARK: with the player

    private func player() async -> (AppModel, PositionSync, UUID) {
        let store = makeStore(samples: true)
        mock.add(id: 1, "Project Hail Mary", ["Andy Weir"])
        mock.add(id: 2, "Der Schwarm", ["Frank Schätzing"])
        let sync = makeSync(store)
        let model = AppModel(store: store, engine: MockEngine(), sync: sync)
        _ = await sync.connect(address: mock.address, credential: mock.token)
        return (model, sync, model.currentBookID!)
    }

    func testJumpAndBack() async throws {
        let (model, sync, id) = await player()
        XCTAssertEqual(model.engine.position, 40)
        mock.read(1, fraction: 0.75, ago: 60)
        await sync.syncNow()
        XCTAssertEqual(model.engine.position, 40, "an offer moves nothing")

        model.jumpToOffer()
        XCTAssertEqual(model.engine.position, 72)
        XCTAssertNil(sync.offer(for: id))
        await sync.syncNow()
        XCTAssertTrue(mock.writes.isEmpty, "the reader's own place is not news to the reader")

        model.goBack()
        XCTAssertEqual(model.engine.position, 40)
        XCTAssertNil(sync.state.back[id])
        await sync.syncNow()
        XCTAssertEqual(try XCTUnwrap(mock.position(of: 1)?["fraction"] as? Double), 40.0 / 96, accuracy: 0.001)
        XCTAssertNil(sync.offer(for: id), "the rejected place does not come back")
    }

    func testAPlayingBookIsNeverMovedAndSentOnceAMinute() async throws {
        let (model, sync, id) = await player()
        let engine = try XCTUnwrap(model.engine as? MockEngine)
        engine.play()
        mock.read(1, fraction: 0.9, ago: 5)
        await sync.syncNow()
        XCTAssertNotNil(sync.offer(for: id))
        XCTAssertEqual(engine.position, 40)
        XCTAssertTrue(engine.isPlaying)

        for _ in 0..<130 {
            pass(1)
            engine.advance(by: 1)
        }
        await sync.syncNow()
        XCTAssertLessThanOrEqual(mock.writes.count, 3)
        XCTAssertGreaterThanOrEqual(mock.writes.count, 1)
        XCTAssertEqual(engine.position, 170)
        XCTAssertNil(sync.offer(for: id), "the audio has played through the reader's place")
    }

    func testPauseSends() async {
        let (model, sync, _) = await player()
        model.engine.play()
        (model.engine as? MockEngine)?.advance(by: 10)
        model.engine.pause()
        await sync.syncNow()
        XCTAssertEqual((mock.position(of: 1)?["fraction"] as? Double) ?? 0, 50.0 / 96, accuracy: 0.001)
    }

    func testSwitchingTheBookDuringARequest() async throws {
        let (model, sync, first) = await player()
        let second = try XCTUnwrap(model.store.books.first { $0.title == "Der Schwarm" }?.id)
        mock.read(1, fraction: 0.9, ago: 5)
        mock.delay = 0.3
        async let running: Void = sync.syncNow()
        try? await Task.sleep(for: .milliseconds(100))
        model.openBook(second)
        await running
        XCTAssertEqual(model.currentBookID, second)
        XCTAssertEqual(model.engine.position, 8, "the answer about the first book does not touch the second")
        XCTAssertNil(sync.offer(for: second))
        model.jumpToOffer()
        XCTAssertEqual(model.engine.position, 8)

        mock.delay = 0
        model.openBook(first)
        await sync.syncNow()
        XCTAssertNotNil(sync.offer(for: first), "and it waits for the first one")
    }

    /// A file that is not there leaves the old book in the engine.
    func testABookThatDoesNotLoadKeepsItsOwnPlace() async throws {
        let (model, _, _) = await player()
        let missing = add("Piranesi 2", to: model.store)
        model.engine.seek(to: 77)
        model.openBook(missing)
        model.engine.seek(to: 12)
        XCTAssertEqual(position(model.store, missing), 0)
        XCTAssertNil(model.store.books.first { $0.id == missing }?.positionAt)
    }

    /// The book that failed to load never played, so its offer stays.
    func testAnotherBooksAudioDoesNotAnswerAnOffer() async throws {
        let (model, sync, _) = await player()
        let engine = try XCTUnwrap(model.engine as? MockEngine)
        let missing = add("Jonathan Strange", to: model.store)
        mock.add(id: 7, "Jonathan Strange", ["Susanna Clarke"])
        mock.read(7, fraction: 0.05, ago: 5)
        model.openBook(missing)
        await sync.syncNow()
        XCTAssertNotNil(sync.offer(for: missing))
        engine.seek(to: 20)
        engine.play()
        for _ in 0..<70 {
            pass(1)
            engine.advance(by: 1)
        }
        await sync.syncNow()
        XCTAssertNotNil(sync.offer(for: missing))
    }

    func testAnOddFractionFromAServerIsShown() {
        XCTAssertEqual(SyncText.percent(1e300), "100 %")
        XCTAssertEqual(SyncText.percent(-3), "0 %")
        XCTAssertEqual(SyncText.percent(0.437), "44 %")
    }

    func testOnlyARealMoveGetsATime() {
        let store = makeStore()
        let id = add("Piranesi", to: store)
        store.updatePosition(bookID: id, position: 0.4, speed: 1)
        XCTAssertNil(store.books[0].positionAt)
        store.updatePosition(bookID: id, position: 30, speed: 1)
        XCTAssertEqual(store.books[0].positionAt, phone.date)
        pass(500)
        store.updatePosition(bookID: id, position: 30, speed: 1.5)
        XCTAssertEqual(store.books[0].positionAt, phone.date.addingTimeInterval(-500), "speed is not a place")
    }
}
