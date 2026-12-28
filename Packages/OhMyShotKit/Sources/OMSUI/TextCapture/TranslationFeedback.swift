import AppKit
import Foundation
import OMSCore
import OMSOCR
import OSLog
import SwiftUI
@preconcurrency import Translation

/// Use one message for the visible notice and its spoken equivalent.
public enum TranslationProblem: Sendable, Equatable {
    case capture, recognition, empty, skipped, translation, rendering

    public var message: String {
        switch self {
        case .capture: String(localized: "Couldn’t capture the selection", bundle: .module)
        case .recognition: String(localized: "Couldn’t read this image", bundle: .module)
        case .empty: String(localized: "No text found", bundle: .module)
        case .skipped: String(localized: "Nothing to translate", bundle: .module)
        case .translation: String(localized: "Couldn’t translate", bundle: .module)
        case .rendering: String(localized: "Couldn’t show the overlay. You can copy the translation.", bundle: .module)
        }
    }
}

public struct TranslationLanguagePair: Sendable, Equatable {
    public let source: Locale.Language
    public let target: Locale.Language

    public init(source: Locale.Language, target: Locale.Language) {
        self.source = source
        self.target = target
    }

    public var title: String {
        String(localized: "Download \(Translator.name(of: source)) → \(Translator.name(of: target))…", bundle: .module)
    }
}

/// Host the same macOS confirmation sheet as Recognized Text, without opening another image,
/// replacing edits in the OCR window or submitting a second translation request.
public final class TranslationLanguageDownload: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var request: (id: UUID, finished: (Bool) -> Void)?
    private var lease: ActiveResources.Lease?

    public func show(_ pair: TranslationLanguagePair, then finished: @escaping (Bool) -> Void) {
        cancel()
        let id = UUID()
        let content = NSHostingController(rootView: DownloadView(pair: pair) { [weak self] succeeded in
            self?.finish(id, succeeded: succeeded)
        })
        let window = NSWindow(contentViewController: content)
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.title = String(localized: "Download Languages…", bundle: .module)
        window.delegate = self
        window.center()
        self.window = window
        lease = ActiveResources.shared.acquire(.window)
        request = (id, finished)
        AppActivation.bringForward(window)
    }

    public func cancel() {
        if let request { finish(request.id, succeeded: false) }
    }

    public func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        window = nil
        cancel()
    }

    private func finish(_ id: UUID, succeeded: Bool) {
        guard let request, request.id == id else { return }
        self.request = nil
        window?.delegate = nil
        window?.close()
        window = nil
        lease = nil
        request.finished(succeeded)
    }

    static func prepare(_ session: TranslationSession) async -> Bool {
        do {
            try await session.prepareTranslation()
            return !Task.isCancelled
        } catch {
            Log.capture.notice("Language download not completed: \(String(describing: type(of: error)), privacy: .public)")
            return false
        }
    }

    private struct DownloadView: View {
        let pair: TranslationLanguagePair
        let finished: (Bool) -> Void

        var body: some View {
            VStack(spacing: 14) {
                ProgressView().controlSize(.small)
                Text(verbatim: pair.title)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button(role: .cancel) { finished(false) } label: { Text("Cancel", bundle: .module) }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(20)
            .frame(width: 340)
            .translationTask(TranslationSession.Configuration(source: pair.source, target: pair.target)) { session in
                let succeeded = await TranslationLanguageDownload.prepare(session)
                await MainActor.run { finished(succeeded) }
            }
        }
    }
}
