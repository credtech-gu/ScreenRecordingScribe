import AppKit
import Foundation

enum AboutContent {
    static let name = "ScreenRecordingScribe"
    static let summary = "Produce editable transcripts of the talk, visible activity, and on-screen text in screen-recording videos, all processed locally with nothing shared to the cloud."
    static let labURL = URL(string: "https://credtech.se")

    static var developmentStatement: AttributedString {
        var statement = AttributedString("Developed as a research tool by Thomas Hillman at ")
        if let labURL {
            var link = AttributedString("CREDtech")
            link.link = labURL
            link.foregroundColor = .accentColor
            statement += link
        } else {
            statement += AttributedString("CREDtech")
        }
        statement += AttributedString(" with support from the Swedish Research Council (Ref. 2025-04585).")
        return statement
    }

    /// Credits for the standard macOS About panel: the same summary and
    /// development credit as the in-app page, without transcript conventions.
    static var panelCredits: NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        paragraph.alignment = .left
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph
        ]
        let credits = NSMutableAttributedString(
            string: summary + "\n\n",
            attributes: base
        )
        credits.append(NSAttributedString(
            string: "Developed as a research tool by Thomas Hillman at ",
            attributes: base
        ))
        if let labURL {
            var linkAttributes = base
            linkAttributes[.link] = labURL
            linkAttributes[.foregroundColor] = NSColor.linkColor
            credits.append(NSAttributedString(string: "CREDtech", attributes: linkAttributes))
        } else {
            credits.append(NSAttributedString(string: "CREDtech", attributes: base))
        }
        credits.append(NSAttributedString(
            string: " with support from the Swedish Research Council (Ref. 2025-04585).",
            attributes: base
        ))
        return credits
    }
}
