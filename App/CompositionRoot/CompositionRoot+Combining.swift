import AppKit
import Foundation
import ImageIO
import OMSAnnotate
import OMSCore
import OMSOCR
import OMSUI
import OSLog

/// History's commands on several screenshots at once: Combine into Collage and Export as PDF.
extension CompositionRoot {
    nonisolated static var collageFolder: URL { AppFolders.caches.appending(path: "Collages", directoryHint: .isDirectory) }

    /// Opens the Collage window with the selected screenshots in order.
    func combineIntoCollage(_ entries: [HistoryItem]) {
        let entries = entries.filter { $0.kind == .screenshot }
        guard entries.count >= 2 else { return NSSound.beep() }
        let release = entries.map { retention.acquireDeliveryLease($0.id) }
        let requestID = UUID()
        collageRequestID = requestID
        let snapshot = Self.collageFolder.appending(path: requestID.uuidString, directoryHint: .isDirectory)
        Task { [weak self, history] in
            let input = await Self.collagePictures(entries, from: history, in: snapshot)
            release.forEach { $0() }
            guard let self, collageRequestID == requestID else {
                try? FileManager.default.removeItem(at: snapshot)
                return
            }
            collageRequestID = nil
            guard let (pictures, scale) = input else {
                try? FileManager.default.removeItem(at: snapshot)
                Log.capture.error("Combine into Collage: a screenshot could not be read")
                showSaveFailure(.converting(ImageExporter.ExportError.cannotRead), onCardOf: nil)
                return
            }
            let pictureCount = pictures.count
            self.collageWindow?.close()
            let actions = CollageWindowController.Actions(
                copy: { [weak self] image, scale in
                    guard let self else { return false }
                    return await self.copyCollage(image, scale: scale, pictureCount: pictureCount)
                },
                save: { [weak self] image, scale in
                    guard let self else { return false }
                    let result = await self.files.saveScreenshotAs(.init(image), scale: Double(scale))
                    guard !Task.isCancelled, let url = self.savedOrSaidWhy(result) else { return false }
                    Log.capture.notice("Saved \(pictureCount, privacy: .public) screenshots as collage \(url.lastPathComponent, privacy: .private)")
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                    return true
                },
                edit: { [weak self] image, scale in
                    guard let self else { return }
                    Log.capture.notice("Combined \(pictureCount, privacy: .public) screenshots into a \(image.width, privacy: .public)x\(image.height, privacy: .public) collage")
                    Task { await self.annotate(image: image, scale: scale, pixelsPerPoint: Double(scale), name: nil) }
                }
            )
            let window = CollageWindowController(pictures: pictures, scale: scale, actions: actions)
            window.onClose = MemoryRelief.releasingOnNextTurn { [weak self, weak window] in
                if self?.collageWindow === window { self?.collageWindow = nil }
                try? FileManager.default.removeItem(at: snapshot)
            }
            self.collageWindow = window
            window.show()
        }
    }

    /// Encodes a rendered collage with matching Retina DPI, adds it to History, and copies it to the clipboard.
    private func copyCollage(_ image: CGImage, scale: CGFloat, pictureCount: Int) async -> Bool {
        let date = Date.now
        let fileName = settings.nextFileName(date: date, appName: nil, windowTitle: nil)
        let pixelsPerPoint = Double(scale)
        do {
            let png = try await ImageExporter.encode(image, as: .png, pixelsPerPoint: pixelsPerPoint)
            try Task.checkCancellation()
            let entry = try history.add(
                data: png, name: fileName, fileExtension: ImageExporter.Format.png.fileExtension,
                kind: .screenshot, pixelWidth: image.width, pixelHeight: image.height, appName: nil,
                pixelsPerPoint: pixelsPerPoint, isTemplateNamed: true, date: date
            )
            let release = retention.acquireDeliveryLease(entry.id)
            defer { release() }
            historyWindow?.reload()
            readTextSoon(entry)
            let copied = await files.copy(
                .init(image), png: png, name: (entry.fileName as NSString).deletingPathExtension,
                scale: pixelsPerPoint
            )
            if copied {
                Log.capture.notice("Copied collage of \(pictureCount, privacy: .public) screenshots (\(image.width, privacy: .public)x\(image.height, privacy: .public))")
            }
            return copied
        } catch {
            guard !Task.isCancelled else { return false }
            Log.capture.error("Copying collage failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            showSaveFailure(.converting(error), onCardOf: nil)
            return false
        }
    }

    /// Resolve point sizes and the output scale together, including DPI stored only in an imported file.
    @concurrent
    nonisolated static func collagePictures(
        _ entries: [HistoryItem], from history: HistoryStore, in directory: URL
    ) async -> (pictures: [CollageRenderer.Picture], scale: CGFloat)? {
        do {
            let batch = try HistoryImageBatch(entries, store: history)
            var outputScale: Double = 1
            let pictures = try batch.items.enumerated().map { index, entry in
                try autoreleasepool {
                    let copy = try ExportedFiles.disposableCopy(of: batch.file(at: index), in: directory)
                    guard let source = CGImageSourceCreateWithURL(copy as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                          let pixels = ImageLoader.orientedPixelSize(in: properties),
                          let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                              kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                              kCGImageSourceThumbnailMaxPixelSize: 700, kCGImageSourceShouldCacheImmediately: true
                          ] as CFDictionary) else { throw ImageExporter.ExportError.cannotRead }
                    let scale = entry.pixelsPerPoint ?? ImageLoader.pixelsPerPoint(in: properties) ?? 1
                    guard scale.isFinite, scale > 0 else { throw ImageExporter.ExportError.cannotRead }
                    outputScale = max(outputScale, scale)
                    let size = CGSize(width: Double(pixels.width) / scale, height: Double(pixels.height) / scale)
                    return CollageRenderer.Picture(preview: preview, size: size, fileURL: copy)
                }
            }
            try batch.validate()
            return (pictures, CGFloat(outputScale))
        } catch { return nil }
    }

    /// Asks where to save, then writes `entries` as one PDF, a page each in the order given, each picture written as
    /// every copy that leaves the app is (Settings › Screenshots: 1×, sRGB, the border, the watermark).
    func exportPDF(_ entries: [HistoryItem]) {
        guard pdfExportTask == nil else { return NSSound.beep() }
        guard let first = entries.first else { return NSSound.beep() }
        let defaultOutput = settings.screenshotOutput
        let outputs = entries.map { outputProfile(for: $0)?.output ?? defaultOutput }
        let name = (first.fileName as NSString).deletingPathExtension
        let release = entries.map { retention.acquireDeliveryLease($0.id) }
        let remembered = UserDefaults.standard.string(forKey: Self.pdfPageSizeKey).flatMap(PDFExport.PageSize.init(rawValue:)) ?? .picture
        pdfExportTask = Task { [weak self] in
            defer { release.forEach { $0() } }
            guard let self else { return }
            defer { pdfExportTask = nil }
            let batch: HistoryImageBatch
            do {
                try validatePDFEdits(entries)
                batch = try await Self.pdfBatch(entries, history: history)
                try Task.checkCancellation()
            } catch is CancellationError {
                return
            } catch {
                pdfFailure(error.localizedDescription)
                return
            }
            guard let (url, pageSize, searchable) = await SavePanel.askForPDF(
                name: name, pageSize: remembered, directory: settings.exportDirectory
            ), !Task.isCancelled else { return }
            UserDefaults.standard.set(pageSize.rawValue, forKey: Self.pdfPageSizeKey)
            let progress = PDFExportProgress(total: batch.items.count) { [weak self] in self?.pdfExportTask?.cancel() }
            defer { progress.finish() }
            do {
                try validatePDFEdits(entries)
                try await PDFExport.write(
                    batch: batch, outputs: outputs, to: url, pageSize: pageSize,
                    textReader: searchable ? Self.pdfTextReader(history: history, pipeline: textCapture.pipeline) : nil,
                    verifyEdits: { try await self.validatePDFEdits(entries) },
                    progress: { await progress.update(completed: $0) }
                )
                Log.capture.notice("Exported \(batch.items.count, privacy: .public) screenshot(s) as \(url.lastPathComponent, privacy: .private)")
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch is CancellationError {
                return
            } catch let error as HistoryImageBatch.Failure {
                pdfFailure(error.localizedDescription)
            } catch PDFExport.ExportError.recognitionFailed(let page) {
                pdfFailure(String(localized: "Couldn’t recognize text on page \(page). Try again or turn off Searchable text."))
            } catch PDFExport.ExportError.cannotRead(let source) {
                showSaveFailure(.converting(PDFExport.ExportError.cannotRead(source)), onCardOf: nil)
            } catch {
                Log.capture.error("Export as PDF failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
                showSaveFailure(.saving(error, into: url.deletingLastPathComponent()), onCardOf: nil)
            }
        }
    }

    private func pdfFailure(_ message: String) {
        failureNotice.show(message, near: NSEvent.mouseLocation)
    }

    @concurrent
    nonisolated private static func pdfBatch(_ entries: [HistoryItem], history: HistoryStore) async throws -> HistoryImageBatch {
        try HistoryImageBatch(entries, store: history)
    }

    private func validatePDFEdits(_ entries: [HistoryItem]) throws {
        guard !entries.contains(where: { annotations.hasUnkeptChanges(for: $0.id) }) else {
            throw HistoryImageBatch.Failure.changed
        }
    }

    /// Vision receives only the final pixels drawn on the page. Editable marks supply exclusion geometry,
    /// never a second source of text. A missing or unreadable marks file on an edited image fails closed.
    nonisolated static func pdfTextReader(history: HistoryStore, pipeline: VisionPipeline) -> PDFExport.TextReader {
        { item, image in
            let masks: [CGRect]
            let marks = history.annotationsURL(for: item)
            if FileManager.default.fileExists(atPath: marks.path(percentEncoded: false)) || history.hasOriginal(item) {
                let document = try JSONDecoder().decode(AnnotationDocument.self, from: Data(contentsOf: marks))
                masks = try document.visibleRedactions(
                    imageSize: CGSize(width: item.pixelWidth, height: item.pixelHeight),
                    exportSize: CGSize(width: image.width, height: image.height)
                )
            } else {
                masks = []
            }
            try Task.checkCancellation()
            // Capture Text's on-device pipeline supplies the chosen languages and its cold-start deadline.
            let result = try await pipeline.recognize(image)
            let lines = result.lines.map { line in
                PDFExport.TextLine(
                    line.text, bounds: line.box, topLeft: line.corners?.topLeft, topRight: line.corners?.topRight,
                    bottomLeft: line.corners?.bottomLeft
                )
            }
            return PDFExport.SearchableText(lines: lines, excluding: masks)
        }
    }

    /// The page size Export as PDF last used, to start from next time.
    private static let pdfPageSizeKey = "historyPDFPageSize"
}
