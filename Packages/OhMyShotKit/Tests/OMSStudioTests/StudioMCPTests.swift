import AVFoundation
import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSStudio

/// Covers OhMyShot's local MCP server protocol, tool catalog, live batch edits with single-step Undo,
/// and headless `.omsstudio` package inspection/editing/rendering/export.
@MainActor
struct StudioMCPTests {
    final class MockMCPHost: StudioMCPHost {
        let projectID: String
        let document: StudioDocument
        var closedProjects: [StudioMCPProjectSummary] = []

        init(projectID: String = UUID().uuidString, document: StudioDocument) {
            self.projectID = projectID
            self.document = document
        }

        func listProjects() -> [StudioMCPProjectSummary] {
            [StudioMCPProjectSummary(
                id: projectID, title: "Demo Take", duration: document.duration,
                pixelWidth: 640, pixelHeight: 360, isOpenInStudio: true, hasStudioProject: true
            )] + closedProjects
        }

        func activeDocument(projectID: String?) -> (id: String, document: StudioDocument)? {
            if let projectID, projectID != self.projectID { return nil }
            return (self.projectID, document)
        }

        func openInStudio(projectID: String?, filePath: String?) async throws -> (id: String, document: StudioDocument) {
            (self.projectID, document)
        }
    }

    func writeSyntheticMovie(
        to url: URL, duration: Double = 2.0, width: Int = 320, height: Int = 180,
        redUntil: Double? = nil, transform: CGAffineTransform = .identity
    ) async throws {
        _ = try await StudioTestMedia.write(to: url, as: .mp4) { writer in
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            ])
            input.transform = transform
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            ])
            try #require(writer.canAdd(input))
            writer.add(input)
            try StudioTestMedia.start(writer)
            let pool = try #require(adaptor.pixelBufferPool)
            let fps = 30
            let totalFrames = max(2, Int((duration * Double(fps)).rounded()))
            for frame in 0..<totalFrames {
                try await StudioTestMedia.waitUntilReady(input, writer: writer, deadline: .now + .seconds(15))
                let buffer = try StudioTestMedia.frame(in: pool) { base, row in
                    let byteCount = row * height
                    if let redUntil {
                        let color: UInt32 = Double(frame) / Double(fps) < redUntil ? 0xffff0000 : 0xff0000ff
                        base.assumingMemoryBound(to: UInt32.self).update(repeating: color, count: byteCount / 4)
                    } else {
                        memset(base, frame % 2 == 0 ? 0x60 : 0x90, byteCount)
                    }
                }
                let time = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))
                try StudioTestMedia.checkAppend(adaptor.append(buffer, withPresentationTime: time), writer: writer)
            }
            input.markAsFinished()
        }
    }

    @Test func initializeAndListToolsRespondPerMCPProtocol() async throws {
        let initReq = MCPRequest(id: .int(1), method: "initialize")
        let initRes = try #require(await StudioMCPEditEngine.handle(initReq, host: nil))
        #expect(initRes.error == nil)
        #expect(initRes.result?["protocolVersion"]?.stringValue == StudioMCPPaths.protocolVersion)
        #expect(initRes.result?["serverInfo"]?["name"]?.stringValue == StudioMCPPaths.serverName)

        // Notifications must not emit a response.
        let notif = MCPRequest(id: nil, method: "notifications/initialized")
        #expect(await StudioMCPEditEngine.handle(notif, host: nil) == nil)

        let listReq = MCPRequest(id: .int(2), method: "tools/list")
        let listRes = try #require(await StudioMCPEditEngine.handle(listReq, host: nil))
        let toolNames = (listRes.result?["tools"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
        for expected in ["list_projects", "open_in_studio", "get_project_state", "get_telemetry", "render_frame", "apply_edits", "remove_pauses", "undo", "redo", "export_video"] {
            #expect(toolNames.contains(expected), "Missing MCP tool \(expected)")
        }
    }

    @Test func requestIDsSurviveWireRoundTripsAndInvalidRequestsCannotDispatch() async throws {
        for id: MCPRequestID? in [nil, .null, .int(12), .string("12")] {
            let request = MCPRequest(id: id, method: "ping")
            let data = try JSONEncoder().encode(request)
            let decoded = try JSONDecoder().decode(MCPRequest.self, from: data)
            #expect(decoded.id == id)
            let reply = await StudioMCPEditEngine.handle(decoded)
            switch id {
            case nil: #expect(reply == nil)
            case .null: #expect(reply?.error?.code == -32600)
            default: #expect(reply?.id == id && reply?.error == nil)
            }
        }
        let badVersion = MCPRequest(jsonrpc: "1.0", id: .int(9), method: "ping")
        let reply = try #require(await StudioMCPEditEngine.handle(badVersion))
        #expect(reply.id == .int(9))
        #expect(reply.error?.code == -32600)
        #expect(MCPJSONValue.double(1.5).intValue == nil)
        #expect(MCPJSONValue.double(4.0).intValue == 4)
    }

    @Test func invalidToolArgumentsNeverEditTheFrontmostProject() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let document = StudioDocument(
            source: folder.appending(path: "source.mp4"),
            telemetry: StudioTelemetry(width: 320, height: 180, pixelsPerPoint: 1),
            project: StudioProject(), duration: 10, recordingSize: CGSize(width: 320, height: 180),
            folder: folder, hasBeenExported: false, background: { _, _ in nil }
        )
        let host = MockMCPHost(document: document)
        let edit: MCPJSONValue = .array([.object(["op": .string("add_title"), "text": .string("Unexpected")])])
        for selector: [String: MCPJSONValue] in [
            ["project_id": .int(7)], ["project_path": .string("")], ["project_id": .null],
            ["project_id": .string(host.projectID), "project_path": .string("  ")],
        ] {
            var args = selector
            args["operations"] = edit
            let result = await StudioMCPEditEngine.callTool(name: "apply_edits", arguments: args, host: host)
            #expect(result.isError)
            #expect(document.project.textOverlays.isEmpty)
        }
        let request = MCPRequest(jsonrpc: "1.0", id: .string("invalid"), method: "tools/call", params: .object([
            "name": .string("apply_edits"), "arguments": .object(["operations": edit]),
        ]))
        #expect(await StudioMCPEditEngine.handle(request, host: host)?.error?.code == -32600)
        #expect(document.project.textOverlays.isEmpty)
    }

    @Test func applyEditsBatchesIntoSingleUndoStepAndSupportsUndoRedo() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "oms-mcp-live-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let telemetry = StudioTelemetry(
            width: 1280, height: 720, pixelsPerPoint: 1,
            samples: [.init(time: 0, x: 400, y: 300, cursor: 0)],
            clicks: [.init(time: 1.5, x: 500, y: 360, button: .primary)]
        )
        let undo = UndoManager()
        let doc = StudioDocument(
            source: dir.appending(path: "source.mp4"), telemetry: telemetry, project: StudioProject(),
            duration: 10, recordingSize: CGSize(width: 1280, height: 720), folder: dir,
            hasBeenExported: false, background: { _, _ in nil }
        )
        doc.undoManagerProvider = { undo }
        let host = MockMCPHost(document: doc)

        let call = MCPRequest(id: .int(3), method: "tools/call", params: .object([
            "name": .string("apply_edits"),
            "arguments": .object([
                "label": .string("Claude Polish"),
                "operations": .array([
                    .object(["op": .string("add_zoom"), "start": .double(1.0), "end": .double(3.5), "scale": .double(10.0), "easing": .string("snappy")]),
                    .object(["op": .string("set_camera_options"), "follow_mouse": .bool(true), "follow_zoom_scale": .double(3.0), "sharp_text_zoom": .bool(true)]),
                    .object(["op": .string("add_title"), "start": .double(0.5), "end": .double(3.0), "text": .string("Intro"), "style": .string("pill")]),
                    .object(["op": .string("add_freeze_frame"), "at": .double(5.0), "duration": .double(1.5)]),
                ]),
            ]),
        ]))
        let res = try #require(await StudioMCPEditEngine.handle(call, host: host))
        #expect(res.error == nil)
        #expect(doc.project.zooms.count == 1)
        #expect(doc.project.zooms[0].scale == 10.0)
        #expect(doc.project.zooms[0].easing == .snappy)
        #expect(doc.project.followMouse == true)
        #expect(doc.project.textOverlays.count == 1)
        #expect(doc.project.freezeFrames.count == 1)

        let undoReq = MCPRequest(id: .int(4), method: "tools/call", params: .object(["name": .string("undo"), "arguments": .object([:])]))
        _ = await StudioMCPEditEngine.handle(undoReq, host: host)
        #expect(doc.project.zooms.isEmpty)
        #expect(doc.project.followMouse == false)
        #expect(doc.project.textOverlays.isEmpty)
        #expect(doc.project.freezeFrames.isEmpty)

        let redoReq = MCPRequest(id: .int(5), method: "tools/call", params: .object(["name": .string("redo"), "arguments": .object([:])]))
        _ = await StudioMCPEditEngine.handle(redoReq, host: host)
        #expect(doc.project.zooms.count == 1)
        #expect(doc.project.textOverlays.count == 1)
        #expect(doc.project.followMouse)
        #expect(doc.project.freezeFrames.count == 1)
    }

    @Test func pendingRedactionReviewBlocksFramesAndVideoInBothLiveAndHeadlessProjects() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let package = dir.appending(path: "Review.omsstudio", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let movie = package.appending(path: StudioPackage.movieFileName)
        try await writeSyntheticMovie(to: movie)
        let telemetry = StudioTelemetry(width: 320, height: 180, pixelsPerPoint: 1)
        try JSONEncoder().encode(telemetry).write(to: package.appending(path: StudioFiles.telemetry))
        var legacyMask = StudioProject.RedactionMask(start: 0.2, end: 0.5, rect: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.3))
        legacyMask.binding = nil
        let legacy = StudioProject(redactions: [legacyMask], clips: [
            .init(sourceStart: 1, sourceEnd: 2), .init(sourceStart: 0, sourceEnd: 1)
        ])
        try JSONEncoder().encode(legacy).write(to: package.appending(path: StudioFiles.project))
        let doc = StudioDocument(
            source: movie, telemetry: telemetry, project: legacy, duration: 2,
            recordingSize: CGSize(width: 320, height: 180), folder: package, hasBeenExported: true, background: { _, _ in nil }
        )
        let host = MockMCPHost(document: doc)
        let destination = dir.appending(path: "blocked.mp4")
        try Data("unchanged".utf8).write(to: destination)
        for live in [false, true] {
            for name in ["render_frame", "export_video"] {
                var arguments: [String: MCPJSONValue] = [
                    "time": .double(0.4), "output_path": .string(destination.path(percentEncoded: false))
                ]
                if !live { arguments["project_path"] = .string(package.path(percentEncoded: false)) }
                let request = MCPRequest(id: .int(1), method: "tools/call", params: .object([
                    "name": .string(name), "arguments": .object(arguments)
                ]))
                let response = try #require(await StudioMCPEditEngine.handle(request, host: live ? host : nil))
                #expect(response.result?["isError"]?.boolValue == true)
                let content = response.result?["content"]?.arrayValue ?? []
                #expect(content.first?["text"]?.stringValue == StudioProject.redactionDeliveryMessage)
                #expect(!content.contains { $0["type"]?.stringValue == "image" })
            }
        }
        #expect(try Data(contentsOf: destination) == Data("unchanged".utf8))
        let backup = dir.appending(path: "Backup.omsstudio")
        // The imported video's source interval extends past the duration of the primary movie.
        let external = "extra.mp4"
        try await writeSyntheticMovie(to: package.appending(path: external), duration: 3, width: 160, height: 320)
        var edited = doc.project
        edited.clips.append(.init(mediaAsset: external, sourceStart: 2, sourceEnd: 3, speed: 2))
        edited.redactions.append(.init(start: 2.1, end: 2.7, rect: legacyMask.rect, mediaAsset: external))
        try StudioPackage.export(sourceMovie: movie, studioFolder: package, project: edited, to: backup)
        let imported = try StudioPackage.importPackage(
            at: backup, toMovieURL: dir.appending(path: "copy.mp4"), studioFolder: dir.appending(path: "studio")
        )
        #expect(imported.project.requiresRedactionReview && imported.project.redactions == edited.redactions)
        #expect(imported.project.opened(for: imported.telemetry, duration: 2).redactions == edited.redactions)
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: "studio").appending(path: external).path))
    }

    @Test func headlessPackageEditRenderFrameAndExportWorkEndToEnd() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "oms-mcp-headless-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let packageURL = dir.appending(path: "Sample.omsstudio", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: packageURL, withIntermediateDirectories: true)
        let movieURL = packageURL.appending(path: StudioPackage.movieFileName)
        try await writeSyntheticMovie(to: movieURL, duration: 2.0, width: 320, height: 180)

        let telemetry = StudioTelemetry(
            width: 320, height: 180, pixelsPerPoint: 1,
            samples: [.init(time: 0, x: 160, y: 90, cursor: 0)],
            clicks: [.init(time: 0.8, x: 160, y: 90, button: .primary)]
        )
        try JSONEncoder().encode(telemetry).write(to: packageURL.appending(path: StudioFiles.telemetry))
        try JSONEncoder().encode(StudioProject()).write(to: packageURL.appending(path: StudioFiles.project))

        let path = packageURL.path(percentEncoded: false)

        // 1. Apply headless edits to the .omsstudio package.
        let editReq = MCPRequest(id: .int(10), method: "tools/call", params: .object([
            "name": .string("apply_edits"),
            "arguments": .object([
                "project_path": .string(path),
                "operations": .array([
                    .object(["op": .string("add_zoom"), "start": .double(0.2), "end": .double(1.5), "scale": .double(5.0)]),
                    .object(["op": .string("add_title"), "start": .double(0.2), "end": .double(1.5), "text": .string("MCP Title")]),
                ]),
            ]),
        ]))
        let editRes = try #require(await StudioMCPEditEngine.handle(editReq, host: nil))
        #expect(editRes.result?["isError"]?.boolValue != true)

        // Verify persisted back into package's project.json.
        let persisted = try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: packageURL.appending(path: StudioFiles.project)))
        #expect(persisted.zooms.count == 1)
        #expect(persisted.zooms[0].scale == 5.0)
        #expect(persisted.textOverlays.first?.text == "MCP Title")

        // 2. Render preview frame -> returns base64 PNG image content block.
        let renderReq = MCPRequest(id: .int(11), method: "tools/call", params: .object([
            "name": .string("render_frame"),
            "arguments": .object([
                "project_path": .string(path),
                "time": .double(0.8),
                "max_side": .int(320),
            ]),
        ]))
        let renderRes = try #require(await StudioMCPEditEngine.handle(renderReq, host: nil))
        let contentItems = renderRes.result?["content"]?.arrayValue ?? []
        let imageItem = try #require(contentItems.first { $0["type"]?.stringValue == "image" })
        #expect(imageItem["mimeType"]?.stringValue == "image/png")
        let base64 = try #require(imageItem["data"]?.stringValue)
        let pngBytes = try #require(Data(base64Encoded: base64))
        #expect(pngBytes.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47])) // PNG signature

        // 3. Export finished MP4 headlessly.
        let exportURL = dir.appending(path: "out.mp4")
        let exportReq = MCPRequest(id: .int(12), method: "tools/call", params: .object([
            "name": .string("export_video"),
            "arguments": .object([
                "project_path": .string(path),
                "output_path": .string(exportURL.path(percentEncoded: false)),
            ]),
        ]))
        let exportRes = try #require(await StudioMCPEditEngine.handle(exportReq, host: nil))
        #expect(exportRes.result?["isError"]?.boolValue != true)
        #expect(FileManager.default.fileExists(atPath: exportURL.path(percentEncoded: false)))
    }
}
