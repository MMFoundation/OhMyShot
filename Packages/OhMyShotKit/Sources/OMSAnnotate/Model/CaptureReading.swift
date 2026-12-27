/// Suggestions from a scan and whether any part of the scan was incomplete.
nonisolated public struct RedactionScanResult: Sendable, Equatable {
    public var suggestions: [RedactionSuggestion]
    public var isPartial: Bool

    public init(suggestions: [RedactionSuggestion], isPartial: Bool = false) {
        self.suggestions = suggestions
        self.isPartial = isPartial
    }
}

/// Redaction suggestions and highlighter lines in the capture's pixels, with a top-left origin.
/// The app's provider reads text on demand, shares that reading between tools and retries a
/// failed reading on the next request.
nonisolated public struct CaptureReading: Sendable {
    /// What reading finds better covered.
    public var redactionSuggestions: @Sendable () async throws -> [RedactionSuggestion]
    /// Optional coverage-aware scan that reports partial results when one pass times out.
    public var redactionScan: (@Sendable () async throws -> RedactionScanResult)?
    /// Where the lines of text lie, and the words in them.
    public var textLines: @Sendable () async throws -> [TextLine]

    public init(
        redactionSuggestions: @escaping @Sendable () async throws -> [RedactionSuggestion] = { [] },
        redactionScan: (@Sendable () async throws -> RedactionScanResult)? = nil,
        textLines: @escaping @Sendable () async throws -> [TextLine] = { [] }
    ) {
        self.redactionSuggestions = redactionSuggestions
        self.redactionScan = redactionScan
        self.textLines = textLines
    }

    public func scanRedactions() async throws -> RedactionScanResult {
        if let redactionScan {
            return try await redactionScan()
        }
        return RedactionScanResult(suggestions: try await redactionSuggestions(), isPartial: false)
    }
}
