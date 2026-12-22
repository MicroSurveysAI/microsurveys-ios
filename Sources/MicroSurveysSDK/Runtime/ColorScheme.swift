//
//  ColorScheme.swift
//  MicroSurveysSDK
//
//  Picks light or dark for a survey from the host's override, the project's Mode setting and the
//  app's current mode (API-CONTRACT §Theme › Light and dark mode). UIKit-free so the rules are unit
//  tested on their own; the presenter turns the answer into `overrideUserInterfaceStyle`.
//

import Foundation

/// Light or dark mode for surveys, set by the host app with `MicroSurveysSDK.colorScheme`.
public enum SurveyColorScheme: String, Equatable {
    /// Follow the app (default): the mode of the screen the survey opens from.
    case system
    /// Always light.
    case light
    /// Always dark.
    case dark
}

enum ColorSchemeResolver {

    /// The colors a saved light palette sets that would clash with a dark screen. `accent` and
    /// `accentText` aren't here: an accent-only theme has always rendered on the dark defaults.
    private static let lightPaletteKeys: [KeyPath<ProjectTheme, String?>] = [
        \.surface, \.background, \.text, \.secondaryText, \.border,
    ]

    /// The scheme a survey must use whatever the app's mode, or `nil` to follow the app.
    /// Order: the host's override, then the project's `colorScheme`, then the keep-light rule.
    static func forcedScheme(override: SurveyColorScheme, theme: ProjectTheme?) -> SurveyColorScheme? {
        if override != .system { return override }
        switch theme?.colorScheme {
        case "light": return .light
        case "dark": return .dark
        default: break
        }
        // Keep-light: a project that saved light colors and no dark palette stays light, as it was
        // before dark mode existed, until a PM adds dark colors. Only when following the app.
        if let theme, !hasDarkPalette(theme), lightPaletteKeys.contains(where: { isSet(theme[keyPath: $0]) }) {
            return .light
        }
        return nil
    }

    /// The scheme a survey renders in, given whether the app is currently dark.
    static func resolve(override: SurveyColorScheme, theme: ProjectTheme?, appIsDark: Bool) -> SurveyColorScheme {
        forcedScheme(override: override, theme: theme) ?? (appIsDark ? .dark : .light)
    }

    /// True when the theme carries a dark palette with at least one color.
    static func hasDarkPalette(_ theme: ProjectTheme?) -> Bool {
        guard let dark = theme?.dark else { return false }
        return [dark.accent, dark.accentText, dark.background, dark.surface, dark.text, dark.secondaryText, dark.border]
            .contains(where: isSet)
    }

    private static func isSet(_ value: String?) -> Bool {
        guard let value else { return false }
        return !value.trimmingCharacters(in: .whitespaces).isEmpty
    }
}
