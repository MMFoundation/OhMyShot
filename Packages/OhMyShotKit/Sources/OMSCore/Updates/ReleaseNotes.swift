import Foundation

/// Release notes travel inside the signed app, so the welcome window works offline.
public enum ReleaseNotes {
    public struct Edition: Identifiable, Sendable {
        public var id: String { version }
        public let version: String
        public fileprivate(set) var date: Date?
        private let body: String
        private let references: String

        public init(version: String, date: Date? = nil, markdown: String, references: String = "") {
            self.version = version
            self.date = date
            body = markdown
            self.references = references
        }

        // Share the changelog's link definitions across editions. Only the open one needs Markdown rendering.
        public var markdown: String { references.isEmpty ? body : body + "\n\n" + references }
    }

    /// The installed release and its predecessors, newest first. A missing translation affects only that version.
    public static func history(localized: String?, fallback: String, through version: String) -> [Edition] {
        let releases = editions(in: fallback)
        let translations = Dictionary(uniqueKeysWithValues: (localized.map(editions) ?? []).map { ($0.version, $0) })
        guard let start = releases.firstIndex(where: { $0.version == version }) else {
            return translations[version].map { [$0] } ?? []
        }
        return releases[start...].compactMap { release in
            guard release.version != "Unreleased" else { return nil }
            guard var translated = translations[release.version] else { return release }
            translated.date = release.date ?? translated.date
            return translated
        }
    }

    public static func section(in changelog: String, version: String) -> String? {
        editions(in: changelog).first { $0.version == version }?.markdown
    }

    private static func editions(in changelog: String) -> [Edition] {
        let day = Date.ISO8601FormatStyle().year().month().day()
        var entries: [(version: String, date: Date?, lines: [String])] = []
        var definitions: [String] = []
        var inCode = false
        for line in changelog.components(separatedBy: .newlines) {
            if line.hasPrefix("```") { inCode.toggle() }
            if !inCode, line.hasPrefix("## ["), let end = line.firstIndex(of: "]") {
                let version = String(line.dropFirst(4).prefix(upTo: end))
                let suffix = line[line.index(after: end)...]
                guard !version.isEmpty, suffix.isEmpty || suffix.hasPrefix(" - ") else { continue }
                entries.append((version, try? day.parse(String(suffix.dropFirst(3))), []))
            } else if !inCode, line.hasPrefix("["), line.contains("]: ") {
                definitions.append(line)
            } else if !entries.isEmpty {
                entries[entries.count - 1].lines.append(line)
            }
        }
        let references = definitions.joined(separator: "\n")
        var seen = Set<String>()
        return entries.compactMap { entry in
            let body = entry.lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty, seen.insert(entry.version).inserted else { return nil }
            return Edition(version: entry.version, date: entry.date, markdown: body, references: references)
        }
    }

    /// Use a translation only when it contains this release; an older translation must not hide newer notes.
    public static func localizedSection(_ localized: String?, fallback: String, version: String) -> String? {
        localized.flatMap { section(in: $0, version: version) } ?? section(in: fallback, version: version)
    }

    /// Resolve reference-style links as well as ordinary inline Markdown, using the whole document's definitions.
    public static func inline(_ text: String, referencesIn document: String) -> AttributedString {
        let definitions = document.components(separatedBy: .newlines).filter { $0.hasPrefix("[") && $0.contains("]: ") }.joined(separator: "\n")
        return (try? AttributedString(markdown: text + "\n\n" + definitions)) ?? AttributedString(text)
    }

    public static func shouldShow(previousBuild: String?, currentBuild: String, onboardingPending: Bool = false) -> Bool {
        // Fresh installs show Getting Started instead of stacking What's New on top; existing users upgrading from a
        // release before `seenBuild` existed (where onboarding isn't pending) still see What's New once.
        guard !onboardingPending else { return false }
        guard let previousBuild else { return true }
        return currentBuild.compare(previousBuild, options: .numeric) == .orderedDescending
    }
}

/// Only the project's release assets may be routed through the first-party transport.
public enum UpdateTransport {
    public static let feed = URL(string: "https://www.ohmyshot.org/updates/appcast")!
    public static let fallbackFeed = URL(string: "https://github.com/MMFoundation/OhMyShot/releases/latest/download/appcast.xml")!

    public static func mirroredDownload(_ url: URL) -> URL? {
        guard url.scheme == "https", url.host == "github.com", url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        let parts = url.pathComponents
        guard parts.count == 7, parts[1].lowercased() == "mmfoundation", parts[2].lowercased() == "ohmyshot",
              parts[3] == "releases", parts[4] == "download",
              parts[5].range(of: #"^v\d+\.\d+\.\d+$"#, options: .regularExpression) != nil,
              parts[6] == "OhMyShot-\(parts[5].dropFirst()).zip" else { return nil }
        return URL(string: "https://www.ohmyshot.org/updates/download/\(parts[5])/\(parts[6])")
    }
}
