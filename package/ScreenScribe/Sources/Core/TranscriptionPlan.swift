import Foundation

public enum TranscriptionStage: String, Sendable, Equatable {
    case downloadingModels
    case optimizingModels
    case separatingSpeakers
    case transcribing
    case aligning

    public var title: String {
        switch self {
        case .downloadingModels: "Downloading local models"
        case .optimizingModels: "Optimizing models for this Mac"
        case .separatingSpeakers: "Separating speakers"
        case .transcribing: "Transcribing speech"
        case .aligning: "Aligning speakers and words"
        }
    }
}

public struct TranscriptionProgressUpdate: Sendable, Equatable {
    public var stage: TranscriptionStage
    /// Overall progress of the speech step, 0...1.
    public var fraction: Double
    public var detail: String

    public init(stage: TranscriptionStage, fraction: Double, detail: String) {
        self.stage = stage
        self.fraction = fraction
        self.detail = detail
    }
}

/// Hardware facts used to choose a model and a memory strategy.
public struct TranscriptionHardware: Sendable, Equatable {
    public var physicalMemoryBytes: UInt64
    public var thermalStateRawValue: Int

    public init(physicalMemoryBytes: UInt64, thermalStateRawValue: Int) {
        self.physicalMemoryBytes = physicalMemoryBytes
        self.thermalStateRawValue = thermalStateRawValue
    }

    public static func current() -> TranscriptionHardware {
        TranscriptionHardware(
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            thermalStateRawValue: ProcessInfo.processInfo.thermalState.rawValue
        )
    }

    /// Covers base M1/M2/M3 Macs and every 8 GB MacBook Neo configuration.
    public var isMemoryConstrained: Bool { physicalMemoryBytes <= 8_589_934_592 }

    public var isThermallyConstrained: Bool {
        thermalStateRawValue >= ProcessInfo.ThermalState.serious.rawValue
    }

    public var memoryDescription: String {
        let gigabytes = Double(physicalMemoryBytes) / 1_073_741_824
        return String(format: "%.0f GB", gigabytes)
    }
}

/// Model choice for a run. The default is the quantized multilingual
/// large-v3-turbo checkpoint; constrained or hot devices fall back to a
/// quantized small model.
public struct TranscriptionModelPlan: Sendable, Equatable {
    public static let defaultVariant = "large-v3-v20240930_turbo_632MB"
    public static let fallbackVariant = "small_216MB"

    public var variant: String
    public var isLowMemory: Bool
    public var keepsBothModelsLoaded: Bool

    public init(variant: String, isLowMemory: Bool, keepsBothModelsLoaded: Bool) {
        self.variant = variant
        self.isLowMemory = isLowMemory
        self.keepsBothModelsLoaded = keepsBothModelsLoaded
    }

    public var folderName: String { "openai_whisper-\(variant)" }

    public var displayName: String {
        isLowMemory ? "Whisper small (quantized)" : "Whisper large-v3-turbo (quantized)"
    }

    public static func recommended(
        hardware: TranscriptionHardware,
        lowMemoryOverride: Bool? = nil
    ) -> TranscriptionModelPlan {
        let lowMemory = lowMemoryOverride
            ?? (hardware.isMemoryConstrained || hardware.isThermallyConstrained)
        return TranscriptionModelPlan(
            variant: lowMemory ? fallbackVariant : defaultVariant,
            isLowMemory: lowMemory,
            keepsBothModelsLoaded: !lowMemory
        )
    }
}

