import AppKit
import Combine
import FennecKit

/// Train your own model (spec › Train your own model): Connect, Send, Train on the session's web page, and Collect, with
/// Fennec server (`fennec-server/docs/spec.md`). One lives as long as Fennec: it sends, pulls fixes and watches the
/// session's expiry whether or not its window is open, and closing the window keeps its place. Its state is settable so
/// the gallery can draw each screen; only its own calls change it in the app.
@MainActor
final class Train: ObservableObject {
    enum Step: Int { case connect, send, train, collect }
    enum Check: Equatable { case checking, connected(modal: Bool), failed(String) }
    static let steps = ["Connect", "Send", "Train", "Collect"]
    /// The Keychain account of the server's key.
    static let keyAccount = "fennec-server"
    /// How often fixes are pulled and the session read while Fennec runs, and how long a lost server is waited for.
    static let every = Duration.seconds(300), retry = Duration.seconds(30)
    /// How often the session is read while Train's window is open.
    static let watching = Duration.seconds(15)
    /// Takes sent at once.
    static let parallel = 4

    @Published var step = Step.connect
    // Connect: the fields, checked as they change, and saved once the server accepts them.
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
    /// The server deleted the session Fennec had: Done.
    @Published var gone = false
    /// It was finished first, rather than deleted by expiry or on its page.
    @Published var finished = false
    // Collect
    @Published var saved = 0
    @Published var conflicts: [ServerConflict] = []
    @Published var models: [ServerModel] = []
    /// Models ticked to download.
    @Published var chosen = Set<String>()
    @Published var progress: [String: Double] = [:]
    @Published var modelErrors: [String: String] = [:]
    /// Models of this session in Fennec, by the server's ID.
    @Published var imported: [String: Model] = [:]
    /// Which text is right?
    @Published var choosing = false
    @Published var conflictIndex = 0

    let dictation: Dictation
    /// Closes the window.
    var close: () -> Void = {}
    /// Opens the session's page; the tests' own does nothing.
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    private let defaults: UserDefaults
    private let writeKey: (String, String) throws -> Void
    private let api: URLSession
    private let transfers: URLSession
    private let downloads: URLSessionConfiguration
    private var checkTask: Task<Void, Never>?
    private var sendTask: Task<Void, Never>?
    private var uploadTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    private var deletions: AnyCancellable?
    private var refreshing = false
    private var fetches: [String: Task<Void, Never>] = [:]
    var debounce = Duration.milliseconds(400)

    init(dictation: Dictation, defaults: UserDefaults = .standard, writeKey: @escaping (String, String) throws -> Void = { try Keys.set($0, value: $1) },
         api: URLSession = ServerClient.defaultSession, transfers: URLSession = URLSession(configuration: .ephemeral), downloads: URLSessionConfiguration = .ephemeral) {
        self.dictation = dictation; self.defaults = defaults; self.writeKey = writeKey; self.api = api; self.transfers = transfers; self.downloads = downloads
        // A server on this Mac listens here by default (fennec-server/README.md): the field starts with it, never empty.
        address = defaults.string(forKey: DefaultsKey.serverURL) ?? "http://127.0.0.1:3211"
        key = ((try? dictation.readKey(Self.keyAccount)) ?? nil) ?? ""
        if let uploads = try? dictation.store.sessionUploads(), uploads.session != nil { total = uploads.uploads.count; arrived = uploads.uploads.count { $0.arrived } }
        step = client == nil ? .connect : known == nil ? .send : total > arrived ? .send : .train
    }

    /// The saved server, once Connect has checked it.
    var client: ServerClient? {
        guard let text = defaults.string(forKey: DefaultsKey.serverURL), let url = try? ServerAddress.parse(text),
              let key = (try? dictation.readKey(Self.keyAccount)) ?? nil, !key.isEmpty else { return nil }
        return ServerClient(base: url, key: key, session: api)
    }
    /// The session Fennec sent, until the server deletes it.
    private var known: String? {
        get { defaults.string(forKey: DefaultsKey.serverSession) }
        set { defaults.set(newValue, forKey: DefaultsKey.serverSession) }
    }
    /// The manifest's `client_id`: made when a send starts and kept until the session ends, so a session opened by a
    /// reply that was lost is still recognised as Fennec's own.
    private var clientID: String? {
        get { defaults.string(forKey: DefaultsKey.serverClient) }
        set { defaults.set(newValue, forKey: DefaultsKey.serverClient) }
    }
    var store: Store { dictation.store }

    /// At launch: sends what is left, pulls fixes and reads the session now and every five minutes; a sent dictation
    /// deleted in Fennec is withdrawn as soon as Dictations reloads. Models of the voice go on with their held-out dictations.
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

    // MARK: Connect

    /// Checks the address and key as they change: the address's form, `/health`, then a call with the key. A pair the
    /// server accepts is saved, the key in the Keychain.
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
            do {
                let health = try await client.health()
                _ = try await client.currentSession()
                guard !Task.isCancelled else { return }
                try writeKey(Self.keyAccount, value)
                defaults.set(url.absoluteString, forKey: DefaultsKey.serverURL)
                checkState = .connected(modal: health.modalConnected)
            } catch is CancellationError { return } catch {
                guard !Task.isCancelled else { return }
                checkState = .failed((error as? ServerError)?.status == 0 ? "Your server can’t be reached. Check the address and that it’s running." : error.localizedDescription)
            }
        }
    }
    /// The saved key belongs to the origin (scheme, host and port) it was saved for: an address elsewhere clears the key
    /// field, so the saved key is never sent there. A key typed or pasted for the new address is the speaker's choice.
    private func keepKeyToItsOrigin() {
        guard !key.isEmpty, let saved = (try? dictation.readKey(Self.keyAccount)) ?? nil, key == saved else { return }
        let here = (try? ServerAddress.parse(address)).flatMap(ServerAddress.origin)
        let there = defaults.string(forKey: DefaultsKey.serverURL).flatMap { try? ServerAddress.parse($0) }.flatMap(ServerAddress.origin)
        if here == nil || here != there { key = "" }
    }
    var connected: Bool { if case .connected = checkState { return true }; return false }
    func connectDone() {
        step = known == nil || total > arrived ? .send : .train
        Task { await refresh() }
    }

    // MARK: Send

    /// What Send sends, read from Dictations: how many and how long.
    var sendable: (count: Int, seconds: Double) {
        let takes = dictation.history.filter { $0.trains || $0.toCheck == .rewrote || $0.toCheck == .recovered }
        return (takes.count, takes.reduce(0) { $0 + $1.duration })
    }
    /// Sending started and isn't finished.
    var sending: Bool { known != nil && total > arrived }

    /// Send: the session's manifest from the store (audio made for any take without it), the session opened, then the
    /// takes uploaded.
    func send() {
        guard sendTask == nil, let client else { return }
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
                if let pending = clientID, try store.sessionUploads().uploads.isEmpty == false, let current = try await client.currentSession(), current.clientId == pending {
                    return adopt(current)
                }
                let id = clientID ?? UUID().uuidString.lowercased()
                clientID = id
                let root = store.root, snapshot = takes
                let built = try await Task.detached(priority: .userInitiated) { try SessionManifest.build(snapshot, root: root, clientID: id) }.value
                try store.prepareSession(built.uploads)
                // The same `client_id` again answers the session it opened.
                var opened = try await client.open(manifest: built.body)
                if opened == nil {
                    guard let current = try await client.currentSession(), current.clientId == id else {
                        throw FennecError("Your server already has a session. Finish or delete it on its page first.")
                    }
                    opened = current
                }
                if let opened { adopt(opened) }
            } catch is CancellationError {} catch { trouble = error.localizedDescription }
        }
    }
    /// The session opened for the uploads saved: they are its, and sending starts.
    private func adopt(_ opened: ServerSession) {
        do { try store.adoptSession(opened.id) } catch { trouble = error.localizedDescription; return }
        known = opened.id; session = opened; gone = false
        if let local = try? store.sessionUploads() { total = local.uploads.count; arrived = local.uploads.count { $0.arrived } }
        upload()
    }
    /// Sends the takes that haven't arrived, a few at a time; each is marked as it arrives, so closing, a lost server or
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
        guard !waiting.isEmpty else { return arrivedAll() }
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
        arrivedAll()
    }
    private func arrivedAll() {
        if step == .send, arrived >= total { step = .train }
        Task { await refresh() }
    }
    /// Pause: stops sending and keeps the place.
    func pause() { paused = true; uploadTask?.cancel(); uploadTask = nil; retryTask?.cancel(); retryTask = nil }
    func resume() { paused = false; trouble = nil; upload() }
    /// Try again: the step's failed call, at once.
    func tryAgain() {
        trouble = nil
        if known == nil { send() } else if sending { resume() } else { Task { await refresh() } }
    }

    // MARK: The session

    /// Opens the session's page in the browser, signed in by a one-time link.
    func openPage() {
        guard let client else { return }
        Task {
            do { openURL(try await client.webLink()) } catch { trouble = error.localizedDescription }
        }
    }
    /// Reads the session, sends what is left, pulls fixes and lists the models. A session gone from the server is over.
    func refresh() async {
        guard !refreshing, let client else { return }
        refreshing = true
        defer { refreshing = false; dictation.serverExpiring = session?.expiresSoon() == true ? session?.expiry : nil }
        do {
            // A session being deleted is over: nothing more can be sent to it or collected from it, and it is never
            // taken for Fennec's own. Its last record stays on the server until its upload links expire.
            let current = try await client.currentSession().flatMap { $0.state == "deleting" ? nil : $0 }
            if trouble == ServerError.offlineMessage { trouble = nil }
            if known == nil, let current, let pending = clientID, current.clientId == pending {
                // Opened by a send whose reply was lost.
                adopt(current)
            }
            guard let current, current.id == known || known == nil && clientID == nil && current.takes.sent > 0 else {
                if known != nil { end() }
                session = nil
                return
            }
            session = current; finished = current.state == "finished"
            if known == nil {
                // A session this Fennec didn't open (sent from another copy of its data): fixes and models still come back.
                known = current.id
            }
            await withdraw(client)
            if sending, !paused { upload() }
            await pull(client, session: current.id)
            await listModels(client, session: current.id)
        } catch is CancellationError {} catch {
            trouble = error.localizedDescription
        }
    }
    /// The server no longer has the session Fennec sent (finished and collected, expired, or deleted on its page): its
    /// uploads, send and partial model downloads are forgotten, and Done says so. Dictations, saved fixes and the
    /// choices still to make stay.
    private func end() {
        finished = finished || session?.state == "finished"
        uploadTask?.cancel(); uploadTask = nil; retryTask?.cancel(); retryTask = nil
        for fetch in fetches.values { fetch.cancel() }
        // Finished (read-only from then on) with no fix left to collect at the last read: Fennec has every fix.
        try? store.forgetSession(collected: session?.state == "finished" && session?.changesUnconfirmed == 0); clientID = nil
        dictation.compareHeldout() // models that will never get a list may now be compared by the trainer's rule
        // A download still finishing (its import may be moving files) keeps its folder.
        let busy = Set(fetches.keys.map { folder(for: $0).lastPathComponent })
        let folders = (try? FileManager.default.contentsOfDirectory(at: dictation.models.root, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where folder.lastPathComponent.hasPrefix(".server-") && !busy.contains(folder.lastPathComponent) { try? FileManager.default.removeItem(at: folder) }
        gone = true; trouble = nil; paused = false; total = 0; arrived = 0; step = .collect
    }
    /// Withdraws the sent takes deleted in Fennec since; one the server can't drop any more is let go quietly.
    private func withdraw(_ client: ServerClient) async {
        for id in (try? store.withdrawals()) ?? [] {
            do { try await client.withdraw(take: id); try store.markWithdrawn(id) } catch { return }
        }
    }
    /// Pulls every pending change and applies each before confirming it. Changes saved earlier but not yet confirmed
    /// go first, so a newer change is made against them. Text comes before use and reviewed, so a fix approved on the
    /// web is remembered as reviewed. A change received again after a lost confirmation is saved already and is
    /// confirmed again, with the same answer.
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
        saved = (try? store.savedChanges(session: id)) ?? saved
        conflicts = (try? store.conflicts()) ?? conflicts
    }
    private func confirm(_ client: ServerClient, _ ids: [String]) async throws {
        let answers = try store.answers(ids)
        guard !answers.isEmpty else { return }
        try await client.confirm(answers); try store.markConfirmed(answers.map(\.id))
    }
    private func listModels(_ client: ServerClient, session id: String) async {
        do {
            models = try await client.models()
            for model in models {
                do { try heldout(model) } catch { trouble = error.localizedDescription; continue }
                // An imported model waits for its held-out takes, saved: confirming lets the server delete the session.
                guard let collected = try store.collectedModel(model.id), !collected.confirmed, !collected.imported || model.heldoutTakes != nil else { continue }
                try await client.confirm(model: model.id); try store.markModelConfirmed(model.id)
                if collected.imported { dictation.compareHeldout() }
            }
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

    // MARK: Collect

    /// Collect now: fixes now, and every ticked model not yet in Fennec.
    func collect() {
        Task {
            await refresh()
            for model in models where chosen.contains(model.id) { download(model) }
        }
    }
    /// A model's state in the table.
    func isImported(_ model: ServerModel) -> Bool { imported[model.id] != nil || (try? store.collectedModel(model.id))?.imported == true }
    /// Ticking a model downloads it; unticking stops its download, keeping what arrived.
    func toggle(_ model: ServerModel) {
        if chosen.remove(model.id) != nil { fetches[model.id]?.cancel() } else { chosen.insert(model.id); download(model) }
    }
    /// Downloads a model's files with fresh links (continuing a partial download), writes its package from the manifest,
    /// imports it as Import a trained model… does, and tells the server.
    func download(_ model: ServerModel) {
        guard fetches[model.id] == nil, !isImported(model), let client, let id = session?.id ?? known else { return }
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
        if let same = dictation.models.packages.first(where: { $0.0.name == model.manifest.name && $0.0.files.map(\.sha256) == model.manifest.files.map(\.sha256) }),
           let added = dictation.models.catalog.first(where: { $0.id == "imported:" + same.1.lastPathComponent }) {
            do { try store.recordModel(model.id, session: id, name: added.name, imported: true, catalogID: added.id) } catch { modelErrors[model.id] = error.localizedDescription; return }
            imported[model.id] = added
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
                try model.manifestJSON.write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
                let added = try await dictation.models.add(folder, move: true)
                try? FileManager.default.removeItem(at: folder)
                try store.recordModel(model.id, session: id, name: added.name, imported: true, catalogID: added.id)
                imported[model.id] = added
                try await confirmImported(client, model.id)
            } catch is CancellationError {} catch let error as URLError where error.code == .cancelled {} catch {
                modelErrors[model.id] = error.localizedDescription
            }
            fetches[model.id] = nil; progress[model.id] = nil
        }
    }
    /// Where a model of the server is downloaded before it is imported.
    private func folder(for id: String) -> URL {
        dictation.models.root.appendingPathComponent(".server-" + String(id.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }.prefix(64)))
    }
    func cancelDownload(_ model: ServerModel) { chosen.remove(model.id); fetches[model.id]?.cancel() }

    /// The models Finish loses: not in Fennec and not being downloaded.
    var lost: [ServerModel] { models.filter { !isImported($0) && !chosen.contains($0.id) } }
    /// Finish: the models not chosen are declined, then the server is told; it deletes the session once Fennec has
    /// collected everything.
    func finish() {
        guard let client, let id = session?.id else { return }
        Task {
            do {
                for model in lost where (try store.collectedModel(model.id)) == nil {
                    try store.recordModel(model.id, session: id, name: model.name, imported: false)
                    try await client.confirm(model: model.id); try store.markModelConfirmed(model.id)
                }
                try await client.finish()
                // The server may start deleting at once, so the next read never sees it finished.
                finished = true
            } catch { trouble = error.localizedDescription }
            await refresh()
        }
    }

    // MARK: Which text is right?

    var conflict: ServerConflict? { conflicts.indices.contains(conflictIndex) ? conflicts[conflictIndex] : nil }
    func choose() { conflictIndex = 0; choosing = !conflicts.isEmpty }
    /// Keep Fennec's text (nil), take the web's, or save an edited one, for the conflict the speaker saw; the change is
    /// confirmed and the next one shows. A choice made on a question already answered (a key pressed again before the
    /// window showed the next one) changes nothing: it never lands on another dictation.
    func resolve(_ conflict: ServerConflict, text: String?) {
        guard conflicts.contains(conflict) else { return }
        do { try store.resolve(conflict, text: text) } catch { trouble = error.localizedDescription; return }
        conflicts = (try? store.conflicts()) ?? []
        dictation.refreshHistory()
        if let id = session?.id { saved = (try? store.savedChanges(session: id)) ?? saved }
        if conflictIndex >= conflicts.count { choosing = false; conflictIndex = 0 }
        if let client, let id = session?.id {
            Task {
                do { try await confirm(client, store.unconfirmedChanges(session: id)) } catch { trouble = error.localizedDescription }
            }
        }
    }
    /// Later: Fennec's text stays, and the question waits for the next time.
    func later() {
        if conflictIndex + 1 < conflicts.count { conflictIndex += 1 } else { choosing = false; conflictIndex = 0 }
    }

    // MARK: Done

    /// The imported models not yet listening, for Done's Turn on.
    var toTurnOn: Model? { imported.values.sorted { $0.name < $1.name }.first { !dictation.models.enabled.contains($0.id) } }
    /// Done: the next Train starts again from Send.
    func done(turnOn: Bool = false) {
        if turnOn, let model = toTurnOn { dictation.models.setEnabled(model, true) }
        known = nil; clientID = nil; gone = false; finished = false; session = nil; models = []; imported = [:]; chosen = []; saved = 0; total = 0; arrived = 0
        step = .send; close()
    }
}

extension ServerError { static let offlineMessage = ServerError.offline.message }
