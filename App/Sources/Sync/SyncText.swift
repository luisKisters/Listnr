import Foundation

/// The words of the sync, in one place and testable.
enum SyncText {
    /// "Your Kindle", or the name of any other device.
    static func device(_ position: RemotePosition) -> String {
        position.source == "kindle" ? "Your Kindle" : position.device ?? "Another device"
    }

    static func headline(_ offer: BookLink.Offer, target: AudioTarget, from now: TimeInterval) -> String {
        let device = device(offer.position)
        if offer.position.fraction >= 0.995 { return "\(device) finished this book" }
        if offer.position.fraction <= 0.001 { return "\(device) is at the start" }
        return "\(device) is further \(target.time >= now ? "on" : "back")"
    }

    /// "Chapter 5 · 0:00:52 · 12 min ago"
    static func place(_ offer: BookLink.Offer, target: AudioTarget, in book: Book, now: Date) -> String {
        let chapter = ChapterMath.index(at: target.time, in: book.chapters).map { book.chapters[$0].title }
        let read = ago(Date(timeIntervalSince1970: Double(offer.position.ts)), now: now)
        return [chapter, Fmt.hms(target.time), read].compactMap { $0 }.joined(separator: " · ")
    }

    static func way(_ target: AudioTarget) -> String {
        switch target.way {
        case .text: return "Found by the words on the page."
        case .chapter: return "Found by the chapter, so not to the word."
        case .fraction: return "Found by the percentage, so only roughly."
        }
    }

    /// The number comes from a server, so it is never trusted to be 0 to 1.
    static func percent(_ fraction: Double) -> String {
        "\(Int((min(max(fraction, 0), 1) * 100).rounded())) %"
    }

    static func ago(_ date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        switch minutes {
        case ..<1: return "just now"
        case ..<60: return "\(minutes) min ago"
        case ..<1440: return "\(minutes / 60) h ago"
        case ..<2880: return "yesterday"
        default: return "\(minutes / 1440) days ago"
        }
    }
}
