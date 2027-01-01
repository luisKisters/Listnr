import Foundation
import RegexBuilder

/// Finds the e-book that belongs to an audiobook. Titles in the wild carry
/// subtitles, series, "(Unabridged)", umlauts in three spellings and authors
/// as "Last, First" — and "Part 1" must never become "Part 2".
enum BookMatcher {
    enum Verdict: Equatable {
        /// Link it without asking.
        case sure(Int)
        /// Ask the user about this one.
        case unsure(Int)
        case none
    }

    /// A book of the server, taken apart once for many comparisons.
    struct Candidate: Sendable {
        let book: RemoteBook
        let title: Title
        let writers: [[String]]

        init(_ book: RemoteBook) {
            self.book = book
            title = Title(book.title)
            writers = (book.authors ?? []).flatMap(BookMatcher.people)
        }
    }

    static let sureScore = 0.9
    static let unsureScore = 0.6

    static func verdict(
        title: String, author: String, isbn: String? = nil, among remotes: [Candidate]
    ) -> Verdict {
        if let isbn = isbn.flatMap(isbn13) {
            // A folder name can carry the ISBN of a whole series: part 1 still
            // never becomes part 2.
            let volumes = Title(title).volumes
            let same = remotes.filter {
                $0.book.isbn13.flatMap(isbn13) == isbn
                    && (volumes.isEmpty || $0.title.volumes.isEmpty || !volumes.isDisjoint(with: $0.title.volumes))
            }
            if same.count == 1 { return .sure(same[0].book.id) }
        }
        let ranked = rank(title: title, author: author, among: remotes)
        guard let best = ranked.first, best.score >= unsureScore else { return .none }
        // Two books that both fit are a question, unless one fits to the letter.
        let rival = ranked.dropFirst().first?.score ?? 0
        if best.score >= sureScore, rival < sureScore || (best.score == 1 && rival < 1) {
            return .sure(best.book.id)
        }
        return .unsure(best.book.id)
    }

    /// Best first; the picker lists its suggestions in this order.
    static func rank(
        title: String, author: String, among remotes: [Candidate]
    ) -> [(book: RemoteBook, score: Double)] {
        let (mine, writers) = (Title(title), people(author))
        return remotes.map { ($0.book, score(mine, by: writers, against: $0)) }
            .sorted { $0.1 > $1.1 }
    }

    private static func score(_ title: Title, by author: [[String]], against remote: Candidate) -> Double {
        var mine = title
        var writers = author
        let theirWriters = remote.writers
        // "Andy Weir - Project Hail Mary": the author sits in the title.
        if mine.parts.count > 1,
           let i = mine.parts.firstIndex(where: { part in
               part.words.count > 1 && theirWriters.contains(part.allWords.sorted())
           }) {
            if writers.isEmpty { writers = [mine.parts[i].allWords.sorted()] }
            mine.parts.remove(at: i)
        }
        let score = similarity(mine, remote.title)
        if writers.isEmpty || theirWriters.isEmpty { return min(score, 0.8) }
        let sameWriter = writers.contains { a in theirWriters.contains { samePerson(a, $0) } }
        // Audiobook files often name the narrator as the artist, so the same
        // title by somebody else is a question and not a no.
        // By the same author, any title may be the translation: too little to
        // ask about, enough to stand first when the user chooses.
        return sameWriter ? max(score, 0.4) : (score >= 0.95 ? 0.65 : 0)
    }

    /// The picker's search: every typed word has to start a word of the title
    /// or the author, one typo in a longer word is forgiven.
    static func matches(query: String, book: RemoteBook) -> Bool {
        let words = tokens(book.title + " " + book.author)
        return tokens(query).allSatisfy { typed in
            words.contains { $0.hasPrefix(typed) || sameWord($0, typed) }
        }
    }

    // MARK: titles

    /// A title cut at its colons, dashes and brackets. Every part keeps the
    /// volume number that was written next to it.
    struct Title: Equatable, Sendable {
        struct Part: Equatable, Sendable {
            /// Without articles and filler, unless nothing else is left.
            var words: [String]
            var allWords: [String]
            var volumes: Set<Int>
            /// Stood in brackets, like a series behind the title.
            var isAside = false
        }

        var parts: [Part] = []

        init(_ raw: String) {
            var text = fold(raw)
            var pieces: [String] = []
            for match in text.matches(of: /[(\[{]([^)\]}]*)[)\]}]/) { pieces.append(String(match.1)) }
            text.replace(/[(\[{][^)\]}]*[)\]}]/, with: " ")
            let open = text.split(separator: /\s*[:|;]\s*|\s+-+\s+/).map(String.init)
            pieces.insert(contentsOf: open, at: 0)

            for (i, piece) in pieces.enumerated() {
                let (rest, volumes) = Self.takeVolumes(from: piece)
                let all = tokens(rest).filter { !noise.contains($0) }
                let words = all.filter { !filler.contains($0) }
                if words.isEmpty, all.isEmpty || !parts.isEmpty {
                    // "Teil 2" alone belongs to what stands before it.
                    if !volumes.isEmpty {
                        if parts.isEmpty {
                            parts.append(Part(words: [], allWords: [], volumes: volumes))
                        } else {
                            parts[parts.count - 1].volumes.formUnion(volumes)
                        }
                    }
                    continue
                }
                if parts.count == 1, parts[0].words.isEmpty {
                    parts = [Part(words: words, allWords: all, volumes: volumes.union(parts[0].volumes))]
                } else {
                    parts.append(Part(
                        words: words.isEmpty ? all : words, allWords: all, volumes: volumes,
                        isAside: i >= open.count))
                }
            }
            // "A Novel", "Thriller" and friends only count when they are the title.
            let named = parts.filter { !$0.words.allSatisfy(genre.contains) || !$0.volumes.isEmpty }
            if !named.isEmpty { parts = named }
        }

        var volumes: Set<Int> { parts.reduce(into: []) { $0.formUnion($1.volumes) } }

        /// "Dune: Dune Messiah (Band 2)" starts with a series, so "Dune" alone
        /// may be another volume. "Dune Messiah (Dune 2)" starts with its title.
        var startsWithSeries: Bool {
            parts.dropFirst().contains { !$0.volumes.isEmpty && (!$0.isAside || $0.words == parts[0].words) }
        }

        private static func takeVolumes(from piece: String) -> (String, Set<Int>) {
            var text = piece
            var found = Set<Int>()
            // "Part 1 of 2", but not "The Best Stories of 2021".
            text.replace(/\b(?:of|von)\s+\d{1,2}\b/, with: " ")
            let list = /(?:[0-9]{1,3}|[a-z]+)(?:\s*(?:&|\+|-|,|und|and|bis|to)\s*(?:[0-9]{1,3}))*/
            let word = /\b(?:teil|band|bd|buch|book|part|pt|vol|volume|folge|episode|nr|no|number)\b\.?\s*/
            while let match = text.firstMatch(of: Regex { word; Capture { list } }) {
                // "No One Is Talking About This" is not number one.
                let isTitle = match.0.hasPrefix("n") && match.1.first?.isNumber != true
                let numbers = isTitle ? [] : match.1.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                    .compactMap { number(String($0)) }
                guard let first = numbers.first else {
                    // "The Book Thief": the word is part of the title. Hide it
                    // from this search and put it back afterwards.
                    let start = match.range.lowerBound
                    text.replaceSubrange(start...start, with: text[start].uppercased())
                    continue
                }
                if match.1.contains("-") || match.1.contains("bis"), let last = numbers.last, last > first {
                    found.formUnion(first...last)
                } else {
                    found.formUnion(numbers)
                }
                text.replaceSubrange(match.range, with: " ")
            }
            text = text.lowercased()
            if let match = text.firstMatch(of: /#\s*([0-9]{1,3})/), let n = Int(match.1) {
                found.insert(n)
                text.replaceSubrange(match.range, with: " ")
            }
            if let match = text.firstMatch(of: /\b([a-z]+)\s+(?:teil|band|buch|book|part|volume)\b/),
               let n = ordinals[String(match.1)] {
                found.insert(n)
                text.replaceSubrange(match.range, with: " ")
            }
            // "Ready Player Two", "Dune 2", "Dune II" — but not "1984".
            var words = tokens(text)
            if found.isEmpty, let last = words.last, let n = number(last),
               n <= 30, !["i", "v", "x"].contains(last),
               words.dropLast().contains(where: { !filler.contains($0) && !noise.contains($0) }) {
                found.insert(n)
                words.removeLast()
                text = words.joined(separator: " ")
            }
            return (text, found)
        }
    }

    /// 1 only when both titles say the same to the letter.
    static func similarity(_ a: Title, _ b: Title) -> Double {
        let (va, vb) = (a.volumes, b.volumes)
        if !va.isEmpty, !vb.isEmpty, va.isDisjoint(with: vb) { return 0 }
        if a.parts.map(\.words) == b.parts.map(\.words), va == vb { return a.parts.isEmpty ? 0 : 1 }

        var best = 0.0
        for (i, pa) in a.parts.enumerated() {
            for (j, pb) in b.parts.enumerated() {
                // A short second part ("Stories") proves nothing.
                if i + j > 0, pa.words.joined().count < 5 { continue }
                var score = similarity(pa.words, pb.words) * 0.97
                let restA = a.parts.indices.filter { $0 != i }.map { a.parts[$0].words }
                let restB = b.parts.indices.filter { $0 != j }.map { b.parts[$0].words }
                // One series, two different books: never even a suggestion.
                if !restA.isEmpty, !restB.isEmpty,
                   !restA.contains(where: { x in restB.contains { similarity(x, $0) >= 0.8 } }) {
                    score = min(score, 0.45)
                }
                // "Dune 2" against a plain "Dune" is another book, "Dune 1" a question.
                let lone = vb.isEmpty ? pa.volumes : va.isEmpty ? pb.volumes : []
                if !lone.isEmpty { score = lone == [1] ? min(score, 0.7) : 0 }
                if !va.isEmpty, !vb.isEmpty, va != vb { score = min(score, 0.7) }
                if va.isEmpty, j == 0, b.startsWithSeries { score = min(score, 0.7) }
                if vb.isEmpty, i == 0, a.startsWithSeries { score = min(score, 0.7) }
                best = max(best, score)
            }
        }
        return best
    }

    private static func similarity(_ a: [String], _ b: [String]) -> Double {
        if a == b || a.joined() == b.joined() { return 1 }
        var left = b
        var sum = 0.0
        for word in a {
            if let i = left.firstIndex(of: word) {
                left.remove(at: i)
                sum += 1
            } else if let i = left.firstIndex(where: { sameWord($0, word) }) {
                left.remove(at: i)
                sum += 0.85
            }
        }
        return a.isEmpty || b.isEmpty ? 0 : 2 * sum / Double(a.count + b.count)
    }

    // MARK: people

    /// "Voss, Chris; Raz, Tahl", "Chris Voss & Tahl Raz" and "Chris Voss, Tahl
    /// Raz" all give two people; the order of the names inside one is ignored.
    static func people(_ raw: String) -> [[String]] {
        fold(raw).split(separator: /\s*[;&\/]\s*|\s+(?:und|and|with|mit)\s+/).flatMap { chunk in
            let parts = chunk.split(separator: ",").map { tokens(String($0)) }.filter { !$0.isEmpty }
            let isOneName = parts.map { $0.count == 1 || $0.allSatisfy { $0.count == 1 } }
            if parts.count == 2, isOneName.contains(true) { return [parts[0] + parts[1]] }
            if parts.count.isMultiple(of: 2), isOneName.allSatisfy({ $0 }) {
                return stride(from: 0, to: parts.count, by: 2).map { parts[$0] + parts[$0 + 1] }
            }
            return parts
        }
        .map { $0.filter { !["dr", "prof", "sir"].contains($0) }.sorted() }
        .filter { !$0.isEmpty }
    }

    /// Every name of the shorter form has to fit one of the longer: whole, or
    /// as an initial. At least one whole name has to agree.
    static func samePerson(_ a: [String], _ b: [String]) -> Bool {
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        var left = long
        var whole = false
        for name in short.sorted(by: { $0.count > $1.count }) {
            if let i = left.firstIndex(where: { $0 == name || sameWord($0, name) }) {
                left.remove(at: i)
                if name.count > 1 { whole = true }
            } else if let i = left.firstIndex(where: {
                ($0.count == 1 || name.count == 1) && $0.first == name.first
            }) {
                left.remove(at: i)
            } else {
                return false
            }
        }
        return whole
    }

    // MARK: words

    /// Lower case, no accents, and ä = ae = a, so "Schätzing", "Schaetzing"
    /// and "Schatzing" are one name.
    static func fold(_ raw: String) -> String {
        var text = raw.lowercased()
            .replacingOccurrences(of: "ß", with: "ss")
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en"))
        for (from, to) in [("ae", "a"), ("oe", "o"), ("ue", "u"), ("æ", "a"), ("ø", "o"), ("_", " "),
                           ("–", "-"), ("—", "-"), ("’", ""), ("'", ""), ("`", "")] {
            text = text.replacingOccurrences(of: from, with: to)
        }
        return text
    }

    static func tokens(_ raw: String) -> [String] {
        fold(raw).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The same word but for one typo, two in a long one. Numbers never.
    private static func sameWord(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let shorter = min(a.count, b.count)
        guard shorter >= 5, abs(a.count - b.count) <= 2,
              !(a + b).contains(where: \.isNumber) else { return false }
        return distance(Array(a), Array(b)) <= (shorter >= 9 ? 2 : 1)
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let next = min(row[j] + 1, row[j - 1] + 1, diagonal + (a[i - 1] == b[j - 1] ? 0 : 1))
                diagonal = row[j]
                row[j] = next
            }
        }
        return row[b.count]
    }

    /// 7, "seven", "sieben" or "VII".
    static func number(_ word: String) -> Int? {
        if let n = Int(word) { return n }
        if let n = numberWords[word] { return n }
        return romans[word]
    }

    private static let numberWords: [String: Int] = {
        let en = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                  "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
                  "eighteen", "nineteen", "twenty"]
        let de = ["eins", "zwei", "drei", "vier", "funf", "sechs", "sieben", "acht", "neun", "zehn",
                  "elf", "zwolf", "dreizehn", "vierzehn", "funfzehn", "sechzehn", "siebzehn",
                  "achtzehn", "neunzehn", "zwanzig"]
        var out: [String: Int] = [:]
        for list in [en, de] { for (i, word) in list.enumerated() { out[word] = i + 1 } }
        return out
    }()

    private static let romans: [String: Int] = {
        let ones = ["", "i", "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix"]
        var out: [String: Int] = [:]
        for ten in 0..<4 {
            for one in 0..<10 where ten + one > 0 {
                out[String(repeating: "x", count: ten) + ones[one]] = ten * 10 + one
            }
        }
        return out
    }()

    private static let ordinals: [String: Int] = {
        let lists = [["first", "second", "third", "fourth", "fifth", "sixth"],
                     ["erster", "zweiter", "dritter", "vierter", "funfter", "sechster"],
                     ["erstes", "zweites", "drittes", "viertes", "funftes", "sechstes"],
                     ["erste", "zweite", "dritte", "vierte", "funfte", "sechste"]]
        var out: [String: Int] = [:]
        for list in lists { for (i, word) in list.enumerated() { out[word] = i + 1 } }
        return out
    }()

    private static let filler: Set<String> = [
        "der", "die", "das", "den", "dem", "des", "ein", "eine", "the", "a", "an", "of", "von",
    ]
    private static let noise: Set<String> = [
        "unabridged", "abridged", "ungekurzt", "ungekurzte", "gekurzt", "gekurzte", "horbuch",
        "audiobook", "lesung", "ausgabe", "edition", "ebook", "epub", "m4b",
    ]
    private static let genre: Set<String> = [
        "novel", "roman", "thriller", "krimi", "kriminalroman", "stories", "erzahlungen", "memoir",
    ]

    // MARK: ISBN

    /// Any ISBN in digits as an ISBN-13, nil when the check digit is wrong.
    static func isbn13(_ raw: String) -> String? {
        let digits = raw.uppercased().filter { $0.isNumber || $0 == "X" }
        let values = digits.map { $0 == "X" ? 10 : $0.wholeNumberValue ?? 0 }
        if values.count == 13, digits.hasPrefix("978") || digits.hasPrefix("979") {
            let sum = values.enumerated().reduce(0) { $0 + $1.element * ($1.offset.isMultiple(of: 2) ? 1 : 3) }
            return sum.isMultiple(of: 10) ? digits : nil
        }
        guard values.count == 10 else { return nil }
        let sum = values.enumerated().reduce(0) { $0 + $1.element * (10 - $1.offset) }
        guard sum.isMultiple(of: 11) else { return nil }
        let stem = "978" + digits.dropLast()
        let check = stem.enumerated().reduce(0) {
            $0 + ($1.element.wholeNumberValue ?? 0) * ($1.offset.isMultiple(of: 2) ? 1 : 3)
        }
        return stem + String((10 - check % 10) % 10)
    }
}
