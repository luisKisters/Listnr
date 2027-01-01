import AVFoundation
import XCTest

@testable import Listnr

/// The sleep timer is a deadline, not a countdown. These tests drive
/// `MockEngine`'s injectable clock by hand, so nothing here waits on wall time.
@MainActor
final class SleepTimerTests: XCTestCase {
    private let epoch = Date(timeIntervalSince1970: 1_000_000)

    /// A ten-hour book, playing, on a frozen clock.
    private func makePlaying() -> MockEngine {
        let engine = MockEngine()
        let start = epoch
        engine.now = { start }
        try? engine.load(url: URL(fileURLWithPath: "/tmp/long.m4a"), startPosition: 0, speed: 1)
        engine.play()
        return engine
    }

    func testArmedTimerSurvivesUpToTheDeadline() {
        let engine = makePlaying()
        engine.armSleepTimer(minutes: 15)
        XCTAssertEqual(engine.sleepRemaining ?? 0, 900, accuracy: 0.001)

        engine.advance(by: 14 * 60 + 59)
        XCTAssertTrue(engine.isPlaying, "the timer must not fire one second early")
        XCTAssertEqual(engine.sleepRemaining ?? 0, 1, accuracy: 0.001)
        XCTAssertEqual(engine.position, 899, accuracy: 0.001)
    }

    func testDeadlineStopsPlayback() {
        let engine = makePlaying()
        engine.armSleepTimer(minutes: 15)
        engine.advance(by: 15 * 60 + 1)

        XCTAssertFalse(engine.isPlaying, "playback stops at the deadline, it never ducks")
        XCTAssertNil(engine.sleepRemaining)
        XCTAssertNil(engine.sleepArmedMinutes)
    }

    func testOffClearsTheDeadline() {
        let engine = makePlaying()
        engine.armSleepTimer(minutes: 30)
        XCTAssertNotNil(engine.sleepRemaining)

        engine.armSleepTimer(minutes: nil)
        XCTAssertNil(engine.sleepRemaining)
        XCTAssertNil(engine.sleepArmedMinutes)

        engine.advance(by: 60 * 60)
        XCTAssertTrue(engine.isPlaying, "a cleared timer must never fire")
    }

    func testReArmingResetsRatherThanStacks() {
        let engine = makePlaying()
        engine.armSleepTimer(minutes: 60)
        engine.advance(by: 10 * 60)
        XCTAssertEqual(engine.sleepRemaining ?? 0, 50 * 60, accuracy: 0.001)

        engine.armSleepTimer(minutes: 15)
        XCTAssertEqual(engine.sleepRemaining ?? 0, 15 * 60, accuracy: 0.001)
        XCTAssertEqual(engine.sleepArmedMinutes, 15)

        engine.advance(by: 15 * 60 + 1)
        XCTAssertFalse(engine.isPlaying, "the second arming is the one that counts")
    }

    func testArmingWhilePausedDoesNotStartPlayback() {
        let engine = makePlaying()
        engine.pause()
        engine.armSleepTimer(minutes: 15)

        XCTAssertFalse(engine.isPlaying, "arming a timer is not a play command")
        XCTAssertEqual(engine.sleepRemaining ?? 0, 900, accuracy: 0.001)
    }

    func testManualPauseLeavesTheTimerRunning() {
        let engine = makePlaying()
        engine.armSleepTimer(minutes: 15)
        engine.advance(by: 5 * 60)
        engine.pause()

        // The clock keeps running while the book is paused (mockup behaviour).
        engine.advance(by: 5 * 60)
        XCTAssertEqual(engine.sleepRemaining ?? 0, 5 * 60, accuracy: 0.001)
        XCTAssertEqual(engine.sleepArmedMinutes, 15)

        engine.advance(by: 5 * 60 + 1)
        XCTAssertNil(engine.sleepRemaining, "the deadline still passes while paused")
        XCTAssertFalse(engine.isPlaying)
    }

    func testATimerThatEndsDuringANoteKeepsTheBookPaused() {
        let engine = makePlaying()
        let model = AppModel(store: ListnrStore(inMemory: true, seedSamples: true), engine: engine)
        engine.play()
        engine.armSleepTimer(minutes: 15)
        model.beginNoteCapture()
        engine.advance(by: 15 * 60 + 1)
        model.cancelNoteCapture()
        XCTAssertFalse(engine.isPlaying)
    }

    func testRemainingIsNilWhenNoTimerRuns() {
        let engine = makePlaying()
        XCTAssertNil(engine.sleepRemaining)
        XCTAssertNil(engine.sleepArmedMinutes)
    }
}

/// The real engine on a real file: what `MockEngine` cannot prove.
@MainActor
final class AudioPlayerEngineTests: XCTestCase {
    private var engine: AudioPlayerEngine!

    override func setUp() async throws {
        engine = AudioPlayerEngine()
        try load(at: 40)
    }

    override func tearDown() async throws {
        engine.stop()
        engine = nil
    }

    /// `alpha.m4a` is 96 seconds long.
    private func load(at position: TimeInterval) throws {
        let url = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "alpha", withExtension: "m4a"))
        try engine.load(url: url, startPosition: position, speed: 1)
    }

    /// Waits until the ticker has read the position back from the player.
    private func waitForTick(file: StaticString = #filePath, line: UInt = #line) async {
        let start = engine.position
        for _ in 0..<100 where engine.position == start {
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNotEqual(engine.position, start, "the player never moved", file: file, line: line)
    }

    private func interrupt(_ type: AVAudioSession.InterruptionType, resume: Bool = false) {
        NotificationCenter.default.post(
            name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
                AVAudioSessionInterruptionTypeKey: type.rawValue,
                AVAudioSessionInterruptionOptionKey:
                    resume ? AVAudioSession.InterruptionOptions.shouldResume.rawValue : 0,
            ])
    }

    func testPlayStartsAtTheSavedPosition() async {
        engine.play()
        await waitForTick()
        XCTAssertEqual(engine.position, 40, accuracy: 5)
    }

    func testFinishedBookStartsOver() async throws {
        try load(at: 96)
        XCTAssertEqual(engine.position, engine.duration)
        engine.play()
        await waitForTick()
        XCTAssertLessThan(engine.position, 5)
        XCTAssertTrue(engine.isPlaying)
    }

    func testFinishedPlaceStaysWhileTheSleepTimerRuns() async throws {
        engine.armSleepTimer(minutes: 15)
        engine.seek(to: 95.5)
        engine.play()
        for _ in 0..<100 where engine.isPlaying { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(engine.isPlaying)
        try await Task.sleep(for: .milliseconds(600))   // two ticks
        XCTAssertEqual(engine.position, engine.duration)
    }

    func testStopKeepsTheSleepTimer() {
        engine.armSleepTimer(minutes: 15)
        engine.stop()
        XCTAssertEqual(engine.sleepArmedMinutes, 15)
    }

    func testNoteDuringACallKeepsTheBookPaused() {
        let model = AppModel(store: ListnrStore(inMemory: true, seedSamples: true), engine: engine)
        engine.play()
        interrupt(.began)
        model.beginNoteCapture()
        interrupt(.ended, resume: true)
        XCTAssertFalse(engine.isPlaying)
    }

    func testACallDoesNotBringBackTheOldBook() throws {
        let store = ListnrStore(inMemory: true, seedSamples: true)
        let model = AppModel(store: store, engine: engine)
        let other = UUID()
        store.apply(
            Reconciliation(added: [IndexedBook(
                id: other, relativePath: "gone.m4b", fileSize: 1, title: "Gone", author: "", duration: 50)]),
            folderID: UUID())
        engine.play()
        interrupt(.began)
        model.openBook(other)
        interrupt(.ended, resume: true)
        XCTAssertFalse(engine.isPlaying)
    }

    func testAStartedOverBookPausedAtOnceIsAtTheStart() throws {
        engine.armSleepTimer(minutes: 15)
        try load(at: 96)
        engine.play()
        engine.pause()
        XCTAssertLessThan(engine.position, 5)
    }

    func testPlayWithoutABookStaysPaused() {
        engine.stop()
        engine.play()
        XCTAssertFalse(engine.isPlaying)
    }

    func testCallPausesAndResumes() {
        engine.play()
        interrupt(.began)
        XCTAssertFalse(engine.isPlaying)
        interrupt(.ended, resume: true)
        XCTAssertTrue(engine.isPlaying)
    }

    func testCallNeverStartsAPausedBook() {
        interrupt(.began)
        interrupt(.ended, resume: true)
        XCTAssertFalse(engine.isPlaying)
    }

    func testPauseDuringACallSticks() {
        engine.play()
        interrupt(.began)
        engine.pause()
        interrupt(.ended, resume: true)
        XCTAssertFalse(engine.isPlaying)
    }

    func testCallWithoutResumeHintStaysPaused() {
        engine.play()
        interrupt(.began)
        interrupt(.ended)
        XCTAssertFalse(engine.isPlaying)
    }

    private func unplugHeadphones() {
        NotificationCenter.default.post(
            name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [
                AVAudioSessionRouteChangeReasonKey:
                    AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue,
            ])
    }

    func testUnpluggedHeadphonesPause() {
        engine.play()
        unplugHeadphones()
        XCTAssertFalse(engine.isPlaying)
    }

    func testHeadphonesUnpluggedDuringANoteKeepTheBookPaused() {
        let model = AppModel(store: ListnrStore(inMemory: true, seedSamples: true), engine: engine)
        engine.play()
        model.beginNoteCapture()
        unplugHeadphones()
        model.saveNote(text: "Astrophage")
        XCTAssertFalse(engine.isPlaying, "nothing plays aloud on the speaker")
    }

    func testAPlayerThatBreaksOffKeepsThePlace() async throws {
        engine.audioPlayerDidFinishPlaying(AVAudioPlayer(), successfully: false)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(engine.position, 40)
    }
}
