import Foundation
import Observation

/// One upload as a card or a progress bar watches it: start it, read `state`, cancel it.
///
/// The job holds the task that awaits the upload, so cancelling the job cancels the transfer. Its `state`
/// is observable, and `fraction` moves at most about a hundred times over the whole upload.
@MainActor
@Observable
public final class UploadJob: Identifiable {
    public enum State: Equatable {
        case waiting
        case uploading(fraction: Double)
        case finished(UploadResult)
        case failed(UploadError)
        case cancelled

        public var isFinal: Bool {
            switch self {
            case .waiting, .uploading: false
            case .finished, .failed, .cancelled: true
            }
        }
    }

    public let id = UUID()
    public let fileURL: URL
    public let destination: UploadDestination
    public private(set) var state: State = .waiting

    @ObservationIgnored private let uploader: Uploader
    @ObservationIgnored private let originalName: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored let multipartSource: MultipartSource

    public convenience init(fileURL: URL, destination: UploadDestination, originalName: String? = nil, uploader: Uploader) {
        self.init(fileURL: fileURL, destination: destination, originalName: originalName, uploader: uploader, multipartSource: MultipartSource())
    }

    init(fileURL: URL, destination: UploadDestination, originalName: String?, uploader: Uploader, multipartSource: MultipartSource) {
        self.multipartSource = multipartSource
        self.fileURL = fileURL
        self.destination = destination
        self.originalName = originalName
        self.uploader = uploader
    }

    /// Begins the upload. Calling it again while one is running does nothing.
    public func start() {
        start(ifCurrent: nil)
    }

    /// Snapshot the selected bytes and recheck the source and destination before any request.
    func start(ifCurrent isCurrent: (@MainActor () -> Bool)?) {
        guard task == nil else { return }
        state = .uploading(fraction: 0)
        let uploader = uploader, fileURL = fileURL, destination = destination, originalName = originalName, multipartSource = multipartSource
        task = Task { [weak self] in
            let outcome: State
            var snapshot: URL?
            do {
                if isCurrent != nil { snapshot = try await Self.snapshot(fileURL, in: uploader.temporaryDirectory) }
                try Task.checkCancellation()
                guard isCurrent?() != false else { throw CancellationError() }
                let result = try await uploader.upload(fileAt: snapshot ?? fileURL, to: destination, originalName: originalName ?? fileURL.lastPathComponent, progress: { fraction in
                    Task { @MainActor in self?.reportProgress(fraction) }
                }, multipartSource: multipartSource, ifCurrent: isCurrent)
                multipartSource.release()
                outcome = .finished(result)
            } catch is CancellationError {
                multipartSource.release()
                outcome = .cancelled
            } catch let error as UploadError {
                outcome = .failed(error)
            } catch {
                outcome = .failed(.invalidConfiguration(error.localizedDescription))
            }
            if let snapshot { await Self.discard(snapshot) }
            self?.state = outcome
        }
    }

    @concurrent
    private nonisolated static func discard(_ snapshot: URL) async {
        try? FileManager.default.removeItem(at: snapshot)
    }

    @concurrent
    private nonisolated static func snapshot(_ source: URL, in directory: URL) async throws -> URL {
        try Task.checkCancellation()
        let copy = directory.appending(path: "OhMyShot-upload-\(UUID().uuidString)").appendingPathExtension(source.pathExtension)
        do {
            guard let original = RegularFileStamp(source) else { throw UploadError.fileUnreadable }
            try FileManager.default.copyItem(at: source, to: copy)
            guard RegularFileStamp(copy)?.size == original.size, RegularFileStamp(source) == original else {
                throw UploadError.fileUnreadable
            }
            return copy
        } catch {
            try? FileManager.default.removeItem(at: copy)
            throw UploadError.fileUnreadable
        }
    }

    /// Stops the upload. The state becomes `.cancelled` once the transfer has stopped.
    public func cancel() {
        task?.cancel()
        if task == nil, !state.isFinal { state = .cancelled }
    }

    /// Waits for the upload to end and gives its final state.
    public func finish() async -> State {
        await task?.value
        return state
    }

    private func reportProgress(_ fraction: Double) {
        // A late report must not move a job that has already ended.
        if case .uploading = state { state = .uploading(fraction: fraction) }
    }
}
