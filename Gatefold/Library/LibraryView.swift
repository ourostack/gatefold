import GatefoldCore
import OuroHX
import SwiftUI
import UniformTypeIdentifiers


/// The shelf: Reading Now across the top, then everything.
struct LibraryView: View, Equatable {
    @Environment(AppModel.self) private var app
    let namespace: Namespace.ID
    var onOpen: (LibraryBook) -> Void

    /// The same shelf whatever `onOpen` closure the root built it with this time (`.equatable()` there): a new closure
    /// never compares equal to the last, so each run of the root's body built the whole shelf again. With its room
    /// already held, a turn of the iPad under a reopened book still built it 2 to 4 times (run 47607356704). Its own
    /// state, environment and observed models still update it.
    nonisolated static func == (lhs: LibraryView, rhs: LibraryView) -> Bool { lhs.namespace == rhs.namespace }

    @State private var importing = false
    @State private var importedCount = 0
    @State private var appleBooksGuide = false
    @State private var browsingCatalogs = false
    /// A book got from a catalog, to open once the catalogs have closed.
    @State private var readAfterCatalogs: LibraryBook?
    /// The last arrival the shelf has spoken of, so one is never announced twice.
    @State private var announced: UUID?
    /// The picker is choosing a folder to watch, not books.
    @State private var pickingFolder = false
    /// A drop of books hovering over the shelf.
    @State private var dropTargeted = false
    /// What just came aboard, said under the title; `noteShown` folds it in and away.
    @State private var note: ArrivalWords?
    @State private var noteShown = false
    @State private var noteClosing: Task<Void, Never>?
    /// A note that came while a book was open: shown, but its clock and the scroll up wait for the shelf.
    @State private var noteWaitsForShelf = false
    /// Bumped to scroll the shelf back to its top, where a note shows.
    @State private var scrollToTop = 0
    /// The classics are being copied onto the shelf (a second or so for seven books).
    @State private var addingSamples = false
    @State private var confirmSignOut = false
    @State private var reconnecting = false
    /// How far the header moves down so the cover screen's camera and status column never sit on it.
    @State private var headerDrop: CGFloat = 0
    @State private var width: CGFloat = 0
    /// The shelf's room, as `ShelfRoom` last measured it.
    @State private var room = ShelfRoom()
    /// The system keeps a column at the trailing edge (the folded Duo's camera and status column).
    @State private var trailingReserved = false
    /// The shelf dropping in: how many covers have landed so far (nil once it's over). A shelf the
    /// Cloud brings drops in a cover at a time (and the first one after sign-in says hello); a shelf
    /// saved from last time is simply there at launch, no waiting.
    @State private var arrived: Int?
    @State private var greeting: String?
    @State private var arrivalTaps = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let arrivalCap = 12
    @MainActor private static var hasDropped = false
    /// Whether the shelf saved from last time was empty at launch: the app's library says (`LibraryStore.loadedEmpty`).
    @MainActor static var startedEmptyRead: () -> Bool = { true }
    @MainActor static var startedEmpty: Bool { startedEmptyRead() }

    /// The header's measurements, `[drop, width, trailing inset, occlusions]` (`HeldUnderCover`).
    private func headerValues(_ outer: GeometryProxy) -> [CGFloat]? {
        guard outer.size.width > 0 else { return nil }
        let occlusions = FoldReader.occlusions(in: outer)
        return [ChromeClearance.headerDrop(occlusions: occlusions, band: 60, width: outer.size.width),
                outer.size.width, outer.safeAreaInsets.trailing, CGFloat(occlusions.count)]
    }

    private func applyHeader(_ values: [CGFloat]) {
        // Measurements arrive after the first layout (the camera band later still): apply them
        // without animation, and until the system has reported its regions, start from the band
        // this screen width had last time. (Versioned: build 13 measured some bands too low.)
        let key = "GatefoldHeaderDrop2-\(Int(values[1]))"
        var drop = values[0]
        if values[3] > 0 { UserDefaults.standard.set(Double(drop), forKey: key) }
        else { drop = CGFloat(UserDefaults.standard.double(forKey: key)) }
        #if DEBUG
        readerLog.notice("shelf header: drop \(drop, privacy: .public) from \(Int(values[3]), privacy: .public) occlusions")
        #endif
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) {
            headerDrop = drop
            width = values[1]
            trailingReserved = values[2] > 0
        }
    }

    private var metrics: ShelfMetrics { ShelfMetrics.forWidth(width == 0 ? 400 : width) }

    init(namespace: Namespace.ID, onOpen: @escaping (LibraryBook) -> Void) {
        self.namespace = namespace
        self.onOpen = onOpen
        // Covers drop in only when they arrive after the shelf is up; a saved shelf shows at once.
        _arrived = State(initialValue: LibraryView.hasDropped || !LibraryView.startedEmpty ? nil : 0)
        if !LibraryView.hasDropped, !LibraryView.startedEmpty { LibraryView.hasDropped = true }
    }

    var body: some View {
        let library = app.library
        // No NavigationStack: the shelf pushes nothing (Catalogs and sign-in bring their own), and a stack's hidden
        // bar stayed laid out under the reader, where a slide UIKit gave it held XCTest's count open (ShelfStackTests).
        // The title and buttons live in the page, so nothing floats over the covers in any posture.
        // The screen's safe area, measured outside the scroll view: its size is the safe size and its
        // insets the system's own, however the hardware reports them. The reader measures and holds nothing else:
        // turning the window re-ran everything inside it though its size and insets were the same (probe run
        // 47599530094), so the shelf takes them from `room`, which changes only when they do.
        ZStack {
        GeometryReader { outer in
            Color.clear
                .onChange(of: ShelfRoom(outer), initial: true) { _, now in room = now }
                // The header's band: the camera at the cover screen's top corner, in the safe area's own space, where
                // the header row runs from 0 to the safe width. A status column beside the safe area isn't in the row
                // and doesn't move it. Here, not on the shelf, so a region that moves as the iPad turns (its camera's,
                // run 47613310878) changes nothing but this while a book covers the shelf.
                .modifier(HeldUnderCover(width: width, values: headerValues(outer)) { values in
                    applyHeader(values)
                })
        }
        // Scrolls the shelf back to its top when a note comes, so it's seen.
        ScrollViewReader { proxy in
        #if DEBUG
        let _ = ShelfBuilds.note()
        let _ = ShelfBuilds.arm(app)
        #endif
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .id(Self.topID)
                arrivalNote
                if let greeting {
                    Text(greeting)
                        .font(.subheadline)
                        .foregroundStyle(Color.ink.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, metrics.gutter)
                        .padding(.bottom, 4)
                        .transition(.opacity)
                        .accessibilityIdentifier("library.greeting")
                }
                if !library.books.isEmpty {
                    SyncStatusLine()
                        .padding(.horizontal, metrics.gutter)
                }
                switch shelfState {
                case .books:
                    shelves
                case .waiting:
                    Color.clear.frame(height: 200)
                case .dusting:
                    DustingShelf(metrics: metrics)
                        .transition(.opacity)
                case let .empty(signedIn):
                    EmptyShelf(signedIn: signedIn, onImport: { importing = true }, onAppleBooks: { appleBooksGuide = true },
                               onConnect: { app.hasOnboarded = false },
                               addingSamples: addingSamples,
                               onSamples: {
                                   guard !addingSamples else { return }
                                   addingSamples = true
                                   Task {
                                       if await !library.addSampleShelf().added.isEmpty { importedCount += 1 }
                                       addingSamples = false
                                   }
                               })
                        .padding(.top, 48)
                        .transition(.opacity)
                case let .unreachable(problem):
                    UnreachableShelf(problem: problem, onRetry: { Task { await app.refresh() } }, onImport: { importing = true })
                        .padding(.top, 48)
                        .transition(.opacity)
                }
            }
            // Exactly the safe width, placed by the shelf itself from `room`: on the folded
            // Duo the hardware reports its status column differently from the simulator, and a frame
            // taken from the scroll view's container ran wider than the safe area, shoving the shelf
            // off the left edge (build 13, on Ari's device). Placing it from the measured insets holds
            // whatever the system reports.
            .frame(width: room.width > 0 ? room.width : nil, alignment: .leading)
            .padding(.leading, room.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Nothing shows until the shelf knows its width, so the header never flies in from a zero-wide layout.
            .opacity(width > 0 ? 1 : 0)
            .animation(.easeOut(duration: 0.3), value: shelfState)
        }
        // The scroll view spans the whole width and adds no horizontal margins of its own; the shelf
        // places itself inside the safe area, and the scroll bar keeps clear of a side column.
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .contentMargins(.leading, room.leading, for: .scrollIndicators)
        .contentMargins(.trailing, room.trailing, for: .scrollIndicators)
        .ignoresSafeArea(.container, edges: .horizontal)
        .background(Color.paper)
        #if DEBUG
        // UI tests: the side insets the shelf keeps clear of, as it measured them (verbatim, so an
        // iPad's 1032 isn't grouped as "1,032").
        .overlay(alignment: .topLeading) {
            if LaunchOptions.isUITest {
                Text("shelf insets")
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .accessibilityIdentifier("library.safeInsets")
                    .accessibilityLabel(Text(verbatim: "leading \(Int(room.leading)) trailing \(Int(room.trailing)) width \(Int(room.width))"))
                    .allowsHitTesting(false)
                // How many books the shelf holds, however many of them are scrolled into view.
                Text("shelf count")
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .accessibilityIdentifier("library.bookCount")
                    .accessibilityLabel(Text(verbatim: "\(library.books.count)"))
                    .allowsHitTesting(false)
            }
        }
        #endif
        .sensoryFeedback(.impact(weight: .light, intensity: 0.4), trigger: arrivalTaps)
        .onChange(of: library.books.count, initial: true) { _, _ in dropIn() }
        .onChange(of: library.isRefreshing) { _, _ in dropIn() }
        .refreshable { await app.refresh() }
        .confirmationDialog("Sign out of PocketBook Cloud?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { Task { await app.signOut() } }
        } message: {
            Text("Books you've downloaded, and your place in each, stay right here.")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: pickingFolder ? [.folder] : UTType.bookTypes,
                      allowsMultipleSelection: !pickingFolder) { result in
            let watch = pickingFolder
            pickingFolder = false
            guard case let .success(urls) = result else { return }
            if watch, let folder = urls.first {
                Task { await app.watchFolder(folder) }
            } else {
                Task { await app.receive(urls, source: .files) }
            }
        }
        // Books dragged in from Files or another app (iPad, and a Mac).
        .dropDestination(for: IncomingBook.self) { items, _ in
            Task { await app.receive(items.map(\.url), source: .dropped) }
            return !items.isEmpty
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(Color.ribbon, style: StrokeStyle(lineWidth: 3, dash: [10, 8]))
                    .padding(8)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: app.readerShowing) { _, showing in if !showing, noteWaitsForShelf { noteIsSeen() } }
        .onChange(of: app.lastArrival) { _, arrival in announce(arrival) }
        // A book opened in Gatefold at launch can arrive before the shelf is up to hear of it.
        .onAppear { announce(app.lastArrival) }
        .sensoryFeedback(.success, trigger: importedCount)
        .sheet(isPresented: $browsingCatalogs, onDismiss: {
            if let book = readAfterCatalogs { readAfterCatalogs = nil; onOpen(book) }
        }) {
            CatalogsView(shelf: app.catalogs, onRead: { book in
                readAfterCatalogs = book
                browsingCatalogs = false
            }, onDone: { browsingCatalogs = false })
            .ouroTheme(.gatefold)
        }
        .ouroSheet(isPresented: $appleBooksGuide, title: "Books from Apple Books", detents: [.large]) {
            AppleBooksGuide()
        } footer: {
            OuroButton("Choose from Files", systemImage: "folder", size: .lg, fullWidth: true) { appleBooksGuide = false; importing = true }
                .accessibilityIdentifier("appleBooks.chooseFiles")
        }
        .alert("Couldn't Add That", isPresented: .constant(library.lastError != nil)) {
            Button("OK") { library.lastError = nil }
        } message: {
            Text(library.lastError ?? "")
        }
        .sheet(isPresented: $reconnecting) {
            NavigationStack { SignInFlow(prefilledEmail: app.needsReconnect, onDone: { reconnecting = false }) }
        }
        // Gone to something else: a book downloading lands Ready instead of opening over it.
        .onChange(of: importing || confirmSignOut || reconnecting) { _, away in if away { library.leftShelf() } }
        .onDisappear { library.leftShelf() }
        #if DEBUG
        .onChange(of: [room.width, room.leading, room.trailing]) { _, v in
            readerLog.notice("shelf placement: safe width \(v[0], privacy: .public) leading \(v[1], privacy: .public) trailing \(v[2], privacy: .public)")
        }
        #endif
        .onChange(of: scrollToTop) {
            withOuroAnimation(.layout, reduceMotion: reduceMotion) { proxy.scrollTo(Self.topID, anchor: .top) }
        }
        }
        }
    }

    enum ShelfState: Equatable {
        case books
        /// The saved sign-in hasn't been read yet: plain paper for the blink it takes.
        case waiting
        /// Signed in, the Cloud hasn't answered yet, and nothing is cached.
        case dusting
        case empty(signedIn: Bool)
        case unreachable(LibraryStore.SyncProblem)
    }

    /// The empty state only once the Cloud has really said the shelf is empty (or there's no Cloud).
    private var shelfState: ShelfState {
        let library = app.library
        if !library.books.isEmpty { return .books }
        if !app.hasStarted { return app.accountInitial == nil ? .waiting : .dusting }
        guard app.account != nil else { return .empty(signedIn: false) }
        if library.isRefreshing || !library.hasRefreshed { return .dusting }
        if let problem = library.syncProblem { return .unreachable(problem) }
        return library.cloudIsEmpty ? .empty(signedIn: true) : .dusting
    }

    /// "Library", with Add and the account at the trailing edge, like Books' Home. On the cover
    /// screen the whole row moves down below the camera instead of squeezing the buttons inward.
    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("Library")
                .font(.display(.largeTitle, weight: .bold))
                .foregroundStyle(Color.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Menu {
                Button("Choose from Files", systemImage: "folder") { pickingFolder = false; importing = true }
                    .accessibilityIdentifier("library.import.files")
                Button("Browse Catalogs", systemImage: "globe") { browsingCatalogs = true }
                    .accessibilityIdentifier("library.import.catalogs")
                Button("From Apple Books", systemImage: "book") { appleBooksGuide = true }
                    .accessibilityIdentifier("library.import.appleBooks")
                Section {
                    if let name = app.folder.name {
                        Button {
                            Task { await app.lookInFolder() }
                        } label: {
                            Text("Look in “\(name)”")
                            Text(app.folder.isUnreachable ? "Gatefold can't reach it right now" : "Books you put in it join your shelf")
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityIdentifier("library.folder.look")
                        Button("Stop Watching", systemImage: "folder.badge.minus") { app.folder.stopWatching() }
                            .accessibilityIdentifier("library.folder.stop")
                    } else {
                        Button {
                            pickingFolder = true
                            importing = true
                        } label: {
                            Text("Watch a Folder…")
                            Text("In iCloud Drive, it keeps your iPhone and iPad on the same page")
                            Image(systemName: "folder.badge.plus")
                        }
                        .accessibilityIdentifier("library.folder.watch")
                    }
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: trailingReserved ? 15 : 17, weight: .semibold))
                    // On the cover screen, the account badge's size: a pair, not a bubble and a dot.
                    .frame(width: trailingReserved ? 36 : 44, height: trailingReserved ? 36 : 44)
            }
            .modifier(AddButtonStyle(compact: trailingReserved))
            .accessibilityLabel("Add Books")
            .accessibilityIdentifier("library.import")
            // A menu is hosted by UIKit and ignores the shelf's fade-in; it waits until the shelf has settled.
            if width > 0, shelfState != .waiting { accountMenu } else { Color.clear.frame(width: 44, height: 44) }
        }
        .tint(Color.ink)
        .padding(.leading, metrics.gutter)
        // Beside the cover screen's reserved column the buttons sit against it, together, not a
        // gutter short of it with a dead slot between.
        .padding(.trailing, trailingReserved ? 6 : metrics.gutter)
        .padding(.top, max(8, headerDrop))
        .padding(.bottom, 2)
    }

    /// Says what just came aboard, with Read when it was one book. In the page, under the title, so it covers
    /// nothing: as a toast over the top it hid the title and Add while it showed. The shelf scrolls back up to it.
    private func announce(_ arrival: AppModel.Arrival?) {
        guard let arrival, arrival.id != announced,
              let words = arrival.watching.map({ ArrivalWords.watching($0, result: arrival.result) }) ?? ArrivalWords(arrival.result)
        else { return }
        announced = arrival.id
        if !arrival.result.added.isEmpty || arrival.result.linkedToCloud > 0 { importedCount += 1 }
        noteClosing?.cancel()
        if noteShown { report(.replaced) }
        note = words
        withOuroAnimation(.layout, reduceMotion: reduceMotion) { noteShown = true }
        // Behind an open book the shelf keeps its place, and the note waits there to be seen.
        if app.readerShowing { noteWaitsForShelf = true } else { noteIsSeen() }
    }

    /// The shelf is showing: scroll up to the note and start its clock. Like a toast, a note with nothing to do goes
    /// after a few seconds; one with Read stays until it's used or closed, and so does any note while VoiceOver or
    /// Switch Control is on (the toast held its clock for them too).
    private func noteIsSeen() {
        noteWaitsForShelf = false
        scrollToTop += 1
        guard note?.bookID == nil, !LaunchOptions.holdNotes, !Self.assistiveTechOn else { return }
        noteClosing = Task { @MainActor in
            try? await Task.sleep(for: .seconds(OuroToastMetrics.defaultSeconds))
            // VoiceOver or Switch Control turned on meanwhile: the note stays for them.
            guard !Task.isCancelled, !Self.assistiveTechOn else { return }
            closeNote(.timed)
        }
    }

    private func closeNote(_ end: GatefoldTelemetry.NoteEnd) {
        noteClosing?.cancel()
        noteWaitsForShelf = false
        guard noteShown else { return }
        withOuroAnimation(.layout, reduceMotion: reduceMotion) { noteShown = false }
        report(end)
    }

    private func report(_ end: GatefoldTelemetry.NoteEnd) {
        GatefoldTelemetry.shared.capture("gatefold_arrival_note", properties: GatefoldTelemetry.noteProperties(end: end, hadRead: note?.bookID != nil))
    }

    private static let topID = "library.top"
    private static var assistiveTechOn: Bool { UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning }

    /// The arrival note, folded away to nothing until books come aboard.
    private var arrivalNote: some View {
        OuroBanner(note?.message ?? "", description: note?.description, tone: .success, icon: .system("books.vertical"),
                   dismissLabel: "Close", onDismiss: { closeNote(.closed) }, isPresented: noteShown) {
            if let id = note?.bookID {
                OuroButton("Read", tone: .success, variant: .soft, size: .sm) {
                    closeNote(.read)
                    if let book = app.library.book(id) { onOpen(book) }
                }
                .accessibilityIdentifier("library.arrival.read")
            }
        }
        .accessibilityIdentifier("library.arrival")
        .padding(.horizontal, metrics.gutter)
        .padding(.top, noteShown ? 4 : 0)
        .padding(.bottom, noteShown ? 8 : 0)
    }

    /// The order covers drop in: Reading Now left to right, then the rest of the shelf.
    private var dropOrder: [String: Int] {
        var order: [String: Int] = [:]
        for book in app.library.readingNow + app.library.finishedBooks + app.library.allBooks where order[book.id] == nil {
            order[book.id] = order.count
        }
        return order
    }

    private func hidden(_ book: LibraryBook) -> Bool {
        guard let arrived else { return false }
        return (dropOrder[book.id] ?? 0) >= arrived
    }

    /// The shelf drops in once per launch, a cover at a time; the first shelf after sign-in says hello too.
    private func dropIn() {
        let library = app.library
        guard arrived == 0, !Self.hasDropped else { return }
        guard !library.books.isEmpty else { return }
        var text: String?
        if let account = app.account, !library.isRefreshing {
            let key = "arrived-\(account.email)"
            if !UserDefaults.standard.bool(forKey: key) || UserDefaults.standard.bool(forKey: "GatefoldReplayArrival") {
                UserDefaults.standard.set(true, forKey: key)
                let waiting = library.readingNow.first { $0.displayPercent > 0 }
                text = ArrivalGreeting.text(bookCount: library.books.count, waitingTitle: waiting?.title, waitingPercent: waiting?.displayPercent)
            }
        }
        Self.hasDropped = true
        let count = min(Self.arrivalCap, library.books.count)
        // A greeting gets the slow, one-by-one arrival; an ordinary launch is quicker.
        let step: Duration = text == nil ? .milliseconds(35) : .milliseconds(60)
        Task {
            if let text { withAnimation(.easeOut(duration: 0.4)) { greeting = text } }
            if reduceMotion {
                withAnimation(.easeOut(duration: 0.35)) { arrived = .max }
            } else {
                for i in 0..<count {
                    withAnimation(.spring(duration: 0.45, bounce: 0.2)) { arrived = i + 1 }
                    if text != nil, i == 0 || i == count - 1 { arrivalTaps += 1 }
                    try? await Task.sleep(for: step)
                }
                // Past the first dozen, the rest of a big shelf settles in together.
                withAnimation(.spring(duration: 0.45, bounce: 0.2)) { arrived = .max }
            }
            try? await Task.sleep(for: .milliseconds(500))
            arrived = nil
            guard text != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            withAnimation(.easeOut(duration: 0.6)) { greeting = nil }
        }
    }

    private var accountMenu: some View {
        Menu {
            if let account = app.account {
                Section(account.email) {
                    Text(account.store.name)
                    if app.needsReconnect != nil {
                        Button("Sign In Again", systemImage: "key") { reconnecting = true }
                    }
                    Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                        confirmSignOut = true
                    }
                }
            } else {
                Button("Connect PocketBook Cloud", systemImage: "icloud") {
                    app.hasOnboarded = false
                }
            }
        } label: {
            // Until the saved sign-in is read, last launch's initial: the avatar never flips.
            AccountBadge(initial: app.hasStarted ? app.account?.email.first.map { String($0).uppercased() } : app.accountInitial,
                         needsAttention: app.needsReconnect != nil)
        }
        .accessibilityLabel(app.account.map { "Account, \($0.email)" } ?? "Account")
        .accessibilityIdentifier("library.account")
    }

    @ViewBuilder
    private var shelves: some View {
        let library = app.library
        let m = metrics
        VStack(alignment: .leading, spacing: 30) {
            let now = library.readingNow
            if !now.isEmpty {
                section("Reading Now") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .bottom, spacing: m.spacing + 8) {
                            ForEach(now) { book in
                                BookTile(book: book, shelf: .readingNow, width: m.large, namespace: namespace, onOpen: onOpen)
                                    .modifier(Drop(hidden: hidden(book)))
                            }
                        }
                        .padding(.horizontal, m.gutter)
                        .padding(.vertical, 10)
                        .scrollTargetLayout()
                    }
                    // Covers cast shadows; let them fall outside the row instead of being sliced off.
                    .scrollClipDisabled()
                    .modifier(SafeEdgeFade(active: trailingReserved))
                    .scrollTargetBehavior(.viewAligned)
                    .accessibilityIdentifier("library.readingNow")
                }
            }
            let finished = library.finishedBooks
            if !finished.isEmpty {
                section("Finished") {
                    if finished.count == 1, let book = finished.first {
                        // One book finished is a moment, not a sparse shelf: its cover with a colophon beside it.
                        HStack(alignment: .bottom, spacing: 20) {
                            BookTile(book: book, shelf: .finished, width: m.grid * 1.2, namespace: namespace, onOpen: onOpen)
                                .modifier(Drop(hidden: hidden(book)))
                            FinishedColophon(book: book)
                                .padding(.bottom, 10)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, m.gutter)
                        .padding(.vertical, 10)
                        .transition(reduceMotion ? .opacity : .offset(y: -24).combined(with: .opacity))
                        .accessibilityIdentifier("library.finished")
                    } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .bottom, spacing: m.spacing + 4) {
                            ForEach(finished) { book in
                                BookTile(book: book, shelf: .finished, width: m.grid, namespace: namespace, onOpen: onOpen)
                                    .modifier(Drop(hidden: hidden(book)))
                                    .transition(reduceMotion ? .opacity : .offset(y: -24).combined(with: .opacity))
                            }
                        }
                        .padding(.horizontal, m.gutter)
                        .padding(.vertical, 10)
                    }
                    .scrollClipDisabled()
                    .modifier(SafeEdgeFade(active: trailingReserved))
                    .accessibilityIdentifier("library.finished")
                    }
                }
                .transition(.opacity)
            }
            section("All Books") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: m.grid), spacing: m.spacing, alignment: .bottomLeading)], spacing: m.spacing + 14) {
                    ForEach(library.allBooks) { book in
                        BookTile(book: book, shelf: .grid, width: nil, namespace: namespace, onOpen: onOpen)
                            .modifier(Drop(hidden: hidden(book)))
                    }
                }
                .padding(.horizontal, m.gutter)
                .accessibilityIdentifier("library.grid")
            }
        }
        .padding(.top, 14)
        .padding(.bottom, 28)
        // A book just finished drops onto the Finished shelf the way the shelf first arrived.
        .animation(reduceMotion ? .easeOut(duration: 0.3) : .spring(duration: 0.45, bounce: 0.2), value: library.finishedBooks.map(\.id))
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.display(.title2, weight: .bold))
                .foregroundStyle(Color.ink)
                .padding(.horizontal, metrics.gutter)
                .padding(.bottom, -4)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

/// A cover on the shelf, with progress beneath it. No frame around it and nothing on it: the cover is
/// the object, and where the book is (Cloud, downloading) is said once, in the line beneath.
struct BookTile: View {
    enum Shelf { case readingNow, finished, grid }

    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize
    let book: LibraryBook
    let shelf: Shelf
    /// A fixed cover width, or nil to fill the grid's column.
    let width: CGFloat?
    var namespace: Namespace.ID
    var onOpen: (LibraryBook) -> Void

    var body: some View {
        let state = app.library.state(of: book)
        Button {
            switch state {
            case .onDevice: onOpen(book)
            // One tap reads it: it downloads, then opens if he is still here (`OpenAfterDownload`).
            case .cloudOnly, .failed: app.library.tapToRead(book)
            // A tap on a book on its way stops it, as a tap on a download does in the App Store.
            case .downloading:
                app.library.noteDownloadTap(book)
                app.library.stopDownload(book)
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                // A 2:3 board whatever the artwork's own shape, so a row of covers lines up.
                Color.clear
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .overlay { CoverView(book: book, image: app.library.cover(for: book), coverless: app.library.isCoverless(book)) }
                    .frame(width: width)
                    .frame(maxWidth: width == nil ? .infinity : nil)
                    .matchedTransitionSource(id: book.id, in: namespace)
                    .modifier(CoverInView(id: book.id))
                VStack(alignment: .leading, spacing: 3) {
                    if shelf == .readingNow {
                        Text(BookTitle.short(book.title))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.ink)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    }
                    footer(state)
                }
                .frame(width: width, alignment: .leading)
                .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            }
        }
        .buttonStyle(PressScale())
        .contextMenu {
            if state == .downloading {
                Button("Stop Download", systemImage: "stop.circle") { app.library.stopDownload(book) }
            }
            if state == .onDevice {
                Button("Read", systemImage: "book") { onOpen(book) }
                Button("Remove from This \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")", systemImage: "trash", role: .destructive) {
                    app.library.remove(book)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(book.title), \(book.author)")
        .accessibilityValue(accessibilityValue(state))
        .accessibilityHint(accessibilityHint(state))
        .accessibilityIdentifier("book.\(book.id)")
    }

    /// Progress, then where the book is, in one quiet line.
    @ViewBuilder
    private func footer(_ state: DownloadState) -> some View {
        let p = book.displayProgression
        HStack(spacing: 6) {
            if state == .downloading {
                // How far the download has got, where the Cloud can say; a sliding bar where it can't. The bar is the
                // whole line (a word beside it didn't fit a narrow cover), on a line as tall as the words it replaces.
                Text(verbatim: " ").frame(width: 0).hidden()
                OuroProgress("Downloading", value: app.library.downloadProgress[book.id].map { $0 * 100 }, hideLabel: true)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
            } else if book.isFinished {
                // On the Finished shelf the shelf's own title says it.
                if shelf != .finished { Text("Finished") }
            } else if p > 0.001 {
                // At the largest type sizes the number says it; the bar would squeeze it to "42…".
                if !typeSize.isAccessibilitySize {
                    ProgressView(value: p)
                        .tint(.ribbon)
                        .frame(maxWidth: 60)
                }
                Text("\(book.displayPercent)%").monospacedDigit()
            }
            switch state {
            case .cloudOnly:
                Image(systemName: "icloud.and.arrow.down")
                    .accessibilityHidden(true)
                if p <= 0.001, !book.isFinished { Text("In Cloud") }
            case .downloading:
                EmptyView()
            case .failed:
                Image(systemName: "arrow.clockwise")
                    .foregroundStyle(Color.ribbon)
                    .accessibilityHidden(true)
                Text("Try again").foregroundStyle(Color.ribbon)
            case .onDevice:
                // Downloaded while he was elsewhere, after he asked for it: waiting for his tap.
                if app.library.isReady(book), !book.isFinished {
                    Text("Ready").foregroundStyle(Color.ribbon)
                } else if p <= 0.001, !book.isFinished {
                    Text(book.arrivalLabel)
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.quiet)
        .lineLimit(1)
        .contentTransition(.opacity)
        .animation(.easeOut(duration: 0.2), value: state)
    }

    private func accessibilityValue(_ state: DownloadState) -> String {
        var parts: [String] = []
        if book.isFinished { parts.append("finished") } else if book.displayProgression > 0.001 { parts.append("\(book.displayPercent) percent read") }
        switch state {
        case .cloudOnly: parts.append("in PocketBook Cloud")
        case .downloading:
            parts.append("downloading")
            if let f = app.library.downloadProgress[book.id] { parts.append("\(Int((f * 100).rounded(.down))) percent downloaded") }
        case .failed: parts.append("download failed")
        case .onDevice: if app.library.isReady(book) { parts.append("ready") }
        }
        return parts.joined(separator: ", ")
    }

    private func accessibilityHint(_ state: DownloadState) -> String {
        switch state {
        case .onDevice: "Opens the book"
        case .downloading: "Stops the download"
        case .cloudOnly, .failed: "Downloads and opens the book"
        }
    }
}

struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.3), value: configuration.isPressed)
    }
}

/// A cover with a soft page edge and spine highlight; a typeset cover when the book has none. A cover
/// still on its way shows as plain paper-coloured board, so a made-up cover never flashes before it.
struct CoverView: View {
    let book: LibraryBook
    let image: UIImage?
    var coverless = true

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .transition(.opacity)
            } else if coverless {
                GeneratedCover(title: BookTitle.display(book.title), author: book.author)
            } else {
                PendingCover(title: BookTitle.display(book.title))
                    .transition(.opacity)
            }
            // The spine: a 6 pt hint of the hinge, light at the fold and a breath of shade after it.
            LinearGradient(
                stops: [
                    .init(color: .white.opacity(0.18), location: 0),
                    .init(color: .black.opacity(0.06), location: 0.7),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(.easeOut(duration: 0.35), value: image == nil)
        .clipShape(Self.shape)
        // Content and clip composite as one group, so a jacket that arrives while its cover is still dropping in gets
        // the same corner curve as one that arrives after (gatefold#316). A compositing group, not a drawing group: as
        // the iPad turned under a reopened book, SwiftUI redrew every drawing group on the shelf beneath on main, though
        // none had changed size or place (probe run 47516247470: 11 covers, up to 440 ms), and a held main is what shows
        // his page stretched (gatefold#1018). With a compositing group the turn draws no cover (probe run 47520437715).
        .compositingGroup()
        // In the dark a shadow vanishes into black, so a hairline keeps the cover's edge instead.
        .overlay { if scheme == .dark { Self.shape.stroke(Color.hairline, lineWidth: 1) } }
        // By day a crisp contact line and a soft halo: a book resting on a table.
        .background { if scheme != .dark { CoverBoard() } }
    }

    @Environment(\.colorScheme) private var scheme
    private static let shape = CoverShape()
}

/// The paper board under a cover by day, with its crisp contact line and soft halo: drawn once on the CPU and stretched
/// to each cover between its corners. Blurred live on every render, the halo's tail came out a level apart in two
/// renders of the same iPhone shelf where a caption lay over it, whether the composited cover cast it (Screenshots run
/// 47529574699: 13 pixels under two covers) or a board of its shape did (run 47538584713: 630 pixels under one). The
/// board is the shelf's own paper, so the cover's antialiased edge shows the same colour over it as over the shelf.
/// With this board (by day), and also in the dark without it, the first page turn showed no RenderBox pipeline compile
/// (probe runs 47554494967, 47558845171); before #1045 it compiled 490 to 1040 ms (gatefold#1047). Why the dark is
/// clean is unknown. A curl drawn with Metal of its own removes the dependency (gatefold#1048).
///
/// So the board stays drawn by `ImageRenderer`, though its first use makes RenderBox's Metal device on main as the shelf
/// first draws (26 to 46 ms of the launch on CI's iPad, gatefold#1131): drawn with Core Graphics instead (#1135), the
/// first turn after a cold launch held the screen 631 to 945 ms against 106 to 367 ms on main (FirstTurnUITests, run
/// 47806777982 against main runs 47742408817 to 47783536402).
struct CoverBoard: View {
    /// Room for the halo around the board: its tail reaches 31 pt below and 23 pt to the sides.
    static let reach: CGFloat = 36
    /// From this far past a corner, the halo along an edge no longer changes, so the rest can stretch.
    static let corner: CGFloat = 36

    @Environment(\.displayScale) private var scale
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        Image(uiImage: Self.image(scale: scale, direction: direction))
            .resizable(capInsets: EdgeInsets(top: Self.cap, leading: Self.cap, bottom: Self.cap, trailing: Self.cap), resizingMode: .stretch)
            .padding(-Self.reach)
            .accessibilityHidden(true)
    }

    private static let cap = reach + corner
    @MainActor private static var images: [String: UIImage] = [:]

    /// A board two corners and a sliver across, in the halo's room, at the screen's scale.
    @MainActor static func image(scale: CGFloat, direction: LayoutDirection) -> UIImage {
        let key = "\(scale) \(direction)"
        if let image = images[key] { return image }
        let side = corner * 2 + 2
        let board = CoverShape().fill(Color.paper)
            .shadow(color: .black.opacity(0.10), radius: 1, x: 0, y: 1)
            .shadow(color: .black.opacity(0.12), radius: 12, x: 0, y: 8)
            .frame(width: side, height: side)
            .padding(reach)
            .environment(\.colorScheme, .light)
            .environment(\.layoutDirection, direction)
        let renderer = ImageRenderer(content: board)
        renderer.scale = scale
        let image = renderer.uiImage ?? UIImage()
        images[key] = image
        return image
    }
}

/// Add's glass button, a squircle; beside the cover screen's reserved column, the account badge's size, so the two
/// read as a pair.
private struct AddButtonStyle: ViewModifier {
    let compact: Bool

    func body(content: Content) -> some View {
        if compact {
            content.buttonStyle(.plain).glassEffect(.regular.interactive(), in: Squircle())
        } else {
            content.buttonStyle(.plain).glassEffect(.regular.interactive(), in: Squircle())
        }
    }
}

/// A cover still on its way: the book's cloth binding, its title blind-stamped in, waiting for the
/// jacket. The jacket settles over it when it arrives, so the shelf is a row of books from the start,
/// never grey cards.
private struct PendingCover: View {
    let title: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shelfInView) private var inView
    @State private var lit = false

    var body: some View {
        let palette = GeneratedCover.cloth
        let hue = palette[Int(title.unicodeScalars.reduce(0) { ($0 &* 31 &+ $1.value) % 9973 }) % palette.count]
        ZStack {
            Color.surface
            Color(hex: hue).opacity(0.12)
            VStack(spacing: 8) {
                Rectangle().fill(Color.ink.opacity(0.18)).frame(width: 22, height: 1)
                Text(title)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.7)
                    // Quiet, not faint: until the jacket comes this is the only title the book shows (at 38 % ink
                    // it read about 2:1).
                    .foregroundStyle(.quiet)
                Rectangle().fill(Color.ink.opacity(0.18)).frame(width: 22, height: 1)
            }
            .padding(10)
            // Light moving slowly across the cloth while the jacket is fetched.
            LinearGradient(colors: [.clear, .white.opacity(0.22), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: 60)
                .rotationEffect(.degrees(12))
                .offset(x: lit ? 160 : -160)
                .opacity(reduceMotion ? 0 : 1)
                .blendMode(.plusLighter)
        }
        .clipped()
        .accessibilityHidden(true)
        // Only while the shelf is in view (`shelfInView`).
        .onChange(of: !reduceMotion && inView, initial: true) { _, moving in
            if moving {
                withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: false)) { lit = true }
            } else {
                withTransaction(\.disablesAnimations, true) { lit = false }
            }
        }
        .censusNote("pending cover's light", running: lit && !reduceMotion)
    }
}

/// A cover made from a book's title and author, for a book without one: on the shelf, and in a catalog's rows.
struct GeneratedCover: View {
    /// Muted cloth: slate, moss, umber, indigo and stone, a well-kept linen library.
    static let cloth: [UInt32] = [0x3E4A5C, 0x4E5D52, 0x5C5048, 0x46506A, 0x6A6460]
    let title: String
    let author: String
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.legibilityWeight) private var legibility

    var body: some View {
        let palette = Self.cloth
        // A stable colour per title (String.hashValue changes every launch).
        let hue = palette[Int(title.unicodeScalars.reduce(0) { ($0 &* 31 &+ $1.value) % 9973 }) % palette.count]
        ZStack {
            Color(hex: hue)
            GeometryReader { space in
                let bold = legibility == .bold
                let set = CoverLettering.layout(title: title, author: author, cover: space.size, typeSize: typeSize, bold: bold)
                VStack(spacing: CoverLettering.spacing) {
                    Rectangle().fill(.white.opacity(0.5)).frame(width: 30, height: CoverLettering.rule)
                    CoverLines(setting: set.title, font: CoverLettering.font(.title, typeSize, bold: bold), tracking: CoverLettering.tracking(.title))
                    if let byline = set.author {
                        CoverLines(setting: byline, font: CoverLettering.font(.author, typeSize, bold: bold), tracking: CoverLettering.tracking(.author))
                            .opacity(0.8)
                    }
                    Rectangle().fill(.white.opacity(0.5)).frame(width: 30, height: CoverLettering.rule)
                }
                .foregroundStyle(.white)
                .padding(CoverLettering.padding)
                .frame(width: space.size.width, height: space.size.height)
            }
        }
    }
}

/// The Cloud hasn't answered yet and nothing is cached: the shelf's outline, quietly breathing, and a
/// line that says what's happening. Never a spinner.
private struct DustingShelf: View {
    let metrics: ShelfMetrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shelfInView) private var inView
    @State private var breathe = false
    @State private var patient = false

    /// Only while the shelf is in view (`shelfInView`).
    private var moving: Bool { !reduceMotion && inView }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("The shelf is dusting itself off…")
                .font(.display(.title3, weight: .regular).italic())
                .foregroundStyle(Color.ink.opacity(0.8))
                .padding(.horizontal, metrics.gutter)
                .opacity(patient ? 1 : 0)
                .accessibilityIdentifier("library.dusting")
            HStack(alignment: .bottom, spacing: metrics.spacing + 8) {
                ForEach(0..<4, id: \.self) { i in ghost(i).frame(width: metrics.large, height: metrics.large * 1.5) }
            }
            .padding(.horizontal, metrics.gutter)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            LazyVGrid(columns: [GridItem(.adaptive(minimum: metrics.grid), spacing: metrics.spacing)], spacing: metrics.spacing + 14) {
                ForEach(0..<6, id: \.self) { i in ghost(i + 4).aspectRatio(2 / 3, contentMode: .fit) }
            }
            .padding(.horizontal, metrics.gutter)
        }
        .padding(.top, 18)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Fetching your books")
        .censusNote("dusting shelf's breath", running: breathe && !reduceMotion)
        .onChange(of: moving, initial: true) { _, moving in
            if moving {
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { breathe = true }
            } else {
                withTransaction(\.disablesAnimations, true) { breathe = false }
            }
        }
        .task {
            // A quick fetch shows only the outline; a slower one says what's going on.
            try? await Task.sleep(for: .milliseconds(600))
            withAnimation(.easeOut(duration: 0.4)) { patient = true }
        }
    }

    private func ghost(_ i: Int) -> some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(Color.ink.opacity(breathe ? 0.09 : 0.05))
            .animation(moving ? .easeInOut(duration: 1.1).repeatForever(autoreverses: true).delay(Double(i) * 0.12) : nil, value: breathe)
    }
}

/// Signed out with nothing on the shelf, or the Cloud really did come back empty. Signed out, it also offers the
/// classics that ship in the app, so there is something to read before any account (`LibraryStore.sampleShelf`).
private struct EmptyShelf: View {
    let signedIn: Bool
    var onImport: () -> Void
    var onAppleBooks: () -> Void
    var onConnect: () -> Void
    var addingSamples = false
    var onSamples: () -> Void

    var body: some View {
        OuroEmptyState(
            signedIn ? "Room on the Shelf" : "A Shelf with Room to Spare",
            systemImage: "books.vertical",
            description: signedIn
                ? "Books you add to PocketBook Cloud will land here. EPUBs from Files are welcome too."
                : "Start with a few classics, slip in an EPUB from Files or iCloud Drive, open one in Gatefold from any app, or connect PocketBook Cloud to bring your e-reader's books along."
        ) {
            VStack(spacing: 8) {
                if !signedIn {
                    OuroButton("Try a Few Classics", systemImage: "book", size: .lg, loading: addingSamples,
                               loadingLabel: "Adding the classics", action: onSamples)
                        .accessibilityIdentifier("library.sampleShelf")
                        .accessibilityHint("Adds seven public-domain books that come with the app.")
                }
                OuroButton("Add Books from Files", systemImage: "folder", variant: signedIn ? .solid : .soft,
                           size: signedIn ? .lg : .md, action: onImport)
                OuroButton("From Apple Books", variant: .plain, action: onAppleBooks)
                    .accessibilityIdentifier("library.empty.appleBooks")
                if !signedIn {
                    OuroButton("Connect PocketBook Cloud", variant: .plain, action: onConnect)
                }
            }
        }
        .accessibilityIdentifier("library.empty")
    }
}

/// Signed in, nothing cached, and the Cloud can't be reached: say so plainly, with a way to try again.
private struct UnreachableShelf: View {
    let problem: LibraryStore.SyncProblem
    var onRetry: () -> Void
    var onImport: () -> Void

    var body: some View {
        OuroEmptyState(
            "Can't Reach Your Shelf",
            systemImage: problem == .offline ? "wifi.slash" : "exclamationmark.icloud",
            description: detail
        ) {
            VStack(spacing: 8) {
                OuroButton("Try Again", systemImage: "arrow.clockwise", size: .lg, action: onRetry)
                OuroButton("Add Books from Files", variant: .plain, action: onImport)
            }
        }
        .accessibilityIdentifier("library.unreachable")
    }

    private var detail: String {
        switch problem {
        case .offline: "You're offline. The moment you're back, your e-reader's books will hop onto this shelf."
        case .signInExpired: "PocketBook Cloud would like you to sign in again."
        case let .other(message): message
        }
    }
}

/// The account button: the reader's initial on the ribbon colour, a plain silhouette when signed out,
/// and a small dot when the Cloud wants them to sign in again.
private struct AccountBadge: View {
    let initial: String?
    let needsAttention: Bool

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let initial {
                Text(initial)
                    .font(.headline.bold())
                    .foregroundStyle(Color.onRibbon)
                    .frame(width: 36, height: 36)
                    .background(Color.ribbon, in: .circle) // round: a person's avatar, as Ouro's OuroAvatar draws one
            } else {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 30, weight: .regular))
                    .foregroundStyle(Color.ink)
            }
            if needsAttention {
                Circle().fill(.orange).frame(width: 11, height: 11) // round: a presence dot, one of Ouro's round things
                    .overlay(Circle().stroke(Color.paper, lineWidth: 2)) // round: the dot's ring
                    .offset(x: 2, y: -2)
            }
        }
        .frame(width: 44, height: 44)
        .contentShape(.circle) // round: the avatar's own shape, where a tap lands
    }
}

/// One quiet line under the title about the Cloud: checking, up to date (and how long ago), offline,
/// or asking to sign in again. Nothing when there's no Cloud account.
private struct SyncStatusLine: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shelfInView) private var inView
    @State private var reconnecting = false

    private var health: SyncHealth? {
        let library = app.library
        guard app.account != nil || (!app.hasStarted && app.accountInitial != nil) else { return nil }
        if library.isRefreshing || !app.hasStarted || LaunchOptions.holdSyncCheck { return .checking }
        if library.syncProblem == .offline { return .offline(lastSynced: library.lastSynced) }
        if let last = library.lastSynced, library.syncProblem == nil { return .upToDate(last) }
        return nil
    }

    var body: some View {
        Group {
            if let email = app.needsReconnect {
                HStack(spacing: 8) {
                    Image(systemName: "key.fill").foregroundStyle(.orange)
                    Text("PocketBook Cloud would like you to sign in again.")
                        .foregroundStyle(.quiet)
                    Button("Sign In") { reconnecting = true }
                        .fontWeight(.semibold)
                        .tint(.ribbon)
                        .accessibilityIdentifier("library.reconnect")
                }
                .sheet(isPresented: $reconnecting) {
                    NavigationStack { SignInFlow(prefilledEmail: email, onDone: { reconnecting = false }) }
                }
                .onChange(of: reconnecting) { _, away in if away { app.library.leftShelf() } }
            } else if case let .other(message)? = app.library.syncProblem, app.account != nil {
                // Always the reader's words (`FriendlyError`), with a way to try again.
                OuroBanner(message, tone: .warning, icon: .system("exclamationmark.icloud")) {
                    OuroButton("Try Again", tone: .warning, variant: .soft, size: .sm, loading: app.library.isRefreshing) {
                        Task { await app.refresh() }
                    }
                    .accessibilityIdentifier("library.syncRetry")
                }
                // The banner fills the status line, so VoiceOver and UI tests see it as `library.syncStatus` itself:
                // its words, then Try Again.
                .padding(.vertical, 4)
            } else if !app.library.placesReachEReader, app.account != nil {
                // Never "In step" over a place the e-reader didn't get.
                Label(LibraryStore.placesNotSentLine, systemImage: "exclamationmark.icloud")
                    .foregroundStyle(.quiet)
                    .accessibilityIdentifier("library.placesNotSent")
            } else if let health {
                // Relative times tick over on their own ("just now" becomes "1 min ago").
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Label {
                        Text(health.text(now: context.date))
                            .contentTransition(.opacity)
                    } icon: {
                        icon(health)
                    }
                    .foregroundStyle(.quiet)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(health.text(now: context.date))
                    .accessibilityIdentifier("library.syncHealth")
                }
            }
        }
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
        .padding(.bottom, 4)
        .animation(.easeOut(duration: 0.3), value: health)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.syncStatus")
    }

    @ViewBuilder
    private func icon(_ health: SyncHealth) -> some View {
        switch health {
        case .checking:
            Image(systemName: "arrow.triangle.2.circlepath")
                // Only while the shelf is in view (`shelfInView`).
                .symbolEffect(.rotate, options: .repeating, isActive: !reduceMotion && inView)
                .censusNote("sync line's turning arrows", running: !reduceMotion && inView)
        case .upToDate:
            Image(systemName: "checkmark.circle").foregroundStyle(Color.ribbon)
        case .offline:
            Image(systemName: "wifi.slash")
        }
    }
}

/// Where the system reserves the trailing edge (the cover screen's camera and status column), a
/// sideways shelf stops at the safe area with a soft fade instead of running under the clock.
private struct SafeEdgeFade: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            content.mask {
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 18)
                }
                // Shadows still fall above and below the row.
                .padding(.vertical, -24)
                .padding(.leading, -40)
            }
        } else {
            content
        }
    }
}

/// A cover not yet on the shelf: just above its place, transparent. Dropping it in springs it down.
private struct Drop: ViewModifier {
    let hidden: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .offset(y: hidden && !reduceMotion ? -24 : 0)
            .opacity(hidden ? 0 : 1)
    }
}

/// Beside a lone finished book: what it was and how the reading went, set like a colophon.
struct FinishedColophon: View {
    let book: LibraryBook

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(book.title)
                .font(.display(.title3, weight: .semibold))
                .foregroundStyle(Color.ink)
                .lineLimit(3)
            if !book.author.isEmpty {
                Text(book.author)
                    .font(.subheadline)
                    .foregroundStyle(.quiet)
                    .lineLimit(2)
            }
            Rectangle()
                .fill(Color.ribbon.opacity(0.7))
                .frame(width: 28, height: 2)
                .padding(.vertical, 6)
            if let finished = book.finished {
                Text("Last page turned \(finished.formatted(.dateTime.day().month(.wide)))")
                    .font(.footnote)
                    .foregroundStyle(Color.secondaryInk)
            }
            if let line = Self.journey(book) {
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(Color.secondaryInk)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The read's span, the same story the end leaf tells ("Read over 6 days, e-reader to phone").
    static func journey(_ book: LibraryBook) -> String? {
        guard let finished = book.finished else { return nil }
        return ReadStory.shelfLine(otherDevice: book.otherDevice, otherSince: book.otherSince, started: book.started,
                                   finished: finished, sessions: book.sessions ?? 1,
                                   here: UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "phone")
    }
}

#if DEBUG
/// UI tests only: how many times the shelf's scrolling content has been built, so a test can see that turning the iPad
/// under a book builds none of it again (`ReopenPictureTurnUITests`). Counted on the next turn of the run loop, so the
/// count never changes state while a view is being updated. Each build is logged with when it was built and when it was
/// counted, so a count over its bar names its builds against the reader's own log (main run 47925560180 counted 3 at
/// a turn, with the reader's open landing in it, and nothing said which build was which).
@MainActor @Observable
final class ShelfBuilds {
    static let shared = ShelfBuilds()
    private(set) var count = 0
    /// Builds since the newest reader's page began to load (`readerLoads`), by when each was built, not counted: a
    /// build of the launch counted late is not the load's (`ShelfBeneathUITests`).
    private(set) var sinceLoad = 0
    @ObservationIgnored private var loadAt: Double?

    /// A reader's page begins to load (its host's view loaded).
    static func readerLoads() {
        guard LaunchOptions.isUITest else { return }
        shared.loadAt = LaunchClock.sinceLaunch
        shared.sinceLoad = 0
    }

    /// Probe: names each observed value the shelf reads as it changes, armed again at each build; a change heard by
    /// an arming older than the newest is not logged.
    private static var armed = 0
    static func arm(_ app: AppModel) {
        guard LaunchOptions.isUITest else { return }
        armed += 1
        let gen = armed
        let lib = app.library
        let reads: [(String, @MainActor () -> Void)] = [
            ("books", { _ = lib.books }), ("downloads", { _ = lib.downloads }), ("downloadProgress", { _ = lib.downloadProgress }),
            ("openRequest", { _ = lib.openRequest }), ("covers", { _ = lib.covers }), ("isRefreshing", { _ = lib.isRefreshing }),
            ("hasRefreshed", { _ = lib.hasRefreshed }), ("lastError", { _ = lib.lastError }), ("syncProblem", { _ = lib.syncProblem }),
            ("lastSynced", { _ = lib.lastSynced }), ("placesNotSent", { _ = lib.placesNotSent }), ("cloudIsEmpty", { _ = lib.cloudIsEmpty }),
            ("coverless", { _ = lib.coverless }), ("indexDecoded", { _ = lib.indexDecoded }),
            ("app.account", { _ = app.account }), ("app.accountInitial", { _ = app.accountInitial }), ("app.hasStarted", { _ = app.hasStarted }),
            ("app.needsReconnect", { _ = app.needsReconnect }), ("app.readerShowing", { _ = app.readerShowing }),
            ("app.shelfSizeProbe", { _ = app.shelfSizeProbe }), ("app.hasOnboarded", { _ = app.hasOnboarded }),
            ("app.openBookID", { _ = app.openBookID }), ("app.reopenBookID", { _ = app.reopenBookID }),
            ("app.lastArrival", { _ = app.lastArrival }), ("app.handedOver", { _ = app.handedOver }),
            ("app.reopenQueuedTurn", { _ = app.reopenQueuedTurn }), ("app.coversDrawn", { _ = app.coversDrawn }),
            ("app.preferences", { _ = app.preferences }),
        ]
        for (name, read) in reads {
            withObservationTracking { read() } onChange: {
                MainActor.assumeIsolated {
                    guard gen == armed else { return }
                    readerLog.notice("shelf why: \(name, privacy: .public) changed at \(String(format: "%.3f", LaunchClock.sinceLaunch), privacy: .public) s")
                }
            }
        }
    }

    static func note() {
        guard LaunchOptions.isUITest else { return }
        let built = LaunchClock.sinceLaunch
        DispatchQueue.main.async {
            shared.count += 1
            if let at = shared.loadAt, built >= at { shared.sinceLoad += 1 }
            readerLog.notice("shelf build \(shared.count, privacy: .public): built at \(String(format: "%.3f", built), privacy: .public) s, counted at \(String(format: "%.3f", LaunchClock.sinceLaunch), privacy: .public) s after launch")
        }
    }
}
#endif

extension EnvironmentValues {
    /// The shelf is what he sees: no reader over it, and the app in the foreground. Its repeating animations (a
    /// cover's light, the dusting shelf's breath, the sync line's arrows) run only then: under the reader's
    /// full-screen cover the sync line's arrows went on turning for good (`NothingAnimatesUnseenUITests`).
    @Entry var shelfInView = true
    #if DEBUG
    /// Tests only: told where each cover on the shelf is laid out, in the window, as it moves (`CoverZoomTests`). Nil in
    /// the app, where no cover reads its frame.
    @Entry var coverFrameForTest: ((String, CGRect) -> Void)? = nil
    #endif
}

/// Tells the app when most of a cover on the shelf comes into view and when it goes, from the cover's own visibility
/// events: a reader opened for a book zooms from its cover only while it is in view (`AppModel.zoomsFromCover`).
private struct CoverInView: ViewModifier {
    @Environment(AppModel.self) private var app
    #if DEBUG
    @Environment(\.coverFrameForTest) private var frameForTest
    #endif
    let id: String
    /// This cover is counted in the app's covers in view, so its going takes it off once.
    @State private var counted = false

    func body(content: Content) -> some View {
        probed(content)
            // Half or more of the cover inside the shelf's scroll view; one mostly under an edge isn't in view.
            .onScrollVisibilityChange(threshold: 0.5) { note($0) }
            // A lazy row or grid lets go of a cover out of view without saying it left.
            .onDisappear { note(false) }
    }

    private func note(_ shown: Bool) {
        guard shown != counted else { return }
        counted = shown
        app.coverInView(id, shown)
    }

    @ViewBuilder private func probed(_ content: Content) -> some View {
        #if DEBUG
        if let frameForTest {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frameForTest(id, $0) }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// The shelf's room, measured outside its scroll view: the safe width and the side insets. Equatable, so a turn of the
/// window that leaves them as they were changes nothing (`LibraryView.room`).
private struct ShelfRoom: Equatable {
    var width: CGFloat = 0
    var leading: CGFloat = 0
    var trailing: CGFloat = 0

    init() {}

    init(_ proxy: GeometryProxy) {
        width = proxy.size.width
        leading = proxy.safeAreaInsets.leading
        trailing = proxy.safeAreaInsets.trailing
    }
}

/// The shelf header's measurements (`[drop, width, trailing inset, occlusions]`), held while a book covers the shelf
/// (`shelfInView` false) and applied once it shows again: each time the reader's controls brought the status bar in
/// or out, the new drop re-laid out the whole shelf under the book. A new width applies at once, so the close's zoom
/// lands on a shelf laid out at the screen's size. A modifier, so only it (not the shelf) is re-evaluated when the
/// shelf goes in and out of view.
private struct HeldUnderCover: ViewModifier {
    let width: CGFloat
    /// The measurements, or nil until the shelf has been measured.
    let values: [CGFloat]?
    let apply: ([CGFloat]) -> Void
    @Environment(\.shelfInView) private var inView
    /// A reference, so holding a value doesn't invalidate anything.
    @State private var hold = Hold()

    init(width: CGFloat, values: [CGFloat]?, apply: @escaping ([CGFloat]) -> Void) {
        self.width = width
        self.values = values
        self.apply = apply
    }

    private final class Hold { var held = HeldWhileCovered<[CGFloat]>() }

    func body(content: Content) -> some View {
        content
            .onChange(of: values, initial: true) { _, values in
                guard let values else { return }
                if let now = hold.held.offer(values, shown: inView, resized: values[1] != width) { apply(now) }
            }
            .onChange(of: inView) { _, shown in
                if shown, let waited = hold.held.revealed() { apply(waited) }
            }
    }
}
