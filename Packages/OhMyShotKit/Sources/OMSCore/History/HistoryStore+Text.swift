import Darwin
import Foundation

/// The text read in each screenshot, kept beside it for searching the history (`HistoryText`, `HistoryTextReader`).
extension HistoryStore {
    /// The text read in the capture, for searching the history (`HistoryText`). Not `.json`, so listing the
    /// history never takes it for a record.
    public func textURL(for item: HistoryItem) -> URL {
        directory.appending(path: "\(item.fileName).text")
    }

    /// The capture's file as it is now, to tell later whether text read from it still belongs to it; nil
    /// when the file is gone.
    public func stamp(of item: HistoryItem) -> HistoryText.Stamp? {
        RegularFileStamp(fileURL(for: item))
    }

    /// The text read in the capture as it is now; nil when none was read, or it was read from a picture
    /// since replaced (marked up, or put back as taken).
    public func text(of item: HistoryItem) -> String? {
        keptText(of: item)?.text
    }

    /// The text kept beside the capture, if it was read from the picture as it is now.
    private func keptText(of item: HistoryItem) -> HistoryText? {
        let url = textURL(for: item)
        guard let data = try? Data(contentsOf: url),
              let kept = try? JSONDecoder().decode(HistoryText.self, from: data),
              let current = stamp(of: item)
        else { return nil }
        if kept.version == HistoryText.version { return kept.stamp == current ? kept : nil }

        // Older text has no file identity. Reuse it only if the picture still matches its original
        // stamp and hasn't been touched since the text was written, even if an editor restored mtime.
        var text = stat()
        guard kept.version == 1, kept.stamp.size == current.size, let revision = current.revision,
              lstat(url.path(percentEncoded: false), &text) == 0, (text.st_mode & S_IFMT) == S_IFREG,
              (revision.changedSeconds, revision.changedNanos) <= (text.st_mtimespec.tv_sec, text.st_mtimespec.tv_nsec)
        else { return nil }
        if kept.stamp.modified != current.modified {
            // Version 1 used Foundation's date conversion, which can round a fraction of a second differently.
            let values = try? fileURL(for: item).resourceValues(forKeys: [.contentModificationDateKey])
            guard kept.stamp.modified == values?.contentModificationDate?.timeIntervalSinceReferenceDate else { return nil }
        }
        return kept
    }

    /// Keeps `text`, read from the capture's file when it was `stamp`, with `reading` the model pack read beside Vision
    /// (nil: none); if the file has changed since, the text is kept but counts as not read.
    public func setText(_ text: String, of item: HistoryItem, readFrom stamp: HistoryText.Stamp, reading: String? = nil) throws {
        beginWrite()
        defer { endWrite() }
        let item = try currentItem(matching: item)
        guard isCompanion(textURL(for: item)) else { throw CocoaError(.fileWriteFileExists) }
        let kept = HistoryText(version: HistoryText.version, stamp: stamp, text: text, reading: reading)
        try JSONEncoder().encode(kept).write(to: textURL(for: item), options: .atomic)
    }

    /// The screenshots among `items` whose text has not been read from their picture as it is now, and, with `reading`
    /// a model pack the reader has (`TextReaderPack.reading`), those read without it whose text holds Chinese or
    /// Japanese: the pack reads those better. Recordings have no text to read.
    public func needingText(_ items: [HistoryItem], reading: String? = nil) -> [HistoryItem] {
        items.filter { item in
            guard item.kind == .screenshot else { return false }
            guard let kept = keptText(of: item) else { return true }
            guard let reading, kept.reading != reading else { return false }
            return HistoryText.mayReadBetter(kept.text)
        }
    }
}
