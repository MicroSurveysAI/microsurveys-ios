//
//  RuntimeModels.swift
//  MicroSurveysSDK
//
//  Runtime-only types that aren't part of the rendered survey contract:
//  the project theme delivered by `/api/sdk/config`, the identity snapshot the
//  engine evaluates against, the manual/Amplitude event shape, and the
//  Encodable payloads for the impressions/responses ingest endpoints.
//
//  Intentionally UIKit-free; theme → `SurveyTheme` mapping lives in Presenter.
//

import Foundation

// MARK: - Project theme (from /api/sdk/config top-level `theme`)

/// Brand-level survey appearance, configured in the dashboard and delivered in
/// the config payload. All keys optional; `{}` ⇒ SDK defaults. Mapped onto
/// `SurveyTheme` by the presenter (see API-CONTRACT §Theme).
public struct ProjectTheme: Codable, Equatable {
    public let accent: String?
    public let accentText: String?
    public let background: String?
    public let surface: String?
    public let text: String?
    public let secondaryText: String?
    public let border: String?
    public let cornerRadius: Double?
    public let controlRadius: Double?
    /// When true, controls render as full-round pills (corner radius = controlHeight / 2).
    public let controlPill: Bool?
    public let spacing: Double?
    /// Height of tappable controls (submit button, option rows, scale chips), in points.
    public let controlHeight: Double?
    /// Overall text-size multiplier applied to body/option/button/caption text.
    public let textScale: Double?
    /// `"bottom"` | `"center"`.
    public let position: String?
    /// `"leading"` | `"center"` — text alignment of the survey content.
    public let alignment: String?
    /// `"system"`/empty, or a host-bundled font family name.
    public let font: String?
    // Prompt (title) typography.
    public let titleSize: Double?
    /// `"regular"` | `"medium"` | `"semibold"` | `"bold"`.
    public let titleWeight: String?
    /// Line-height multiple (1.0 = default single spacing).
    public let titleLineHeight: Double?
    /// Letter spacing (tracking) in points.
    public let titleLetterSpacing: Double?
    /// The console's Mode setting: `"auto"` (follow the app), `"light"` or `"dark"`. Missing or
    /// unknown = `"auto"`.
    public let colorScheme: String?
    /// The dark palette. The top-level colors are the light one. See API-CONTRACT §Theme › Light
    /// and dark mode for how the two are picked and filled in.
    public let dark: ProjectThemeColors?
}

/// The seven colors of one palette (a project theme's `dark` block). Decodes leniently: a
/// malformed block reads as empty rather than failing the whole theme.
public struct ProjectThemeColors: Codable, Equatable {
    public let accent: String?
    public let accentText: String?
    public let background: String?
    public let surface: String?
    public let text: String?
    public let secondaryText: String?
    public let border: String?

    private enum CodingKeys: String, CodingKey {
        case accent, accentText, background, surface, text, secondaryText, border
    }

    public init(accent: String? = nil, accentText: String? = nil, background: String? = nil, surface: String? = nil,
                text: String? = nil, secondaryText: String? = nil, border: String? = nil) {
        self.accent = accent
        self.accentText = accentText
        self.background = background
        self.surface = surface
        self.text = text
        self.secondaryText = secondaryText
        self.border = border
    }

    public init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        func color(_ key: CodingKeys) -> String? { (try? c?.decodeIfPresent(String.self, forKey: key)) ?? nil }
        self.init(accent: color(.accent), accentText: color(.accentText), background: color(.background),
                  surface: color(.surface), text: color(.text), secondaryText: color(.secondaryText),
                  border: color(.border))
    }
}

/// Used to pull the top-level `theme` object out of the config payload without
/// modifying the `SDKConfig` model (which decodes only `projectId`/`surveys`).
struct ThemeEnvelope: Decodable {
    let theme: ProjectTheme?
}

// MARK: - Identity snapshot

/// A point-in-time view of who the current user is and what we know about them.
/// Refreshed from Amplitude's identity store (via the enrichment plugin) and/or
/// `setUser(id:properties:)`, and snapshotted into each evaluation.
public struct MSIdentity: Equatable {
    /// Amplitude user id (set via `amplitude.setUserId` / login).
    public var amplitudeUserId: String?
    /// Amplitude device id (always present once Amplitude initializes).
    public var amplitudeDeviceId: String?
    /// Host-supplied id from `setUser(id:)`, for non-Amplitude integrations.
    public var hostUserId: String?
    /// Stable, persisted anonymous id — the final fallback so eligibility/cap
    /// state is consistent across launches even with no identified user.
    public var anonymousId: String
    /// User properties used for `audienceMatch` (Amplitude identify props
    /// merged with host-supplied context).
    public var userProperties: [String: JSONValue]

    public init(amplitudeUserId: String? = nil,
                amplitudeDeviceId: String? = nil,
                hostUserId: String? = nil,
                anonymousId: String,
                userProperties: [String: JSONValue] = [:]) {
        self.amplitudeUserId = amplitudeUserId
        self.amplitudeDeviceId = amplitudeDeviceId
        self.hostUserId = hostUserId
        self.anonymousId = anonymousId
        self.userProperties = userProperties
    }

    /// `endUserId` = Amplitude userId ?? deviceId ?? host id ?? anonymous id.
    public var endUserId: String {
        amplitudeUserId ?? amplitudeDeviceId ?? hostUserId ?? anonymousId
    }
}

// MARK: - Event

/// A normalized event fed to the engine, from Amplitude's enrichment plugin or
/// a manual `track(_:properties:)` call.
public struct MSEvent {
    public let name: String
    public let properties: [String: Any]

    public init(name: String, properties: [String: Any] = [:]) {
        self.name = name
        self.properties = properties
    }
}

// MARK: - Ingest payloads (Encodable; match API-CONTRACT §2 / §3)

/// Where a survey was shown, sent with impressions and responses so results can be
/// broken down by platform, release and language (API-CONTRACT "Device context").
/// Fields that aren't known are left out of the JSON.
struct DeviceContext: Encodable, Equatable {
    let platform: String
    let appVersion: String?
    let osVersion: String?
    let locale: String?
    /// The language the app itself runs in (API-CONTRACT "Device context"). Omitted when unknown.
    var appLanguage: String? = nil
    /// Impressions and responses: the language the survey was shown in. Omitted when unknown.
    var surveyLanguage: String? = nil

    /// This device, read at record time: the user can change language while the app runs.
    /// `preferred` is the user's languages (the `setLocale` value, else the device's list).
    static func current(bundle: Bundle = .main,
                        preferred: [String] = Locale.preferredLanguages,
                        appLanguageOverride: String? = nil,
                        surveyLanguage: String? = nil) -> DeviceContext {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = os.patchVersion > 0
            ? "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
            : "\(os.majorVersion).\(os.minorVersion)"
        return DeviceContext(platform: "ios",
                             appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                             osVersion: osVersion,
                             locale: preferred.first,
                             appLanguage: appLanguage(bundle, override: appLanguageOverride),
                             surveyLanguage: surveyLanguage)
    }

    /// The language the app runs in: the `setLocale` value when the app set one (normalized; nothing
    /// when it isn't a language tag), else the bundle's localization.
    static func appLanguage(_ bundle: Bundle, override: String?) -> String? {
        if let override { return SurveyLanguage.normalize(override) }
        return appLanguage(bundle)
    }

    /// The localization the app's own text is in ("Base" isn't a language: use the development one).
    static func appLanguage(_ bundle: Bundle) -> String? {
        let first = bundle.preferredLocalizations.first
        let tag = first == "Base" ? bundle.developmentLocalization : first
        return SurveyLanguage.normalize(tag)
    }
}

/// One upload window of event counts (`POST /api/sdk/events`).
struct EventCountsBatch: Encodable {
    struct Context: Encodable {
        let platform: String
        let appVersion: String?
        let osVersion: String?
        let locale: String?
        let sdkVersion: String
    }
    let events: [EventCount]
    let context: Context
}

struct ImpressionPayload: Encodable {
    let clientId: String
    let surveyId: String
    let triggerId: String?
    let endUserId: String
    let shownAt: String      // ISO-8601 UTC
    let dismissed: Bool
    let context: DeviceContext
}

struct ImpressionBatch: Encodable {
    let impressions: [ImpressionPayload]
}

struct ResponsePayload: Encodable {
    let clientId: String
    let surveyId: String
    let endUserId: String
    let completed: Bool
    let submittedAt: String  // ISO-8601 UTC
    let userProps: [String: JSONValue]
    /// The `clientId` of the impression for the same showing.
    let impressionId: String
    let triggerId: String?
    let context: DeviceContext
    let answers: [SurveyAnswer]
}

struct ResponseBatch: Encodable {
    let responses: [ResponsePayload]
}

// MARK: - Any → JSONValue bridging

public extension JSONValue {
    /// Best-effort conversion of an arbitrary host/Amplitude value into a
    /// `JSONValue`, used to snapshot user properties for `audienceMatch`.
    init(any value: Any?) {
        guard let value = value else { self = .null; return }
        switch value {
        case let v as JSONValue:        self = v
        case let s as String:           self = .string(s)
        case let b as Bool:             self = .bool(b)
        case let i as Int:              self = .number(Double(i))
        case let d as Double:           self = .number(d)
        case let f as Float:            self = .number(Double(f))
        case let n as NSNumber:         self = .number(n.doubleValue)
        case let dict as [String: Any]: self = .object(dict.mapValues { JSONValue(any: $0) })
        case let arr as [Any]:          self = .array(arr.map { JSONValue(any: $0) })
        default:                        self = .string("\(value)")
        }
    }
}

extension Dictionary where Key == String, Value == Any {
    /// Snapshots a loosely-typed property bag into `[String: JSONValue]`.
    func asJSONValues() -> [String: JSONValue] {
        mapValues { JSONValue(any: $0) }
    }
}

// MARK: - Shared ISO-8601 formatter

enum MSTime {
    static let iso8601: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Same, with milliseconds (`2026-11-03T09:03:21.000Z`), as the server sends times.
    static let iso8601Fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func string(from date: Date) -> String { iso8601.string(from: date) }
    /// Accepts times with or without fractional seconds.
    static func date(from string: String) -> Date? {
        iso8601.date(from: string) ?? iso8601Fractional.date(from: string)
    }
}

// MARK: - Server events mailbox (API-CONTRACT §6)

/// Body of `POST /api/sdk/pending`. Nil ids are left out of the JSON.
struct PendingEventsRequest: Encodable {
    let userId: String?
    let deviceId: String?
}

/// An event the app's backend sent to Amplitude, waiting for this user's app.
struct PendingEvent: Decodable, Equatable {
    let id: String
    let name: String
    /// Only the keys triggers match on.
    let properties: [String: JSONValue]
    /// When it happened (ISO 8601), not when it arrived.
    let occurredAt: String

    private enum CodingKeys: String, CodingKey { case id, name, properties, occurredAt }

    init(id: String, name: String, properties: [String: JSONValue] = [:], occurredAt: String) {
        self.id = id
        self.name = name
        self.properties = properties
        self.occurredAt = occurredAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        properties = try c.decodeIfPresent([String: JSONValue].self, forKey: .properties) ?? [:]
        occurredAt = try c.decode(String.self, forKey: .occurredAt)
    }

    var occurredDate: Date? { MSTime.date(from: occurredAt) }

    /// The properties as plain values, the shape `track(_:properties:)` takes.
    var plainProperties: [String: Any] { properties.mapValues { $0.plainValue } }
}

struct PendingEventsResponse: Decodable {
    let events: [PendingEvent]
}

extension JSONValue {
    /// The Foundation value for this JSON (String, Double, Bool, NSNull, arrays, dictionaries).
    var plainValue: Any {
        switch self {
        case .string(let s): return s
        case .number(let n): return n
        case .bool(let b):   return b
        case .null:          return NSNull()
        case .object(let o): return o.mapValues { $0.plainValue }
        case .array(let a):  return a.map { $0.plainValue }
        }
    }
}
