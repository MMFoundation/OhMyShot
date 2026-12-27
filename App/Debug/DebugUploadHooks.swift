#if DEBUG
import AppKit
import Foundation
import OMSCore
import OMSUI
import OSLog

/// A command can return long before an area is selected. CaptureFollowUp carries its operation until
/// the upload starts, then the coordinator owns it by capture ID through the last status change.
@MainActor
final class DebugUploadChecks {
    @MainActor
    struct Operation {
        let changeCount: () -> Int
        let write: (URL) -> Bool
        let report: (UploadStatus?) -> Void
    }

    @TaskLocal static var current: Operation?
    private var active: [UUID: Operation] = [:]
    private var pendingCopy: (capture: UUID, changeCount: Int)?

    func begin(_ id: UUID) -> Bool {
        guard let operation = Self.current else { return false }
        active[id] = operation
        pendingCopy = (id, operation.changeCount())
        return true
    }

    /// nil belongs to the ordinary clipboard. A stale scripted copy must never fall back to it.
    func copyIfUnchanged(_ link: URL, for id: UUID) -> Bool? {
        guard let operation = active[id] else { return nil }
        return pendingCopy?.capture == id && pendingCopy?.changeCount == operation.changeCount() && operation.write(link)
    }

    func changed(_ id: UUID, _ status: UploadStatus?) {
        guard let operation = active[id] else { return }
        switch status {
        case .uploading?: break
        default:
            active[id] = nil
            if pendingCopy?.capture == id { pendingCopy = nil }
        }
        operation.report(status)
    }
}

/// `debug/upload-*` endpoints for test destinations, uploads with private link copying, and snapshots.
extension DebugHooks {
    private static var uploadPasteboard: NSPasteboard {
        NSPasteboard(name: .init("\(AppIdentity.bundleIdentifier).upload-lab"))
    }

    /// Returns true when `hook` was one of these.
    func handleUploadHook(_ hook: String, _ url: URL) -> Bool {
        func value(_ name: String) -> String? { Self.parameter(name, in: url) }
        switch hook {
        case "upload-lab":
            // kind=s3|webdav|custom, name=, default=1; per kind: endpoint/bucket/access/secret/prefix/link=presigned/
            // public= for s3, url/user/pass/public/prefix for webdav, url/body=binary for custom, with deletion=<address
            // with {key}>, credential=<JSON path> and deletemethod=DELETE|GET|POST for its deletion request. Defaults
            // point at the servers of the scratchpad lab on 127.0.0.1 (S3 19000, WebDAV 19001, receiver 19002).
            addLabDestination(kind: value("kind") ?? "s3", value: value)
        case "upload-lab-remove":
            let cleanup = uploads.destinations.debugRemoveLabDestinations()
            Self.uploadPasteboard.clearContents()
            let leftover = cleanup.secretsLeft.map(String.init) ?? "inconclusive"
            Log.app.notice("debug.upload-lab-remove removed \(cleanup.removed, privacy: .public), secrets left \(leftover, privacy: .public), destinations left \(uploads.destinations.destinations.count, privacy: .public)")
        case "upload-test":
            // file=<path> (default: the newest capture), dest=<name> (default: the default destination), card=1
            // uploads the newest capture under its own id, so its card shows the upload.
            guard let file = value("file").map({ URL(filePath: $0) }) ?? latestCaptureFile() else {
                Log.app.notice("debug.upload failed no file")
                return true
            }
            let destination = value("dest").flatMap { name in uploads.destinations.destinations.first { $0.name == name }?.id }
            if value("dest") != nil, destination == nil {
                Log.app.notice("debug.upload failed no such destination")
                return true
            }
            let id = value("card") == "1" ? (latestCaptureID() ?? UUID()) : UUID()
            let pasteboard = Self.uploadPasteboard
            pasteboard.clearContents()
            let started = DebugUploadChecks.$current.withValue(Self.uploadCheck(on: pasteboard)) {
                uploads.upload(captureID: id, fileURL: file, destinationID: destination)
            }
            Log.app.notice("debug.upload started \(started, privacy: .public)")
        case "upload-cancel":
            if let id = latestCaptureID() { uploads.cancel(captureID: id) }
        case "upload-retry":
            if let id = latestCaptureID() {
                DebugUploadChecks.$current.withValue(Self.uploadCheck()) { uploads.retry(captureID: id) }
            }
        case "upload-copy-link":
            // The card's Copy Link, for the newest capture.
            let pasteboard = Self.uploadPasteboard
            if let id = latestCaptureID() { uploads.copyLink(captureID: id, to: pasteboard) }
            Self.logPasteboard(pasteboard)
        case "upload-pasteboard":
            Self.logPasteboard(Self.uploadPasteboard)
        case "upload-card":
            // state=uploading|finished|kept|failed, fraction=0.42: puts the newest card in a state to look at.
            let id = latestCaptureID() ?? UUID()
            let fraction = value("fraction").flatMap(Double.init) ?? 0.42
            let state: CardUpload? = switch value("state") {
            case "uploading": .uploading(fraction: fraction)
            case "finished": .finished(linkCopied: true)
            case "kept": .finished(linkCopied: false)
            case "failed": .failed(message: value("message") ?? UploadError.unreachable(host: "files.example.com").localizedDescription)
            default: nil
            }
            quickAccess.setUpload(state, for: id)
        case "upload-card-menu":
            // The newest card's More menu, opened for a moment and snapshot while open; its titles are logged.
            quickAccess.debugShowMenuOnLatest { titles in
                Log.app.notice("debug.upload-card-menu \(titles.joined(separator: " | "), privacy: .public)")
                await snapshotWindows()
            }
        case "upload-menu":
            // What the menus offer right now, by the one rule cards and History share.
            let menu = uploads.destinations.menu
            Log.app.notice("debug.upload-menu \(String(describing: menu), privacy: .public) destinations \(uploads.destinations.destinations.map(\.name).joined(separator: ", "), privacy: .public)")
        case "upload-editor":
            // kind=amazonS3|s3Compatible|webDAV|customHTTP for a new one, name= for a saved one, test=1 runs its
            // Test Upload at once. Open Settings › Sharing first.
            var info: [String: Any] = [:]
            if let kind = value("kind") { info["kind"] = kind }
            if let name = value("name") { info["name"] = name }
            info["test"] = value("test") == "1"
            NotificationCenter.default.post(name: .debugOpenUploadEditor, object: nil, userInfo: info)
        case "upload-editor-close":
            NotificationCenter.default.post(name: .debugOpenUploadEditor, object: nil, userInfo: [:])
        case "url-command":
            // q=capture-fullscreen%3Faction%3Dupload: the URL API command, through the parser and `perform`.
            // A capture command reads the screen: ask first.
            guard let query = value("q"), let command = URL(string: "ohmyshot-dev://\(query)") else { return true }
            switch AutomationURLParser.parse(command, scheme: "ohmyshot-dev") {
            case .success(let parsed):
                Log.app.notice("debug.url-command \(String(describing: parsed), privacy: .public)")
                DebugUploadChecks.$current.withValue(Self.uploadCheck()) { perform(parsed) }
            case .failure(let error): Log.app.notice("debug.url-command failed \(String(describing: error), privacy: .public)")
            }
        case "upload-area", "upload-plain-area":
            // The centered area, with action=upload or with only Settings deciding for a plain capture.
            // snap=1 snapshots the windows at once, for the message shown by the pointer.
            if let display = displays.layout.primary {
                let rect = CGRect(x: display.frame.midX - 200, y: display.frame.midY - 150, width: 400, height: 300)
                let plain = hook == "upload-plain-area"
                let snap = !plain && value("snap") == "1"
                var followUp = CaptureFollowUp(action: plain ? nil : .upload, asksForName: plain, kept: checkCaptures.register)
                followUp.debugUpload = Self.uploadCheck()
                Task {
                    await captures.captureArea(rect, appName: "Test", copiesToClipboard: false, followUp: followUp)
                    if snap { await snapshotWindows() }
                }
            }
        case "upload-card-share":
            quickAccess.debugShareLatest()
        case "upload-quit":
            // Quits as the menu's Quit does, with an upload possibly running.
            NSApp.terminate(nil)
        case "remove-check-captures":
            let removed = checkCaptures.removeAll(since: .now.addingTimeInterval(-4 * 3600))
            Log.app.notice("debug.remove-check-captures \(removed, privacy: .public)")
        case "upload-after-setting":
            // value=1|0: Settings' Upload after a capture and after a recording.
            settings.uploadAfterCapture = value("value") == "1"
            settings.uploadAfterRecording = value("value") == "1"
            Log.app.notice("debug.upload-after-setting \(settings.uploadAfterCapture, privacy: .public)")
        case "copy-after-setting":
            // value=1|0: Settings' Copy after a capture and after a recording, so a scripted capture that goes
            // through the setting leaves the real clipboard alone.
            settings.copyAfterCapture = value("value") == "1"
            settings.copyAfterRecording = value("value") == "1"
            Log.app.notice("debug.copy-after-setting \(settings.copyAfterCapture, privacy: .public)")
        case "upload-hotkey":
            // name=captureAreaAndUpload|captureFullscreenAndUpload: what the shortcut does, with links going to the
            // private pasteboard. Capture Fullscreen reads the real screen.
            if let shortcut = value("name").flatMap(CaptureShortcut.init(rawValue:)) {
                DebugUploadChecks.$current.withValue(Self.uploadCheck()) { pressShortcut(shortcut) }
            }
        case "upload-records":
            // The finished uploads the records hold, newest first.
            let records = uploads.records.records
            Log.app.notice("debug.upload-records \(records.count, privacy: .public)")
            for record in records.prefix(20) {
                let expiry = record.expiresAt.map { "expires \($0.formatted(.iso8601))" } ?? "no expiry"
                Log.app.notice("debug.upload-record \(record.fileName, privacy: .public) to \(record.destinationName, privacy: .public) (\(record.destinationKind, privacy: .public)) capture \(record.captureID?.uuidString.prefix(8) ?? "none", privacy: .public) \(expiry, privacy: .public) removal \(String(describing: record.removal), privacy: .public) credential \(String(describing: record.deletionCredential), privacy: .public) \(record.link.absoluteString, privacy: .public)")
            }
        case "upload-seed":
            // Adds a record for the newest capture without uploading: name=, dest=<destination name>, expired=1,
            // key=<remote key>, link=, deletion=, version=unknown|earlier. Defaults to the current revision.
            let destination = value("dest").flatMap { name in uploads.destinations.destinations.first { $0.name == name } } ?? uploads.destinations.defaultDestination
            guard let destination else { return true }
            let name = value("name") ?? "seeded.png"
            let result = UploadResult(
                link: URL(string: value("link") ?? "https://files.example.com/\(name)")!,
                deletionURL: value("deletion").flatMap(URL.init(string:)), fileName: name,
                expiresAt: value("expired") == "1" ? .now.addingTimeInterval(-3600) : value("expires").flatMap(Double.init).map { .now.addingTimeInterval($0) },
                remoteKey: value("key")
            )
            let captureID = latestCaptureID()
            let version: UploadSourceVersion? = switch value("version") {
            case "unknown": nil
            case "earlier": .screenshot(UUID())
            default: captureID.map { uploads.sourceVersion($0) }
            }
            uploads.records.add(UploadRecord(captureID: captureID, date: .now.addingTimeInterval(-Double(value("ago").flatMap(Int.init) ?? 300)),
                                            fileName: name, destination: destination, result: result, sourceVersion: version))
            Log.app.notice("debug.upload-seed \(name, privacy: .public)")
        case "upload-forget-all":
            uploads.forgetAllRecords()
            Log.app.notice("debug.upload-forget-all left \(uploads.records.records.count, privacy: .public)")
        case "upload-delete":
            // Delete from Storage for the newest capture. confirm=yes|no answers the question for itself and logs
            // what it asked; without it the real alert shows (snapshot it with `snapshot`).
            guard let id = latestCaptureID() else { return true }
            let confirm = uploads.confirmDeletion
            defer { uploads.confirmDeletion = confirm }
            if let answer = value("confirm") {
                uploads.confirmDeletion = { title, message, button, _ in
                    Log.app.notice("debug.upload-delete asked: \(title, privacy: .public) | \(message, privacy: .public) | \(button, privacy: .public)")
                    return answer == "yes"
                }
            }
            Log.app.notice("debug.upload-delete can \(uploads.canDeleteFromStorage(id), privacy: .public)")
            uploads.deleteFromStorage(captureID: id)
        case "upload-copy-link-setting":
            settings.copyLinkAfterUpload = value("value") != "0"
            Log.app.notice("debug.upload-copy-link-setting \(settings.copyLinkAfterUpload, privacy: .public)")
        default:
            return false
        }
        return true
    }

    private static func logPasteboard(_ pasteboard: NSPasteboard) {
        Log.app.notice("debug.upload-pasteboard \(pasteboard.string(forType: .string) ?? "(empty)", privacy: .public)")
    }

    /// Logs an upload's course: its start, each quarter it passes, and how it ended, with the link and what the
    /// private pasteboard then holds. Debug builds only; links are logged because the lab's are local.
    private static func uploadCheck(on pasteboard: NSPasteboard = uploadPasteboard) -> DebugUploadChecks.Operation {
        var quarter = -1
        return .init(changeCount: { pasteboard.changeCount }, write: { UploadCoordinator.write($0, to: pasteboard) }) { status in
            switch status {
            case .uploading(let fraction)?:
                let now = Int(fraction * 4)
                if now != quarter { quarter = now; Log.app.notice("debug.upload uploading \(Int(fraction * 100), privacy: .public)%") }
            case .finished(let link)?:
                Log.app.notice("debug.upload finished \(link.absoluteString, privacy: .public)")
                logPasteboard(pasteboard)
            case .failed(let message)?:
                Log.app.notice("debug.upload failed \(message, privacy: .public)")
            case nil:
                Log.app.notice("debug.upload cancelled")
            }
        }
    }

    private func addLabDestination(kind: String, value: (String) -> String?) {
        let naming: FileNaming = value("naming") == "random" ? .random : .original
        let prefix = value("prefix") ?? ""
        let destination: UploadDestination
        var secrets: [String: String] = [:]
        switch kind {
        case "webdav":
            destination = UploadDestination(
                name: value("name") ?? "Lab WebDAV", fileNaming: naming,
                configuration: .webDAV(WebDAVSettings(
                    baseURL: URL(string: value("url") ?? "http://127.0.0.1:19001/")!, username: value("user") ?? "alice",
                    publicBaseURL: value("public").flatMap(URL.init(string:)), keyPrefix: prefix
                ))
            )
            secrets[SecretField.webDAVPassword] = value("pass") ?? "wonderland"
        case "custom":
            let binary = value("body") == "binary"
            let settings = CustomHTTPSettings(
                method: binary ? .put : .post,
                requestURL: value("url") ?? "http://127.0.0.1:19002/upload",
                headerNames: [binary ? "X-Token" : "Authorization"],
                bodyType: binary ? .binary : .multipartFormData,
                urlTemplate: "{json:data.link}",
                errorMessageTemplate: "{json:error}",
                deletionRequest: value("deletion").map {
                    CustomHTTPSettings.DeletionRequest(
                        method: value("deletemethod").flatMap(CustomHTTPSettings.DeletionRequest.Method.init(rawValue:)) ?? .delete,
                        urlTemplate: $0, credentialPath: value("credential") ?? ""
                    )
                }
            )
            destination = UploadDestination(name: value("name") ?? "Lab Custom", fileNaming: naming, configuration: .customHTTP(settings))
            secrets[SecretField.header(binary ? "X-Token" : "Authorization")] = binary ? "tok123" : "Bearer tok123"
        default:
            var settings = S3Settings(
                endpoint: URL(string: value("endpoint") ?? "http://127.0.0.1:19000")!, region: value("region") ?? "us-east-1",
                bucket: value("bucket") ?? "bk", keyPrefix: prefix, publicBaseURL: value("public").flatMap(URL.init(string:)),
                linkStyle: value("link") == "presigned" ? .presigned : .publicURL
            )
            settings.presignedExpiry = 3600
            destination = UploadDestination(name: value("name") ?? "Lab S3", fileNaming: naming, configuration: .s3(settings))
            secrets[SecretField.s3AccessKeyID] = value("access") ?? "ACCESSKEY"
            secrets[SecretField.s3SecretAccessKey] = value("secret") ?? "SECRETKEY123"
        }
        do {
            try uploads.destinations.debugAddLabDestination(destination, secrets: secrets)
            if value("default") == "1" { uploads.destinations.setDefault(id: destination.id) }
            Log.app.notice("debug.upload-lab added \(destination.name, privacy: .public) (\(destination.kindName, privacy: .public)), \(uploads.destinations.destinations.count, privacy: .public) destination(s)")
        } catch {
            Log.app.error("debug.upload-lab failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
#endif
