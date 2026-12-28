# MicroSurveysSDK — iOS Integration

Add live in-app micro-surveys to your app. The SDK fetches your published survey
config, listens to your Amplitude events, evaluates triggers locally, and
presents the right survey at the right time — no per-survey host code.

## 1. Add the package (Swift Package Manager)

In Xcode → File → Add Package Dependencies…, enter the repository URL, or add it
to your `Package.swift`:

```swift
.package(url: "https://github.com/MicroSurveysAI/microsurveys-ios", from: "0.0.6")
```

Then add `MicroSurveysSDK` to your target's dependencies. The package links
`Amplitude-Swift`; the Amplitude integration is conditionally compiled, so apps
without Amplitude still build and can drive the SDK manually.

## 2. Wire it up (the 3 lines)

```swift
import MicroSurveysSDK
import AmplitudeSwift

let ms = MicroSurveysSDK(apiKey: "ms_live_xxx")   // your project's public API key
amplitude.add(plugin: ms.amplitudePlugin())        // forward events + identity
ms.start()                                          // fetch /api/sdk/config + flush outbox
```

- `amplitudePlugin()` returns an **enrichment** plugin that reads every tracked
  event and keeps an identity snapshot fresh. It returns each event **unmodified**
  (pure pass-through — it never drops or alters your analytics).
- `start()` loads the cached config immediately (so it works offline / on first
  frame), flushes any queued impressions/responses from a previous offline
  session, and refreshes config from the network (ETag-aware).

### Optional: non-Amplitude hosts / extra context

```swift
ms.setUser(id: "user-123", properties: ["plan": "pro"])      // identity + audience props
ms.track("booking_completed", properties: ["amount": 42])    // manual trigger event
```

`track(...)` feeds the same trigger engine as the Amplitude plugin, so you can
use either or both.

### Optional: control where surveys appear

```swift
ms.presentationAnchor = { myTopViewController }   // defaults to the active scene's top VC
```

### Optional: light and dark mode

Surveys follow your app's light or dark mode with no code when the app follows the device setting
or sets its mode through UIKit: `Info.plist` (`UIUserInterfaceStyle`), `overrideUserInterfaceStyle`
on a window or view controller, or SwiftUI's `.preferredColorScheme` on the window. The colors come
from the dashboard (Settings › Appearance: a light palette, an optional dark palette, and a Mode
setting to pin one).

If your app's theme lives only in its own UI layer (SwiftUI `.environment(\.colorScheme)`, your
own colors), tell the SDK which mode is on, and update it when the user switches:

```swift
ms.colorScheme = .dark      // .system (default, follow the app) | .light | .dark
```

An open survey follows the change. Code wins over the dashboard's Mode setting.

## 3. How a published survey reaches the screen

1. In the dashboard you publish a survey with a **trigger** (e.g. `page_view`
   on `screen=Wallet`, then `wallet_tap`) and eligibility rules (audience,
   sampling %, frequency, per-user cap, schedule window) plus a brand **theme**.
2. `GET /api/sdk/config` returns all ACTIVE surveys + the project theme; the SDK
   caches it to disk.
3. Each Amplitude event (or `ms.track(...)`) is matched against every active
   survey's trigger. When a trigger's full condition is satisfied, the SDK
   applies the eligibility order from the API contract:
   **window → trigger → frequency → audience → sampling → cap.**
4. If eligible, the survey is scheduled after `delaySeconds` (the cap is
   re-checked at fire time) and presented on the top-most view controller using
   your dashboard theme, in the user's language when the survey has it (see
   "Languages" below).
5. As soon as the survey appears the SDK POSTs an **impression**; if it's closed
   without an answer, it sends the same impression again marked `dismissed`. If
   answered, it POSTs a **response** (answers + completion). Both carry a UUID
   `clientId` and are queued in a small disk outbox. A failed send is retried
   every few seconds (2s, doubling to 30s) and when the app returns to the
   foreground.

Trigger progress, occurrence counters, sticky sampling decisions, and last-shown
timestamps persist per `endUserId` across app restarts.

`endUserId` = Amplitude `userId` → `deviceId` → host `setUser(id:)` → a generated,
persisted anonymous id.

## Languages

Surveys you add languages to in the dashboard carry their translations in the
config. The SDK compares the user's languages (`Locale.preferredLanguages`, which
reflects a per-app language set in Settings) with the survey's, and shows the
closest match: `pt-PT` gets a `pt-BR` translation when there's no `pt-PT`. No
match shows the survey as written. Only the text changes: answers carry the same
values in every language.

The card's own words ("Submit", "Next", "1 of 3", screen-reader labels, the
default thank-you) follow the language the survey is shown in, in 21 languages,
and fall back to English. Arabic and Hebrew lay out right to left. A survey whose
language isn't known keeps your app's layout direction.

Apps with an in-app language setting call `ms.setLocale("pt-BR")` (and
`setLocale(nil)` to follow the phone again). Hosts presenting a survey themselves
can pass `preferredLanguages:` to `MicroSurveysUI.present`.

Impressions and responses report `appLanguage` (the app's localization) and
`surveyLanguage` (what was shown) so the dashboard can show which languages your
users have.

## Assumptions / TODOs (resolve during the Xcode build)

- **Amplitude identity API:** the plugin reads `amplitude.getUserId()` /
  `amplitude.getDeviceId()` and harvests user properties from `$identify`
  events. If your Amplitude-Swift version exposes `amplitude.identity.userId /
  .deviceId / .userProperties`, prefer that single snapshot (see TODO in
  `Runtime/AmplitudePlugin.swift`).
- **Theme `position` / `font`:** the renderer is bottom-sheet + system-font only
  for MVP; `position: "center"` and custom font families are decoded but not yet
  applied (TODO in `Runtime/Presenter.swift`).
