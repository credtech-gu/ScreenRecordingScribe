import SwiftUI
import UniformTypeIdentifiers
import ScreenScribeCore
import ScreenScribePipeline

struct BatchView: View {
    @Bindable var session: AnalysisSession
    @Bindable var batch: BatchSession
    @State private var selection = Set<UUID>()
    @State private var showImporter = false
    @State private var showSettings = false
    @State private var showInspector = false
    @State private var showHistory = false
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            summaryBar
            if let stopMessage = batch.stopMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.tint)
                    Text(stopMessage)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button {
                        batch.stopMessage = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.thinMaterial)
                Divider()
            }
            Divider()
            if batch.queue.items.isEmpty {
                emptyState
            } else {
                table
            }
        }
        .navigationTitle("Batch")
        .toolbar { toolbar }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.movie, .video, .mpeg4Movie, .quickTimeMovie, .audiovisualContent],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                batch.add(urls: urls)
            case .failure(let error):
                batch.errorMessage = error.localizedDescription
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            batch.add(urls: urls)
            return true
        } isTargeted: { targeted in
            isTargeted = targeted
        }
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .inspector(isPresented: $showInspector) {
            inspector
                .inspectorColumnWidth(min: 280, ideal: 330, max: 420)
        }
        .sheet(isPresented: $showSettings) {
            BatchSettingsSheet(batch: batch)
        }
        .sheet(isPresented: $showHistory) {
            BatchHistorySheet(batch: batch)
        }
        .onChange(of: selection) { _, newValue in
            if !newValue.isEmpty { showInspector = true }
        }
        .alert("Batch", isPresented: Binding(
            get: { batch.errorMessage != nil },
            set: { if !$0 { batch.errorMessage = nil } }
        )) {
            Button("OK") { batch.errorMessage = nil }
        } message: {
            Text(batch.errorMessage ?? "")
        }
    }

    private var summaryBar: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(batch.summary.finished) of \(batch.summary.total) finished")
                    .font(.headline)
                HStack(spacing: 10) {
                    if batch.summary.running > 0 {
                        Text("\(batch.summary.running) running").foregroundStyle(.tint)
                    }
                    if batch.summary.queued > 0 {
                        Text("\(batch.summary.queued) queued").foregroundStyle(.secondary)
                    }
                    if batch.summary.failed > 0 {
                        Text("\(batch.summary.failed) failed").foregroundStyle(.red)
                    }
                    if batch.summary.cancelled > 0 {
                        Text("\(batch.summary.cancelled) cancelled").foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 3) {
                ProgressView(value: batch.summary.overallProgress)
                    .frame(width: 180)
                    .accessibilityLabel("Batch progress")
                    .accessibilityValue("\(Int(batch.summary.overallProgress * 100)) percent")
                if let eta = batch.estimatedRemainingText() {
                    Text(eta)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Add recordings to the batch", systemImage: "square.stack.3d.down.right")
        } description: {
            Text("Add recordings to transcribe them one at a time.")
        } actions: {
            Button("Add Recordings…") { showImporter = true }
                .buttonStyle(.borderedProminent)
            Button("Batch Settings…") { showSettings = true }
        }
    }

    private var table: some View {
        Table(batch.queue.items, selection: $selection) {
            TableColumn("File") { item in
                Label {
                    Text(item.displayName)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } icon: {
                    Image(systemName: icon(for: item.status))
                        .foregroundStyle(color(for: item.status))
                        .accessibilityLabel(item.status.title)
                }
                .help(item.sourceURL.path)
            }
            .width(min: 220, ideal: 300)

            TableColumn("Duration / Status") { item in
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.duration.map(\.shortClock) ?? "—")
                        .monospacedDigit()
                    Text(item.status == .running ? item.phase.title : item.status.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if item.isEdited {
                        Text("Edited")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .width(min: 120, ideal: 150)

            TableColumn("Progress") { item in
                HStack(spacing: 8) {
                    ProgressView(value: normalized(item))
                        .frame(width: 86)
                        .accessibilityLabel("Item progress")
                        .accessibilityValue("\(Int(normalized(item) * 100)) percent")
                    Text(item.progressText)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .leading)
                }
            }
            .width(min: 150, ideal: 170)

            TableColumn("Context") { item in
                Text(item.contextSummary ?? "—")
                    .font(.callout)
                    .lineLimit(2)
            }
            .width(min: 150, ideal: 200)

            TableColumn("Output / Error") { item in
                outputText(for: item)
                    .font(.caption)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            .width(min: 180, ideal: 260)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let id = ids.first, let item = batch.queue.items.first(where: { $0.id == id }) {
                Button("Open in Review") { batch.requestReview(for: item) }
                    .disabled(item.status != .completed)
                Button("Show Export Folder") { batch.revealExport(for: item) }
                    .disabled(item.exportDirectory == nil && item.exportedURLs.isEmpty)
                if item.status == .completed {
                    Button("Re-export All Formats") { batch.reexport(id) }
                        .disabled(batch.isRunning || item.exportDirectory == nil)
                }
                if item.status == .failed || item.status == .cancelled {
                    Button("Retry") { batch.retry(id) }
                }
                Divider()
                Button("Remove", role: .destructive) {
                    batch.remove(ids: ids)
                    selection.subtract(ids)
                }
                .disabled(ids.contains { id in
                    batch.queue.items.first { $0.id == id }?.status == .running
                })
            }
        } primaryAction: { ids in
            if let id = ids.first, let item = batch.queue.items.first(where: { $0.id == id }),
               item.status == .completed {
                batch.requestReview(for: item)
            }
        }
        .onChange(of: batch.itemIDs) { _, ids in
            selection.formIntersection(Set(ids))
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                showImporter = true
            } label: {
                Label("Add Recordings", systemImage: "plus")
            }
            .help("Add recordings to the batch")

            if batch.isRunning {
                Button {
                    batch.pauseAfterCurrent()
                } label: {
                    Label("Pause After Current", systemImage: "pause.fill")
                }
                .disabled(batch.pauseRequested)
                .help("Finish the current recording, then stop")
            } else {
                Button {
                    batch.start()
                } label: {
                    Label("Start", systemImage: "play.fill")
                }
                .disabled(!batch.canStart || session.isRunning)
                .help("Start the serial batch")
            }

            Menu {
                Button("Cancel Active Recording") { batch.cancelActive() }
                    .disabled(!batch.isRunning)
                Button("Cancel Entire Batch", role: .destructive) { batch.cancelAll() }
                    .disabled(!batch.canCancelAll)
            } label: {
                Label("Cancel", systemImage: "stop.fill")
            }
            .disabled(!batch.canCancelAll)
            .help("Cancel the active recording or the whole batch")

            Menu {
                Button("Remove Selected") {
                    batch.remove(ids: selection)
                    selection.removeAll()
                }
                .disabled(selection.isEmpty || selection.contains { id in
                    batch.queue.items.first { $0.id == id }?.status == .running
                })
                Divider()
                Button("Open Export Folder") { batch.openExportFolder() }
                Button("Recent Batches…") { showHistory = true }
                Button("Batch Settings…") { showSettings = true }
                Divider()
                Button("Clear Completed, Failed, and Cancelled") {
                    batch.clearFinished()
                    selection.removeAll()
                }
                .disabled(batch.summary.finished == 0)
                Button("Clear All", role: .destructive) {
                    batch.clearAll()
                    selection.removeAll()
                }
                .disabled(batch.queue.items.isEmpty || batch.isRunning)
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
        }
    }

    @ViewBuilder
    private var inspector: some View {
        if let item = selectedItem {
            Form {
                Section("Recording") {
                    LabeledValue(label: "File", value: item.displayName)
                    LabeledValue(label: "Source", value: item.sourceURL.path)
                    LabeledValue(label: "Duration", value: item.duration?.shortClock ?? "—")
                }
                Section("Status") {
                    LabeledValue(label: "State", value: item.status.title)
                    if item.status == .running {
                        ProgressView(value: normalized(item)) {
                            Text(item.phase.title)
                        }
                        Text(item.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let context = item.contextSummary {
                        LabeledValue(label: "Context", value: context)
                    }
                    if let error = item.errorMessage {
                        LabeledValue(label: "Error", value: error)
                    }
                    if item.isEdited {
                        LabeledValue(label: "Review", value: "Edited and saved after analysis")
                    }
                    if !item.exportWarnings.isEmpty {
                        LabeledValue(label: "Export warnings", value: item.exportWarnings.joined(separator: "\n"))
                    }
                    if !item.failedFormats.isEmpty {
                        LabeledValue(
                            label: "Failed formats",
                            value: item.failedFormats.map(\.title).joined(separator: "\n")
                        )
                    }
                }
                Section("Output") {
                    if let directory = item.exportDirectory {
                        LabeledValue(label: "Export folder", value: directory.path)
                    }
                    if let documentURL = item.documentURL {
                        LabeledValue(label: "Lossless document", value: documentURL.path)
                    }
                    if !item.exportedURLs.isEmpty {
                        LabeledValue(
                            label: "Files",
                            value: item.exportedURLs.map(\.lastPathComponent).joined(separator: "\n")
                        )
                    }
                }
                Section("Actions") {
                    Button("Open in Review") { batch.requestReview(for: item) }
                        .disabled(item.status != .completed)
                    Button("Show Export Folder") { batch.revealExport(for: item) }
                        .disabled(item.exportDirectory == nil && item.exportedURLs.isEmpty)
                    if item.status == .completed {
                        Button("Re-export All Formats") { batch.reexport(item.id) }
                            .disabled(batch.isRunning || item.exportDirectory == nil)
                    }
                    if item.status == .failed || item.status == .cancelled {
                        Button("Retry This Recording") { batch.retry(item.id) }
                    }
                }
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView(
                "No Item Selected",
                systemImage: "rectangle.stack",
                description: Text("Select a recording to inspect its status and outputs.")
            )
        }
    }

    private var selectedItem: BatchAnalysisItem? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return batch.queue.items.first { $0.id == id }
    }

    private func normalized(_ item: BatchAnalysisItem) -> Double {
        switch item.status {
        case .completed: 1
        case .queued: 0
        default: min(max(item.progress, 0), 1)
        }
    }

    private func icon(for status: BatchItemStatus) -> String {
        switch status {
        case .queued: "clock"
        case .running: "waveform"
        case .completed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .cancelled: "xmark.circle"
        }
    }

    private func color(for status: BatchItemStatus) -> Color {
        switch status {
        case .queued: .secondary
        case .running: .accentColor
        case .completed: .green
        case .failed: .red
        case .cancelled: .secondary
        }
    }

    @ViewBuilder
    private func outputText(for item: BatchAnalysisItem) -> some View {
        switch item.status {
        case .completed:
            if item.hasExportIssues {
                Text(item.exportWarnings.joined(separator: " "))
                    .foregroundStyle(.orange)
            } else if let directory = item.exportDirectory {
                Text(directory.path)
            } else if let documentURL = item.documentURL {
                Text(documentURL.path)
            } else {
                Text("Complete")
            }
        case .failed:
            Text(item.errorMessage ?? "Failed")
                .foregroundStyle(.red)
        case .cancelled:
            Text("The analysis was cancelled.")
                .foregroundStyle(.secondary)
        case .running:
            Text(item.detail)
                .foregroundStyle(.secondary)
        case .queued:
            Text("Waiting")
                .foregroundStyle(.secondary)
        }
    }
}

private struct BatchSettingsSheet: View {
    @Bindable var batch: BatchSession
    @Environment(\.dismiss) private var dismiss

    private var analysisFormats: [TranscriptFormat] {
        [.elan, .inqScribe, .csv]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Batch Settings")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
            Divider()
            Form {
                Section("Analysis") {
                    LabeledContent("Transcription language") {
                        TranscriptionLanguagePicker(identifier: $batch.settings.localeIdentifier)
                    }
                    LabeledContent("Sample screen every") {
                        Picker("Sample screen every", selection: $batch.settings.screenSamplingInterval) {
                            Text("0.5 seconds").tag(0.5)
                            Text("1 second").tag(1.0)
                            Text("2 seconds").tag(2.0)
                            Text("5 seconds").tag(5.0)
                        }
                        .labelsHidden()
                        .frame(width: 200, alignment: .trailing)
                    }
                    LabeledContent("OCR quality") {
                        Picker("OCR quality", selection: $batch.settings.ocrLevel) {
                            Text("Most accurate").tag("accurate")
                            Text("Quickest").tag("fast")
                        }
                        .labelsHidden()
                        .frame(width: 200, alignment: .trailing)
                    }
                }

                Section("Export folder") {
                    LabeledValue(label: "Root", value: batch.exportRoot.path)
                    Button("Choose Export Folder…") {
                        if let directory = ExportService().chooseDirectory() {
                            batch.exportRoot = directory
                        }
                    }
                    Text("Each batch gets a dated folder, and each recording gets its own subfolder.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Formatted transcripts") {
                    Text(AppCopy.formattedTranscriptDisclaimer)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    formatPair(
                        title: "Jordan/Henderson",
                        explanation: "Talk and visible activity with inline screenshots.",
                        word: .jordanHendersonWord,
                        latex: .jordanHendersonLatex
                    )
                    formatPair(
                        title: "Jefferson/Mondada",
                        explanation: "Fixed-column transcript with inline screenshots.",
                        word: .jeffersonMondadaWord,
                        latex: .jeffersonMondadaLatex
                    )
                    formatToggle(.plainText)
                }

                Section("Analysis") {
                    ForEach(analysisFormats) { format in
                        formatToggle(format)
                    }
                }

                if batch.selectedFormats.contains(.elan) {
                    Section("ELAN recording reference") {
                        Picker("Recording reference", selection: $batch.mediaPolicy) {
                            ForEach(ExportMediaPolicy.allCases, id: \.self) { policy in
                                Text(policy.title).tag(policy)
                            }
                        }
                        Text(batch.mediaPolicy.explanation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("ELAN needs to know where the original recording is. This applies only to ELAN exports.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Notifications") {
                    Toggle("Notify when a batch finishes or pauses", isOn: $batch.notificationsEnabled)
                    Text("Notification content contains aggregate counts only, never recording names.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 560, height: 620)
    }

    private func formatPair(
        title: String,
        explanation: String,
        word: TranscriptFormat,
        latex: TranscriptFormat
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("Word", isOn: formatBinding(word))
                .toggleStyle(.checkbox)
            Toggle("LaTeX", isOn: formatBinding(latex))
                .toggleStyle(.checkbox)
        }
    }

    private func formatBinding(_ format: TranscriptFormat) -> Binding<Bool> {
        Binding(
            get: { batch.selectedFormats.contains(format) },
            set: { isOn in
                if isOn {
                    batch.selectedFormats.insert(format)
                } else {
                    batch.selectedFormats.remove(format)
                }
            }
        )
    }

    private func formatToggle(_ format: TranscriptFormat) -> some View {
        Toggle(isOn: Binding(
            get: { batch.selectedFormats.contains(format) },
            set: { isOn in
                if isOn {
                    batch.selectedFormats.insert(format)
                } else {
                    batch.selectedFormats.remove(format)
                }
            }
        )) {
            VStack(alignment: .leading, spacing: 1) {
                Text(format.title)
                Text(format.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct BatchHistorySheet: View {
    @Bindable var batch: BatchSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Recent Batches")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
            Divider()

            if batch.recentBatches.isEmpty {
                ContentUnavailableView(
                    "No Previous Batches",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Completed and paused batches appear here so you can reopen their export folder or continue queued work.")
                )
            } else {
                List(batch.recentBatches) { entry in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "folder")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.name)
                                .font(.headline)
                            Text(entry.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 10) {
                                Text("\(entry.completed)/\(entry.total) completed")
                                if entry.failed > 0 {
                                    Text("\(entry.failed) failed").foregroundStyle(.red)
                                }
                                if entry.cancelled > 0 {
                                    Text("\(entry.cancelled) cancelled").foregroundStyle(.secondary)
                                }
                                if entry.queued > 0 {
                                    Text("\(entry.queued) queued").foregroundStyle(.orange)
                                }
                            }
                            .font(.caption)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 6) {
                            Button("Load") {
                                batch.openBatch(at: entry.batchDirectory)
                                dismiss()
                            }
                            .disabled(batch.isRunning)
                            Button("Open Folder") {
                                batch.revealBatch(entry)
                            }
                            .buttonStyle(.borderless)
                            Button("Forget") {
                                batch.forgetBatch(entry)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 5)
                }
            }
        }
        .frame(width: 660, height: 480)
    }
}
