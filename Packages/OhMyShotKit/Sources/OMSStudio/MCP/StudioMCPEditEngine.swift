import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import OMSMedia
import UniformTypeIdentifiers

/// Summary of an OhMyShot Studio or recording entry returned by `list_projects`.
public nonisolated struct StudioMCPProjectSummary: Equatable, Sendable {
    public var id: String
    public var title: String
    public var duration: Double
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var isOpenInStudio: Bool
    public var hasStudioProject: Bool
    public var filePath: String?

    public init(
        id: String, title: String, duration: Double, pixelWidth: Int, pixelHeight: Int,
        isOpenInStudio: Bool, hasStudioProject: Bool, filePath: String? = nil
    ) {
        self.id = id
        self.title = title
        self.duration = duration
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isOpenInStudio = isOpenInStudio
        self.hasStudioProject = hasStudioProject
        self.filePath = filePath
    }

    public var jsonValue: MCPJSONValue {
        var obj: [String: MCPJSONValue] = [
            "id": .string(id),
            "title": .string(title),
            "duration": .double(duration),
            "pixel_width": .int(pixelWidth),
            "pixel_height": .int(pixelHeight),
            "is_open_in_studio": .bool(isOpenInStudio),
            "has_studio_project": .bool(hasStudioProject),
        ]
        if let filePath { obj["file_path"] = .string(filePath) }
        return .object(obj)
    }
}

/// Live host interface bridged by the running OhMyShot app (`StudioMCPBridge`). Sendable, as `StudioMCPListener`
/// keeps it on its own queue and answers each request with it on the main actor.
@MainActor
public protocol StudioMCPHost: AnyObject, Sendable {
    func listProjects() -> [StudioMCPProjectSummary]
    func activeDocument(projectID: String?) -> (id: String, document: StudioDocument)?
    func openInStudio(projectID: String?, filePath: String?) async throws -> (id: String, document: StudioDocument)
}

/// Executes MCP protocol requests and structured Studio timeline edits against either a live
/// `StudioDocument` (with full single-step Undo) or a standalone `.omsstudio` package on disk.
public enum StudioMCPEditEngine {
    /// Complete MCP tool catalog exposed to Claude Code, Codex, and Cursor.
    public nonisolated static let tools: [MCPToolDefinition] = [
        MCPToolDefinition(
            name: "list_projects",
            description: "List open OhMyShot Studio projects and recent recordings in Capture History.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([:]),
            ])
        ),
        MCPToolDefinition(
            name: "open_in_studio",
            description: "Open a recording by project_id or an external video file by file_path in OhMyShot's Studio timeline editor.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "project_id": .object(["type": .string("string"), "description": .string("UUID of a recording from list_projects")]),
                    "file_path": .object(["type": .string("string"), "description": .string("Absolute path to a local video file (.mp4, .mov) or .omsstudio package")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "get_project_state",
            description: "Read the complete timeline state (zooms up to 10x, follow-mouse, cuts, speeds, multi-clip segments, transitions, titles, freeze frames, redactions, audio, framing, color) of the active Studio project or a standalone .omsstudio package.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "project_id": .object(["type": .string("string"), "description": .string("Optional open Studio project UUID (defaults to frontmost/active Studio window)")]),
                    "project_path": .object(["type": .string("string"), "description": .string("Optional path to a standalone .omsstudio package or Studio folder for headless editing")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "get_telemetry",
            description: "Inspect recorded pointer clicks, typing bursts, cursor summary, and detected silent pauses to guide automated zooms, cuts, and titles.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "project_id": .object(["type": .string("string")]),
                    "project_path": .object(["type": .string("string")]),
                    "detect_pauses": .object(["type": .string("boolean"), "description": .string("When true, also analyzes audio for silent pauses (default true)")]),
                    "min_pause_duration": .object(["type": .string("number"), "description": .string("Minimum silence length in seconds (default 0.8)")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "render_frame",
            description: "Render a frame of the current Studio timeline at a given timestamp (seconds) and return it as a PNG image so you can visually inspect zooms, framing, titles, and transitions.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "time": .object(["type": .string("number"), "description": .string("Timestamp in seconds on the timeline")]),
                    "max_side": .object(["type": .string("integer"), "description": .string("Maximum width/height in pixels (default 960, max 1920)")]),
                    "project_id": .object(["type": .string("string")]),
                    "project_path": .object(["type": .string("string")]),
                ]),
                "required": .array([.string("time")]),
            ])
        ),
        MCPToolDefinition(
            name: "apply_edits",
            description: "Apply a batch of timeline edits (zooms up to 10x, follow-mouse, sharp text zoom, cuts, trims, speeds, split/reorder/duplicate/delete clips, crossfade/fade-to-black transitions, titles, freeze frames, background, frame, audio, color) in a single undoable action.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "label": .object(["type": .string("string"), "description": .string("Short undo action name shown in Edit › Undo (default 'AI Edit')")]),
                    "project_id": .object(["type": .string("string")]),
                    "project_path": .object(["type": .string("string")]),
                    "operations": .object([
                        "type": .string("array"),
                        "description": .string("Ordered list of edit operations. Each object requires 'op': add_zoom, update_zoom, remove_zoom, clear_zooms, add_cut, restore_cut, trim_start, trim_end, add_speed, remove_speed, split_clip, move_clip, duplicate_clip, delete_clip, update_clip, add_title, update_title, remove_title, add_freeze_frame, remove_freeze_frame, set_camera_options, set_frame, set_audio, set_color."),
                        "items": .object(["type": .string("object")]),
                    ]),
                ]),
                "required": .array([.string("operations")]),
            ])
        ),
        MCPToolDefinition(
            name: "remove_pauses",
            description: "Automatically detect and cut long silent pauses from the project's audio track in a single undoable step.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "min_duration": .object(["type": .string("number"), "description": .string("Minimum silence length in seconds (default 0.8)")]),
                    "threshold_db": .object(["type": .string("number"), "description": .string("RMS dBFS threshold (default -40)")]),
                    "padding": .object(["type": .string("number"), "description": .string("Breathing room kept on each side in seconds (default 0.12)")]),
                    "project_id": .object(["type": .string("string")]),
                    "project_path": .object(["type": .string("string")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "undo",
            description: "Undo the last edit step in the active Studio window.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "project_id": .object(["type": .string("string")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "redo",
            description: "Redo the last undone edit step in the active Studio window.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "project_id": .object(["type": .string("string")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "export_video",
            description: "Render and export the Studio timeline to an MP4 file on disk.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "output_path": .object(["type": .string("string"), "description": .string("Absolute destination path ending in .mp4")]),
                    "project_id": .object(["type": .string("string")]),
                    "project_path": .object(["type": .string("string")]),
                ]),
                "required": .array([.string("output_path")]),
            ])
        ),
    ]

    /// Handles a single MCP JSON-RPC 2.0 request. Returns `nil` for notifications (no `id`).
    public static func handle(
        _ request: MCPRequest,
        host: (any StudioMCPHost)? = nil
    ) async -> MCPResponse? {
        // Notifications have no `id` and expect no reply per JSON-RPC 2.0.
        guard let id = request.id else {
            return nil
        }
        switch request.method {
        case "initialize":
            return MCPResponse(id: id, result: .object([
                "protocolVersion": .string(StudioMCPPaths.protocolVersion),
                "capabilities": .object([
                    "tools": .object(["listChanged": .bool(false)]),
                ]),
                "serverInfo": .object([
                    "name": .string(StudioMCPPaths.serverName),
                    "version": .string(StudioMCPPaths.serverVersion),
                ]),
            ]))
        case "ping":
            return MCPResponse(id: id, result: .object([:]))
        case "tools/list":
            return MCPResponse(id: id, result: .object([
                "tools": .array(tools.map(\.jsonValue)),
            ]))
        case "tools/call":
            guard let name = request.params?["name"]?.stringValue else {
                return MCPResponse(id: id, error: .invalidParams("Missing tool name"))
            }
            let args = request.params?["arguments"]?.objectValue ?? [:]
            let result = await callTool(name: name, arguments: args, host: host)
            return MCPResponse(id: id, result: result.jsonValue)
        default:
            return MCPResponse(id: id, error: .methodNotFound(request.method))
        }
    }

    // MARK: Tool Dispatch

    public static func callTool(
        name: String,
        arguments: [String: MCPJSONValue],
        host: (any StudioMCPHost)?
    ) async -> MCPToolResult {
        switch name {
        case "list_projects":
            guard let host else {
                return .text("OhMyShot is not running or MCP live bridge is disabled. Pass project_path to a .omsstudio package for headless editing, or enable Settings › Automation › Local MCP Server.", isError: true)
            }
            let items = host.listProjects()
            return .json(.object([
                "projects": .array(items.map(\.jsonValue)),
                "count": .int(items.count),
            ]))

        case "open_in_studio":
            guard let host else {
                return .text("open_in_studio requires OhMyShot to be running with MCP enabled in Settings › Automation.", isError: true)
            }
            let projectID = arguments["project_id"]?.stringValue
            let filePath = arguments["file_path"]?.stringValue
            do {
                let opened = try await host.openInStudio(projectID: projectID, filePath: filePath)
                return .json(.object([
                    "project_id": .string(opened.id),
                    "state": projectStateJSON(document: opened.document, projectID: opened.id),
                ]))
            } catch {
                return .text("Could not open in Studio: \(error.localizedDescription)", isError: true)
            }

        case "get_project_state":
            return await withDocument(arguments: arguments, host: host, mutating: false) { doc, resolvedID in
                .json(projectStateJSON(document: doc, projectID: resolvedID))
            }

        case "get_telemetry":
            return await withDocument(arguments: arguments, host: host, mutating: false) { doc, resolvedID in
                let detectPauses = arguments["detect_pauses"]?.boolValue ?? true
                let minPause = arguments["min_pause_duration"]?.doubleValue ?? 0.8
                let pauses: [ClosedRange<Double>] = detectPauses
                    ? await doc.detectPauses(minimumDuration: minPause)
                    : []
                return .json(telemetryJSON(document: doc, projectID: resolvedID, pauses: pauses))
            }

        case "render_frame":
            guard let time = arguments["time"]?.doubleValue, time.isFinite else {
                return .text("render_frame requires a numeric 'time' parameter (seconds).", isError: true)
            }
            let maxSide = min(max(arguments["max_side"]?.intValue ?? 960, 128), 1920)
            return await withDocument(arguments: arguments, host: host, mutating: false) { doc, _ in
                await renderFrame(document: doc, at: time, maxSide: maxSide)
            }

        case "apply_edits":
            guard let operations = arguments["operations"]?.arrayValue else {
                return .text("apply_edits requires an 'operations' array.", isError: true)
            }
            let label = arguments["label"]?.stringValue ?? "AI Edit"
            return await withDocument(arguments: arguments, host: host, mutating: true) { doc, resolvedID in
                let report = applyOperations(operations, label: label, to: doc)
                return .json(.object([
                    "applied": .int(report.applied),
                    "created_ids": .array(report.createdIDs.map(MCPJSONValue.string)),
                    "warnings": .array(report.warnings.map(MCPJSONValue.string)),
                    "state": projectStateJSON(document: doc, projectID: resolvedID),
                ]))
            }

        case "remove_pauses":
            let minDuration = arguments["min_duration"]?.doubleValue ?? 0.8
            let thresholdDB = arguments["threshold_db"]?.doubleValue ?? -40
            let padding = arguments["padding"]?.doubleValue ?? 0.12
            return await withDocument(arguments: arguments, host: host, mutating: true) { doc, resolvedID in
                let removed = await doc.removePauses(
                    thresholdDB: thresholdDB, minimumDuration: minDuration, padding: padding
                )
                return .json(.object([
                    "removed_pauses": .int(removed),
                    "state": projectStateJSON(document: doc, projectID: resolvedID),
                ]))
            }

        case "undo":
            guard let host, let active = host.activeDocument(projectID: arguments["project_id"]?.stringValue) else {
                return .text("No active Studio window found for undo.", isError: true)
            }
            let canUndo = active.document.undoManager?.canUndo ?? false
            if canUndo { active.document.undoManager?.undo() }
            return .json(.object([
                "undone": .bool(canUndo),
                "state": projectStateJSON(document: active.document, projectID: active.id),
            ]))

        case "redo":
            guard let host, let active = host.activeDocument(projectID: arguments["project_id"]?.stringValue) else {
                return .text("No active Studio window found for redo.", isError: true)
            }
            let canRedo = active.document.undoManager?.canRedo ?? false
            if canRedo { active.document.undoManager?.redo() }
            return .json(.object([
                "redone": .bool(canRedo),
                "state": projectStateJSON(document: active.document, projectID: active.id),
            ]))

        case "export_video":
            guard let outputPath = arguments["output_path"]?.stringValue, !outputPath.isEmpty else {
                return .text("export_video requires 'output_path'.", isError: true)
            }
            return await withDocument(arguments: arguments, host: host, mutating: false) { doc, _ in
                await exportVideo(document: doc, to: URL(filePath: outputPath))
            }

        default:
            return .text("Unknown tool: \(name)", isError: true)
        }
    }

    // MARK: Document Resolution (Live + Headless)

    private static func withDocument(
        arguments: [String: MCPJSONValue],
        host: (any StudioMCPHost)?,
        mutating: Bool,
        body: (StudioDocument, String) async -> MCPToolResult
    ) async -> MCPToolResult {
        if let projectPath = arguments["project_path"]?.stringValue, !projectPath.isEmpty {
            return await withHeadlessDocument(at: URL(filePath: projectPath), mutating: mutating, body: body)
        }
        guard let host else {
            return .text("No live OhMyShot connection. Enable Settings › Automation › Local MCP Server, or pass 'project_path' to a .omsstudio package.", isError: true)
        }
        guard let active = host.activeDocument(projectID: arguments["project_id"]?.stringValue) else {
            return .text("No open Studio project found. Call list_projects and open_in_studio first.", isError: true)
        }
        return await body(active.document, active.id)
    }

    private static func withHeadlessDocument(
        at url: URL,
        mutating: Bool,
        body: (StudioDocument, String) async -> MCPToolResult
    ) async -> MCPToolResult {
        let fm = FileManager.default
        let isPackage = url.pathExtension.lowercased() == StudioPackage.fileExtension
        let folder: URL
        let sourceURL: URL
        let tempRoot: URL?

        if isPackage {
            let staging = fm.temporaryDirectory.appending(path: "ohmyshot-mcp-\(UUID().uuidString)", directoryHint: .isDirectory)
            let movie = staging.appending(path: "movie.mp4")
            let studio = staging.appending(path: "studio", directoryHint: .isDirectory)
            do {
                _ = try StudioPackage.importPackage(at: url, toMovieURL: movie, studioFolder: studio)
            } catch {
                try? fm.removeItem(at: staging)
                return .text("Could not open .omsstudio package: \(error.localizedDescription)", isError: true)
            }
            folder = studio
            sourceURL = movie
            tempRoot = staging
        } else {
            folder = url
            let candidateSource = url.appending(path: "source.mp4")
            let candidateMovie = url.appending(path: StudioPackage.movieFileName)
            if fm.fileExists(atPath: candidateSource.path(percentEncoded: false)) {
                sourceURL = candidateSource
            } else if fm.fileExists(atPath: candidateMovie.path(percentEncoded: false)) {
                sourceURL = candidateMovie
            } else {
                return .text("No movie file found in Studio folder at \(url.path(percentEncoded: false)).", isError: true)
            }
            tempRoot = nil
        }

        defer {
            if let tempRoot { try? fm.removeItem(at: tempRoot) }
        }

        guard let telemetryData = try? Data(contentsOf: folder.appending(path: StudioFiles.telemetry)),
              let telemetry = try? JSONDecoder().decode(StudioTelemetry.self, from: telemetryData) else {
            return .text("Missing or unreadable telemetry.json at \(url.path(percentEncoded: false)).", isError: true)
        }
        let asset = AVURLAsset(url: sourceURL)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0,
              let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize) else {
            return .text("Could not read movie duration or dimensions at \(sourceURL.path(percentEncoded: false)).", isError: true)
        }
        let projectFile = folder.appending(path: StudioFiles.project)
        let savedProject: StudioProject
        if fm.fileExists(atPath: projectFile.path(percentEncoded: false)) {
            guard let data = try? Data(contentsOf: projectFile),
                  let decoded = try? JSONDecoder().decode(StudioProject.self, from: data) else {
                return .text("Cannot verify redactions in project.json. Open the project in Studio.", isError: true)
            }
            savedProject = decoded
        } else {
            savedProject = StudioProject(zooms: AutoZoom.zooms(for: telemetry, duration: duration))
        }

        let document = StudioDocument(
            source: sourceURL, telemetry: telemetry, project: savedProject,
            duration: duration, recordingSize: size, folder: folder,
            hasBeenExported: false, background: { _, _ in nil }
        )
        let result = await body(document, url.path(percentEncoded: false))

        if mutating {
            do {
                try await document.flushSave()
                if isPackage {
                    let projectFile = url.appending(path: StudioFiles.project)
                    let data = try JSONEncoder().encode(document.project)
                    try data.write(to: projectFile, options: .atomic)
                }
            } catch {
                return .text("Edits applied in memory, but failed to persist to disk: \(error.localizedDescription)", isError: true)
            }
        }
        return result
    }

    // MARK: Snapshots

    public static func projectStateJSON(document: StudioDocument, projectID: String) -> MCPJSONValue {
        let project = document.project
        let layout = document.movieLayout()
        let zooms: [MCPJSONValue] = project.zooms.map { zoom in
            var obj: [String: MCPJSONValue] = [
                "id": .string(zoom.id.uuidString),
                "start": .double(zoom.start),
                "end": .double(zoom.end),
                "scale": .double(zoom.scale),
                "easing": .string(zoom.easing.rawValue),
                "is_automatic": .bool(zoom.isAutomatic),
            ]
            if let target = zoom.target {
                obj["target"] = .object(["x": .double(target.x), "y": .double(target.y)])
            }
            return .object(obj)
        }
        let cuts: [MCPJSONValue] = project.cuts.map {
            .object(["start": .double($0.lowerBound), "end": .double($0.upperBound)])
        }
        let speeds: [MCPJSONValue] = project.speeds.map {
            .object(["start": .double($0.start), "end": .double($0.end), "rate": .double($0.rate)])
        }
        let clips: [MCPJSONValue] = project.clips.enumerated().map { index, clip in
            var obj: [String: MCPJSONValue] = [
                "index": .int(index),
                "id": .string(clip.id.uuidString),
                "source_start": .double(clip.sourceStart),
                "source_end": .double(clip.sourceEnd),
                "speed": .double(clip.speed),
                "is_muted": .bool(clip.isMuted),
                "volume": .double(clip.volume),
                "transition_in": .string(clip.transitionIn.rawValue),
                "transition_duration": .double(clip.transitionDuration),
                "is_primary_source": .bool(clip.isPrimarySource),
            ]
            if let asset = clip.mediaAsset { obj["media_asset"] = .string(asset) }
            return .object(obj)
        }
        let titles: [MCPJSONValue] = project.textOverlays.map { overlay in
            .object([
                "id": .string(overlay.id.uuidString),
                "start": .double(overlay.start),
                "end": .double(overlay.end),
                "text": .string(overlay.text),
                "x": .double(overlay.x),
                "y": .double(overlay.y),
                "font_size": .double(overlay.fontSize),
                "style": .string(overlay.style.rawValue),
                "fade_duration": .double(overlay.fadeDuration),
            ])
        }
        let freezes: [MCPJSONValue] = project.freezeFrames.map { freeze in
            .object([
                "id": .string(freeze.id.uuidString),
                "at": .double(freeze.at),
                "duration": .double(freeze.duration),
            ])
        }

        return .object([
            "project_id": .string(projectID),
            "recording_duration": .double(document.duration),
            "timeline_duration": .double(document.timelineDuration),
            "movie_duration": .double(document.composition?.duration ?? document.movieTime(document.duration)),
            "is_multi_clip": .bool(document.isMultiClip),
            "canvas": .object([
                "width": .int(Int(layout.canvas.width)),
                "height": .int(Int(layout.canvas.height)),
            ]),
            "camera_options": .object([
                "automatic_zooms": .bool(project.automaticZooms),
                "click_zoom_scale": .double(project.clickZoomScale),
                "zooms_on_single_click": .bool(project.zoomsOnSingleClick),
                "follow_mouse": .bool(project.followMouse),
                "follow_zoom_scale": .double(project.followZoomScale),
                "sharp_text_zoom": .bool(project.sharpTextZoom),
                "motion_blur": .bool(project.motionBlur),
                "shows_cursor": .bool(project.showsCursor),
                "shows_clicks": .bool(project.cursor.showsClicks),
            ]),
            "frame": .object([
                "aspect": .string(project.aspect.rawValue),
                "padding": .double(project.padding),
                "corner_radius": .double(project.cornerRadius),
                "shadow": .double(project.shadow),
                "fps": .int(project.resolvedFramesPerSecond),
            ]),
            "audio": .object([
                "master_muted": .bool(project.audio.master.isMuted),
                "master_volume": .double(project.audio.master.volume),
                "fade_in": .double(project.audio.fadeIn),
                "fade_out": .double(project.audio.fadeOut),
            ]),
            "zooms": .array(zooms),
            "cuts": .array(cuts),
            "speeds": .array(speeds),
            "clips": .array(clips),
            "redaction_review_required": .bool(project.requiresRedactionReview),
            "titles": .array(titles),
            "freeze_frames": .array(freezes),
            "can_undo": .bool(document.undoManager?.canUndo ?? false),
            "can_redo": .bool(document.undoManager?.canRedo ?? false),
        ])
    }

    private static func telemetryJSON(
        document: StudioDocument,
        projectID: String,
        pauses: [ClosedRange<Double>]
    ) -> MCPJSONValue {
        let telemetry = document.telemetry
        let clicks: [MCPJSONValue] = telemetry.clicks.prefix(500).map { click in
            .object([
                "time": .double(click.time),
                "x": .double(click.x),
                "y": .double(click.y),
                "nx": .double(telemetry.width > 0 ? click.x / telemetry.width : 0.5),
                "ny": .double(telemetry.height > 0 ? click.y / telemetry.height : 0.5),
                "button": .string(click.button == .primary ? "primary" : "other"),
            ])
        }
        let pauseValues: [MCPJSONValue] = pauses.map { pause in
            .object([
                "start": .double(pause.lowerBound),
                "end": .double(pause.upperBound),
                "duration": .double(pause.upperBound - pause.lowerBound),
            ])
        }
        return .object([
            "project_id": .string(projectID),
            "width_pt": .double(telemetry.width),
            "height_pt": .double(telemetry.height),
            "pixels_per_point": .double(telemetry.pixelsPerPoint),
            "duration": .double(document.duration),
            "pointer_sample_count": .int(telemetry.samples.count),
            "click_count": .int(telemetry.clicks.count),
            "key_event_count": .int(telemetry.keys.count),
            "clicks": .array(clicks),
            "detected_pauses": .array(pauseValues),
        ])
    }

    // MARK: Batch Operations

    private struct BatchReport {
        var applied = 0
        var createdIDs: [String] = []
        var warnings: [String] = []
    }

    private static func applyOperations(_ operations: [MCPJSONValue], label: String, to document: StudioDocument) -> BatchReport {
        var report = BatchReport()
        document.performBatchEdit(named: label) {
            for (index, raw) in operations.enumerated() {
                guard let op = raw["op"]?.stringValue else {
                    report.warnings.append("Operation #\(index) missing 'op'")
                    continue
                }
                applySingleOperation(op: op, raw: raw, to: document, report: &report)
            }
        }
        return report
    }

    private static func applySingleOperation(
        op: String,
        raw: MCPJSONValue,
        to document: StudioDocument,
        report: inout BatchReport
    ) {
        switch op {
        case "add_zoom":
            let start = raw["start"]?.doubleValue ?? document.time
            let end = raw["end"]?.doubleValue ?? min(document.duration, start + 2.5)
            let scale = StudioProject.clampedZoomScale(raw["scale"]?.doubleValue ?? 2.5)
            let easing = raw["easing"]?.stringValue.flatMap(StudioProject.Zoom.Easing.init(rawValue:)) ?? .smooth
            let target: StudioProject.Zoom.Spot?
            if let tx = raw["target"]?["x"]?.doubleValue, let ty = raw["target"]?["y"]?.doubleValue {
                target = StudioProject.Zoom.Spot(x: tx, y: ty)
            } else {
                target = nil
            }
            let clampedStart = min(max(0, start), max(0, document.duration - StudioProject.shortestZoom))
            let clampedEnd = min(document.duration, max(clampedStart + StudioProject.shortestZoom, end))
            guard clampedEnd - clampedStart >= StudioProject.shortestZoom else {
                report.warnings.append("add_zoom range too short")
                return
            }
            let zoom = StudioProject.Zoom(
                start: clampedStart, end: clampedEnd, scale: scale,
                isAutomatic: false, target: target, easing: easing
            )
            document.project.zooms = (document.project.zooms + [zoom]).sorted { $0.start < $1.start }
            report.createdIDs.append(zoom.id.uuidString)
            report.applied += 1

        case "update_zoom":
            guard let idString = raw["id"]?.stringValue, let uuid = UUID(uuidString: idString),
                  let idx = document.project.zooms.firstIndex(where: { $0.id == uuid }) else {
                report.warnings.append("update_zoom: zoom id not found")
                return
            }
            var zoom = document.project.zooms[idx]
            if let start = raw["start"]?.doubleValue { zoom.start = max(0, min(start, document.duration)) }
            if let end = raw["end"]?.doubleValue { zoom.end = max(zoom.start + StudioProject.shortestZoom, min(end, document.duration)) }
            if let scale = raw["scale"]?.doubleValue { zoom.scale = StudioProject.clampedZoomScale(scale) }
            if let easing = raw["easing"]?.stringValue.flatMap(StudioProject.Zoom.Easing.init(rawValue:)) { zoom.easing = easing }
            if let tx = raw["target"]?["x"]?.doubleValue, let ty = raw["target"]?["y"]?.doubleValue {
                zoom.target = StudioProject.Zoom.Spot(x: tx, y: ty)
            } else if raw["target"] == .null {
                zoom.target = nil
            }
            zoom.isAutomatic = false
            document.project.zooms[idx] = zoom
            document.project.zooms.sort { $0.start < $1.start }
            report.applied += 1

        case "remove_zoom":
            guard let idString = raw["id"]?.stringValue, let uuid = UUID(uuidString: idString) else {
                report.warnings.append("remove_zoom: invalid id")
                return
            }
            let before = document.project.zooms.count
            document.project.zooms.removeAll { $0.id == uuid }
            if document.project.zooms.count < before { report.applied += 1 }

        case "clear_zooms":
            document.project.zooms = []
            document.project.automaticZooms = false
            report.applied += 1

        case "add_cut":
            guard let start = raw["start"]?.doubleValue, let end = raw["end"]?.doubleValue, end > start else {
                report.warnings.append("add_cut requires start < end")
                return
            }
            let merged = StudioProject.normalizedCuts(document.project.cuts + [start...end], duration: document.duration)
            let kept = document.duration - merged.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
            if kept >= StudioProject.minimumKeptDuration {
                document.project.cuts = merged
                report.applied += 1
            } else {
                report.warnings.append("add_cut rejected: would leave nothing of the movie")
            }

        case "restore_cut":
            guard let start = raw["start"]?.doubleValue else {
                report.warnings.append("restore_cut requires start")
                return
            }
            let before = document.project.cuts.count
            document.project.cuts.removeAll { abs($0.lowerBound - start) < 0.05 }
            if document.project.cuts.count < before { report.applied += 1 }

        case "trim_start":
            guard let time = raw["time"]?.doubleValue else {
                report.warnings.append("trim_start requires time")
                return
            }
            if time > 0.01 {
                let merged = StudioProject.normalizedCuts(document.project.cuts + [0...time], duration: document.duration)
                let kept = document.duration - merged.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
                if kept >= StudioProject.minimumKeptDuration {
                    document.project.cuts = merged
                    report.applied += 1
                }
            }

        case "trim_end":
            guard let time = raw["time"]?.doubleValue else {
                report.warnings.append("trim_end requires time")
                return
            }
            if time < document.duration - 0.01 {
                let merged = StudioProject.normalizedCuts(document.project.cuts + [time...document.duration], duration: document.duration)
                let kept = document.duration - merged.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
                if kept >= StudioProject.minimumKeptDuration {
                    document.project.cuts = merged
                    report.applied += 1
                }
            }

        case "add_speed":
            guard let start = raw["start"]?.doubleValue, let end = raw["end"]?.doubleValue,
                  let rate = raw["rate"]?.doubleValue, end > start else {
                report.warnings.append("add_speed requires start < end and rate")
                return
            }
            let speed = StudioProject.Speed(start: start, end: end, rate: rate)
            document.project.speeds = StudioProject.normalizedSpeeds(document.project.speeds + [speed], duration: document.duration)
            report.applied += 1

        case "remove_speed":
            guard let start = raw["start"]?.doubleValue else { return }
            let before = document.project.speeds.count
            document.project.speeds.removeAll { abs($0.start - start) < 0.05 }
            if document.project.speeds.count < before { report.applied += 1 }

        case "split_clip":
            guard let at = raw["time"]?.doubleValue else {
                report.warnings.append("split_clip requires time")
                return
            }
            let existing = document.project.clips.isEmpty
                ? [StudioProject.TimelineClip(sourceStart: 0, sourceEnd: document.duration)]
                : document.project.clips
            let segments = StudioComposition.clipSegments(clips: existing, primaryDuration: document.duration)
            for (index, segment) in segments.enumerated() where index < existing.count {
                let segEnd = segment.movieStart + segment.duration
                guard at > segment.movieStart + StudioProject.TimelineClip.minimumDuration,
                      at < segEnd - StudioProject.TimelineClip.minimumDuration else { continue }
                let clip = existing[index]
                let splitSource = clip.sourceStart + (at - segment.movieStart) * clip.speed
                var left = clip
                left.sourceEnd = splitSource
                let right = StudioProject.TimelineClip(
                    mediaAsset: clip.mediaAsset, sourceStart: splitSource, sourceEnd: clip.sourceEnd,
                    speed: clip.speed, isMuted: clip.isMuted, volume: clip.volume,
                    transitionIn: .none, transitionDuration: clip.transitionDuration
                )
                var updated = existing
                updated.replaceSubrange(index...index, with: [left, right])
                document.project.clips = updated
                report.createdIDs.append(right.id.uuidString)
                report.applied += 1
                return
            }
            report.warnings.append("split_clip: timestamp \(at) is too close to clip edge")

        case "move_clip":
            guard let idString = raw["id"]?.stringValue, let uuid = UUID(uuidString: idString),
                  let delta = raw["delta"]?.intValue,
                  let index = document.project.clips.firstIndex(where: { $0.id == uuid }) else {
                report.warnings.append("move_clip requires valid id and delta")
                return
            }
            let dest = min(max(index + delta, 0), document.project.clips.count - 1)
            if dest != index {
                let item = document.project.clips.remove(at: index)
                document.project.clips.insert(item, at: dest)
                report.applied += 1
            }

        case "duplicate_clip":
            guard let idString = raw["id"]?.stringValue, let uuid = UUID(uuidString: idString),
                  let index = document.project.clips.firstIndex(where: { $0.id == uuid }) else {
                report.warnings.append("duplicate_clip: clip id not found")
                return
            }
            let src = document.project.clips[index]
            let copy = StudioProject.TimelineClip(
                mediaAsset: src.mediaAsset, sourceStart: src.sourceStart, sourceEnd: src.sourceEnd,
                speed: src.speed, isMuted: src.isMuted, volume: src.volume,
                transitionIn: .none, transitionDuration: src.transitionDuration
            )
            document.project.clips.insert(copy, at: index + 1)
            report.createdIDs.append(copy.id.uuidString)
            report.applied += 1

        case "delete_clip":
            guard let idString = raw["id"]?.stringValue, let uuid = UUID(uuidString: idString),
                  document.project.clips.count > 1 else {
                report.warnings.append("delete_clip requires valid id and more than 1 clip")
                return
            }
            let before = document.project.clips.count
            document.project.clips.removeAll { $0.id == uuid }
            if document.project.clips.count < before { report.applied += 1 }

        case "update_clip":
            guard let idString = raw["id"]?.stringValue, let uuid = UUID(uuidString: idString),
                  let index = document.project.clips.firstIndex(where: { $0.id == uuid }) else {
                report.warnings.append("update_clip: clip id not found")
                return
            }
            var clip = document.project.clips[index]
            if let s = raw["source_start"]?.doubleValue { clip.sourceStart = s }
            if let e = raw["source_end"]?.doubleValue { clip.sourceEnd = e }
            if let spd = raw["speed"]?.doubleValue { clip.speed = spd }
            if let muted = raw["is_muted"]?.boolValue { clip.isMuted = muted }
            if let vol = raw["volume"]?.doubleValue { clip.volume = vol }
            if let trans = raw["transition_in"]?.stringValue.flatMap(StudioProject.TransitionStyle.init(rawValue:)) {
                clip.transitionIn = trans
            }
            if let dur = raw["transition_duration"]?.doubleValue { clip.transitionDuration = dur }
            if let normalized = clip.normalized(primaryDuration: document.duration) {
                document.project.clips[index] = normalized
                report.applied += 1
            }

        case "add_title":
            guard let text = raw["text"]?.stringValue, !text.isEmpty else {
                report.warnings.append("add_title requires non-empty 'text'")
                return
            }
            let start = raw["start"]?.doubleValue ?? document.time
            let end = raw["end"]?.doubleValue ?? min(document.timelineDuration, start + 3.0)
            let x = raw["x"]?.doubleValue ?? 0.5
            let y = raw["y"]?.doubleValue ?? 0.85
            let fontSize = raw["font_size"]?.doubleValue ?? 42
            let style = raw["style"]?.stringValue.flatMap(StudioProject.TextOverlay.Style.init(rawValue:)) ?? .pill
            let fade = raw["fade_duration"]?.doubleValue ?? 0.25
            let overlay = StudioProject.TextOverlay(
                start: start, end: end, text: text, x: x, y: y,
                fontSize: fontSize, style: style, fadeDuration: fade
            )
            if let normalized = overlay.normalized(duration: document.timelineDuration) {
                document.project.textOverlays = (document.project.textOverlays + [normalized]).sorted { $0.start < $1.start }
                report.createdIDs.append(normalized.id.uuidString)
                report.applied += 1
            }

        case "update_title":
            guard let idString = raw["id"]?.stringValue, let uuid = UUID(uuidString: idString),
                  let idx = document.project.textOverlays.firstIndex(where: { $0.id == uuid }) else {
                report.warnings.append("update_title: title id not found")
                return
            }
            var overlay = document.project.textOverlays[idx]
            if let s = raw["start"]?.doubleValue { overlay.start = s }
            if let e = raw["end"]?.doubleValue { overlay.end = e }
            if let t = raw["text"]?.stringValue { overlay.text = t }
            if let x = raw["x"]?.doubleValue { overlay.x = x }
            if let y = raw["y"]?.doubleValue { overlay.y = y }
            if let f = raw["font_size"]?.doubleValue { overlay.fontSize = f }
            if let st = raw["style"]?.stringValue.flatMap(StudioProject.TextOverlay.Style.init(rawValue:)) { overlay.style = st }
            if let fade = raw["fade_duration"]?.doubleValue { overlay.fadeDuration = fade }
            if let normalized = overlay.normalized(duration: document.timelineDuration) {
                document.project.textOverlays[idx] = normalized
                report.applied += 1
            }

        case "remove_title":
            guard let idString = raw["id"]?.stringValue, let uuid = UUID(uuidString: idString) else { return }
            let before = document.project.textOverlays.count
            document.project.textOverlays.removeAll { $0.id == uuid }
            if document.project.textOverlays.count < before { report.applied += 1 }

        case "add_freeze_frame":
            let at = raw["at"]?.doubleValue ?? document.time
            let dur = raw["duration"]?.doubleValue ?? 2.0
            let freeze = StudioProject.FreezeFrame(at: at, duration: dur)
            if let normalized = freeze.normalized(recordingDuration: document.duration) {
                document.project.freezeFrames = (document.project.freezeFrames + [normalized]).sorted { $0.at < $1.at }
                report.createdIDs.append(normalized.id.uuidString)
                report.applied += 1
            }

        case "remove_freeze_frame":
            guard let idString = raw["id"]?.stringValue, let uuid = UUID(uuidString: idString) else { return }
            let before = document.project.freezeFrames.count
            document.project.freezeFrames.removeAll { $0.id == uuid }
            if document.project.freezeFrames.count < before { report.applied += 1 }

        case "set_camera_options":
            if let v = raw["automatic_zooms"]?.boolValue { document.project.automaticZooms = v }
            if let v = raw["click_zoom_scale"]?.doubleValue { document.project.clickZoomScale = StudioProject.clampedZoomScale(v) }
            if let v = raw["zooms_on_single_click"]?.boolValue { document.project.zoomsOnSingleClick = v }
            if let v = raw["follow_mouse"]?.boolValue { document.project.followMouse = v }
            if let v = raw["follow_zoom_scale"]?.doubleValue { document.project.followZoomScale = StudioProject.clampedZoomScale(v) }
            if let v = raw["sharp_text_zoom"]?.boolValue { document.project.sharpTextZoom = v }
            if let v = raw["motion_blur"]?.boolValue { document.project.motionBlur = v }
            if let v = raw["shows_cursor"]?.boolValue { document.project.showsCursor = v }
            if let v = raw["shows_clicks"]?.boolValue { document.project.cursor.showsClicks = v }
            report.applied += 1

        case "set_frame":
            if let rawAspect = raw["aspect"]?.stringValue, let aspect = StudioProject.Aspect(rawValue: rawAspect) {
                document.project.aspect = aspect
            }
            if let padding = raw["padding"]?.doubleValue { document.project.padding = min(max(padding, 0), 0.25) }
            if let radius = raw["corner_radius"]?.doubleValue { document.project.cornerRadius = min(max(radius, 0), 40) }
            if let shadow = raw["shadow"]?.doubleValue { document.project.shadow = min(max(shadow, 0), 1) }
            if let fps = raw["fps"]?.intValue { document.project.framesPerSecond = fps }
            if let bg = raw["background_gradient"]?.stringValue { document.project.background = .gradient(bg) }
            if let rgb = raw["background_color"]?.objectValue,
               let r = rgb["r"]?.doubleValue, let g = rgb["g"]?.doubleValue, let b = rgb["b"]?.doubleValue {
                document.project.background = .color(red: r, green: g, blue: b)
            }
            report.applied += 1

        case "set_audio":
            if let muted = raw["master_muted"]?.boolValue { document.project.audio.master.isMuted = muted }
            if let vol = raw["master_volume"]?.doubleValue { document.project.audio.master.volume = min(max(vol, 0), 1) }
            if let fadeIn = raw["fade_in"]?.doubleValue { document.project.audio.fadeIn = min(max(fadeIn, 0), 3) }
            if let fadeOut = raw["fade_out"]?.doubleValue { document.project.audio.fadeOut = min(max(fadeOut, 0), 3) }
            report.applied += 1

        case "set_color":
            var color = document.project.colorAdjustments
            if let v = raw["enabled"]?.boolValue { color.isColorEnabled = v }
            if let v = raw["brightness"]?.doubleValue { color.brightness = v; color.isColorEnabled = true }
            if let v = raw["contrast"]?.doubleValue { color.contrast = v; color.isColorEnabled = true }
            if let v = raw["saturation"]?.doubleValue { color.saturation = v; color.isColorEnabled = true }
            if let v = raw["hue_shift"]?.doubleValue { color.hueShift = v; color.isColorEnabled = true }
            if let f = raw["filter"]?.stringValue.flatMap(MediaImageFilter.init(rawValue:)) { color.filter = f }
            if let s = raw["filter_strength"]?.doubleValue { color.filterStrength = s }
            document.project.colorAdjustments = color
            report.applied += 1

        default:
            report.warnings.append("Unsupported operation '\(op)'")
        }
    }

    // MARK: Frame Rendering & Video Export

    private static func renderFrame(document: StudioDocument, at time: Double, maxSide: Int) async -> MCPToolResult {
        guard !document.project.requiresRedactionReview else { return .text(StudioProject.redactionDeliveryMessage, isError: true) }
        do {
            let composition = try await document.makeExportComposition()
            let clamped = min(max(0, time), max(0, composition.duration - 1.0 / 60.0))
            let generator = AVAssetImageGenerator(asset: composition.asset)
            generator.videoComposition = composition.videoComposition
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.02, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.02, preferredTimescale: 600)
            generator.maximumSize = CGSize(width: maxSide, height: maxSide)
            let cgImage = try await generator.image(at: CMTime(seconds: clamped, preferredTimescale: 600)).image
            guard document.project.canDeliverMovie(exportedProject: composition.renderer.project) else {
                throw StudioRedactionReviewRequired()
            }
            guard let pngData = encodePNG(cgImage) else {
                return .text("Failed to encode rendered frame as PNG.", isError: true)
            }
            let summary = MCPJSONValue.object([
                "time": .double(clamped),
                "width": .int(cgImage.width),
                "height": .int(cgImage.height),
                "zoom_scale": .double(composition.renderer.track.frame(at: clamped).zoom),
            ])
            let summaryText = (try? JSONEncoder().encode(summary)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            return MCPToolResult(content: [
                .image(base64: pngData.base64EncodedString(), mimeType: "image/png"),
                .text(summaryText),
            ])
        } catch {
            return .text("render_frame failed: \(error.localizedDescription)", isError: true)
        }
    }

    private static func exportVideo(document: StudioDocument, to destination: URL) async -> MCPToolResult {
        guard !document.project.requiresRedactionReview else { return .text(StudioProject.redactionDeliveryMessage, isError: true) }
        do {
            let composition = try await document.makeExportComposition()
            // A live project can be edited or undone during the render. Keep the prior destination
            // intact until the final review check and never overwrite the editable source.
            try AtomicFileCopy.refuseSaving(over: document.source, at: destination)
            let temporary = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: temporary) }
            let movie = try await StudioExporter.export(composition, to: temporary)
            guard document.project.canDeliverMovie(exportedProject: composition.renderer.project) else {
                throw StudioRedactionReviewRequired()
            }
            try await AtomicFileCopy.copy(from: temporary, to: destination)
            return .json(.object([
                "output_path": .string(destination.path(percentEncoded: false)),
                "pixel_width": .int(movie.pixelWidth),
                "pixel_height": .int(movie.pixelHeight),
                "duration": .double(movie.duration),
                "byte_count": .int(movie.byteCount),
            ]))
        } catch {
            return .text("export_video failed: \(error.localizedDescription)", isError: true)
        }
    }

    private nonisolated static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
