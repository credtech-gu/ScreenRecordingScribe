import AppKit
import SwiftUI
import ScreenScribeCore

@main
struct ScreenScribeApp: App {
    @State private var session = AnalysisSession()
    @State private var batch = BatchSession()
    private let snapshotsEnabled = CommandLine.arguments.contains("--snapshots")

    var body: some Scene {
        WindowGroup {
            AppShell(session: session, batch: batch, snapshotsEnabled: snapshotsEnabled)
                .frame(minWidth: 900, minHeight: 620)
        }
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1_180, height: 780)
        .commands {
            HelpCommands()
            CommandGroup(replacing: .appInfo) {
                Button("About \(AboutContent.name)") {
                    showAboutPanel()
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Import Recording…") {
                    NotificationCenter.default.post(name: .screenScribeImportRequested, object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save Transcript") {
                    _ = session.saveDocument()
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!session.canSaveDocument || !session.isDocumentDirty)
            }
            CommandGroup(after: .newItem) {
                Button("Show Batch") {
                    NotificationCenter.default.post(name: .screenScribeShowBatchRequested, object: nil)
                }
                .keyboardShortcut("b", modifiers: [.command, .option])
                Divider()
                Button("Start Batch") { batch.start() }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                    .disabled(!batch.canStart || session.isRunning)
                Button("Pause After Current") { batch.pauseAfterCurrent() }
                    .keyboardShortcut("p", modifiers: [.command, .option])
                    .disabled(!batch.isRunning || batch.pauseRequested)
                Button("Cancel Active Recording") { batch.cancelActive() }
                    .disabled(!batch.isRunning)
                Button("Cancel Entire Batch") { batch.cancelAll() }
                    .disabled(!batch.canCancelAll)
                Divider()
            }
        }

        Window("ScreenRecordingScribe Help", id: "help") {
            HelpView()
        }
        .defaultSize(width: 720, height: 640)
    }

    private func showAboutPanel() {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: AboutContent.name,
            .credits: AboutContent.panelCredits
        ]
        if let icon = NSApplication.shared.applicationIconImage {
            options[.applicationIcon] = icon
        }
        let info = Bundle.main.infoDictionary
        if let version = info?["CFBundleShortVersionString"] as? String {
            options[.applicationVersion] = version
        }
        if let build = info?["CFBundleVersion"] as? String {
            options[.version] = build
        }
        NSApplication.shared.orderFrontStandardAboutPanel(options: options)
    }
}

struct AppShell: View {
    @Bindable var session: AnalysisSession
    @Bindable var batch: BatchSession
    var snapshotsEnabled: Bool
    @Environment(\.openWindow) private var openWindow
    @State private var selection: AppSection? = .importRecording

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $selection, batch: batch, snapshotsEnabled: snapshotsEnabled)
                .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 220)
        } detail: {
            Group {
                switch selection ?? .importRecording {
                case .importRecording:
                    ImportView(session: session, batch: batch)
                case .batch:
                    BatchView(session: session, batch: batch)
                case .review:
                    ReviewView(session: session, snapshotsEnabled: snapshotsEnabled)
                case .exports:
                    ExportsView(session: session)
                case .about:
                    AboutView()
                }
            }
            .navigationTitle((selection ?? .importRecording).title)
        }
        .alert("ScreenRecordingScribe", isPresented: Binding(
            get: { session.errorMessage != nil },
            set: { if !$0 { session.errorMessage = nil } }
        )) {
            Button("OK") { session.errorMessage = nil }
        } message: {
            Text(session.errorMessage ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .screenScribeImportRequested)) { _ in
            selection = .importRecording
        }
        .onReceive(NotificationCenter.default.publisher(for: .screenScribeShowBatchRequested)) { _ in
            selection = .batch
        }
        .onReceive(NotificationCenter.default.publisher(for: .screenScribeTranscriptSaved)) { note in
            if let url = note.object as? URL {
                batch.markDocumentEdited(documentURL: url)
            }
        }
        .onChange(of: session.reviewRequestID) { _, _ in
            selection = .review
        }
        .onChange(of: batch.reviewRequestID) { _, _ in
            guard let documentURL = batch.reviewDocumentURL else { return }
            if session.openBatchDocument(at: documentURL, sourceURL: batch.reviewSourceURL) {
                selection = .review
            }
        }
        .task {
            await AppSnapshots.runIfRequested(
                session: session,
                batch: batch,
                selection: $selection,
                openHelp: { openWindow(id: "help") }
            )
        }
    }
}

extension Notification.Name {
    static let screenScribeImportRequested = Notification.Name("ScreenScribeImportRequested")
    static let screenScribeShowBatchRequested = Notification.Name("ScreenScribeShowBatchRequested")
    static let screenScribeTranscriptSaved = Notification.Name("ScreenScribeTranscriptSaved")
}
