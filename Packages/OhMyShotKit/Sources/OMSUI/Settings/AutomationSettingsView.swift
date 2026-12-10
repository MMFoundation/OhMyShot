import AppKit
import Foundation
import Observation
import OMSCore
import SwiftUI

/// Session-scoped list of callers refused during this run, shared between `AutomationController` and Settings so
/// users can unblock or approve a refused app without relaunching OhMyShot.
@MainActor
@Observable
public final class AutomationDeniedStore {
    public static let shared = AutomationDeniedStore()
    public private(set) var callers: [String] = []
    @ObservationIgnored public var onRemove: ((String) -> Void)?
    @ObservationIgnored public var onClear: (() -> Void)?

    public init() {}

    public func recordDenied(_ identifier: String) {
        guard !callers.contains(identifier) else { return }
        callers.append(identifier)
    }

    public func remove(_ identifier: String) {
        callers.removeAll { $0 == identifier }
        onRemove?(identifier)
    }

    public func clear() {
        callers.removeAll()
        onClear?()
    }
}

struct AutomationSettingsView: View {
    @Bindable var settings: SettingsStore
    let urlScheme: String
    var deniedStore: AutomationDeniedStore = .shared
    @State private var confirmsCommandLineAccess = false
    @State private var copiedSnippet: String?

    var body: some View {
        SettingsPane {
            SettingsRow(String(localized: "URL scheme", bundle: .module), help: [
                HelpTopic(String(localized: "Allow other apps to control OhMyShot", bundle: .module), Text("Apps and scripts send commands such as \(urlScheme)://capture-area, with the same names and parameters as CleanShot X. Each app needs your approval the first time.", bundle: .module)),
            ]) {
                Toggle(isOn: $settings.automationEnabled) {
                    Text("Allow other apps to control OhMyShot", bundle: .module)
                }
            }
            SettingsRow(String(localized: "Approved apps", bundle: .module)) {
                if settings.approvedAutomationCallers.isEmpty {
                    Text("None yet", bundle: .module)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(settings.approvedAutomationCallers, id: \.self) { identifier in
                            HStack(spacing: 8) {
                                Text(Self.displayName(for: identifier))
                                    .help(identifier)
                                Button {
                                    settings.approvedAutomationCallers.removeAll { $0 == identifier }
                                } label: {
                                    Text("Remove", bundle: .module)
                                }
                                .controlSize(.small)
                                .accessibilityLabel(String(localized: "Remove approval for \(Self.displayName(for: identifier))", bundle: .module))
                            }
                        }
                    }
                }
            }
            SettingsRow(String(localized: "Blocked apps", bundle: .module)) {
                if deniedStore.callers.isEmpty {
                    Text("None", bundle: .module)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(deniedStore.callers, id: \.self) { identifier in
                            HStack(spacing: 8) {
                                Text(Self.displayName(for: identifier))
                                    .help(identifier)
                                Button {
                                    if identifier == AutomationCaller.commandLine.identifier {
                                        confirmsCommandLineAccess = true
                                    } else {
                                        approve(identifier)
                                    }
                                } label: {
                                    Text("Allow", bundle: .module)
                                }
                                .controlSize(.small)
                                .accessibilityLabel(String(localized: "Allow \(Self.displayName(for: identifier))", bundle: .module))
                                Button {
                                    deniedStore.remove(identifier)
                                } label: {
                                    Text("Clear", bundle: .module)
                                }
                                .controlSize(.small)
                                .accessibilityLabel(String(localized: "Clear \(Self.displayName(for: identifier)) from blocked apps", bundle: .module))
                            }
                        }
                        if deniedStore.callers.count > 1 {
                            Button {
                                deniedStore.clear()
                            } label: {
                                Text("Clear All", bundle: .module)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
            SettingsDivider()

            SettingsRow(String(localized: "AI video editing (MCP)", bundle: .module), help: [
                HelpTopic(String(localized: "Enable local MCP server", bundle: .module), Text("Exposes OhMyShot’s Studio timeline editor over a local user-only Model Context Protocol (MCP) server so AI coding tools like Claude Code, Codex, and Cursor can inspect clicks and pauses, render preview frames, add zooms up to 10×, cut, split, add titles, and export videos. Every batch edit stays a single Undo step. Off by default with zero background activity.", bundle: .module)),
            ]) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(isOn: $settings.mcpEnabled) {
                        Text("Enable local MCP server", bundle: .module)
                    }
                    Text("Lets Claude Code, Codex, and Cursor edit open Studio projects locally on this Mac.", bundle: .module)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: Self.mcpBinaryPath)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        HStack(spacing: 6) {
                            Text("Copy setup:", bundle: .module)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            copySnippetButton(
                                id: "claude",
                                title: "Claude Code",
                                accessibilityLabel: String(localized: "Copy Claude Code Setup", bundle: .module),
                                snippet: Self.claudeCodeCommand
                            )
                            copySnippetButton(
                                id: "codex",
                                title: "Codex",
                                accessibilityLabel: String(localized: "Copy Codex Setup", bundle: .module),
                                snippet: Self.codexCommand
                            )
                            copySnippetButton(
                                id: "cursor",
                                title: "Cursor",
                                accessibilityLabel: String(localized: "Copy Cursor Config", bundle: .module),
                                snippet: Self.cursorConfigJSON
                            )
                        }
                    }
                }
            }
        }
        .alert(String(localized: "Allow all command-line tools?", bundle: .module), isPresented: $confirmsCommandLineAccess) {
            Button(role: .cancel) { } label: { Text(String(localized: "Don’t Allow", bundle: .module)) }
            Button { approve(AutomationCaller.commandLine.identifier) } label: {
                Text(String(localized: "Allow All Command-line Tools", bundle: .module))
            }
        } message: {
            Text(String(localized: "This approves every script and command-line tool that sends OhMyShot commands, not just the last request. They can take screenshots, open files, and upload captures to your configured storage. You can remove this approval in Settings › Automation.", bundle: .module))
        }
    }

    @ViewBuilder
    private func copySnippetButton(id: String, title: String, accessibilityLabel: String, snippet: String) -> some View {
        let isCopied = copiedSnippet == id
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(snippet, forType: .string)
            copiedSnippet = id
            Task {
                try? await Task.sleep(for: .seconds(1.8))
                if copiedSnippet == id { copiedSnippet = nil }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10))
                Text(verbatim: isCopied ? String(localized: "Copied", bundle: .module) : title)
            }
        }
        .fixedSize()
        .controlSize(.small)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
    }

    static var mcpBinaryPath: String {
        if let dir = Bundle.main.executableURL?.deletingLastPathComponent() {
            let candidate = dir.appending(path: "ohmyshot-mcp").path(percentEncoded: false)
            if FileManager.default.fileExists(atPath: candidate) { return candidate }
        }
        return "/Applications/OhMyShot.app/Contents/MacOS/ohmyshot-mcp"
    }

    static var claudeCodeCommand: String {
        "claude mcp add ohmyshot -- \"\(mcpBinaryPath)\""
    }

    static var codexCommand: String {
        "codex mcp add ohmyshot -- \"\(mcpBinaryPath)\""
    }

    static var cursorConfigJSON: String {
        """
        {
          "mcpServers": {
            "ohmyshot": {
              "command": "\(mcpBinaryPath)"
            }
          }
        }
        """
    }

    private func approve(_ identifier: String) {
        if !settings.approvedAutomationCallers.contains(identifier) {
            settings.approvedAutomationCallers.append(identifier)
        }
        deniedStore.remove(identifier)
    }

    /// The app's name for a bundle identifier.
    private static func displayName(for identifier: String) -> String {
        if identifier == AutomationCaller.commandLine.identifier {
            return String(localized: "Command-line tools", bundle: .module)
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
            return identifier
        }
        return FileManager.default.displayName(atPath: url.path(percentEncoded: false))
    }
}
