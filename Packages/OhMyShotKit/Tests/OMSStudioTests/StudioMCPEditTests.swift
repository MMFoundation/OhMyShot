import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import OMSCore
import OMSMedia
import Testing
@_spi(StudioUI) @testable import OMSStudio

extension StudioMCPTests {
    private func host(_ project: StudioProject, folder: URL? = nil, duration: Double = 10) -> MockMCPHost {
        let root = folder ?? FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let telemetry = StudioTelemetry(
            width: 1280, height: 720, pixelsPerPoint: 1,
            clicks: [.init(time: 2, x: 350, y: 390, button: .primary)]
        )
        return MockMCPHost(document: StudioDocument(
            source: root.appending(path: StudioPackage.movieFileName), telemetry: telemetry, project: project,
            duration: duration, recordingSize: CGSize(width: 320, height: 180), folder: root, hasBeenExported: false,
            managesProjectFiles: false, background: { name, size in
                MediaBackdropGradient(rawValue: name)?.image(width: Int(size.width), height: Int(size.height))
            }
        ))
    }

    private func json(_ result: MCPToolResult) throws -> MCPJSONValue {
        let text = try #require(result.content.compactMap { item -> String? in
            if case .text(let value) = item { return value }
            return nil
        }.first)
        return try JSONDecoder().decode(MCPJSONValue.self, from: Data(text.utf8))
    }

    private func apply(_ operations: [MCPJSONValue], to host: MockMCPHost? = nil, folder: URL? = nil) async throws -> MCPJSONValue {
        var args: [String: MCPJSONValue] = ["operations": .array(operations), "label": .string("Test edit")]
        if let folder { args["project_path"] = .string(folder.path) }
        let result = await StudioMCPEditEngine.callTool(name: "apply_edits", arguments: args, host: host)
        try #require(!result.isError, "Edit failed: \(result.content)")
        return try json(result)
    }

    @Test func splitDuplicateAndTrimUseTheEditedTimelineAndKeepSelection() async throws {
        let zoom = StudioProject.Zoom(start: 4, end: 6, scale: 2, isAutomatic: false)
        let initial = StudioProject(zooms: [zoom], cuts: [0...2], speeds: [.init(start: 2, end: 6, rate: 2)])
        let live = host(initial)
        let doc = live.document
        let undo = UndoManager()
        undo.groupsByEvent = false
        doc.undoManagerProvider = { undo }
        doc.selection = .zoom(zoom.id)
        undo.beginUndoGrouping()
        let split = try await apply([.object(["op": .string("split_clip"), "time": .int(4)])], to: live)
        let right = try #require(split["created_ids"]?.arrayValue?.first)
        #expect(doc.project.clips.map(\.sourceStart) == [2, 4, 6])
        #expect(doc.project.clips.map(\.speed) == [2, 2, 1])
        #expect(split["state"]?["movie_duration"]?.doubleValue == 6)
        #expect(doc.selection == .zoom(zoom.id))
        let copy = try await apply([
            .object(["op": .string("duplicate_clip"), "id": right]),
            .object(["op": .string("trim_start"), "time": .double(0.25)]),
            .object(["op": .string("trim_end"), "time": .double(6.25)]),
        ], to: live)
        undo.endUndoGrouping()
        #expect(copy["applied"]?.intValue == 3)
        #expect(copy["state"]?["movie_duration"]?.doubleValue == 6.25)
        #expect(copy["created_ids"]?.arrayValue?.first?.stringValue == doc.project.clips[2].id.uuidString)
        #expect(doc.project.clips.first?.sourceStart == 2.5)
        #expect(doc.project.clips.last?.sourceEnd == 9.5)
        #expect(doc.selection == .zoom(zoom.id))
        #expect(undo.undoActionName == "Test edit")
        let edited = doc.project
        undo.undo()
        #expect(doc.project == initial)
        #expect(!undo.canUndo)
        undo.redo()
        #expect(doc.project == edited)
    }

    @Test func clipTimelineRejectsSourceOnlyActionsAndUnsafeSplits() async throws {
        let clip = StudioProject.TimelineClip(sourceStart: 0, sourceEnd: 10, speed: 0.25)
        let live = host(.init(clips: [clip]))
        let before = live.document.project
        let report = try await apply([
            .object(["op": .string("add_cut"), "start": .int(0), "end": .int(2)]),
            .object(["op": .string("restore_cut"), "start": .int(0)]),
            .object(["op": .string("add_speed"), "start": .int(2), "end": .int(4), "rate": .int(2)]),
            .object(["op": .string("remove_speed"), "start": .int(2)]),
            .object(["op": .string("add_freeze_frame"), "at": .int(3)]),
            .object(["op": .string("remove_freeze_frame"), "id": .string(UUID().uuidString)]),
            .object(["op": .string("split_clip"), "time": .double(0.1)]),
            .object(["op": .string("trim_end"), "time": .int(0)]),
        ], to: live)
        #expect(report["applied"]?.intValue == 0)
        #expect(report["warnings"]?.arrayValue?.count == 8)
        #expect(report["state"]?["movie_duration"]?.doubleValue == 40)
        let pauses = await StudioMCPEditEngine.callTool(name: "remove_pauses", arguments: [:], host: live)
        #expect(pauses.isError)
        #expect(try json(pauses)["removed_pauses"]?.intValue == 0)
        #expect(live.document.project == before)

        let frozen = host(.init(freezeFrames: [.init(at: 10, duration: 2)]))
        let denied = try await apply([.object(["op": .string("split_clip"), "time": .int(5)])], to: frozen)
        #expect(denied["state"]?["movie_duration"]?.doubleValue == 12)
        #expect(denied["applied"]?.intValue == 0)
        #expect(denied["warnings"]?.arrayValue?.count == 1)
        #expect(!frozen.document.isMultiClip)
    }

    @Test func fullLengthCutsOverlappingCutsAndNoOpsLeaveNoUndo() async throws {
        let live = host(.init(cuts: [0...2, 8...10]))
        let undo = UndoManager()
        live.document.undoManagerProvider = { undo }
        let before = live.document.project
        let operations: [MCPJSONValue] = [
            .object(["op": .string("add_cut"), "start": .int(0), "end": .int(10)]),
            .object(["op": .string("add_cut"), "start": .int(1), "end": .double(7.99)]),
            .object(["op": .string("trim_start"), "time": .int(8)]),
            .object(["op": .string("trim_end"), "time": .int(2)]),
            .object(["op": .string("add_speed"), "start": .int(2), "end": .int(3), "rate": .int(1)]),
            .object(["op": .string("set_frame"), "aspect": .string("unsupported")]),
            .object(["op": .string("set_frame"), "fps": .double(29.97), "padding": .double(0.2)]),
            .object(["op": .string("set_camera_options"), "follow_mouse": .bool(false)]),
            .object(["op": .string("set_color"), "unknown": .bool(true)]),
            .object(["op": .string("set_audio")]),
        ]
        let report = try await apply(operations, to: live)
        #expect(report["applied"]?.intValue == 0)
        #expect(report["warnings"]?.arrayValue?.count == operations.count)
        #expect(live.document.project == before)
        #expect(!undo.canUndo)
    }

    @Test func cameraOptionsRegenerateOnlyAutomaticZoomsAndUndoAsOneStep() async throws {
        let manual = StudioProject.Zoom(start: 7, end: 9, scale: 2, isAutomatic: false)
        let live = host(.init(zooms: [manual], automaticZooms: false))
        let undo = UndoManager()
        live.document.undoManagerProvider = { undo }
        let initial = live.document.project
        let added = try await apply([.object([
            "op": .string("set_camera_options"), "automatic_zooms": .bool(true),
            "zooms_on_single_click": .bool(true), "click_zoom_scale": .int(3),
        ])], to: live)
        #expect(added["applied"]?.intValue == 1)
        #expect(live.document.project.zooms.map(\.scale) == [3, 2])
        #expect(live.document.project.zooms.last == manual)
        undo.undo()
        #expect(live.document.project == initial && !undo.canUndo)
        undo.redo()
        _ = try await apply([.object(["op": .string("set_camera_options"), "click_zoom_scale": .int(4)])], to: live)
        #expect(live.document.project.zooms.map(\.scale) == [4, 2])
        _ = try await apply([.object(["op": .string("set_camera_options"), "automatic_zooms": .bool(false)])], to: live)
        #expect(live.document.project.zooms == [manual])
    }

    @Test func partialZoomEditsClampBothEdgesTargetsAndSort() async throws {
        let a = StudioProject.Zoom(start: 1, end: 3, scale: 3, isAutomatic: false)
        let b = StudioProject.Zoom(start: 4, end: 4.5, scale: 2, isAutomatic: false)
        let live = host(.init(zooms: [a, b]))
        let undo = UndoManager()
        live.document.undoManagerProvider = { undo }
        live.document.selection = .zoom(a.id)
        let id = MCPJSONValue.string(a.id.uuidString)
        _ = try await apply([.object([
            "op": .string("update_zoom"), "id": id, "start": .int(5),
            "target": .object(["x": .int(-5), "y": .int(6)]),
        ])], to: live)
        let moved = try #require(live.document.project.zooms.last)
        #expect(moved.id == a.id && moved.start == 5 && moved.end == 5 + StudioProject.shortestZoom)
        #expect(moved.target == .init(x: 0, y: 1))
        #expect(live.document.selection == .zoom(a.id))
        undo.undo()
        #expect(live.document.project.zooms == [a, b])
        _ = try await apply([.object(["op": .string("update_zoom"), "id": id, "end": .int(-2)])], to: live)
        #expect(live.document.project.zooms.first?.end == 1 + StudioProject.shortestZoom)
        _ = try await apply([.object([
            "op": .string("update_zoom"), "id": id, "start": .int(10), "end": .int(10),
        ])], to: live)
        #expect(live.document.project.zooms.last?.start == 10 - StudioProject.shortestZoom)
        #expect(live.document.project.zooms.last?.end == 10)
    }
}

extension StudioMCPTests {
    private func writeProject(
        in folder: URL, _ project: StudioProject = StudioProject(), duration: Double = 2,
        redUntil: Double? = nil, transform: CGAffineTransform = .identity
    ) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await writeSyntheticMovie(
            to: folder.appending(path: StudioPackage.movieFileName), duration: duration, redUntil: redUntil, transform: transform
        )
        let telemetry = StudioTelemetry(width: 320, height: 180, pixelsPerPoint: 1)
        try JSONEncoder().encode(telemetry).write(to: folder.appending(path: StudioFiles.telemetry))
        try JSONEncoder().encode(project).write(to: folder.appending(path: StudioFiles.project))
    }

    private func read(_ tool: String, in folder: URL, _ extra: [String: MCPJSONValue] = [:]) async throws -> MCPToolResult {
        var args = extra
        args["project_path"] = .string(folder.path)
        let result = await StudioMCPEditEngine.callTool(name: tool, arguments: args, host: nil)
        try #require(!result.isError, "Tool failed: \(result.content)")
        return result
    }

    private func png(_ result: MCPToolResult) throws -> CGImage {
        let base64 = try #require(result.content.first?.jsonValue["data"]?.stringValue)
        let data = try #require(Data(base64Encoded: base64))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func rgb(_ image: CGImage, corner: Bool = false) throws -> [Int] {
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let x = corner ? 3 : image.width / 2
        let y = corner ? image.height - 4 : image.height / 2
        context.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<3).map { Int(bytes[$0]) }
    }

    @Test func headlessReadersLeaveOwnedUndoPicturesAndUnrelatedFolderContentsUntouched() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let folder = root.appending(path: "project")
        try await writeProject(in: folder, transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 180, ty: 0))
        let picture = try #require(MediaBackdropGradient.mint.image(width: 20, height: 10))
        let original = root.appending(path: "chosen.png")
        try ImageExporter.encoded(picture, as: .png).write(to: original)
        let undoPicture = try StudioBackgroundPicture.keep(original, in: folder)
        let notes = folder.appending(path: "background-notes")
        try files.createDirectory(at: notes, withIntermediateDirectories: true)
        let sentinel = Data("untouched".utf8)
        let unrelated = ["background-alternate.png", "background-0000000000000000.png", "background-notes/todo"]
        for file in unrelated { try sentinel.write(to: folder.appending(path: file)) }
        let link = folder.appending(path: "background-1111111111111111.png")
        try files.createSymbolicLink(at: link, withDestinationURL: original)
        let projectFile = folder.appending(path: StudioFiles.project)
        let bytes = try Data(contentsOf: projectFile)
        let state = try json(await read("get_project_state", in: folder))
        let width = try #require(state["canvas"]?["width"]?.intValue)
        let height = try #require(state["canvas"]?["height"]?.intValue)
        #expect(width < height)
        _ = try await read("get_telemetry", in: folder, ["detect_pauses": .bool(false)])
        let preview = try png(await read("render_frame", in: folder, ["time": .double(0.3)]))
        #expect(preview.width < preview.height)
        let output = root.appending(path: "result.mp4")
        _ = try await read("export_video", in: folder, ["output_path": .string(output.path)])
        let frame = try await AVAssetImageGenerator(asset: AVURLAsset(url: output)).image(at: .zero).image
        #expect(frame.width < frame.height)
        let noChange = try await apply([.object(["op": .string("set_color")])], folder: folder)
        #expect(noChange["applied"]?.intValue == 0)
        #expect(try Data(contentsOf: projectFile) == bytes)
        #expect(try Data(contentsOf: folder.appending(path: undoPicture)) == Data(contentsOf: original))
        StudioBackgroundPicture.removeUnused(in: folder) { _ in false }
        #expect(!files.fileExists(atPath: folder.appending(path: undoPicture).path))
        for file in unrelated { #expect(try Data(contentsOf: folder.appending(path: file)) == sentinel) }
        #expect(try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
    }

    @Test func exportRefusesPackageAndLiveAssetsThroughParentAliases() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let package = root.appending(path: "Editable.omsstudio")
        try await writeProject(in: package, .init(cuts: [0...1]), redUntil: 1)
        let alias = root.appending(path: "alias")
        try files.createSymbolicLink(at: alias, withDestinationURL: package)
        let original = package.appending(path: StudioPackage.movieFileName)
        try files.copyItem(at: original, to: package.appending(path: "import.mp4"))
        try Data("camera".utf8).write(to: package.appending(path: StudioFiles.camera))
        let names = [StudioPackage.movieFileName, StudioFiles.project, StudioFiles.telemetry, StudioFiles.camera, "import.mp4"]
        for name in names {
            let file = package.appending(path: name)
            let before = try Data(contentsOf: file)
            let blocked = await StudioMCPEditEngine.callTool(name: "export_video", arguments: [
                "project_path": .string(package.path), "output_path": .string(alias.appending(path: name).path),
            ], host: nil)
            #expect(blocked.isError)
            #expect(try Data(contentsOf: file) == before)
        }
        let newFile = alias.appending(path: "other.mp4")
        let fresh = await StudioMCPEditEngine.callTool(name: "export_video", arguments: [
            "project_path": .string(package.path), "output_path": .string(newFile.path),
        ], host: nil)
        #expect(fresh.isError && !files.fileExists(atPath: newFile.path))

        let folder = root.appending(path: "plain")
        try files.copyItem(at: package, to: folder)
        let asset = folder.appending(path: "import.mp4")
        let originalBytes = try Data(contentsOf: asset)
        let live = host(.init(clips: [.init(mediaAsset: "import.mp4", sourceStart: 0, sourceEnd: 1)]), folder: folder, duration: 2)
        for headless in [true, false] {
            var args: [String: MCPJSONValue] = ["output_path": .string(asset.path)]
            if headless { args["project_path"] = .string(folder.path) }
            let result = await StudioMCPEditEngine.callTool(name: "export_video", arguments: args, host: headless ? nil : live)
            #expect(result.isError)
            #expect(try Data(contentsOf: asset) == originalBytes)
        }
    }

    @Test(arguments: ["source.mp4", "SOURCE.MP4"])
    func packageAttachmentsCannotReplaceTheHistorySource(asset: String) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let package = root.appending(path: "Legacy.omsstudio")
        let mask = StudioProject.RedactionMask(
            start: 0, end: 0.5, rect: .init(x: 0, y: 0, width: 1, height: 1), mediaAsset: asset
        )
        let project = StudioProject(background: .picture(asset), redactions: [mask], clips: [
            .init(sourceStart: 0, sourceEnd: 1),
            .init(mediaAsset: asset, sourceStart: 0, sourceEnd: 0.5),
            .init(mediaAsset: asset, sourceStart: 0.5, sourceEnd: 1),
        ])
        try await writeProject(in: package, project)
        try await writeSyntheticMovie(to: package.appending(path: asset), duration: 1, redUntil: 1)
        let original = try Data(contentsOf: package.appending(path: StudioPackage.movieFileName))
        let attachment = try Data(contentsOf: package.appending(path: asset))
        try #require(original != attachment)
        let alias = root.appending(path: "alias")
        try files.createSymbolicLink(at: alias, withDestinationURL: package)
        let state = try json(await read("get_project_state", in: alias))
        #expect(state["recording_duration"]?.doubleValue == 2)

        // Editing in place must never save a name that exists only in the staging directory.
        _ = try await apply([.object(["op": .string("set_audio"), "master_muted": .bool(true)])], folder: alias)
        let saved = try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: package.appending(path: StudioFiles.project)))
        #expect(saved.clips == project.clips && saved.redactions == project.redactions && saved.background == project.background)
        #expect(saved.audio.master.isMuted)

        let movie = root.appending(path: "staged.mp4")
        let folder = root.appending(path: "staged.studio")
        let imported = try StudioPackage.importPackage(at: package, toMovieURL: movie, studioFolder: folder)
        try #require(imported.project.clips.count == 3)
        let renamed = try #require(imported.project.clips[1].mediaAsset)
        #expect(renamed.lowercased() != "source.mp4")
        #expect(imported.project.clips[0].mediaAsset == nil && imported.project.clips[2].mediaAsset == renamed)
        #expect(imported.project.redactions.first?.mediaAsset == renamed && imported.project.background == .picture(renamed))
        let installed = try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: folder.appending(path: StudioFiles.project)))
        #expect(installed == imported.project)
        let history = HistoryStore(directory: root.appending(path: "History"))
        let entry = try history.add(
            movingFileAt: movie, kind: .recording, pixelWidth: 320, pixelHeight: 180, appName: nil, movingStudioAt: folder
        )
        #expect(try Data(contentsOf: history.studioSource(for: entry)) == original)
        #expect(try Data(contentsOf: history.studioURL(for: entry).appending(path: renamed)) == attachment)
        #expect(try Data(contentsOf: package.appending(path: asset)) == attachment)
    }

    @Test func liveRedactionsBlockVisualToolsThroughPlainFolderAliases() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let folder = root.appending(path: "Take.mp4.studio")
        try await writeProject(in: folder)
        let alias = root.appending(path: "alias")
        try files.createSymbolicLink(at: alias, withDestinationURL: folder)
        let live = host(.init(), folder: folder, duration: 2)
        var mask = StudioProject.RedactionMask(start: 0, end: 1, rect: .init(x: 0, y: 0, width: 1, height: 1))
        mask.binding = .review
        live.document.project.redactions = [mask]
        let output = root.appending(path: "export.mp4")
        let retained = Data("keep".utf8)
        try retained.write(to: output)
        for tool in ["render_frame", "export_video", "apply_edits"] {
            let result = await StudioMCPEditEngine.callTool(name: tool, arguments: [
                "project_path": .string(alias.path), "time": .int(0), "output_path": .string(output.path),
                "operations": .array([.object(["op": .string("add_title"), "text": .string("Denied")])]),
            ], host: live)
            #expect(result.isError)
            #expect(result.content.first?.jsonValue["text"]?.stringValue?.contains(live.projectID) == true)
            #expect(!result.content.contains { $0.jsonValue["type"]?.stringValue == "image" })
        }
        let state = await StudioMCPEditEngine.callTool(name: "get_project_state", arguments: ["project_path": .string(alias.path)], host: live)
        #expect(!state.isError)
        #expect(try Data(contentsOf: output) == retained)
        let stale = host(.init(), folder: alias, duration: 2).document
        #expect(throws: StudioMCPProjectFile.Conflict.changed) {
            try stale.validateMCPDelivery(of: stale.project, host: live)
        }
    }

    @Test func exportsCannotReplaceAssociatedOrListedHistoryMovies() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let history = root.appending(path: "History")
        let folder = history.appending(path: "Take.mp4.studio")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let alias = root.appending(path: "alias")
        try files.createSymbolicLink(at: alias, withDestinationURL: history)
        let live = host(.init(), folder: folder)
        let original = Data("keep".utf8)
        let sibling = history.appending(path: "Take.mp4")
        let siblingAlias = alias.appending(path: "Take.mp4")
        func destination(_ url: URL, host: MockMCPHost? = nil) throws -> StudioMCPExportDestination {
            try StudioMCPExportDestination(url, document: live.document, host: host)
        }
        // An interrupted History import could still be missing its movie.
        #expect(throws: CocoaError.self) { try destination(siblingAlias) }
        try original.write(to: sibling)
        #expect(throws: CocoaError.self) { try destination(sibling) }
        #expect(throws: CocoaError.self) { try destination(siblingAlias, host: live) }

        for name in ["Other.mp4", "Closed.mov"] {
            let movie = history.appending(path: name)
            try original.write(to: movie)
            live.closedProjects.append(.init(
                id: UUID().uuidString, title: name, duration: 1, pixelWidth: 20, pixelHeight: 20,
                isOpenInStudio: false, hasStudioProject: false, filePath: movie.path
            ))
            let listed = alias.appending(path: name)
            #expect(throws: CocoaError.self) { try destination(listed, host: live) }
            let link = root.appending(path: "\(name).mp4")
            try files.linkItem(at: movie, to: link)
            #expect(throws: CocoaError.self) { try destination(link, host: live) }
            #expect(try Data(contentsOf: movie) == original)
        }
        let rendered = root.appending(path: "rendered.mp4")
        let copy = root.appending(path: "Take.mp4")
        try Data("updated".utf8).write(to: rendered)
        try original.write(to: copy)
        try await destination(copy, host: live).publish(rendered, renderedProject: live.document.project)
        #expect(try Data(contentsOf: copy) == Data("updated".utf8))
        #expect(try Data(contentsOf: sibling) == original)
    }

    @Test func exportChecksTheDocumentAndDestinationAgainAfterStaging() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let folder = root.appending(path: "Take.mp4.studio")
        let target = root.appending(path: "outputs")
        let alias = root.appending(path: "alias")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try files.createDirectory(at: target, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: alias, withDestinationURL: target)
        let live = host(.init(), folder: folder)
        let rendered = live.document.project
        let movie = root.appending(path: "rendered.mp4")
        let destination = alias.appending(path: "final.mp4")
        let prior = Data("keep".utf8)
        try prior.write(to: destination)
        try Data("new".utf8).write(to: movie)
        let output = try StudioMCPExportDestination(destination, document: live.document, host: live)
        await #expect(throws: StudioRedactionReviewRequired.self) {
            try await output.publish(movie, renderedProject: rendered) { input, stage in
                try FileManager.default.copyItem(at: input, to: stage)
                await MainActor.run { _ = live.document.addRedaction(at: 1) }
            }
        }
        #expect(try Data(contentsOf: destination) == prior)
        live.document.project = rendered
        await #expect(throws: StudioMCPProjectFile.Conflict.changed) {
            try await output.publish(movie, renderedProject: rendered) { input, stage in
                try FileManager.default.copyItem(at: input, to: stage)
                try FileManager.default.removeItem(at: alias)
                try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
            }
        }
        #expect(!files.fileExists(atPath: destination.path))
        #expect(try Data(contentsOf: target.appending(path: "final.mp4")) == prior)
        #expect(try files.contentsOfDirectory(atPath: target.path) == ["final.mp4"])
    }

    @Test(arguments: [false, true])
    func headlessDeliveryRejectsNewerSavedMasksAfterTheEditorCloses(existingSettings: Bool) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let package = root.appending(path: "Original.omsstudio")
        let staged = root.appending(path: "staged")
        try files.createDirectory(at: package, withIntermediateDirectories: true)
        try files.createDirectory(at: staged, withIntermediateDirectories: false)
        let settings = package.appending(path: StudioFiles.project)
        let document = host(.init(), folder: staged).document
        let rendered = document.project
        if existingSettings { try JSONEncoder().encode(rendered).write(to: settings) }
        let snapshot = try StudioMCPProjectFile(at: package, access: .render)
        try document.validateMCPDelivery(of: rendered, host: nil, snapshot: snapshot)
        #expect(throws: CocoaError.self) { try snapshot.save(rendered) }

        let movie = root.appending(path: "rendered.mp4")
        let destination = root.appending(path: "result.mp4")
        let prior = Data("keep".utf8)
        try prior.write(to: destination)
        try Data("unmasked".utf8).write(to: movie)
        let output = try StudioMCPExportDestination(destination, document: document, host: nil, snapshot: snapshot)
        await #expect(throws: StudioMCPProjectFile.Conflict.changed) {
            try await output.publish(movie, renderedProject: rendered) { input, stage in
                try FileManager.default.copyItem(at: input, to: stage)
                var newer = rendered
                newer.redactions.append(.init(start: 0, end: 1, rect: .init(x: 0, y: 0, width: 1, height: 1)))
                try StudioMCPProjectFile(at: package, access: .edit).save(newer)
            }
        }
        #expect(try Data(contentsOf: destination) == prior)
        let saved = try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: settings))
        #expect(saved.redactions.count == 1 && document.project == rendered)
        #expect(throws: StudioMCPProjectFile.Conflict.changed) {
            try document.validateMCPDelivery(of: rendered, host: nil, snapshot: snapshot)
        }
    }

    @Test func simultaneousWritersPreserveEveryAcknowledgedChangeAndDetectReplacedProjects() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let package = root.appending(path: "Shared.omsstudio")
        try await writeProject(in: package)
        let alias = root.appending(path: "alias")
        try files.createSymbolicLink(at: alias, withDestinationURL: root)
        let alternatePath = alias.appending(path: package.lastPathComponent)
        let path = package.appending(path: StudioFiles.project)
        async let one = StudioMCPEditEngine.callTool(name: "apply_edits", arguments: [
            "project_path": .string(package.path),
            "operations": .array([.object(["op": .string("set_frame"), "padding": .double(0.2)])]),
        ], host: nil)
        async let two = StudioMCPEditEngine.callTool(name: "apply_edits", arguments: [
            "project_path": .string(alternatePath.path),
            "operations": .array([.object(["op": .string("set_audio"), "master_muted": .bool(true)])]),
        ], host: nil)
        let (first, second) = await (one, two)
        #expect(!first.isError || !second.isError)
        for response in [first, second] where response.isError {
            #expect(response.content.first?.jsonValue["text"]?.stringValue?.contains("Retry") == true)
        }
        let saved = try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: path))
        #expect((saved.padding == 0.2) == !first.isError)
        #expect(saved.audio.master.isMuted == !second.isError)
        let edit = try StudioMCPProjectFile(at: package, access: .edit)
        #expect(throws: StudioMCPProjectFile.Conflict.self) { try StudioMCPProjectFile(at: alternatePath, access: .edit) }
        let newer = try JSONEncoder().encode(StudioProject(shadow: 0.8))
        try newer.write(to: path, options: .atomic)
        #expect(throws: StudioMCPProjectFile.Conflict.self) { try edit.save(saved) }
        #expect(try Data(contentsOf: path) == newer)
    }
}

extension StudioMCPTests {
    @Test func packageSplitPreservesTrimSpeedZoomAndGradientWhenRenderedAndReopened() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let package = root.appending(path: "Edited.omsstudio")
        let zoom = StudioProject.Zoom(start: 1, end: 3.8, scale: 3, isAutomatic: false, easing: .snappy)
        let original = StudioProject(zooms: [zoom], motionBlur: false)
        try await writeProject(in: package, original, duration: 4, redUntil: 1)
        let live = host(original, folder: package, duration: 4)
        await live.document.makeComposition()
        #expect(live.document.composition?.duration == 4)
        let edits: [MCPJSONValue] = [
            .object(["op": .string("add_cut"), "start": .int(0), "end": .int(1)]),
            .object(["op": .string("add_speed"), "start": .int(1), "end": .int(3), "rate": .int(2)]),
        ]
        let immediate = try await apply(edits, to: live)
        #expect(immediate["state"]?["movie_duration"]?.doubleValue == 2)
        _ = try await apply(edits, folder: package)
        let before = try await read("render_frame", in: package, ["time": .double(0.5)])
        let liveFrame = await StudioMCPEditEngine.callTool(name: "render_frame", arguments: ["time": .double(0.5)], host: live)
        let sky = try rgb(png(before), corner: true)
        let liveCorner = try rgb(png(liveFrame), corner: true)
        #expect(sky[2] > sky[0] + 25)
        #expect(zip(sky, liveCorner).allSatisfy { abs($0 - $1) < 6 })
        let split = try await apply([
            .object(["op": .string("split_clip"), "time": .int(2)]),
            .object(["op": .string("set_frame"), "background_gradient": .string("dusk"), "padding": .double(0.2)]),
        ], folder: package)
        #expect(split["applied"]?.intValue == 2)
        let reopened = try json(await read("get_project_state", in: package))
        #expect(reopened["movie_duration"]?.doubleValue == 2)
        #expect(reopened["clips"]?.arrayValue?.compactMap { $0["source_start"]?.doubleValue } == [1, 2, 3])
        #expect(reopened["frame"]?["background_gradient"]?.stringValue == "dusk")
        let after = try await read("render_frame", in: package, ["time": .double(0.5)])
        for frame in [before, after] {
            let summary = try json(frame)
            let actual = try #require(summary["time"]?.doubleValue)
            let source = try #require(summary["source_time"]?.doubleValue)
            #expect(abs(source - (1 + 2 * actual)) < 0.005)
            #expect(abs((summary["zoom_scale"]?.doubleValue ?? 0) - 3) < 1e-6)
            let center = try rgb(png(frame))
            #expect(center[2] > 200 && center[0] < 50)
        }
        let dusk = try rgb(png(after), corner: true)
        #expect(dusk[2] > dusk[0] + 45 && dusk[0] < sky[0] - 40)
        let destination = root.appending(path: "finished.mp4")
        _ = try await read("export_video", in: package, ["output_path": .string(destination.path)])
        let movie = AVURLAsset(url: destination)
        let length = try await movie.load(.duration).seconds
        #expect(abs(length - 2) < 0.05)
        let image = try await AVAssetImageGenerator(asset: movie).image(at: .zero).image
        let opening = try rgb(image)
        #expect(opening[2] > 200 && opening[0] < 50)
        let exported = try rgb(image, corner: true)
        #expect(zip(dusk, exported).allSatisfy { abs($0 - $1) < 30 })
    }

    @Test func importedAndFrozenFramesUseTheirOwnClocksAndReportBothDissolveScales() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: folder) }
        let zoom = StudioProject.Zoom(start: 1, end: 3.9, scale: 3, isAutomatic: false, easing: .snappy)
        var project = StudioProject(zooms: [zoom], cuts: [0...1], motionBlur: false, freezeFrames: [.init(at: 2, duration: 1)])
        try await writeProject(in: folder, project, duration: 4)
        let held = try json(await read("render_frame", in: folder, ["time": .double(1.5)]))
        #expect(held["source_time"]?.doubleValue == 2)
        #expect(abs((held["zoom_scale"]?.doubleValue ?? 0) - 3) < 1e-6)
        let external = "external.mp4"
        try await writeSyntheticMovie(to: folder.appending(path: external))
        project = StudioProject(zooms: [zoom], motionBlur: false, clips: [
            .init(sourceStart: 1, sourceEnd: 3),
            .init(mediaAsset: external, sourceStart: 0, sourceEnd: 2, transitionIn: .crossfade, transitionDuration: 0.4),
        ])
        try JSONEncoder().encode(project).write(to: folder.appending(path: StudioFiles.project), options: .atomic)
        let overlap = try json(await read("render_frame", in: folder, ["time": .double(1.8)]))
        #expect(overlap["crossfade"]?["incoming_zoom_scale"]?.doubleValue == 1)
        #expect(abs((overlap["crossfade"]?["outgoing_zoom_scale"]?.doubleValue ?? 0) - 3) < 1e-6)
        let externalFrame = try json(await read("render_frame", in: folder, ["time": .double(2.4)]))
        #expect(externalFrame["is_primary_source"]?.boolValue == false)
        #expect(externalFrame["zoom_scale"]?.doubleValue == 1)
        #expect(externalFrame["crossfade"] == nil)
    }

    @Test func disabledColorAndPartialZoomEditsSurviveReopeningWithoutLeakingKeys() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: folder) }
        let zoom = StudioProject.Zoom(start: 0.2, end: 1, scale: 2, isAutomatic: false)
        try await writeProject(in: folder, .init(zooms: [zoom], showsKeys: false))
        let key = StudioTelemetry.Key(time: 0.5, keyCode: 5, modifiers: 0, characters: "private", keyCharacters: "private", isRepeat: false)
        let telemetry = StudioTelemetry(width: 320, height: 180, pixelsPerPoint: 1, keys: [key])
        try JSONEncoder().encode(telemetry).write(to: folder.appending(path: StudioFiles.telemetry))
        let info = try await read("get_telemetry", in: folder, ["detect_pauses": .bool(false)])
        #expect(try json(info)["key_event_count"]?.intValue == 1)
        #expect(info.content.first?.jsonValue["text"]?.stringValue?.contains("private") == false)
        let baseline = try rgb(png(await read("render_frame", in: folder, ["time": .double(1.5)])))
        let applied = try await apply([
            .object(["op": .string("set_color"), "enabled": .bool(false), "brightness": .int(100),
                     "hue_shift": .int(10), "filter": .string("sepia"), "filter_strength": .int(0)]),
            .object(["op": .string("update_zoom"), "id": .string(zoom.id.uuidString), "start": .int(2)]),
        ], folder: folder)
        let state = try json(await read("get_project_state", in: folder))
        #expect(state["color"] == applied["state"]?["color"])
        #expect(state["color"]?["enabled"]?.boolValue == false)
        #expect(state["color"]?["brightness"]?.intValue == 100)
        #expect(state["color"]?["hue_shift"]?.intValue == 10)
        #expect(state["color"]?["filter"]?.stringValue == "sepia")
        #expect(state["color"]?["filter_strength"]?.intValue == 0)
        #expect(state["zooms"]?.arrayValue?.first?["start"]?.doubleValue == 2 - StudioProject.shortestZoom)
        #expect(state["zooms"]?.arrayValue?.first?["end"]?.doubleValue == 2)
        let disabled = try rgb(png(await read("render_frame", in: folder, ["time": .double(1.5)])))
        #expect(zip(disabled, baseline).allSatisfy { abs($0 - $1) < 6 })
        _ = try await apply([.object(["op": .string("set_color"), "brightness": .int(100)])], folder: folder)
        let enabled = try rgb(png(await read("render_frame", in: folder, ["time": .double(1.5)])))
        #expect(enabled[0] > disabled[0] + 35)
    }
}

extension StudioMCPTests {
    @Test func malformedAndClosedSelectorsCannotUndoRedoOrReplaceOutput() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let output = folder.appending(path: "unchanged.mp4")
        let sentinel = Data("already here".utf8)
        try sentinel.write(to: output)
        let live = host(.init(), folder: folder)
        let undo = UndoManager()
        live.document.undoManagerProvider = { undo }
        let initial = live.document.project
        _ = try await apply([.object(["op": .string("set_audio"), "master_muted": .bool(true)])], to: live)
        let changed = live.document.project
        let invalid: [[String: MCPJSONValue]] = [
            ["project_id": .int(4)], ["project_id": .string(UUID().uuidString)],
            ["project_id": .string(" ")], ["project_path": .string("")], ["project_id": .null],
        ]
        for selector in invalid {
            let denied = await StudioMCPEditEngine.callTool(name: "undo", arguments: selector, host: live)
            #expect(denied.isError && live.document.project == changed && undo.canUndo)
            var args = selector
            args["output_path"] = .string(output.path)
            let blocked = await StudioMCPEditEngine.callTool(name: "export_video", arguments: args, host: live)
            #expect(blocked.isError)
        }
        #expect(try Data(contentsOf: output) == sentinel)
        undo.undo()
        for selector in invalid {
            let denied = await StudioMCPEditEngine.callTool(name: "redo", arguments: selector, host: live)
            #expect(denied.isError && live.document.project == initial && undo.canRedo)
        }
    }
}
