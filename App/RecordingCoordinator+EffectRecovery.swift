import AppKit
import Foundation
import OMSCore
import OMSDesign
import OMSStudio
import OMSStudioUI
import OMSUI
import Observation
import OSLog
import SwiftUI
import Synchronization

/// A permit belongs to one recording. All recordings created under unchanged
/// preferences share a single observer, but never share the right to upload.
@MainActor
final class RecordingUploadPermit {
    private var generation: CaptureUploadGeneration?

    init(_ generation: CaptureUploadGeneration) { self.generation = generation }

    /// Spend the permit exactly once. Keep its generation alive so asynchronous
    /// preparation can still notice a change before the transfer begins.
    func consume() -> CaptureUploadGeneration? {
        defer { generation = nil }
        return generation
    }
}

extension RecordingCoordinator {
    /// Sample at Record, Quick Save or Make GIF. A change and change-back must
    /// still invalidate an earlier choice, including while Studio stays open.
    func makeUploadPermit() -> RecordingUploadPermit? {
        guard settings.uploadAfterRecording, let destination = originalUploadDestination?() else { return nil }
        if let generation = uploadGeneration, generation.destination == destination,
           !generation.invalidated.withLock({ $0 }) {
            return RecordingUploadPermit(generation)
        }
        let generation = CaptureUploadGeneration(destination)
        withObservationTracking {
            _ = settings.uploadAfterRecording
            _ = originalUploadDestination?()
        } onChange: { [weak generation] in
            generation?.invalidated.withLock { $0 = true }
        }
        uploadGeneration = generation
        return RecordingUploadPermit(generation)
    }

    func uploadAuthorization(
        _ generation: CaptureUploadGeneration, entry: HistoryItem, stamp: RegularFileStamp
    ) -> @MainActor () -> Bool {
        { [weak self] in
            guard let self, settings.uploadAfterRecording,
                  !generation.invalidated.withLock({ $0 }), originalUploadDestination?() == generation.destination
            else { return false }
            let url = history.fileURL(for: entry)
            guard let current = history.item(forFileAt: url), current.id == entry.id,
                  studioWindows[entry.id]?.hasUnexportedChanges != true,
                  current.effectiveContentRevision == entry.effectiveContentRevision, RegularFileStamp(url) == stamp
            else { return false }
            return canDeliverRecording(id: entry.id, at: url, notify: false)
        }
    }

    /// Store provenance on the History record so a plain video never needs a
    /// Studio folder. Project files alone cannot attest to a successful take.
    func rememberOrdinarySource(_ entry: HistoryItem, stamp: RegularFileStamp) {
        guard entry.media == .movie else { return }
        do {
            try history.rememberOrdinaryRecording(entry, movie: stamp, studio: history.hasStudioProject(entry))
        } catch {
            Log.recording.notice("No verified source for automatic delivery of derived movies")
        }
    }

    /// Unavailable sources cannot create even a local result. A new, reviewed
    /// temporary render may contain masks the old History movie does not yet have.
    func derivativeDelivery(of entry: HistoryItem, reviewedTemporary: Bool = false) -> Delivery? {
        guard let current = history.item(id: entry.id), current.effectiveContentRevision == entry.effectiveContentRevision,
              !StudioFiles.hasPendingExport(in: history.studioURL(for: current)),
              reviewedTemporary || canDeliverRecording(id: entry.id, at: history.fileURL(for: current), notify: false)
        else { return nil }
        let studio = history.hasStudioProject(current)
        guard !reviewedTemporary || studio, let stamp = RegularFileStamp(history.fileURL(for: current)) else { return nil }
        guard !reviewedTemporary, studioWindows[current.id]?.hasUnexportedChanges != true,
              current.isOrdinaryRecording(movie: stamp, studio: studio),
              !studio || history.studioMovieProject(of: current) != nil else { return .local }
        return .ordinary
    }

    func offerOriginal(_ entry: HistoryItem, stamp: RegularFileStamp, saved: URL?) {
        let url = history.fileURL(for: entry)
        guard RegularFileStamp(url) == stamp else { return }
        let destination = uploadOriginal == nil ? nil : originalUploadDestination?()
        let release = acquireDeliveryLease?(entry.id)
        let savedStamp = saved.flatMap(RegularFileStamp.init)
        effectNotices.show(.init(id: entry.id, name: entry.fileName, destination: destination?.name, release: release) {
            [weak self] action in
            guard let self else { return true }
            guard let current = history.item(forFileAt: url), current.id == entry.id,
                  current.effectiveContentRevision == entry.effectiveContentRevision, RegularFileStamp(url) == stamp else {
                notice.show(String(localized: "The recording changed. Review the current movie before sharing."), near: NSEvent.mouseLocation)
                return true
            }
            switch action {
            case .retry:
                // Take the window's hold before releasing the notice's. A
                // failed preview still leaves the recovery card and draft.
                open(current)
            case .save:
                guard canDeliverRecording(id: current.id, at: url) else { return false }
                if let saved, let savedStamp, RegularFileStamp(saved) == savedStamp {
                    NSWorkspace.shared.activateFileViewerSelecting([saved])
                    return true
                }
                let result = files.saveRecording(fileAt: url, of: current)
                if let failure = result.failure { saveFailed?(failure, current.id) }
                guard let savedURL = result.url else { return false }
                onSaved?(current.id, savedURL, true)
                notice.show(String(localized: "Original recording saved."), near: NSEvent.mouseLocation)
            case .upload:
                guard let destination, originalUploadDestination?() == destination, let uploadOriginal else {
                    // Bind a fresh offer, but never redirect this click to another destination.
                    offerOriginal(current, stamp: stamp, saved: saved.flatMap { RegularFileStamp($0) == savedStamp ? $0 : nil })
                    notice.show(String(localized: "The destination changed. Choose Upload again to review it."), near: NSEvent.mouseLocation)
                    return false
                }
                guard canDeliverRecording(id: current.id, at: url) else { return false }
                uploadOriginal(current, destination.id)
            }
            return true
        })
    }
}

/// A failed movie can be the user's only copy. Keep each action tied to its
/// own file, and let the next notice wait instead of covering the previous one.
@MainActor
final class RecordingEffectNotices {
    enum Action { case retry, save, upload }
    struct Offer {
        let id: UUID
        let name: String
        let destination: String?
        let release: (() -> Void)?
        let perform: (Action) -> Bool
    }
    private var pending: [Offer] = []
    private var panel: NSPanel?
    private var windowLease: ActiveResources.Lease?
    private var acting = false
    var currentID: UUID? { pending.first?.id }
    var showPanel = true

    func show(_ offer: Offer) {
        dismiss(offer.id)
        pending.append(offer)
        if pending.count == 1 { presentNext() }
    }

    func dismiss(_ id: UUID) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        let resolved = pending.remove(at: index)
        if index == 0 { presentNext() }
        resolved.release?()
    }

    func perform(_ action: Action, for id: UUID) {
        guard !acting, let current = pending.first, current.id == id else { return }
        acting = true
        defer { acting = false }
        if current.perform(action) { dismiss(id) }
    }

    private func presentNext() {
        panel?.orderOut(nil)
        panel = nil
        windowLease = nil
        guard showPanel, let current = pending.first else { return }
        let id = current.id
        let display = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = display?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let content = RecordingEffectCard(
            name: current.name, destination: current.destination, width: min(420, max(260, visible.width - 40)),
            perform: { [weak self] in self?.perform($0, for: id) },
            dismiss: { [weak self] in self?.dismiss(id) }
        )
        let hosting = NSHostingView(rootView: content)
        let size = hosting.fittingSize
        let frame = CGRect(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 12,
                           width: size.width, height: size.height)
        let panel = NSPanel(contentRect: frame.integral, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.sharingType = .none
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.contentView = hosting
        panel.orderFrontRegardless()
        self.panel = panel
        windowLease = ActiveResources.shared.acquire(.window)
        VoiceOver.announce(RecordingEffectCard.title, from: hosting)
    }
}

private struct RecordingEffectCard: View {
    static var title: String { String(localized: "Pointer effects failed. The original video is on this Mac.") }
    let name: String
    let destination: String?
    let width: CGFloat
    let perform: (RecordingEffectNotices.Action) -> Void
    let dismiss: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        let increased = contrast == .increased
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text(verbatim: Self.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button(action: dismiss) { Image(systemName: "xmark").frame(width: 22, height: 22) }
                    .buttonStyle(.plain).accessibilityLabel("Dismiss")
            }
            Text(verbatim: name).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            ViewThatFits(in: .horizontal) {
                HStack { localActions }.fixedSize()
                VStack(alignment: .leading) { localActions }
            }
            if let destination {
                HStack {
                    Button("Upload Original") { perform(.upload) }
                        .accessibilityHint(Text(verbatim: destination))
                    Text(verbatim: destination).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .help(Text(verbatim: destination))
                }
            }
        }
        .controlSize(.small)
        .padding(14)
        .frame(width: width, alignment: .leading)
        .background {
            shape.fill(Color(cgColor: Theme.Material.cardFill(dark: scheme == .dark)))
                .shadow(color: .black.opacity(Double(Theme.Shadow.opacity)), radius: Theme.Shadow.radius, y: Theme.Shadow.drop)
        }
        .overlay(shape.strokeBorder(Color(cgColor: Theme.Material.edge(dark: scheme == .dark, contrast: increased)),
                                    lineWidth: Theme.Material.edgeWidth(contrast: increased)))
        .padding(26)
        .fixedSize()
    }

    @ViewBuilder var localActions: some View {
        Button("Retry in Studio") { perform(.retry) }
        Button("Save Original") { perform(.save) }
    }
}
