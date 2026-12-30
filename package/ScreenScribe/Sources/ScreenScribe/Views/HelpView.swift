import SwiftUI

struct HelpView: View {
    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("ScreenRecordingScribe Help")
                        .font(.title2.weight(.semibold))
                    Text("Turn a screen-recording into an editable, evidence-backed transcript.")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            Section("Getting started") {
                helpText("""
                1. Import a recording with File > Import Recording, or drag it onto the Import window.
                2. Choose the transcription language, screen sampling interval, and OCR quality.
                3. Select Analyse Locally. The first run also downloads the speech and speaker models.
                """)
            }

            Section("Review") {
                helpText("""
                The Turn table is the default view. Select a turn to edit its raw speech and screen events in the Event area below the table.

                Use the presentation picker for the Jordan/Henderson or Jefferson/Mondada layout. Drag the divider under the video to resize the video and transcript. Hide or show the video from the same bar.
                """)
            }

            Section("Export") {
                helpText("""
                Word and LaTeX exports contain the timed transcript with inline screenshot thumbnails. Full-size screenshots are saved beside the transcript in the screenshots folder.

                ELAN is the structured evidence format for coding. InqScribe exports tab-delimited time, speaker, and transcript records. CSV is one row per activity turn. TXT is a plain timed transcript.
                """)
            }

            Section("Batch") {
                helpText("""
                Add several recordings in Batch. They are analysed one at a time using the shared analysis and export settings. You can pause after the current recording, cancel the active recording, or cancel the whole batch without losing completed transcripts.
                """)
            }

            Section("Local processing") {
                helpText("""
                Speech recognition, speaker separation, OCR, and transcript generation run on this Mac. Model weights are downloaded once and reused offline. Recordings, audio, transcript text, and OCR excerpts are not uploaded.
                """)
            }

            Section("Troubleshooting") {
                helpText("""
                If analysis stops while optimizing models, quit and reopen the app. It will use the GPU and continue.

                If a recording has audio but no speech appears, check that the audio track contains speech. Silent recordings still produce a screen-only transcript.

                If a file will not open, confirm that it is a supported audio or video file and is not corrupt.
                """)
            }

            Section("More") {
                Text("See About in the sidebar for the transcript conventions and credits.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 620, minHeight: 560)
    }

    private func helpText(_ text: String) -> some View {
        Text(text)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}
