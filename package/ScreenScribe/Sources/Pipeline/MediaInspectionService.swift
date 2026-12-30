import AVFoundation
import Foundation
import ScreenScribeCore

struct MediaInspectionService {
    func inspect(url: URL) async throws -> MediaSource {
        let asset = AVURLAsset(url: url)
        let duration: CMTime
        do {
            duration = try await asset.load(.duration)
        } catch {
            throw AnalysisError.mediaReadFailure(error.localizedDescription)
        }

        let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        guard !videoTracks.isEmpty || !audioTracks.isEmpty else {
            throw AnalysisError.unsupportedMedia
        }

        var width: Int?
        var height: Int?
        var frameRate: Double?
        if let track = videoTracks.first {
            let naturalSize = try? await track.load(.naturalSize)
            let transform = try? await track.load(.preferredTransform)
            let nominalRate = try? await track.load(.nominalFrameRate)
            if let naturalSize {
                let transformed = transform.map { naturalSize.applying($0) } ?? naturalSize
                width = Int(abs(transformed.width).rounded())
                height = Int(abs(transformed.height).rounded())
            }
            frameRate = nominalRate.map(Double.init)
        }

        return MediaSource(
            filename: url.deletingPathExtension().lastPathComponent,
            fileExtension: url.pathExtension.lowercased(),
            duration: duration.seconds.isFinite ? max(0, duration.seconds) : 0,
            width: width,
            height: height,
            frameRate: frameRate,
            hasAudio: !audioTracks.isEmpty
        )
    }
}
