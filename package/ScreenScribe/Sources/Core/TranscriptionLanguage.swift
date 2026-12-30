import Foundation

/// Languages supported by the multilingual Whisper models. An empty identifier
/// means automatic detection, which also allows mixed-language recordings to
/// switch language per decoding window.
public enum TranscriptionLanguage {
    public static let automaticIdentifier = ""

    /// Whisper's multilingual language set. Names are resolved with the current
    /// locale so the picker is localised.
    public static let codes: [String] = [
        "af", "am", "ar", "as", "az", "ba", "be", "bg", "bn", "bo",
        "br", "bs", "ca", "cs", "cy", "da", "de", "el", "en", "es",
        "et", "eu", "fa", "fi", "fo", "fr", "gl", "gu", "ha", "haw",
        "he", "hi", "hr", "ht", "hu", "hy", "id", "is", "it", "ja",
        "jw", "ka", "kk", "km", "kn", "ko", "la", "lb", "ln", "lo",
        "lt", "lv", "mg", "mi", "mk", "ml", "mn", "mr", "ms", "mt",
        "my", "ne", "nl", "nn", "no", "oc", "pa", "pl", "ps", "pt",
        "ro", "ru", "sa", "sd", "si", "sk", "sl", "sn", "so", "sq",
        "sr", "su", "sv", "sw", "ta", "te", "tg", "th", "tk", "tl",
        "tr", "tt", "uk", "ur", "uz", "vi", "yi", "yo", "yue", "zh"
    ]

    public static func displayName(for identifier: String) -> String {
        guard !identifier.isEmpty else { return "Automatic (multilingual)" }
        let locale = Locale.current
        if let name = locale.localizedString(forLanguageCode: identifier) {
            return name
        }
        return identifier
    }

    /// Reduces a locale identifier such as `en-GB` to the language code Whisper
    /// expects. An empty string requests automatic detection.
    public static func languageCode(from localeIdentifier: String) -> String? {
        let trimmed = localeIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "auto" else { return nil }
        let code = Locale(identifier: trimmed).language.languageCode?.identifier
            ?? trimmed.split(separator: "-").first.map(String.init)
            ?? trimmed
        return codes.contains(code) ? code : (code.isEmpty ? nil : code)
    }
}
