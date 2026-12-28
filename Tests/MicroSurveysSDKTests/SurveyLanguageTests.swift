import XCTest
@testable import MicroSurveysSDK

/// Languages: the shared matching cases every SDK runs, the translation overlay, and what's reported.
final class SurveyLanguageTests: XCTestCase {

    private struct Cases: Decodable {
        struct Normalize: Decodable { let tag: String; let expect: String? }
        struct Match: Decodable { let prefs: [String?]; let available: [String]; let expect: String? }
        struct Labels: Decodable { let shown: String?; let expect: String }
        let normalize: [Normalize]
        let match: [Match]
        let labels: [Labels]
    }

    private lazy var cases: Cases = try! JSONDecoder().decode(Cases.self, from: Data(localeCasesJSON.utf8))

    func testSharedNormalizeCases() {
        for c in cases.normalize {
            XCTAssertEqual(SurveyLanguage.normalize(c.tag), c.expect, "normalize \(c.tag)")
        }
    }

    func testSharedMatchCases() {
        for c in cases.match {
            XCTAssertEqual(SurveyLanguage.match(c.prefs, c.available), c.expect, "match \(c.prefs) in \(c.available)")
        }
    }

    func testSharedLabelCases() {
        for c in cases.labels {
            XCTAssertEqual(SurveyLanguage.labelLanguage(c.shown), c.expect, "labels for \(c.shown ?? "nil")")
        }
    }

    func testEveryShippedLanguageHasEveryKey() {
        let keys = Set(SurveyStrings.table["en"]!.keys)
        for lang in SurveyStrings.shipped {
            XCTAssertEqual(Set(SurveyStrings.table[lang]?.keys ?? [:].keys), keys, lang)
        }
    }

    // MARK: Overlay

    private let configJSON = """
    {
      "id": "s1", "name": "Checkout", "sourceLanguage": "en", "successMessage": "Thanks for helping us grow!",
      "questions": [
        { "id": "q1", "order": 0, "type": "CES", "prompt": "How easy was checkout?", "required": true,
          "config": { "min": 1, "max": 7, "minLabel": "Very difficult", "maxLabel": "Very easy" } },
        { "id": "q2", "order": 1, "type": "SINGLE_CHOICE", "prompt": "Who are the plants for?", "required": false,
          "config": { "options": [ { "value": "Me", "label": "Me" }, { "value": "A gift", "label": "A gift" } ] } }
      ],
      "translations": {
        "pt-BR": {
          "successMessage": "Obrigado por nos ajudar a crescer!",
          "questions": {
            "q1": { "prompt": "Quão fácil foi finalizar a compra?", "minLabel": "Muito difícil" },
            "q2": { "options": { "A gift": "Um presente" } }
          }
        },
        "ar": { "questions": { "q1": { "prompt": "ما مدى سهولة الدفع؟" } } },
        "de": "not an object"
      }
    }
    """

    private func survey() throws -> Survey {
        try JSONDecoder().decode(Survey.self, from: Data(configJSON.utf8))
    }

    func testMalformedTranslationIsDroppedNotFatal() throws {
        let s = try survey()
        XCTAssertEqual(s.translations?.byLanguage.keys.sorted(), ["ar", "pt-BR"])
    }

    func testTranslationOverlaysTextAndKeepsValues() throws {
        let l = try survey().localized(for: ["pt-BR", "en-US"])
        XCTAssertEqual(l.language, "pt-BR")
        XCTAssertEqual(l.labels.language, "pt-BR")
        let q1 = l.survey.orderedQuestions[0]
        XCTAssertEqual(q1.prompt, "Quão fácil foi finalizar a compra?")
        XCTAssertEqual(q1.config, .scale(min: 1, max: 7, minLabel: "Muito difícil", maxLabel: "Very easy")) // missing → source
        let q2 = l.survey.orderedQuestions[1]
        XCTAssertEqual(q2.prompt, "Who are the plants for?")
        // Labels change, values never do: answers are the same whatever language was shown.
        XCTAssertEqual(q2.config, .singleChoice(options: [ChoiceOption(value: "Me", label: "Me"),
                                                          ChoiceOption(value: "A gift", label: "Um presente")]))
        XCTAssertEqual(l.survey.successMessage, "Obrigado por nos ajudar a crescer!")
    }

    func testRegionalPreferenceMatchesAndNoMatchShowsSource() throws {
        let s = try survey()
        XCTAssertEqual(s.localized(for: ["pt-PT"]).language, "pt-BR") // same base language
        let fr = s.localized(for: ["fr-FR"])
        XCTAssertEqual(fr.language, "en")
        XCTAssertEqual(fr.survey, s)
        XCTAssertEqual(fr.labels.language, "en")
    }

    func testRightToLeftForArabic() throws {
        let l = try survey().localized(for: ["ar-AE"])
        XCTAssertEqual(l.language, "ar")
        XCTAssertTrue(l.labels.isRightToLeft)
        XCTAssertEqual(l.labels.next, "التالي")
        // An English survey on an Arabic phone stays left to right, with English words.
        let plain = Survey(id: "s2", name: "n", questions: [], sourceLanguage: "en")
        XCTAssertFalse(plain.localized(for: ["ar"]).labels.isRightToLeft)
    }

    func testSurveyWithoutLanguagesLeavesDirectionToTheApp() {
        // Saved before languages existed, or cached by an older SDK: no source, no translations.
        let plain = Survey(id: "s5", name: "n", questions: [])
        for device in [["ar"], ["he-IL"], ["en-US"], ["de"]] {
            let l = plain.localized(for: device)
            XCTAssertNil(l.language)
            XCTAssertFalse(l.labels.forcesDirection, "\(device)")
            XCTAssertFalse(l.labels.isRightToLeft, "\(device)")
            XCTAssertEqual(l.labels.language, "en")
        }
        // A card built without localizing doesn't set a direction either.
        XCTAssertFalse(SurveyLabels.english.forcesDirection)
        XCTAssertFalse(SurveyLabels(language: "not a tag").forcesDirection)
    }

    func testKnownShownLanguageSetsDirection() throws {
        let en = Survey(id: "s6", name: "n", questions: [], sourceLanguage: "en").localized(for: ["ar"])
        XCTAssertTrue(en.labels.forcesDirection)
        XCTAssertFalse(en.labels.isRightToLeft)
        let ar = try survey().localized(for: ["ar"])
        XCTAssertTrue(ar.labels.forcesDirection)
        XCTAssertTrue(ar.labels.isRightToLeft)
        // No built-in words for Swahili: English words, still laid out left to right.
        XCTAssertTrue(SurveyLabels(language: "sw").forcesDirection)
    }

    func testMalformedLanguageFieldsDontStopTheSurvey() throws {
        let json = #"""
        {"id":"m","name":"m","questions":[],"sourceLanguage":42,
         "translations":{"es":{"successMessage":"¡Listo!",
           "questions":{"q1":{"prompt":"Hola","options":{"a":"A","b":7}},"q2":"broken","q3":{"prompt":3}}},
           "fr":"broken"}}
        """#
        let s = try JSONDecoder().decode(Survey.self, from: Data(json.utf8))
        XCTAssertNil(s.sourceLanguage)
        let es = try XCTUnwrap(s.translations?.byLanguage["es"])
        XCTAssertNil(s.translations?.byLanguage["fr"])
        XCTAssertEqual(es.successMessage, "¡Listo!")
        XCTAssertEqual(es.questions?["q1"]?.prompt, "Hola")
        XCTAssertEqual(es.questions?["q1"]?.options, ["a": "A"])
        XCTAssertNil(es.questions?["q2"])
        XCTAssertNotNil(es.questions?["q3"])
        XCTAssertNil(es.questions?["q3"]?.prompt)

        // Translations that aren't an object read as none.
        let odd = try JSONDecoder().decode(Survey.self, from: Data(#"{"id":"o","name":"o","questions":[],"translations":"x"}"#.utf8))
        XCTAssertEqual(odd.translations?.byLanguage ?? [:], [:])
    }

    func testSurveyWrittenInSpanishHasSpanishWords() {
        let s = Survey(id: "s3", name: "n", questions: [], sourceLanguage: "es")
        let l = s.localized(for: ["en-US"])
        XCTAssertEqual(l.language, "es")
        XCTAssertEqual(l.labels.submit, "Enviar")
        XCTAssertEqual(l.labels.progress(1, of: 3), "1 de 3")
    }

    func testUnknownSourceLanguageUsesEnglishWords() {
        let l = Survey(id: "s4", name: "n", questions: []).localized(for: ["de-DE"])
        XCTAssertNil(l.language)
        XCTAssertEqual(l.labels.thanks, "Thanks!")
    }

    func testThankYouDefaultFollowsShownLanguage() {
        let es = SurveyLabels(language: "es")
        XCTAssertEqual(ThankYouTiming.message(nil, defaultMessage: es.thanks), "¡Gracias!")
        XCTAssertEqual(ThankYouTiming.message("  "), "Thanks!")
    }

    func testCachedSurveyRoundTripsWithTranslations() throws {
        let s = try survey()
        // Question encoding drops config by design (the cache keeps the raw bytes); the language
        // fields themselves must survive.
        let again = try JSONDecoder().decode(Survey.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(again.sourceLanguage, s.sourceLanguage)
        XCTAssertEqual(again.translations, s.translations)
        // A survey cached by the previous SDK version has neither field.
        let old = try JSONDecoder().decode(Survey.self, from: Data(#"{"id":"o","name":"o","questions":[]}"#.utf8))
        XCTAssertNil(old.sourceLanguage)
        XCTAssertNil(old.translations)
    }

    // MARK: Reported back

    func testContextReportsLanguagesAndOmitsUnknown() throws {
        let ctx = DeviceContext.current(preferred: ["pt-BR", "en"], appLanguageOverride: "pt-BR", surveyLanguage: "pt-BR")
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ctx)) as! [String: Any]
        XCTAssertEqual(json["locale"] as? String, "pt-BR")
        XCTAssertEqual(json["appLanguage"] as? String, "pt-BR")
        XCTAssertEqual(json["surveyLanguage"] as? String, "pt-BR")

        let bare = DeviceContext(platform: "ios", appVersion: nil, osVersion: nil, locale: "en")
        let bareJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(bare)) as! [String: Any]
        XCTAssertNil(bareJSON["surveyLanguage"])
        XCTAssertNil(bareJSON["appLanguage"])
    }

    func testSetLocaleOverridesDeviceLanguages() {
        let sdk = MicroSurveysSDK(apiKey: "ms_test_x")
        sdk.setLocale("ar")
        XCTAssertEqual(sdk.preferredLanguages, ["ar"])
        sdk.setLocale("  pt-BR \n")
        XCTAssertEqual(sdk.preferredLanguages, ["pt-BR"])
        sdk.setLocale("   ")
        XCTAssertEqual(sdk.preferredLanguages, Locale.preferredLanguages)
        sdk.setLocale(nil)
        XCTAssertEqual(sdk.preferredLanguages, Locale.preferredLanguages)
    }

    func testAppLanguageReportsTheSetLocaleValueNormalized() {
        XCTAssertEqual(DeviceContext.appLanguage(.main, override: "pt_br"), "pt-BR")
        // Set but not a language tag: nothing, not the bundle's language.
        XCTAssertNil(DeviceContext.appLanguage(.main, override: "??"))
        XCTAssertEqual(DeviceContext.appLanguage(.main, override: nil), DeviceContext.appLanguage(.main))
    }
}
