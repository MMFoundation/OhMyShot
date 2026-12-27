import AppKit
import Foundation
import OMSCore
import OMSStudio
import OMSStudioUI

/// Connects the embedded `ohmyshot-mcp` server to live Studio windows and Capture History while Settings › Automation
/// › Enable local MCP server is on, through a `StudioMCPListener` on the local user-only Unix domain socket
/// (`~/Library/Application Support/<bundle-id>/mcp.sock`).
///
/// Zero background threads, timers, or wakeups when disabled (`settings.mcpEnabled == false`), and event-driven
/// `DispatchSource` accept I/O with 0.0% idle CPU when enabled. Turning it off and on again, however quickly, stops
/// one listener and makes another.
final class StudioMCPBridge: StudioMCPHost {
    private let recordings: RecordingCoordinator
    private let history: HistoryStore
    private let socketURL: URL
    private var listener: StudioMCPListener?

    init(recordings: RecordingCoordinator, history: HistoryStore, bundleIdentifier: String = AppIdentity.bundleIdentifier) {
        self.recordings = recordings
        self.history = history
        self.socketURL = StudioMCPPaths.socketURL(bundleIdentifier: bundleIdentifier)
    }

    func start() {
        guard listener == nil else { return }
        listener = StudioMCPListener(socketURL: socketURL, host: self)
    }

    func stop() {
        listener?.stop()
        listener = nil
    }

    // MARK: StudioMCPHost

    func listProjects() -> [StudioMCPProjectSummary] {
        let openIDs = Set(recordings.studioWindows.keys)
        var results: [StudioMCPProjectSummary] = []
        for entry in history.items() where entry.kind == .recording {
            // Studio films movies again: a GIF and sound alone have nothing for it.
            let media = CaptureMedia(recordingAt: history.fileURL(for: entry))
            if media == .gif || media == .audio { continue }
            results.append(StudioMCPProjectSummary(
                id: entry.id.uuidString,
                title: (entry.fileName as NSString).deletingPathExtension,
                duration: entry.duration ?? 0,
                pixelWidth: entry.pixelWidth,
                pixelHeight: entry.pixelHeight,
                isOpenInStudio: openIDs.contains(entry.id),
                hasStudioProject: history.hasStudioProject(entry),
                filePath: recordings.canDeliverRecording(id: entry.id, at: history.fileURL(for: entry), notify: false)
                    ? history.fileURL(for: entry).path(percentEncoded: false) : nil
            ))
        }
        return results
    }

    func activeDocument(projectID: String?) -> (id: String, document: StudioDocument)? {
        if let projectID {
            guard let uuid = UUID(uuidString: projectID), let controller = recordings.studioWindows[uuid] else { return nil }
            return (uuid.uuidString, controller.studio)
        }
        // Prefer the key/frontmost Studio window when no explicit ID is given.
        if let keyWindow = NSApp.keyWindow,
           let matched = recordings.studioWindows.first(where: { $0.value.window === keyWindow }) {
            return (matched.key.uuidString, matched.value.studio)
        }
        if let any = recordings.studioWindows.first {
            return (any.key.uuidString, any.value.studio)
        }
        return nil
    }

    func openProjectID(at folder: URL) -> String? {
        let resolved = folder.resolvingSymlinksInPath()
        return recordings.studioWindows.first {
            AtomicFileCopy.isSameFile($0.value.studio.folder.resolvingSymlinksInPath(), resolved)
        }?.key.uuidString
    }

    func managesHistoryFile(at url: URL) -> Bool {
        // Closed recordings and projects with pending masks may have no path in list_projects.
        // A movie in this directory must be published with its History record and export marker.
        let directory = history.directory.resolvingSymlinksInPath()
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        var relationship = FileManager.URLRelationship.other
        do {
            try FileManager.default.getRelationship(&relationship, ofDirectoryAt: directory, toItemAt: parent)
            return relationship != .other
        } catch {
            return parent.pathComponents.starts(with: directory.pathComponents)
        }
    }

    func openInStudio(projectID: String?, filePath: String?) async throws -> (id: String, document: StudioDocument) {
        if let projectID {
            guard filePath == nil, let uuid = UUID(uuidString: projectID) else {
                throw NSError(domain: "StudioMCP", code: 400, userInfo: [NSLocalizedDescriptionKey: "Provide a valid project_id or file_path, not both."])
            }
            if let existing = recordings.studioWindows[uuid] {
                existing.show()
                return (uuid.uuidString, existing.studio)
            }
            guard let entry = history.item(id: uuid) else {
                throw NSError(domain: "StudioMCP", code: 404, userInfo: [NSLocalizedDescriptionKey: "Recording \(projectID) not found in Capture History."])
            }
            if history.hasStudioProject(entry) {
                await recordings.openStudio(entry, shows: true)
            } else {
                await recordings.openRecordingInTimelineEditor(id: uuid)
            }
            if let controller = recordings.studioWindows[uuid] {
                return (uuid.uuidString, controller.studio)
            }
            throw NSError(domain: "StudioMCP", code: 500, userInfo: [NSLocalizedDescriptionKey: "Could not open Studio window for \(projectID)."])
        }

        if let filePath, !filePath.isEmpty {
            let url = URL(filePath: filePath)
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
                throw NSError(domain: "StudioMCP", code: 404, userInfo: [NSLocalizedDescriptionKey: "File not found: \(filePath)"])
            }
            let openedID = url.pathExtension.lowercased() == StudioPackage.fileExtension
                ? await recordings.importStudioPackage(at: url)
                : await recordings.openExternalVideoInTimelineEditor(at: url)
            if let id = openedID, let controller = recordings.studioWindows[id] {
                return (id.uuidString, controller.studio)
            }
            throw NSError(domain: "StudioMCP", code: 500, userInfo: [NSLocalizedDescriptionKey: "Could not open \(filePath) in Studio."])
        }

        throw NSError(domain: "StudioMCP", code: 400, userInfo: [NSLocalizedDescriptionKey: "Provide either 'project_id' or 'file_path'."])
    }
}
