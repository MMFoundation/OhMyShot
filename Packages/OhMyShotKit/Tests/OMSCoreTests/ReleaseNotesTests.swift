import Foundation
import Testing
@testable import OMSCore

struct ReleaseNotesTests {
    @Test func extractsExactVersionAndReferences() {
        let notes = "## [Unreleased]\nFuture\n## [1.2.0] - 2026-11-07\n### Fixed\n- Read [more][docs].\n## [1.1.0]\nOld\n[docs]: https://www.ohmyshot.org"
        let result = ReleaseNotes.section(in: notes, version: "1.2.0")!
        #expect(result.contains("### Fixed"))
        #expect(result.contains("[docs]: https://www.ohmyshot.org"))
        #expect(!result.contains("Future"))
        #expect(!result.contains("Old"))
        #expect(ReleaseNotes.section(in: notes, version: "1.2") == nil)
    }

    @Test func translatedNotesMustMatchTheRequestedVersion() {
        let english = "## [1.2.0]\nNew features\n## [1.1.0]\nOld features"
        let chinese = "## [1.2.0]\n新功能\n## [1.1.0]\n旧功能"
        #expect(ReleaseNotes.localizedSection(chinese, fallback: english, version: "1.2.0") == "新功能")
        #expect(ReleaseNotes.localizedSection("## [1.1.0]\n旧功能", fallback: english, version: "1.2.0") == "New features")
        #expect(ReleaseNotes.localizedSection(nil, fallback: english, version: "1.2.0") == "New features")
        #expect(ReleaseNotes.localizedSection("## [1.2.0]\n", fallback: english, version: "1.2.0") == "New features")
        #expect(ReleaseNotes.localizedSection("## [1.2.0]\n\n## [1.1.0]\n旧功能\n[docs]: https://www.ohmyshot.org", fallback: english, version: "1.2.0") == "New features")
        #expect(ReleaseNotes.localizedSection("## [1.2.0]\n[docs]: https://www.ohmyshot.org", fallback: english, version: "1.2.0") == "New features")
    }

    @Test func historyStartsAtInstalledReleaseAndFallsBackPerVersion() throws {
        let english = """
        ## [Unreleased]
        Work in progress
        ## [2.0.0] - 2026-12-25
        Too new
        ## [1.1.0] - 2026-11-07
        Current
        ## [1.0.0] - 2026-11-03
        See [details][post].
        ## [0.9.0]
        First release

        [post]: https://example.com/first
        """
        let translation = "## [1.1.0]\n改进\n## [1.0.0]\n\n## [0.9.0]\n初版"
        let releases = ReleaseNotes.history(localized: translation, fallback: english, through: "1.1.0")
        #expect(releases.map(\.version) == ["1.1.0", "1.0.0", "0.9.0"])
        let date = try #require(releases.first?.date)
        #expect(date.ISO8601Format() == "2026-11-07T00:00:00Z")
        #expect(releases.first?.markdown == "改进")
        let fallback = try #require(releases.first { $0.version == "1.0.0" })
        #expect(try AttributedString(markdown: fallback.markdown).runs.compactMap(\.link).first?.absoluteString == "https://example.com/first")
        #expect(releases.last?.markdown == "初版" && releases.last?.date == nil)
        #expect(ReleaseNotes.history(localized: translation, fallback: english, through: "1.1").isEmpty)
    }

    @Test func historyIgnoresExamplesEmptySectionsAndDuplicates() {
        let english = """
        ## [1.0]
        ```md
        ## [2.0]
        [sample]: example
        ```
        ## [0.9]
        ## [0.8]
        First
        ## [0.8]
        Duplicate
        """
        let history = ReleaseNotes.history(localized: nil, fallback: english, through: "1.0")
        #expect(history.map(\.id) == ["1.0", "0.8"])
        #expect(history.first?.markdown.contains("## [2.0]\n[sample]: example") == true)
        #expect(history.last?.markdown == "First")
    }

    @Test func resolvesChangelogReferenceLinks() {
        let text = ReleaseNotes.inline("Fixed capture. ([#20]; by [@fzlzjerry])", referencesIn: "[#20]: https://github.com/MMFoundation/OhMyShot/pull/20\n[@fzlzjerry]: https://github.com/fzlzjerry")
        #expect(text.runs.compactMap { $0.link }.count == 2)
        #expect(text.runs.compactMap { $0.link }.first?.absoluteString == "https://github.com/MMFoundation/OhMyShot/pull/20")
    }

    @Test func welcomeOncePerNewBuild() {
        #expect(ReleaseNotes.shouldShow(previousBuild: nil, currentBuild: "2"))
        #expect(ReleaseNotes.shouldShow(previousBuild: "2", currentBuild: "10"))
        #expect(!ReleaseNotes.shouldShow(previousBuild: "2", currentBuild: "2"))
        #expect(!ReleaseNotes.shouldShow(previousBuild: "10", currentBuild: "2"))
    }

    @Test func freshInstallWithOnboardingSuppressesReleaseNotesWhileUpdatesStillShow() {
        // Fresh install with onboarding pending suppresses What's New so two welcome windows never stack.
        #expect(!ReleaseNotes.shouldShow(previousBuild: nil, currentBuild: "2", onboardingPending: true))
        // Existing users upgrading from a pre-seenBuild release still see What's New once.
        #expect(ReleaseNotes.shouldShow(previousBuild: nil, currentBuild: "2", onboardingPending: false))
        for previous in [nil, "2", "10", "11"] as [String?] {
            #expect(!ReleaseNotes.shouldShow(previousBuild: previous, currentBuild: "10", onboardingPending: true))
        }
        #expect(ReleaseNotes.shouldShow(previousBuild: "2", currentBuild: "10", onboardingPending: false))
        #expect(!ReleaseNotes.shouldShow(previousBuild: "10", currentBuild: "10", onboardingPending: false))
        #expect(!ReleaseNotes.shouldShow(previousBuild: "10", currentBuild: "10"))
    }

    @Test func mirrorOnlyKnownReleaseArchives() {
        #expect(UpdateTransport.feed.absoluteString == "https://www.ohmyshot.org/updates/appcast")
        let url = URL(string: "https://github.com/MMFoundation/OhMyShot/releases/download/v0.2.0/OhMyShot-0.2.0.zip")!
        #expect(UpdateTransport.mirroredDownload(url)?.absoluteString == "https://www.ohmyshot.org/updates/download/v0.2.0/OhMyShot-0.2.0.zip")
        for invalid in [url.absoluteString.replacingOccurrences(of: "https:", with: "http:"), url.absoluteString + "?token=123", url.absoluteString.replacingOccurrences(of: "github.com", with: "evil.com"), url.absoluteString.replacingOccurrences(of: "OhMyShot-0.2.0.zip", with: "Other.zip")] {
            #expect(UpdateTransport.mirroredDownload(URL(string: invalid)!) == nil)
        }
    }
}
