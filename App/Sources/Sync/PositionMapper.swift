import Foundation

/// A place in the audio for a place in the e-book, and how it was found.
struct AudioTarget: Equatable, Sendable {
    enum Way: String, Equatable, Sendable {
        case text, chapter, fraction
    }

    var time: TimeInterval
    var way: Way
}

/// Translates between the e-reader's position and the audio. The words on the
/// page are exact, a chapter is close, a percentage is a guess — in that order.
enum PositionMapper {
    static func target(
        for position: RemotePosition, chapters: [Chapter], duration: TimeInterval,
        words: [TranscriptWord]
    ) -> AudioTarget? {
        guard duration > 0 else { return nil }
        let fraction = min(max(position.fraction, 0), 1)
        let guess = fraction * duration
        // Both ends need no search: a title page has no spoken words.
        if fraction == 0 || fraction == 1 { return AudioTarget(time: guess, way: .fraction) }
        if let text = position.text,
           let match = PageMatcher.match(ocr: text, transcript: words, near: guess) {
            return AudioTarget(time: min(match.time, duration), way: .text)
        }
        if let chapter = position.chapter,
           let own = matchingChapter(for: chapter, in: chapters, near: guess, duration: duration) {
            let inside = min(max(chapter.fraction ?? 0, 0), 1) * own.duration
            return AudioTarget(time: min(own.start + inside, duration), way: .chapter)
        }
        return AudioTarget(time: guess, way: .fraction)
    }

    /// What Listnr sends for a place in the audio. `text` starts a breath
    /// before the current word and runs for about 40 words.
    static func write(
        position: TimeInterval, chapters: [Chapter], duration: TimeInterval,
        words: [TranscriptWord], ts: Int, baseTs: Int?
    ) -> PositionWrite {
        let time = min(max(position, 0), max(duration, 0))
        var chapter: RemoteChapter?
        if let i = ChapterMath.index(at: time, in: chapters) {
            let own = chapters[i]
            chapter = RemoteChapter(
                index: i + 1, count: chapters.count, title: own.title,
                fraction: own.duration > 0 ? min(max((time - own.start) / own.duration, 0), 1) : 0)
        }
        return PositionWrite(
            ts: ts, fraction: duration > 0 ? time / duration : 0, chapter: chapter,
            text: spokenText(at: time, words: words),
            audio: .init(positionS: time, durationS: duration), baseTs: baseTs)
    }

    /// Nil when the transcript says nothing within 20 seconds of that time.
    static func spokenText(at time: TimeInterval, words: [TranscriptWord]) -> String? {
        guard let next = words.firstIndex(where: { $0.start > time }) ?? words.indices.last.map({ $0 + 1 })
        else { return nil }
        let current = max(0, next - 1)
        guard abs(words[current].start - time) <= 20 else { return nil }
        let start = max(0, current - 3)
        // Forty words take about 16 s. Beyond 40 s lies a gap, and the words
        // after it stand somewhere else in the book.
        let text = words[start..<min(start + 40, words.count)]
            .filter { abs($0.start - time) <= 40 }
            .map(\.text).joined(separator: " ")
        return String(text.prefix(600))
    }

    // MARK: chapters

    /// Audiobooks and e-books cut a book differently: opening credits, parts, a
    /// title page. So a name counts most, then the number inside the name, and
    /// the plain index only when both sides have the same number of chapters.
    static func matchingChapter(
        for remote: RemoteChapter, in chapters: [Chapter], near guess: TimeInterval,
        duration: TimeInterval
    ) -> Chapter? {
        func time(_ chapter: Chapter) -> TimeInterval {
            chapter.start + (remote.fraction ?? 0) * chapter.duration
        }
        func nearest(_ found: [Chapter]) -> Chapter? {
            found.min { abs(time($0) - guess) < abs(time($1) - guess) }
        }
        /// "Chapter 3" exists once per part, so a number has to be plausible.
        func plausible(_ chapter: Chapter?, within share: Double = 0.25) -> Chapter? {
            chapter.flatMap { abs(time($0) - guess) <= duration * share ? $0 : nil }
        }

        let label = Label(remote.title ?? "")
        let labels = chapters.map { Label($0.title) }
        if !label.name.isEmpty {
            let named = chapters.indices.filter { labels[$0].name == label.name }.map { chapters[$0] }
            // An e-book can have a "Conclusion" per part where the audio has one.
            if named.count == 1, let hit = plausible(named[0], within: 0.5) { return hit }
            if let hit = plausible(nearest(named)) { return hit }
        }
        if let number = label.number {
            let numbered = chapters.indices.filter { labels[$0].number == number }.map { chapters[$0] }
            if let hit = plausible(nearest(numbered)) { return hit }
        }
        guard let index = remote.index, let count = remote.count, index >= 1 else { return nil }
        let story = chapters.indices.filter { !labels[$0].isFrame }.map { chapters[$0] }
        for list in [chapters, story] where list.count == count && index <= count {
            if let hit = plausible(list[index - 1]) { return hit }
        }
        return nil
    }

    /// "Chapter 1 — Waking Up", "0001" and "Kapitel eins" as number and name.
    struct Label: Equatable {
        var number: Int?
        var name: [String]
        /// Spoken wrapping that no e-book has as a chapter.
        var isFrame: Bool

        init(_ title: String) {
            var words = BookMatcher.tokens(title)
            isFrame = !Set(words).isDisjoint(with: Self.frame)
            let named = words.first.map(Self.chapterWords.contains) ?? false
            if named { words.removeFirst() }
            // Without the word "chapter" only digits or a lone number count:
            // "Four Hours Later" is a name.
            if let first = words.first, let n = BookMatcher.number(first),
               named || Int(first) != nil || words.count == 1 {
                number = n
                words.removeFirst()
            }
            name = words
        }

        private static let chapterWords: Set<String> = ["chapter", "kapitel", "ch", "kap"]
        private static let frame: Set<String> = [
            "credits", "opening", "closing", "vorspann", "abspann", "impressum", "copyright",
        ]
    }
}
