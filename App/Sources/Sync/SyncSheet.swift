import SwiftUI

/// Settings of the reading sync: the server, the token, what happened last and
/// which book belongs to which. The same sheet shell as the import sheet.
struct SyncSheetView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var sync: PositionSync

    @State private var address = ""
    @State private var credential = ""
    @State private var working = false
    @State private var problem: ReadovaError?
    @State private var tested: String?
    @State private var linking: Book?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Reading sync")
                    .font(.system(size: Theme.tLG, weight: .semibold))
                    .foregroundColor(Theme.ink)
                if sync.isConnected { connected } else { intro }
                if needsForm { form.padding(.top, Theme.s5) }
                if sync.isConnected, !audiobooks.isEmpty { books.padding(.top, Theme.s6) }
            }
            .padding(.horizontal, Theme.inset)
            .padding(.vertical, Theme.s5)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.raise)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(20)
        .preferredColorScheme(.dark)
        .onAppear { address = sync.state.server?.absoluteString ?? "" }
        .sheet(item: $linking) { LinkSheetView(book: $0) }
    }

    // MARK: not connected

    private var intro: some View {
        Text("Listnr and your e-reader stay at the same place in a book. "
            + "That needs Readova, a server you run yourself.")
            .font(.system(size: Theme.tSM))
            .foregroundColor(Theme.ink2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, Theme.s2)
    }

    /// Also shown while connected when the server refuses the token: then only
    /// a new one helps, and the links stay.
    private var needsForm: Bool {
        !sync.isConnected || sync.status == .failed(.token) || sync.status == .failed(.kind)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            field("Server address") {
                TextField("readova.example.com", text: $address)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .accessibilityLabel("Server address")
            }
            field("Code") {
                // Not a SecureField: iOS would offer to save it as a password.
                TextField("K7QM-4XRD", text: $credential)
                    .accessibilityLabel("Code")
            }
            Text("Readova shows the code under Settings, Devices, Add. It works for 10 minutes. "
                + "A whole token works too.")
                .font(.system(size: Theme.tXS))
                .foregroundColor(Theme.ink3)
                .fixedSize(horizontal: false, vertical: true)
            if let problem { line(problem.message, color: Theme.ink) }
            FillButton(
                label: working ? "Connecting" : "Connect", fraction: nil, done: false,
                disabled: working || address.isEmpty || credential.isEmpty, action: connect)
                .accessibilityLabel("Connect")
                .padding(.top, Theme.s2)
        }
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
    }

    private func field(_ name: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.s1) {
            label(name)
            content()
                .font(.system(size: Theme.tMD))
                .foregroundColor(Theme.ink)
                .tint(Theme.accentInk)
                .padding(.horizontal, Theme.s3)
                .frame(height: 44)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.raise2))
        }
    }

    private func connect() {
        working = true
        problem = nil
        Task {
            problem = await sync.connect(address: address, credential: credential)
            working = false
            if problem == nil {
                credential = ""
                address = sync.state.server?.absoluteString ?? address
            }
        }
    }

    // MARK: connected

    private var connected: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(sync.state.server?.host ?? "")
                .font(.system(size: Theme.tMD))
                .foregroundColor(Theme.ink)
                .padding(.top, Theme.s4)
            line(statusText, color: hasFailed ? Theme.ink : Theme.ink3)
                .padding(.top, Theme.s1)
                .accessibilityIdentifier("sync-status")
            HStack(spacing: Theme.s5) {
                action("Sync now", color: Theme.accentInk) {
                    tested = nil
                    sync.sync()
                }
                action("Test connection", color: Theme.ink2) {
                    tested = "Testing"
                    Task { tested = await sync.test()?.message ?? "The connection works." }
                }
                Spacer(minLength: 0)
                action("Disconnect", color: Theme.ink3) {
                    tested = nil
                    problem = nil
                    sync.disconnect()
                }
            }
            .padding(.top, Theme.s2)
            if let tested { line(tested, color: Theme.ink2) }
        }
    }

    private var hasFailed: Bool {
        if case .failed = sync.status { return true }
        return false
    }

    private var statusText: String {
        let last = sync.state.lastSync.map { "Last sync \(SyncText.ago($0, now: Date()))." }
        switch sync.status {
        case .failed(let error): return [error.message, last].compactMap { $0 }.joined(separator: " ")
        case .syncing: return "Syncing."
        case .ready, .off: return last ?? "Not synced yet."
        }
    }

    // MARK: books

    private var audiobooks: [Book] {
        model.store.books.filter { $0.hasAudio && !$0.isMissing }
    }

    private var books: some View {
        VStack(alignment: .leading, spacing: 0) {
            label("Your audiobooks")
            ForEach(audiobooks) { book in
                Button { linking = book } label: { row(book) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(book.title), \(linkText(book))")
            }
        }
    }

    private func row(_ book: Book) -> some View {
        HStack(spacing: Theme.s3) {
            CoverView(book: book, cornerRadius: 6).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.ink)
                Text(linkText(book))
                    .font(.system(size: Theme.tXS))
                    .foregroundColor(sync.suggestions[book.id] == nil ? Theme.ink3 : Theme.accentInk)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: Theme.tXS))
                .foregroundColor(Theme.ink3)
        }
        .padding(.vertical, Theme.s2)
        .contentShape(Rectangle())
    }

    private func linkText(_ book: Book) -> String {
        if let link = sync.state.links[book.id] {
            if link.isGone { return "No longer on the server, choose again" }
            let unsent = sync.isUnsent(book.id) ? " · not sent yet" : ""
            return "\(link.byHand ? "Chosen by you" : "Matched"): \(link.title)\(unsent)"
        }
        if let suggestion = sync.suggestions[book.id] { return "Is it \(suggestion.title)?" }
        return "No e-book chosen"
    }

    // MARK: bits

    private func label(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.1 * 11)
            .foregroundColor(Theme.ink3)
            .accessibilityHidden(true)
    }

    private func line(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: Theme.tSM))
            .foregroundColor(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func action(_ name: String, color: Color, run: @escaping () -> Void) -> some View {
        Button(name, action: run) // gate-ok: text-labelled action
            .font(.system(size: Theme.tSM, weight: .semibold))
            .foregroundColor(color)
            .buttonStyle(.plain)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}
