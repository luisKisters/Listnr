import SwiftUI

/// One question at the foot of the cover: go to the reader's place, undo that,
/// or confirm a likely e-book. It lies over the artwork like the chapter wheel
/// does, so nothing else on the player moves.
struct SyncCard: View {
    let book: Book
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var sync: PositionSync

    var body: some View {
        if let (offer, target) = sync.offer(for: book.id) {
            card(
                SyncText.headline(offer, target: target, from: model.engine.position),
                [SyncText.place(offer, target: target, in: book, now: Date()),
                 offer.bothMoved
                    ? "You listened here since. \(SyncText.way(target))" : SyncText.way(target)],
                no: ("Stay here", model.stayHere), yes: ("Jump there", model.jumpToOffer))
        } else if let back = sync.state.back[book.id], sync.isConnected {
            card(
                "Jumped to \(Fmt.hms(back.to))", ["You were at \(Fmt.hms(back.from))."],
                no: ("Done", { sync.forgetBack(book.id) }), yes: ("Back", model.goBack))
        } else if let suggestion = sync.suggestions[book.id] {
            card(
                "Is this your e-book?",
                [[suggestion.title, suggestion.author].filter { !$0.isEmpty }.joined(separator: " · ")],
                no: ("No", { sync.unlink(book.id) }), yes: ("Yes", { sync.link(book.id, to: suggestion) }))
        }
    }

    private typealias Choice = (name: String, run: () -> Void)

    private func card(_ title: String, _ lines: [String], no: Choice, yes: Choice) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: Theme.tMD, weight: .semibold))
                .foregroundColor(Theme.ink)
            ForEach(lines, id: \.self) { line in
                Text(line)
                    .font(.system(size: Theme.tSM))
                    .foregroundColor(line == lines[0] ? Theme.ink2 : Theme.ink3)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Theme.s1)
            }
            HStack {
                choice(no, color: Theme.ink2)
                Spacer()
                choice(yes, color: Theme.accentInk)
            }
        }
        .padding(.horizontal, Theme.s4)
        .padding(.top, Theme.s4)
        .padding(.bottom, Theme.s1)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.raise2.opacity(0.96)))
        .padding(Theme.s2)
    }

    private func choice(_ choice: Choice, color: Color) -> some View {
        Button { withAnimation(.easeInOut(duration: 0.22)) { choice.run() } } label: {
            Text(choice.name)
                .font(.system(size: Theme.tMD, weight: .semibold))
                .foregroundColor(color)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(choice.name)
    }
}
