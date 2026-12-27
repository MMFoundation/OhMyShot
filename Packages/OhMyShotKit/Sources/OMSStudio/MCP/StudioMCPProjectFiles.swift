import Darwin
import Foundation
import OMSMedia

/// Keep the directory open because every atomic save replaces project.json. Writers take a
/// directory lock. A render leaves writers free and verifies the original settings at delivery.
nonisolated struct StudioMCPProjectFile {
    enum Access { case inspect, render, edit }

    enum Conflict: LocalizedError {
        case busy, changed

        var errorDescription: String? {
            switch self {
            case .busy: "Another editor is changing this project. Retry after it finishes."
            case .changed: "The project changed. Reload its state and retry."
            }
        }
    }

    let folder: URL
    private let directory: FileHandle
    private let access: Access
    private let original: Data?

    init(at folder: URL, access: Access) throws {
        let fd = folder.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        if access == .edit, flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if errno == EWOULDBLOCK { throw Conflict.busy }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        self.folder = folder
        self.access = access
        self.directory = handle
        self.original = try Self.readProject(in: fd)
    }

    private static func readProject(in fd: Int32) throws -> Data? {
        let file = openat(fd, StudioFiles.project, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadCorruptFile) }
        return try handle.readToEnd() ?? Data()
    }

    func validate() throws {
        var current = stat(), opened = stat()
        let exists = folder.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return fstatat(AT_FDCWD, path, &current, 0) == 0
        }
        guard exists, fstat(directory.fileDescriptor, &opened) == 0,
              current.st_dev == opened.st_dev, current.st_ino == opened.st_ino,
              try Self.readProject(in: directory.fileDescriptor) == original else { throw Conflict.changed }
        try Task.checkCancellation()
    }

    func save(_ project: StudioProject) throws {
        guard access == .edit else { throw CocoaError(.fileWriteNoPermission) }
        let data = try JSONEncoder().encode(project)
        try withExtendedLifetime(directory) {
            try validate()
            try data.write(to: folder.appending(path: StudioFiles.project), options: .atomic)
        }
    }
}

extension StudioDocument {
    func validateMCPDelivery(
        of renderedProject: StudioProject, host: (any StudioMCPHost)?, snapshot: StudioMCPProjectFile? = nil
    ) throws {
        try snapshot?.validate()
        // A window may have opened or been replaced during rendering.
        if let id = host?.openProjectID(at: folder), host?.activeDocument(projectID: id)?.document !== self {
            throw StudioMCPProjectFile.Conflict.changed
        }
        guard project.canDeliverMovie(exportedProject: renderedProject) else { throw StudioRedactionReviewRequired() }
    }
}

/// A package's original files remain editable even when the renderer is using a staging copy.
struct StudioMCPExportDestination {
    private let url: URL
    private let requestedParent: URL
    private let folder: URL
    private let document: StudioDocument
    private let host: (any StudioMCPHost)?
    private let snapshot: StudioMCPProjectFile?
    private let assets: Set<String>

    init(_ destination: URL, document: StudioDocument, host: (any StudioMCPHost)?, snapshot: StudioMCPProjectFile? = nil) throws {
        requestedParent = destination.deletingLastPathComponent()
        let parent = requestedParent.resolvingSymlinksInPath()
        url = parent.appending(component: destination.lastPathComponent)
        folder = (snapshot?.folder ?? document.folder).resolvingSymlinksInPath()
        self.document = document
        self.host = host
        self.snapshot = snapshot
        let project = document.project
        var names = Set(project.clips.compactMap(\.mediaAsset))
        if case .picture(let picture) = project.background { names.insert(picture) }
        names.formUnion(StudioFiles.reservedFileNames)
        names.insert(StudioPackage.historySource)
        assets = names
        try validate()
    }

    private func validate() throws {
        try Task.checkCancellation()
        try AtomicFileCopy.refuseSaving(over: document.source, at: url)
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        guard AtomicFileCopy.isSameFile(requestedParent.resolvingSymlinksInPath(), parent) else {
            throw StudioMCPProjectFile.Conflict.changed
        }
        let fm = FileManager.default
        var relationship = FileManager.URLRelationship.other
        try fm.getRelationship(&relationship, ofDirectoryAt: folder, toItemAt: parent)
        // Never write into a package. In a plain Studio folder, also keep previous clips
        // and pictures that may still be available through the live editor's Undo history.
        let existing = fm.fileExists(atPath: url.path(percentEncoded: false))
        let name = url.lastPathComponent
        // Even without the app, a sibling .studio directory identifies a managed History movie.
        // Replacing its bytes alone would leave exported.json vouching for the previous movie.
        let companion = parent.appending(component: name + ".studio")
        if host?.managesHistoryFile(at: url) == true || fm.fileExists(atPath: companion.path(percentEncoded: false)) {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: url.path])
        }
        if folder.pathExtension.lowercased() == "studio" {
            let movie = folder.deletingLastPathComponent().appending(component: (folder.lastPathComponent as NSString).deletingPathExtension)
            try AtomicFileCopy.refuseSaving(over: movie, at: url)
        }
        let protected = existing || folder.pathExtension.lowercased() == StudioPackage.fileExtension
            || assets.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
        if parent.pathComponents.contains(where: { $0.lowercased().hasSuffix("." + StudioPackage.fileExtension) })
            || (relationship != .other && protected) {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: url.path])
        }
        if existing {
            for name in assets {
                let asset = folder.appending(component: name).resolvingSymlinksInPath()
                try AtomicFileCopy.refuseSaving(over: asset, at: url)
            }
        }
    }

    func publish(
        _ movie: URL, renderedProject: StudioProject, copy: @Sendable (URL, URL) async throws -> Void = Self.stageMovie
    ) async throws {
        try document.validateMCPDelivery(of: renderedProject, host: host)
        try await AtomicFileCopy.stageAsync(at: url, validate: {
            try validate()
            try document.validateMCPDelivery(of: renderedProject, host: host, snapshot: snapshot)
        }) { stage in
            try await copy(movie, stage)
        }
    }

    @concurrent private nonisolated static func stageMovie(_ movie: URL, at stage: URL) async throws {
        try FileManager.default.copyItem(at: movie, to: stage)
    }
}
