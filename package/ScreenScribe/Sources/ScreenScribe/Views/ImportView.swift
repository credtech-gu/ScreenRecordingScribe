import SwiftUI
import UniformTypeIdentifiers

struct ImportView: View {
    @Bindable var session: AnalysisSession
    @Bindable var batch: BatchSession
    @State private var settings = AnalysisSettings(
        localeIdentifier: TranscriptionLanguage.automaticIdentifier
    )
    @State private var isTargeted = false
    @State private var showFileImporter = false

    var body: some View {
        Form {
            Section {
                importCard
            }

            if session.isRunning {
                Section("Progress") {
                    ProgressView(value: session.progress) {
                        Text(session.phase.title)
                    }
                    Text(session.progressDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Cancel Analysis") { session.cancel() }
                }
            }

            Section("Analysis") {
                LabeledContent("Transcription language") {
                    TranscriptionLanguagePicker(identifier: $settings.localeIdentifier)
                }
                LabeledContent("Sample screen every") {
                    Picker("Sample screen every", selection: $settings.screenSamplingInterval) {
                        Text("0.5 seconds").tag(0.5)
                        Text("1 second").tag(1.0)
                        Text("2 seconds").tag(2.0)
                        Text("5 seconds").tag(5.0)
                    }
                    .labelsHidden()
                    .frame(width: 200, alignment: .trailing)
                }
                LabeledContent("OCR quality") {
                    Picker("OCR quality", selection: $settings.ocrLevel) {
                        Text("Most accurate").tag("accurate")
                        Text("Quickest").tag("fast")
                    }
                    .labelsHidden()
                    .frame(width: 200, alignment: .trailing)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Import Recording")
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.movie, .video, .mpeg4Movie, .quickTimeMovie, .audiovisualContent],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                accept(urls)
            case .failure(let error):
                session.errorMessage = error.localizedDescription
            }
        }
    }

    private var importCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Image(systemName: "rectangle.and.text.magnifyingglass")
                    .font(.system(size: 30))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.selectedURL?.lastPathComponent ?? "Choose a screen-recording")
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let selected = session.selectedURL {
                        Text(selected.path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if batch.summary.queued > 0 {
                        Text("\(batch.summary.queued) queued for Batch")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(session.selectedURL == nil ? "Choose Recording…" : "Choose Another…") {
                    showFileImporter = true
                }
                if session.selectedURL != nil {
                    Button("Analyse Locally") {
                        session.start(settings: settings)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.isRunning || batch.isRunning)
                    Button("Add to Batch") {
                        if let url = session.selectedURL { batch.add(urls: [url]) }
                    }
                    .disabled(session.isRunning)
                }
                if session.isRunning {
                    Button("Cancel") {
                        session.cancel()
                    }
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.background.secondary)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    isTargeted ? Color.accentColor : Color.secondary.opacity(0.25),
                    style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: [6, 4])
                )
        )
        .dropDestination(for: URL.self) { urls, _ in
            accept(urls)
            return !urls.isEmpty
        } isTargeted: { targeted in
            isTargeted = targeted
        }
    }

    private func accept(_ urls: [URL]) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = existing.first else { return }
        session.chooseRecording(url: first)
        if existing.count > 1 {
            batch.add(urls: Array(existing.dropFirst()))
        }
    }
}
