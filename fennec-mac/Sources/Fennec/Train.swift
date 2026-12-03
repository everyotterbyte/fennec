import AppKit
import Combine
import FennecKit

/// Fennec server (`fennec-server/docs/spec.md`): the connection Fennec Service makes and ends (spec › Fennec Service),
/// and the sessions on Training (spec › Training): Start, sending, the session read from the server, fixes pulled into
/// the dictations, the models downloaded, Finish and Delete now, and the sessions' cards. One lives as long as Fennec:
/// while connected it sends, pulls fixes, downloads and watches the session's expiry wherever the speaker is. Its state
/// is settable so the gallery can draw each card; only its own calls change it in the app.
@MainActor
final class Train: ObservableObject {
    /// What the server says of the address and key typed: `accepted` once it takes them, whether Modal is ready or not.
    enum Check: Equatable { case checking, accepted(modal: Bool), failed(String) }
    /// The Keychain account of the server's key.
    static let keyAccount = "fennec-server"
    /// How often fixes are pulled and the session read while Fennec runs, and how long a lost server is waited for.
    static let every = Duration.seconds(300), retry = Duration.seconds(30)
    /// How often the session is read while Training is showing.
    static let watching = Duration.seconds(15)
    /// Takes sent at once.
    static let parallel = 4

    // Fennec Service's fields, checked as they change; Connect saves a pair the server accepted.
    @Published var address = "" { didSet { if address != oldValue { keepKeyToItsOrigin(); check() } } }
    @Published var key = "" { didSet { if key != oldValue { check() } } }
    @Published var checkState: Check?
    // Send
    @Published var preparing = false
    @Published var total = 0
    @Published var arrived = 0
    @Published var paused = false
    /// The server can't be reached, or refused: one line, with Try again.
    @Published var trouble: String?
    // The session
    @Published var session: ServerSession?
    /// A session on the server this Fennec didn't start: shown, never collected.
    @Published var elsewhere: ServerSession?
    /// Fixes from the web saved in the dictations, and how many replaced a text edited in Fennec after it was sent.
    @Published var fixes = (count: 0, replaced: 0)
    @Published var models: [ServerModel] = []
    /// The speaker's models (downloaded or downloading), by the server's ID: whether each was stopped with Cancel.
    @Published var wanted: [String: Bool] = [:]
    @Published var progress: [String: Double] = [:]
    @Published var modelErrors: [String: String] = [:]
    /// The listed models Fennec imported or declined, by the server's ID: whether imported, and what as. Read once per
    /// list, so the card never asks the store while it draws.
    @Published var collected: [String: (imported: Bool, catalogID: String?)] = [:]
    /// Every session's card, the active one first.
    @Published var cards: [ServerSessionCard] = []

    let dictation: Dictation
    /// Opens the session's page; the tests' own does nothing.
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    private let defaults: UserDefaults
    private let writeKey: (String, String) throws -> Void
    private let api: URLSession
    private let transfers: URLSession
    private let downloads: URLSessionConfiguration
    private var checkTask: Task<Void, Never>?
    /// The key last sent, and the origin it was sent to: the saved key and its address at launch, then each check's. It
    /// never goes anywhere else.
    private var sentTo: (key: String, origin: String?)?
    private var sendTask: Task<Void, Never>?
    private var uploadTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    private var deletions: AnyCancellable?
    /// The read of the session in flight: a second caller waits for it, and Disconnect cancels it.
    private var refreshTask: Task<Void, Never>?
    /// Reads the session every 15 seconds while Training is showing.
    private var watchingTask: Task<Void, Never>?
    /// Home's Download and Collect now ask Training to show the session's card.
    @Published var showCard = false
    private var fetches: [String: Task<Void, Never>] = [:]
    var debounce = Duration.milliseconds(400)

    init(dictation: Dictation, defaults: UserDefaults = .standard, writeKey: @escaping (String, String) throws -> Void = { try Keys.set($0, value: $1) },
         api: URLSession = ServerClient.defaultSession, transfers: URLSession = URLSession(configuration: .ephemeral), downloads: URLSessionConfiguration = .ephemeral) {
        self.dictation = dictation; self.defaults = defaults; self.writeKey = writeKey; self.api = api; self.transfers = transfers; self.downloads = downloads
        // A server on this Mac listens here by default (fennec-server/README.md): the field starts with it, never empty.
        address = defaults.string(forKey: DefaultsKey.serverURL) ?? "http://127.0.0.1:3211"
        key = ((try? dictation.readKey(Self.keyAccount)) ?? nil) ?? ""
        if !key.isEmpty { sentTo = (key, (try? ServerAddress.parse(address)).flatMap(ServerAddress.origin)) }
        client = Self.saved(defaults, key: key, api: api)
        if let uploads = try? dictation.store.sessionUploads(), uploads.session != nil { total = uploads.uploads.count; arrived = uploads.uploads.count { $0.arrived } }
        loadCards(); updateSuggestion()
    }

    /// The saved server, once Fennec Service has checked it: Fennec is connected. Set at launch, by Connect and by
    /// Disconnect (and by the gallery).
    @Published var client: ServerClient?
    private static func saved(_ defaults: UserDefaults, key: String, api: URLSession) -> ServerClient? {
        guard let text = defaults.string(forKey: DefaultsKey.serverURL), let url = try? ServerAddress.parse(text), !key.isEmpty else { return nil }
        return ServerClient(base: url, key: key, session: api)
    }
    /// The session Fennec sent, until the server deletes it.
    private(set) var known: String? {
        get { defaults.string(forKey: DefaultsKey.serverSession) }
        set { defaults.set(newValue, forKey: DefaultsKey.serverSession) }
    }
    /// The active session's card: its server, deadline, last read and state.
    var card: ServerSessionCard? { cards.first { $0.ending == nil } }
    /// The manifest's `client_id`: made when a send starts and kept until the session ends, so a session opened by a
    /// reply that was lost is still recognised as Fennec's own.
    private var clientID: String? {
        get { defaults.string(forKey: DefaultsKey.serverClient) }
        set { defaults.set(newValue, forKey: DefaultsKey.serverClient) }
    }
    var store: Store { dictation.store }

    /// At launch: while connected, sends what is left, pulls fixes and reads the session now and every five minutes; a
    /// sent dictation deleted in Fennec is withdrawn as soon as Dictations reloads. Models of the voice go on with their held-out dictations.
    func start() {
        guard watchTask == nil else { return }
        // Models collected by an earlier build get their catalog ID back by name, only where exactly one package has it.
        let byName = Dictionary(grouping: dictation.models.packages) { $0.0.name }.compactMapValues { $0.count == 1 ? "imported:" + $0[0].1.lastPathComponent : nil }
        try? store.recoverCatalogIDs(byName)
        dictation.compareHeldout()
        deletions = dictation.$history.dropFirst().sink { [weak self] _ in
            Task { @MainActor in if let self, let client = self.client, self.known != nil { await self.withdraw(client) } }
        }
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: Self.every)
            }
        }
    }

    // MARK: Connecting

    /// Checks the address and key as they change: the address's form, `/health`, then a call with the key.
    func check() {
        checkTask?.cancel()
        let typed = address, value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { checkState = nil; return }
        guard !typed.trimmingCharacters(in: .whitespaces).isEmpty else { checkState = .failed("Enter your server’s address."); return }
        guard let url = try? ServerAddress.parse(typed) else { checkState = .failed("Use an https:// address, or a server on this Mac."); return }
        checkState = .checking
        checkTask = Task {
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            let client = ServerClient(base: url, key: value, session: api)
            sentTo = (value, ServerAddress.origin(url))
            do {
                let health = try await client.health()
                _ = try await client.currentSession()
                guard !Task.isCancelled else { return }
                checkState = .accepted(modal: health.modalConnected)
            } catch is CancellationError { return } catch {
                guard !Task.isCancelled else { return }
                checkState = .failed((error as? ServerError)?.status == 0 ? "Your server can’t be reached. Check the address and that it’s running." : error.localizedDescription)
            }
        }
    }
    /// A key that was sent belongs to the origin (scheme, host and port) it was sent to: an address elsewhere clears the
    /// key field, so it is never sent there. A key typed or pasted for the new address is the speaker's choice.
    private func keepKeyToItsOrigin() {
        guard !key.isEmpty, let sentTo, key == sentTo.key else { return }
        let here = (try? ServerAddress.parse(address)).flatMap(ServerAddress.origin)
        if here == nil || here != sentTo.origin { key = "" }
    }
    /// The address of the server Fennec's session is on, when connecting to the accepted one would leave it behind:
    /// that server's response would end it here, its uploads and what isn't collected yet with it.
    var sessionElsewhere: String? {
        guard known != nil, let there = card?.server, let url = try? ServerAddress.parse(address),
              (try? ServerAddress.parse(there)).flatMap(ServerAddress.origin) != ServerAddress.origin(url) else { return nil }
        return there
    }
    /// Connect: the fields the server accepted (any edit checks them again) are saved, the key in the Keychain, and the
    /// session is read at once.
    func connect() {
        guard case .accepted = checkState, let url = try? ServerAddress.parse(address) else { return }
        do { try writeKey(Self.keyAccount, key.trimmingCharacters(in: .whitespacesAndNewlines)) } catch { checkState = .failed(error.localizedDescription); return }
        defaults.set(url.absoluteString, forKey: DefaultsKey.serverURL)
        client = ServerClient(base: url, key: key.trimmingCharacters(in: .whitespacesAndNewlines), session: api)
        Task { await refresh() }
    }
    /// Disconnect: the key leaves the Keychain and the address the preferences, and nothing more is sent or pulled; work
    /// still running stops. The session, its uploads, its fixes and the speaker's models stay, on the server and here, so
    /// connecting again carries on with it, downloads too.
    func disconnect() {
        do { try writeKey(Self.keyAccount, "") } catch { trouble = error.localizedDescription; return }
        defaults.removeObject(forKey: DefaultsKey.serverURL); client = nil
        for task in [checkTask, sendTask, refreshTask] + Array(fetches.values) { task?.cancel() }
        checkTask = nil; sendTask = nil; refreshTask = nil; preparing = false; stopUploads()
        key = ""; checkState = nil; trouble = nil; elsewhere = nil; progress = [:]; dictation.serverExpiring = nil; updateSuggestion()
    }

    // MARK: Start and send

    /// What Start would send, read from Dictations: how many and how long.
    var sendable: (count: Int, seconds: Double) {
        let takes = dictation.history.filter { $0.trains || $0.toCheck == .rewrote || $0.toCheck == .recovered }
        return (takes.count, takes.reduce(0) { $0 + $1.duration })
    }
    /// A session is active: started (Preparing included) and not over.
    var active: Bool { known != nil || clientID != nil }
    /// Sending started and isn't finished.
    var sending: Bool { known != nil && total > arrived }

    /// Start training on your server: the card appears at once, Preparing, under the send's `client_id`; then the send.
    func startSession() {
        guard let client, !active, elsewhere == nil else { return }
        let id = UUID().uuidString.lowercased()
        do { try store.startSession(id, server: client.base.absoluteString) } catch { trouble = error.localizedDescription; return }
        clientID = id
        loadCards(); updateSuggestion()
        send()
    }
    /// The send: the session's manifest from the store (audio made for any take without it), the session opened, then
    /// the takes uploaded. A send started before (its `client_id` kept) carries on.
    func send() {
        guard sendTask == nil, let client, let id = clientID else { return }
        trouble = nil; preparing = true; paused = false
        sendTask = Task {
            defer { preparing = false; sendTask = nil }
            do {
                var takes = try store.sessionTakes()
                for take in takes where take.audio == nil {
                    if let recording = dictation.history.first(where: { $0.id == take.id }) { _ = try? await dictation.prepare(recording) }
                }
                if takes.contains(where: { $0.audio == nil }) { takes = try store.sessionTakes() }
                // An earlier send whose reply was lost opened a session with the uploads saved then: carry on with it.
                if try store.sessionUploads().uploads.isEmpty == false, let current = try await client.currentSession(), current.clientId == id {
                    return adopt(current)
                }
                let root = store.root, snapshot = takes
                let built = try await Task.detached(priority: .userInitiated) { try SessionManifest.build(snapshot, root: root, clientID: id) }.value
                try store.prepareSession(built.uploads)
                // Disconnected meanwhile: nothing is sent.
                try Task.checkCancellation()
                // The same `client_id` again answers the session it opened.
                var opened = try await client.open(manifest: built.body)
                if opened == nil {
                    guard let current = try await client.currentSession(), current.clientId == id else {
                        // Someone else's session: this start never opens, and its card goes.
                        forgetStart()
                        await refresh()
                        throw FennecError("Your server already has a session. Finish or delete it on its page first.")
                    }
                    opened = current
                }
                if let opened { adopt(opened) }
            } catch is CancellationError {} catch { trouble = error.localizedDescription }
        }
    }
    /// The session opened for the uploads saved: they are its, its card takes its ID, and sending starts.
    private func adopt(_ opened: ServerSession) {
        do {
            try store.adoptSession(opened.id)
            if let clientID { try store.openedSession(clientID, as: opened.id) }
        } catch { trouble = error.localizedDescription; return }
        known = opened.id; session = opened
        if let local = try? store.sessionUploads() { total = local.uploads.count; arrived = local.uploads.count { $0.arrived } }
        loadCards(); upload()
    }
    /// Sends the takes that haven't arrived, a few at a time; each is marked as it arrives, so leaving, a lost server or
    /// quitting continues where it stopped. A lost server is tried again every 30 seconds.
    func upload() {
        guard uploadTask == nil, !paused, let client else { return }
        retryTask?.cancel(); retryTask = nil
        uploadTask = Task {
            await sendTakes(client)
            uploadTask = nil
        }
    }
    private func sendTakes(_ client: ServerClient) async {
        await withdraw(client)
        guard let local = try? store.sessionUploads(), local.session != nil else { return }
        total = local.uploads.count; arrived = local.uploads.count { $0.arrived }
        var waiting: [(SessionUpload, URL)] = []
        for take in local.uploads.reversed() where !take.arrived {
            guard let file = try? store.url(for: take.path) else { trouble = "A dictation’s audio is missing, so it can’t be sent."; return }
            waiting.append((take, file))
        }
        guard !waiting.isEmpty else { Task { await refresh() }; return }
        trouble = nil
        let transfers = self.transfers
        var failure: Error?
        await withTaskGroup(of: (String, Error?).self) { group in
            func next() {
                guard let (take, file) = waiting.popLast() else { return }
                group.addTask {
                    do { try await client.upload(take, file: file, uploads: transfers); return (take.id, nil) } catch { return (take.id, error) }
                }
            }
            for _ in 0..<Self.parallel { next() }
            for await (id, error) in group {
                if let error { failure = failure ?? error; group.cancelAll(); continue }
                if (try? store.markArrived(id)) != nil { arrived += 1 }
                if failure == nil, !Task.isCancelled { next() }
            }
        }
        guard !Task.isCancelled, !paused else { return }
        if let failure {
            if failure is CancellationError { return }
            trouble = failure.localizedDescription
            if (failure as? ServerError)?.unreachable == true {
                retryTask = Task { [weak self] in try? await Task.sleep(for: Self.retry); if !Task.isCancelled { self?.upload() } }
            }
            return
        }
        Task { await refresh() }
    }
    /// Pause: stops sending and keeps the place.
    func pause() { paused = true; stopUploads() }
    private func stopUploads() { uploadTask?.cancel(); uploadTask = nil; retryTask?.cancel(); retryTask = nil }
    func resume() { paused = false; trouble = nil; upload() }
    /// Cancel on a start that never opened: its card goes, and Start is free again. Nothing reached the server.
    func cancelStart() {
        guard known == nil, clientID != nil else { return }
        sendTask?.cancel(); sendTask = nil; preparing = false; trouble = nil
        forgetStart()
    }
    /// A start that never opened: its uploads, card and `client_id` go.
    private func forgetStart() {
        if let id = clientID { try? store.prepareSession([]); try? store.dropSession(id) }
        clientID = nil; loadCards(); updateSuggestion()
    }
    /// Try again: the failed call, at once.
    func tryAgain() {
        trouble = nil
        if known == nil, clientID != nil { send() } else if sending { resume() } else { Task { await refresh() } }
    }

    // MARK: The session

    /// Opens the session's page (or the one started elsewhere) in the browser, signed in by a fresh one-time link.
    func openPage() {
        guard let client else { return }
        Task {
            do { openURL(try await client.webLink()) } catch { trouble = error.localizedDescription }
        }
    }
    /// Reads the session, sends what is left, pulls fixes, lists the models and continues the speaker's downloads. A
    /// session gone from the server is over; one Fennec didn't start is shown, never collected.
    /// `fresh`, after a change: a read already on its way may have started before it, so it is waited for and Fennec
    /// reads again.
    func refresh(fresh: Bool = false) async {
        while let refreshTask {
            await refreshTask.value
            if !fresh { return }
        }
        guard let client else { return }
        // The read lets itself go as it ends, so no refresh after it joins a finished one; one Disconnect cancelled may
        // already have been replaced.
        let task = Task { await read(client); if !Task.isCancelled { refreshTask = nil } }
        refreshTask = task
        await task.value
    }
    private func read(_ client: ServerClient) async {
        defer { if !Task.isCancelled { dictation.serverExpiring = session?.expiresSoon() == true ? session?.expiry : nil; updateSuggestion() } }
        do {
            // A session being deleted is over: nothing more can be sent to it or collected from it, and it is never
            // taken for Fennec's own. Its last record stays on the server until its upload links expire.
            let before = known
            let current = try await client.currentSession().flatMap { $0.state == "deleting" ? nil : $0 }
            // A send opened the session while this read was on its way: what it saw is older than that.
            guard known == before else { return }
            if trouble == ServerError.offlineMessage { trouble = nil }
            if known == nil, let current, let pending = clientID, current.clientId == pending, (try? store.sessionUploads().uploads.isEmpty) == false {
                // Opened by a send whose reply was lost.
                adopt(current)
            }
            guard let current, current.id == known else {
                if known != nil { end(client) }
                session = nil
                // Only its own: a session this Fennec didn't start is someone else's.
                elsewhere = current.flatMap { $0.clientId != nil && $0.clientId == clientID ? nil : $0 }
                // A start that never opened (Fennec quit or disconnected while it was prepared) carries on.
                if known == nil, clientID != nil, sendTask == nil { send() }
                return
            }
            elsewhere = nil; session = current
            // A session open when this build first ran has no card yet.
            if !cards.contains(where: { $0.id == current.id }) { try? store.startSession(current.id, server: client.base.absoluteString, started: current.createdAt) }
            try? store.sawSession(current.id, arrived: current.takes.arrived, total: current.takes.sent, uncollected: current.uncollected > 0, expires: current.expiresAt,
                                  state: current.state == "finished" ? "finished" : nil)
            loadCards()
            await withdraw(client)
            if sending, !paused { upload() }
            await pull(client, session: current.id)
            await listModels(client, session: current.id)
        } catch is CancellationError {} catch {
            if !Task.isCancelled { trouble = error.localizedDescription }
        }
    }
    /// Is the card's session still the server's? Finish, Delete now and Collect now ask first; when it
    /// isn't, the read that follows makes the card a past one, and nothing is sent.
    private func ours(_ client: ServerClient) async -> Bool {
        guard let known, let current = try? await client.currentSession(), current.id == known, current.state != "deleting" else {
            await refresh()
            return false
        }
        return true
    }
    /// The server no longer has the session Fennec sent: its card becomes a past one, with how it ended (from the state
    /// its card kept, so a relaunch in between changes nothing); its uploads, send and partial model downloads are
    /// forgotten. Dictations and the fixes saved stay.
    private func end(_ client: ServerClient) {
        guard let id = known else { return }
        // The card as stored: Finish and Delete now note the state there just before the read that ends it.
        let last = session, card = (try? store.sessionCards())?.first { $0.id == id }
        stopUploads()
        for fetch in fetches.values { fetch.cancel() }
        let there = (card?.server).flatMap { try? ServerAddress.parse($0) }.flatMap(ServerAddress.origin)
        let expiry = last?.expiry ?? card?.expiry
        // The server deletes a finished session once Fennec has everything, before its deadline: Finished, collected.
        let finished = card?.state == "finished" && expiry.map { $0 > Date() } != false
        let ending = card?.state == "deleting" ? "deleted"
            : there != nil && there != ServerAddress.origin(client.base) ? "elsewhere"
            : finished ? "finished" : expiry.map { $0 < Date() } == true ? "expired" : "ended"
        try? store.forgetSession(collected: finished)
        // What Fennec sent itself is what the card keeps; the server's count when it sent nothing (a session it adopted).
        let uncollected = !finished && ((last?.uncollected ?? 0) > 0 || card?.uncollected == true || !((try? store.unconfirmedChanges(session: id)) ?? []).isEmpty)
        try? store.sawSession(id, arrived: total > 0 ? arrived : card?.arrived ?? 0, total: total > 0 ? total : card?.total ?? 0, uncollected: uncollected)
        try? store.endSession(id, ending: ending)
        dictation.compareHeldout() // models that will never get a list may now be compared by the trainer's rule
        // A download still finishing (its import may be moving files) keeps its folder.
        let busy = Set(fetches.keys.map { folder(for: $0).lastPathComponent })
        let folders = (try? FileManager.default.contentsOfDirectory(at: dictation.models.root, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where folder.lastPathComponent.hasPrefix(".server-") && !busy.contains(folder.lastPathComponent) { try? FileManager.default.removeItem(at: folder) }
        known = nil; clientID = nil; session = nil; models = []; wanted = [:]; collected = [:]; progress = [:]; modelErrors = [:]
        fixes = (0, 0); trouble = nil; paused = false; total = 0; arrived = 0
        loadCards()
    }
    /// Withdraws the sent takes deleted in Fennec since; one the server can't drop any more is let go quietly.
    private func withdraw(_ client: ServerClient) async {
        for id in (try? store.withdrawals()) ?? [] {
            do { try await client.withdraw(take: id); try store.markWithdrawn(id) } catch { return }
        }
    }
    /// Pulls every pending change and saves each into its dictation before confirming it. Changes saved earlier but not
    /// yet confirmed go first, so a newer change is made against them. Text comes before use and reviewed, so a fix
    /// approved on the web is remembered as reviewed. A change received again after a lost confirmation is saved already
    /// and is confirmed again, with the same answer.
    private func pull(_ client: ServerClient, session id: String) async {
        do {
            try await confirm(client, store.unconfirmedChanges(session: id))
            let order = ["text": 0, "use": 1, "reviewed": 2]
            let changes = try await client.changes().enumerated().sorted { (order[$0.element.kind] ?? 3, $0.offset) < (order[$1.element.kind] ?? 3, $1.offset) }.map(\.element)
            var applied: [String] = []
            for change in changes where try store.apply(change, session: id) { applied.append(change.id) }
            if !changes.isEmpty { dictation.refreshHistory() }
            try await confirm(client, applied)
        } catch is CancellationError {} catch { trouble = error.localizedDescription }
        if let saved = try? store.savedChanges(session: id) { fixes = (saved.fixes, saved.replaced) }
    }
    private func confirm(_ client: ServerClient, _ ids: [String]) async throws {
        let answers = try store.answers(ids)
        guard !answers.isEmpty else { return }
        try await client.confirm(answers); try store.markConfirmed(answers.map(\.id))
    }
    /// Lists the session's models, confirms the ones Fennec is done with, and continues the speaker's downloads.
    private func listModels(_ client: ServerClient, session id: String) async {
        do {
            models = try await client.models()
            wanted = try store.wantedModels(session: id)
            noteCollected()
            for model in models {
                do { try heldout(model) } catch { trouble = error.localizedDescription; continue }
                // An imported model waits for its held-out takes, saved: confirming lets the server delete the session.
                guard let collected = try store.collectedModel(model.id), !collected.confirmed, !collected.imported || model.heldoutTakes != nil else { continue }
                try await client.confirm(model: model.id); try store.markModelConfirmed(model.id)
                if collected.imported { dictation.compareHeldout() }
            }
            for model in models where wanted[model.id] == false && modelErrors[model.id] == nil { download(model) }
        } catch is CancellationError {} catch { trouble = error.localizedDescription }
    }

    /// A model of this session in Fennec is compared on the session's held-out dictations, once the server knows them.
    private func heldout(_ model: ServerModel) throws {
        guard let ids = model.heldoutTakes, let catalog = try catalogID(model), dictation.models.catalog.contains(where: { $0.id == catalog }) else { return }
        if try store.noteHeldoutList(model.id, catalogID: catalog, recordings: ids) > 0 { dictation.compareHeldout() }
    }
    /// What a server's model was imported as. For one imported before Fennec kept that, the one package with the name
    /// it was imported under and the same files, noted from then on; none when that isn't exactly one.
    private func catalogID(_ model: ServerModel) throws -> String? {
        if let id = try store.modelCatalogID(model.id) { return id }
        guard let collected = try store.collectedModel(model.id), collected.imported else { return nil }
        let files = model.manifest.files.map(\.sha256)
        let matches = dictation.models.packages.filter { $0.0.name == collected.name && $0.0.files.map(\.sha256) == files }
        guard matches.count == 1 else { return nil }
        let id = "imported:" + matches[0].1.lastPathComponent
        try store.setModelCatalogID(model.id, id)
        return id
    }
    /// Confirms an imported model once its held-out takes are known, reading the models again first, so takes that
    /// arrived during a long download are noted before the server may delete the session. While they are unknown the
    /// model stays unconfirmed, and a later refresh confirms it.
    private func confirmImported(_ client: ServerClient, _ id: String) async throws {
        guard let fresh = try await client.models().first(where: { $0.id == id }), fresh.heldoutTakes != nil else { return }
        try heldout(fresh)
        try await client.confirm(model: id); try store.markModelConfirmed(id)
        dictation.compareHeldout() // with no list, Fennec works them out now that it no longer waits
    }

    // MARK: Models

    /// What the store has of the listed models, read again after each import or decline.
    private func noteCollected() { collected = (try? store.collectedModels(models.map(\.id))) ?? collected }
    /// A model's state on the card.
    func isImported(_ model: ServerModel) -> Bool { collected[model.id]?.imported == true }
    /// Declined at Finish: Fennec won't download it.
    func isDeclined(_ model: ServerModel) -> Bool { collected[model.id]?.imported == false }
    /// Neither in Fennec, nor the speaker's, nor declined: Download is still to choose.
    func isOpen(_ model: ServerModel) -> Bool { !isImported(model) && wanted[model.id] == nil && !isDeclined(model) }
    /// The bytes a stopped download already has.
    func partial(_ model: ServerModel) -> Int64 { max(0, model.bytes - RangeDownload.remaining(model.manifest.files, in: folder(for: model.id))) }
    /// Download: the model becomes the speaker's (the server refuses a download for a session it no longer has).
    func choose(_ model: ServerModel) {
        guard let id = known else { return }
        modelErrors[model.id] = nil
        do { try store.wantModel(model.id, session: id); wanted[model.id] = false } catch { modelErrors[model.id] = error.localizedDescription; return }
        download(model); updateSuggestion()
    }
    /// Cancel: the download stops, keeping what arrived; Download continues it.
    func cancelDownload(_ model: ServerModel) {
        try? store.stopModel(model.id); wanted[model.id] = true
        fetches[model.id]?.cancel()
    }
    /// Downloads a model's files with fresh links (continuing a partial download), writes its package from the manifest
    /// (under the next free name when its name is taken), imports it as Import a trained model… does, and tells the server.
    func download(_ model: ServerModel) {
        guard fetches[model.id] == nil, !isImported(model), let client, let id = known else { return }
        let folder = folder(for: model.id)
        // Only the bytes still to come: a partial download continues.
        let needed = RangeDownload.remaining(model.manifest.files, in: folder)
        dictation.models.refreshDisk()
        if let free = dictation.models.availableDisk, free < needed {
            modelErrors[model.id] = "Not enough disk space: \(bytes(needed)) needed, \(bytes(free)) free."
            return
        }
        modelErrors[model.id] = nil
        // Imported before Fennec could note it (it quit in between): the same package is in Models already.
        if let same = dictation.models.packages.first(where: { $0.0.files.map(\.sha256) == model.manifest.files.map(\.sha256) && $0.0.base == model.manifest.base }),
           let added = dictation.models.catalog.first(where: { $0.id == "imported:" + same.1.lastPathComponent }) {
            do { try store.recordModel(model.id, session: id, name: added.name, imported: true, catalogID: added.id) } catch { modelErrors[model.id] = error.localizedDescription; return }
            noteCollected()
            // Confirmed only once the server heard it; otherwise the next refresh tells it.
            Task { try? await confirmImported(client, model.id) }
            return
        }
        progress[model.id] = 0
        let total = Double(max(1, model.bytes)), configuration = downloads
        fetches[model.id] = Task {
            do {
                let files = try await client.download(model)
                try await RangeDownload.fetch(files, into: folder, session: configuration) { done in
                    Task { @MainActor in if self.fetches[model.id] != nil { self.progress[model.id] = Double(done) / total } }
                }
                try Task.checkCancellation()
                try freeName(model).write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
                let added = try await dictation.models.add(folder, move: true)
                try? FileManager.default.removeItem(at: folder)
                try store.recordModel(model.id, session: id, name: added.name, imported: true, catalogID: added.id)
                noteCollected()
                try await confirmImported(client, model.id)
            } catch is CancellationError {} catch let error as URLError where error.code == .cancelled {} catch {
                modelErrors[model.id] = error.localizedDescription
            }
            fetches[model.id] = nil; progress[model.id] = nil; updateSuggestion()
            // Its session ended meanwhile: what arrived goes, as the session's other partial downloads did.
            if known != id { try? FileManager.default.removeItem(at: folder); loadCards() }
        }
    }
    /// The manifest as the server sent it, or, when Models has its name already (every session numbers its own runs),
    /// with the next free one: "whisper v1 (2)".
    private func freeName(_ model: ServerModel) throws -> Data {
        let taken = Set((dictation.models.packages.map(\.0.name) + dictation.models.catalog.map(\.name)).map { $0.lowercased() })
        guard taken.contains(model.manifest.name.lowercased()), var json = try JSONSerialization.jsonObject(with: model.manifestJSON) as? [String: Any] else { return model.manifestJSON }
        json["name"] = (2...).lazy.map { "\(model.manifest.name) (\($0))" }.first { !taken.contains($0.lowercased()) }
        return try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    }
    /// Where a model of the server is downloaded before it is imported.
    private func folder(for id: String) -> URL {
        dictation.models.root.appendingPathComponent(".server-" + String(id.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }.prefix(64)))
    }
    /// Turn on, on a model row or a past session's line.
    func turnOn(_ id: String) {
        if let model = dictation.models.catalog.first(where: { $0.id == id }) { dictation.models.setEnabled(model, true) }
    }

    // MARK: The end

    /// Collect now: fixes now, and every model not yet in Fennec, which becomes the speaker's.
    func collect() {
        guard let client else { return }
        Task {
            guard await ours(client) else { return }
            await refresh()
            for model in models where !isImported(model) && !isDeclined(model) { choose(model) }
        }
    }
    /// The models Finish loses: not in Fennec and not the speaker's.
    var lost: [ServerModel] { models.filter(isOpen) }
    /// Finish: the models that aren't the speaker's are declined, then the server is told; it deletes the session once
    /// Fennec has collected everything.
    func finish() {
        guard let client, let id = known else { return }
        Task {
            guard await ours(client) else { return }
            do {
                for model in lost {
                    // Chosen for download while Finish was on its way: it stays the speaker's.
                    guard isOpen(model) else { continue }
                    try store.recordModel(model.id, session: id, name: model.name, imported: false)
                    try await client.confirm(model: model.id); try store.markModelConfirmed(model.id)
                }
                noteCollected()
                try await client.finish()
                try store.setSessionState(id, "finished")
            } catch { trouble = error.localizedDescription }
            await refresh(fresh: true)
        }
    }
    /// Delete now: the server deletes the session at once; what isn't in Fennec yet is lost.
    func deleteNow() {
        guard let client, let id = known else { return }
        Task {
            guard await ours(client) else { return }
            do { try await client.deleteSession(); try store.setSessionState(id, "deleting") } catch { trouble = error.localizedDescription; return }
            await refresh(fresh: true)
        }
    }

    // MARK: Cards and Home

    func loadCards() { if let fresh = try? store.sessionCards(), fresh != cards { cards = fresh } }
    /// Training is showing: the session is read every 15 seconds, so its card follows the page; only once `start()` ran.
    func watching(_ on: Bool) {
        watchingTask?.cancel(); watchingTask = nil
        guard on, watchTask != nil else { return }
        watchingTask = Task { [weak self] in
            while !Task.isCancelled { await self?.refresh(); try? await Task.sleep(for: Self.watching) }
        }
    }
    /// Home's suggestions: whether a session is active, and, while connected, the newest finished model Fennec doesn't
    /// have and isn't downloading.
    private func updateSuggestion() {
        let ready = client == nil ? nil : models.filter(isOpen).max { $0.createdAt < $1.createdAt }
        dictation.serverSession = .init(active: active, ready: ready.map { ($0.id, $0.name) })
    }
}

extension ServerError { static let offlineMessage = ServerError.offline.message }
