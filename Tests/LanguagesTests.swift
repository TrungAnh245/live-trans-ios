import XCTest
@testable import LiveCaption

final class LanguagesTests: XCTestCase {
    func test_englishToEnglish_throwsSameLanguage() {
        XCTAssertThrowsError(try LanguagePair(source: .english, target: .english)) {
            XCTAssertEqual($0 as? LanguageError, .sameLanguage)
        }
    }
    func test_japaneseToVietnamese_ok() throws {
        let p = try LanguagePair(source: .japanese, target: .vietnamese)
        XCTAssertEqual(p.source.locale.identifier, "ja_JP")
        XCTAssertEqual(p.target.locale.identifier, "vi_VN")
    }
    func test_chineseToEnglish_ok() throws {
        let p = try LanguagePair(source: .chinese, target: .english)
        XCTAssertEqual(p.source.locale.identifier, "zh_CN")
        XCTAssertEqual(p.target.locale.identifier, "en_US")
    }
    func test_sourceCases_areExactly_en_ja_zh() {
        XCTAssertEqual(SourceLanguage.allCases, [.english, .japanese, .chinese])
    }
    func test_targetCases_areExactly_en_vi() {
        XCTAssertEqual(TargetLanguage.allCases, [.english, .vietnamese])
    }
}

final class VisibleCaptionTests: XCTestCase {
    func test_englishAudio_showsHeardTextAndTranslation() {
        let c = visibleCaption(original: "Hello", translated: "Xin chào", source: .english)
        XCTAssertEqual(c.original, "Hello")
        XCTAssertEqual(c.translated, "Xin chào")
    }

    func test_otherAudio_showsTranslationOnly() {
        for source in [SourceLanguage.japanese, .chinese] {
            let c = visibleCaption(original: "こんにちは", translated: "Xin chào", source: source)
            XCTAssertNil(c.original)
            XCTAssertEqual(c.translated, "Xin chào")
        }
    }

    func test_otherAudioBeforeTranslationArrives_showsNothing() {
        let c = visibleCaption(original: "こんにちは", translated: "", source: .japanese)
        XCTAssertNil(c.original)
        XCTAssertNil(c.translated)
    }
}
