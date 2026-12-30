import Foundation
import Testing
@testable import OMSCore

@MainActor
struct CaptureLoupeSizeSettingTests {
    @Test func aNewOrUnknownSizeUsesTheCompactDefault() throws {
        let (defaults, suite) = try makeIsolatedDefaults(prefix: "CaptureLoupeSizeTests-")
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(SettingsStore(defaults: defaults).captureLoupeSize == .small)
        defaults.set("unknown-size", forKey: "captureLoupeSize")
        #expect(SettingsStore(defaults: defaults).captureLoupeSize == .small)
    }

    @Test func theMagnifiedLensIsTheDefaultAndAnotherChoiceIsKept() throws {
        let (defaults, suite) = try makeIsolatedDefaults(prefix: "CaptureLoupeSizeTests-")
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(SettingsStore(defaults: defaults).captureLoupeStyle == .magnified)
        defaults.set("unknown-style", forKey: "captureLoupeStyle")
        #expect(SettingsStore(defaults: defaults).captureLoupeStyle == .magnified)
        for style in [CaptureLoupeStyle.square, .actualSize, .off] {
            SettingsStore(defaults: defaults).captureLoupeStyle = style
            #expect(SettingsStore(defaults: defaults).captureLoupeStyle == style)
        }
    }

    @Test func guideLinesStartOffAndKeepTheChoice() throws {
        let (defaults, suite) = try makeIsolatedDefaults(prefix: "CaptureLoupeSizeTests-")
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(SettingsStore(defaults: defaults).captureGuideLines == .off)
        for lines in CaptureGuideLines.allCases {
            SettingsStore(defaults: defaults).captureGuideLines = lines
            #expect(SettingsStore(defaults: defaults).captureGuideLines == lines)
        }
    }

    @Test func theMagnifiersLookIsKept() throws {
        let (defaults, suite) = try makeIsolatedDefaults(prefix: "CaptureLoupeSizeTests-")
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.captureLoupeLook == CaptureLoupeLook())
        settings.captureLoupeLook.border = .none
        settings.captureLoupeLook.withCommand = .off
        settings.captureLoupeLook.position = .centered
        #expect(SettingsStore(defaults: defaults).captureLoupeLook == settings.captureLoupeLook)
        // A look saved without one of its choices keeps the others.
        let partial = try JSONDecoder().decode(CaptureLoupeLook.self, from: Data(#"{"border":"thin"}"#.utf8))
        #expect(partial.border == .thin && partial.position == .beside && partial.showsReading)
    }

    @Test func theChosenSizeSurvivesReopeningSettings() throws {
        let (defaults, suite) = try makeIsolatedDefaults(prefix: "CaptureLoupeSizeTests-")
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        for size in CaptureLoupeSize.allCases {
            settings.captureLoupeSize = size
            #expect(SettingsStore(defaults: defaults).captureLoupeSize == size)
        }
    }
}
