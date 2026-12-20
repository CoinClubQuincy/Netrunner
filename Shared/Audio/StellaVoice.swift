import AVFoundation
import Foundation

/// Stella's one canonical voice. Every speech path (spoken replies, Live/Commentary Stella's
/// system fallback, announcements) asks this resolver, so Stella always sounds like the same
/// person instead of whichever voice happens to be listed first on a device.
///
/// Policy (no voice catalog, on-device only — nothing leaves the phone):
/// 1. A pinned identifier from `canonical`, in order, if it is installed.
/// 2. Otherwise the best-quality installed voice for the language (premium > enhanced > default),
///    ties broken by identifier so the choice is stable across launches.
/// 3. Otherwise the system default voice for the language.
enum StellaVoice {
    /// Pinned English voices, best first: crisp, calm, conversational. Premium/enhanced
    /// tiers are downloaded by the owner in Settings › Accessibility › Spoken Content.
    static let canonical: [String] = [
        "com.apple.voice.premium.en-US.Zoe",
        "com.apple.voice.premium.en-US.Ava",
        "com.apple.voice.enhanced.en-US.Zoe",
        "com.apple.voice.enhanced.en-US.Ava",
    ]

    /// Installed voice as the resolver sees it (kept free of AVFoundation so it is testable).
    struct Candidate: Equatable {
        let identifier: String
        let language: String      // BCP-47, e.g. "en-US"
        let qualityRank: Int      // 0 default, 1 enhanced, 2 premium
    }

    /// Pure choice: identifier to use, or nil for "system default for `language`".
    static func choose(language: String, installed: [Candidate], pinned: [String] = canonical) -> String? {
        let base = language.split(separator: "-").first.map(String.init)?.lowercased() ?? language.lowercased()
        let ids = Set(installed.map(\.identifier))
        if base == "en", let pin = pinned.first(where: ids.contains) { return pin }
        let sameLanguage = installed.filter {
            ($0.language.split(separator: "-").first.map(String.init)?.lowercased() ?? "") == base
        }
        let best = sameLanguage.filter { $0.qualityRank > 0 }.sorted {
            $0.qualityRank != $1.qualityRank ? $0.qualityRank > $1.qualityRank : $0.identifier < $1.identifier
        }.first
        return best?.identifier
    }

    /// Stella's voice for `language` (defaults to the app's language).
    static func voice(language: String? = nil) -> AVSpeechSynthesisVoice? {
        let lang = language ?? AVSpeechSynthesisVoice.currentLanguageCode()
        let installed = AVSpeechSynthesisVoice.speechVoices().map {
            Candidate(identifier: $0.identifier, language: $0.language, qualityRank: rank($0.quality))
        }
        if let id = choose(language: lang, installed: installed),
           let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        return AVSpeechSynthesisVoice(language: lang)
    }

    private static func rank(_ q: AVSpeechSynthesisVoiceQuality) -> Int {
        switch q {
        case .premium: return 2
        case .enhanced: return 1
        default: return 0
        }
    }
}
