import AVFoundation
import Foundation
import ScreenScribeCore
import Synchronization


public struct AudioConversionService: Sendable {
    private let sampleRate = 16_000.0
    private let chunkFrames: AVAudioFrameCount = 16_384

    public init() {}

    public func convertAudio(from sourceURL: URL, to destinationURL: URL) throws -> URL {
        let sourceFile: AVAudioFile
        do {
            sourceFile = try AVAudioFile(forReading: sourceURL)
        } catch {
            throw AnalysisError.mediaReadFailure("Audio track could not be opened: \(error.localizedDescription)")
        }

        guard sourceFile.length > 0 else {
            throw AnalysisError.mediaReadFailure("The recording contains an empty audio track.")
        }

        let targetFormat = AVAudioFormat(
            standardFormatWithSampleRate: sampleRate,
            channels: 1
        )
        guard let targetFormat else {
            throw AnalysisError.mediaReadFailure("Could not create a 16 kHz mono audio format.")
        }

        let sourceFormat = sourceFile.processingFormat
        guard let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw AnalysisError.mediaReadFailure("The source audio format could not be converted.")
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]

        let destinationFile: AVAudioFile
        do {
            destinationFile = try AVAudioFile(
                forWriting: destinationURL,
                settings: settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        } catch {
            throw AnalysisError.mediaReadFailure("Could not create extracted audio: \(error.localizedDescription)")
        }

        let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: chunkFrames)
        guard let outputBuffer else {
            throw AnalysisError.mediaReadFailure("Could not allocate an audio buffer.")
        }

        var finished = false
        // `AVAudioConverterInputBlock` is invoked synchronously by `convert`,
        // but Swift treats it as a concurrently-executing closure. A Mutex
        // carries the read error out without an unchecked capture.
        let failure = Mutex<Error?>(nil)
        while !finished {
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) { requested, inputStatus in
                let remaining = sourceFile.length - sourceFile.framePosition
                guard remaining > 0 else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                let count = AVAudioFrameCount(min(Int64(requested), remaining))
                guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: count) else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try sourceFile.read(into: inputBuffer, frameCount: count)
                } catch {
                    failure.withLock { $0 = error }
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputStatus.pointee = .haveData
                return inputBuffer
            }

            if let conversionError {
                throw AnalysisError.mediaReadFailure(conversionError.localizedDescription)
            }
            if let failure = failure.withLock({ $0 }) {
                throw AnalysisError.mediaReadFailure(failure.localizedDescription)
            }

            switch status {
            case .haveData:
                if outputBuffer.frameLength > 0 {
                    do {
                        try destinationFile.write(from: outputBuffer)
                    } catch {
                        throw AnalysisError.mediaReadFailure("Could not write extracted audio: \(error.localizedDescription)")
                    }
                }
            case .inputRanDry:
                continue
            case .endOfStream:
                finished = true
            case .error:
                throw AnalysisError.mediaReadFailure("Audio conversion failed.")
            @unknown default:
                throw AnalysisError.mediaReadFailure("Audio conversion reported an unknown state.")
            }
        }

        destinationFile.close()
        return destinationURL
    }
}
