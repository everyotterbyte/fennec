import AppKit
import FennecKit
import SwiftUI

/// Training (spec › Training): the speech for training, and the two ways to train a model of the voice: on the
/// speaker's Fennec server, once Fennec Service connects it, or with fennec-trainer's command line.
struct TrainingView: View {
    @ObservedObject var dictation: Dictation
    @ObservedObject var train: Train
    @ObservedObject var models: Models
    let open: (Navigate.Destination) -> Void
    @State private var error: String?
    var body: some View {
        let s = dictation.suggestions
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                Text("Training").font(.windowTitle).accessibilityAddTraits(.isHeader)
                ProgressBar(label: s.newest.map { "New speech since \($0.name)" } ?? "Speech for training", count: s.minutesText, value: s.progress).frame(maxWidth: 360)
                HStack(alignment: .top, spacing: Spacing.l) {
                    card("On your Fennec server", info: "Fennec sends your dictations to your server. On its web page you fix the text and train, and Fennec brings back your fixes and your models.") {
                        server
                    }
                    card("With the command line", info: "fennec-trainer trains a model from the export on your own machine and makes a package to import here.") {
                        Spacer(minLength: 0)
                        HStack(spacing: Spacing.s) {
                            Button("Export for training…") { do { try exportForTraining(dictation.store) } catch { self.error = error.localizedDescription } }.buttonStyle(FennecButtonStyle())
                            Button("Import a trained model…") { importTrainedModel(models) }.buttonStyle(FennecButtonStyle()).disabled(models.importing)
                        }
                    }
                }.fixedSize(horizontal: false, vertical: true)
                if let error { StatusLine(kind: .warning, text: error).font(.system(size: 13)) }
                if !models.notice.isEmpty { StatusLine(kind: .warning, text: models.notice).font(.system(size: 13)) }
            }.padding(Spacing.xl).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    /// Not connected, the session's place, or ready to send.
    @ViewBuilder private var server: some View {
        if train.client == nil {
            StatusLine(kind: .waiting, text: "Not connected")
            // Fixes and models may still wait there, until the server deletes the session.
            if train.known != nil { StatusLine(kind: .warning, text: "A session is still on your server") }
            Spacer(minLength: 0)
            Button("Connect…") { open(.service) }.buttonStyle(FennecButtonStyle(.primary))
        } else {
            if train.sending { StatusLine(kind: .running, text: "Sent \(train.arrived.formatted()) of \(train.total.formatted())") }
            else if let session = train.session {
                if session.uncollected > 0 { StatusLine(kind: .waiting, text: notYet(session)) }
                if let kept = keptUntil(session) { Text(kept).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel) }
            }
            Spacer(minLength: 0)
            Button("Train your own model…") { Navigate.to(.train) }.buttonStyle(FennecButtonStyle(.primary))
        }
    }
    private func card(_ title: String, info: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: 6) { Text(title).font(.cardTitle).accessibilityAddTraits(.isHeader); InfoButton(info) }
            content()
        }.padding(Spacing.l).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).cardStyle()
            .accessibilityElement(children: .contain)
    }
}
