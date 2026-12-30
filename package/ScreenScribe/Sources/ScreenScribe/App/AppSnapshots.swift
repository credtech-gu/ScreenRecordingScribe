import AppKit
import SwiftUI

/// Developer-only screenshot tour used to produce documentation images:
/// `open -W -n -a ScreenRecordingScribe.app --args --snapshots <dir> --recording <mp4> --fixture <json>`.
@MainActor
enum AppSnapshots {
    static func runIfRequested(
        session: AnalysisSession,
        batch: BatchSession,
        selection: Binding<AppSection?>,
        openHelp: @escaping () -> Void
    ) async {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--snapshots"),
              arguments.indices.contains(flag + 1)
        else { return }

        let directory = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
        let recording = value("--recording", in: arguments).map { URL(fileURLWithPath: $0) }
        let fixture = value("--fixture", in: arguments).map { URL(fileURLWithPath: $0) }
        let second = value("--second", in: arguments).map { URL(fileURLWithPath: $0) }

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let window = await mainWindow() else { return }
        window.setContentSize(NSSize(width: 1_260, height: 800))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        await settle(800)

        if let recording {
            session.chooseRecording(url: recording)
        }
        selection.wrappedValue = .importRecording
        await settle(700)
        snapshot(window, to: directory.appendingPathComponent("01-import.png"))

        if let fixture {
            _ = session.openBatchDocument(at: fixture, sourceURL: recording)
            selection.wrappedValue = .review
            await settle(1_000)
            snapshot(window, to: directory.appendingPathComponent("02-review.png"))
        }

        selection.wrappedValue = .exports
        await settle(700)
        snapshot(window, to: directory.appendingPathComponent("03-export.png"))

        if let recording {
            var urls = [recording]
            if let second { urls.append(second) }
            batch.add(urls: urls)
            selection.wrappedValue = .batch
            await settle(700)
            snapshot(window, to: directory.appendingPathComponent("04-batch.png"))
            batch.clearAll()
        }

        selection.wrappedValue = .about
        await settle(600)
        snapshot(window, to: directory.appendingPathComponent("05-about.png"))

        openHelp()
        await settle(1_000)
        if let help = NSApp.windows.first(where: { $0.title == "ScreenRecordingScribe Help" }) {
            snapshot(help, to: directory.appendingPathComponent("06-help.png"))
        }

        NSApp.terminate(nil)
    }

    private static func value(_ name: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: name),
              arguments.indices.contains(index + 1)
        else { return nil }
        return arguments[index + 1]
    }

    private static func mainWindow() async -> NSWindow? {
        for _ in 0..<30 {
            if let window = NSApp.windows.first(where: { $0.contentView != nil && !($0 is NSPanel) }) {
                return window
            }
            await settle(200)
        }
        return nil
    }

    private static func settle(_ milliseconds: Int) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    private static func snapshot(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView else { return }
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = view.bitmapImageRepForCachingDisplay(in: bounds)
        else { return }
        view.cacheDisplay(in: bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: url)
    }
}
