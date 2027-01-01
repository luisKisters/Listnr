import XCTest

@testable import Listnr

/// What the player holds when a book's file cannot be loaded, and what it
/// shows while one plays.
@MainActor
final class LoadBookTests: XCTestCase {
    private var store: ListnrStore!
    private var local = true

    override func setUp() async throws {
        store = ListnrStore(inMemory: true, seedSamples: true)
        local = true
    }

    private func makeModel() -> AppModel {
        AppModel(store: store, engine: MockEngine(), isLocal: { [unowned self] _ in local })
    }

    private func id(_ title: String) throws -> UUID {
        try XCTUnwrap(store.books.first { $0.title == title }?.id)
    }

    func testABookThatDoesNotLoadStopsTheOldOne() throws {
        let model = makeModel()
        model.engine.play()
        local = false
        try model.openBook(id("Der Schwarm"))

        XCTAssertEqual(model.currentBook?.title, "Der Schwarm")
        XCTAssertFalse(model.engine.isPlaying, "the old book must not play under the new title")
        XCTAssertEqual(model.position, 8, "the place of the new book stays on screen")
        XCTAssertNotNil(model.playbackNotice)
    }

    func testABookLoadsByItselfOnceItsFileIsLocal() async throws {
        local = false
        let model = makeModel()
        XCTAssertNotNil(model.playbackNotice)

        local = true
        for _ in 0..<100 where model.playbackNotice != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(model.playbackNotice)
        XCTAssertEqual(model.engine.position, 40, "it continues at the saved place")
        XCTAssertFalse(model.engine.isPlaying, "loading never starts playback")
    }

    func testAJumpAndASpeedChosenWhileWaitingCount() async throws {
        local = false
        let model = makeModel()
        try model.jumpFromScan(bookID: id("Der Schwarm"), time: 70)
        model.setSpeed(1.5)
        XCTAssertEqual(model.position, 70)

        local = true
        try model.openBook(id("Der Schwarm"))
        XCTAssertEqual(model.engine.position, 70)
        XCTAssertEqual(model.engine.speed, 1.5)
    }

    func testAnotherBookCancelsTheWait() async throws {
        local = false
        let model = makeModel()
        local = true
        try model.openBook(id("Der Schwarm"))
        model.engine.seek(to: 60)

        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(model.engine.position, 60, "the wait for the first book must not reload anything")
    }

    func testAMissingFileThatComesBackLoads() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        store = ListnrStore(inMemory: true, seedSamples: false)
        let folder = store.addFolder(try FolderSource.make(from: directory))
        let book = IndexedBook(relativePath: "chapters.m4b", fileSize: 1, title: "Back", author: "", duration: 50)
        store.apply(Reconciliation(added: [book]), folderID: folder.id)
        store.apply(Reconciliation(missing: [book.id]), folderID: folder.id)

        let model = makeModel()
        for _ in 0..<100 where model.isScanning { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(model.playbackNotice, "a dead play button says why")

        let fixture = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "chapters", withExtension: "m4b"))
        try FileManager.default.copyItem(at: fixture, to: directory.appendingPathComponent("chapters.m4b"))
        model.rescanSources(force: true)
        for _ in 0..<100 where model.playbackNotice != nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(model.playbackNotice)
        XCTAssertGreaterThan(model.engine.duration, 0)
    }

    func testTheChapterFollowsTheAudio() throws {
        let model = makeModel()
        let engine = try XCTUnwrap(model.engine as? MockEngine)
        XCTAssertEqual(model.currentBook?.currentChapter?.title, "Chapter 4")
        engine.play()
        engine.advance(by: 5)
        XCTAssertEqual(model.currentBook?.currentChapter?.title, "Chapter 5")
    }

    func testANoteOnABookWithoutItsFileKeepsThePlace() throws {
        local = false
        let model = makeModel()
        model.beginNoteCapture()
        model.saveNote(text: "Astrophage")
        XCTAssertEqual(model.notesForCurrentBook.first?.timestamp, 40)
    }
}
