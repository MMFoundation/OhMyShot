import CoreGraphics
import CoreText
import Foundation
import OSLog

/// What a cloud model read in a picture.
public struct CloudReading: Equatable, Sendable {
    /// The text, with tables as Markdown pipe tables and formulas as LaTeX between `$` or `$$`.
    public var text: String
    /// The model that answered, as the service names it (a fallback model when the service switched to one).
    public var model: String
    /// False when the model stopped at its length limit, before the end of the text.
    public var isComplete: Bool
    public var inputTokens: Int?
    public var outputTokens: Int?
    /// How many pieces the picture went as, and at what size (1 for its own pixels).
    public var pieces: Int
    public var scale: Double

    public init(text: String, model: String, isComplete: Bool, inputTokens: Int? = nil, outputTokens: Int? = nil, pieces: Int = 1, scale: Double = 1) {
        self.text = text
        self.model = model
        self.isComplete = isComplete
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.pieces = pieces
        self.scale = scale
    }
}

/// Sends a picture to a cloud model and reads the text it answers with, as it streams in; and sends text read from a
/// picture to be translated (`translate`, CloudTranslation.swift).
///
/// Reads on request or automatically where enabled in Settings (Docs/ocr.md › Cloud models). Requests can overlap.
/// Each holds an `ActiveResources` lease and its own ephemeral `URLSession` until it ends. Cancelling the task
/// awaiting `read` or `translate` stops its requests. Neither keys nor text are logged.
public final class CloudReader: Sendable {
    let secrets: any SecretStore
    let resources: ActiveResources
    let makeConfiguration: @Sendable () -> URLSessionConfiguration

    /// - Parameter sessionConfiguration: Builds each reading's session configuration; tests install a `URLProtocol`.
    public init(
        secrets: any SecretStore,
        resources: ActiveResources = .shared,
        sessionConfiguration: @escaping @Sendable () -> URLSessionConfiguration = CloudReader.defaultConfiguration
    ) {
        self.secrets = secrets
        self.resources = resources
        self.makeConfiguration = sessionConfiguration
    }

    /// No cookies, no cache. A model may think for a while before its first word, and Anthropic's stream sends a ping
    /// meanwhile, but not every service does: three minutes without a byte ends the reading.
    public static func defaultConfiguration() -> URLSessionConfiguration {
        .stateless(requestTimeout: 180, resourceTimeout: 600)
    }

    /// Shorter timeouts for Settings' Test connection button so a bad endpoint fails quickly instead of hanging.
    public static func testConfiguration() -> URLSessionConfiguration {
        let configuration = defaultConfiguration()
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 30
        return configuration
    }

    /// The most a request asks the model to write: room for a dense page and its tables (non-streaming code is told to
    /// keep under about 16,000 so it never meets an HTTP timeout; this streams, but needs no more), and for a batch of
    /// translations.
    static let maxTokens = 16_000

    /// Reads the text in `image` with `model`.
    ///
    /// - Parameters:
    ///   - joinsLines: The lines of each paragraph joined, as Capture Text, Joining Lines asks; else the picture's line
    ///     breaks kept.
    ///   - progress: Told how many characters have come so far, at most ten times a second, on a background queue.
    /// - Throws: `CloudReadingError`, or `CancellationError` when the calling task is cancelled.
    @concurrent
    public func read(
        _ image: CGImage,
        with model: CloudModel,
        joinsLines: Bool = false,
        progress: (@Sendable (Int) -> Void)? = nil
    ) async throws -> CloudReading {
        let (endpoint, host, key) = try connection(for: model)
        let prepared = try Self.preparePicture(image, for: model.kind)
        let pieces = prepared.pieces
        let request = try Self.request(for: model, endpoint: endpoint, key: key, pieces: pieces, joinsLines: joinsLines)
        try Task.checkCancellation()

        let started = ContinuousClock.now
        let bytes = pieces.reduce(0) { $0 + $1.data.count }
        Log.cloud.notice("Cloud reading at \(host, privacy: .private) with \(model.model, privacy: .public) started: \(pieces.count, privacy: .public) pieces, \(bytes, privacy: .public) bytes, scale \(prepared.scale, privacy: .public)")
        do {
            let answer = try await streamedAnswer(to: request, from: model, progress: progress)
            let reading = try answer.reading(pieces: pieces.count, scale: prepared.scale)
            Log.cloud.notice("Cloud reading at \(host, privacy: .private) answered by \(reading.model, privacy: .public): \(reading.text.count, privacy: .public) characters, complete \(reading.isComplete, privacy: .public), tokens \(reading.inputTokens ?? -1, privacy: .public) in and \(reading.outputTokens ?? -1, privacy: .public) out, in \(String(describing: ContinuousClock.now - started), privacy: .public)")
            return reading
        } catch {
            throw Self.failure(error, of: "reading", at: host)
        }
    }

    private static func preparePicture(_ image: CGImage, for kind: CloudModel.Kind) throws -> CloudPicture.Prepared {
        do { return try CloudPicture.prepare(image, limits: .of(kind)) }
        catch { throw CloudReadingError.pictureUnusable }
    }

    /// Where a request to `model` goes and the key it carries.
    /// - Throws: `CloudReadingError.keyMissing` or `.notSetUp` when the model can't be asked as it is.
    func connection(for model: CloudModel) throws -> (endpoint: URL, host: String, key: String?) {
        let key = CloudModelStore.keyField(for: model).flatMap { secrets.secret($0, of: model.id) }
        if let issue = model.issue(hasKey: key != nil) {
            throw model.needsKey && key == nil && model.issue(hasKey: true) == nil ? CloudReadingError.keyMissing : CloudReadingError.notSetUp(issue)
        }
        guard let endpoint = model.endpoint, let host = endpoint.host() else { throw CloudReadingError.notSetUp("") }
        return (endpoint, host, key)
    }

    private static func checkResponse(_ response: URLResponse, stream: URLSession.AsyncBytes) async throws {
        guard let http = response as? HTTPURLResponse else { throw CloudReadingError.unexpectedAnswer }
        guard !(200..<300).contains(http.statusCode) else { return }
        var body = Data()
        for try await byte in stream {
            body.append(byte)
            if body.count >= 64 * 1024 { break }
        }
        throw CloudReadingError.from(status: http.statusCode, body: body)
    }

    /// The complete response body for DeepL and Lara. Like streaming, each request owns its session and lease.
    func bufferedAnswer(to request: URLRequest, origin: String?, traceDeepL: Bool = false) async throws -> Data {
        let lease = resources.acquire(.cloudReading)
        defer { lease.end() }
        let session = URLSession(configuration: makeConfiguration())
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request, delegate: CloudRedirect(origin: origin))
        guard let http = response as? HTTPURLResponse else { throw CloudReadingError.unexpectedAnswer }
        guard !(200..<300).contains(http.statusCode) else { return data }
        if traceDeepL {
            Log.cloud.notice("DeepL answered \(http.statusCode, privacy: .public), trace \(http.value(forHTTPHeaderField: "X-Trace-ID") ?? "none", privacy: .public)")
        }
        throw CloudReadingError.from(status: http.statusCode, body: data)
    }

    /// Sends `request` and takes in the answer as it streams, line by line: what reading a picture and translating text
    /// share. Holds a lease and a session of its own until the answer is in, fails, or the task is cancelled.
    /// - Parameter progress: Told how many characters have come so far, at most ten times a second, on a background queue.
    func streamedAnswer(to request: URLRequest, from model: CloudModel, progress: (@Sendable (Int) -> Void)?) async throws -> CloudAnswer {
        let lease = resources.acquire(.cloudReading)
        defer { lease.end() }
        let session = URLSession(configuration: makeConfiguration())
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request, delegate: CloudRedirect(origin: model.origin))
        try await Self.checkResponse(response, stream: stream)
        var answer = CloudAnswer(kind: model.kind, requestedModel: model.model)
        var reported = ContinuousClock.now
        for try await line in stream.lines {
            guard try answer.take(line: line) else { break }
            if let progress, ContinuousClock.now - reported >= .milliseconds(100) {
                reported = ContinuousClock.now
                progress(answer.text.count)
            }
        }
        return answer
    }

    /// What a failed request throws: the error as the person is told it, logged by its kind alone, never by the
    /// service's words, which can quote part of the key. A cancelled task stays a cancellation.
    static func failure(_ error: any Error, of what: String, at host: String) -> any Error {
        let mapped = CloudReadingError.from(error, host: host)
        if mapped is CancellationError {
            Log.cloud.notice("Cloud \(what, privacy: .public) at \(host, privacy: .private) cancelled")
        } else {
            let reason = (mapped as? CloudReadingError)?.logDescription ?? String(describing: type(of: mapped))
            Log.cloud.error("Cloud \(what, privacy: .public) at \(host, privacy: .private) failed: \(reason, privacy: .public)")
        }
        return mapped
    }

    // MARK: The request

    /// What the model is asked: the whole text once, as written, with structure only where the picture has it.
    static func instruction(pieces: Int, joinsLines: Bool = false) -> String {
        var lines: [String] = []
        if pieces > 1 {
            lines.append("The \(pieces) pictures above are consecutive parts of one tall picture, top to bottom. Each part overlaps the next by a few lines, so text at a join appears in both: write it once.")
        }
        if joinsLines {
            lines.append("Transcribe all the text in the picture, in reading order, exactly as written. Keep its language, spelling, and punctuation. Join the lines of each paragraph into one line, keeping the breaks between paragraphs, headings, list items, table rows, and lines of code. Don’t translate, correct, summarize, or describe it.")
        } else {
            lines.append("Transcribe all the text in the picture, in reading order, exactly as written. Keep its language, spelling, punctuation, and line breaks. Don’t translate, correct, summarize, or describe it.")
        }
        lines.append("Write tables as Markdown pipe tables, mathematical formulas as LaTeX between $ and $ (between $$ and $$ for a formula on a line of its own), and code with its indentation. Use no other Markdown.")
        lines.append("Answer with the transcription only, with nothing before or after it. If the picture has no text, answer with nothing.")
        return lines.joined(separator: "\n")
    }

    /// Anthropic's models that take an effort; a lower one makes a transcription quicker (not measured for reading).
    private static let effortModels = ["claude-fable-5", "claude-mythos-5", "claude-opus-5", "claude-sonnet-5", "claude-haiku-5", "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6", "claude-sonnet-4-6"]

    /// The models Anthropic's server-side fallback takes in its "default" form, on its own API only: a declined reading
    /// is read again by another model instead of coming back refused.
    private static let fallbackModels: Set<String> = ["claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5"]
    static let fallbackBeta = "server-side-fallback-2026-07-01"

    /// The Gemini API's host. Its models think before every answer and can't be told not to; a low reasoning effort
    /// keeps a reading or a translation quick, as a low effort does Anthropic's.
    private static let geminiHost = "generativelanguage.googleapis.com"

    /// What a request carries to the model, in order.
    enum Part {
        case text(String)
        case picture(CloudPicture.Piece)

        /// The message's content carrying `parts` in `kind`'s protocol. Text alone goes to Chat Completions as a plain
        /// string, which services whose models read no pictures take too.
        static func content(_ parts: [Part], for kind: CloudModel.Kind) -> Any {
            if kind == .openAICompatible, parts.count == 1, case .text(let text) = parts[0] { return text }
            return parts.map { $0.block(for: kind) }
        }

        /// The part as one block of a message's content in `kind`'s protocol.
        private func block(for kind: CloudModel.Kind) -> [String: Any] {
            switch (self, kind) {
            case (.text(let text), _):
                ["type": "text", "text": text]
            case (.picture(let piece), .openAICompatible):
                ["type": "image_url", "image_url": ["url": "data:\(piece.mediaType);base64,\(piece.data.base64EncodedString())"]]
            case (.picture(let piece), .anthropic):
                ["type": "image", "source": ["type": "base64", "media_type": piece.mediaType, "data": piece.data.base64EncodedString()]]
            }
        }
    }

    /// A reading's request: each piece of the picture (each after "Part n of m:" when there are several), then the
    /// instruction.
    static func request(for model: CloudModel, endpoint: URL, key: String?, pieces: [CloudPicture.Piece], joinsLines: Bool = false) throws -> URLRequest {
        var parts: [Part] = []
        for (index, piece) in pieces.enumerated() {
            if pieces.count > 1 { parts.append(.text("Part \(index + 1) of \(pieces.count):")) }
            parts.append(.picture(piece))
        }
        parts.append(.text(instruction(pieces: pieces.count, joinsLines: joinsLines)))
        return try request(for: model, endpoint: endpoint, key: key, parts: parts)
    }

    /// A request carrying `parts` in the model's protocol: the key where the protocol takes it, the model's name, the
    /// effort and the fallback where they apply, and the answer asked to stream.
    static func request(for model: CloudModel, endpoint: URL, key: String?, parts: [Part]) throws -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let identifier = model.model.trimmingCharacters(in: .whitespaces)
        let content = Part.content(parts, for: model.kind)
        var body: [String: Any]
        switch model.kind {
        case .openAICompatible:
            if let key, !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            // No length limit and no temperature: services name the first differently and some models refuse the second.
            body = ["model": identifier, "stream": true, "messages": [["role": "user", "content": content]]]
            if endpoint.host()?.lowercased() == geminiHost {
                body["reasoning_effort"] = "low"
            }
        case .anthropic:
            if let key, !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-api-key") }
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            // No thinking setting, temperature, or prefill: current models refuse each.
            body = ["model": identifier, "max_tokens": maxTokens, "stream": true, "messages": [["role": "user", "content": content]]]
            if effortModels.contains(where: identifier.hasPrefix) {
                body["output_config"] = ["effort": "low"]
            }
            if fallbackModels.contains(identifier), endpoint.host()?.lowercased() == "api.anthropic.com" {
                body["fallbacks"] = "default"
                request.setValue(fallbackBeta, forHTTPHeaderField: "anthropic-beta")
            }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        return request
    }
}

final class CloudRedirect: NSObject, URLSessionTaskDelegate {
    let origin: String?

    init(origin: String?) { self.origin = origin }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let sameOrigin = origin != nil && origin == request.url.flatMap(CloudModel.origin(of:))
        completionHandler(sameOrigin ? request : nil)
    }
}

public extension CloudReader {
    /// The words the test picture shows, which a model that reads pictures gives back.
    static let testText = "Hello from OhMyShot 7421"

    /// A small picture of `testText`, black on white at twice the size it would have on screen, for Settings' Test.
    static func testPicture() -> CGImage? {
        let width = 640, height = 120
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateUIFontForLanguage(.system, 40, nil) ?? CTFontCreateWithName("Helvetica" as CFString, 40, nil)
        let attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: testText, attributes: attributes))
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        context.textPosition = CGPoint(x: (CGFloat(width) - bounds.width) / 2 - bounds.minX, y: (CGFloat(height) - bounds.height) / 2 - bounds.minY)
        CTLineDraw(line, context)
        return context.makeImage()
    }

    /// Whether a model's answer to the test picture holds its words: the number and the app's name, whatever the
    /// spacing and case.
    static func answersTest(_ text: String) -> Bool {
        let compact = text.lowercased().filter { !$0.isWhitespace }
        return compact.contains("7421") && compact.contains("ohmyshot")
    }
}
