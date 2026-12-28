//
//  MicroSurveysSDK.swift
//  MicroSurveysSDK iOS SDK
//
//  Public entry point. A host wires this up in ~3 lines:
//
//      let ms = MicroSurveysSDK(apiKey: "ms_live_xxx")
//      amplitude.add(plugin: ms.amplitudePlugin())   // forward events + identity
//      ms.start()                                     // fetch config + flush outbox
//
//  Optional, for non-Amplitude hosts or extra context:
//
//      ms.setUser(id: "user-123", properties: ["plan": "pro"])
//      ms.track("booking_completed", properties: ["amount": 42])
//
//  The instance owns the API client, config cache, identity store, trigger
//  engine, and (on UIKit) the presenter; it conforms to `MSEventForwarding` so
//  the Amplitude plugin can feed it.
//

import Foundation

#if canImport(AmplitudeSwift)
import AmplitudeSwift
#endif

#if canImport(UIKit)
import UIKit
#endif

public final class MicroSurveysSDK {

    /// MicroSurveysSDK project API key (public key, prefixed `ms_live_` or `ms_test_`).
    public let apiKey: String

    /// Base URL for the MicroSurveys API. Override for self-hosted deployments.
    public let apiBaseURL: URL

    // MARK: Runtime collaborators

    private let apiClient: APIClient
    private let configStore: ConfigStore
    private let identityStore: IdentityStore
    private let triggerStateStore: TriggerStateStore
    private let engine: TriggerEngine
    private let eventCounter = EventCounter()
    private var eventCountsTimer: Timer?
    private let mailbox = ServerEventsMailbox()

    #if canImport(UIKit)
    private let presenter = Presenter()
    private var foregroundObserver: NSObjectProtocol?
    private var backgroundObserver: NSObjectProtocol?
    #endif

    /// How often counted events are uploaded while event signals are on.
    private static let eventCountsInterval: TimeInterval = 60

    /// How long a cached config is treated as fresh. On app-foreground the SDK
    /// re-fetches only when the cache is older than this, so a long-lived app
    /// (suspended for days, never cold-launched) can't keep serving stale
    /// surveys/appearance. An unchanged fetch is a cheap ETag `304`.
    private static let configTTL: TimeInterval = 12 * 60 * 60

    public init(
        apiKey: String,
        apiBaseURL: URL = URL(string: "https://console.microsurveys.ai")!
    ) {
        self.apiKey = apiKey
        self.apiBaseURL = apiBaseURL

        let configStore = ConfigStore()
        let identityStore = IdentityStore()
        let triggerStateStore = TriggerStateStore()

        self.apiClient = APIClient(apiKey: apiKey, baseURL: apiBaseURL)
        self.configStore = configStore
        self.identityStore = identityStore
        self.triggerStateStore = triggerStateStore
        self.engine = TriggerEngine(store: triggerStateStore,
                                    identityProvider: { identityStore.snapshot() })

        configureEngine()
        configureMailbox()
        applyCachedTheme()
        startLifecycleObserver()
    }

    private func configureEngine() {
        engine.surveysProvider = { [weak self] in
            self?.configStore.config?.surveys ?? []
        }
        engine.onPresent = { [weak self] survey, trigger, identity in
            self?.present(survey: survey, trigger: trigger, identity: identity)
        }
        engine.onEvaluated = { [weak self] name, properties, decisions, occurredAt in
            self?.sendDebug(event: name, properties: DebugEntry.displayProperties(properties), decisions: decisions,
                            at: occurredAt ?? Date())
        }
        engine.onLateDecision = { [weak self] decision in
            self?.sendDebug(event: nil, properties: [:], decisions: [decision])
        }
    }

    private func configureMailbox() {
        mailbox.isEnabled = { [weak self] in
            self?.configStore.pendingEvents ?? false
        }
        mailbox.isWaiting = { [weak self] in
            guard let self else { return false }
            return self.engine.isWaitingOnServerEvent(serverEvents: self.configStore.serverEvents)
        }
        mailbox.ids = { [weak self] in
            guard let identity = self?.identityStore.snapshot() else { return (nil, nil) }
            return (identity.amplitudeUserId ?? identity.hostUserId, identity.amplitudeDeviceId)
        }
        mailbox.fetch = { [weak self] userId, deviceId in
            guard let self else { return [] }
            return try await self.apiClient.fetchPendingEvents(userId: userId, deviceId: deviceId)
        }
        mailbox.replay = { [weak self] events in
            self?.replay(events)
        }
    }

    // MARK: Server events

    /// Replays server events like `track(_:properties:)`, in the order they
    /// happened, with two differences: sequence progress uses each event's
    /// `occurredAt`, and they aren't counted in event signals.
    private func replay(_ events: [PendingEvent]) {
        for (event, at) in PendingEvent.replayOrder(events, fallback: Date()) {
            engine.process(name: event.name, properties: event.plainProperties, occurredAt: at)
        }
    }

    // MARK: Live debugger

    /// Sends a debugger entry when the dashboard picked the current user as a test device.
    /// `at` is when the event happened (a replayed server event's `occurredAt`).
    private func sendDebug(event: String?, properties: [String: JSONValue], decisions: [Decision], at: Date = Date()) {
        guard let target = configStore.debugTarget else { return }
        let endUserId = identityStore.snapshot().endUserId
        guard target.users.contains(DebugKey.make(projectId: target.projectId, endUserId: endUserId)) else { return }
        apiClient.recordDebug(DebugEntry(at: MSTime.string(from: at), event: event,
                                         properties: properties, decisions: decisions),
                              endUserId: endUserId,
                              context: DeviceContext.current(),
                              sdkVersion: Self.sdkVersion)
    }

    // MARK: Lifecycle

    /// Loads the cached config (already done at init), flushes any queued
    /// impressions/responses, and refreshes the config from the network.
    /// Safe to call once early in app launch.
    public func start() {
        MSLog.info("start: key=\(apiKey.prefix(11))…, base=\(apiBaseURL.absoluteString)")
        apiClient.flush()
        // Checks the server-events mailbox now if the cached config has it on, or
        // once the fetched config turns it on.
        mailbox.start()
        loadConfig { [weak self] in self?.mailbox.resume() }
        startEventCountsTimer()
    }

    // MARK: Event signals

    /// Counts an event when the project has event signals on. Both entry points
    /// (`track` and the Amplitude plugin) go through here.
    private func count(name: String, properties: [String: Any]) {
        guard configStore.eventSignals else { return }
        eventCounter.record(name: name, properties: properties)
        if eventCounter.size >= EventCounter.maxNames { flushEventCounts() }
    }

    /// Uploads the events counted since the last upload (no-op when there are none).
    func flushEventCounts() {
        guard eventCounter.size > 0 else { return }
        apiClient.recordEventCounts(eventCounter.drain(),
                                    context: DeviceContext.current(),
                                    sdkVersion: Self.sdkVersion)
    }

    private func startEventCountsTimer() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.eventCountsTimer == nil else { return }
            self.eventCountsTimer = Timer.scheduledTimer(withTimeInterval: Self.eventCountsInterval,
                                                         repeats: true) { [weak self] _ in
                self?.flushEventCounts()
            }
        }
    }

    /// Re-fetches `/api/sdk/config` (ETag-aware) and updates the cache + theme.
    /// Foreground refresh is automatic (see `refreshConfigIfStale`); call this
    /// directly only to force an unconditional refresh.
    public func refreshConfig() {
        loadConfig()
    }

    /// Fetches config, then calls `done` whether or not the fetch succeeded.
    private func loadConfig(then done: (() -> Void)? = nil) {
        Task { [weak self] in
            guard let self else { return }
            defer { done?() }
            do {
                let result = try await self.apiClient.fetchConfig(etag: self.configStore.etag)
                switch result {
                case .notModified:
                    break
                case let .config(rawData, _, _, etag):
                    self.configStore.save(rawConfig: rawData, etag: etag)
                    self.applyCachedTheme()
                }
            } catch {
                // Keep the cached config; the SDK still works offline.
                MSLog.info("config fetch failed (\(error)); keeping cached config")
            }
        }
    }

    /// Re-fetches config only when the cache is missing or older than
    /// `configTTL` (12h). Fired automatically on app-foreground so long-lived
    /// apps refresh without the host wiring up a timer; safe to call manually.
    public func refreshConfigIfStale() {
        if let storedAt = configStore.storedAt,
           Date().timeIntervalSince(storedAt) < Self.configTTL {
            return
        }
        MSLog.info("config cache stale (TTL \(Int(Self.configTTL))s); refreshing")
        refreshConfig()
    }

    // MARK: Identity

    // MARK: Language

    private let localeLock = NSLock()
    private var localeOverride: String?

    /// The language surveys are shown in when the app picks it itself (an in-app language setting):
    /// a BCP 47 tag such as `"pt-BR"`. `nil` goes back to the device's languages, which already
    /// reflect a per-app language chosen in Settings. Only surveys the customer added languages to
    /// change; the rest show as written. See API-CONTRACT §Languages.
    public func setLocale(_ tag: String?) {
        localeLock.lock(); defer { localeLock.unlock() }
        let trimmed = tag?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        localeOverride = trimmed.isEmpty ? nil : trimmed
    }

    /// The user's languages, most preferred first: the `setLocale` value, else the device's list.
    var preferredLanguages: [String] {
        localeLock.lock(); defer { localeLock.unlock() }
        return localeOverride.map { [$0] } ?? Locale.preferredLanguages
    }

    private var appLanguageOverride: String? {
        localeLock.lock(); defer { localeLock.unlock() }
        return localeOverride
    }

    /// Identify the current user and/or attach properties used by `audienceMatch`.
    /// For Amplitude hosts this is optional — identity flows in via the plugin —
    /// but it's the primary path for non-Amplitude integrations.
    public func setUser(id: String?, properties: [String: Any] = [:]) {
        identityStore.setUser(id: id, properties: properties.isEmpty ? nil : properties)
    }

    // MARK: Manual events

    /// Record an event manually. Use this when not using Amplitude, or for
    /// events that don't flow through Amplitude's SDK. Pushed straight into the
    /// trigger engine with the current identity snapshot.
    public func track(_ name: String, properties: [String: Any] = [:]) {
        count(name: name, properties: properties)
        engine.process(name: name, properties: properties)
    }

    /// Back-compat alias for `track(_:properties:)`.
    public func trackEvent(_ name: String, properties: [String: Any] = [:]) {
        track(name, properties: properties)
    }

    // MARK: Amplitude

    #if canImport(AmplitudeSwift)
    /// The enrichment plugin to register on your Amplitude instance:
    /// `amplitude.add(plugin: ms.amplitudePlugin())`. Forwards events + identity
    /// into the SDK and returns every event unmodified.
    public func amplitudePlugin() -> Plugin {
        MicroSurveysAmplitudePlugin(forwarder: self)
    }
    #endif

    // MARK: Presentation

    #if canImport(UIKit)
    /// Host override for where surveys present from. Defaults to the top-most
    /// view controller of the active scene's key window.
    public var presentationAnchor: (() -> UIViewController?)? {
        get { presenter.presentationAnchor }
        set { presenter.presentationAnchor = newValue }
    }

    /// Refreshes config on every app-foreground, throttled by `configTTL`, checks the
    /// server-events mailbox (not throttled) and sends anything still queued.
    private func startLifecycleObserver() {
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshConfigIfStale()
            self?.mailbox.resume()
            // Retry timers don't run while the app is suspended: send anything still queued.
            self?.apiClient.flush()
        }
        // The app may be suspended or killed in the background: send what was counted first.
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.flushEventCounts()
            self?.mailbox.pause()
        }
    }

    deinit {
        eventCountsTimer?.invalidate()
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
        }
    }

    /// Light or dark mode for surveys. `.system` (default) follows the screen the survey opens
    /// from, which covers apps that follow the device setting or set a mode through UIKit
    /// (`Info.plist`, `overrideUserInterfaceStyle`, SwiftUI's `.preferredColorScheme` on the
    /// window). Set `.light` or `.dark` when your app's theme lives only in its own UI layer
    /// (SwiftUI `.environment(\.colorScheme)`, hand-rolled colors), and update it when that theme
    /// changes; an open survey follows. Wins over the dashboard's Mode setting. Main thread only.
    public var colorScheme: SurveyColorScheme {
        get { presenter.colorScheme }
        set { presenter.colorScheme = newValue }
    }

    private func applyCachedTheme() {
        let project = configStore.theme
        DispatchQueue.main.async { [weak self] in
            self?.presenter.projectTheme = project
            self?.presenter.theme = Presenter.makeTheme(from: project)
        }
        // If the theme names a Google Font that isn't registered yet, fetch it at runtime
        // (in memory — never bundled, never written to disk) and re-apply once it's available.
        if let family = project?.font, family != "system", !family.isEmpty,
           UIFont.fontNames(forFamilyName: family).isEmpty {
            GoogleFontLoader.load(family: family) { [weak self] ok in
                if ok { self?.applyCachedTheme() }
            }
        }
    }

    private func present(survey: Survey, trigger: Trigger, identity: MSIdentity) {
        let endUserId = identity.endUserId
        let userProps = identity.userProperties
        let shownAt = Date()
        let impressionId = UUID().uuidString
        // The user's languages are read once for this showing, so what's shown (picked again from the
        // same list by MicroSurveysUI.present) and what's reported always agree.
        let preferred = preferredLanguages
        let localized = survey.localized(for: preferred)
        let context = DeviceContext.current(preferred: preferred,
                                            appLanguageOverride: appLanguageOverride,
                                            surveyLanguage: localized.language)

        let presented = presenter.present(survey: survey, preferredLanguages: preferred) { [weak self] result in
            // `nil` means it was never shown, so there's no impression to close.
            guard let self, let result else { return }
            // The impression went out when the survey appeared. Closed without an answer:
            // send it again with the same id so the server marks it dismissed.
            if result.dismissed {
                self.apiClient.recordImpression(clientId: impressionId,
                                                surveyId: survey.id,
                                                triggerId: trigger.id,
                                                endUserId: endUserId,
                                                shownAt: shownAt,
                                                dismissed: true,
                                                context: context)
            }
            // A pure dismissal (closed with no answers) is an impression, NOT a response —
            // don't submit one, or it inflates the response count. Partial multi-step answers
            // (answered ≥1, then dropped) still count.
            if result.completed || !result.answers.isEmpty {
                self.apiClient.recordResponse(surveyId: survey.id,
                                              endUserId: endUserId,
                                              completed: result.completed,
                                              submittedAt: Date(),
                                              userProps: userProps,
                                              impressionId: impressionId,
                                              triggerId: trigger.id,
                                              context: context,
                                              answers: result.answers)
            }
        }
        // Count the impression the moment the survey is on screen, not when it closes.
        if presented {
            apiClient.recordImpression(clientId: impressionId,
                                       surveyId: survey.id,
                                       triggerId: trigger.id,
                                       endUserId: endUserId,
                                       shownAt: shownAt,
                                       dismissed: false,
                                       context: context)
        }
        let reason: DecisionReason = presented ? .shown
            : (presentationAnchor?() ?? Presenter.topViewController()) == nil ? .notPresentable : .anotherSurveyShowing
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.sendDebug(event: nil, properties: [:],
                            decisions: [Decision(surveyId: survey.id, triggerId: trigger.id, reason: reason)])
        }
    }
    #else
    /// No UIKit (e.g. `swift build` on macOS): theme/presentation/lifecycle are no-ops.
    private func startLifecycleObserver() {}
    private func applyCachedTheme() {}
    private func present(survey: Survey, trigger: Trigger, identity: MSIdentity) {}
    #endif
}

// MARK: - Logging

public extension MicroSurveysSDK {
    /// Verbose SDK logging to the Xcode console. Defaults to ON in DEBUG builds and OFF in release.
    /// Filter the console by "[MicroSurveys]" to see events, trigger decisions (and skip reasons),
    /// presentation, and network calls.
    static var loggingEnabled: Bool {
        get { MSLog.level != .off }
        set { MSLog.level = newValue ? .debug : .off }
    }
}

// MARK: - MSEventForwarding

extension MicroSurveysSDK: MSEventForwarding {
    func forwardIdentity(userId: String?, deviceId: String?, userProperties: [String: Any]?) {
        identityStore.updateFromAmplitude(userId: userId,
                                          deviceId: deviceId,
                                          userProperties: userProperties)
    }

    func forwardEvent(name: String, properties: [String: Any]) {
        count(name: name, properties: properties)
        engine.process(name: name, properties: properties)
    }
}
