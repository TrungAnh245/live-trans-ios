import Foundation

enum SourceLanguage: CaseIterable, Sendable {
    case english, japanese, chinese

    var locale: Locale {
        switch self {
        case .english: Locale(identifier: "en_US")
        case .japanese: Locale(identifier: "ja_JP")
        case .chinese: Locale(identifier: "zh_CN")
        }
    }
}

enum TargetLanguage: CaseIterable, Sendable {
    case english, vietnamese

    var locale: Locale {
        switch self {
        case .english: Locale(identifier: "en_US")
        case .vietnamese: Locale(identifier: "vi_VN")
        }
    }
}

/// What the caption bar shows: the heard text only for English audio; other languages show the translation alone.
func visibleCaption(original: String, translated: String, source: SourceLanguage) -> (original: String?, translated: String?) {
    let o = source == .english && !original.isEmpty ? original : nil
    return (o, translated.isEmpty ? nil : translated)
}

enum LanguageError: Error, Equatable {
    case sameLanguage
}

struct LanguagePair: Sendable {
    let source: SourceLanguage
    let target: TargetLanguage

    init(source: SourceLanguage, target: TargetLanguage) throws {
        let sameLang = source.locale.language.languageCode == target.locale.language.languageCode
        if sameLang { throw LanguageError.sameLanguage }
        self.source = source
        self.target = target
    }
}

extension SourceLanguage {
    /// Language identifier used by the Translation framework.
    var translationLanguage: Locale.Language {
        switch self {
        case .english: Locale.Language(identifier: "en")
        case .japanese: Locale.Language(identifier: "ja")
        case .chinese: Locale.Language(identifier: "zh-Hans")
        }
    }
    var displayName: String {
        switch self {
        case .english: "English"
        case .japanese: "日本語"
        case .chinese: "中文"
        }
    }
}

extension TargetLanguage {
    var translationLanguage: Locale.Language {
        switch self {
        case .english: Locale.Language(identifier: "en")
        case .vietnamese: Locale.Language(identifier: "vi")
        }
    }
    var displayName: String {
        switch self {
        case .english: "English"
        case .vietnamese: "Tiếng Việt"
        }
    }
}
