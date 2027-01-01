import XCTest
@testable import Listnr

/// Titles as audiobook files and e-book libraries really write them.
final class BookMatcherTests: XCTestCase {
    private enum Expected { case sure, unsure, none }

    private func remote(_ id: Int, _ title: String, _ authors: [String], isbn: String? = nil) -> RemoteBook {
        RemoteBook(id: id, title: title, authors: authors, isbn13: isbn, position: nil)
    }

    private func verdict(
        _ title: String, _ author: String, isbn: String? = nil, _ remotes: [RemoteBook]
    ) -> BookMatcher.Verdict {
        BookMatcher.verdict(
            title: title, author: author, isbn: isbn, among: remotes.map(BookMatcher.Candidate.init))
    }

    func testOneAudiobookAgainstOneEbook() {
        let table: [(String, String, String, [String], Expected)] = [
            // the same words, written differently
            ("Ready Player One", "Ernest Cline", "Ready Player One", ["Ernest Cline"], .sure),
            ("READY PLAYER ONE (Unabridged)", "Cline, Ernest", "Ready Player One", ["Ernest Cline"], .sure),
            ("Der Schwarm (Ungekürzt)", "Frank Schätzing", "Der Schwarm", ["Frank Schätzing"], .sure),
            ("Der Schwarm [Ungekürzte Lesung]", "Schaetzing, Frank", "Der Schwarm: Roman", ["Frank Schätzing"], .sure),
            ("Die unendliche Geschichte", "Michael Ende", "Die Unendliche Geschichte", ["Ende, Michael"], .sure),
            ("Fruehling in Suedtirol", "Jörg Müller", "Frühling in Südtirol", ["Joerg Mueller"], .sure),
            ("Harry Potter and the Philosopher's Stone", "J.K. Rowling",
             "Harry Potter and the Philosopher’s Stone", ["J. K. Rowling"], .sure),
            ("Der_Marsianer", "Andy Weir", "Der Marsianer", ["Andy Weir"], .sure),
            ("Harry Potter und der Gefangene von Askaban", "J.K. Rowling",
             "Harry Potter und der Gefangne von Askaban", ["J.K. Rowling"], .sure),
            // subtitles on one side only
            ("Never Split the Difference", "Chris Voss, Tahl Raz",
             "Never Split the Difference: Negotiating as if Your Life Depended on It", ["Chris Voss", "Tahl Raz"], .sure),
            ("Never Split the Difference - Negotiating As If Your Life Depended On It", "Voss, Chris; Raz, Tahl",
             "Never Split the Difference", ["Chris Voss"], .sure),
            ("Verbrechen", "Ferdinand von Schirach", "Verbrechen: Stories", ["Ferdinand von Schirach"], .sure),
            ("Verbrechen", "von Schirach, Ferdinand", "Verbrechen: Stories", ["Schirach, Ferdinand von"], .sure),
            ("The Dawn of Everything", "Graeber & Wengrow",
             "The Dawn of Everything: A New History of Humanity", ["David Graeber", "David Wengrow"], .sure),
            // series, written into the title in every place
            ("The Way of Kings: Book One of the Stormlight Archive", "Brandon Sanderson",
             "The Way of Kings (The Stormlight Archive, Book 1)", ["Brandon Sanderson"], .sure),
            ("Die Gefährten (Der Herr der Ringe, Band 1)", "J. R. R. Tolkien",
             "Der Herr der Ringe 1: Die Gefährten", ["John Ronald Reuel Tolkien"], .sure),
            ("Die Gefährten", "Tolkien, J.R.R.", "Der Herr der Ringe: Die Gefährten", ["J.R.R. Tolkien"], .sure),
            ("Die Tribute von Panem 1 - Tödliche Spiele", "Suzanne Collins",
             "Die Tribute von Panem: Tödliche Spiele", ["Suzanne Collins"], .sure),
            ("Dune II", "Frank Herbert", "Dune, Book 2", ["Frank Herbert"], .sure),
            // another volume is another book, however alike it looks
            ("Ready Player One", "Ernest Cline", "Ready Player Two", ["Ernest Cline"], .none),
            ("Der Herr der Ringe, Teil 1", "J.R.R. Tolkien", "Der Herr der Ringe, Teil 2", ["J.R.R. Tolkien"], .none),
            ("Der Herr der Ringe - Erster Teil", "J.R.R. Tolkien", "Der Herr der Ringe II", ["J.R.R. Tolkien"], .none),
            ("Die Känguru-Chroniken 2", "Marc-Uwe Kling", "Die Känguru-Chroniken", ["Marc-Uwe Kling"], .none),
            ("1Q84 Buch 1&2", "Haruki Murakami", "1Q84 (Buch 3)", ["Haruki Murakami"], .none),
            ("Der Herr der Ringe: Die zwei Türme", "J.R.R. Tolkien",
             "Der Herr der Ringe: Die Gefährten", ["J.R.R. Tolkien"], .none),
            ("Harry Potter and the Goblet of Fire", "J.K. Rowling",
             "Harry Potter and the Chamber of Secrets", ["J.K. Rowling"], .none),
            ("Verbrechen", "Ferdinand von Schirach", "Schuld: Stories", ["Ferdinand von Schirach"], .none),
            // one file of a split audiobook: ask
            ("Der Schwarm, Teil 1", "Frank Schätzing", "Der Schwarm", ["Frank Schätzing"], .unsure),
            // a series alone is no volume: ask, but not when the title comes first
            ("Der Herr der Ringe (Ungekürzt)", "J.R.R. Tolkien",
             "Der Herr der Ringe: Die zwei Türme (Band 2)", ["J.R.R. Tolkien"], .unsure),
            ("Mistborn", "Brandon Sanderson",
             "Mistborn: The Well of Ascension (Mistborn, 2)", ["Brandon Sanderson"], .unsure),
            ("Das Känguru-Manifest", "Marc-Uwe Kling",
             "Das Känguru-Manifest (Die Känguru-Werke 2)", ["Marc-Uwe Kling"], .sure),
            ("The Best Short Stories of 2021", "Ed Smith", "The Best Short Stories of 2022", ["Ed Smith"], .unsure),
            // numbers that are the title
            ("1984", "George Orwell", "1984", ["George Orwell"], .sure),
            ("Catch-22", "Joseph Heller", "Catch 22", ["Joseph Heller"], .sure),
            ("Fahrenheit 451", "Ray Bradbury", "Fahrenheit 451: A Novel", ["Ray Bradbury"], .sure),
            ("No One Is Talking About This", "Patricia Lockwood",
             "No One Is Talking About This", ["Patricia Lockwood"], .sure),
            ("The Book Thief", "Markus Zusak", "The Book Thief", ["Markus Zusak"], .sure),
            // no author, a wrong author, the author inside the title
            ("Piranesi", "", "Piranesi", ["Susanna Clarke"], .unsure),
            ("Piranesi", "Chiwetel Ejiofor", "Piranesi", ["Susanna Clarke"], .unsure),
            ("Andy Weir - Project Hail Mary", "", "Project Hail Mary", ["Andy Weir"], .sure),
            ("Dune", "Brian Herbert", "Dune", ["Frank Herbert"], .unsure),
            // a translation has another title: only a person can know
            ("Der Marsianer", "Andy Weir", "The Martian", ["Andy Weir"], .none),
            // nothing in common
            ("Piranesi", "Susanna Clarke", "Project Hail Mary", ["Andy Weir"], .none),
            ("", "", "Piranesi", ["Susanna Clarke"], .none),
            ("(Unabridged)", "", "", [], .none),
        ]
        for (title, author, other, authors, expected) in table {
            let result: Expected
            switch verdict(title, author, [remote(7, other, authors)]) {
            case .sure: result = .sure
            case .unsure: result = .unsure
            case .none: result = .none
            }
            XCTAssertEqual(result, expected, "\(title) / \(author) against \(other) / \(authors)")
        }
    }

    func testTheRightBookWinsAmongItsSiblings() {
        let rings = [
            remote(1, "Der Herr der Ringe: Die Gefährten", ["J.R.R. Tolkien"]),
            remote(2, "Der Herr der Ringe: Die zwei Türme", ["J.R.R. Tolkien"]),
            remote(3, "Der Herr der Ringe: Die Rückkehr des Königs", ["J.R.R. Tolkien"]),
        ]
        XCTAssertEqual(verdict("Die zwei Türme (Ungekürzt)", "J.R.R. Tolkien", rings), .sure(2))
        XCTAssertEqual(verdict("Der Herr der Ringe 3 - Die Rückkehr des Königs", "Tolkien", rings), .sure(3))
        // The series name alone fits all three: a question, never a guess.
        guard case .unsure = verdict("Der Herr der Ringe", "J.R.R. Tolkien", rings) else {
            return XCTFail("the series name must not link by itself")
        }

        let kangaroo = [
            remote(4, "Die Känguru-Chroniken", ["Marc-Uwe Kling"]),
            remote(5, "Das Känguru-Manifest (Die Känguru-Werke 2)", ["Marc-Uwe Kling"]),
            remote(6, "Die Känguru-Offenbarung (Die Känguru-Werke 3)", ["Marc-Uwe Kling"]),
        ]
        XCTAssertEqual(verdict("Das Känguru-Manifest", "Marc-Uwe Kling", kangaroo), .sure(5))
        XCTAssertEqual(verdict("Die Känguru-Chroniken", "Marc-Uwe Kling", kangaroo), .sure(4))
    }

    func testTwoEqualEditionsAreAQuestion() {
        let twice = [remote(1, "Piranesi", ["Susanna Clarke"]), remote(2, "Piranesi", ["Susanna Clarke"])]
        guard case .unsure = verdict("Piranesi", "Susanna Clarke", twice) else {
            return XCTFail("two equal books must be offered, not linked")
        }
    }

    func testATranslationStandsFirstInThePicker() {
        let books = [remote(1, "Piranesi", ["Susanna Clarke"]), remote(2, "The Swarm", ["Frank Schätzing"])]
        let ranked = BookMatcher.rank(
            title: "Der Schwarm", author: "Schätzing, Frank", among: books.map(BookMatcher.Candidate.init))
        XCTAssertEqual(ranked.first?.book.id, 2)
        XCTAssertGreaterThanOrEqual(ranked[0].score, 0.4)
        XCTAssertLessThan(ranked[0].score, BookMatcher.unsureScore, "and it is never asked about")
    }

    func testISBNBeatsTheTitle() {
        let books = [
            remote(1, "The Martian", ["Andy Weir"], isbn: "9780553418026"),
            remote(2, "Der Marsianer", ["Andy Weir"], isbn: nil),
        ]
        XCTAssertEqual(verdict("Der Marsianer", "Andy Weir", isbn: "978-0-553-41802-6", books), .sure(1))
        XCTAssertEqual(verdict("Der Marsianer", "Andy Weir", isbn: "9780553418027", books), .sure(2),
                       "a wrong check digit is no ISBN")
    }

    func testASharedISBNDoesNotJoinTwoVolumes() {
        let isbn = "9780553418026"
        let second = remote(2, "Der Herr der Ringe, Teil 2", ["J. R. R. Tolkien"], isbn: isbn)
        XCTAssertEqual(verdict("Der Herr der Ringe, Teil 1", "J. R. R. Tolkien", isbn: isbn, [second]), .none)
        XCTAssertEqual(verdict("Der Herr der Ringe, Teil 2", "J. R. R. Tolkien", isbn: isbn, [second]), .sure(2))
    }

    func testISBNForms() {
        XCTAssertEqual(BookMatcher.isbn13("978-0-307-88745-0"), "9780307887450")
        XCTAssertEqual(BookMatcher.isbn13("0-306-40615-2"), "9780306406157")
        XCTAssertEqual(BookMatcher.isbn13("080442957X"), "9780804429573")
        XCTAssertNil(BookMatcher.isbn13("9780307887451"))
        XCTAssertNil(BookMatcher.isbn13("B00ASIN123"))
        XCTAssertEqual(LibraryIndexer.isbn(inPath: "Cline/Ready Player One 9780307887450.m4b"), "9780307887450")
        XCTAssertNil(LibraryIndexer.isbn(inPath: "Cline/Ready Player One 2011.m4b"))
    }

    func testPeople() {
        XCTAssertEqual(BookMatcher.people("Voss, Chris; Raz, Tahl").count, 2)
        XCTAssertEqual(BookMatcher.people("Chris Voss, Tahl Raz").count, 2)
        XCTAssertEqual(BookMatcher.people("Voss, Chris").count, 1)
        XCTAssertTrue(BookMatcher.samePerson(["j", "r", "r", "tolkien"], ["john", "ronald", "reuel", "tolkien"]))
        XCTAssertFalse(BookMatcher.samePerson(["brian", "herbert"], ["frank", "herbert"]))
        XCTAssertFalse(BookMatcher.samePerson(["a"], ["andy", "weir"]), "an initial alone is nobody")
    }

    func testSearchForgivesTyposAndAccents() {
        let book = remote(1, "Der Schwarm", ["Frank Schätzing"])
        for query in ["", "schw", "schatz schwarm", "Schaetzing", "schwrm", "frank sch"] {
            XCTAssertTrue(BookMatcher.matches(query: query, book: book), query)
        }
        XCTAssertFalse(BookMatcher.matches(query: "schwarm weir", book: book))
    }

    /// 60 audiobooks against 800 e-books must not be felt.
    func testALargeLibraryIsMatchedQuickly() {
        let remotes = (0..<800).map { remote($0, "Der Fall Nummer\($0) im Winter: Ein Krimi", ["Autor Person\($0)"]) }
        let start = Date()
        let candidates = remotes.map(BookMatcher.Candidate.init)
        for i in 0..<60 {
            _ = BookMatcher.verdict(title: "Der Fall Nummer\(i) im Winter", author: "Person\(i), Autor", among: candidates)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
    }
}
