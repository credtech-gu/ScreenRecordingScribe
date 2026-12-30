import SwiftUI

/// Picks the spoken language for Whisper. The first option is automatic
/// detection, which also handles code-switching inside one recording.
struct TranscriptionLanguagePicker: View {
    @Binding var identifier: String

    var body: some View {
        Picker("Transcription language", selection: selection) {
            Text(TranscriptionLanguage.displayName(for: TranscriptionLanguage.automaticIdentifier))
                .tag(TranscriptionLanguage.automaticIdentifier)
            ForEach(options, id: \.self) { code in
                Text(TranscriptionLanguage.displayName(for: code)).tag(code)
            }
        }
        .labelsHidden()
        .frame(width: 200, alignment: .trailing)
        .help("Whisper models download once, then run offline on this Mac. Automatic detection also handles mixed languages.")
    }

    private var selection: Binding<String> {
        Binding(
            get: { TranscriptionLanguage.languageCode(from: identifier) ?? TranscriptionLanguage.automaticIdentifier },
            set: { identifier = $0 }
        )
    }

    private var options: [String] {
        var codes = TranscriptionLanguage.codes
        let current = TranscriptionLanguage.languageCode(from: identifier)
        if let current, !codes.contains(current) {
            codes.insert(current, at: 0)
        }
        return codes
    }
}
