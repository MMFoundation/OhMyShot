import Foundation
import Testing
@testable import OMSCore

/// Settings › Capture › Mark Up as it is kept: the tool in-place Mark Up starts with, whether tools stay in hand, and
/// the tool last in hand in place.
@MainActor
struct EditorToolPreferencesTests {
    private func defaults() throws -> (UserDefaults, String) {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suite)), suite)
    }

    @Test func markUpStartsWithSelectAndPutsToolsDownUntilChosen() throws {
        let (defaults, suite) = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = EditorToolPreferences(defaults: defaults)
        #expect(preferences.inPlaceOpeningTool == .tool(.select))
        #expect(!preferences.keepsToolsInHand && !preferences.closesAfterCopyOrSave)
        #expect(preferences.lastInPlaceTool == nil)
        #expect(preferences.inPlaceStartingTool == .select)
    }

    @Test func theChoicesAreKept() throws {
        let (defaults, suite) = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = EditorToolPreferences(defaults: defaults)
        preferences.inPlaceOpeningTool = .tool(.highlightBox)
        preferences.keepsToolsInHand = true
        preferences.closesAfterCopyOrSave = true
        preferences.lastInPlaceTool = .counter
        let reopened = EditorToolPreferences(defaults: defaults)
        #expect(reopened.inPlaceOpeningTool == .tool(.highlightBox))
        #expect(reopened.keepsToolsInHand && reopened.closesAfterCopyOrSave)
        #expect(reopened.lastInPlaceTool == .counter)
        #expect(reopened.inPlaceStartingTool == .highlightBox)
        reopened.inPlaceOpeningTool = .lastUsed
        #expect(EditorToolPreferences(defaults: defaults).inPlaceOpeningTool == .lastUsed)
    }

    /// Last tool used is the one last in hand in place, and Select before there is one.
    @Test func lastToolUsedStartsWithTheToolLastPickedUp() throws {
        let (defaults, suite) = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = EditorToolPreferences(defaults: defaults)
        preferences.inPlaceOpeningTool = .lastUsed
        #expect(preferences.inPlaceStartingTool == .select)
        preferences.lastInPlaceTool = .text
        #expect(preferences.inPlaceStartingTool == .text)
        // A tool chosen comes first, whatever was in hand last.
        preferences.inPlaceOpeningTool = .tool(.magnifier)
        #expect(preferences.inPlaceStartingTool == .magnifier)
    }

    /// What was kept is read forgivingly: a tool in-place Mark Up doesn't offer, an action, or nonsense is the default.
    @Test func whatWasKeptIsReadForgivingly() throws {
        let (defaults, suite) = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        for kept in ["crop", "background", "copy", "pickColor", "laser", ""] {
            defaults.set(kept, forKey: "annotation.inPlaceOpeningTool")
            defaults.set(kept, forKey: "annotation.lastInPlaceTool")
            let preferences = EditorToolPreferences(defaults: defaults)
            #expect(preferences.inPlaceOpeningTool == .default, "\(kept)")
            #expect(preferences.lastInPlaceTool == nil, "\(kept)")
        }
        #expect(EditorToolPreferences.OpeningTool(rawValue: "lastUsed") == .lastUsed)
        #expect(EditorToolPreferences.OpeningTool(rawValue: "spotlight") == .tool(.spotlight))
        #expect(EditorToolPreferences.OpeningTool.tool(.spotlight).rawValue == "spotlight")
    }

    /// The tools to start with are every tool but the editor's own Crop and Background.
    @Test func theToolsToStartWithAreTheToolsInPlaceOffers() {
        let offered = EditorToolPreferences.OpeningTool.toolGroups.flatMap { $0 }
        #expect(offered == EditorShortcut.allCases.filter { $0.isTool && $0 != .crop && $0 != .background })
        #expect(offered.first == .select)
    }

    /// Reset puts both choices back and leaves the tool last in hand, which the app keeps rather than chooses.
    @Test func restoringTheDefaultsLeavesTheToolLastPickedUp() throws {
        let (defaults, suite) = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = EditorToolPreferences(defaults: defaults)
        preferences.inPlaceOpeningTool = .lastUsed
        preferences.keepsToolsInHand = true
        preferences.closesAfterCopyOrSave = true
        preferences.lastInPlaceTool = .arrow
        preferences.restoreDefaults()
        #expect(preferences.inPlaceOpeningTool == .default && !preferences.keepsToolsInHand)
        #expect(defaults.object(forKey: "annotation.inPlaceOpeningTool") == nil)
        #expect(defaults.object(forKey: "annotation.keepsToolsInHand") == nil)
        #expect(!preferences.closesAfterCopyOrSave && defaults.object(forKey: "annotation.closesAfterCopyOrSave") == nil)
        let reopened = EditorToolPreferences(defaults: defaults)
        #expect(reopened.inPlaceOpeningTool == .default && !reopened.keepsToolsInHand)
        #expect(reopened.lastInPlaceTool == .arrow)
    }

    /// A choice changing is announced once; the tool last in hand, or a choice set to what it was, is not.
    @Test func everyChangeOfAChoiceIsAnnounced() throws {
        let (defaults, suite) = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = EditorToolPreferences(defaults: defaults)
        let posts = Posts()
        let observer = NotificationCenter.default.addObserver(forName: EditorToolPreferences.didChange, object: preferences, queue: nil) { _ in posts.count += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        preferences.keepsToolsInHand = true
        preferences.keepsToolsInHand = true
        preferences.inPlaceOpeningTool = .lastUsed
        preferences.lastInPlaceTool = .pen
        #expect(posts.count == 2)
        preferences.restoreDefaults()
        #expect(posts.count == 4)
    }
}

/// Counts what an observer saw, from wherever it is told.
private final class Posts: @unchecked Sendable {
    var count = 0
}
