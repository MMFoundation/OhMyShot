import AppKit
import Foundation
import OMSCore

extension OCRPasteboard {
    func writeOCRText(_ text: String) -> Bool {
        let item = NSPasteboardItem()
        return item.setString(text, forType: .string) && writeOCRItem(item)
    }
}

/// What a Copy Text came to.
public enum TextCopy: Equatable, Sendable {
    /// The text is on the clipboard: this many characters, spaces and line breaks included.
    case copied(characters: Int)
    /// The picture holds no text to copy.
    case noText
    /// The text was read, but the clipboard did not accept it.
    case writeFailed
    /// Something else was copied while the picture was read, which a reading that ends later never replaces; nothing
    /// is said.
    case superseded

    /// What a card's notice, or the Copied reading by the pointer, says; nil when nothing is said.
    var message: String? {
        switch self {
        case .copied(let characters): String(localized: "Copied \(characters) characters", bundle: .module)
        case .noText: String(localized: "No text found", bundle: .module)
        case .writeFailed: String(localized: "Couldn’t copy", bundle: .module)
        case .superseded: nil
        }
    }
}

/// Copy Text, from a Quick Access card or Capture History: reads a picture's text and puts it on the clipboard. A
/// reading that ends after a newer one began, or after anything else was copied, copies nothing, so a slow reading
/// never replaces what was copied since.
public final class TextCopier {
    private let pasteboard: NSPasteboard
    private let read: (URL) async -> String?
    private var latest: UUID?
    private var combined: Task<CombinedText.Outcome, Never>?
    private weak var sheet: CombinedTextSheet?

    /// - Parameters:
    ///   - pasteboard: the clipboard; tests write to one of their own.
    ///   - read: a picture file's text as Capture Text puts it together, or nil when it has none.
    public init(pasteboard: NSPasteboard = .general, read: @escaping (URL) async -> String?) {
        self.pasteboard = pasteboard
        self.read = read
    }

    public func copyText(ofPictureAt url: URL) async -> TextCopy {
        cancelCombinedText()
        let reading = UUID()
        latest = reading
        let changeCount = pasteboard.changeCount
        let text = await read(url)
        guard latest == reading, pasteboard.changeCount == changeCount, !Task.isCancelled else { return .superseded }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .noText }
        return Self.publish(text, to: pasteboard)
    }

    static func publish(_ text: String, to pasteboard: any OCRPasteboard) -> TextCopy {
        pasteboard.writeOCRText(text) ? .copied(characters: text.count) : .writeFailed
    }

    /// Start synchronously so an earlier reader and the new batch agree which copy was requested last.
    public func copyCombinedText(
        _ items: [HistoryItem], in store: HistoryStore, window: NSWindow?, canRead: @escaping (HistoryItem) -> Bool,
        read: @escaping (URL) async throws -> String?, completion: @escaping (String?) -> Void
    ) {
        let sheet = CombinedTextSheet(count: items.count)
        startCombinedText(items, in: store, canRead: canRead, read: read, progress: sheet.update, review: sheet.review) { outcome in
            sheet.dismiss()
            completion(outcome.message)
        }
        self.sheet = sheet
        sheet.show(on: window) { [weak self, weak sheet] in
            if self?.sheet === sheet { self?.cancelCombinedText() }
        }
    }

    public func cancelCombinedText() {
        combined?.cancel()
        combined = nil
        sheet?.dismiss()
        sheet = nil
    }

    @discardableResult
    func startCombinedText(
        _ items: [HistoryItem], in store: HistoryStore, canRead: @escaping (HistoryItem) -> Bool = { _ in true },
        read: @escaping (URL) async throws -> String?, progress: @escaping (Int, Int) -> Void = { _, _ in },
        review: @escaping (CombinedText.Issues) async -> CombinedText.Decision,
        completion: @escaping (CombinedText.Outcome) -> Void = { _ in }
    ) -> Task<CombinedText.Outcome, Never> {
        cancelCombinedText()
        let reading = UUID(), changeCount = pasteboard.changeCount
        latest = reading
        let task = Task { [self] in
            let outcome = await CombinedText.run(
                items, in: store, canRead: canRead, read: read, progress: progress, review: review,
                pasteboard: pasteboard, changeCount: changeCount, isLatest: { self.latest == reading }
            )
            if latest == reading { combined = nil }
            completion(outcome)
            return outcome
        }
        combined = task
        return task
    }
}
