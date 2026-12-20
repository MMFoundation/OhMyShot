import Foundation

/// What the Share extension asks of the app once it has put the pictures a person shared in the Share Inbox:
/// `<scheme>://share?id=<batch>&action=annotate` (or `pin`).
///
/// It is not one of the CleanShot-compatible commands and is kept out of `AutomationCommand`: choosing
/// OhMyShot in a Share menu is the approval, so it does not go through the automation gate, and Settings'
/// Automation switch does not turn it off. The URL carries no path; the batch is a name the app looks up in
/// its own inbox (see `ShareInbox`), and nothing else can be reached through it.
public struct ShareHandoff: Equatable, Sendable {
    public enum Action: String, Sendable, CaseIterable {
        /// Open each picture in the editor.
        case annotate
        /// Pin each picture to the screen.
        case pin
        /// Recognize text in the shared picture(s).
        case recognizeText = "recognize-text"
    }

    public static let host = "share"

    public let batch: UUID
    public let action: Action

    public init(batch: UUID, action: Action) {
        self.batch = batch
        self.action = action
    }

    public func url(scheme: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = Self.host
        components.queryItems = [URLQueryItem(name: "id", value: batch.uuidString), URLQueryItem(name: "action", value: action.rawValue)]
        return components.url ?? URL(string: "\(scheme)://\(Self.host)")!
    }

    /// Whether `url` is a hand-over, whatever else is wrong with it.
    public static func isHandoff(_ url: URL, scheme: String) -> Bool {
        url.scheme?.lowercased() == scheme.lowercased() && url.host(percentEncoded: false)?.lowercased() == host
    }
}
