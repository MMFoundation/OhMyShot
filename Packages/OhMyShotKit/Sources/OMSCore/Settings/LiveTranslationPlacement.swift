/// How Live Translate places translated text over the live screen: replacing the original text in place, or floating
/// adjacent to each original text block so both languages stay visible.
public enum LiveTranslationPlacement: String, CaseIterable, Identifiable, Codable, Sendable {
    case replace
    case beside

    public var id: String { rawValue }
}
