import Foundation

/// Stable, inspectable interchange format for ScreenScribe analyses.
/// Times are seconds from the beginning of the imported recording.
public struct TranscriptDocument: Codable, Equatable, Sendable {
    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        applicationVersion: String = "0.1.0",
        source: MediaSource,
        createdAt: Date = .now,
        settings: AnalysisSettings,
        speakers: [Speaker],
        utterances: [Utterance],
        screenEvents: [ScreenEvent],
        notes: [EditorialNote]
    ) {
        self.schemaVersion = schemaVersion
        self.applicationVersion = applicationVersion
        self.source = source
        self.createdAt = createdAt
        self.settings = settings
        self.speakers = speakers
        self.utterances = utterances
        self.screenEvents = screenEvents
        self.notes = notes
    }
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int = Self.currentSchemaVersion
    public var applicationVersion: String = "0.1.0"
    public var source: MediaSource
    public var createdAt: Date = .now
    public var settings: AnalysisSettings
    public var speakers: [Speaker]
    public var utterances: [Utterance]
    public var screenEvents: [ScreenEvent]
    public var notes: [EditorialNote]

    public var duration: Double { source.duration }

    public var allText: String {
        utterances.map(\.text).joined(separator: " ")
    }
}

public struct MediaSource: Codable, Equatable, Sendable {
    public var filename: String
    public var fileExtension: String
    public var duration: Double
    public var width: Int?
    public var height: Int?
    public var frameRate: Double?
    public var hasAudio: Bool

    public init(
        filename: String,
        fileExtension: String,
        duration: Double,
        width: Int? = nil,
        height: Int? = nil,
        frameRate: Double? = nil,
        hasAudio: Bool = false
    ) {
        self.filename = filename
        self.fileExtension = fileExtension
        self.duration = duration
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.hasAudio = hasAudio
    }
}

public struct AnalysisSettings: Codable, Equatable, Sendable {
    public var localeIdentifier: String
    public var screenSamplingInterval: Double
    public var ocrLevel: String
    public var detectLanguageAutomatically: Bool
    public var useImageClassification: Bool
    public var silenceThreshold: Double

    public init(
        localeIdentifier: String = "",
        screenSamplingInterval: Double = 2.0,
        ocrLevel: String = "accurate",
        detectLanguageAutomatically: Bool = true,
        useImageClassification: Bool = true,
        silenceThreshold: Double = 0.55
    ) {
        self.localeIdentifier = localeIdentifier
        self.screenSamplingInterval = screenSamplingInterval
        self.ocrLevel = ocrLevel
        self.detectLanguageAutomatically = detectLanguageAutomatically
        self.useImageClassification = useImageClassification
        self.silenceThreshold = silenceThreshold
    }
}

public struct Speaker: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var confidence: Double?
    public var isUserConfirmed: Bool = false

    public init(id: String, label: String, confidence: Double? = nil, isUserConfirmed: Bool = false) {
        self.id = id
        self.label = label
        self.confidence = confidence
        self.isUserConfirmed = isUserConfirmed
    }

    public static let participant = Speaker(id: "participant", label: "P")
    public static let interviewer = Speaker(id: "interviewer", label: "I")
    public static let unknown = Speaker(id: "unknown", label: "?")
}

public struct Utterance: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID = UUID()
    public var start: Double
    public var end: Double
    public var speakerID: String
    public var text: String
    public var confidence: Double?
    public var timingSource: TimingSource = .speechRecognizer
    public var isEdited: Bool = false
    public var detectedLanguage: String?

    public init(
        id: UUID = UUID(),
        start: Double,
        end: Double,
        speakerID: String = Speaker.unknown.id,
        text: String,
        confidence: Double? = nil,
        timingSource: TimingSource = .speechRecognizer,
        isEdited: Bool = false,
        detectedLanguage: String? = nil
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.speakerID = speakerID
        self.text = text
        self.confidence = confidence
        self.timingSource = timingSource
        self.isEdited = isEdited
        self.detectedLanguage = detectedLanguage
    }
}

public enum TimingSource: String, Codable, Equatable, Sendable {
    case speechRecognizer
    case manual
    case estimated
}

public enum OCRDeltaKind: String, Codable, Equatable, Sendable {
    case appeared
    case disappeared
    case changed
}

/// A spatially clustered OCR change. This is the concise, reviewable layer
/// used by the transcript, while `ScreenEvent.ocrEvidence` preserves the full
/// OCR snapshot from the sampled frame.
public struct OCRDeltaCluster: Codable, Equatable, Sendable {
    public var kind: OCRDeltaKind
    public var region: VisualScreenRegion
    public var oldTexts: [String]
    public var newTexts: [String]
    public var representativeText: String
    public var count: Int
    public var x: Double?
    public var y: Double?
    public var width: Double?
    public var height: Double?
    public var confidence: Double?

    public init(
        kind: OCRDeltaKind,
        region: VisualScreenRegion,
        oldTexts: [String] = [],
        newTexts: [String] = [],
        representativeText: String,
        count: Int,
        x: Double? = nil,
        y: Double? = nil,
        width: Double? = nil,
        height: Double? = nil,
        confidence: Double? = nil
    ) {
        self.kind = kind
        self.region = region
        self.oldTexts = oldTexts
        self.newTexts = newTexts
        self.representativeText = representativeText
        self.count = count
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.confidence = confidence
    }
}

public struct ScreenEvent: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID = UUID()
    public var start: Double
    public var end: Double
    public var kind: ScreenEventKind
    public var text: String
    public var verbatimText: [String]
    public var confidence: Double?
    public var frameFilename: String?
    public var region: ScreenRegion?
    public var generatedDescription: String?
    public var ocrEvidence: [String]?
    public var ocrClusters: [OCRDeltaCluster]?
    public var application: VisualApplicationContext?
    public var isEdited: Bool = false

    public init(
        id: UUID = UUID(),
        start: Double,
        end: Double? = nil,
        kind: ScreenEventKind,
        text: String,
        verbatimText: [String] = [],
        confidence: Double? = nil,
        frameFilename: String? = nil,
        region: ScreenRegion? = nil,
        generatedDescription: String? = nil,
        ocrEvidence: [String]? = nil,
        ocrClusters: [OCRDeltaCluster]? = nil,
        application: VisualApplicationContext? = nil,
        isEdited: Bool = false
    ) {
        self.id = id
        self.start = start
        self.end = end ?? start
        self.kind = kind
        self.text = text
        self.verbatimText = verbatimText
        self.confidence = confidence
        self.frameFilename = frameFilename
        self.region = region
        self.generatedDescription = generatedDescription
        self.ocrEvidence = ocrEvidence
        self.ocrClusters = ocrClusters
        self.application = application
        self.isEdited = isEdited
    }
}

public enum ScreenEventKind: String, Codable, Equatable, Sendable {
    case screen
    case visualChange
    case textAppeared
    case textChanged
    case textDisappeared
    case scrollOrTransition
    case inputActivity
    case applicationOrWindow
    case applicationFocus

    public var displayName: String {
        switch self {
        case .screen: "screen"
        case .visualChange: "visual change"
        case .textAppeared: "text appears"
        case .textChanged: "text changes"
        case .textDisappeared: "text disappears"
        case .scrollOrTransition: "scroll/transition"
        case .inputActivity: "input activity"
        case .applicationOrWindow: "application/window"
        case .applicationFocus: "application focus"
        }
    }
}

public struct ScreenRegion: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
}

public struct EditorialNote: Codable, Equatable, Identifiable, Sendable {
    public init(id: UUID = UUID(), at: Double, kind: Kind, text: String) {
        self.id = id
        self.at = at
        self.kind = kind
        self.text = text
    }
    public enum Kind: String, Codable, Sendable {
        case observation
        case uncertainty
        case method
        case warning
    }

    public var id: UUID = UUID()
    public var at: Double
    public var kind: Kind
    public var text: String
}

public enum AnalysisPhase: String, CaseIterable, Codable, Sendable {
    case idle
    case inspecting
    case speech
    case speechAssets
    case diarization
    case visuals
    case alignment
    case descriptions
    case complete
    case cancelled
    case failed

    public var title: String {
        switch self {
        case .idle: "Ready"
        case .inspecting: "Inspecting recording"
        case .speech: "Transcribing speech"
        case .speechAssets: "Preparing local speech model"
        case .diarization: "Separating speakers"
        case .visuals: "Reading the screen"
        case .alignment: "Synchronising activity"
        case .descriptions: "Describing visual changes"
        case .complete: "Analysis complete"
        case .cancelled: "Analysis cancelled"
        case .failed: "Analysis failed"
        }
    }
}

public struct AnalysisProgress: Equatable, Sendable {
    public init(phase: AnalysisPhase = .idle, fraction: Double = 0, detail: String = "", warning: String? = nil) {
        self.phase = phase
        self.fraction = fraction
        self.detail = detail
        self.warning = warning
    }
    public var phase: AnalysisPhase = .idle
    public var fraction: Double = 0
    public var detail: String = ""
    public var warning: String?
}

public struct TranscriptEdit: Equatable, Sendable {
    public init(utteranceID: UUID? = nil, screenEventID: UUID? = nil, text: String, start: Double? = nil, end: Double? = nil, speakerID: String? = nil) {
        self.utteranceID = utteranceID
        self.screenEventID = screenEventID
        self.text = text
        self.start = start
        self.end = end
        self.speakerID = speakerID
    }
    public var utteranceID: UUID?
    public var screenEventID: UUID?
    public var text: String
    public var start: Double?
    public var end: Double?
    public var speakerID: String?
}
