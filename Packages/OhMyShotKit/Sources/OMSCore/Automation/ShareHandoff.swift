import Foundation

extension ShareHandoff {
    public static func parse(_ url: URL, scheme: String) -> Result<ShareHandoff, AutomationURLError> {
        guard url.scheme?.lowercased() == scheme.lowercased() else { return .failure(.wrongScheme(url.scheme)) }
        guard isHandoff(url, scheme: scheme) else { return .failure(.unknownCommand(url.host(percentEncoded: false) ?? "")) }
        var parameters: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            parameters[item.name.lowercased()] = item.value ?? ""
        }
        guard let rawID = parameters["id"] else { return .failure(.missingParameter("id")) }
        guard let batch = UUID(uuidString: rawID) else { return .failure(.invalidParameter(name: "id", value: rawID)) }
        guard let rawAction = parameters["action"] else { return .failure(.missingParameter("action")) }
        guard let action = Action(rawValue: rawAction.lowercased()) else {
            return .failure(.invalidParameter(name: "action", value: rawAction))
        }
        return .success(ShareHandoff(batch: batch, action: action))
    }
}
