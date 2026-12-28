import AppKit
import Foundation
import OMSAnnotate
import OMSCapture
import OMSCore
import OMSDesign
import OMSUI
import OSLog

private final class CaptureDeliveryProgress {
    // The picture still to be put on the clipboard, with the file beside it, once the file is there.
    var waiting: (picture: ScreenshotFiles.Picture, png: Data, scale: Double)?
    var copiedAt: Int?
    let clipboardVersion: Int
    var renderedPNG: Data?
    var uploadAuthorization: @MainActor () -> Bool = { false }
    var wantsUploadLink = false
    var workingFile: RegularFileStamp?

    init(clipboardVersion: Int) { self.clipboardVersion = clipboardVersion }

    // A failed commit can be retried in the editor with the same source and editable marks.
    var png: Data?
    var document: Data?
    var added: HistoryItem?
    var releaseDelivery: (() -> Void)?
}

private typealias CaptureHistoryAdd = (Data, CGImage, Double, HistoryStore.EditablePicture?, ((UUID) -> Void)?) throws -> HistoryItem
typealias RecoveredPictureWrite = (AnnotationDocument, Data, CGImage) throws -> HistoryItem

extension CaptureCoordinator {
    /// A timer, region picker or scroll may stay open for minutes. Bind its
    /// output and upload policy now, but take clipboard ownership only at capture.
    func bindingCapturePreferences(_ request: CaptureFollowUp) -> CaptureFollowUp {
        guard request.intent == nil else { return request }
        var bound = request
        let explicit = !request.copiesAndCloses && (request.action == .upload || request.options?.explicitlyUploads == true)
        let automatic = request.origin != .practice && !request.copiesAndCloses
            && (request.options?.uploads ?? settings.uploadAfterCapture)
        let authorization: @MainActor () -> Bool
        if explicit || automatic { authorization = authorizeUpload(!explicit) }
        else { authorization = { false } }
        bound.intent = .init(profile: files.defaultProfile, uploadsAutomatically: automatic,
                             wantsLink: settings.copyLinkAfterUpload, authorize: authorization)
        return bound
    }

    func acceptingScreenshot(_ request: CaptureFollowUp) -> CaptureFollowUp {
        var bound = bindingCapturePreferences(request)
        if bound.intent != nil, bound.intent?.clipboardVersion == nil {
            bound.intent?.clipboardVersion = files.pasteboard.changeCount
        }
        return bound
    }

    /// Whether a delivered capture goes to the clipboard: as the settings say, always (copying is what
    /// finishing in-place annotation means), or never (it carries on in the editor).
    enum Copy {
        case asSet
        case always
        case never
    }

    /// Keeps a scrolling capture's picture as a screenshot is kept: History, the clipboard as the settings say,
    /// a card, the shutter. `area` is where the capture began (global points), `pixelsPerPoint` its display's.
    @discardableResult
    func deliverScrollingCapture(
        _ image: CGImage, area: CGRect, pixelsPerPoint: CGFloat, displayID: CGDirectDisplayID, appName: String?,
        copiesToClipboard: Bool = true, followUp: CaptureFollowUp
    ) async -> HistoryItem? {
        let size = CGSize(width: CGFloat(image.width) / pixelsPerPoint, height: CGFloat(image.height) / pixelsPerPoint)
        let frame = CapturedFrame(
            image: image, hdrImage: nil, displayID: displayID,
            frame: CGRect(x: area.minX, y: area.maxY - size.height, width: size.width, height: size.height)
        )
        // Kept as captured: the background chosen for every screenshot pads by the picture's size and grows it to its
        // shape, which for a picture tens of thousands of pixels long is gigabytes; the editor still adds one.
        return await deliver(frame, appName: appName, copiesToClipboard: copiesToClipboard, background: .none, followUp: followUp)
    }

    /// Keeps the display Measure measured on, as its frozen frame shows it, with the measurement drawn on it as marks the
    /// editor can change: History, the clipboard and a card as the settings say, the shutter, as any capture is kept.
    func deliverMeasured(
        _ frame: CapturedFrame, marks: AnnotationDocument, appName: String?, windowTitle: String?, copiesToClipboard: Bool,
        followUp: CaptureFollowUp
    ) async {
        await deliver(
            frame, appName: appName, windowTitle: windowTitle, copiesToClipboard: copiesToClipboard,
            marks: marks, followUp: followUp
        )
    }

    #if DEBUG
    /// Delivers a drawn picture as if it were a capture (history and a card), never touching the
    /// clipboard: for scripted checks that must not read the screen.
    @discardableResult
    func deliverDemo(
        _ image: CGImage, displayID: CGDirectDisplayID, area: CGRect? = nil, followUp: CaptureFollowUp = .none
    ) async -> HistoryItem? {
        let frame = CapturedFrame(image: image, hdrImage: nil, displayID: displayID, frame: CGRect(x: 0, y: 0, width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2))
        return await deliver(frame, appName: "Demo", copiesToClipboard: false, area: area, followUp: followUp)
    }
    #endif

    private func pinDelivered(frame: CapturedFrame, entry: HistoryItem, marks: AnnotationDocument?, document: Data?, shownPNG: Data) async -> Bool {
        guard let onPin else { return false }
        // The background is the capture's alone: the pin lies over the area without it, and keeps the capture as the
        // history keeps it, on that background, to hand over in place of the capture's file.
        let decorated = document.flatMap { try? JSONDecoder().decode(AnnotationDocument.self, from: $0) }?.backdrop != nil
        let onBackground = decorated ? shownPNG : nil
        // Marks drawn in place are on the pin too, or a redaction made there would show the original.
        if let marks, !marks.items.isEmpty {
            if let pinned = await CaptureRendition.pinned(marks, on: frame.image) {
                onPin(CapturedFrame(image: pinned, hdrImage: nil, displayID: frame.displayID, frame: frame.frame), entry, onBackground)
            } else {
                return false
            }
        } else {
            onPin(frame, entry, onBackground)
        }
        return true
    }

    /// Keeps a capture in the history, copies it, saves it, and gives it a Quick Access card, as the
    /// settings say. `marks` are drawn on it first (in-place annotation); the background chosen for
    /// every screenshot is set under them. Returns its record.
    /// `followUp`'s action comes on top of the settings: copy copies whatever they say, save saves; annotate and
    /// pin keep the capture as the editor and Capture Area and Pin do, off the clipboard, unsaved, and without a card;
    /// upload skips copying the image when Settings copy the uploaded link instead. A capture
    /// for the editor that can't be kept opens there all the same, outside History until History takes it, so what was
    /// drawn on it is not lost.
    /// `pixelsPerPoint` is the capture's scale where its frame does not give it (a window's, larger by its shadow).
    /// `area` is the area of the screen a capture of an area took, which its record keeps for Restore (`HistoryItem.area`).
    @discardableResult
    func deliver(
        _ frame: CapturedFrame, appName: String?, windowTitle: String? = nil, copiesToClipboard: Bool = true,
        marks: AnnotationDocument? = nil, copy: Copy = .asSet, savesCopy: Bool = false, showsCard: Bool = true, playsSound: Bool = true,
        background: CaptureBackground = .automatic, pixelsPerPoint: CGFloat? = nil, area: CGRect? = nil, followUp: CaptureFollowUp = .none
    ) async -> HistoryItem? {
        guard !Task.isCancelled else { followUp.finish(nil); return nil }
        let endDelivery = followUp.isManualScreenshot ? beginManualDelivery() : nil
        defer { endDelivery?() }
        #if DEBUG
        // Turning off link copying must not put a scripted upload's screenshot on the real clipboard.
        let scriptedUpload = followUp.debugUpload != nil && (followUp.action == .upload || settings.uploadAfterCapture)
        let copiesToClipboard = copiesToClipboard && !scriptedUpload
        #endif
        let plan = CaptureDeliveryPlan.resolve(
            .init(followUp: followUp, copiesToClipboard: copiesToClipboard, copy: copy, savesCopy: savesCopy, showsCard: showsCard),
            settings: settings,
            defaultProfile: followUp.intent?.profile ?? files.defaultProfile
        )
        let effectiveBackground = resolvedBackground(background, options: followUp.options)
        if settings.playSounds, playsSound { shutter?.play() }
        let probe = LatencyProbe("capture.deliver")
        let clipboardVersion = followUp.intent?.clipboardVersion ?? (plan.copies || plan.uploads ? files.pasteboard.changeCount : -1)
        let progress = CaptureDeliveryProgress(clipboardVersion: clipboardVersion)
        let scale = pixelsPerPoint ?? (frame.frame.width > 0 ? CGFloat(frame.image.width) / frame.frame.width : 1)
        // Do not allocate a filename, stage a file, or enter failure recovery that can retain a
        // picture. This path has no history item, including on clipboard or rendering failure.
        if followUp.skipsHistory {
            defer {
                probe.discard()
                followUp.finish(nil)
            }
            guard plan.copies else { return nil }
            do {
                let rendered = try await composed(frame.image, scale: scale, marks: marks, background: effectiveBackground)
                let image = rendered?.image ?? frame.image
                try Task.checkCancellation()
                let copied = await files.copy(
                    .init(image), png: nil, name: "OhMyShot", scale: Double(scale), withFile: false,
                    profile: plan.profile, ifUnchangedSince: progress.clipboardVersion, announcesFailure: false
                )
                guard !Task.isCancelled else { return nil }
                onCopyWithoutHistory?(copied)
                if copied { probe.end() }
            } catch {
                if !Task.isCancelled { reportCaptureFailure() }
            }
            return nil
        }
        if plan.uploads {
            let automatic = followUp.action != .upload && followUp.options?.explicitlyUploads != true
            progress.uploadAuthorization = followUp.intent?.authorize ?? authorizeUpload(automatic)
            progress.wantsUploadLink = followUp.intent?.wantsLink ?? settings.copyLinkAfterUpload
        }
        // One moment for the name and the record, which a copy saved later is named from again.
        let takenAt = followUp.preparedSave?.date ?? Date.now
        let name = followUp.preparedSave?.suggestedName ?? settings.nextFileName(date: takenAt, appName: appName, windowTitle: windowTitle)
        let rememberedArea = Self.rememberedArea(area, of: frame, in: displays.layout)
        // Publish only the visible pixels. Keep the original and editable document beside them.
        let add: CaptureHistoryAdd = { [history, onDeliveryProfile] png, image, imageScale, editable, hold in
            let entry = try history.add(
                data: png, name: name, fileExtension: ImageExporter.Format.png.fileExtension, kind: .screenshot,
                pixelWidth: image.width, pixelHeight: image.height, appName: appName, pixelsPerPoint: imageScale,
                windowTitle: windowTitle, isTemplateNamed: true, area: rememberedArea, date: takenAt, editable: editable
            )
            hold?(entry.id)
            guard plan.hasCustomProfile else { return entry }
            onDeliveryProfile?(entry.id, plan.profile)
            return entry.withOutputProfile(plan.profile.output, clipboardFormat: plan.profile.clipboardFormat)
        }
        defer { progress.releaseDelivery?() }
        do {
            defer { probe.discard() }
            let encoded = try await ImageExporter.encode(frame.image, as: .png, pixelsPerPoint: Double(scale))
            try Task.checkCancellation()
            progress.png = encoded
            let shown = try await renderForDelivery(frame, png: encoded, scale: scale, marks: marks, background: effectiveBackground, progress: progress)
            try Task.checkCancellation()
            // The extended-range copy goes only with the picture as it was captured: marks or a background change it.
            let picture = ScreenshotFiles.Picture(shown.image, hdr: progress.document == nil ? frame.hdrImage : nil)
            progress.renderedPNG = shown.png
            await copyBeforeKeeping(picture, png: shown.png, scale: scale, name: name, plan: plan, progress: progress)
            try Task.checkCancellation()
            let editable = progress.document.map { HistoryStore.EditablePicture(original: encoded, annotations: $0) }
            let entry = try add(shown.png, shown.image, Double(scale), editable) { [self] in
                progress.releaseDelivery = acquireDeliveryLease?($0)
            }
            progress.added = entry
            if plan.uploads { progress.workingFile = RegularFileStamp(history.fileURL(for: entry)) }
            // Before a card, or its absence, can let it go.
            followUp.kept?(entry)
            try Task.checkCancellation()
            await copyAfterKeeping(entry, plan: plan, progress: progress)
            let thumbnail = plan.carded ? await HistoryStore.cardThumbnail(of: shown.image, maxPixels: QuickAccessItem.thumbnailPixels) : nil
            var item = QuickAccessItem(
                entry, fileURL: history.fileURL(for: entry),
                thumbnail: thumbnail ?? shown.image,
                displayID: frame.displayID
            )
            try Task.checkCancellation()
            let saveFailure = await saveDeliveryIfNeeded(&item, entry: entry, picture: picture, scale: scale, plan: plan, followUp: followUp)
            try Task.checkCancellation()
            probe.end()
            await finishDelivery(frame, entry: entry, marks: marks, shownPNG: shown.png, scale: scale, plan: plan, followUp: followUp,
                                 item: item, saveFailure: saveFailure, progress: progress)
            return entry
        } catch {
            await recoverDelivery(error, frame: frame, marks: marks, scale: scale, name: name, plan: plan, followUp: followUp,
                                  progress: progress, add: add)
            return nil
        }
    }

    /// An area taken, kept with the display under its middle (the frame's when it is between displays), so it is
    /// recalled only while that display is where it was.
    static func rememberedArea(_ area: CGRect?, of frame: CapturedFrame, in layout: DisplayLayout) -> RememberedArea? {
        guard let area, area.width >= 1, area.height >= 1 else { return nil }
        guard let display = layout.display(at: CGPoint(x: area.midX, y: area.midY)) ?? layout.display(id: frame.displayID) else { return nil }
        return RememberedArea(area: area, on: display)
    }

    private func renderForDelivery(
        _ frame: CapturedFrame, png: Data, scale: CGFloat, marks: AnnotationDocument?, background: CaptureBackground, progress: CaptureDeliveryProgress
    ) async throws -> (image: CGImage, png: Data) {
        // Marks drawn in place, and the background chosen for every screenshot, are drawn in first. The
        // capture's file then shows them while the capture and the document stay beside it, as edits
        // do, so the editor can change or remove them.
        guard let composed = try await composed(frame.image, scale: scale, marks: marks, background: background) else { return (frame.image, png) }
        let renderedPNG = try await ImageExporter.encode(composed.image, as: .png, pixelsPerPoint: Double(scale))
        progress.document = composed.document
        return (composed.image, renderedPNG)
    }

    private func copyBeforeKeeping(
        _ picture: ScreenshotFiles.Picture, png: Data, scale: CGFloat, name: String, plan: CaptureDeliveryPlan, progress: CaptureDeliveryProgress
    ) async {
        // On the clipboard before anything is written, so the picture is not lost if keeping it fails; with the
        // file beside it, once the file is there.
        guard plan.copies else { return }
        if plan.profile.clipboardFormat == .fileAndPicture {
            progress.waiting = (picture, png, Double(scale))
        } else {
            await files.copy(picture, png: png, name: name, scale: Double(scale), profile: plan.profile,
                             ifUnchangedSince: progress.clipboardVersion, announcesFailure: false,
                             onWrite: { progress.copiedAt = $0 })
        }
    }

    private func copyAfterKeeping(_ entry: HistoryItem, plan: CaptureDeliveryPlan, progress: CaptureDeliveryProgress) async {
        guard let pending = progress.waiting else { return }
        progress.waiting = nil
        await files.copy(
            pending.picture, png: pending.png, name: (entry.fileName as NSString).deletingPathExtension,
            scale: pending.scale, profile: plan.profile, ifUnchangedSince: progress.clipboardVersion,
            announcesFailure: false, onWrite: { progress.copiedAt = $0 }
        )
    }

    private func saveDeliveryIfNeeded(
        _ item: inout QuickAccessItem, entry: HistoryItem, picture: ScreenshotFiles.Picture, scale: CGFloat,
        plan: CaptureDeliveryPlan, followUp: CaptureFollowUp
    ) async -> ExportFailure? {
        guard plan.saves else { return nil }
        // Asking for the name is for someone at the keyboard: All-In-One's Save is asked, a save the URL API or a
        // shortcut asked for is not.
        let saved = await files.saveScreenshot(
            fileAt: item.fileURL, entry: entry, scale: Double(scale), picture: picture,
            asks: followUp.asksForName, output: plan.profile.output, prepared: followUp.preparedSave
        )
        item.savedURL = saved.url
        item.ownSavedURL = saved.url
        let confirmed = item.validatedSavedURL != nil
        followUp.savedCopy?(confirmed)
        if let url = saved.url, !confirmed {
            return .saving(CocoaError(.fileNoSuchFile), into: url.deletingLastPathComponent())
        }
        return saved.failure
    }

    private func finishDelivery(
        _ frame: CapturedFrame, entry: HistoryItem, marks: AnnotationDocument?, shownPNG: Data, scale: CGFloat, plan: CaptureDeliveryPlan,
        followUp: CaptureFollowUp, item: QuickAccessItem, saveFailure: ExportFailure?, progress: CaptureDeliveryProgress
    ) async {
        // A card can be dragged out from now on: the converted copy it hands over is made meanwhile.
        if plan.carded { files.prepareHandOver(item.fileURL, scale: Double(scale), output: plan.profile.output) }
        Log.capture.notice("Captured \(frame.image.width, privacy: .public)x\(frame.image.height, privacy: .public) into history as \(entry.fileName, privacy: .private)\(marks.map { " with \($0.items.count) mark(s)" } ?? "", privacy: .public)")
        // Opening an editor can fail asynchronously. Resolve local handoffs
        // before deciding whether delivery left a usable copy.
        let opened = plan.opensEditor ? await openInEditor?(entry, scale) == true : false
        let pinned = plan.pins ? await pinDelivered(frame: frame, entry: entry, marks: marks, document: progress.document, shownPNG: shownPNG) : false
        let authorized = plan.uploads && progress.uploadAuthorization() && progress.workingFile != nil
            && RegularFileStamp(item.fileURL) == progress.workingFile
        if authorized {
            let request = UploadRequest(
                output: plan.profile.output,
                clipboardVersion: progress.wantsUploadLink ? progress.copiedAt ?? progress.clipboardVersion : -1,
                whileAuthorized: progress.uploadAuthorization
            )
            files.willUploadCapture?(entry.id, plan.carded)
            #if DEBUG
            DebugUploadChecks.$current.withValue(followUp.debugUpload) { uploadKept?(entry, request) }
            #else
            uploadKept?(entry, request)
            #endif
        }
        presentDeliveryCard(item, plan: plan, followUp: followUp, copiedAt: progress.copiedAt)
        let copyFailed = plan.copies && progress.copiedAt == nil
        let local = pinned || opened || (files.hasLocalResult?(entry.id)
            ?? (plan.carded && (followUp.deliverCard != nil || onCaptured != nil)))
        let uploading = authorized && (files.uploadStarted?(entry.id) ?? (uploadKept != nil))
        let missingTarget = (plan.pins && !pinned) || (plan.opensEditor && !opened) || (plan.carded && !local)
        // Once Copy succeeded, a later user pasteboard change is not a failed delivery.
        let onlyCopy = settings.historyRetention == .never && !local && item.validatedSavedURL == nil
            && progress.copiedAt == nil
        let problem: ScreenshotRecovery.Problem? = if let saveFailure { .saveFailed(saveFailure.summary) }
            else if copyFailed { copyProblem(progress) }
            else if missingTarget { .targetFailed }
            else if plan.uploads && !uploading { .uploadFailed }
            else if onlyCopy && plan.saves && item.savedURL == nil && !uploading { .saveCancelled }
            else { nil }
        if followUp.isManualScreenshot, onlyCopy, let problem, !Task.isCancelled {
            await files.recovery.offer(png: shownPNG, scale: Double(scale), profile: plan.profile, problem: problem)
        } else {
            if followUp.isManualScreenshot && onlyCopy && uploading {
                await files.watchSoleUpload(entry, png: shownPNG, profile: plan.profile)
            }
            if followUp.isManualScreenshot, plan.carded, progress.copiedAt == nil,
               copyFailed || plan.saves || plan.uploads, settings.historyRetention == .never, item.validatedSavedURL == nil {
                files.holdUnsavedCard?(entry.id, copyFailed)
            }
            if let saveFailure { saveFailed?(saveFailure, entry.id) }
            else if let problem { notice.show(problem.message, near: NSEvent.mouseLocation, duration: .seconds(3)) }
        }
        if followUp.isManualScreenshot, (followUp.action == .save || followUp.preparedSave != nil), let url = item.validatedSavedURL {
            files.recovery.showSaved(url)
        }
        onKept?(entry)
        followUp.finish(entry)
    }

    private func copyProblem(_ progress: CaptureDeliveryProgress) -> ScreenshotRecovery.Problem {
        progress.clipboardVersion == files.pasteboard.changeCount ? .copyFailed : .clipboardChanged
    }

    private func presentDeliveryCard(_ item: QuickAccessItem, plan: CaptureDeliveryPlan, followUp: CaptureFollowUp, copiedAt: Int?) {
        guard plan.carded else { return }
        if let deliverCard = followUp.deliverCard {
            deliverCard(item, copiedAt == files.pasteboard.changeCount)
        } else {
            onCaptured?(item, true)
        }
    }

    private func recoverDelivery(
        _ error: any Error, frame: CapturedFrame, marks: AnnotationDocument?, scale: CGFloat, name: String, plan: CaptureDeliveryPlan,
        followUp: CaptureFollowUp, progress: CaptureDeliveryProgress, add: @escaping CaptureHistoryAdd
    ) async {
        if Task.isCancelled {
            if let added = progress.added, progress.copiedAt == nil { history.delete(added) }
            followUp.finish(nil)
            return
        }
        Log.capture.error("Keeping the capture failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
        // The picture is still copied, without a file.
        if let pending = progress.waiting {
            if await files.copy(pending.picture, png: pending.png, name: "OhMyShot", scale: pending.scale, withFile: false,
                                profile: plan.profile, ifUnchangedSince: progress.clipboardVersion, announcesFailure: false) {
                progress.copiedAt = files.pasteboard.changeCount
            }
        }
        guard !Task.isCancelled else { followUp.finish(nil); return }
        if followUp.isManualScreenshot, settings.historyRetention == .never, plan.copies, progress.copiedAt == nil,
           !plan.carded, !plan.opensEditor, let rendered = progress.renderedPNG {
            await files.recovery.offer(png: rendered, scale: Double(scale), profile: plan.profile, problem: copyProblem(progress))
        } else if followUp.isManualScreenshot, !followUp.copiesAndCloses, let openNotKeptInEditor, plan.opensEditor || marks?.isEmpty == false {
            let marked = progress.document.flatMap { try? JSONDecoder().decode(AnnotationDocument.self, from: $0) } ?? marks
            openNotKeptInEditor(frame.image, marked, scale, name, progress.added) { [png = progress.png] document, rendered, image in
                let editable: HistoryStore.EditablePicture?
                if document.isEmpty {
                    editable = nil
                } else {
                    let source = try png ?? ImageExporter.encoded(frame.image, as: .png, pixelsPerPoint: Double(scale))
                    editable = .init(original: source, annotations: try JSONEncoder().encode(document))
                }
                return try add(rendered, image, Double(document.scale), editable, nil)
            }
            notice.show(String(localized: "The capture couldn’t be added to History. It’s open in the editor."), near: NSEvent.mouseLocation)
        } else if followUp.isManualScreenshot, progress.copiedAt == nil {
            // Only use the frame itself when no rendering was required. A failed redaction must never expose the source.
            if progress.renderedPNG != nil || (marks?.isEmpty != false && progress.document == nil) {
                await files.recovery.offer(image: frame.image, png: progress.renderedPNG, scale: Double(scale),
                                           profile: plan.profile, problem: .historyFailed)
            } else {
                reportCaptureFailure()
            }
        } else {
            let message = progress.copiedAt == files.pasteboard.changeCount
                ? String(localized: "Copied, but the screenshot couldn’t be added to History.")
                : String(localized: "The capture couldn’t be kept.")
            notice.show(message, near: NSEvent.mouseLocation, duration: .seconds(3))
        }
        followUp.finish(nil)
    }

    private func resolvedBackground(_ requested: CaptureBackground, options: ResolvedCaptureOptions?) -> CaptureBackground {
        guard case .automatic = requested, options?.background != nil else { return requested }
        return screenshotPreset(for: options).map { .backdrop($0.backdrop) } ?? .none
    }

    /// What a window screenshot is put on: Settings' choice for windows, flipped by Option as it was clicked. Rounded
    /// Corners and Shadow is not put on a window, which keeps its own corners and shadow. The desktop picture is taken
    /// around the window as the display shows it now and kept with the pictures backgrounds use, so the capture can be
    /// marked up and kept the same later.
    func windowBackground(
        for frame: CapturedFrame, optionHeld: Bool, pixelsPerPoint: CGFloat? = nil,
        pictureFrame: CGRect? = nil, options: ResolvedCaptureOptions? = nil
    ) async -> CaptureBackground {
        let effective = effectiveOptions(options)
        let automaticPreset = windowPresetBackdrop(for: options)
        let resolved = effective.windowBackground.resolved(automaticPreset: automaticPreset != nil, optionHeld: optionHeld)
        switch resolved {
        case .none: return .none
        case .preset: return automaticPreset.map(CaptureBackground.backdrop) ?? .none
        case .wallpaper:
            guard let backdrop = await wallpaperBackdrop(
                around: frame, pixelsPerPoint: pixelsPerPoint, pictureFrame: pictureFrame, windowShadow: effective.windowShadow
            ) else {
                Log.capture.notice("Window screenshot without the desktop picture: it could not be taken")
                return .none
            }
            return .backdrop(backdrop)
        }
    }

    func screenshotPreset(for options: ResolvedCaptureOptions?) -> BackdropPreset? {
        guard let override = options?.background else { return BackdropPresets.shared.automatic }
        switch override {
        case .none: return nil
        case .preset(let id): return BackdropPresets.shared.choices.first { $0.id == id }
        }
    }

    private func windowPresetBackdrop(for options: ResolvedCaptureOptions?) -> Backdrop? {
        guard let preset = screenshotPreset(for: options), preset.id != BackdropPresets.roundedShadow.id else { return nil }
        return preset.backdrop
    }

    #if DEBUG
    /// A drawn window (`image`, at `frame` in global points) put on the desktop picture as a window screenshot would
    /// be, rendered and returned; nothing is kept. For scripted checks.
    func debugWindowOnWallpaper(_ image: CGImage, frame: CGRect, displayID: CGDirectDisplayID) async -> CGImage? {
        let captured = CapturedFrame(image: image, hdrImage: nil, displayID: displayID, frame: frame)
        guard let backdrop = await wallpaperBackdrop(around: captured) else { return nil }
        let scale = displays.layout.display(id: displayID)?.pixelsPerPoint ?? 2
        guard let composed = try? await composed(image, scale: scale, marks: nil, background: .backdrop(backdrop)),
              let document = try? JSONDecoder().decode(AnnotationDocument.self, from: composed.document) else { return nil }
        Log.capture.notice("debug window-on-wallpaper: background \(String(describing: document.backdrop?.fill), privacy: .public), \(composed.image.width, privacy: .public)x\(composed.image.height, privacy: .public)")
        // The piece of the wallpaper it stored is in no capture's marks: the next sweep takes it.
        return composed.image
    }
    #endif

    /// The desktop picture around a window capture as a background: as much of it as the finished picture covers.
    private func wallpaperBackdrop(
        around frame: CapturedFrame, pixelsPerPoint: CGFloat? = nil, pictureFrame: CGRect? = nil, windowShadow: Bool? = nil
    ) async -> Backdrop? {
        let layout = displays.layout
        guard let display = layout.display(id: frame.displayID) ?? layout.display(at: CGPoint(x: frame.frame.midX, y: frame.frame.midY)),
              let wallpaper = try? await capturer.captureWallpapers(of: [display])[display.id] else { return nil }
        let padding = CaptureBackground.wallpaperPadding
        let imageScale = pixelsPerPoint ?? display.pixelsPerPoint
        let picture = pictureFrame ?? frame.windowPictureFrame
            ?? WallpaperCrop.pictureFrame(of: frame.image, window: frame.frame, pixelsPerPoint: imageScale)
        guard let region = WallpaperCrop.region(
            around: picture, picturePixels: CGSize(width: frame.image.width, height: frame.image.height),
            pixelsPerPoint: imageScale, padding: padding, on: display
        ), let crop = wallpaper.cropping(to: region) else { return nil }
        // A background is soft: a JPEG of it, no larger than a background is ever read, keeps the pictures folder
        // small. The same picture is kept once.
        guard let data = try? await ImageExporter.encode(Self.shrunk(crop, toAtMost: PictureStore.backgroundLimit), as: .jpeg),
              let name = try? PictureStore.shared.add(data, fileExtension: "jpg", prefix: CaptureBackground.wallpaperPrefix)
        else {
            return nil
        }
        var backdrop = Backdrop(fill: .picture(name), padding: padding)
        // Without the window's shadow, none is drawn under a window with square corners either.
        if !(windowShadow ?? settings.windowShadow) { backdrop.shadow = 0 }
        return backdrop
    }

    /// `image` with its longer side at most `limit` pixels, its shape kept.
    private nonisolated static func shrunk(_ image: CGImage, toAtMost limit: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > limit else { return image }
        let factor = CGFloat(limit) / CGFloat(longest)
        let width = max(Int((CGFloat(image.width) * factor).rounded()), 1), height = max(Int((CGFloat(image.height) * factor).rounded()), 1)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private func composed(_ image: CGImage, scale: CGFloat, marks: AnnotationDocument?, background: CaptureBackground) async throws -> (image: CGImage, document: Data)? {
        let document = marks ?? AnnotationDocument(pixelSize: CGSize(width: image.width, height: image.height), scale: scale)
        let backdrop: Backdrop? = switch background {
        case .automatic: BackdropPresets.shared.automatic?.backdrop
        case .none: nil
        case .backdrop(let backdrop): backdrop
        }
        return try await CaptureRendition.render(marks: document, adding: backdrop, to: image)
    }
}

/// What else happens to a capture once it is kept, beyond what Settings says: the URL API's `action`, and a
/// shortcut's action waiting for the capture.
struct CaptureFollowUp {
    enum Origin { case manual, automation, practice }
    struct Intent {
        let profile: ScreenshotFiles.OutputProfile
        var clipboardVersion: Int?
        let uploadsAutomatically: Bool
        let wantsLink: Bool
        let authorize: @MainActor () -> Bool
    }
    var intent: Intent?
    let origin: Origin
    let requestID: UUID
    #if DEBUG
    var demo: DebugCaptureSource?
    var debugUpload = DebugUploadChecks.current
    #endif
    var action: CaptureAction?
    /// A request's own card delivery, before retention cleanup. The first-use practice shows one card even when
    /// the user's usual setting hides them; every other capture uses the coordinator's normal delivery.
    var deliverCard: ((QuickAccessItem, _ isCopied: Bool) -> Void)?
    /// Told the capture's record as soon as it is kept, before a card or its absence can let it go: a shortcut holds it
    /// with this until it has read the file.
    var kept: ((HistoryItem) -> Void)?
    /// Told the capture's record once it is kept, or nil when none is: it was cancelled, or failed.
    var done: ((HistoryItem?) -> Void)?
    /// Whether saving the capture asks for the file's name first, when Settings say to. Someone at the keyboard is
    /// asked (All-In-One's Save too); a save the URL API or a shortcut asked for is nobody's to answer, so it is not.
    var asksForName: Bool
    /// Keep this separate from the save dialog. An automated request can later choose Save.
    let isManualScreenshot: Bool

    var manualScreenshotWindowIDs: Set<CGWindowID> {
        isManualScreenshot ? WindowCatalog.manualScreenshotWindowIDs() : []
    }
    /// Already named on the in-place canvas, before committing any other effects of the capture.
    var preparedSave: ScreenshotFiles.PreparedSave?
    /// Finishing Quit must distinguish a kept History entry from a successful Save.
    var savedCopy: ((Bool) -> Void)?
    /// Per-shortcut capture and delivery overrides; nil inherits `SettingsStore` directly.
    var options: ResolvedCaptureOptions?
    /// URL commands can change cursor inclusion for one screenshot without changing the delivery policy.
    var cursorOverride: Bool?
    /// All-In-One's Copy & Close: `action` is Copy, and the capture goes no further than the clipboard: no card, and
    /// nothing saved, uploaded, pinned, or opened after it. The separate opt-in action also skips History.
    private(set) var copiesAndCloses = false
    private(set) var skipsHistory = false

    static var none: CaptureFollowUp { CaptureFollowUp() }

    init(preset options: ResolvedCaptureOptions, from source: UsageTelemetry.Source) {
        self.init(asksForName: source != .automation, options: options, isManualScreenshot: source != .automation)
    }

    init(
        origin: Origin = .manual, action: CaptureAction? = nil, asksForName: Bool = true, deliverCard: ((QuickAccessItem, Bool) -> Void)? = nil,
        kept: ((HistoryItem) -> Void)? = nil, done: ((HistoryItem?) -> Void)? = nil, options: ResolvedCaptureOptions? = nil,
        requestID: UUID? = nil, isManualScreenshot: Bool = true
    ) {
        self.requestID = requestID ?? UUID()
        self.origin = isManualScreenshot ? origin : .automation
        self.isManualScreenshot = self.origin != .automation
        self.action = action
        self.deliverCard = deliverCard
        self.asksForName = asksForName
        self.kept = kept
        self.done = done.map { callback in
            var pending: ((HistoryItem?) -> Void)? = callback
            return { entry in
                let notify = pending
                pending = nil
                notify?(entry)
            }
        }
        self.options = options
    }

    func finish(_ entry: HistoryItem?) {
        done?(entry)
    }

    /// This follow-up for the screenshot All-In-One's `choice` takes: its action beside what Settings say, and with Copy &
    /// Close, nothing after the copy.
    func doing(_ choice: AllInOneChoice) -> CaptureFollowUp {
        var followUp = self
        followUp.action = choice.screenshotAction
        // Upload chosen directly is a new decision, independent of an
        // automatic policy inherited from an earlier selection mode.
        if choice == .copyWithoutHistory || (action != .upload && followUp.action == .upload) {
            followUp.intent = nil
        }
        // An explicit Save in the overlay is interactive, even when automation opened it.
        if followUp.action == .save { followUp.asksForName = true }
        followUp.skipsHistory = choice == .copyWithoutHistory
        followUp.copiesAndCloses = choice == .copyAndClose || followUp.skipsHistory
        return followUp
    }
}

/// What a kept capture is put on: the background chosen for every new screenshot, none, or one of its own (a window
/// screenshot on the desktop picture).
enum CaptureBackground {
    case automatic
    case none
    case backdrop(Backdrop)

    /// The room around a window on the desktop picture, as a fraction of its measure.
    static let wallpaperPadding: CGFloat = 0.08
    /// What the desktop pictures' pieces kept for window screenshots are named with, so they can go again once
    /// nothing uses them.
    nonisolated static let wallpaperPrefix = "wallpaper-"
}
