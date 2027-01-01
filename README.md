<p align="center">
  <img src="docs/app-icon.png" width="120" alt="ScreenRecordingScribe app icon">
</p>

<h1 align="center">ScreenRecordingScribe</h1>

<p align="center">
  <a href="https://github.com/credtech-gu/ScreenRecordingScribe/releases/latest"><img src="https://img.shields.io/github/v/release/credtech-gu/ScreenRecordingScribe?display_name=tag&sort=semver&label=release" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&logoColor=white" alt="macOS 26 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon-arm64-black" alt="Apple silicon">
  <img src="https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white" alt="Swift 6.2">
  <img src="https://img.shields.io/badge/License-MIT-green" alt="MIT License">
  <img src="https://img.shields.io/badge/All%20processing-local-brightgreen" alt="All processing is local">
  <a href="https://github.com/credtech-gu/ScreenRecordingScribe/releases/latest"><img src="https://img.shields.io/github/downloads/credtech-gu/ScreenRecordingScribe/total?label=downloads" alt="Release downloads"></a>
</p>

<p align="center">
  Produce editable transcripts of the talk, visible activity, and on-screen text in screen-recording videos, all processed locally.
</p>

ScreenRecordingScribe is a native macOS research tool for turning screen recordings into reviewable, evidence-backed transcripts. It combines local speech recognition, speaker separation, OCR of sampled screen frames, and a time-aligned review workspace.

**[Download the latest macOS build](https://github.com/credtech-gu/ScreenRecordingScribe/releases/latest)**

![Import a screen-recording](docs/screenshots/01-import.png)

## Download and install

Requirements:

- Apple silicon Mac
- macOS 26 or later

1. Download the latest `.zip` from [Releases](https://github.com/credtech-gu/ScreenRecordingScribe/releases/latest).
2. Unzip it and move **ScreenRecordingScribe.app** to Applications.
3. The app is ad-hoc signed, not notarised. On first launch, right-click the app and choose **Open**, or allow it under **System Settings → Privacy & Security**.

## Import a screen-recording video
Select or drag-in a video screen-recording from a computer, tablet or mobile. Most common video formats are supported.
The first time you start an analysis, the speech and speaker models will be downloaded (about 750 MB) and compiled for your computer. After that, analysis works entirely offline.

## Review, correct and edit the transcript

![Review transcript](docs/screenshots/02-review.png)

Once the initial automated analysis is completed, start with the Turn table transcript view that shows each activity turn with its time range, speakers, talk, and described onscreen activity. Select a turn to move the video to that moment, then edit speech and onscreen activity descriptions as needed. Switch between the Turn table view and formated views following either Jordan/Henderson or Jefferson/Mondada transcription conventions. Search within a transcript to find specific described activty or spoken words.

## Export the transcript for reading or further analysis

![Export formats](docs/screenshots/03-export.png)

Formatted transcripts:

- **Jordan/Henderson [Word / LaTeX]** - timed parallel transcript of talk and visible activity, with inline screenshot thumbnails.
- **Jefferson/Mondada [Word / LaTeX]** — fixed-column conversation-analysis layout with pauses, screen tiers, and inline screenshots.
- **Simple transcript [TXT]** — plain timed transcript.

Word and LaTeX exports also write every screenshot as a full-size JPEG in `screenshots/<recording>/`, named by time and activity so they are easy to identify.

File-formats for continued analysis in other software:

- **ELAN [EAF 3.0]** — alignable tiers for annotation.
- **InqScribe [Tab-delimited TXT]** — start time, end time, speaker, and transcript records. Import at 1000 fps (milliseconds).
- **Spreadsheet [CSV]** — one row per activity turn.

## Batch processing

![Batch settings and export formats](docs/screenshots/04-batch.png)

Add several recordings to Batch and run them one at a time with shared settings.

## Local by design

All speech recognition, speaker separation, OCR, and transcript generation runs locally. Model weights are downloaded once and reused offline. Recordings, audio, transcript text, and OCR excerpts are never uploaded to the cloud.

## Technology

- Swift and SwiftUI
- AVFoundation for media inspection and audio extraction
- [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) for multilingual speech recognition
- [SpeakerKit](https://github.com/argmaxinc/argmax-oss-swift) for speaker separation
- Apple Vision for OCR and image classification
- Core ML and the Neural Engine, with a GPU fallback

## Transcript conventions

The **Jordan/Henderson** transcript view and export option follows interaction-analysis practice: a timed parallel transcript that keeps talk and visible activity as separate streams.

Jordan, B., & Henderson, A. (1995). Interaction analysis: Foundations and practice. *Journal of the Learning Sciences, 4*(1), 39–103. <https://doi.org/10.1207/s15327809jls0401_2>

The **Jefferson/Mondada** transcript view and export option uses a fixed-column conversation-analysis layout, with talk and screen conduct on separate tiers and explicit pauses for silence.

Mondada, L. (2018). Multiple temporalities of language and body in interaction: Challenges for transcribing multimodality. *Research on Language and Social Interaction, 51*(1), 85–106. <https://doi.org/10.1080/08351813.2018.1413878>

## Development

Developed as a research tool by Thomas Hillman at [CREDtech](https://credtech.se) with support from the Swedish Research Council (Ref. 2025-04585).

## License

Released under the [MIT License](LICENSE).
