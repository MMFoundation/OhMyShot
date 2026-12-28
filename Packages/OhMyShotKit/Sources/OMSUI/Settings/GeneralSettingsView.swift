import AppKit
import Foundation
import OMSCore
import OSLog
import SwiftUI

/// A failed request remains actionable until the requested status is reached, including through System Settings.
struct LoginItemSetting {
    private(set) var enabled = false
    private(set) var failure: (requested: Bool, message: String)?

    mutating func refresh(_ enabled: Bool) {
        self.enabled = enabled
        if failure?.requested == enabled { failure = nil }
    }

    mutating func failed(toEnable requested: Bool, message: String, actual: Bool) {
        failure = (requested, message)
        refresh(actual)
    }
}

/// Settings › General: the app itself, the folder captures are saved to, and how long captures are kept.
struct GeneralSettingsView: View {
    @Bindable var settings: SettingsStore
    let openHistory: () -> Void
    var showOnboarding: () -> Void = {}
    let retention: RetentionSelection
    /// The updater's state, in builds that look for updates.
    let updates: UpdateStatus?
    /// Additional cleanup (such as resetting the automatic screenshot background preset) after `resetToDefaults()`.
    var onReset: (() -> Void)? = nil
    /// The menu bar launcher's items, for Customize…; nil leaves the button out.
    var launcherTiles: (() -> LauncherTileChoices)? = nil
    @Environment(SettingsSearchTarget.self) private var searchTarget: SettingsSearchTarget?
    @State private var customizesTiles = false
    @State private var loginItem = LoginItemSetting()
    @State private var language = AppLanguage.chosen ?? ""
    @State private var confirmsReset = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private func changeLoginItem(_ enabled: Bool) {
        do {
            if enabled != LoginItem.isEnabled { try LoginItem.setEnabled(enabled) }
            loginItem.refresh(enabled)
        } catch {
            Log.app.error("Launch at login couldn’t be turned \(enabled ? "on" : "off", privacy: .public): \(error.localizedDescription, privacy: .public)")
            loginItem.failed(toEnable: enabled, message: error.localizedDescription, actual: LoginItem.isEnabled)
        }
    }

    var body: some View {
        SettingsPane {
            SettingsHeading(title: SettingsSections.startup, first: true)
            SettingsRow(String(localized: "Language", bundle: .module), help: help) {
                VStack(alignment: .leading, spacing: 4) {
                    Picker(selection: $language) {
                        Text("System default", bundle: .module).tag("")
                        Divider()
                        ForEach(AppLanguage.available, id: \.self) { code in
                            Text(verbatim: AppLanguage.displayName(code)).tag(code)
                        }
                    } label: {
                        Text("Language", bundle: .module)
                    }
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: language) { _, code in
                        AppLanguage.chosen = code.isEmpty ? nil : code
                    }
                    if (language.isEmpty ? nil : language) != AppLanguage.atLaunch {
                        HStack(spacing: 8) {
                            Text("The new language shows after OhMyShot relaunches.", bundle: .module)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Button {
                                Relauncher.relaunch()
                            } label: {
                                Text("Relaunch Now", bundle: .module)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
            SettingsRow(String(localized: "Startup", bundle: .module)) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: Binding(get: { loginItem.enabled }, set: { changeLoginItem($0) })) {
                        Text("Launch at login", bundle: .module)
                    }
                    .onAppear { loginItem.refresh(LoginItem.isEnabled) }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        loginItem.refresh(LoginItem.isEnabled)
                    }
                    if let loginItemError = loginItem.failure?.message {
                        // What went wrong in the app's words, the system's own reason on the pointer, and where to do it.
                        SettingsWarning(Text("Couldn’t change Launch at login. You can turn OhMyShot on or off in System Settings.", bundle: .module))
                            .help(loginItemError)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            LoginItem.openSettings()
                        } label: {
                            Text("Open System Settings", bundle: .module)
                        }
                    }
                }
            }
            if let updates {
                UpdatesRow(settings: settings, updates: updates)
            }

            SettingsHeading(title: SettingsSections.appearance)
            SettingsRow(String(localized: "Menu bar", bundle: .module), help: interfaceHelp) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Toggle(isOn: $settings.showMenuBarIcon) {
                            Text("Show icon", bundle: .module)
                        }
                        if let launcherTiles {
                            Button {
                                customizesTiles = true
                            } label: {
                                Text("Customize…", bundle: .module)
                            }
                            .sheet(isPresented: $customizesTiles) {
                                LauncherTilesSheet(settings: settings, choices: launcherTiles())
                            }
                        }
                    }
                    HStack(spacing: 8) {
                        Text("Layout", bundle: .module)
                            .foregroundStyle(.secondary)
                        Picker(selection: $settings.menuBarStyle) {
                            Text("Cards", bundle: .module).tag(MenuBarStyle.cards)
                            Text("Compact List", bundle: .module).tag(MenuBarStyle.compactList)
                            Text("Native Menu", bundle: .module).tag(MenuBarStyle.nativeMenu)
                        } label: {
                            Text("Menu bar layout", bundle: .module)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            }
            if SettingsWindowGlass.isAvailable {
                SettingsRow(String(localized: "Appearance", bundle: .module)) {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(isOn: $settings.settingsWindowUsesGlass) {
                            Text("Liquid Glass background", bundle: .module)
                        }
                        if settings.settingsWindowUsesGlass, reduceTransparency || contrast == .increased {
                            Text("Reduce Transparency or Increase Contrast is on, so this window stays opaque.", bundle: .module)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            SettingsRow(String(localized: "Sound", bundle: .module)) {
                Toggle(isOn: $settings.playSounds) {
                    Text("Play sounds", bundle: .module)
                }
            }

            SettingsHeading(title: SettingsSections.files)

            SaveFolderRow(settings: settings, help: [
                HelpTopic(String(localized: "Save to", bundle: .module), Text("Screenshots, recordings, and text you save go to this folder.", bundle: .module)),
                HelpTopic(String(localized: "Delete captures immediately", bundle: .module), Text("Permanently deletes captures. Quick Access allows Undo only if a delay is set. History allows Undo for one capture and asks for confirmation for a batch. Deleting from a card also removes its own unchanged saved copy.", bundle: .module)),
            ])
            SettingsRow(String(localized: "Keep captures", bundle: .module)) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Picker(selection: retention.binding) {
                            ForEach(HistoryRetention.allCases, id: \.self) { retention in
                                Text(retention.title).tag(retention)
                            }
                        } label: {
                            Text("Keep captures", bundle: .module)
                        }
                        .labelsHidden()
                        .fixedSize()
                        Button(action: openHistory) {
                            Text("Open Capture History", bundle: .module)
                        }
                    }
                    if settings.historyRetention == .forever {
                        SettingsWarning(HistoryRetention.foreverNotice)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            SettingsRow(String(localized: "Deleting", bundle: .module)) {
                Toggle(isOn: $settings.deletesCapturesImmediately) {
                    Text("Delete captures immediately", bundle: .module)
                }
            }

            SettingsHeading(title: SettingsSections.privacy)

            SettingsRow(String(localized: "Usage Data", bundle: .module), help: [
                HelpTopic(
                    String(localized: "Send optional usage data", bundle: .module),
                    Text("Counts of the features you start each UTC day, how you start them, and what comes of them go to OhMyShot with a few settings, the app and macOS versions, the chip, how many displays, the app’s language, roughly how long OhMyShot has been installed, and how many of the past 28 days it was used, under a random ID that changes each UTC day. Captured content, recognized text, and file names stay out of these reports. Turning this off clears reports waiting to send.", bundle: .module)
                )
            ]) {
                Toggle(isOn: $settings.sendsUsageData) {
                    Text("Send optional usage data", bundle: .module)
                }
            }

            SettingsRow(String(localized: "Getting Started", bundle: .module)) {
                Button(action: showOnboarding) {
                    Text("Show the Getting Started Guide…", bundle: .module)
                }
            }
            SettingsRow(String(localized: "Reset", bundle: .module)) {
                Button(role: .destructive) {
                    confirmsReset = true
                } label: {
                    Text("Reset to Default Settings…", bundle: .module)
                }
            }
        }
        .confirmingRetentionChange(retention)
        .onChange(of: searchTarget?.menuBarCustomizeRequest ?? 0, initial: true) { _, request in
            if request > 0, launcherTiles != nil {
                customizesTiles = true
                searchTarget?.menuBarCustomizeRequest = 0
            }
        }
        .confirmationDialog(
            Text("Reset all settings to their defaults?", bundle: .module),
            isPresented: $confirmsReset,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                settings.resetToDefaults()
                onReset?()
            } label: {
                Text("Reset", bundle: .module)
            }
        } message: {
            Text(verbatim: Self.resetMessage(stoppingReplay: settings.replayEnabled))
        }
    }

    static func resetMessage(stoppingReplay: Bool) -> String {
        let details = String(localized: "Every choice in Settings goes back to how it was when OhMyShot was installed. Your shortcuts, upload destinations, cloud reading, language, usage data choice, approved apps, and capture history stay as they are.", bundle: .module)
        guard stoppingReplay else { return details }
        let warning = String(localized: "This change will clear the replay buffer. Cancel and save a clip first to keep the current footage.", bundle: .module)
        return warning + "\n\n" + details
    }

    /// What the first group explains.
    private var help: [HelpTopic] {
        var topics = [HelpTopic(String(localized: "Language", bundle: .module), Text("OhMyShot can show itself in a language other than the system’s. Missing your language? Translations are welcome on GitHub.", bundle: .module))]
        if updates != nil { topics.append(UpdatesRow.help) }
        return topics
    }

    private var interfaceHelp: [HelpTopic] {
        var topics = [HelpTopic]()
        topics.append(HelpTopic(String(localized: "Show icon", bundle: .module), Text("With the icon hidden, open OhMyShot again from Finder or Spotlight to come back here.", bundle: .module)))
        if SettingsWindowGlass.isAvailable {
            topics.append(HelpTopic(String(localized: "Liquid Glass background", bundle: .module), Text("The Settings window shows what’s behind it through Liquid Glass, as the capture menu in the menu bar does. It stays opaque while Reduce Transparency or Increase Contrast is on in System Settings › Accessibility › Display.", bundle: .module)))
        }
        return topics
    }
}

/// Save to: the folder screenshots, recordings, and text are saved to, its path middle-truncated and Choose… beside it.
/// It is in General because every kind of capture shares it.
struct SaveFolderRow: View {
    @Bindable var settings: SettingsStore
    /// What the group the row heads explains.
    var help: [HelpTopic] = []

    var body: some View {
        SettingsRow(String(localized: "Save to", bundle: .module), help: help) {
            HStack(spacing: 8) {
                Text(path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 220, alignment: .leading)
                    .fixedSize()
                    .help(path)
                Button {
                    choose()
                } label: {
                    Text("Choose…", bundle: .module)
                }
            }
        }
    }

    /// The folder's path, with the home folder as ~.
    private var path: String {
        Self.displayPath(settings.exportDirectory, home: NSHomeDirectory())
    }

    static func displayPath(_ directory: URL, home: String) -> String {
        var path = directory.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        var home = home
        if home.count > 1, home.hasSuffix("/") { home.removeLast() }
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.exportDirectory
        panel.prompt = String(localized: "Choose", bundle: .module)
        if panel.runModal() == .OK, let url = panel.url {
            settings.exportDirectory = url
        }
    }
}
