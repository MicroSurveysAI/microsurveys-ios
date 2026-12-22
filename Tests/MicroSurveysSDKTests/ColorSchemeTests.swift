import XCTest
@testable import MicroSurveysSDK

#if canImport(UIKit)
import UIKit

/// The light/dark vectors shared by every MicroSurveys SDK (API contract, "Light and dark mode"):
/// theme JSON → scheme → the colors a survey draws.
final class ColorSchemeTests: XCTestCase {

    private let allLight = ##""accent":"#FF5500","accentText":"#000000","background":"#101010","surface":"#FFFFF0","text":"#111111","secondaryText":"#666666","border":"#DDDDDD""##

    private func theme(_ json: String) throws -> ProjectTheme? {
        try JSONDecoder().decode(ThemeEnvelope.self, from: Data(##"{"theme":{\##(json)}}"##.utf8)).theme
    }

    /// The scheme and the surface/accent a survey draws for one vector.
    private func render(_ json: String, appIsDark: Bool, override: SurveyColorScheme = .system)
        throws -> (scheme: SurveyColorScheme, surface: String, accent: String) {
        let project = try theme(json)
        let scheme = ColorSchemeResolver.resolve(override: override, theme: project, appIsDark: appIsDark)
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let survey = Presenter.makeTheme(from: project)
        return (scheme, hex(survey.surface.resolvedColor(with: traits)), hex(survey.accent.resolvedColor(with: traits)))
    }

    private func hex(_ color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int(round(r * 255)), Int(round(g * 255)), Int(round(b * 255)))
    }

    // SDK defaults.
    private let lightSurface = "#FFFFFF", darkSurface = "#1A1A1E"
    private let lightAccent = "#2E7272", darkAccent = "#41B2B2"

    func testContractVectors() throws {
        // {} follows the app.
        XCTAssertTrue(try render("", appIsDark: true) == (.dark, darkSurface, darkAccent))
        XCTAssertTrue(try render("", appIsDark: false) == (.light, lightSurface, lightAccent))
        // Accent only: dark defaults + the brand accent.
        XCTAssertTrue(try render(##""accent":"#FF5500""##, appIsDark: true) == (.dark, darkSurface, "#FF5500"))
        // All seven light colors, no dark palette: keep-light.
        XCTAssertTrue(try render(allLight, appIsDark: true) == (.light, "#FFFFF0", "#FF5500"))
        // ...but a pin or an override forces dark: dark defaults + the brand accent.
        XCTAssertTrue(try render(allLight, appIsDark: false, override: .dark) == (.dark, darkSurface, "#FF5500"))
        XCTAssertTrue(try render(allLight + ##","colorScheme":"dark""##, appIsDark: false) == (.dark, darkSurface, "#FF5500"))
        // A dark palette: missing keys take the dark default, never the light value.
        XCTAssertTrue(try render(allLight + ##","dark":{"surface":"#202020"}"##, appIsDark: true) == (.dark, "#202020", darkAccent))
        let withDark = allLight + ##","dark":{"surface":"#202020","accent":"#88CCFF"}"##
        XCTAssertTrue(try render(withDark, appIsDark: true, override: .light) == (.light, "#FFFFF0", "#FF5500"))
        XCTAssertTrue(try render(withDark + ##","colorScheme":"light""##, appIsDark: true) == (.light, "#FFFFF0", "#FF5500"))
        // Code wins over the console pin.
        XCTAssertTrue(try render(withDark + ##","colorScheme":"light""##, appIsDark: true, override: .dark) == (.dark, "#202020", "#88CCFF"))
        XCTAssertTrue(try render(##""colorScheme":"dark""##, appIsDark: false) == (.dark, darkSurface, darkAccent))
        // Unknown scheme = auto.
        XCTAssertTrue(try render(##""colorScheme":"sepia""##, appIsDark: true) == (.dark, darkSurface, darkAccent))
    }

    func testFollowsTheAppUnlessForced() throws {
        XCTAssertNil(ColorSchemeResolver.forcedScheme(override: .system, theme: nil))
        XCTAssertNil(ColorSchemeResolver.forcedScheme(override: .system, theme: try theme(##""accent":"#FF5500""##)))
        XCTAssertEqual(ColorSchemeResolver.forcedScheme(override: .system, theme: try theme(allLight)), .light)
        XCTAssertNil(ColorSchemeResolver.forcedScheme(override: .system, theme: try theme(allLight + ##","dark":{"text":"#EEE"}"##)))
    }

    func testMalformedDarkPaletteKeepsTheRestOfTheTheme() throws {
        let project = try XCTUnwrap(try theme(##""accent":"#FF5500","dark":"nope""##))
        XCTAssertEqual(project.accent, "#FF5500")
        XCTAssertFalse(ColorSchemeResolver.hasDarkPalette(project))
        let typed = try XCTUnwrap(try theme(##""dark":{"surface":3,"text":"#EEEEEE"}"##))
        XCTAssertEqual(typed.dark?.text, "#EEEEEE")
        XCTAssertNil(typed.dark?.surface)
    }
}
#endif
