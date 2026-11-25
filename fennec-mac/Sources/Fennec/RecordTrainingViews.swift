import AppKit
import FennecKit
import SwiftUI

/// Record training speech (spec › Record training speech): the introduction, the session and Finished, on the step bar
/// of the wizard that opened it. Nothing is sent to any model.
struct RecordTrainingView: View {
    @ObservedObject var voiceTest: VoiceTest
    @ObservedObject var dictation: Dictation
    let steps: [String]
    let current: Int
    /// Back on the introduction: the opener's step.
    let back: () -> Void
    /// That's enough and Continue: the opener goes on with what was kept.
    let done: () -> Void
    var body: some View {
        if voiceTest.finished { TrainingFinished(voiceTest: voiceTest, dictation: dictation, steps: steps, current: current, done: leave) }
        else if voiceTest.session { TrainingSession(voiceTest: voiceTest, dictation: dictation, steps: steps, current: current, done: leave) }
        else { TrainingIntroduction(voiceTest: voiceTest, dictation: dictation, steps: steps, current: current, back: back) }
    }
    /// Leaving keeps the round: the introduction opens again at Continue recording.
    private func leave() { voiceTest.pause(); done() }
}

/// "Enough speech to train?": the speech for training in one word, its minutes and the bar with the mark at half,
/// drawn the same way here and on Train's first step.
struct SpeechEnough: View {
    let suggestions: Suggestions
    var body: some View {
        let mark = Int(suggestions.target), have = Int(suggestions.minutes), model = suggestions.newest?.name, word = suggestions.enough
        let count = have < mark ? "\(have) of \(mark) min" : "\(have) min"
        let label = model == nil ? "Enough speech to train?" : "Enough new speech to train?"
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                if word == "Yes" { Glyph(kind: .done).scaleEffect(1.25) }
                Text(word).font(.system(size: 22, weight: .bold))
                Text(count).font(.system(size: 15)).foregroundStyle(Palette.secondaryLabel).monospacedDigit()
                Spacer()
                InfoButton(label: "About enough speech", help: true) {
                    if let model {
                        Text("New speech since \(model): your dictations marked For training and every sentence you keep here.")
                        Text("The mark is the \(mark) minutes \(model) learned from. At the mark, a new model can learn from twice as much.")
                    } else {
                        Text("Your dictations marked For training, and every sentence you keep here.")
                        Text("The mark is \(mark) minutes, enough for a first model.")
                    }
                }
            }.accessibilityHidden(true)
            Meter(label: label, text: "\(word), \(count)\(model.map { " since \($0)" } ?? ""). The mark is \(mark) minutes.",
                  value: min(1, suggestions.minutes / (2 * suggestions.target)), goal: 0.5).padding(.top, Spacing.s)
        }
        .padding(Spacing.l).frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
        .accessibilityElement(children: .contain)
    }
}

private struct TrainingIntroduction: View {
    @ObservedObject var voiceTest: VoiceTest
    @ObservedObject var dictation: Dictation
    let steps: [String]
    let current: Int
    let back: () -> Void
    @StateObject private var microphone = MicrophoneStatus()
    private var resumed: Bool { voiceTest.keptCount > 0 || voiceTest.take != .idle }
    var body: some View {
        WizardWindow(steps: steps, current: current, title: resumed ? "Continue recording" : "Record training speech",
                     aside: resumed ? "\(voiceTest.keptCount) of \(voiceTest.phrases.count) kept" : nil, onBack: back,
                     primary: !microphone.allowed ? "Allow microphone…" : resumed ? "Continue" : "Start", ruby: true, onPrimary: next) {
            VStack(alignment: .leading, spacing: 0) {
                if resumed { SpeechEnough(suggestions: dictation.suggestions).padding(.top, Spacing.s).padding(.bottom, Spacing.xl) }
                else {
                    VStack(alignment: .leading, spacing: 20) {
                        WizardPoint(number: 1, text: "Read \(voiceTest.phrases.count) sentences aloud, about 30 minutes")
                        HStack(alignment: .top, spacing: Spacing.s) {
                            WizardPoint(number: 2, text: "Take a break whenever you like; Fennec keeps your place")
                            InfoButton(label: "About recording training speech", help: true) {
                                Text("Recording never stops on silence, and you can record a sentence again.")
                                Text("Nothing you record here is sent to any model. It stays on this Mac until you export it for training.")
                                Text("You can stop early with That’s enough, and carry on another day.")
                            }.padding(.top, 4)
                        }
                    }.padding(.top, Spacing.s).padding(.bottom, Spacing.xl)
                }
                if case .review = voiceTest.take { StatusLine(kind: .waiting, text: "Sentence \(voiceTest.index + 1) has a take to review").padding(.bottom, Spacing.l) }
                MicrophoneRow(allowed: microphone.allowed, message: voiceTest.message)
            }
        }
        .onAppear { microphone.refresh() }
    }
    /// The default button is the next thing to do: allow the microphone, then start.
    private func next() { if microphone.ask() { voiceTest.startTraining() } }
}

/// Setup's recording screen with Previous, Remove and Replace, and the speech for training on the right.
private struct TrainingSession: View {
    @ObservedObject var voiceTest: VoiceTest
    @ObservedObject var dictation: Dictation
    let steps: [String]
    let current: Int
    let done: () -> Void
    @State private var asking = false
    var body: some View {
        let count = voiceTest.phrases.count
        WizardWindow(steps: steps, current: current, title: "Sentence \(voiceTest.index + 1)", aside: "\(voiceTest.keptCount) of \(count) kept",
                     back: "Take a break", backKey: "b", onBack: voiceTest.pause, primary: "That’s enough", primaryDisabled: voiceTest.take == .starting,
                     primaryStyle: .secondary, primaryShortcut: KeyboardShortcut(.return, modifiers: .command), onPrimary: enough) {
            HStack(alignment: .top, spacing: Spacing.xl) {
                RecordingColumn(voiceTest: voiceTest, card: PhraseCard(phrase: voiceTest.phrase.text, height: 216)) { state } below: {
                    buttons.padding(.top, Spacing.m)
                    if !voiceTest.message.isEmpty { StatusLine(kind: .warning, text: voiceTest.message).textSelection(.enabled).padding(.top, Spacing.m) }
                }
                SpeechEnough(suggestions: dictation.suggestions).frame(width: 300)
            }
        }
        .sheet(isPresented: $asking) {
            VStack(alignment: .leading, spacing: Spacing.l) {
                Text("Keep the take you just recorded?").font(.cardTitle).accessibilityAddTraits(.isHeader)
                HStack(spacing: Spacing.s) {
                    keyButton("Cancel", "Esc", shortcut: .cancelAction) { asking = false }
                    Spacer()
                    keyButton("Discard it", "⌘⌫", .destructive, shortcut: KeyboardShortcut(.delete, modifiers: .command)) { asking = false; voiceTest.discard(); done() }
                    keyButton("Keep it", "↩", .primary, shortcut: .defaultAction) { asking = false; voiceTest.keep(); done() }
                }.controlSize(.large)
            }.padding(20).frame(width: 440).modifier(FennecTheme())
        }
        .onChange(of: voiceTest.take) { _, take in
            let announcement: String? = switch take {
            case .recording: "Listening."
            case .review where voiceTest.revisiting: voiceTest.note ?? "Kept, \(seconds(voiceTest.keptTake(voiceTest.index)?.duration))."
            case .review where voiceTest.replacing != nil: "New take, \(seconds(voiceTest.info?.duration)).\(voiceTest.quiet ? " Very quiet. Record again is the default." : "") Replaces the kept take when you choose Replace."
            case .review: "Recorded, \(seconds(voiceTest.info?.duration)).\(voiceTest.quiet ? " Very quiet. Record again is the default." : "")"
            default: nil
            }
            if let announcement { AccessibilityNotification.Announcement(announcement).post() }
        }
        .onChange(of: voiceTest.index) { _, index in
            guard voiceTest.take == .idle else { return }
            AccessibilityNotification.Announcement("Sentence \(index + 1). \(voiceTest.phrases[index].text)").post()
        }
    }
    private func seconds(_ duration: Double?) -> String { let n = Int(duration ?? 0); return n == 1 ? "1 second" : "\(n) seconds" }
    /// That's enough never drops a take: one still open is asked about first; a kept take opened again is already kept.
    private func enough() {
        if voiceTest.recording { voiceTest.stop() }
        if case .review = voiceTest.take, !voiceTest.revisiting { asking = true } else { done() }
    }
    @ViewBuilder private var state: some View {
        HStack(spacing: Spacing.s) {
            switch voiceTest.take {
            case .idle:
                if let undo = voiceTest.undoable {
                    if undo.kept { Glyph(kind: .done) }
                    Text(undo.kind == .removed ? "Take removed" : undo.kept ? "Sentence \(undo.index + 1) kept" : "Take discarded").font(.system(size: 15, weight: .semibold))
                    keyButton("Undo", "⌘Z", shortcut: KeyboardShortcut("z", modifiers: .command), action: voiceTest.undo)
                }
            case .starting: Glyph(kind: .running); Text("Opening the microphone…").font(.system(size: 15))
            case .recording: Glyph(kind: .record); Text("Listening \(clock(voiceTest.elapsed))").font(.status)
            case .review where voiceTest.revisiting:
                Glyph(kind: .done); Text("Kept \(clock(voiceTest.keptTake(voiceTest.index)?.duration ?? 0))").font(.status); play()
                Spacer()
                keyButton("Remove", "⌘⌫", .destructive, shortcut: KeyboardShortcut(.delete, modifiers: .command), action: voiceTest.remove)
            case .review:
                if let over = voiceTest.replacing {
                    Glyph(kind: .done); Text("Kept \(clock(over.duration))").font(.status); play(kept: true)
                    if voiceTest.quiet { Glyph(kind: .warning) }
                    Text("New \(clock(voiceTest.info?.duration ?? 0))\(voiceTest.quiet ? " · Very quiet" : "")").font(.status); play()
                } else {
                    Glyph(kind: voiceTest.quiet ? .warning : .waiting)
                    Text(voiceTest.quiet ? "Very quiet" : "Recorded \(clock(voiceTest.info?.duration ?? 0))").font(.status)
                    if voiceTest.quiet { Text("· Recorded \(clock(voiceTest.info?.duration ?? 0))").font(.system(size: 15)).foregroundStyle(Palette.secondaryLabel) }
                    play()
                }
            }
        }.controlSize(.large).accessibilityElement(children: .contain)
    }
    /// Play P, or Play kept ⇧P beside the kept take a new one would replace; Stop while it plays.
    private func play(kept: Bool = false) -> some View {
        let id = kept ? voiceTest.replacing?.id : voiceTest.revisiting ? voiceTest.keptTake(voiceTest.index)?.id : { if case .review(let id) = voiceTest.take { id } else { nil } }()
        let title = voiceTest.playing != nil && voiceTest.playing == id ? "Stop" : kept ? "Play kept" : voiceTest.replacing != nil ? "Play new" : "Play"
        return keyButton(title, kept ? "⇧P" : "P", shortcut: KeyboardShortcut("p", modifiers: kept ? .shift : [])) { voiceTest.play(kept: kept) }
    }
    /// The buttons keep their places from state to state, so the focus stays on the one just pressed.
    @ViewBuilder private var buttons: some View {
        HStack(spacing: Spacing.s) {
            switch voiceTest.take {
            case .idle, .starting:
                keyButton("Record", "↩", .primary, shortcut: .defaultAction, action: voiceTest.record).disabled(voiceTest.take == .starting)
                keyButton("Skip", "S", shortcut: KeyboardShortcut("s", modifiers: []), action: voiceTest.skip).disabled(voiceTest.take == .starting)
                previous.disabled(voiceTest.take == .starting || voiceTest.index == 0)
            case .recording:
                keyButton("Done", "↩", .primary, shortcut: .defaultAction, action: voiceTest.stop)
                keyButton("Cancel", "Esc", shortcut: .cancelAction, action: voiceTest.cancelTake)
            case .review where voiceTest.revisiting:
                keyButton("Next", "↩", .primary, shortcut: .defaultAction, action: voiceTest.next)
                again(primary: false)
                previous.disabled(voiceTest.index == 0)
            case .review:
                let keep = voiceTest.replacing == nil ? "Keep" : "Replace"
                if voiceTest.quiet {
                    again(primary: true)
                    keyButton(keep, "K", shortcut: KeyboardShortcut("k", modifiers: []), action: voiceTest.keep)
                } else {
                    keyButton(keep, "↩", .primary, shortcut: .defaultAction, action: voiceTest.keep)
                    again(primary: false)
                }
                keyButton("Discard", "Esc", shortcut: .cancelAction, action: voiceTest.discard)
            }
        }.controlSize(.large)
    }
    private var previous: some View { keyButton("Previous", "B", shortcut: KeyboardShortcut("b", modifiers: []), action: voiceTest.previous) }
    private func again(primary: Bool) -> some View {
        keyButton("Record again", primary ? "↩" : "R", primary ? .primary : .secondary, shortcut: primary ? .defaultAction : KeyboardShortcut("r", modifiers: []), action: voiceTest.record)
    }
}

/// After the last sentence: Undo and Previous go back to the session, skipped sentences can still be recorded, and a new
/// round starts from the introduction.
private struct TrainingFinished: View {
    @ObservedObject var voiceTest: VoiceTest
    @ObservedObject var dictation: Dictation
    let steps: [String]
    let current: Int
    let done: () -> Void
    var body: some View {
        let count = voiceTest.phrases.count, skipped = count - voiceTest.keptCount
        WizardWindow(steps: steps, current: current, title: "Recording finished", aside: "\(voiceTest.keptCount) of \(count) kept", back: nil, primary: "Continue", ruby: true, onPrimary: done) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                SpeechEnough(suggestions: dictation.suggestions).padding(.top, Spacing.s)
                if let undo = voiceTest.undoable, undo.kept {
                    HStack(spacing: Spacing.s) {
                        Glyph(kind: .done); Text("Sentence \(undo.index + 1) kept").font(.system(size: 15, weight: .semibold))
                        keyButton("Undo", "⌘Z", shortcut: KeyboardShortcut("z", modifiers: .command), action: voiceTest.undo)
                    }.accessibilityElement(children: .contain)
                }
                HStack(spacing: Spacing.s) {
                    keyButton("Previous", "B", shortcut: KeyboardShortcut("b", modifiers: []), action: voiceTest.previous)
                    if skipped > 0 { keyButton("Record the \(skipped) skipped", "⌘R", shortcut: KeyboardShortcut("r", modifiers: .command), action: voiceTest.recordSkipped) }
                    Spacer(minLength: Spacing.l)
                    keyButton("Record another round…", "⌘N", shortcut: KeyboardShortcut("n", modifiers: .command), action: voiceTest.anotherRound)
                }.controlSize(.large).padding(.top, Spacing.s)
            }
        }
    }
}
