import AppKit
import OMSCore
import OMSOCR
import OSLog
import SwiftUI
// The framework predates strict concurrency: its sessions carry no Sendable annotations. Here they stay on the main
// actor, with the views the system handed them to.
@preconcurrency import Translation

/// The system's translation sessions on macOS 15, which hands one only to a SwiftUI view that asks for it
/// (`translationTask`): for each language pair a translator translates, a view in a window no one sees (1 pt, clear,
/// click-through, left out of screen captures) asks for a session and keeps it, and the pair's translations go through
/// it. On macOS 26 and later a translator makes its own sessions, and nothing here is used.
///
/// The system stops the app when a session is used after its view has gone, so a pair's view stays while a
/// translation goes through its session, and is let go only once none does.
public final class SystemTranslationHost {
    /// The host the app's translators share: `Translator(host: SystemTranslationHost.shared.sessionHost)`.
    public static let shared = SystemTranslationHost()

    /// How long a translation waits for a new view's session before it fails: the system hands it over as the view
    /// first appears, within a few hundredths of a second (measured); only a view that never appears keeps it waiting.
    static let sessionWait: Duration = .seconds(10)

    /// One language pair's view, its session, and what goes through it.
    private final class Pair {
        var view: NSView?
        var session: TranslationSession?
        /// Translations waiting for the session, told once it comes or the wait is given up.
        var waiting: [CheckedContinuation<Void, any Error>] = []
        /// Translations going through the session, which keep the view.
        var busy = 0
        /// Let go as soon as no translation goes through it.
        var released = false
    }

    private var pairs: [String: Pair] = [:]
    private var window: NSWindow?
    private var windowLease: ActiveResources.Lease?

    /// Starts a request and returns the view that keeps the session alive, if any.
    typealias SessionRequest = (TranslationSession.Configuration, @escaping (TranslationSession) -> Void, @escaping () -> Void) -> NSView?
    private let requestSession: SessionRequest?

    init(requestSession: SessionRequest? = nil) {
        self.requestSession = requestSession
    }

    /// What a translator is given to translate through the sessions held here.
    public nonisolated var sessionHost: Translator.SessionHost {
        Translator.SessionHost(
            translate: { [self] texts, source, target in try await translate(texts, from: source, to: target) },
            release: { [self] in await release() }
        )
    }

    /// Whether a view is out for any language pair.
    var isHolding: Bool { !pairs.isEmpty }

    /// Translates `texts`, each known by its identifier, from `source` into `target`, both installed: the translations
    /// by identifier.
    /// - Throws: `Translator.SessionUnavailable` when the system never hands the pair's view a session; what the
    ///   session throws.
    func translate(_ texts: [(id: String, text: String)], from source: Locale.Language, to target: Locale.Language) async throws -> [String: String] {
        let key = "\(source.maximalIdentifier)>\(target.maximalIdentifier)"
        let pair = pairs[key] ?? open(key, from: source, to: target)
        pair.released = false
        pair.busy += 1
        defer {
            pair.busy -= 1
            letGo(pair, key: key)
        }
        if pair.session == nil {
            try await withCheckedThrowingContinuation { pair.waiting.append($0) }
        }
        guard let session = pair.session else { throw Translator.SessionUnavailable() }
        return try await Translator.translations(of: texts, with: session)
    }

    /// Lets go of every pair's view, and with it its session and the model it loaded: at once where no translation goes
    /// through it, else once the last one is done. The window goes with the last view.
    func release() {
        for (key, pair) in pairs {
            pair.released = true
            letGo(pair, key: key)
        }
    }

    /// Puts a view for the pair in the window, which asks the system for its session.
    private func open(_ key: String, from source: Locale.Language, to target: Locale.Language) -> Pair {
        let pair = Pair()
        let configuration = TranslationSession.Configuration(source: source, target: target)
        let request = requestSession ?? present
        pair.view = request(configuration, { [weak self, weak pair] session in
            guard let self, let pair else { return }
            receive(session, for: pair)
        }, { [weak self, weak pair] in
            guard let self, let pair, pair.session == nil else { return }
            giveUp(on: pair, key: key)
        })
        pairs[key] = pair
        return pair
    }

    private func present(
        _ configuration: TranslationSession.Configuration, received: @escaping (TranslationSession) -> Void, timedOut: @escaping () -> Void
    ) -> NSView? {
        let view = NSHostingView(rootView: SessionView(configuration: configuration, received: received))
        view.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        hiddenWindow().contentView?.addSubview(view)
        view.layoutSubtreeIfNeeded()
        Task {
            try? await Task.sleep(for: Self.sessionWait)
            timedOut()
        }
        return view
    }

    private func receive(_ session: TranslationSession, for pair: Pair) {
        pair.session = session
        let waiting = pair.waiting
        pair.waiting = []
        for continuation in waiting { continuation.resume() }
    }

    /// The system never handed the pair's view a session: what waits for it fails, and the view goes (nothing can be
    /// using a session it never had), so the next translation of the pair asks again.
    private func giveUp(on pair: Pair, key: String) {
        // A retry can arrive before any of the failed waiters has run its defer.
        if pairs[key] === pair { pairs[key] = nil }
        Log.capture.error("No translation session came for \(key, privacy: .public) in \(String(describing: Self.sessionWait), privacy: .public)")
        let waiting = pair.waiting
        pair.waiting = []
        for continuation in waiting { continuation.resume(throwing: Translator.SessionUnavailable()) }
        pair.released = true
        letGo(pair, key: key)
    }

    /// Takes the pair's view out once it is let go and no translation goes through it or waits for it.
    private func letGo(_ pair: Pair, key: String) {
        guard pair.released, pair.busy == 0, pair.waiting.isEmpty else { return }
        if pairs[key] === pair { pairs[key] = nil }
        pair.session = nil
        pair.view?.removeFromSuperview()
        pair.view = nil
        guard pairs.isEmpty, let window else { return }
        window.orderOut(nil)
        self.window = nil
        windowLease = nil
    }

    /// The window the views are in: a clear, click-through point in the corner of the main display, out of screen
    /// captures, the window cycle, and Mission Control, behind everything else. A view in no window, or in one never
    /// shown, may never be handed a session.
    private func hiddenWindow() -> NSWindow {
        if let window { return window }
        let window = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.sharingType = .none
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .transient]
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = NSView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        window.orderBack(nil)
        self.window = window
        windowLease = ActiveResources.shared.acquire(.window)
        return window
    }
}

/// Asks the system for a session for one language pair as it appears, and hands it on. Its configuration never
/// changes, so the session stays good for as long as the view is there.
private struct SessionView: View {
    let configuration: TranslationSession.Configuration
    let received: (TranslationSession) -> Void

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(configuration) { session in received(session) }
    }
}
