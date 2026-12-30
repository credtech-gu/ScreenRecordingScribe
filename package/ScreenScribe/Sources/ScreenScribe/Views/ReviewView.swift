import AppKit
import AVFoundation
import AVKit
import SwiftUI
import ScreenScribeCore

enum TranscriptPresentation: String, CaseIterable, Identifiable {
    case table
    case interactionAnalysis
    case jefferson

    var id: String { rawValue }

    var title: String {
        switch self {
        case .interactionAnalysis: "Jordan/Henderson"
        case .jefferson: "Jefferson/Mondada"
        case .table: "Turn table"
        }
    }
}

struct ReviewView: View {
    @Bindable var session: AnalysisSession
    var snapshotsEnabled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presentation: TranscriptPresentation = .table
    @State private var selectedTurnID: String?
    @State private var evidenceRowID: String?
    @State private var evidenceText = ""
    @State private var evidenceSpeaker = ""
    @State private var player: AVPlayer?
    @State private var showVideo = true
    @State private var scrollTargetID: String?
    @State private var jeffersonCache = JeffersonRenderCache()

    var body: some View {
        Group {
            if let document = session.document {
                documentView(document)
            } else if session.isRunning {
                ContentUnavailableView {
                    Label(session.phase.title, systemImage: "waveform.and.magnifyingglass")
                } description: {
                    Text(session.progressDetail)
                } actions: {
                    ProgressView(value: session.progress)
                        .frame(width: 320)
                    Button("Cancel Analysis") { session.cancel() }
                }
            } else {
                ContentUnavailableView(
                    "No Transcript Yet",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("Choose a recording in Import, then run local analysis. The editable transcript will appear here.")
                )
            }
        }
        .navigationTitle("Review Transcript")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    _ = session.saveDocument()
                } label: {
                    Label("Save", systemImage: "square.and.arrow.down")
                }
                .disabled(!session.canSaveDocument || !session.isDocumentDirty)
                .help("Save edits back to the batch document (⌘S)")

            }
        }
        .onAppear {
            configurePlayer()
            if snapshotsEnabled { showVideo = false }
        }
        .onChange(of: session.selectedURL) { _, _ in
            configurePlayer(force: true)
        }
        .onDisappear { player?.pause() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                syncVideoToTranscript()
            }
        }
        .onChange(of: selectedTurnID) { _, _ in
            if let turn = selectedTurn {
                selectDefaultEvidenceRow(for: turn)
            }
            guard let turn = selectedTurn, let player else { return }
            let seconds = player.currentTime().seconds
            if !seconds.isFinite || seconds < turn.start || seconds > turn.end {
                seekToTurn(turn)
            }
        }
        .onChange(of: evidenceRowID) { _, _ in
            loadSelectedEvidenceRow()
        }
    }

    private func configurePlayer(force: Bool = false) {
        guard let url = session.selectedURL,
              FileManager.default.fileExists(atPath: url.path)
        else {
            player?.pause()
            player = nil
            return
        }
        if !force,
           let current = player?.currentItem?.asset as? AVURLAsset,
           current.url.standardizedFileURL == url.standardizedFileURL {
            return
        }
        player?.pause()
        let newPlayer = AVPlayer(url: url)
        newPlayer.actionAtItemEnd = .pause
        player = newPlayer
    }

    private func seekToTurn(_ turn: TranscriptActivityTurn) {
        seek(to: turn.start)
    }

    private func seek(to seconds: Double) {
        guard let player else { return }
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func scroll(_ proxy: ScrollViewProxy, to id: String) {
        if reduceMotion {
            proxy.scrollTo(id, anchor: .top)
        } else {
            withAnimation(.easeInOut(duration: 0.2)) {
                proxy.scrollTo(id, anchor: .top)
            }
        }
    }

    private func syncVideoToTranscript() {
        guard let player else { return }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return }
        guard let turn = session.activityTurn(at: seconds),
              selectedTurnID != turn.id
        else { return }
        selectedTurnID = turn.id
        scrollTargetID = turn.id
    }

    private func documentView(_ document: TranscriptDocument) -> some View {
        VStack(spacing: 0) {
            if let issue = session.speechIssue {
                speechIssueBanner(issue)
            }
            presentationBar
            if presentation != .table {
                Text(AppCopy.formattedTranscriptDisclaimer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(.bar)
            }
            Divider()
            if showVideo, let player {
                VSplitView {
                    videoPane(player)
                        .frame(minHeight: 120)
                    presentationContent(document)
                        .frame(minHeight: 400)
                }
            } else {
                presentationContent(document)
            }
        }
        .searchable(text: $session.searchQuery, placement: .toolbar, prompt: "Filter transcript")
    }

    private func videoPane(_ player: AVPlayer) -> some View {
        VStack(spacing: 0) {
            PlayerSurface(player: player)
                .frame(minHeight: 100, idealHeight: 220)
                .background(.black)
                .accessibilityLabel("Recording video")
            HStack(spacing: 12) {
                PlayheadClock(player: player)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(.bar)
        }
        .overlay(alignment: .bottom) {
            Capsule()
                .fill(.secondary.opacity(0.35))
                .frame(width: 42, height: 4)
                .padding(.bottom, 2)
                .allowsHitTesting(false)
        }
        .help("Drag the divider below the video to resize the video and transcript.")
    }

    @ViewBuilder
    private func presentationContent(_ document: TranscriptDocument) -> some View {
        switch presentation {
        case .interactionAnalysis:
            interactionAnalysisView(document)
        case .jefferson:
            jeffersonView(document)
        case .table:
            tableWithEvidence
        }
    }

    private var presentationBar: some View {
        HStack(spacing: 12) {
            Picker("Presentation", selection: $presentation) {
                ForEach(TranscriptPresentation.allCases) { presentation in
                    Text(presentation.title).tag(presentation)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 480)
            .accessibilityLabel("Transcript presentation")
            Button {
                showVideo.toggle()
            } label: {
                Label(
                    showVideo ? "Hide Video" : "Show Video",
                    systemImage: showVideo ? "eye.slash" : "eye"
                )
                .labelStyle(.titleAndIcon)
            }
            .controlSize(.small)
            .help(showVideo ? "Hide the video pane" : "Show the video pane")
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private func speechIssueBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "waveform.slash")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Speech not transcribed")
                    .font(.callout.weight(.semibold))
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.orange.opacity(0.12))
        .accessibilityElement(children: .combine)
    }

    // MARK: - Activity table

    private var tableWithEvidence: some View {
        VSplitView {
            turnTable
                .frame(minHeight: 150)
            if let turn = selectedTurn {
                evidenceWorkspace(turn)
                    .frame(minHeight: 240)
            } else {
                Text("Select a turn to edit its events.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    .padding(.horizontal, 14)
            }
        }
    }

    private var turnTable: some View {
        Table(session.filteredActivityTurns, selection: $selectedTurnID) {
            TableColumn("Time") { turn in
                Text(turn.timeRange)
                    .monospacedDigit()
                    .font(.caption)
            }
            .width(min: 92, ideal: 118, max: 140)

            TableColumn("Activity") { turn in
                VStack(alignment: .leading, spacing: 2) {
                    Text(turn.title)
                        .font(.callout.weight(.semibold))
                        .lineLimit(2)
                    Text(turn.contextLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .width(min: 130, ideal: 200, max: 270)

            TableColumn("Talk") { turn in
                VStack(alignment: .leading, spacing: 2) {
                    if !turn.speakers.isEmpty {
                        Text(turn.speakerLabel)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Text(turn.speech.isEmpty ? "—" : turn.speech)
                        .font(.body)
                        .lineLimit(4)
                }
                .padding(.vertical, 2)
            }
            .width(min: 170, ideal: 300)

            TableColumn("Visible activity") { turn in
                Text(turn.summary.isEmpty ? "—" : turn.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(.vertical, 2)
            }
            .width(min: 170, ideal: 280)

            TableColumn("Event") { turn in
                Button {
                    selectedTurnID = turn.id
                    selectDefaultEvidenceRow(for: turn)
                } label: {
                    Label("\(turn.sourceCount) events", systemImage: "list.bullet.rectangle")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Edit the raw speech utterances and screen events for this turn")
            }
            .width(min: 78, ideal: 100, max: 120)
        }
        .onChange(of: session.filteredActivityTurnIDs) { _, ids in
            if let selectedTurnID, !ids.contains(selectedTurnID) {
                self.selectedTurnID = nil
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first {
                Button("Edit Event Rows") { selectedTurnID = id }
            }
        } primaryAction: { ids in
            if let id = ids.first { selectedTurnID = id }
        }
    }

    // MARK: - Evidence workspace

    private func evidenceWorkspace(_ turn: TranscriptActivityTurn) -> some View {
        let rows = evidenceRows(for: turn)
        return VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Event")
                    .font(.headline)
                Text(turn.title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(rows.count) raw events")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)

            Divider()

            if rows.isEmpty {
                Text("No raw events for this turn.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    List(rows, selection: $evidenceRowID) { row in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: row.kind == .speech ? "waveform" : "display")
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(row.start.shortClock) · \(row.kind == .speech ? "Speech utterance" : "Screen event")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(row.content)
                                    .font(.callout)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.vertical, 2)
                        .tag(row.id)
                    }
                    .listStyle(.inset)
                    .frame(width: 380)

                    Divider()

                    evidenceEditor
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(.background)
            }
        }
        .frame(minHeight: 240, idealHeight: 300)
    }

    @ViewBuilder
    private var evidenceEditor: some View {
        if let row = selectedEvidenceRow {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(row.kind == .speech ? "Speech utterance" : "Screen event")
                        .font(.headline)
                    Text(row.timeRange)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                if row.kind == .speech {
                    TextField("Speaker", text: $evidenceSpeaker)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 170)
                } else {
                    LabeledValue(label: "Context", value: row.context ?? "Screen")
                }

                TextEditor(text: $evidenceText)
                    .font(.body)
                    .frame(minHeight: 82)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(.secondary.opacity(0.25))
                    )

                HStack(spacing: 10) {
                    Text("Changes update this transcript row; the recording and raw OCR remain unchanged.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    Button("Revert") { loadSelectedEvidenceRow() }
                        .disabled(!evidenceDirty)
                    Button("Save Changes") { saveEvidence() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!evidenceDirty)
                }
            }
            .padding(14)
        } else {
            Text("Select a raw event to edit it.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var selectedEvidenceRow: TranscriptRow? {
        guard let evidenceRowID else { return nil }
        return session.rowsByID[evidenceRowID]
    }

    private var evidenceDirty: Bool {
        guard let row = selectedEvidenceRow else { return false }
        return evidenceText != row.content || (row.kind == .speech && evidenceSpeaker != row.speaker)
    }

    private func selectDefaultEvidenceRow(for turn: TranscriptActivityTurn) {
        let rows = evidenceRows(for: turn)
        evidenceRowID = rows.first?.id
        if let first = rows.first {
            load(first)
        } else {
            evidenceText = ""
            evidenceSpeaker = ""
        }
    }

    private func loadSelectedEvidenceRow() {
        if let row = selectedEvidenceRow {
            load(row)
        } else {
            evidenceText = ""
            evidenceSpeaker = ""
        }
    }

    private func load(_ row: TranscriptRow) {
        evidenceText = row.content
        evidenceSpeaker = row.speaker
    }

    private func saveEvidence() {
        guard let row = selectedEvidenceRow else { return }
        session.updateRow(
            row,
            content: evidenceText,
            start: row.start,
            end: row.end,
            speaker: row.kind == .speech ? evidenceSpeaker : row.speaker
        )
        loadSelectedEvidenceRow()
    }

    // MARK: - Interaction Analysis view

    private var interactionAnalysisView: some View {
        interactionAnalysisView(session.document)
    }

    private func interactionAnalysisView(_ document: TranscriptDocument?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                if session.filteredActivityTurns.isEmpty {
                    ContentUnavailableView(
                        "No Activities",
                        systemImage: "rectangle.split.3x1",
                        description: Text("No activity turns match the current filter.")
                    )
                    .padding(.top, 32)
                } else {
                    ForEach(session.filteredActivityTurns) { turn in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(turn.timeRange)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(turn.title)
                                    .font(.headline)
                                Spacer(minLength: 0)
                                Text(turn.contextLabel)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            HStack(alignment: .top, spacing: 14) {
                                interactionStream(
                                    "Talk",
                                    value: turn.speech.isEmpty ? "—" : turn.speech,
                                    isQuote: true
                                )
                                Divider()
                                interactionStream(
                                    "Visible activity",
                                    value: turn.summary.isEmpty ? "—" : turn.summary
                                )
                                Divider()
                                interactionStream(
                                    "On-screen text",
                                    value: turn.ocrSummary.isEmpty ? "—" : turn.ocrSummary.joined(separator: "\n")
                                )
                            }

                            let figures = figureURLs(for: turn)
                            if !figures.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(alignment: .top, spacing: 10) {
                                        ForEach(figures, id: \.0) { url, time in
                                            EvidenceThumbnail(url: url, time: time)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(14)
                        .background(
                            selectedTurnID == turn.id
                                ? Color.accentColor.opacity(0.10)
                                : Color.secondary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(
                                    selectedTurnID == turn.id
                                        ? Color.accentColor.opacity(0.45)
                                        : Color.secondary.opacity(0.18)
                                )
                        )
                        .id(turn.id)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectedTurnID = turn.id
                            scrollTargetID = turn.id
                        }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction {
                            selectedTurnID = turn.id
                            scrollTargetID = turn.id
                        }
                    }
                }
            }
            .padding(16)
            }
            .onChange(of: scrollTargetID) { _, id in
                guard let id else { return }
                scroll(proxy, to: id)
            }
            .onAppear {
                if let selectedTurnID {
                    proxy.scrollTo(selectedTurnID, anchor: .top)
                }
            }
        }
        .background(.background)
    }

    private func interactionStream(_ label: String, value: String, isQuote: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(isQuote ? .body : .callout)
                .foregroundStyle(isQuote ? .primary : .secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Jefferson/Mondada view

    private func jeffersonView(_ document: TranscriptDocument) -> some View {
        let rendered = jeffersonCache.render(
            document: document,
            revision: session.documentRevision
        )
        let raw = rendered.raw
        let blocks = rendered.blocks
        let figures = session.figureNumberMap

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(blocks) { block in
                    JeffersonLineCard(
                        block: block,
                        figures: figures,
                        onSeek: { seek(to: block.startSeconds) }
                    )
                }

                DisclosureGroup("Fixed-column source") {
                    Text(raw)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                }
                .padding(.top, 8)
            }
            .padding(16)
        }
        .background(.background)
        .accessibilityLabel("Jefferson Mondada transcript")
    }

    private func figureURLs(for turn: TranscriptActivityTurn) -> [(URL, Double)] {
        turn.screenEventIDs.compactMap { id in
            session.figureEntriesByEventID[id]
        }
    }

    // MARK: - Selection

    private var selectedTurn: TranscriptActivityTurn? {
        guard let selectedTurnID else { return nil }
        return session.activityTurnsByID[selectedTurnID]
    }

    private func evidenceRows(for turn: TranscriptActivityTurn) -> [TranscriptRow] {
        turn.evidenceRowIDs.compactMap { session.rowsByID[$0] }
    }
}

/// Keeps the media clock isolated from the transcript. Its own 4 Hz updates
/// cannot invalidate the table, Jefferson view, or evidence editor.
private struct PlayheadClock: View {
    let player: AVPlayer
    @State private var seconds: Double = 0

    var body: some View {
        Text(seconds.transcriptClock)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .task(id: ObjectIdentifier(player)) {
                seconds = player.currentTime().seconds
                while !Task.isCancelled {
                    let value = player.currentTime().seconds
                    if value.isFinite, abs(value - seconds) > 0.04 {
                        seconds = value
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
    }
}

private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player {
            view.player = player
        }
    }
}

/// Memoises the expensive Jefferson render and parse. `body` runs on every
/// playhead tick; document content only changes when the revision changes.
@MainActor
private final class JeffersonRenderCache {
    struct Rendered {
        var raw: String
        var blocks: [JeffersonBlock]
    }

    private var revision = -1
    private var cached = Rendered(raw: "", blocks: [])

    func render(document: TranscriptDocument, revision: Int) -> Rendered {
        if revision != self.revision {
            let raw = JeffersonMondadaExporter().render(document: document)
            cached = Rendered(raw: raw, blocks: JeffersonBlockParser.parse(raw))
            self.revision = revision
        }
        return cached
    }
}

private struct JeffersonTier: Identifiable {
    let id = UUID()
    let key: String
    let text: String
}

private struct JeffersonBlock: Identifiable {
    let id: Int
    let startSeconds: Double
    let time: String
    let number: String
    let speaker: String
    let talk: String
    var tiers: [JeffersonTier]
}

private enum JeffersonBlockParser {
    static func parse(_ text: String) -> [JeffersonBlock] {
        var blocks: [JeffersonBlock] = []
        var current: JeffersonBlock?
        var index = 0

        func flush() {
            if var block = current {
                block = JeffersonBlock(
                    id: block.id,
                    startSeconds: block.startSeconds,
                    time: block.time,
                    number: block.number,
                    speaker: block.speaker,
                    talk: block.talk,
                    tiers: block.tiers
                )
                blocks.append(block)
            }
            current = nil
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.hasPrefix("Limits of this draft") || line.hasPrefix("Data") {
                break
            }
            if let header = parseHeader(line, index: index) {
                flush()
                current = header
                index += 1
                continue
            }
            if let tier = parseTier(line) {
                current?.tiers.append(tier)
            }
        }
        flush()
        return blocks
    }

    private static func parseHeader(_ line: String, index: Int) -> JeffersonBlock? {
        let trimmed = line.drop(while: { $0 == " " })
        guard let firstSpace = trimmed.firstIndex(of: " ") else { return nil }
        let time = String(trimmed[..<firstSpace])
        guard time.contains(":"), time.contains(".") else { return nil }
        var rest = trimmed[trimmed.index(after: firstSpace)...]
        while rest.first == " " { rest = rest.dropFirst() }
        guard rest.count >= 4 else { return nil }
        let number = String(rest.prefix(4)).trimmingCharacters(in: .whitespaces)
        rest = rest.dropFirst(4)
        guard rest.count >= 6 else { return nil }
        let speaker = String(rest.prefix(6)).trimmingCharacters(in: .whitespaces)
        rest = rest.dropFirst(6)
        let talk = String(rest).trimmingCharacters(in: .whitespaces)
        let parts = time.split(separator: ":")
        let minutes = parts.first.flatMap { Double($0) } ?? 0
        let seconds = parts.count > 1 ? (Double(parts[1]) ?? 0) : 0
        return JeffersonBlock(
            id: index,
            startSeconds: minutes * 60 + seconds,
            time: time,
            number: number,
            speaker: speaker,
            talk: talk,
            tiers: []
        )
    }

    private static func parseTier(_ line: String) -> JeffersonTier? {
        let prefix = "         "
        guard line.hasPrefix(prefix) else { return nil }
        let rest = line.dropFirst(prefix.count)
        let key = String(rest.prefix(6)).trimmingCharacters(in: .whitespaces)
        guard ["app", "scr", "ocr", "fig"].contains(key) else { return nil }
        let text = String(rest.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        return JeffersonTier(key: key, text: text)
    }
}

private struct JeffersonLineCard: View {
    let block: JeffersonBlock
    let figures: [Int: (URL, Double)]
    let onSeek: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(block.time)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text("#\(block.number)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                if !block.speaker.isEmpty {
                    Text(block.speaker)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                }
                Text(block.talk.isEmpty ? "—" : block.talk)
                    .font(.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(block.tiers) { tier in
                VStack(alignment: .leading, spacing: 2) {
                    switch tier.key {
                    case "app":
                        Text("⌘ \(tier.text)")
                            .font(.caption)
                            .foregroundStyle(.blue)
                    case "scr":
                        Text("▣ \(tier.text)")
                            .font(.caption)
                            .foregroundStyle(.green)
                    case "ocr":
                        Text("« \(tier.text)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    case "fig":
                        figureRow(tier.text)
                    default:
                        EmptyView()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(.secondary.opacity(0.16))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSeek)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onSeek() }
    }

    @ViewBuilder
    private func figureRow(_ text: String) -> some View {
        let numbers = figureNumbers(in: text)
        if !numbers.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(numbers, id: \.self) { number in
                        if let figure = figures[number] {
                            EvidenceThumbnail(url: figure.0, time: figure.1)
                        }
                    }
                }
            }
        } else if !text.isEmpty {
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }

    private static let figureExpression = try? NSRegularExpression(pattern: #"#fig\.(\d+)"#)

    private func figureNumbers(in text: String) -> [Int] {
        guard let expression = Self.figureExpression else { return [] }
        let ns = text as NSString
        return expression.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            Int(ns.substring(with: $0.range(at: 1)))
        }
    }
}

private struct EvidenceThumbnail: View {
    let url: URL
    let time: Double
    @State private var image: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                } else {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(.quaternary)
                        .overlay {
                            Image(systemName: "photo")
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: 190, height: 112)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(.secondary.opacity(0.25))
            )
            Text(time.transcriptClock)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .task(id: url) {
            image = await Task.detached(priority: .userInitiated) {
                Self.thumbnail(at: url, maxPixel: 640)
            }.value
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Screen still at \(time.transcriptClock)")
    }

    /// Downsamples the HEIC still off the main actor so opening a long
    /// transcript does not decode every figure synchronously.
    private nonisolated static func thumbnail(at url: URL, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

