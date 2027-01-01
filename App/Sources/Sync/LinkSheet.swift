import SwiftUI

/// Chooses the e-book that belongs to one audiobook: the likely ones first,
/// then the whole server library, filtered as you type.
struct LinkSheetView: View {
    let book: Book
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var sync: PositionSync
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var likely: [RemoteBook] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("E-book of this audiobook")
                .font(.system(size: Theme.tLG, weight: .semibold))
                .foregroundColor(Theme.ink)
            Text([book.title, book.author].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: Theme.tSM))
                .foregroundColor(Theme.ink2)
                .lineLimit(1)
                .padding(.top, Theme.s1)
            search.padding(.top, Theme.s4)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) { content }
                    .padding(.bottom, Theme.s5)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
        }
        .padding(.horizontal, Theme.inset)
        .padding(.top, Theme.s5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.raise)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(20)
        .preferredColorScheme(.dark)
        .task(id: sync.state.books) {
            let (title, author, remotes) = (book.title, book.author, sync.state.books)
            likely = await Task.detached {
                BookMatcher.rank(
                    title: title, author: author, among: remotes.map(BookMatcher.Candidate.init))
                    .filter { $0.score >= 0.4 }.prefix(3).map(\.book)
            }.value
        }
    }

    private var link: BookLink? { sync.state.links[book.id] }
    private var linkedID: Int? { link?.remoteID }

    @ViewBuilder
    private var content: some View {
        if query.isEmpty {
            if let link {
                section("Linked")
                if let remote = sync.state.books.first(where: { $0.id == link.remoteID }) {
                    row(remote, isLinked: true)
                } else {
                    note("\(link.title) is no longer on the server. Choose another one.")
                }
                Button("Remove link") { // gate-ok: text-labelled action
                    sync.unlink(book.id)
                }
                .font(.system(size: Theme.tSM, weight: .semibold))
                .foregroundColor(Theme.ink2)
                .buttonStyle(.plain)
                .frame(minHeight: 44)
            }
            let suggested = likely.filter { $0.id != linkedID }
            if !suggested.isEmpty {
                section("Likely")
                ForEach(suggested) { row($0, isLinked: false) }
            }
        }
        let rest = found
        if query.isEmpty, !rest.isEmpty { section("All e-books") }
        if sync.state.books.isEmpty {
            note("The server has no books yet. Open one on your e-reader and sync it.")
        } else if rest.isEmpty, !query.isEmpty {
            note("Nothing matches.")
        }
        ForEach(rest) { row($0, isLinked: $0.id == linkedID) }
    }

    private var found: [RemoteBook] {
        if !query.isEmpty { return sync.state.books.filter { BookMatcher.matches(query: query, book: $0) } }
        let above = Set(likely.map(\.id) + [linkedID].compactMap { $0 })
        return sync.state.books.filter { !above.contains($0.id) }
    }

    private func section(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.1 * 11)
            .foregroundColor(Theme.ink3)
            .padding(.top, Theme.s5)
            .padding(.bottom, Theme.s1)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: Theme.tSM))
            .foregroundColor(Theme.ink3)
            .padding(.top, Theme.s3)
    }

    private func row(_ remote: RemoteBook, isLinked: Bool) -> some View {
        Button {
            if !isLinked { sync.link(book.id, to: remote) }
            dismiss()
        } label: {
            HStack(spacing: 14) {
                CoverView.Fallback(
                    title: remote.title, author: remote.author, tone: Theme.coverTone(for: remote.title))
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(remote.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Theme.ink)
                    if !remote.author.isEmpty {
                        Text(remote.author)
                            .font(.system(size: Theme.tXS))
                            .foregroundColor(Theme.ink2)
                    }
                    Text(place(of: remote))
                        .font(.system(size: 11.5))
                        .foregroundColor(Theme.ink3)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if isLinked {
                    Image(systemName: "checkmark")
                        .font(.system(size: Theme.tSM, weight: .semibold))
                        .foregroundColor(Theme.accentInk)
                }
            }
            .padding(.vertical, Theme.s2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(remote.title) by \(remote.author), \(place(of: remote))")
        .accessibilityAddTraits(isLinked ? .isSelected : [])
    }

    private func place(of remote: RemoteBook) -> String {
        let other = sync.state.links.first { $0.value.remoteID == remote.id && $0.key != book.id }
        if let other, let title = model.store.books.first(where: { $0.id == other.key })?.title {
            return "linked to \(title)"
        }
        guard let position = remote.position else { return "not opened yet" }
        let read = SyncText.ago(Date(timeIntervalSince1970: Double(position.ts)), now: Date())
        return "\(SyncText.percent(position.fraction)) · \(read)"
    }

    private var search: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: Theme.tMD))
                .foregroundColor(Theme.ink3)
            TextField("Search your e-books", text: $query)
                .font(.system(size: 14))
                .foregroundColor(Theme.ink)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(Theme.ink3)
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.raise2))
    }
}
