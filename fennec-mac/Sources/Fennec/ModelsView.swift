import AppKit
import Charts
import FennecKit
import SwiftUI

/// Models (spec › Models): who listens, how well each hears this speaker, who combines, and the speaker's own model, in
/// one table or one chart. Tune… opens Tune and Train your own model… its wizard; Export for training… and Import a trained
/// model… are fennec-trainer's command-line way.
struct ModelsView: View {
    @ObservedObject var dictation: Dictation
    @ObservedObject var models: Models
    @State var chart = false
    @State var selected: String?
    @State var cloudOpen = false
    @State var localOpen = false
    @State private var cloudAll = false
    @State private var localAll = false
    @State private var search = ""
    /// The speaker's dictations, or on a new install, until one is scored, the voice test's phrases.
    @State private var scoredOn = TestSet.dictationsID
    @State private var fair: [String: Score] = [:]
    @State private var heard: [String: Score] = [:]
    /// For each of the speaker's own models with held-out dictations, not in use: the models in use on the same dictations.
    @State private var against: [String: [String: Score]] = [:]
    @State private var cost: Double?
    @State private var editingPrompt = false
    @State private var removing: Model?
    @State private var error: String?
    @AppStorage(DefaultsKey.combining) private var combining = "openai"

    private var paused: Bool { dictation.key == .rejected || dictation.key == .noCredit }
    /// The speaker's model is scored on dictations after it was made, and on those held out from its training.
    private var since: [String: String] { scoredOn == TestSet.dictationsID ? models.own.mapValues(\.created_at) : [:] }
    private var inUse: [Model] { models.active }
    private func matches(_ model: Model) -> Bool { search.isEmpty || "\(model.name) \(model.labName)".localizedCaseInsensitiveContains(search) }
    private var cloudOff: [Model] {
        models.visibleCatalog.filter { $0.isCloud && !models.enabled.contains($0.id) }.sorted { rank($0) < rank($1) }
    }
    /// Downloaded first, then the fewest words wrong.
    private var localOff: [Model] {
        models.catalog.filter { $0.isLocal && !models.enabled.contains($0.id) && ($0.isOwn || models.visibleCatalog.contains($0)) }
            .sorted { (models.installed($0) ? 0 : 1, rank($0).0, rank($0).1) < (models.installed($1) ? 0 : 1, rank($1).0, rank($1).1) }
    }
    private func rank(_ model: Model) -> (Double, String) { (heard[model.id]?.wer ?? .infinity, model.name) }
    private func runs(_ model: Model) -> Bool { models.limitations(model).isEmpty || models.installed(model) }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: Spacing.s) {
                Text("Models").font(.windowTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Export for training…") { do { try exportForTraining(dictation.store) } catch { self.error = error.localizedDescription } }.buttonStyle(FennecButtonStyle())
                Button("Import a trained model…", action: importModel).buttonStyle(FennecButtonStyle()).disabled(models.importing)
                Button("Train your own model…") { Navigate.to(.train) }.buttonStyle(FennecButtonStyle())
                Button("Tune…") { Navigate.to(.tune) }.buttonStyle(FennecButtonStyle(dictation.history.contains(where: \.scores) ? .primary : .secondary))
            }
            if dictation.key == .rejected {
                NextCard(kicker: nil, line: "OpenRouter didn’t accept your key", info: "Only models on this Mac can listen. Your choices are kept and come back with a working key.",
                         action: "Replace the key…") { Navigate.show(.keys) }
            }
            tools
            if !models.notice.isEmpty { StatusLine(kind: .warning, text: models.notice).font(.system(size: 13)) }
            if chart { ModelsChart(points: points, combined: combinedPoint).frame(maxWidth: .infinity, maxHeight: .infinity) } else { table }
        }
        .padding(.horizontal, Spacing.xl).padding(.top, Spacing.l)
        .onAppear(perform: load)
        .onReceive(dictation.$history) { _ in load() }
        .onChange(of: models.enabled) { _, _ in load() }
        .onChange(of: combining) { _, _ in load() }
        .onChange(of: search) { _, value in if !value.isEmpty { cloudOpen = true; localOpen = true } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in models.refreshDisk() }
        .sheet(isPresented: $editingPrompt) { PromptEditor(root: dictation.store.root) }
        .confirmationDialog(removing.map { $0.isOwn ? "Remove \($0.name)?" : "Remove the download of \($0.name)?" } ?? "",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { model in
            Button("Remove", role: .destructive) {
                models.remove(model) { if model.isOwn { try? dictation.store.forgetHeldout(model: model.id) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { model in
            Text(model.isOwn ? "Its files are removed. Your recordings and what it heard are kept." : "You can download it again later.")
        }
        .errorAlert($error)
    }

    // MARK: Tools

    private var tools: some View {
        HStack(spacing: Spacing.s) {
            TextField("Search \(models.visibleCatalog.count) models", text: $search).textFieldStyle(.roundedBorder).frame(width: 190)
            Spacer()
            if chart {
                InfoButton(label: "How to read the chart") {
                    Text("Circles are the models in use, compared on the same \(fair.values.first?.count ?? 0) \(unit): the best are bottom left. The diamond is their combined text, at the time it reaches you. Squares were tried on other \(unit), so they can’t be ranked against the circles.")
                }
            }
            Picker("View", selection: $chart) { Text("Table").tag(false); Text("Chart").tag(true) }.pickerStyle(.segmented).labelsHidden().fixedSize()
        }
    }
    private var unit: String { scoredOn == TestSet.dictationsID ? "dictations" : "phrases" }
    // MARK: Table

    private var table: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    Section {
                        heading("Transcribing every dictation", info: scoredOn == TestSet.dictationsID
                                ? "Compared on the same \(fair.values.first?.count ?? 0) dictations\(models.own.keys.contains { models.enabled.contains($0) } ? ", none of them speech your own model learned from" : ""). Under 30 dictations a score is marked early: too few to trust."
                                : "Every model heard the same phrases of this test set.")
                        ForEach(inUse.filter(matches)) { row($0, on: true) }
                        if models.memory > Int64(ProcessInfo.processInfo.physicalMemory) {
                            StatusLine(kind: .warning, text: "The models on this Mac may not fit in memory together.").font(.system(size: 13)).padding(Spacing.s)
                        }
                        heading("Then combined into one text", info: paused ? "Paused: these are its figures from when it last ran." : "If the LLM fails, Fennec uses the words most models agree on.")
                        combinedRow
                        Button("Edit its instructions…") { editingPrompt = true }.buttonStyle(.fennecLink).font(.meta).padding(.leading, 52).padding(.vertical, Spacing.xs)
                        group("More cloud models", count: cloudOff.count, open: $cloudOpen)
                        if cloudOpen { more(cloudOff.filter(matches), all: $cloudAll) }
                        group("Models on this Mac", count: localOff.count, open: $localOpen)
                        if localOpen { more(localOff.filter(matches), all: $localAll) }
                    } header: { header }
                }.padding(.bottom, Spacing.l)
            }
            .onChange(of: selected) { _, id in if let id { withAnimation { proxy.scrollTo(id + "-details", anchor: .bottom) } } }
        }
    }
    private var header: some View {
        columns(use: Text("Use"), name: Text("Model"), lab: Text("Lab"), place: Text(""),
                wer: HStack { Text("Words wrong"); Spacer(); Text(scoredOn == TestSet.dictationsID ? "Dictations" : "Phrases") }, speed: Text("Speed"), price: Text("Per minute"))
            .font(.meta).foregroundStyle(Palette.secondaryLabel).frame(minHeight: 24).background(Color(nsColor: .windowBackgroundColor)).accessibilityAddTraits(.isHeader)
    }
    /// The table's columns, as wide as the prototype's.
    private func columns(use: some View, name: some View, lab: some View, place: some View, wer: some View, speed: some View, price: some View) -> some View {
        HStack(spacing: Spacing.s) {
            use.frame(width: 36)
            name.frame(maxWidth: .infinity, alignment: .leading)
            lab.frame(width: 72, alignment: .leading)
            place.frame(width: 92, alignment: .leading)
            wer.frame(width: 176, alignment: .leading)
            speed.frame(width: 48, alignment: .trailing)
            price.frame(width: 88, alignment: .trailing)
        }.padding(.horizontal, Spacing.s)
    }
    private func heading(_ title: String, info: String) -> some View {
        HStack(spacing: Spacing.s) { Text(title).font(.system(size: 13, weight: .semibold)); InfoButton(info) }.padding(.horizontal, Spacing.s).padding(.top, 10).padding(.bottom, Spacing.xs)
            .accessibilityAddTraits(.isHeader)
    }
    private func group(_ title: String, count: Int, open: Binding<Bool>) -> some View {
        Button { open.wrappedValue.toggle() } label: {
            HStack(spacing: Spacing.s) {
                Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.secondaryLabel).frame(width: 28)
                Text(title).font(.system(size: 13, weight: .semibold))
                Text("\(count)").font(.meta).foregroundStyle(Palette.secondaryLabel).monospacedDigit()
                Spacer()
            }.padding(.vertical, 10).padding(.horizontal, Spacing.s).contentShape(.rect)
        }.buttonStyle(.plain).overlay(alignment: .top) { Divider() }
            .accessibilityLabel("\(title), \(count)").accessibilityValue(open.wrappedValue ? "Shown" : "Folded")
    }
    @ViewBuilder private func more(_ list: [Model], all: Binding<Bool>) -> some View {
        let shown = all.wrappedValue || !search.isEmpty ? list : Array(list.prefix(4))
        ForEach(shown) { row($0, on: false) }
        if shown.count < list.count {
            Button("Show \(list.count - shown.count) more") { all.wrappedValue = true }.buttonStyle(.fennecLink).font(.meta).padding(.leading, 52).padding(.vertical, Spacing.xs)
        }
    }

    private func row(_ model: Model, on: Bool) -> some View {
        let score = on ? fair[model.id] : heard[model.id], open = selected == model.id
        return VStack(alignment: .leading, spacing: 0) {
            Button { selected = open ? nil : model.id } label: {
                columns(use: Toggle("Use \(model.name)", isOn: Binding(get: { models.enabled.contains(model.id) }, set: { models.setEnabled(model, $0) }))
                            .toggleStyle(.checkbox).labelsHidden().disabled(!models.enabled.contains(model.id) && !runs(model)),
                        name: nameCell(model), lab: Text(model.isOwn ? "You" : model.labName).font(.meta).foregroundStyle(Palette.secondaryLabel).lineLimit(1),
                        place: Text(place(model)).font(.meta).foregroundStyle(Palette.secondaryLabel).lineLimit(1),
                        wer: werCell(score), speed: Text(score?.median.map(seconds) ?? "—").font(.system(size: 13)).monospacedDigit(),
                        price: priceCell(model))
                    .frame(minHeight: 40).contentShape(.rect)
                    .background(open ? AnyShapeStyle(Palette.accentSoft) : AnyShapeStyle(Color.clear), in: .rect(cornerRadius: Radius.row))
            }.buttonStyle(.plain).overlay(alignment: .top) { if !open { Divider().padding(.leading, 52) } }
                .accessibilityElement(children: .contain).accessibilityLabel("\(model.name), details").accessibilityValue(open ? "Open" : "")
            if open {
                ModelDetails(dictation: dictation, models: models, model: model, score: score, unit: unit, package: models.own[model.id],
                             against: against[model.id], remove: { removing = model })
                    .padding(.leading, 52).padding(.vertical, Spacing.s).id(model.id + "-details")
            }
        }.id(model.id)
    }
    private func nameCell(_ model: Model) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(model.name).font(.system(size: 13)).lineLimit(1)
                if model.isOwn { YoursBadge() }
            }
            if let progress = models.progress[model.id] {
                HStack(spacing: Spacing.s) {
                    ProgressView(value: progress).frame(width: 70).accessibilityLabel("Downloading \(model.name)")
                    Text("\(bytes(Int64(Double(model.download?.bytes ?? 0) * progress))) of \(bytes(model.download?.bytes))").font(.meta).monospacedDigit().foregroundStyle(Palette.secondaryLabel)
                }
            } else if let state = stateLine(model) {
                Text(state).font(.meta).foregroundStyle(Palette.secondaryLabel).lineLimit(1)
            }
        }
    }
    private func stateLine(_ model: Model) -> String? {
        guard model.isLocal else { return models.isReady(model) || paused ? nil : models.states[model.id] }
        if !runs(model) { return "Can’t run on this Mac" }
        let state = models.states[model.id] ?? ""
        if ["Downloaded", "Ready"].contains(state), let size = model.download?.bytes { return "Downloaded · \(bytes(size))" }
        return ["Not downloaded", "Ready", "Downloaded", "Not loaded"].contains(state) ? nil : state
    }
    private func place(_ model: Model) -> String {
        ["Yours · this Mac", "This Mac", paused ? "Cloud · paused" : "Cloud"][model.place]
    }
    @ViewBuilder private func werCell(_ score: Score?) -> some View {
        if let score, let wer = score.wer { WordsWrongBar(value: wer, count: score.count, early: scoredOn == TestSet.dictationsID, barWidth: 40) }
        else { Text("Not tried yet").font(.meta).foregroundStyle(Palette.secondaryLabel) }
    }
    @ViewBuilder private func priceCell(_ model: Model) -> some View {
        if models.progress[model.id] != nil {
            Button("Cancel") { models.cancelDownload(model) }.buttonStyle(FennecButtonStyle())
        } else if model.isLocal, !models.installed(model), let size = model.download?.bytes {
            Button("Download · \(bytes(size))") { models.download(model) }.buttonStyle(FennecButtonStyle()).disabled(!runs(model)).fixedSize()
        } else {
            Text(model.isLocal ? "Free" : model.pricePerMinute.map { dollars($0, places: 4) } ?? "By tokens").font(.system(size: 13)).monospacedDigit()
                .help(model.priceDescription)
        }
    }
    private var combinedRow: some View {
        let score = fair[Store.guess], llm = Combiner.models.first { $0.id == combining }
        return columns(use: Glyph(kind: paused ? .waiting : .done),
                       name: Picker("Combined by", selection: $combining) {
                           ForEach(Combiner.models, id: \.id) { Text($0.name).tag($0.id) }
                           if combining == "consensus" { Text("Consensus").tag("consensus") }
                       }.labelsHidden().fixedSize(),
                       lab: Text(llm?.lab ?? "Fennec").font(.meta).foregroundStyle(Palette.secondaryLabel),
                       place: Text(paused ? "Cloud · paused" : llm == nil ? "This Mac" : "Cloud · LLM").font(.meta).foregroundStyle(Palette.secondaryLabel),
                       wer: Group {
                           if let score, let wer = score.wer { WordsWrongBar(value: wer, count: score.count, combined: true, early: scoredOn == TestSet.dictationsID, barWidth: 40) }
                           else { Text("—").font(.meta).foregroundStyle(Palette.secondaryLabel) }
                       }.opacity(paused ? 0.45 : 1),
                       speed: Text(score?.median.map { "+" + seconds($0) } ?? "—").font(.system(size: 13)).monospacedDigit().opacity(paused ? 0.45 : 1),
                       price: Text(cost.map { dollars($0, places: 4) } ?? "—").font(.system(size: 13)).monospacedDigit().opacity(paused ? 0.45 : 1).help("A minute of dictation, on average"))
            .frame(minHeight: 44).background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.row))
            .accessibilityElement(children: .contain).accessibilityLabel("Combined by \(llm?.name ?? "Consensus")")
    }

    // MARK: Chart data

    private var points: [ModelsChart.Point] {
        let on = inUse.filter(matches).compactMap { model in fair[model.id].flatMap { ModelsChart.Point(model, score: $0, inUse: true) } }
        let off = (cloudOff + localOff).filter(matches).compactMap { model in heard[model.id].flatMap { ModelsChart.Point(model, score: $0, inUse: false) } }
        return on + off
    }
    private var combinedPoint: ModelsChart.Point? {
        guard let score = fair[Store.guess], let wer = score.wer, let time = score.medianTotal else { return nil }
        return ModelsChart.Point(id: Store.guess, model: "Combined · what you get", wer: wer, seconds: time, count: score.count, inUse: true,
                                 label: "Combined by \(Combiner.models.first { $0.id == combining }?.name ?? "Consensus"), \(percent(wer)) of words wrong over the same \(score.count) \(unit), \(String(format: "%.1f", time)) seconds for the models and the LLM together")
    }

    private func load() {
        do {
            // Accuracy sets list the dictations first, so a test set is chosen only while no dictation scores.
            scoredOn = try dictation.store.testSets().first { $0.count > 0 }?.id ?? TestSet.dictationsID
            fair = try dictation.store.scores(models: inUse.map(\.id) + [Store.guess], sets: [scoredOn], since: since)
            heard = try dictation.store.scores(models: (cloudOff + localOff).map(\.id), fair: false, sets: [scoredOn], since: since)
            against = [:]
            for id in try dictation.store.heldoutTakes(since: since).keys where scoredOn == TestSet.dictationsID && heard[id]?.wer != nil {
                against[id] = try dictation.store.scores(models: [id] + inUse.map(\.id) + [Store.guess], since: since)
            }
            cost = try dictation.store.combiningCost(method: combining)
        } catch { self.error = error.localizedDescription }
    }
    private func importModel() {
        let panel = NSOpenPanel(); panel.title = "Import a trained model"; panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.treatsFilePackagesAsDirectories = true
        if panel.runModal() == .OK, let url = panel.url { models.importPackage(url) }
    }
}

func bytes(_ value: Int64?) -> String { value.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—" }

/// A row's details: on your dictations, learned from, needs, from, price, readiness, and for models on this Mac,
/// Load and Remove….
private struct ModelDetails: View {
    @ObservedObject var dictation: Dictation
    @ObservedObject var models: Models
    let model: Model
    let score: Score?
    let unit: String
    let package: ModelPackage?
    /// For the speaker's model with held-out dictations, not in use: it and the models in use on the same dictations.
    let against: [String: Score]?
    let remove: () -> Void
    var body: some View {
        let reasons = models.limitations(model)
        VStack(alignment: .leading, spacing: Spacing.s) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Spacing.l, verticalSpacing: 6) {
                GridRow {
                    Text("On your \(unit)").foregroundStyle(Palette.secondaryLabel)
                    HStack(spacing: 4) {
                        Text(score.flatMap { s in s.wer.map { "\(percent($0)) wrong over \(s.count) \(unit)\(package == nil ? "" : ", none it learned from")" } } ?? "Not tried yet").textSelection(.enabled)
                        if (score?.heldout ?? 0) > 0 { InfoButton("Includes dictations held out from its training. It never learned from them.") }
                    }
                }
                if let against, let count = against[model.id]?.count, count > 0 {
                    line("On the same \(count)", ([model.id] + models.active.map(\.id) + [Store.guess]).compactMap { id in
                        against[id]?.wer.map { "\(id == model.id ? "This model" : id == Store.guess ? "Combined" : models.catalog.first { $0.id == id }?.name ?? id) \(percent($0))" }
                    }.joined(separator: " · "))
                }
                if let comparing = dictation.comparing, comparing.model == model.id { line("Now", "Comparing on held-out dictations \(comparing.done) of \(comparing.of)") }
                if let package {
                    let learned = Suggestions(recordings: dictation.history, own: [.init(id: model.id, name: package.name, createdAt: package.created_at, on: true)]).learnedFrom
                    let date = (try? Date(package.created_at, strategy: .iso8601))?.formatted(date: .abbreviated, time: .omitted) ?? package.created_at
                    line("Learned from", "\(Int(learned)) minutes of your speech · trained \(date) · built on \(models.catalog.first { $0.id == package.base }?.name ?? package.base)")
                }
                if model.isLocal { line("Needs", [model.download?.bytes].compactMap(\.self).map { "\(bytes($0)) on disk" }.joined() + (model.memory.map { " · \(ByteCountFormatter.string(fromByteCount: $0, countStyle: .memory)) of memory" } ?? "")) }
                GridRow {
                    Text("From").foregroundStyle(Palette.secondaryLabel)
                    HStack(spacing: 4) {
                        Text([model.labName, model.license].compactMap(\.self).joined(separator: " · "))
                        if let source = model.source, let url = URL(string: source) { Text("·"); WebLink(title: url.host() ?? source, url: url) }
                    }
                }
                if model.isCloud { line("Price", model.pricePerMinute == nil ? model.priceDescription : "\(model.priceDescription), through OpenRouter") }
                if let state = models.states[model.id], !["Ready", "Downloaded", "Not downloaded", "Not loaded"].contains(state) { line("Now", state) }
            }.font(.system(size: 13))
            ForEach(reasons, id: \.self) { StatusLine(kind: .warning, text: $0).font(.system(size: 13)) }
            if model.isLocal {
                HStack(spacing: Spacing.s) {
                    if models.installed(model), !models.isReady(model), reasons.isEmpty, model.engine != .apple { Button("Load") { models.prepare(model, enable: true) }.buttonStyle(FennecButtonStyle()) }
                    if model.engine == .apple, !models.isReady(model) { Button("Prepare Apple speech") { models.prepare(model) }.buttonStyle(FennecButtonStyle()).disabled(!reasons.isEmpty) }
                    if models.directory(model) != nil {
                        Button(package == nil ? "Remove the download…" : "Remove this model…", action: remove).buttonStyle(FennecButtonStyle(.destructive))
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .contain).accessibilityLabel("\(model.name) details")
    }
    private func line(_ label: String, _ value: String) -> some View {
        GridRow { Text(label).foregroundStyle(Palette.secondaryLabel); Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
    }
}

/// Words wrong against seconds to answer, one mark per model: circles for the models in use, squares for the others
/// (dashed when early) and a diamond for the combined text. Every mark takes the keyboard focus with its figures.
struct ModelsChart: View {
    struct Point: Identifiable {
        /// The catalog ID, since two models may share a name (one in the cloud, one on this Mac).
        let id: String
        let model: String
        let wer: Double
        let seconds: Double
        let count: Int
        let inUse: Bool
        var label: String?
        init(id: String, model: String, wer: Double, seconds: Double, count: Int, inUse: Bool, label: String? = nil) {
            self.id = id; self.model = model; self.wer = wer; self.seconds = seconds; self.count = count; self.inUse = inUse; self.label = label
        }
        init?(_ model: Model, score: Score, inUse: Bool) {
            guard let wer = score.wer, let seconds = score.median else { return nil }
            self.init(id: model.id, model: model.name, wer: wer, seconds: seconds, count: score.count, inUse: inUse)
        }
        var early: Bool { count < Score.trusted }
        var name: String { label ?? "\(model), \(inUse ? "in use" : "off"), \(percent(wer)) of words wrong over \(count)\(early ? ", early: too few to trust" : ""), \(String(format: "%.1f", seconds)) seconds" }
    }
    let points: [Point]
    let combined: Point?
    @FocusState private var focused: String?
    var body: some View {
        let all = points + (combined.map { [$0] } ?? []), labels = labels(all)
        if all.isEmpty { Text("No model has scores here yet.").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel).frame(maxWidth: .infinity, maxHeight: .infinity) } else {
            Chart(all) { point in
                PointMark(x: .value("Seconds to answer", point.seconds), y: .value("Words wrong", point.wer * 100))
                    .symbol { symbol(point) }
                    .annotation(position: .trailing, spacing: 6) {
                        if let label = labels[point.id] {
                            Text(label).font(.meta.weight(point.inUse ? .semibold : .regular))
                                .foregroundStyle(point.inUse ? AnyShapeStyle(.primary) : AnyShapeStyle(Palette.secondaryLabel))
                        }
                    }
                    .accessibilityLabel(point.name)
            }
            .chartXAxisLabel("Seconds to answer · left is faster").chartYAxisLabel("Words wrong · lower is better")
            .chartYAxis { AxisMarks { value in AxisGridLine(); AxisValueLabel { if let v = value.as(Double.self) { Text("\(Int(v))%") } } } }
            .chartXAxis { AxisMarks { value in AxisGridLine(); AxisValueLabel { if let v = value.as(Double.self) { Text(seconds(v)) } } } }
            .chartXScale(range: .plotDimension(padding: 24)).chartYScale(range: .plotDimension(padding: 16))
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    // The marks in the keyboard's order: focusable, each with its accessible name, ringed while focused.
                    let origin = proxy.plotFrame.map { geometry[$0].origin } ?? .zero
                    ForEach(all) { point in
                        if let position = proxy.position(for: (point.seconds, point.wer * 100)) {
                            RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.accent, lineWidth: 2).opacity(focused == point.id ? 1 : 0)
                                .frame(width: 22, height: 22).contentShape(.rect).focusable().focused($focused, equals: point.id)
                                .accessibilityElement().accessibilityLabel(point.name).accessibilityAddTraits(.isImage)
                                .position(x: origin.x + position.x, y: origin.y + position.y)
                        }
                    }
                }
            }
            .padding(Spacing.l).background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.textField))
            .accessibilityElement(children: .contain).accessibilityLabel("Words wrong against seconds to answer, one mark per model. Tab moves between them.")
        }
    }
    /// Each mark's label; marks too close for a label each share one after the rightmost, so names never draw over each other or a mark.
    private func labels(_ all: [Point]) -> [String: String] {
        let xs = all.map(\.seconds), ys = all.map { $0.wer * 100 }
        let width = max((xs.max() ?? 0) - (xs.min() ?? 0), 1), height = max((ys.max() ?? 0) - (ys.min() ?? 0), 1)
        var groups: [[Point]] = []
        for point in all.sorted(by: { $0.seconds < $1.seconds }) {
            if let i = groups.firstIndex(where: { $0[0].inUse == point.inUse && abs($0[$0.count - 1].wer - point.wer) * 100 < height * 0.06 && point.seconds - $0[$0.count - 1].seconds < width * 0.3 }) { groups[i].append(point) }
            else { groups.append([point]) }
        }
        return Dictionary(uniqueKeysWithValues: groups.map { group in
            let early = group.allSatisfy { $0.early && $0.id != combined?.id }
            return (group[group.count - 1].id, group.map { $0.model + (!early && $0.early && $0.id != combined?.id ? " · early" : "") }.joined(separator: ", ") + (early ? " · early" : ""))
        })
    }
    @ViewBuilder private func symbol(_ point: Point) -> some View {
        if point.id == combined?.id { Rectangle().fill(Palette.accent).frame(width: 12, height: 12).rotationEffect(.degrees(45)) }
        else if point.inUse { Circle().fill(Palette.accent).frame(width: 12, height: 12) }
        else { Rectangle().strokeBorder(Palette.secondaryLabel, style: StrokeStyle(lineWidth: 1.5, dash: point.early ? [3, 2] : [])).frame(width: 10, height: 10) }
    }
}

/// Edit its instructions…: the combining prompt, saved as a new version the next dictation uses.
private struct PromptEditor: View {
    let root: URL
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var saved = ""
    @State private var version = Prompts.defaultCombiningVersion
    @State private var loaded = false
    @State private var error = ""
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: 6) {
                Text("Combining instructions").font(.cardTitle).accessibilityAddTraits(.isHeader)
                InfoButton("Sent to the LLM with each new dictation, with what each model heard and its words wrong. Saving makes a new version; the next dictation uses it.")
                Spacer()
                Text(version).font(.meta).foregroundStyle(Palette.secondaryLabel).textSelection(.enabled)
            }
            TextEditor(text: $prompt).font(.system(size: 13)).autocorrectionDisabled().disabled(!loaded).accessibilityLabel("Combining instructions")
                .padding(Spacing.s).background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.row))
            if !error.isEmpty { StatusLine(kind: .failed, text: error).font(.system(size: 13)) }
            else if loaded && prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { StatusLine(kind: .warning, text: "The instructions can’t be empty.").font(.system(size: 13)) }
            HStack(spacing: Spacing.s) {
                Button("Restore default", action: restore).buttonStyle(FennecButtonStyle()).disabled(loaded && version == Prompts.defaultCombiningVersion && prompt == saved)
                Spacer()
                Button("Revert changes") { prompt = saved; error = "" }.buttonStyle(FennecButtonStyle()).disabled(!loaded || prompt == saved)
                Button { dismiss() } label: { KeyLabel(title: "Close", key: "Esc") }.buttonStyle(FennecButtonStyle()).keyboardShortcut(.cancelAction)
                Button { save() } label: { KeyLabel(title: "Save", key: "⌘S") }.buttonStyle(FennecButtonStyle(.primary)).keyboardShortcut("s", modifiers: .command)
                    .disabled(!loaded || prompt == saved || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(Spacing.xl).frame(width: 640, height: 520).modifier(FennecTheme()).onAppear(perform: load)
    }
    private func load() {
        do { version = Prompts.combiningVersion(); prompt = try Prompts.load(version, root: root); saved = prompt; loaded = true; error = "" }
        catch { loaded = false; self.error = error.localizedDescription }
    }
    private func save() {
        do { version = try Prompts.saveCombining(prompt, root: root); saved = prompt; error = "" } catch { self.error = error.localizedDescription }
    }
    private func restore() {
        do { let text = try Prompts.load(Prompts.defaultCombiningVersion, root: root); Prompts.restoreCombining(); version = Prompts.defaultCombiningVersion; prompt = text; saved = text; loaded = true; error = "" }
        catch { self.error = error.localizedDescription }
    }
}
