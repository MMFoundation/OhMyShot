import Foundation
import OMSCore
import Testing
@testable import OMSUI

struct ReleaseNotesContentTests {
    @Test func releaseDayUsesTheDocumentDateInTheReadersLanguage() throws {
        let release = try #require(ReleaseNotes.history(localized: nil, fallback: "## [1.0] - 2026-12-29\nNotes", through: "1.0").first)
        #expect(release.dateLabel(in: Locale(identifier: "en_US")) == "Dec 29, 2026")
        #expect(release.dateLabel(in: Locale(identifier: "zh_Hans_CN")) == "2026年12月29日")
        #expect(ReleaseNotes.Edition(version: "1.1", markdown: "Notes").dateLabel(in: .current) == nil)
    }

    @Test func onlyStrongOpeningSentencesBecomeTitles() throws {
        let source = """
        ### 截图更顺手，分享更安心

        - **检查上传目标。**「上传」保留原目标。**确认后再上传。**
        - **Keep your place.** Change the source while **paused**.
        - **Save** the recording
          on the same display.
        - A short fix.
        """
        let content = ReleaseNotesContent(markdown: source, allowsLinks: true)
        let headline = try #require(content.headline)
        #expect(String(headline.characters) == "截图更顺手，分享更安心")
        try #require(content.blocks.count == 4)
        guard case .feature(let first) = content.blocks[0].kind,
              case .feature(let second) = content.blocks[1].kind,
              case .bullet(nil) = content.blocks[2].kind,
              case .bullet(nil) = content.blocks[3].kind else {
            Issue.record("Unexpected list layout")
            return
        }
        #expect(String(first.characters) == "检查上传目标")
        #expect(String(content.blocks[0].text.characters) == "「上传」保留原目标。确认后再上传。")
        #expect(content.blocks[0].text.runs.last?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        #expect(String(second.characters) == "Keep your place")
        #expect(content.blocks[1].text.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        #expect(String(content.blocks[2].text.characters) == "Save the recording on the same display.")
    }

    @Test func sectionsCodeAndRulesStayInReadingOrder() throws {
        let source = """
        ### Added

        1. Capture
        2. Share

        ---

        ### Fixed

        ```swift
        let version = "2.0"
        ```
        """
        let content = ReleaseNotesContent(markdown: source, allowsLinks: true)
        #expect(content.headline == nil)
        try #require(content.blocks.count == 6)
        guard case .heading = content.blocks[0].kind,
              case .bullet(1) = content.blocks[1].kind,
              case .bullet(2) = content.blocks[2].kind,
              case .divider = content.blocks[3].kind,
              case .heading = content.blocks[4].kind,
              case .code = content.blocks[5].kind else {
            Issue.record("Unexpected section layout")
            return
        }
        #expect(String(content.blocks[5].text.characters).contains("let version"))
    }

    @Test func onlyBundledNotesCanOpenLinksAndNeitherLoadsImages() throws {
        let source = """
        ### [Capture](https://example.com/header)

        - **Safer saves.** See [details][docs] and ![Artwork](https://example.com/image).

        [docs]: https://example.com/docs
        """
        for allowsLinks in [false, true] {
            let content = ReleaseNotesContent(markdown: source, allowsLinks: allowsLinks)
            let title = try #require(content.headline)
            let body = try #require(content.blocks.first?.text)
            #expect(title.runs.compactMap(\.link).count == (allowsLinks ? 1 : 0))
            #expect(body.runs.compactMap(\.link).count == (allowsLinks ? 1 : 0))
            #expect(body.runs.compactMap(\.imageURL).isEmpty)
            #expect(String(body.characters).contains("See details"))
        }
    }
}
