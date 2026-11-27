import AppKit
import FennecKit
import SwiftUI

/// Fennec Service (spec › Fennec Service): where Fennec connects to the speaker's Fennec server, which can then train
/// there, and disconnects from it. The fields are checked as they change; Connect saves them.
struct ServiceView: View {
    @ObservedObject var train: Train
    /// The gallery's still frames keep the state they were given.
    var recheck = true
    @State private var shown = false
    @State private var disconnecting = false
    /// Connecting would leave the session on another server behind: asked first.
    @State private var leaving = false
    @FocusState private var focus: Field?
    private enum Field { case address, key }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                Text("Fennec Service").font(.windowTitle).accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: Spacing.m) {
                    HStack(spacing: Spacing.s) {
                        Text("Your server").font(.cardTitle).accessibilityAddTraits(.isHeader)
                        InfoButton("A Fennec server you run trains models of your voice. It prints its address and key when it first starts.", label: "About your server")
                    }
                    if let client = train.client { connected(client.base) } else { fields }
                }.padding(Spacing.l).frame(maxWidth: 640, alignment: .leading).cardStyle()
            }.padding(Spacing.xl).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { if train.client == nil { focus = train.address.isEmpty ? .address : .key } }
        // A saved server is asked again each time the page opens, so it says whether it is there now.
        .task { if recheck, train.client != nil || train.checkState == nil && !train.key.isEmpty { train.check() } }
        .onChange(of: train.checkState) { _, _ in if let line { AccessibilityNotification.Announcement(line.text).post() } }
        .confirmationDialog("Disconnect from your server?", isPresented: $disconnecting) {
            Button("Disconnect", role: .destructive, action: train.disconnect)
            Button("Cancel", role: .cancel) {}
        } message: { Text(pending ?? "") }
        .confirmationDialog("Connect to another server?", isPresented: $leaving) {
            Button("Connect", role: .destructive, action: train.connect)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Fennec’s session is on \(train.sessionElsewhere ?? "another server"). Connecting here ends it in Fennec: what isn’t sent or collected from it stays behind.")
        }
    }

    /// What isn't in Fennec yet, when disconnecting would leave it on the server: sending part-way, fixes and models
    /// not collected, or a session Fennec couldn't read just now.
    private var pending: String? {
        var parts: [String] = []
        if train.sending { parts.append("Sending stops at \(train.arrived.formatted()) of \(train.total.formatted()).") }
        if let session = train.session, session.uncollected > 0 {
            parts.append(notYet(session) + (session.expiry.map { " Connect again before \(dayAndTime($0)) to collect it." } ?? ""))
        } else if train.session == nil, train.known != nil { parts.append("Fennec couldn’t read your server’s session, so it can’t tell what isn’t collected yet.") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
    /// Disconnect…: the session read first, so what is left is known now; it asks only when something would be.
    private func disconnect() {
        Task {
            await train.refresh()
            if pending == nil { train.disconnect() } else { disconnecting = true }
        }
    }
    private func connected(_ base: URL) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            StatusLine(kind: .done, text: "Connected to \(base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")))")
            status
            if let trouble = train.trouble { StatusLine(kind: .warning, text: trouble) }
            HStack {
                Spacer()
                Button("Disconnect…", action: disconnect).buttonStyle(FennecButtonStyle())
            }
        }
    }
    private var fields: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Server address").font(.system(size: 15, weight: .semibold))
            TextField("Server address", text: $train.address, prompt: Text(verbatim: "https://…"))
                .textFieldStyle(.roundedBorder).font(.system(size: 15)).autocorrectionDisabled().textContentType(.URL).labelsHidden()
                .focused($focus, equals: .address).frame(maxWidth: 380)
            Text("Key").font(.system(size: 15, weight: .semibold)).padding(.top, Spacing.m)
            HStack(spacing: Spacing.s) {
                Group {
                    if shown { TextField("Key", text: $train.key, prompt: Text(verbatim: "fk_…")) }
                    else { SecureField("Key", text: $train.key, prompt: Text(verbatim: "fk_…")) }
                }
                .textFieldStyle(.roundedBorder).font(.system(size: 15, design: .monospaced)).autocorrectionDisabled()
                .textContentType(nil).labelsHidden().focused($focus, equals: .key).frame(maxWidth: 380)
                Button(shown ? "Hide" : "Show") { shown.toggle() }.buttonStyle(FennecButtonStyle()).accessibilityLabel(shown ? "Hide the key" : "Show the key")
                keyButton("Paste", "⌘V", shortcut: KeyboardShortcut("v", modifiers: .command)) {
                    if let text = NSPasteboard.general.string(forType: .string) { train.key = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
            }.controlSize(.large)
            HStack(alignment: .top) {
                status
                Spacer()
                Button("Connect") { if train.sessionElsewhere != nil { leaving = true } else { train.connect() } }.buttonStyle(FennecButtonStyle(.primary)).keyboardShortcut(.defaultAction).disabled(!accepted)
            }.frame(minHeight: 44, alignment: .topLeading).padding(.top, Spacing.xs)
        }
    }
    private var accepted: Bool { if case .accepted = train.checkState { return true }; return false }
    /// What the server said of the fields, or of the saved server once connected.
    private var line: (kind: Glyph.Kind, text: String)? {
        switch train.checkState {
        case .accepted(let modal) where train.client != nil:
            modal ? (.done, "Modal is ready for training.") : (.warning, "Training needs a Modal token on the server’s Settings page.")
        case .accepted: (.done, "Your server accepts this key.")
        case .failed(let message): (.failed, message)
        case .checking, nil: nil
        }
    }
    @ViewBuilder private var status: some View {
        if train.checkState == .checking {
            HStack(spacing: Spacing.s) { Glyph(kind: .running); Text("Checking with your server…").font(.system(size: 15)) }.accessibilityElement(children: .combine)
        } else if let line { StatusLine(kind: line.kind, text: line.text) }
    }
}
