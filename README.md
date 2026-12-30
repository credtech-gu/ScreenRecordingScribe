# ScreenRecordingScribe

Produce editable transcripts of the talk, visible activity, and on-screen text in screen-recording videos, all processed locally.

ScreenRecordingScribe is a native macOS research tool for turning screen recordings into reviewable, evidence-backed transcripts. It combines local speech recognition, speaker separation, OCR of sampled screen frames, and a time-aligned review workspace.

**[Download the latest macOS build](https://github.com/credtech-gu/ScreenRecordingScribe/releases/latest)**

![Import a screen-recording](docs/screenshots/01-import.png)

## Download and install

Requirements:

- Apple silicon Mac
- macOS 26 or later

1. Download `ScreenRecordingScribe-0.1.0-macos-arm64.zip` from [Releases](https://github.com/credtech-gu/ScreenRecordingScribe/releases/latest).
2. Unzip it and move **ScreenRecordingScribe.app** to Applications.
3. The app is ad-hoc signed, not notarised. On first launch, right-click the app and choose **Open**, or allow it under **System Settings → Privacy & Security**.

The first analysis downloads the speech and speaker models (about 750 MB) and compiles them for your Mac. After that, analysis works offline. No screen-recording or microphone permission is required: the app processes a video you already recorded.

## Review and correct

![Review transcript](docs/screenshots/02-review.png)

The Turn table is the default review surface. It shows each activity turn with its time range, speakers, talk, visible activity, and event count. Select a turn to edit its raw speech and screen events below the table.

- Drag the divider under the video to resize the video and transcript.
- Hide or show the video without leaving Review.
- Switch between the Turn table, Jordan/Henderson parallel transcript, and Jefferson/Mondada fixed-column transcript.
- Search filters the transcript.

## Export

![Export formats](docs/screenshots/03-export.png)

Formatted transcripts:

- **Jordan/Henderson [Word / LaTeX]** — timed parallel transcript of talk and visible activity, with inline screenshot thumbnails.
- **Jefferson/Mondada [Word / LaTeX]** — fixed-column conversation-analysis layout with pauses, screen tiers, and inline screenshots.
- **Simple transcript [TXT]** — plain timed transcript.

Analysis and interchange formats:

- **ELAN [EAF 3.0]** — alignable tiers for annotation and CAQDAS-style coding.
- **InqScribe [Tab-delimited TXT]** — start time, end time, speaker, and transcript records. Import at 1000 fps (milliseconds).
- **Spreadsheet [CSV]** — one row per activity turn.

Word and LaTeX exports also write every screenshot as a full-size JPEG in `screenshots/<recording>/`, named by time and activity so they are easy to identify.

## Batch

![Batch settings and export formats](docs/screenshots/04-batch.png)

Add several recordings to Batch and run them one at a time with shared settings. You can pause after the current recording, cancel the active recording, or cancel the whole batch. Completed transcripts remain available.

## Local by design

All speech recognition, speaker separation, OCR, and transcript generation run on this Mac. Model weights are downloaded once and reused offline. Recordings, audio, transcript text, and OCR excerpts are not uploaded.

## Help

Open **Help → ScreenRecordingScribe Help** or press **⌘?** for a concise guide to importing, reviewing, exporting, batching, and troubleshooting.

## Build from source

Requirements: Xcode 26 or later with the macOS 26 SDK, and an Apple silicon Mac.

```sh
git clone https://github.com/credtech-gu/ScreenRecordingScribe.git
cd ScreenRecordingScribe
./scripts/build_app.sh
open dist/ScreenRecordingScribe.app
```

Run the local checks:

```sh
swift run --package-path package/ScreenScribe ScreenScribeChecks
```

Package a release zip:

```sh
./scripts/package_release.sh
```

The built app is ad-hoc signed for local use. Distribution outside the lab should use an Apple Developer ID certificate and notarisation.

## Technology

- Swift and SwiftUI
- AVFoundation for media inspection and audio extraction
- [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) for multilingual speech recognition
- [SpeakerKit](https://github.com/argmaxinc/argmax-oss-swift) for speaker separation
- Apple Vision for OCR and image classification
- Core ML and the Neural Engine, with a GPU fallback

## Transcript conventions

The **Jordan/Henderson** view follows interaction-analysis practice: a timed parallel transcript that keeps talk and visible activity as separate streams.

Jordan, B., & Henderson, A. (1995). Interaction analysis: Foundations and practice. *Journal of the Learning Sciences, 4*(1), 39–103. <https://doi.org/10.1207/s15327809jls0401_2>

The **Jefferson/Mondada** view uses a fixed-column conversation-analysis layout, with talk and screen conduct on separate tiers and explicit pauses for silence.

Mondada, L. (2018). Multiple temporalities of language and body in interaction: Challenges for transcribing multimodality. *Research on Language and Social Interaction, 51*(1), 85–106. <https://doi.org/10.1080/08351813.2018.1413878>

## Development

Developed as a research tool by Thomas Hillman at [CREDtech](https://credtech.se) with support from the Swedish Research Council (Ref. 2025-04585).

## License

Copyright © 2026 Thomas Hillman / CREDtech. All rights reserved.
