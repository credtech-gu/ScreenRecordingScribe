import Foundation
import ScreenScribeCore


public enum AnalysisError: LocalizedError, Equatable {
    case unsupportedMedia
    case noVideoTrack
    case noAudioTrack
    case speechModelUnavailable(String)
    case insufficientDiskSpace(String)
    case mediaReadFailure(String)
    case frameExtractionFailure(String)
    case cancelled
    case exportFailure(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedMedia:
            "The selected file is not a supported audio or video recording."
        case .noVideoTrack:
            "No video track was found in the recording."
        case .noAudioTrack:
            "No audio track was found; speech transcription will be skipped."
        case .speechModelUnavailable(let detail):
            "The local speech model could not be prepared. \(detail)"
        case .insufficientDiskSpace(let detail):
            detail
        case .mediaReadFailure(let detail):
            "The recording could not be read. \(detail)"
        case .frameExtractionFailure(let detail):
            "A visual frame could not be read. \(detail)"
        case .cancelled:
            "Analysis was cancelled."
        case .exportFailure(let detail):
            "The transcript could not be exported. \(detail)"
        }
    }
}
