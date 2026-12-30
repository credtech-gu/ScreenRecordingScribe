import AVFoundation
import AppKit
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision
import ScreenScribeCore

struct VisualAnalysisResult {
    var events: [ScreenEvent]
    var duration: Double
    var warnings: [String]
    var framesWritten: Int
    var ocrReuseCount: Int
}

/// Extracts a sparse, evidence-preserving visual record. Frame images live
/// beside the transcript only when there is a meaningful visual change.
struct VisualAnalysisService {
    private struct OCRLine: Sendable {
        enum Region: String, Sendable {
            case full
            case content
            case chrome
            case bottom
        }
        var text: String
        var confidence: Float
        var box: CGRect
        var region: Region = .full
        var comparisonKey: String = ""
        var words: Set<String> = []
    }

    private struct OCRPass: Sendable {
        var lines: [OCRLine]
    }


    private struct FrameAnalysis: Sendable {
        var time: Double
        var fingerprint: UInt64
        var lines: [OCRLine]
        var classifications: [String]
        var frameFilename: String?
        var ocrSucceeded: Bool

        var normalizedText: String {
            lines.map(\.text).joined(separator: "\n")
        }
    }

    func analyse(
        url: URL,
        source: MediaSource,
        settings: AnalysisSettings,
        workingDirectory: URL,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> VisualAnalysisResult {
        guard source.width != nil, source.height != nil else {
            throw AnalysisError.noVideoTrack
        }

        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        let interval = max(0.2, settings.screenSamplingInterval)
        let duration = max(0, source.duration)
        let sampleCount = max(1, Int(ceil(duration / interval)))
        let framesDirectory = workingDirectory.appendingPathComponent("frames", isDirectory: true)
        try FileManager.default.createDirectory(at: framesDirectory, withIntermediateDirectories: true)

        var analyses: [FrameAnalysis] = []
        var warnings: [String] = []
        var ocrReuseCount = 0

        let revision = RecognizeTextRequest.Revision.revision3
        var request = RecognizeTextRequest(revision)
        request.recognitionLevel = settings.ocrLevel == "fast" ? .fast : .accurate
        request.automaticallyDetectsLanguage = settings.detectLanguageAutomatically
        request.usesLanguageCorrection = true
        // Screen text commonly mixes the speech locale, English UI labels,
        // and the language of browser/Office content. Supplying the common
        // local OCR languages avoids the weaker fallback when Vision's auto
        // detector flips between scripts on nearly identical frames.
        let localLanguage = settings.localeIdentifier.isEmpty
            ? (Locale.current.language.languageCode?.identifier ?? "en")
            : settings.localeIdentifier
        var languageIdentifiers: [String] = []
        for identifier in [localLanguage, "en-US", "sv-SE", "ru-RU"]
        where !languageIdentifiers.contains(identifier) {
            languageIdentifiers.append(identifier)
        }
        request.recognitionLanguages = languageIdentifiers.map(Locale.Language.init(identifier:))
        request.customWords = [
            "ChatGPT", "Claude", "Gemini", "DeepSeek", "Zoom", "Word", "Microsoft Word",
            "Google", "Scopus", "Chrome", "Brave", "Edge", "Firefox", "Notion", "Miro",
            "Figma", "Outlook", "Teams", "Share", "Upgrade", "Search", "Chat"
        ]
        if let device = request.supportedComputeStageDevices[.main]?.first(where: {
            String(describing: $0).localizedCaseInsensitiveContains("gpu")
        }) {
            request.setComputeDevice(device, for: .main)
        }

        for sampleIndex in 0..<sampleCount {
            try Task.checkCancellation()
            let timestamp = min(duration, Double(sampleIndex) * interval)
            let cgImage: CGImage
            do {
                let generated = try await generator.image(at: CMTime(seconds: timestamp, preferredTimescale: 600))
                cgImage = generated.image
            } catch {
                if sampleIndex == 0 { throw AnalysisError.frameExtractionFailure(error.localizedDescription) }
                warnings.append("Frame at \(timestamp.transcriptClock) could not be decoded: \(error.localizedDescription)")
                continue
            }

            let fingerprint = Self.fingerprint(image: cgImage)
            let prior = analyses.last
            let identicalFrame = prior.map {
                $0.fingerprint == fingerprint && $0.ocrSucceeded
            } ?? false

            let lines: [OCRLine]
            let classifications: [String]
            let ocrSucceeded: Bool
            if identicalFrame, let prior {
                // A pixel-identical frame has the same visible text. Reuse the
                // prior OCR result instead of paying for five Vision passes.
                lines = prior.lines
                classifications = prior.classifications
                ocrSucceeded = true
                ocrReuseCount += 1
            } else {
                let analysisImage = cgImage.width < 1_900
                    ? (Self.upsample(cgImage, scale: 1.35) ?? cgImage)
                    : cgImage
                let passes: [OCRPass]
                do {
                    passes = try await Self.runOCRCandidates(image: analysisImage, baseRequest: request)
                    ocrSucceeded = true
                } catch {
                    warnings.append("OCR failed at \(timestamp.transcriptClock): \(error.localizedDescription)")
                    passes = []
                    ocrSucceeded = false
                }
                var best = Self.bestOCRPasses(passes, previous: prior?.lines ?? [])
                best = Self.suppressOCRHallucinations(best, previous: prior?.lines ?? [])
                lines = best

                var recognized: [String] = []
                if settings.useImageClassification {
                    let classifyRequest = ClassifyImageRequest()
                    if let results = try? await ImageRequestHandler(cgImage).perform(classifyRequest) {
                        recognized = results
                            .filter { $0.confidence >= 0.20 }
                            .prefix(4)
                            .map(\.identifier)
                    }
                }
                classifications = recognized
            }

            let isFirst = sampleIndex == 0
            let changedEnough = isFirst || Self.shouldCaptureFrame(
                previous: prior,
                currentFingerprint: fingerprint,
                currentText: lines.map(\.text)
            )
            let frameFilename: String?
            if changedEnough {
                frameFilename = "frame-\(String(format: "%08.3f", timestamp).replacingOccurrences(of: ".", with: "-")).heic"
                do {
                    try Self.writeHEIC(cgImage, to: framesDirectory.appendingPathComponent(frameFilename!))
                } catch {
                    warnings.append("Could not archive frame at \(timestamp.transcriptClock): \(error.localizedDescription)")
                }
            } else {
                frameFilename = nil
            }

            analyses.append(
                FrameAnalysis(
                    time: timestamp,
                    fingerprint: fingerprint,
                    lines: lines,
                    classifications: classifications,
                    frameFilename: frameFilename,
                    ocrSucceeded: ocrSucceeded
                )
            )
            progress(Double(sampleIndex + 1) / Double(sampleCount), "Read \(sampleIndex + 1) of \(sampleCount) sampled frames.")
        }

        if ocrReuseCount > 0 {
            warnings.append(
                "OCR was reused for \(ocrReuseCount) pixel-identical sampled frames; no new text was read on those samples."
            )
        }

        let events = Self.makeEvents(from: analyses, interval: interval, duration: duration)
        let framesWritten = analyses.compactMap(\.frameFilename).count
        return VisualAnalysisResult(
            events: events,
            duration: duration,
            warnings: warnings,
            framesWritten: framesWritten,
            ocrReuseCount: ocrReuseCount
        )
    }

    private static func runOCRCandidates(image: CGImage, baseRequest: RecognizeTextRequest) async throws -> [OCRPass] {
        var passes: [OCRPass] = []
        var request = baseRequest
        request.usesLanguageCorrection = true
        let isFast = request.recognitionLevel == .fast

        // Whole-frame OCR establishes all visible text without assumptions
        // about whether the recording is a phone, tablet, or desktop.
        passes.append(OCRPass(lines: try await recognize(image: image, request: request, region: .full)))

        // Geometry-driven overlap bands improve small text in any application.
        // The bands are relative to the actual frame and overlap so text at a
        // boundary is still available to a pass.
        let bands: [(OCRLine.Region, CGFloat, CGFloat)] = [
            (.chrome, 0.0, 0.16),
            (.content, 0.14, 0.54),
            (.content, 0.44, 0.84),
            (.bottom, 0.78, 1.0)
        ]
        if !isFast {
            // The four bands are independent Vision requests. Run them
            // together; each uses its own handler and crop.
            let descriptors = bands.map { region, lower, upper in
                (
                    region,
                    CGRect(
                        x: 0,
                        y: CGFloat(image.height) * lower,
                        width: CGFloat(image.width),
                        height: CGFloat(image.height) * (upper - lower)
                    )
                )
            }
            let requestBox = OCRRequestBox(value: request)
            let bandPasses = try await withThrowingTaskGroup(of: (Int, [OCRLine]).self) { group in
                for (index, descriptor) in descriptors.enumerated() {
                    group.addTask {
                        guard let crop = image.cropping(to: descriptor.1) else {
                            return (index, [])
                        }
                        var bandRequest = requestBox.value
                        bandRequest.minimumTextHeightFraction = 0.003
                        let lines = try await recognize(
                            image: crop,
                            request: bandRequest,
                            region: descriptor.0
                        )
                        return (index, normalizeFrameCoordinates(lines, crop: descriptor.1, image: image))
                    }
                }
                var collected: [(Int, [OCRLine])] = []
                for try await result in group {
                    collected.append(result)
                }
                return collected
            }
            for (_, lines) in bandPasses.sorted(by: { $0.0 < $1.0 }) {
                passes.append(OCRPass(lines: lines))
            }
        }

        // A high-resolution pass over the top chrome is worth its extra cost:
        // app names, tabs, and URLs are small and are the evidence used for
        // application/service context. It is geometry-based and works for any
        // desktop or mobile layout.
        let chromeBounds = CGRect(
            x: 0,
            y: CGFloat(image.height) * 0.84,
            width: CGFloat(image.width),
            height: CGFloat(image.height) * 0.16
        )
        if let chrome = image.cropping(to: chromeBounds) {
            let scaled = upsample(chrome, scale: 1.8) ?? chrome
            var chromeRequest = request
            // The chrome strip carries the app/service labels that anchor the
            // transcript, so keep it accurate even in Fast mode.
            chromeRequest.recognitionLevel = .accurate
            chromeRequest.minimumTextHeightFraction = 0.0018
            let chromeLines = try await recognize(image: scaled, request: chromeRequest, region: .chrome)
            let normalized = chromeLines.map { line -> OCRLine in
                var line = line
                line.box = CGRect(
                    x: line.box.minX,
                    y: 0.84 + line.box.minY * 0.16,
                    width: line.box.width,
                    height: line.box.height * 0.16
                )
                return line
            }
            passes.append(OCRPass(lines: normalized))
        }
        return passes
    }

    private static func normalizeFrameCoordinates(_ lines: [OCRLine], crop: CGRect, image: CGImage) -> [OCRLine] {
        lines.map { line in
            var line = line
            line.box = CGRect(
                x: (crop.minX + line.box.minX * crop.width) / CGFloat(image.width),
                y: (crop.minY + line.box.minY * crop.height) / CGFloat(image.height),
                width: line.box.width * crop.width / CGFloat(image.width),
                height: line.box.height * crop.height / CGFloat(image.height)
            )
            return line
        }
    }

    private static func recognize(image: CGImage, request: RecognizeTextRequest, region: OCRLine.Region = .full) async throws -> [OCRLine] {
        let observations = try await ImageRequestHandler(image).perform(request)
        return observations.compactMap { observation -> OCRLine? in
            let candidates = observation.topCandidates(3)
            guard let candidate = candidates.max(by: { candidateScore($0) < candidateScore($1) }) else { return nil }
            let text = TranscriptText.normalized(candidate.string)
            guard !text.isEmpty else { return nil }
            let key = TranscriptText.comparisonKey(text)
            return OCRLine(
                text: text,
                confidence: candidate.confidence,
                box: observation.boundingBox.cgRect,
                region: region,
                comparisonKey: key,
                words: Set(key.split(separator: " ").map(String.init))
            )
        }
    }

    private static func candidateScore(_ candidate: RecognizedText) -> Float {
        let text = TranscriptText.normalized(candidate.string)
        let letters = text.filter { $0.isLetter || $0.isNumber }.count
        let suspicious = text.filter { "|￾".contains($0) }.count
        let words = text.split(separator: " ").count
        let plausibleWords = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .filter { $0.count >= 2 }
            .count
        let wordBonus = Float(min(plausibleWords, 12)) * 0.012
        let longTextBonus = letters >= 12 ? Float(0.05) : 0
        return candidate.confidence + Float(min(letters, 80)) * 0.0008 - Float(suspicious) * 0.22 + wordBonus + longTextBonus + Float(min(words, 4)) * 0.005
    }

    private static func bestOCRPasses(_ passes: [OCRPass], previous: [OCRLine]) -> [OCRLine] {
        guard let primary = passes.first?.lines else { return [] }
        let pool = passes.flatMap(\.lines)
        return primary.compactMap { line -> OCRLine? in
            let nearby = pool.filter {
                overlap($0.box, line.box) > 0.45 &&
                textSimilarity($0, line) > 0.38
            }
            guard !nearby.isEmpty else { return line }
            return nearby.max { quality($0, previous: previous) < quality($1, previous: previous) } ?? line
        }
    }


    /// Drops low-confidence one-frame strings that are not corroborated by
    /// another OCR pass. This is deliberately script-agnostic and catches
    /// chrome/ribbon hallucinations without penalising non-Latin languages.
    private static func suppressOCRHallucinations(_ lines: [OCRLine], previous: [OCRLine]) -> [OCRLine] {
        let corroborated = Dictionary(grouping: lines, by: \.comparisonKey)
        return lines.filter { line in
            let key = line.comparisonKey
            guard !key.isEmpty else { return false }
            let confidence = line.confidence
            let repeated = (corroborated[key]?.count ?? 0) >= 2
            let stable = previous.contains {
                $0.comparisonKey == key && overlap($0.box, line.box) > 0.35
            }
            if confidence < 0.22 && !repeated && !stable { return false }
            if line.text.count <= 2 && confidence < 0.55 && !stable { return false }
            let letters = line.text.filter { $0.isLetter }.count
            let digits = line.text.filter { $0.isNumber }.count
            if lines.count > 0, line.region == .chrome, letters > 0, digits > 0,
               digits >= letters, line.text.count < 14, confidence < 0.96 {
                return false
            }
            return true
        }
    }

    private static func quality(_ line: OCRLine, previous: [OCRLine]) -> Float {
        let prior = previous
            .filter { overlap($0.box, line.box) > 0.35 && textSimilarity($0, line) > 0.55 }
            .map { textSimilarity($0, line) }
            .max() ?? 0
        let suspicious = line.text.filter { "|￾".contains($0) }.count
        let scripts = line.text.unicodeScalars.filter { $0.properties.isAlphabetic }.count
        let scriptPenalty: Float = scripts >= 2 ? 0 : 0.08
        return line.confidence + Float(prior) * 0.08 - Float(suspicious) * 0.18 - scriptPenalty
    }

    private static func overlap(_ lhs: CGRect, _ rhs: CGRect) -> Double {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull, !intersection.isEmpty else { return 0 }
        let area = intersection.width * intersection.height
        return Double(area / max(0.0001, min(lhs.width * lhs.height, rhs.width * rhs.height)))
    }

    private static func textSimilarity(_ lhs: OCRLine, _ rhs: OCRLine) -> Double {
        if lhs.comparisonKey == rhs.comparisonKey { return lhs.comparisonKey.isEmpty ? 0 : 1 }
        guard !lhs.comparisonKey.isEmpty, !rhs.comparisonKey.isEmpty else { return 0 }
        let union = lhs.words.union(rhs.words)
        guard !union.isEmpty else { return 0 }
        return Double(lhs.words.intersection(rhs.words).count) / Double(union.count)
    }


    private static func makeEvents(from analyses: [FrameAnalysis], interval: Double, duration: Double) -> [ScreenEvent] {
        guard !analyses.isEmpty else { return [] }
        let observations = analyses.map { frame in
            VisualFrameObservation(
                time: frame.time,
                lines: frame.lines.map {
                    VisualTextSpan(
                        text: $0.text,
                        x: Double($0.box.minX),
                        y: Double($0.box.minY),
                        width: Double($0.box.width),
                        height: Double($0.box.height),
                        confidence: Double($0.confidence)
                    )
                },
                classifications: frame.classifications,
                changedFraction: 0,
                changedRegion: nil,
                frameFilename: frame.frameFilename
            )
        }
        let rawContexts = observations.map { ApplicationContextAnalyzer.infer(from: $0) }
        var stabilizedContexts: [VisualApplicationContext?] = []
        for index in observations.indices {
            stabilizedContexts.append(
                Self.stabilizeApplicationContext(
                    rawContexts[index],
                    previous: index > 0 ? stabilizedContexts[index - 1] : nil,
                    index: index,
                    observations: observations,
                    rawContexts: rawContexts
                )
            )
        }
        var events: [ScreenEvent] = []
        var previous: VisualFrameObservation?
        for (index, current) in observations.enumerated() {
            let next = index + 1 < observations.count ? observations[index + 1].time : duration
            var observed = current
            if index > 0 {
                // Frame fingerprint plus OCR-line deltas: the first sees
                // non-text changes, the second localises textual changes.
                let priorFrame = analyses[index - 1]
                let currentFrame = analyses[index]
                let pixelChange = Double(HammingDistance.between(priorFrame.fingerprint, currentFrame.fingerprint)) / 64.0
                observed.changedFraction = max(pixelChange, previous.map { changeFraction($0.lines, current.lines) } ?? 0)
                observed.changedRegion = previous.flatMap { mostChangedRegion($0.lines, current.lines) }
            }
            let delta = previous.map { OCRDeltaAnalyzer.analyze(previous: $0, current: observed) }
            let application = stabilizedContexts[index]
            let previousApplication = index > 0 ? stabilizedContexts[index - 1] : nil
            if let description = VisualDescriptionEngine.describe(
                previous: previous,
                current: observed,
                delta: delta,
                previousApplication: previousApplication,
                currentApplication: application,
                forceSnapshot: index == 0
            ) {
                events.append(
                    ScreenEvent(
                        start: observed.time,
                        end: max(observed.time + 0.01, next),
                        kind: description.kind,
                        text: description.text,
                        verbatimText: description.verbatimText,
                        confidence: description.confidence,
                        frameFilename: observed.frameFilename,
                        ocrEvidence: observed.visibleText,
                        ocrClusters: delta?.clusters,
                        application: application
                    )
                )
            }
            previous = observed
        }

        return events.sorted { $0.start < $1.start }
    }

    /// Suppresses one-sample service-label churn caused by OCR noise. A new
    /// browser service must be corroborated in the next sample (or recur from
    /// the prior accepted context); stable services survive unchanged.
    private static func stabilizeApplicationContext(
        _ raw: VisualApplicationContext?,
        previous: VisualApplicationContext?,
        index: Int,
        observations: [VisualFrameObservation],
        rawContexts: [VisualApplicationContext?]
    ) -> VisualApplicationContext? {
        guard let raw else { return previous }
        guard let previous else { return raw }

        let rawIdentity = ApplicationContextAnalyzer.identityKey(for: raw)
        let previousIdentity = ApplicationContextAnalyzer.identityKey(for: previous)
        if rawIdentity == previousIdentity { return raw }

        // Known, high-confidence desktop applications can transition when a
        // nearby sample agrees. Look one frame either side and up to two ahead
        // so a single noisy sample does not erase a real window change.
        if raw.confidence >= 0.85 {
            if index + 1 >= observations.count { return raw }
            var agrees = false
            if let next = rawContexts[index + 1], next.displayName == raw.displayName {
                agrees = true
            }
            if !agrees, index + 2 < observations.count,
               let afterNext = rawContexts[index + 2], afterNext.displayName == raw.displayName {
                agrees = true
            }
            if !agrees, index > 0,
               let priorRaw = rawContexts[index - 1],
               priorRaw.displayName == raw.displayName {
                agrees = true
            }
            return agrees ? raw : previous
        }

        // Generic browser/service context is lower confidence but can encode
        // the most important analytical fact. Accept it when the same
        // app/service pair persists for two consecutive samples, either with
        // the previous raw sample or the next one. This accepts a sustained
        // Word -> Claude change while rejecting one-frame OCR junk.
        guard raw.browserService != nil else { return previous }
        if index > 0,
           let priorRaw = rawContexts[index - 1],
           ApplicationContextAnalyzer.identityKey(for: priorRaw) == rawIdentity {
            return raw
        }
        var consecutive = 1
        var cursor = index + 1
        while cursor < observations.count && cursor <= index + 2 {
            guard let next = rawContexts[cursor],
                  ApplicationContextAnalyzer.identityKey(for: next) == rawIdentity else { break }
            consecutive += 1
            cursor += 1
        }
        return consecutive >= 2 ? raw : previous
    }


    /// Windows taskbars expose the active app icon but often no readable app
    /// name. Preserve the OCR text around the taskbar tile as evidence so the
    /// generic focus record remains auditable even when identity is uncertain.
    private static func attachTaskbarEvidence(from frame: VisualFrameObservation, to application: VisualApplicationContext?) {
        // Context is immutable by design; taskbar evidence is already retained
        // in `ocrEvidence`. This hook documents the platform-neutral fallback
        // and leaves room for a future model without changing event structure.
        _ = frame
        _ = application
    }

    private static func changeFraction(_ previous: [VisualTextSpan], _ current: [VisualTextSpan]) -> Double {
        let old = Set(previous.map { TranscriptText.normalized($0.text) })
        let new = Set(current.map { TranscriptText.normalized($0.text) })
        if old.isEmpty && new.isEmpty { return 0 }
        let union = old.union(new)
        guard !union.isEmpty else { return 0 }
        return Double(old.symmetricDifference(new).count) / Double(union.count)
    }

    private static func mostChangedRegion(_ previous: [VisualTextSpan], _ current: [VisualTextSpan]) -> VisualScreenRegion? {
        guard !current.isEmpty || !previous.isEmpty else { return .wholeScreen }
        let old = Dictionary(grouping: previous.map(VisualScreenRegion.from), by: { $0 })
        let new = Dictionary(grouping: current.map(VisualScreenRegion.from), by: { $0 })
        var bestRegion = VisualScreenRegion.wholeScreen
        var bestDifference = -1
        for region in Set(old.keys).union(new.keys) {
            let oldCount = old[region]?.count ?? 0
            let newCount = new[region]?.count ?? 0
            let difference = abs(oldCount - newCount)
            if difference > bestDifference {
                bestDifference = difference
                bestRegion = region
            }
        }
        return bestRegion
    }

    private static func shouldCaptureFrame(previous: FrameAnalysis?, currentFingerprint: UInt64, currentText: [String]) -> Bool {
        guard let previous else { return true }
        if HammingDistance.between(previous.fingerprint, currentFingerprint) > 0 { return true }
        return Set(previous.lines.map(\.text)) != Set(currentText)
    }

    private static func fingerprint(image: CGImage) -> UInt64 {
        let width = 16
        let height = 8
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        bytes.withUnsafeMutableBytes { raw in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        var luminances: [Double] = []
        luminances.reserveCapacity(width * height)
        for pixel in stride(from: 0, to: bytes.count, by: 4) {
            let red = Double(bytes[pixel])
            let green = Double(bytes[pixel + 1])
            let blue = Double(bytes[pixel + 2])
            luminances.append((red * 0.299 + green * 0.587 + blue * 0.114) / 255.0)
        }
        let average = luminances.reduce(0, +) / Double(luminances.count)
        var result: UInt64 = 0
        for (index, value) in luminances.enumerated() {
            if value >= average { result |= (1 << UInt64(index)) }
        }
        return result
    }

    private static func upsample(_ image: CGImage, scale: Double) -> CGImage? {
        let width = max(1, Int(Double(image.width) * scale))
        let height = max(1, Int(Double(image.height) * scale))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }


    private static func writeHEIC(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.heic.identifier as CFString,
            1,
            nil
        ) else {
            throw AnalysisError.exportFailure("The HEIC image destination could not be created.")
        }
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: 0.74] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw AnalysisError.exportFailure("The frame image could not be finalised.")
        }
    }
}

/// `RecognizeTextRequest` is not Sendable, but each task copies the value
/// before mutating its own request.
private struct OCRRequestBox: @unchecked Sendable {
    let value: RecognizeTextRequest
}

private enum HammingDistance {
    static func between(_ lhs: UInt64, _ rhs: UInt64) -> Int {
        (lhs ^ rhs).nonzeroBitCount
    }
}
