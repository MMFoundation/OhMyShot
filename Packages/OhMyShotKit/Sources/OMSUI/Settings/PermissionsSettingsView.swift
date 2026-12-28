import AppKit
import Foundation
import OMSCore
import SwiftUI

struct PermissionsSettingsView: View {
    let permissions: PermissionCenter
    let relaunch: () -> Void

    var body: some View {
        SettingsPane {
            SettingsHeading(title: SettingsSections.devices, first: true)
            ForEach([Permission.screenRecording, .microphone, .camera]) { permission in
                PermissionRow(permission: permission, permissions: permissions, relaunch: relaunch)
            }
            SettingsHeading(title: SettingsSections.keyboard)
            ForEach([Permission.accessibility, .inputMonitoring]) { permission in
                PermissionRow(permission: permission, permissions: permissions, relaunch: relaunch)
            }
        }
        .onAppear {
            permissions.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if (note.object as? NSWindow)?.frameAutosaveName == "Settings" {
                permissions.refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
        }
    }
}

/// For the permissions without an explicit denial, “asked” only means that we should open Settings.
/// A relaunch is a recovery step after a visit, never an alternative to requesting access.
struct PermissionPresentation {
    enum Action { case request, settings, allowed }

    let permission: Permission
    let status: PermissionStatus
    let asked: Bool
    let returned: Bool

    var action: Action {
        switch status {
        case .granted: .allowed
        case .notGranted where !asked: .request
        case .denied, .notGranted: .settings
        }
    }

    var offersRelaunch: Bool {
        returned && status != .denied && action != .request && (permission == .screenRecording || permission == .inputMonitoring)
    }

    var spokenAction: String {
        switch action {
        case .request: permission.allowLabel
        case .settings: permission.openSettingsLabel
        case .allowed: String(localized: "\(permission.title) allowed", bundle: .module)
        }
    }

    var spokenRelaunch: String {
        String(localized: "Relaunch OhMyShot for \(permission.title)", bundle: .module)
    }
}

private struct PermissionRow: View {
    let permission: Permission
    let permissions: PermissionCenter
    let relaunch: () -> Void
    @State private var requesting = false
    @State private var askedHere = false
    @State private var waitingForReturn = false
    @State private var returned = false

    var body: some View {
        let state = PermissionPresentation(
            permission: permission, status: permissions.status(of: permission),
            asked: askedHere || permissions.hasAsked(permission), returned: returned
        )
        SettingsRow(permission.title, help: [HelpTopic(permission.title, Text(permission.purpose))]) {
            VStack(alignment: .leading, spacing: 5) {
                Group {
                    switch state.action {
                    case .allowed:
                        Label {
                            Text("Allowed", bundle: .module)
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                        .foregroundStyle(.secondary)
                    case .request:
                        Button {
                            guard !requesting else { return }
                            requesting = true
                            waitingForReturn = true
                            Task {
                                await permissions.request(permission)
                                askedHere = true
                                requesting = false
                            }
                        } label: {
                            Text("Allow…", bundle: .module)
                        }
                        .disabled(requesting)
                    case .settings:
                        Button {
                            waitingForReturn = true
                            permissions.openSystemSettings(for: permission)
                        } label: {
                            Text("Open System Settings", bundle: .module)
                        }
                    }
                }
                .accessibilityLabel(Text(verbatim: state.spokenAction))
                if state.offersRelaunch {
                    Text("If you’ve enabled access but it still doesn’t work, relaunch OhMyShot.", bundle: .module)
                        .foregroundStyle(.secondary)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(action: relaunch) { Text("Relaunch Now", bundle: .module) }
                        .buttonStyle(.link)
                        .accessibilityLabel(Text(verbatim: state.spokenRelaunch))
                    if permission == .screenRecording, state.action != .allowed {
                        Text("If OhMyShot is already enabled in System Settings after an update, select it there, click − to remove it, then add it again and relaunch.", bundle: .module)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: 340, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if waitingForReturn {
                    waitingForReturn = false
                    returned = true
                }
            }
        }
    }
}

extension Permission {
    var allowLabel: String { String(localized: "Allow \(title)", bundle: .module) }
    var openSettingsLabel: String { String(localized: "Open System Settings for \(title)", bundle: .module) }

    var title: String {
        switch self {
        case .screenRecording: String(localized: "Screen Recording", bundle: .module)
        case .microphone: String(localized: "Microphone", bundle: .module)
        case .camera: String(localized: "Camera", bundle: .module)
        case .accessibility: String(localized: "Accessibility", bundle: .module)
        case .inputMonitoring: String(localized: "Input Monitoring", bundle: .module)
        }
    }

    /// Why OhMyShot asks for it, and what is left out without it: the row's help popover.
    var purpose: String {
        switch self {
        case .screenRecording: String(localized: "Needed for everything OhMyShot captures: screenshots, scrolling captures, and screen recordings. macOS applies it after a relaunch.", bundle: .module)
        case .microphone: String(localized: "Adds your voice to screen recordings. Without microphone access, screen recordings include audio only if Computer Audio is on.", bundle: .module)
        case .camera: String(localized: "Shows your camera in a bubble while you record, and keeps it as a movie of its own for Studio. Without it, recordings have no camera.", bundle: .module)
        case .accessibility: String(localized: "Lets Auto-scroll scroll the page for you during a scrolling capture, and lets Capture Text read the text an app shows instead of recognizing it in the picture. Without it, you scroll yourself and text is recognized from the picture.", bundle: .module)
        case .inputMonitoring: String(localized: "Shows the keys you press in screen recordings with Show Keystrokes, and keeps them so Studio can show them afterwards. Without it, no keys are shown or kept.", bundle: .module)
        }
    }
}
