#if DEBUG
import AppKit
import Foundation
import ImageIO
import OMSCore
import OMSUI
import OSLog

/// `debug/modelpack-*` commands for lab and catalog packs, update reminders, OCR checks and Settings previews.
@MainActor
struct DebugModelPackHooks {
    /// Made when a hook first needs it, as Settings would.
    let center: () -> ModelPackCenter
    /// A Settings window of the hooks' own, not the one the user may have open.
    let makeSettings: () -> SettingsWindowController
    let capture: (NSWindow, String) async -> Void
    /// The reminder of a pack's update, nil while the build offers no packs.
    var reminder: () -> ModelPackUpdateReminder? = { nil }

    private static var settings: SettingsWindowController?
    private static var render: Task<Void, Never>?

    static func target(for hook: String, in url: URL, packs: [ModelPack]) -> ModelPack? {
        let ids = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == "id" } ?? []
        if ids.isEmpty {
            return hook == "modelpack-l2-read" ? ModelPackCatalog.ppocrV6Small : packs.last
        }
        guard ids.count == 1, let id = ids.first?.value, !id.isEmpty else { return nil }
        return packs.first { $0.id == id }
    }

    /// Returns true when `url` was one of these.
    func handle(_ url: URL) -> Bool {
        let hook = url.pathComponents.dropFirst().first ?? ""
        guard hook.hasPrefix("modelpack-") else { return false }
        func value(_ name: String) -> String? { DebugHooks.parameter(name, in: url) }
        let center = self.center()
        let pack = Self.target(for: hook, in: url, packs: center.packs)
        if pack == nil, DebugHooks.hasParameter("id", in: url) {
            Log.app.error("debug.\(hook, privacy: .public): unknown or invalid pack id")
            return true
        }
        switch hook {
        case "modelpack-lab":
            // base=http://127.0.0.1:19010/ (default): offers the pack the lab server lists at <base>pack.json.
            let base = value("base").flatMap(URL.init(string:)) ?? URL(string: "http://127.0.0.1:19010/")!
            Task {
                do {
                    let (data, _) = try await URLSession(configuration: .ephemeral).data(from: base.appending(path: "pack.json"))
                    let offered = try JSONDecoder().decode(ModelPack.self, from: data)
                    center.debugOffer(offered)
                    await center.refresh()
                    Log.app.notice("debug.modelpack-lab offered \(offered.id, privacy: .public) \(offered.version, privacy: .public), \(offered.size, privacy: .public) bytes in \(offered.files.count, privacy: .public) files; \(state(of: offered), privacy: .public)")
                } catch {
                    Log.app.error("debug.modelpack-lab failed: \(String(describing: error), privacy: .public)")
                }
            }
        case "modelpack-reminder":
            // act=state (default) logs the updates waiting and the status menu row's title; act=look reads the disk again
            // as at launch (and asks, as then, if nothing was asked about this version); act=preview shows the alert about
            // what waits, or about Tables and Charts, remembering nothing and downloading nothing (it shows on screen);
            // act=update downloads what waits as the alert's Update does, without opening Settings.
            guard let reminder = reminder() else {
                Log.app.error("debug.modelpack-reminder: no reminder")
                return true
            }
            func logWaiting() {
                let waiting = reminder.waiting.map { "\($0.pack.id) \($0.from)→\($0.pack.version) meanwhile=\($0.readsMeanwhile)" }
                Log.app.notice("debug.modelpack-reminder waiting [\(waiting.joined(separator: ", "), privacy: .public)], center \(String(describing: center.loadState), privacy: .public), menu row \(waiting.isEmpty ? "hidden" : reminder.menuTitle, privacy: .public)")
            }
            switch value("act") ?? "state" {
            case "look": Task { await reminder.look(); logWaiting() }
            case "preview": reminder.presentIfNeeded(preview: true)
            case "update": reminder.startUpdates(reminder.waiting)
            default: logWaiting()
            }
        case "modelpack-offer":
            // Offers the build's L2 pack again (`ModelPackCatalog.ppocrV6Small`), from its real host: after a withdraw.
            center.debugOffer(ModelPackCatalog.ppocrV6Small)
            Task {
                await center.refresh()
                logStates()
            }
        case "modelpack-l2-read":
            // Reads the drawn demo page in the text reader with the installed pack (id=, default the L2 pack), twice, as
            // the OCR panel's second reading does (the pack alone, from a TIFF) and as the history's search does (Vision
            // with the pack beside it): the first read compiles the models if nothing has, the second finds them. Logs
            // each reading's time, from starting the reader to its answer, and its size.
            guard let pack, let folder = center.installedFolder(of: pack) else {
                Log.app.error("debug.modelpack-l2-read: the pack isn't installed")
                return true
            }
            guard let png = DebugPanelDemo.png(), let helper = Bundle.main.url(forAuxiliaryExecutable: "OhMyShot Text Reader") else {
                Log.app.error("debug.modelpack-l2-read: missing demo image or text reader")
                return true
            }
            Task {
                do {
                    try await Self.withL2Pictures(png) { file, tiff in
                        for run in 1...2 {
                            var started = ContinuousClock.now
                            do {
                                let lines = try await TextReaderTool.lines(ofPictureAt: tiff, pack: folder, helper: helper)
                                Log.app.notice("debug.modelpack-l2-read run \(run, privacy: .public), the pack alone: \(lines.count, privacy: .public) lines in \(String(describing: ContinuousClock.now - started), privacy: .public)")
                                started = ContinuousClock.now
                                let text = try await TextReaderTool.text(ofPictureAt: file, joinsWrappedLines: false, pack: folder, helper: helper)
                                Log.app.notice("debug.modelpack-l2-read run \(run, privacy: .public), with Vision: \(text.count, privacy: .public) characters, \(text.split(separator: "\n").count, privacy: .public) lines in \(String(describing: ContinuousClock.now - started), privacy: .public)")
                            } catch {
                                Log.app.error("debug.modelpack-l2-read run \(run, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                            }
                        }
                    }
                } catch {
                    Log.app.error("debug.modelpack-l2-read: cannot prepare demo pictures: \(error.localizedDescription, privacy: .public)")
                }
            }
        case "modelpack-withdraw":
            // id=: takes the lab pack off the list again (its files stay until removed).
            if let pack { center.debugWithdraw(id: pack.id) }
            logStates()
        case "modelpack-act":
            // action=download|pause|cancel|remove|refresh, id= (default: the last pack listed).
            guard let pack else { return true }
            switch value("action") {
            case "download": center.download(pack)
            case "pause": center.pause(pack)
            case "cancel": center.cancel(pack)
            case "remove": center.remove(pack)
            default: Task { await center.refresh(); logStates() }
            }
            logStates()
        case "modelpack-state":
            logStates()
        case "modelpack-license":
            guard let pack else { return true }
            Task {
                do {
                    let text = try await center.license(of: pack)
                    Log.app.notice("debug.modelpack-license \(pack.id, privacy: .public): \(text.count, privacy: .public) characters, \(text.split(separator: "\n").count, privacy: .public) lines")
                } catch {
                    Log.app.error("debug.modelpack-license failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        case "modelpack-render":
            // Settings › Text behind the wallpaper as <name>.png (modelpack-tools); consent=1 opens the first-download
            // sheet for the pack (license=1 an installed pack's license sheet, switch=1 the confirmation of removing
            // cloud-demo's saved key) and renders it as <name>-consent.png. The window closes once captured.
            // Each render has a window of its own, closed once it is captured, so no sheet stays over the next.
            Self.render?.cancel()
            Self.render = nil
            Self.settings?.close()
            Self.settings = nil
            if value("close") == "1" { return true }
            let controller = makeSettings()
            Self.settings = controller
            controller.showBehindWallpaper(.text)
            Self.render = Task {
                defer {
                    if Self.settings === controller {
                        Self.render = nil
                        controller.close()
                        Self.settings = nil
                    }
                }
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled, Self.settings === controller, let window = controller.window, window.isVisible else { return }
                if value("consent") == "1" || value("license") == "1" || value("switch") == "1", let pack {
                    let sheet: Notification.Name = value("switch") == "1" ? .debugOpenCloudSwitch
                        : value("license") == "1" ? .debugOpenModelPackLicense : .debugOpenModelPackConsent
                    controller.debugOpenSheet(sheet, id: pack.id)
                    try? await Task.sleep(for: .milliseconds(Int(value("wait") ?? "") ?? 1500))
                    guard !Task.isCancelled, Self.settings === controller, window.isVisible else { return }
                    if let sheet = window.attachedSheet {
                        // A sheet's buttons and their keys: "\r" is the default (Return), "\u{1b}" Escape.
                        @MainActor func buttons(in view: NSView) -> [NSButton] {
                            view.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? buttons(in: $0) }
                        }
                        let keys = sheet.contentView.map { buttons(in: $0) }?.map { "\($0.title)=\($0.keyEquivalent.debugDescription)" } ?? []
                        Log.app.notice("debug.modelpack-render sheet buttons \(keys.joined(separator: ", "), privacy: .public)")
                        await capture(sheet, "\(value("name") ?? "modelpack-tools")-consent")
                    } else {
                        Log.app.error("debug.modelpack-render no sheet")
                    }
                } else {
                    await capture(window, value("name") ?? "modelpack-tools")
                }
            }
        default:
            Log.app.error("debug.unknown \(hook, privacy: .public)")
        }
        return true
    }

    static func withL2Pictures(_ png: Data, read: (URL, URL) async throws -> Void) async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(path: "OhMyShot-L2-\(UUID())", directoryHint: .isDirectory)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        let file = directory.appending(path: "page.png"), tiff = directory.appending(path: "page.tiff")
        try png.write(to: file)
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let destination = CGImageDestinationCreateWithURL(tiff as CFURL, "public.tiff" as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        try await read(file, tiff)
    }

    private func state(of pack: ModelPack) -> String {
        switch center().state(of: pack) {
        case .available: "available"
        case .updateAvailable(let from, let carried): "updateAvailable \(from) \(carried)"
        case .paused(let done): "paused \(done)"
        case .downloading(let done): "downloading \(done)"
        case .preparing(let receipt): "preparing \(receipt.version) \(receipt.size)"
        case .installed(let receipt): "installed \(receipt.version) \(receipt.size)"
        case .failed(let message, let done): "failed \(done): \(message)"
        }
    }

    private func logStates() {
        let center = self.center()
        let states = center.packs.map { "\($0.id)=\(state(of: $0))" }.joined(separator: "; ")
        Log.app.notice("debug.modelpack-state \(states.isEmpty ? "no packs" : states, privacy: .public); resources \(ActiveResources.shared.isIdle ? "idle" : String(describing: ActiveResources.shared.snapshot), privacy: .public)")
    }
}
#endif
