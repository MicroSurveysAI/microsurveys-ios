//
//  Presenter.swift
//  MicroSurveysSDK
//
//  Finds the top-most view controller and presents an eligible survey via
//  `MicroSurveysUI.present(...)`. Maps the project's `ProjectTheme` (from the
//  config payload) onto a `SurveyTheme`, falling back to `.default`. Hosts can
//  override where surveys anchor via `presentationAnchor`.
//
//  UIKit-only; the engine/networking layers don't depend on it.
//

#if canImport(UIKit)
import UIKit

final class Presenter {

    /// Optional host override: return the VC surveys should present from.
    var presentationAnchor: (() -> UIViewController?)?

    /// Theme applied to presented surveys; set from the fetched project theme.
    var theme: SurveyTheme = .default

    /// The project theme `theme` was built from; its Mode setting and palettes pick light or dark.
    var projectTheme: ProjectTheme?

    /// The host's light/dark override. Changing it restyles a survey that is already open.
    var colorScheme: SurveyColorScheme = .system {
        didSet {
            guard colorScheme != oldValue, let controller = openSurvey else { return }
            controller.overrideUserInterfaceStyle = interfaceStyle(presentingFrom: controller.presentingViewController)
        }
    }

    /// The survey on screen, if any, so a new override reaches it.
    private weak var openSurvey: SurveyViewController?

    /// Presents `survey` from the top-most (or host-provided) VC. Returns the
    /// `SurveyResult` (or `nil` if no anchor was available). Must be called on
    /// the main thread.
    @discardableResult
    func present(survey: Survey, preferredLanguages: [String]? = nil, completion: @escaping (SurveyResult?) -> Void) -> Bool {
        guard let anchor = presentationAnchor?() ?? Presenter.topViewController() else {
            MSLog.info("present skipped '\(survey.name)': no view controller found to present from")
            completion(nil)
            return false
        }
        // One survey at a time. If a survey is already on screen, or the anchor is already
        // presenting / mid-transition, don't try to stack another — UIKit would silently drop it,
        // making presentation nondeterministic. Skip deterministically instead.
        if anchor is SurveyViewController
            || anchor.presentedViewController != nil
            || anchor.isBeingPresented
            || anchor.isBeingDismissed {
            MSLog.info("present skipped '\(survey.name)': a survey is already on screen (one at a time)")
            completion(nil)
            return false
        }
        MSLog.info("presenting '\(survey.name)'")
        // Per-survey presentation override (falls back to the project theme's position).
        var surveyTheme = theme
        surveyTheme.interfaceStyle = interfaceStyle(presentingFrom: anchor)
        switch survey.presentation {
        case "dialog", "center": surveyTheme.position = .center
        case "sheet", "bottom":  surveyTheme.position = .bottom
        default: break
        }
        // The custom card (dialog, and the iOS 14 bottom card) runs its OWN entrance animation, so
        // present it without the system transition — otherwise it animates in twice.
        let customCard: Bool
        if #available(iOS 15.0, *) { customCard = surveyTheme.position != .bottom } else { customCard = true }
        openSurvey = MicroSurveysUI.present(survey: survey, on: anchor, theme: surveyTheme, animated: !customCard,
                                            preferredLanguages: preferredLanguages) { result in
            MSLog.info("survey '\(survey.name)' closed (completed=\(result.completed), dismissed=\(result.dismissed), answers=\(result.answers.count))")
            completion(result)
        }
        return true
    }

    // MARK: Light / dark

    /// The style to force on a survey presented from `anchor`, or `.unspecified` to let it follow
    /// the app. A survey inherits its window's style, so it already follows the system, a window
    /// override and `Info.plist`. An app that sets `overrideUserInterfaceStyle` on a view controller
    /// below the window doesn't reach it, so when the anchor's style differs from its window's, the
    /// anchor's is copied (it then holds while the survey is open).
    func interfaceStyle(presentingFrom anchor: UIViewController?) -> UIUserInterfaceStyle {
        switch ColorSchemeResolver.forcedScheme(override: colorScheme, theme: projectTheme) {
        case .light: return .light
        case .dark: return .dark
        case .system, nil: break
        }
        guard let anchor, let window = anchor.viewIfLoaded?.window else { return .unspecified }
        let anchorStyle = anchor.traitCollection.userInterfaceStyle
        return anchorStyle != window.traitCollection.userInterfaceStyle ? anchorStyle : .unspecified
    }

    // MARK: Top view controller

    /// Walks from the active foreground scene's key window down through any
    /// presented controllers to find the front-most VC.
    static func topViewController() -> UIViewController? {
        guard let root = keyWindow()?.rootViewController else { return nil }
        return topMost(of: root)
    }

    private static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }

        // Prefer the foreground-active scene's key window.
        if let active = scenes.first(where: { $0.activationState == .foregroundActive }) {
            if let key = active.windows.first(where: { $0.isKeyWindow }) ?? active.windows.first {
                return key
            }
        }
        // Fall back to any scene's key window.
        for scene in scenes {
            if let key = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first {
                return key
            }
        }
        return nil
    }

    private static func topMost(of controller: UIViewController) -> UIViewController {
        if let presented = controller.presentedViewController {
            return topMost(of: presented)
        }
        if let nav = controller as? UINavigationController, let top = nav.visibleViewController {
            return topMost(of: top)
        }
        if let tab = controller as? UITabBarController, let selected = tab.selectedViewController {
            return topMost(of: selected)
        }
        return controller
    }
}

// MARK: - Theme mapping

extension Presenter {

    /// Map the dashboard-configured project theme onto a `SurveyTheme`, starting from `.default`
    /// and overriding only the keys provided (colors, radii, spacing, position, alignment, font).
    static func makeTheme(from project: ProjectTheme?) -> SurveyTheme {
        var theme = SurveyTheme.default
        guard let project else { return theme }

        // Each color resolves per mode (API-CONTRACT §Theme › Light and dark mode). Light: the
        // light defaults, then the top-level colors. Dark: the dark defaults, then the `dark`
        // palette; with no dark palette only the brand accent carries over. Whether a survey
        // shows light or dark is decided at presentation (`interfaceStyle`).
        let light = SurveyTheme.Palette.light, dark = SurveyTheme.Palette.dark
        let darkColors = ColorSchemeResolver.hasDarkPalette(project) ? project.dark : nil
        func color(_ key: KeyPath<ProjectThemeColors, String?>, _ lightValue: String?,
                   _ lightDefault: UIColor, _ darkDefault: UIColor, carriesOver: Bool = false) -> UIColor {
            let lightColor = UIColor(msHex: lightValue) ?? lightDefault
            let darkValue = darkColors.map { $0[keyPath: key] } ?? (carriesOver ? lightValue : nil)
            let darkColor = UIColor(msHex: darkValue) ?? darkDefault
            return SurveyTheme.dynamic(light: lightColor, dark: darkColor)
        }
        theme.accent = color(\.accent, project.accent, light.accent, dark.accent, carriesOver: true)
        theme.accentText = color(\.accentText, project.accentText, light.accentText, dark.accentText, carriesOver: true)
        theme.background = color(\.background, project.background, light.background, dark.background)
        theme.surface = color(\.surface, project.surface, light.surface, dark.surface)
        theme.text = color(\.text, project.text, light.text, dark.text)
        theme.secondaryText = color(\.secondaryText, project.secondaryText, light.secondaryText, dark.secondaryText)
        theme.border = color(\.border, project.border, light.border, dark.border)

        // cornerRadius present ⇒ the PM chose a custom radius (overrides the device-native sheet
        // corner). Absent/null ⇒ keep native sheet corners; the default radius is still used for
        // the dialog/iOS-14 card.
        if let radius = project.cornerRadius {
            theme.cornerRadius = CGFloat(radius)
            theme.controlCornerRadius = CGFloat(max(0, radius - 2)) // default if controlRadius omitted
            theme.useNativeSheetCorners = false
        }
        if let cr = project.controlRadius { theme.controlCornerRadius = CGFloat(cr) }
        if let sp = project.spacing { theme.spacing = CGFloat(sp) }
        if let ch = project.controlHeight { theme.controlHeight = CGFloat(ch) }
        if let scale = project.textScale { theme.textScale = CGFloat(scale) }
        // Full-round pill controls: corner radius = half the control height (capsule).
        if project.controlPill == true { theme.controlCornerRadius = theme.controlHeight / 2 }

        if project.position == "center" { theme.position = .center }
        switch project.alignment {
        case "center": theme.alignment = .center
        case "leading": theme.alignment = .natural
        default: break
        }

        // Prompt (title) typography.
        if let size = project.titleSize { theme.promptFontSize = CGFloat(size) }
        if let weight = project.titleWeight { theme.promptFontWeight = fontWeight(weight) }
        if let lh = project.titleLineHeight { theme.promptLineHeightMultiple = CGFloat(lh) }
        if let ls = project.titleLetterSpacing { theme.promptLetterSpacing = CGFloat(ls) }

        // Build every role font from size/weight + family + overall text scale (one place).
        theme.rebuildFonts(family: project.font)
        return theme
    }

    /// Maps a `titleWeight` string onto a `UIFont.Weight`; defaults to semibold.
    private static func fontWeight(_ name: String) -> UIFont.Weight {
        switch name.lowercased() {
        case "regular": return .regular
        case "medium": return .medium
        case "bold": return .bold
        default: return .semibold
        }
    }
}

extension UIColor {
    /// Parses `#RGB`, `#RRGGBB`, or `#RRGGBBAA` (with or without the leading `#`).
    /// Returns `nil` for empty/invalid input so callers keep their default.
    convenience init?(msHex hex: String?) {
        guard var hex = hex?.trimmingCharacters(in: .whitespacesAndNewlines), !hex.isEmpty else {
            return nil
        }
        if hex.hasPrefix("#") { hex.removeFirst() }

        // Expand shorthand #RGB → #RRGGBB.
        if hex.count == 3 {
            hex = hex.map { "\($0)\($0)" }.joined()
        }
        guard hex.count == 6 || hex.count == 8 else { return nil }

        var value: UInt64 = 0
        guard Scanner(string: hex).scanHexInt64(&value) else { return nil }

        let r, g, b, a: CGFloat
        if hex.count == 8 {
            r = CGFloat((value & 0xFF00_0000) >> 24) / 255
            g = CGFloat((value & 0x00FF_0000) >> 16) / 255
            b = CGFloat((value & 0x0000_FF00) >> 8) / 255
            a = CGFloat(value & 0x0000_00FF) / 255
        } else {
            r = CGFloat((value & 0xFF0000) >> 16) / 255
            g = CGFloat((value & 0x00FF00) >> 8) / 255
            b = CGFloat(value & 0x0000FF) / 255
            a = 1
        }
        self.init(red: r, green: g, blue: b, alpha: a)
    }
}
#endif
