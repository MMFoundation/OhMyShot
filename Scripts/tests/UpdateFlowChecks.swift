import AppKit
import CryptoKit
import Foundation
import Network
import Sparkle
@testable import OhMyShot

/// Test the same background session the release uses, with a throwaway app identity,
/// a local feed and an ephemeral signing key. No production update or account is touched.
@main @MainActor
enum UpdateFlowChecks {
    private static let completed = "Update fixture finished"

    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "--fixture" {
            DispatchQueue.global().asyncAfter(deadline: .now() + 20) {
                fatalError("The update session did not finish within 20 seconds")
            }
            NSApplication.shared.setActivationPolicy(.prohibited)
            try await exerciseOffer()
            exerciseTransfer()
            print(completed)
            return
        }
        exerciseHistory()
        try runFixture()
        print("PASS update discovery, deferred presentation, choices, cancellation, preparation and restart")
    }

    private static func exerciseHistory() {
        let id = "UpdateFlowChecks-\(UUID())"
        let suite = UserDefaults(suiteName: id)!
        defer { suite.removePersistentDomain(forName: id) }
        let history = UpdateHistory(defaults: suite)
        let now = Date(timeIntervalSince1970: 100_000)
        history.remember(version: "1.0", build: "10")
        precondition(history.restore(installedBuild: "9") == "1.0")
        history.remindTomorrow(version: "1.0", build: "10", now: now)
        for hour in [1, 6, 12, 18, 23] {
            precondition(!history.isDue(version: "1.0", build: "10", now: now.addingTimeInterval(Double(hour * 3600))))
        }
        precondition(history.isDue(version: "1.0", build: "10", now: now.addingTimeInterval(86400)))
        precondition(history.isDue(version: "1.0", build: "11", now: now))
        history.skip(version: "1.0", build: "10")
        precondition(!history.isDue(version: "1.0", build: "10", now: now.addingTimeInterval(90000)))
        precondition(history.restore(installedBuild: "9") == nil)
        precondition(history.isDue(version: "1.0", build: "11", now: now))
        history.remember(version: "1.0", build: "11")
        precondition(history.restore(installedBuild: "11") == nil)
        suite.removePersistentDomain(forName: id)
        suite.set("0.9", forKey: "updates.skippedVersion")
        suite.set(now, forKey: "updates.reminded.1.1")
        precondition(!history.isDue(version: "0.9", build: "9", now: now))
        precondition(!history.isDue(version: "1.1", build: "12", now: now))
    }

    private static func runFixture() throws {
        let files = FileManager.default
        let binary = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        let root = binary.deletingLastPathComponent()
        let app = root.appending(path: "UpdateFixture.app")
        let executable = app.appending(path: "Contents/MacOS/Check")
        try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: binary, to: executable)
        let resources = app.appending(path: "Contents/Resources")
        try files.createDirectory(at: resources, withIntermediateDirectories: true)
        if let icon = ProcessInfo.processInfo.environment["OMS_TEST_ICON"] {
            try files.copyItem(at: URL(fileURLWithPath: icon), to: resources.appending(path: "AppIcon.icns"))
        }
        let key = Curve25519.Signing.PrivateKey()
        let secret = root.appending(path: "fixture.key")
        try key.rawRepresentation.base64EncodedData().write(to: secret)
        defer { try? files.removeItem(at: secret) }
        let feed = root.appending(path: "appcast.xml")
        let listener = try serve(feed)
        defer { listener.cancel() }
        let origin = "http://127.0.0.1:\(listener.port!.rawValue)"
        let archive = root.appending(path: "not-installed.zip")
        try Data("local placeholder".utf8).write(to: archive)
        let signer = ProcessInfo.processInfo.environment["OMS_TEST_SIGN_UPDATE"]!
        let signed = try run(signer, ["--ed-key-file", secret.path, archive.path])
        try """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
        <channel><title>Update test</title><item>
        <title>1.1</title><sparkle:version>11</sparkle:version><sparkle:shortVersionString>1.1</sparkle:shortVersionString>
        <description sparkle:format="plain-text">A local test release.</description>
        <enclosure url="\(origin)/not-installed.zip" type="application/zip" \(signed) />
        </item></channel></rss>
        """.write(to: feed, atomically: true, encoding: .utf8)
        try run(signer, ["--ed-key-file", secret.path, feed.path])
        let plist: [String: Any] = [
            "CFBundleIdentifier": "org.ohmyshot.UpdateFixture.\(UUID())",
            "CFBundleIconFile": "AppIcon", "CFBundleExecutable": "Check", "CFBundleName": "Fixture", "CFBundlePackageType": "APPL",
            "CFBundleVersion": "10", "CFBundleShortVersionString": "1.0", "LSUIElement": true,
            "SUFeedURL": origin + "/appcast.xml", "NSAppTransportSecurity": ["NSAllowsLocalNetworking": true], "SUPublicEDKey": key.publicKey.rawRepresentation.base64EncodedString(),
            "SUEnableAutomaticChecks": false, "SUAllowsAutomaticUpdates": false, "SURequireSignedFeed": true,
            "SUSignedFeedFailureExpirationInterval": 0, "SUVerifyUpdateBeforeExtraction": true,
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appending(path: "Contents/Info.plist"))
        try run("/usr/bin/codesign", ["--force", "-s", "-", "--timestamp=none", app.path])
        let output = try run(executable.path, ["--fixture", "-AppleLanguages", "(en)"])
        precondition(output.contains(completed), "Update fixture ended before completing the restart checks")
    }

    /// Sparkle only accepts HTTP(S). Serve a single generated feed over loopback.
    private static func serve(_ feed: URL) throws -> NWListener {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        let queue = DispatchQueue(label: "OhMyShot.UpdateTest")
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                guard let data else { connection.cancel(); return }
                let request = String(decoding: data, as: UTF8.self)
                if request.hasPrefix("GET /not-installed.zip") {
                    // Deliberately leave the transfer pending until the UI cancels it.
                    let marker = feed.deletingLastPathComponent().appending(path: "requested")
                    try? Data().write(to: marker)
                    queue.asyncAfter(deadline: .now() + 8) { connection.cancel() }
                    return
                }
                guard request.hasPrefix("GET /appcast.xml"), let bytes = try? Data(contentsOf: feed) else {
                    connection.cancel()
                    return
                }
                let header = "HTTP/1.1 200 OK\r\nContent-Type: application/xml\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(header.utf8) + bytes, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: queue)
        precondition(ready.wait(timeout: .now() + 5) == .success)
        return listener
    }

    @discardableResult
    private static func run(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        precondition(process.terminationStatus == 0, "Failed to run \(process.executableURL!.lastPathComponent)")
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static var visible: [NSWindow] {
        NSApp.windows.filter { $0.isVisible && $0.identifier?.rawValue == "OhMyShot.softwareUpdate" }
    }

    private static func button(_ title: String) -> NSButton {
        func find(_ view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == title, !button.isHiddenOrHasHiddenAncestor { return button }
            for child in view.subviews {
                if let button = find(child) { return button }
            }
            return nil
        }
        precondition(visible.count == 1)
        guard let control = find(visible[0].contentView!) else { preconditionFailure("Missing \(title)") }
        return control
    }

    /// Exercising a hidden AppKit button with mouse tracking can stop the command-line
    /// run loop before the next await. Deliver the enabled control's real target/action.
    private static func press(_ control: NSButton) {
        precondition(control.isEnabled && control.sendAction(control.action, to: control.target))
    }

    private static func exerciseOffer() async throws {
        let feed = URL(string: Bundle.main.infoDictionary!["SUFeedURL"] as! String)!
        precondition(feed.host == "127.0.0.1")
        let controller = UpdateController(feedOverride: feed, alwaysGentle: false)
        var busy = true
        controller.canPresentReminder = { !busy }
        precondition(controller.start())
        controller.checkInBackground(skippingRecent: false)
        for _ in 0..<150 {
            if controller.status.waiting != nil && controller.status.canCheck { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(controller.status.waiting == "1.1" && controller.status.canCheck)
        precondition(visible.isEmpty && NSApp.modalWindow == nil)
        busy = false
        controller.presentReminderIfNeeded()
        controller.presentReminderIfNeeded()
        precondition(visible.count == 1 && NSApp.modalWindow == nil && !visible[0].isKeyWindow)
        let original = visible[0]
        let collapsed = original.frame.size
        let notes = button("Release Notes")
        press(notes)
        precondition(visible.first === original && original.frame.width == collapsed.width)
        let extraHeight = original.frame.height - collapsed.height
        precondition(extraHeight > 0 && extraHeight < 120, "The one-line release should fit without an empty scroll area")
        press(notes)
        precondition(original.frame.size == collapsed)
        press(notes)
        // The old path restarted discovery here. It either dropped the click
        // while the first session was busy or showed a second install prompt.
        let requested = Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "requested")
        precondition(!FileManager.default.fileExists(atPath: requested.path))
        press(button("Download Update"))
        for _ in 0..<150 {
            if FileManager.default.fileExists(atPath: requested.path) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(FileManager.default.fileExists(atPath: requested.path))
        precondition(visible.first === original && controller.status.activity != nil)
        precondition(original.frame.width == collapsed.width && original.frame.height < collapsed.height + extraHeight)
        press(button("Cancel"))
        for _ in 0..<150 {
            if controller.status.activity == nil && controller.status.canCheck { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(visible.isEmpty && controller.status.waiting == "1.1" && controller.status.activity == nil)
        controller.checkInBackground(skippingRecent: false)
        for _ in 0..<150 {
            if !visible.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(visible.count == 1 && NSApp.modalWindow == nil)
        press(button("Remind Me Tomorrow"))
        try await Task.sleep(for: .milliseconds(150))
        precondition(visible.isEmpty && controller.status.waiting == "1.1")
        controller.presentReminderIfNeeded()
        precondition(visible.isEmpty)
    }

    private static func exerciseTransfer() {
        let driver = UpdateUserDriver()
        var cancelled = 0
        driver.showDownloadInitiated { cancelled += 1 }
        driver.showDownloadDidReceiveExpectedContentLength(1_000)
        driver.showDownloadDidReceiveData(ofLength: 500)
        let cancel = button("Cancel")
        press(cancel)
        press(cancel)
        precondition(cancelled == 1 && visible.isEmpty)
        driver.dismissUpdateInstallation()
        driver.showDownloadInitiated { preconditionFailure("Unexpected cancellation") }
        let original = visible.first
        driver.showDownloadDidStartExtractingUpdate()
        driver.showExtractionReceivedProgress(0.5)
        var busy = true
        driver.canPresent = { !busy }
        var choices: [SPUUserUpdateChoice] = []
        driver.showReady { choices.append($0) }
        precondition(visible.first === original && choices.isEmpty)
        precondition(!button("Install and Relaunch").isEnabled && choices.isEmpty)
        busy = false
        driver.presentIfPossible()
        precondition(choices.isEmpty && button("Install and Relaunch").isEnabled)
        busy = true
        press(button("Install and Relaunch"))
        precondition(!button("Install and Relaunch").isEnabled && choices.isEmpty)
        busy = false
        driver.presentIfPossible()
        press(button("Install and Relaunch"))
        precondition(choices == [.install])
        driver.dismissUpdateInstallation()
        driver.showReady { choices.append($0) }
        press(button("Install on Quit"))
        precondition(choices == [.install, .dismiss] && visible.isEmpty)
        driver.dismissUpdateInstallation()
    }
}
