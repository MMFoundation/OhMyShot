import Foundation

/// Parse the selected release once. Markdown's block intents keep wrapped list items, code
/// and reference links intact without loading HTML, images or other remote content.
struct ReleaseNotesContent {
    struct Block: Identifiable {
        enum Kind {
            case heading, paragraph, bullet(Int?), feature(AttributedString), code, divider
        }
        let id: Int
        let kind: Kind
        let text: AttributedString

        var isHeading: Bool {
            if case .heading = kind { return true }
            return false
        }
    }

    let headline: AttributedString?
    let blocks: [Block]

    init(markdown: String, allowsLinks: Bool) {
        // CommonMark needs a boundary after punctuation at the end of a bold CJK sentence.
        let source = markdown.replacing(/(?m)^([-*+] \*\*[^*\r\n]+[。！？]\*\*)(?=\S)/) { $0.output.1 + " " }
        var document = (try? AttributedString(markdown: source)) ?? AttributedString(markdown)
        document.imageURL = nil
        if !allowsLinks { document.link = nil }
        var result: [Block] = []
        for (intent, range) in document.runs[\.presentationIntent] {
            var text = AttributedString(document[range])
            text.presentationIntent = nil
            let kind: Block.Kind
            switch intent?.components.first?.kind {
            case .header: kind = .heading
            case .thematicBreak: kind = .divider
            case .codeBlock: kind = .code
            default:
                if let components = intent?.components, components.count > 1,
                   case .listItem(let number) = components[1].kind {
                    if components.count > 2, case .orderedList = components[2].kind {
                        kind = .bullet(number)
                    } else if let title = Self.takeTitle(from: &text) {
                        kind = .feature(title)
                    } else {
                        kind = .bullet(nil)
                    }
                } else {
                    kind = .paragraph
                }
            }
            result.append(Block(id: result.count, kind: kind, text: text))
        }
        // A single opening heading describes the release. Keep multi-section headings with their sections.
        if result.first?.isHeading == true, !result.dropFirst().contains(where: \.isHeading) {
            headline = result.removeFirst().text
        } else {
            headline = nil
        }
        blocks = result
    }

    /// Only promote complete introductory sentences. "Use **Save**" and "**Save** now…" stay inline.
    private static func takeTitle(from text: inout AttributedString) -> AttributedString? {
        guard let first = text.runs.first, first.inlinePresentationIntent?.contains(.stronglyEmphasized) == true,
              let last = text[first.range].characters.last, ".。!?！？".contains(last),
              let body = text.characters[first.range.upperBound...].firstIndex(where: { !$0.isWhitespace }) else { return nil }
        var title = AttributedString(text[first.range])
        title.inlinePresentationIntent = nil
        if last == "." || last == "。" { title.characters.removeLast() }
        text = AttributedString(text[body...])
        return title
    }
}
