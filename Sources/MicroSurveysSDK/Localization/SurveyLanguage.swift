import Foundation

/// Which language a survey is shown in, and the card's own words in it.
///
/// Rules, for each of the user's languages in order (most preferred first):
///   1. an exact match after normalizing (`pt_BR` is `pt-BR`, `iw` is `he`),
///   2. else a survey language with the same base language: a plain one (`pt`) beats a regional one;
///      among regional ones the survey's order decides. Chinese compares by script (Simplified or
///      Traditional), inferred from the region when missing.
/// Nothing matches → `nil`, and the survey shows as written. Every MicroSurveys SDK follows these
/// rules and tests them against the same cases (`LocaleCases.swift`).
enum SurveyLanguage {
    private static let legacy = ["iw": "he", "in": "id", "ji": "yi", "no": "nb", "tl": "fil"]
    private static let traditionalRegions: Set<String> = ["TW", "HK", "MO"]

    private struct Parsed {
        let lang: String
        let script: String?
        let region: String?
        var base: String { script.map { "\(lang)-\($0)" } ?? lang }
        var full: String { [lang, script, region].compactMap { $0 }.joined(separator: "-") }
    }

    private static func isLetters(_ s: Substring, count: Int) -> Bool {
        s.count == count && s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) }
    }

    private static func parse(_ tag: String?) -> Parsed? {
        guard let tag else { return nil }
        // POSIX locales carry an encoding or modifier: "en_US.UTF-8", "de_DE@euro".
        let head = tag.trimmingCharacters(in: .whitespaces).split(whereSeparator: { $0 == "." || $0 == "@" }).first ?? ""
        let parts = head.replacingOccurrences(of: "_", with: "-").split(separator: "-")
        guard let firstPart = parts.first else { return nil }
        let first = firstPart.lowercased()
        guard (2...3).contains(first.count), first.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) }) else { return nil }
        let lang = legacy[first] ?? first
        var script: String?
        var region: String?
        for p in parts.dropFirst() {
            if p.count == 1 { break } // an extension ("-u-co-phonebk") starts: the rest isn't language
            if script == nil, region == nil, isLetters(p, count: 4) {
                script = p.prefix(1).uppercased() + p.dropFirst().lowercased()
            } else if region == nil, isLetters(p, count: 2) || (p.count == 3 && p.allSatisfy(\.isASCII) && p.allSatisfy(\.isNumber)) {
                region = p.uppercased()
            }
        }
        // Only Chinese is told apart by script; elsewhere the script is dropped ("sr-Latn" is "sr").
        if lang == "zh" {
            if script == nil { script = region.map { traditionalRegions.contains($0) } == true ? "Hant" : "Hans" }
        } else {
            script = nil
        }
        return Parsed(lang: lang, script: script, region: region)
    }

    /// A BCP 47 tag in one spelling (`pt_BR` → `pt-BR`, `zh-TW` → `zh-Hant-TW`), or `nil` if it isn't one.
    static func normalize(_ tag: String?) -> String? { parse(tag)?.full }

    /// The first of `available` that suits the user's `preferred` languages, as written in `available`.
    static func match(_ preferred: [String?], _ available: [String]) -> String? {
        let candidates = available.compactMap { tag in parse(tag).map { (tag: tag, p: $0) } }
        for pref in preferred {
            guard let want = parse(pref) else { continue }
            if let exact = candidates.first(where: { $0.p.full == want.full }) { return exact.tag }
            let same = candidates.filter { $0.p.base == want.base }
            if let plain = same.first(where: { $0.p.region == nil }) { return plain.tag }
            if let first = same.first { return first.tag }
        }
        return nil
    }

    /// The language of the card's own words for a survey shown in `shown`: the closest shipped one,
    /// English when none fits or it's unknown.
    static func labelLanguage(_ shown: String?) -> String {
        match([shown], SurveyStrings.shipped) ?? "en"
    }
}

/// The card's own words (buttons, screen-reader labels, defaults) in one language.
public struct SurveyLabels: Equatable {
    /// One of the shipped languages (`SurveyStrings.shipped`).
    public let language: String

    /// Whether the card sets its own direction (`isRightToLeft`). False when the language the survey
    /// is shown in isn't known (a survey without languages): the card then follows the app's
    /// direction, as it always has.
    public let forcesDirection: Bool

    /// Whether the language the survey is shown in is written right to left. Decided from that
    /// language, not from `language`: Persian text gets a right-to-left card with English buttons.
    private let shownRightToLeft: Bool

    /// `language` is the one the survey is shown in, or `nil` when that isn't known.
    public init(language: String?) {
        self.language = SurveyLanguage.labelLanguage(language)
        let shown = SurveyLanguage.normalize(language)
        self.forcesDirection = shown != nil
        let base = shown.map { String($0.split(separator: "-").first ?? "") } ?? ""
        self.shownRightToLeft = SurveyStrings.rtl.contains(base)
    }

    /// English words, direction left to the app.
    public static let english = SurveyLabels(language: nil)

    /// Right-to-left languages (Arabic, Hebrew, Persian, Urdu…) lay the card out right to left; other
    /// known languages left to right. Only applied when `forcesDirection` is true.
    public var isRightToLeft: Bool { forcesDirection && shownRightToLeft }

    func text(_ key: String, _ vars: [String: String] = [:]) -> String {
        var s = SurveyStrings.table[language]?[key] ?? SurveyStrings.table["en"]?[key] ?? key
        for (k, v) in vars { s = s.replacingOccurrences(of: "{\(k)}", with: v) }
        return s
    }

    var submit: String { text("submit") }
    var next: String { text("next") }
    func progress(_ current: Int, of total: Int) -> String { text("progress", ["current": "\(current)", "total": "\(total)"]) }
    var close: String { text("close") }
    var thanks: String { text("thanks") }
    var thumbsUp: String { text("thumbsUp") }
    var thumbsDown: String { text("thumbsDown") }
    func rating(_ n: Int, of max: Int) -> String { text("rating", ["n": "\(n)", "max": "\(max)"]) }
}

// MARK: - Translations (API-CONTRACT §Languages)

/// One question's translated text. Any field may be missing: it then shows as written.
public struct QuestionTranslation: Codable, Equatable {
    public let prompt: String?
    public let minLabel: String?
    public let maxLabel: String?
    public let placeholder: String?
    /// Option `value` → translated label. Values themselves never change.
    public let options: [String: String]?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        prompt = try? c.decodeIfPresent(String.self, forKey: .prompt)
        minLabel = try? c.decodeIfPresent(String.self, forKey: .minLabel)
        maxLabel = try? c.decodeIfPresent(String.self, forKey: .maxLabel)
        placeholder = try? c.decodeIfPresent(String.self, forKey: .placeholder)
        options = LenientMap.decode(String.self, in: c, forKey: .options)
    }
}

/// A survey's text in one extra language.
public struct SurveyTranslation: Codable, Equatable {
    public let successMessage: String?
    public let questions: [String: QuestionTranslation]?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        successMessage = try? c.decodeIfPresent(String.self, forKey: .successMessage)
        questions = LenientMap.decode(QuestionTranslation.self, in: c, forKey: .questions)
    }
}

/// Decodes a JSON object as `[String: T]`, dropping only the entries that aren't a `T`. `nil` when the
/// key is missing or isn't an object.
enum LenientMap {
    struct Key: CodingKey {
        let stringValue: String
        init?(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }

    static func decode<T: Decodable, K: CodingKey>(_ type: T.Type, in c: KeyedDecodingContainer<K>, forKey key: K) -> [String: T]? {
        guard let inner = try? c.nestedContainer(keyedBy: Key.self, forKey: key) else { return nil }
        var out: [String: T] = [:]
        for k in inner.allKeys {
            if let v = try? inner.decode(T.self, forKey: k) { out[k.stringValue] = v }
        }
        return out
    }
}

/// `translations`, keyed by language tag. Decodes leniently: a malformed entry is dropped instead of
/// failing the whole survey (which would stop it showing at all).
public struct SurveyTranslations: Codable, Equatable {
    public let byLanguage: [String: SurveyTranslation]

    public init(_ byLanguage: [String: SurveyTranslation] = [:]) { self.byLanguage = byLanguage }

    private struct Key: CodingKey {
        let stringValue: String
        init?(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        var out: [String: SurveyTranslation] = [:]
        if let c = try? decoder.container(keyedBy: Key.self) {
            for k in c.allKeys {
                if let t = try? c.decode(SurveyTranslation.self, forKey: k) { out[k.stringValue] = t }
            }
        }
        byLanguage = out
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(byLanguage)
    }
}

/// A survey ready to show to one user: its text in the language picked for them, and the card's
/// words to match. Resolved once per presentation and used for everything about it (text, words,
/// direction, the thank-you's timing, and `surveyLanguage` on the impression and response).
public struct LocalizedSurvey {
    /// The survey with translated text over the source. Question ids and option values are unchanged,
    /// so answers are the same whatever language was shown.
    public let survey: Survey
    /// The language the text is shown in: a translation, or the survey's `sourceLanguage` (nil when
    /// that isn't known and nothing matched).
    public let language: String?
    public let labels: SurveyLabels
}

extension Survey {
    /// The languages this survey can be shown in: its source first, then its translations.
    var availableLanguages: [String] {
        [sourceLanguage].compactMap { $0 } + (translations?.byLanguage.keys.sorted() ?? [])
    }

    /// This survey for a user whose languages are `preferred` (most preferred first).
    public func localized(for preferred: [String]) -> LocalizedSurvey {
        let picked = SurveyLanguage.match(preferred, availableLanguages)
        let shown = picked ?? sourceLanguage
        let labels = SurveyLabels(language: shown)
        guard let picked, picked != sourceLanguage, let t = translations?.byLanguage[picked] else {
            return LocalizedSurvey(survey: self, language: shown, labels: labels)
        }
        return LocalizedSurvey(survey: applying(t), language: picked, labels: labels)
    }

    private func applying(_ t: SurveyTranslation) -> Survey {
        func pick(_ translated: String?, _ source: String?) -> String? {
            guard let translated, !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return source }
            return translated
        }
        let qs = questions.map { q -> Question in
            guard let qt = t.questions?[q.id] else { return q }
            let config: QuestionConfig
            switch q.config {
            case let .scale(min, max, minLabel, maxLabel):
                config = .scale(min: min, max: max, minLabel: pick(qt.minLabel, minLabel), maxLabel: pick(qt.maxLabel, maxLabel))
            case let .emoji(options):
                config = .emoji(options: options.map { EmojiOption(value: $0.value, emoji: $0.emoji, label: pick(qt.options?[$0.value], $0.label)) })
            case let .singleChoice(options):
                config = .singleChoice(options: options.map { ChoiceOption(value: $0.value, label: pick(qt.options?[$0.value], $0.label) ?? $0.label) })
            case let .openText(placeholder, maxLength):
                config = .openText(placeholder: pick(qt.placeholder, placeholder), maxLength: maxLength)
            default:
                config = q.config
            }
            return Question(id: q.id, order: q.order, type: q.type, prompt: pick(qt.prompt, q.prompt) ?? q.prompt,
                            isRequired: q.isRequired, config: config)
        }
        return Survey(id: id, name: name, questions: qs, audienceMatch: audienceMatch, samplePercent: samplePercent,
                      maxPerUserDays: maxPerUserDays, startsAt: startsAt, endsAt: endsAt, triggers: triggers,
                      dismissible: dismissible, presentation: presentation,
                      successMessage: pick(t.successMessage, successMessage), platforms: platforms,
                      successPace: successPace, sourceLanguage: sourceLanguage, translations: translations)
    }
}
