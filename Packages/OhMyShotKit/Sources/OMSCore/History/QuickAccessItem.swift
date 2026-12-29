import CoreGraphics
import CryptoKit
import Foundation

/// A capture shown as a Quick Access card: its file in the history, a thumbnail, whether the user has
/// saved a copy yet, and which copy is the card's own.
public struct QuickAccessItem: Identifiable, Sendable {
    /// The history item's identifier, so a restored card is the same capture.
    public let id: UUID
    /// Revision the person actually saw when starting a save, close or removal.
    public let contentRevision: UUID
    public let kind: HistoryItem.Kind
    /// The capture's file in the history folder.
    public let fileURL: URL
    public let thumbnail: CGImage
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let displayID: CGDirectDisplayID
    public let createdAt: Date
    /// A recording's length.
    public let duration: TimeInterval?
    /// When a recording target file size was configured, compares the finished file against that target.
    public var recordingSizeReport: RecordingSizeReport?
    /// Where the user saved a copy last, from the card, the editor, or Capture History, once they have: the card shows it
    /// saved, its Save shows this copy in Finder, and neither Save All nor closing by itself saves another.
    public var savedURL: URL? {
        get { savedFile?.url }
        set { savedFile = newValue.map(SavedFile.init) }
    }
    /// The copy the card saved itself, or the one saved as the capture was taken (Settings' Save after capture), which its
    /// Move to Trash takes with the capture. A copy saved from the editor or Capture History is never the card's own.
    public var ownSavedURL: URL? {
        get { validatedOwnSavedURL }
        set { ownedFile = newValue.map(SavedFile.init) }
    }

    public var validatedSavedURL: URL? { savedFile?.validatedURL }
    public var validatedOwnSavedURL: URL? { ownedFile?.validatedURL }
    package var savedFile: SavedFile?
    package var ownedFile: SavedFile?

    package struct SavedFile: Sendable {
        package let url: URL
        private let stamp: RegularFileStamp?
        private let digest: SHA256.Digest?

        package init(_ url: URL) {
            self.url = url
            stamp = RegularFileStamp(url)
            digest = Self.digest(of: url, stamp)
        }

        package var validatedURL: URL? {
            guard let stamp, let now = RegularFileStamp(url) else { return nil }
            if now == stamp { return url }
            // Only the inode's date changed: Finder tagging the file, unless what is in it changed too.
            guard now.isSameFile(as: stamp), Self.digest(of: url, now) == digest else { return nil }
            return url
        }

        /// What is in the file; nil for a long recording, which its size and date stand for.
        private static func digest(of url: URL, _ stamp: RegularFileStamp?) -> SHA256.Digest? {
            guard let stamp, stamp.size <= 64 << 20, let data = try? Data(contentsOf: url) else { return nil }
            return SHA256.hash(data: data)
        }
    }

    /// The longest side of a card's thumbnail, in pixels.
    public static let thumbnailPixels = 560

    public init(
        id: UUID,
        contentRevision: UUID? = nil,
        kind: HistoryItem.Kind = .screenshot,
        fileURL: URL,
        thumbnail: CGImage,
        pixelWidth: Int,
        pixelHeight: Int,
        displayID: CGDirectDisplayID,
        createdAt: Date = .now,
        duration: TimeInterval? = nil,
        savedURL: URL? = nil,
        recordingSizeReport: RecordingSizeReport? = nil
    ) {
        self.id = id
        self.contentRevision = contentRevision ?? id
        self.kind = kind
        self.fileURL = fileURL
        self.thumbnail = thumbnail
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.displayID = displayID
        self.createdAt = createdAt
        self.duration = duration
        self.recordingSizeReport = recordingSizeReport
        self.savedFile = savedURL.map(SavedFile.init)
    }

    /// The card of a capture kept in the history, as its record has it: its file there, its thumbnail, and the display
    /// it shows on.
    public init(
        _ entry: HistoryItem, fileURL: URL, thumbnail: CGImage, displayID: CGDirectDisplayID, savedURL: URL? = nil,
        recordingSizeReport: RecordingSizeReport? = nil
    ) {
        self.init(
            id: entry.id, contentRevision: entry.effectiveContentRevision, kind: entry.kind, fileURL: fileURL, thumbnail: thumbnail, pixelWidth: entry.pixelWidth, pixelHeight: entry.pixelHeight,
            displayID: displayID, createdAt: entry.createdAt, duration: entry.duration, savedURL: savedURL,
            recordingSizeReport: recordingSizeReport
        )
    }
}
