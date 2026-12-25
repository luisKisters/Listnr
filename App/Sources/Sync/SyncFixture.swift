#if DEBUG
import Foundation

/// The UI suite's way in: nothing is stored on disk, and the token goes to a
/// keychain item of its own. `-readova <address> <token>` starts connected,
/// `-synctranscript` gives "Project Hail Mary" a transcript to search, and
/// `-publicdomain` swaps the sample library for books a demo server has.
enum SyncFixture {
    /// Invented text, one word every 0.4 s from second 2 on.
    static let story = """
        The lamp above the workbench flickered twice before it settled. Mara counted the \
        screws again and found one missing, as she had known she would. Outside, the harbour \
        cranes stood like tall birds that had forgotten how to fly. Her brother called from \
        the stairs that the soup was getting cold and that he would not warm it a third time. \
        She answered without turning around, because the little radio had finally begun to \
        hum. It was not music and it was not speech, only a slow pulse that came and went \
        with the tide. She wrote the numbers down on the back of an old ticket. Seven, then \
        four, then a long silence, then seven again. When she looked up the window had gone \
        completely dark and the cranes were no longer where they had been standing. The soup, \
        she decided, would have to wait until morning after all.
        """

    static let firstWord: TimeInterval = 2
    static let wordInterval: TimeInterval = 0.4

    static func words(_ text: String = story, from start: TimeInterval = firstWord) -> [TranscriptWord] {
        text.split(separator: " ").enumerated().map {
            TranscriptWord(text: String($0.element), start: start + Double($0.offset) * wordInterval)
        }
    }

    /// The opening of "Walden", and the opening of its chapter "Former
    /// Inhabitants", where the demo server's reader is.
    static let walden: [(start: TimeInterval, text: String)] = [
        (3, """
            When I wrote the following pages, or rather the bulk of them, I lived alone, in the \
            woods, a mile from any neighbor, in a house which I had built myself, on the shore of \
            Walden Pond, in Concord, Massachusetts, and earned my living by the labor of my hands only.
            """),
        (84, """
            I weathered some merry snow-storms, and spent some cheerful winter evenings by my \
            fireside, while the snow whirled wildly without, and even the hooting of the owl was hushed.
            """),
    ]

    @MainActor
    private static func write(_ words: [TranscriptWord], for title: String, in store: ListnrStore) {
        guard let book = store.books.first(where: { $0.title == title }) else { return }
        try? Transcript(bookID: book.id, words: words, language: "en", createdAt: Date()).save()
    }

    @MainActor
    static func sync(store: ListnrStore) -> PositionSync {
        let arguments = ProcessInfo.processInfo.arguments
        let keychain = TokenKeychain(service: "com.luisKisters.Listnr.readova.uitest")
        keychain.write(nil)
        if arguments.contains("-synctranscript") { write(words(), for: "Project Hail Mary", in: store) }
        write(walden.flatMap { words($0.text, from: $0.start) }, for: "Walden", in: store)
        let sync = PositionSync(store: store, file: nil, keychain: keychain, timeout: 4)
        if let i = arguments.firstIndex(of: "-readova"), i + 2 < arguments.count {
            Task { _ = await sync.connect(address: arguments[i + 1], credential: arguments[i + 2]) }
        }
        return sync
    }
}
#endif
