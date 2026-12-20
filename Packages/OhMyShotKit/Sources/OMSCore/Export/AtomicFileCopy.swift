import Foundation
import OMSMedia

extension AtomicFileCopy {
    /// Saves a copy of `source` at `destination`, chosen in a Save panel, and says how it went: a file already there stays
    /// as it was until the copy is whole. Choosing `source` itself leaves it as it is and saves nothing.
    public static func save(_ source: URL, as destination: URL) async -> SaveOutcome {
        await SaveOutcome.saving(into: destination.deletingLastPathComponent()) {
            try refuseSaving(over: source, at: destination)
            try await copy(from: source, to: destination)
            return destination
        }
    }
}
