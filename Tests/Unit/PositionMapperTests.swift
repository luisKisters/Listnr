import XCTest
@testable import Listnr

final class PositionMapperTests: XCTestCase {
    /// 1000 distinct words, one every 0.5 s.
    private let words: [TranscriptWord] = (0..<1000).map {
        TranscriptWord(text: "wort\(PositionMapperTests.letters($0))", start: Double($0) * 0.5)
    }
    private let duration: TimeInterval = 500

    private static func letters(_ n: Int) -> String {
        String(String(n + 1000).map { Character(UnicodeScalar(UInt8(97 + Int(String($0))!))) })
    }

    private func chapters(_ list: [(String, Double)]) -> [Chapter] {
        var start = 0.0
        return list.enumerated().map { i, item in
            defer { start += item.1 }
            return Chapter(id: i, title: item.0, start: start, duration: item.1)
        }
    }

    private func text(_ range: Range<Int>) -> String { words[range].map(\.text).joined(separator: " ") }

    private func position(
        _ fraction: Double, text: String? = nil, chapter: RemoteChapter? = nil
    ) -> RemotePosition {
        RemotePosition(ts: 1, source: "kindle", device: nil, fraction: fraction, chapter: chapter, text: text)
    }

    private func target(
        _ position: RemotePosition, _ chapters: [Chapter] = [], words: [TranscriptWord]? = nil
    ) -> AudioTarget? {
        PositionMapper.target(for: position, chapters: chapters, duration: duration, words: words ?? self.words)
    }

    // MARK: text

    func testTheWordsOnThePageWinOverEverythingElse() {
        let found = target(position(0.9, text: text(200..<240), chapter: .init(index: 1, count: 1, title: "X", fraction: 0)))
        XCTAssertEqual(found, AudioTarget(time: 100, way: .text))
    }

    /// The transcriber hears some words differently than the book spells them.
    func testAFewMisheardWordsStillFindThePlace() throws {
        var page = words[300..<340].map(\.text)
        for i in stride(from: 8, to: 40, by: 9) { page[i] = "falsch" }
        let found = try XCTUnwrap(target(position(0.1, text: page.joined(separator: " "))))
        XCTAssertEqual(found.way, .text)
        XCTAssertEqual(found.time, 150, accuracy: 2)
    }

    func testAPassageThatComesTwiceIsFoundNearTheReader() {
        let refrain = Array(words[100..<130].map(\.text))
        let twice = words.enumerated().map { i, word in
            (800..<830).contains(i) ? TranscriptWord(text: refrain[i - 800], start: word.start) : word
        }
        let page = refrain.joined(separator: " ")
        XCTAssertEqual(target(position(0.12, text: page), words: twice), AudioTarget(time: 50, way: .text))
        XCTAssertEqual(target(position(0.78, text: page), words: twice), AudioTarget(time: 400, way: .text))
    }

    /// The scan has no expected place, so repetition must still lower its trust.
    func testTheScanStillDistrustsRepetition() throws {
        let refrain = Array(words[100..<130].map(\.text))
        let threeTimes = words.enumerated().map { i, word in
            for start in [500, 800] where (start..<start + 30).contains(i) {
                return TranscriptWord(text: refrain[i - start], start: word.start)
            }
            return word
        }
        XCTAssertNil(PageMatcher.match(ocr: refrain.joined(separator: " "), transcript: threeTimes))
    }

    func testAnotherLanguageOrNoTranscriptFallsBackToTheChapter() {
        let list = chapters([("Kapitel 1", 100), ("Kapitel 2", 300), ("Kapitel 3", 100)])
        let remote = position(
            0.5, text: "the words of a translation that nobody ever spoke in this recording at all",
            chapter: .init(index: 2, count: 3, title: "Chapter 2", fraction: 0.5))
        XCTAssertEqual(target(remote, list), AudioTarget(time: 250, way: .chapter))
        XCTAssertEqual(target(remote, list, words: []), AudioTarget(time: 250, way: .chapter))
    }

    // MARK: chapters

    private func chapterTime(
        _ remote: RemoteChapter, at fraction: Double, in list: [(String, Double)]
    ) -> AudioTarget? {
        target(position(fraction, chapter: remote), chapters(list))
    }

    func testChapterByNameEvenWhenTheCountDiffers() {
        let audio = [("Opening Credits", 5.0), ("Chapter 1 — Waking Up", 95), ("Chapter 2 — Astrophage", 200),
                     ("Chapter 3", 190), ("End Credits", 10)]
        XCTAssertEqual(
            chapterTime(.init(index: 4, count: 30, title: "Astrophage", fraction: 0.5), at: 0.3, in: audio),
            AudioTarget(time: 200, way: .chapter))
    }

    func testChapterByNumberInEverySpelling() {
        let audio = [("Prologue", 20.0), ("Chapter 1", 80), ("Chapter Two", 100), ("Kapitel 3", 100), ("IV", 200)]
        for (title, number, start) in [("0001", 1, 20.0), ("2", 2, 100), ("Three", 3, 200), ("Kapitel 4", 4, 300)] {
            let found = chapterTime(
                .init(index: number + 7, count: 99, title: title, fraction: 0), at: start / 500 + 0.02, in: audio)
            XCTAssertEqual(found, AudioTarget(time: start, way: .chapter), title)
        }
    }

    /// Every part of the e-book ends with a "Conclusion", the audio has one.
    func testALoneNameAtTheOtherEndIsIgnored() {
        let chapters = [
            Chapter(id: 0, title: "Beginnings", start: 0, duration: 950),
            Chapter(id: 1, title: "Conclusion", start: 950, duration: 50),
        ]
        func found(near guess: TimeInterval) -> Int? {
            PositionMapper.matchingChapter(
                for: RemoteChapter(title: "Conclusion", fraction: 0), in: chapters, near: guess, duration: 1000)?.id
        }
        XCTAssertNil(found(near: 300))
        XCTAssertEqual(found(near: 900), 1)
    }

    /// Part one and part two both have a "Chapter 1".
    func testARepeatedNumberTakesThePlausibleOne() {
        let audio = [("Chapter 1", 100.0), ("Chapter 2", 150), ("Chapter 1", 100), ("Chapter 2", 150)]
        XCTAssertEqual(
            chapterTime(.init(index: 3, count: 9, title: "Chapter 1", fraction: 0.5), at: 0.6, in: audio)?.time, 300)
        XCTAssertEqual(
            chapterTime(.init(index: 1, count: 9, title: "Chapter 1", fraction: 0.5), at: 0.1, in: audio)?.time, 50)
    }

    /// The only "Chapter 1" of the audio is far from where the reader is.
    func testAnImplausibleNumberIsIgnored() {
        let audio = [("Chapter 1", 100.0), ("Chapter 2", 400)]
        XCTAssertEqual(
            chapterTime(.init(index: 30, count: 60, title: "Chapter 1", fraction: 0.5), at: 0.8, in: audio),
            AudioTarget(time: 400, way: .fraction))
    }

    func testTheIndexCountsOnlyWithTheSameNumberOfChapters() {
        let audio = [("Opening Credits", 10.0), ("Alpha", 190), ("Beta", 290), ("Closing Credits", 10)]
        // Two real chapters on both sides, the credits do not count.
        XCTAssertEqual(
            chapterTime(.init(index: 2, count: 2, title: "Zweites", fraction: 0), at: 0.45, in: audio),
            AudioTarget(time: 200, way: .chapter))
        XCTAssertEqual(
            chapterTime(.init(index: 2, count: 7, title: "Zweites", fraction: 0), at: 0.45, in: audio),
            AudioTarget(time: 225, way: .fraction))
    }

    // MARK: percent and the ends

    func testABookWithoutChaptersUsesThePercentage() {
        let remote = position(0.25, chapter: .init(index: 1, count: 4, title: "Anfang", fraction: 0.5))
        XCTAssertEqual(target(remote, [], words: []), AudioTarget(time: 125, way: .fraction))
    }

    func testBothEndsAndBrokenNumbers() {
        XCTAssertEqual(target(position(0, text: text(500..<540)))?.time, 0)
        XCTAssertEqual(target(position(1, text: text(500..<540)))?.time, 500)
        XCTAssertEqual(target(position(1.7), words: [])?.time, 500)
        XCTAssertEqual(target(position(-3), words: [])?.time, 0)
        XCTAssertNil(PositionMapper.target(for: position(0.5), chapters: [], duration: 0, words: []))
    }

    // MARK: the other direction

    func testWhatIsSentFindsTheSamePlaceAgain() throws {
        let list = chapters([("Eins", 200), ("Zwei", 300)])
        for time in [3.0, 50, 123.4, 250, 490, 499] {
            let sent = PositionMapper.write(
                position: time, chapters: list, duration: duration, words: words, ts: 9, baseTs: 4)
            XCTAssertEqual(sent.fraction, time / 500, accuracy: 0.0001)
            XCTAssertEqual(sent.chapter?.index, time < 200 ? 1 : 2)
            XCTAssertEqual(sent.chapter?.count, 2)
            XCTAssertEqual(sent.audio?.positionS, time)
            let back = try XCTUnwrap(target(position(sent.fraction, text: sent.text), list))
            XCTAssertEqual(back.way, .text, "at \(time)")
            XCTAssertEqual(back.time, time, accuracy: 3, "at \(time)")
        }
    }

    func testSpokenTextIsHonestAboutGaps() {
        XCTAssertNil(PositionMapper.spokenText(at: 10, words: []))
        XCTAssertNil(PositionMapper.spokenText(at: 900, words: words), "past the end of a half finished transcript")
        XCTAssertEqual(PositionMapper.spokenText(at: 0, words: words)?.split(separator: " ").count, 40)
        XCTAssertLessThanOrEqual(PositionMapper.spokenText(at: 200, words: words)?.count ?? 0, 600)
    }

    func testSpokenTextNeverCrossesAGap() {
        let gap = words.map { TranscriptWord(text: $0.text, start: $0.start + ($0.start >= 50 ? 100 : 0)) }
        let text = PositionMapper.spokenText(at: 49, words: gap)?.split(separator: " ").map(String.init)
        XCTAssertEqual(text, words[95..<100].map(\.text))
    }

    func testABookWithoutChaptersSendsNone() {
        let sent = PositionMapper.write(position: 700, chapters: [], duration: 500, words: [], ts: 1, baseTs: nil)
        XCTAssertNil(sent.chapter)
        XCTAssertNil(sent.text)
        XCTAssertEqual(sent.fraction, 1, "never more than the whole book")
    }

    // MARK: words on the card

    func testCardWords() {
        func offer(_ fraction: Double, _ source: String?, _ device: String? = nil) -> BookLink.Offer {
            .init(position: RemotePosition(ts: 0, source: source, device: device, fraction: fraction), bothMoved: false)
        }
        let spot = AudioTarget(time: 100, way: .text)
        XCTAssertEqual(SyncText.headline(offer(0.5, "kindle"), target: spot, from: 50), "Your Kindle is further on")
        XCTAssertEqual(SyncText.headline(offer(0.5, "kindle"), target: spot, from: 150), "Your Kindle is further back")
        XCTAssertEqual(SyncText.headline(offer(1, "kindle"), target: spot, from: 0), "Your Kindle finished this book")
        XCTAssertEqual(SyncText.headline(offer(0, "app", "iPad"), target: spot, from: 9), "iPad is at the start")
        let now = Date(timeIntervalSince1970: 1_000_000)
        for (seconds, text) in [(5.0, "just now"), (-90, "just now"), (720, "12 min ago"), (7300, "2 h ago"),
                                (90_000, "yesterday"), (400_000, "4 days ago")] {
            XCTAssertEqual(SyncText.ago(now.addingTimeInterval(-seconds), now: now), text)
        }
    }
}
