import AppKit
import Foundation
import OMSCore
import SwiftUI

/// The shorter, read-only form of the same document for the signed update offer.
public struct ReleaseNotesPreview: View {
    private let content: ReleaseNotesContent

    public init(markdown: String) {
        content = ReleaseNotesContent(markdown: markdown, allowsLinks: false)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let headline = content.headline {
                Text(headline).font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
            }
            ReleaseChanges(blocks: content.blocks, compact: true)
                // The scroll view limits the height. Keep every wrapped line when AppKit
                // applies the measured frame to the hosting view.
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 16)
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { _ in .discarded })
        .background(.primary.opacity(0.045))
    }
}

extension ReleaseNotes.Edition {
    /// The changelog records a calendar day. Format it before handing it to Text,
    /// which would otherwise apply the Mac's time zone to midnight UTC.
    func dateLabel(in locale: Locale) -> String? {
        date?.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: .gmt))
    }
}

struct ReleaseNotesDocument: View {
    @Environment(\.locale) private var locale
    let edition: ReleaseNotes.Edition
    let content: ReleaseNotesContent
    let artwork: NSImage?

    init(edition: ReleaseNotes.Edition, artwork: NSImage?) {
        self.edition = edition
        content = ReleaseNotesContent(markdown: edition.markdown, allowsLinks: true)
        self.artwork = artwork
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ReleaseVersionRow(version: edition.version, artwork: artwork, headline: content.headline,
                              dateLabel: edition.dateLabel(in: locale))
            if !content.blocks.isEmpty {
                Divider()
                ReleaseChanges(blocks: content.blocks, compact: false)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: 680, alignment: .leading)
        .padding(.horizontal, 34).padding(.top, 16).padding(.bottom, 30)
        .frame(maxWidth: .infinity)
    }
}

struct ReleaseVersionRow: View {
    let version: String
    let artwork: NSImage?
    var headline: AttributedString?
    var dateLabel: String?

    var body: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Group {
                    if let headline { Text(headline) }
                    else { Text("What’s New", bundle: .module) }
                }
                .font(.system(size: 26, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    Image("Wordmark", bundle: .module)
                        .resizable().scaledToFit().frame(height: 14)
                        .accessibilityLabel(Text(verbatim: "OhMyShot"))
                    Text(verbatim: version).fontWeight(.medium)
                        .accessibilityLabel(Text("Version \(version)", bundle: .module))
                    if let dateLabel {
                        Text(verbatim: "·").accessibilityHidden(true)
                        Text(verbatim: dateLabel)
                    }
                }
                .font(.system(size: 13))
                .foregroundStyle(.primary.opacity(0.68))
                .accessibilityElement(children: .combine)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ReleaseArtwork(artwork: artwork)
                .accessibilityHidden(true)
        }
    }
}

private struct ReleaseChanges: View {
    let blocks: [ReleaseNotesContent.Block]
    let compact: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 12) {
            ForEach(blocks) { block in
                switch block.kind {
                case .feature(let title):
                    VStack(alignment: .leading, spacing: compact ? 3 : 4) {
                        Text(title)
                            .font(.system(size: compact ? 13 : 15, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text(block.text)
                            .foregroundStyle(.primary.opacity(contrast == .increased ? 1 : 0.78))
                    }
                    .padding(.top, block.id == blocks.first?.id ? 0 : (compact ? 4 : 8))
                case .heading:
                    Text(block.text)
                        .font(.system(size: compact ? 16 : 18, weight: .bold))
                        .padding(.top, block.id == blocks.first?.id ? 0 : 14)
                        .accessibilityAddTraits(.isHeader)
                case .paragraph:
                    Text(block.text)
                case .bullet(let number):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: number.map { "\($0)." } ?? "•").foregroundStyle(.secondary)
                        Text(block.text)
                    }
                case .code:
                    Text(block.text)
                        .font(.system(size: 12, design: .monospaced))
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                case .divider:
                    Divider()
                }
            }
        }
        .font(.system(size: compact ? 13 : 14))
        .lineSpacing(compact ? 2 : 3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
