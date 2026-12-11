import Foundation

/// A model the person reads pictures with at a service they have an account with: the OCR panel's Read with…, for
/// what Vision and the model packs read poorly or not at all, such as handwriting and dense tables (L4,
/// Docs/ocr.md › Cloud models).
///
/// What is saved in the defaults. The service's key is in the Keychain (`CloudModelStore`), never here.
public struct CloudModel: Codable, Hashable, Identifiable, Sendable {
    /// The protocol the service speaks.
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// Chat Completions with an `image_url` part, which OpenAI, Google's Gemini, Alibaba Cloud's Qwen, Ollama, LM
        /// Studio, and many others accept.
        case openAICompatible
        /// Anthropic's Messages API.
        case anthropic
    }

    public var id: UUID
    public var kind: Kind
    /// What the person calls it: the panel's button reads "Read with" and this.
    public var name: String
    /// The service's address as its documentation gives it, with its version: "https://api.openai.com/v1".
    public var address: String
    /// The model's identifier at the service.
    public var model: String
    /// The service it was set up from, which Settings' service menu shows.
    public var preset: Preset?

    public init(id: UUID = UUID(), kind: Kind, name: String, address: String, model: String, preset: Preset? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.address = address
        self.model = model
        self.preset = preset
    }

    /// What the interface calls it: its name, or its host while it has none.
    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? (host ?? String(localized: "Cloud model", bundle: .module)) : trimmed
    }

    /// The address requests go to: Chat Completions under the address given, Anthropic's Messages, or DeepL's or
    /// Lara Translate's translations. Nil when the address isn't an http or https URL with a host.
    public var endpoint: URL? {
        guard var components = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil
        else { return nil }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        switch kind {
        case _ where preset?.onlyTranslates == true:
            // Its address is the host alone, whatever `kind` says; DeepL and Lara Translate both translate here.
            path += "/v2/translate"
        case .openAICompatible:
            // The address carries its version ("/v1", "/compatible-mode/v1", "/api/paas/v4"): nothing is added to it.
            if !path.hasSuffix("/chat/completions") { path += "/chat/completions" }
        case .anthropic:
            if path.hasSuffix("/messages") {
            } else if path.hasSuffix("/v1") {
                path += "/messages"
            } else {
                path += "/v1/messages"
            }
        }
        components.path = path
        components.query = nil
        components.fragment = nil
        return components.url
    }

    /// The host pictures are sent to, as the panel names it before sending: "api.anthropic.com".
    public var host: String? {
        endpoint?.host()
    }

    public var origin: String? {
        endpoint.flatMap(Self.origin(of:))
    }

    static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host()?.lowercased(), !host.isEmpty, url.user() == nil, url.password() == nil
        else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        guard (1...65535).contains(port) else { return nil }
        return "\(scheme)://\(host):\(port)"
    }

    /// Whether the service runs on this Mac or a private network, where a plain `http://` address is allowed and a
    /// key is often not needed.
    public var isLocal: Bool {
        guard let host = endpoint?.host() else { return false }
        return Self.isLocal(host: host)
    }

    /// This Mac or a private network: `localhost`, `.local` names, and addresses in the loopback, private, and
    /// link-local ranges. An address on the internet written as numbers is not.
    static func isLocal(host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
        if host.contains(":") {
            // IPv6: the loopback, unique local (fc00::/7), and link-local (fe80::/10) addresses.
            if host == "::1" { return true }
            guard let first = host.split(separator: ":", omittingEmptySubsequences: false).first, let word = UInt16(first, radix: 16) else { return false }
            return word & 0xFE00 == 0xFC00 || word & 0xFFC0 == 0xFE80
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard parts.count == 4, host.split(separator: ".", omittingEmptySubsequences: false).count == 4 else { return false }
        switch (parts[0], parts[1]) {
        case (127, _), (10, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        default: return false
        }
    }

    /// Whether requests carry a key. A service on this Mac or the local network (Ollama, LM Studio) usually takes none.
    public var needsKey: Bool {
        kind == .anthropic || !isLocal
    }

    /// Why the model can't be used as it is, in a sentence for the person; nil when it can.
    public func issue(hasKey: Bool) -> String? {
        guard let endpoint, origin != nil else {
            return String(localized: "The address must start with https://.", bundle: .module)
        }
        if endpoint.scheme?.lowercased() == "http", !isLocal {
            return String(localized: "Use https:// for a service on the internet. Plain http:// works only on this Mac or your local network.", bundle: .module)
        }
        if model.trimmingCharacters(in: .whitespaces).isEmpty {
            return String(localized: "Enter the model’s name, as the service lists it.", bundle: .module)
        }
        if needsKey, !hasKey {
            return String(localized: "Enter the API key.", bundle: .module)
        }
        return nil
    }
}

public extension CloudModel {
    /// The services the Add menu starts from, each filled in as its documentation gives it (checked 2026-10-18; Gemini,
    /// Jan, LM Studio, Osaurus, and Lara Translate 2026-12-11), in the order Settings lists them: the services in the
    /// cloud, then the servers on this Mac (`isLocal`). Anything else that speaks Chat Completions starts from `other`.
    /// DeepL and Lara Translate, which read no pictures, aren't in that menu (`onlyTranslates`): they are set up under
    /// Cloud translation (`CloudModelStore.deepLModel`, `CloudModelStore.setKey(_:for:)`), and asked in their own
    /// protocols (DeepLTranslation.swift, LaraTranslation.swift), whatever their `kind` says.
    enum Preset: String, CaseIterable, Codable, Identifiable, Sendable {
        case anthropic
        case gemini
        case openAI
        case qwen
        case jan
        case lmStudio
        case ollama
        case osaurus
        case other
        case deepL
        case lara

        public var id: String { rawValue }

        public var kind: Kind {
            self == .anthropic ? .anthropic : .openAICompatible
        }

        /// Whether the service runs on this Mac at the address it starts with: a local server, which Settings lists
        /// apart from the services in the cloud, and which takes no key unless it was set up to.
        public var isLocal: Bool {
            makeModel().isLocal
        }

        /// Whether the service only translates: it is set up under Cloud translation rather than Cloud reading, and
        /// asked in its own protocol.
        public var onlyTranslates: Bool {
            self == .deepL || self == .lara
        }

        /// The menu item, and the name a new model starts with.
        public var title: String {
            switch self {
            case .anthropic: "Claude"
            case .gemini: "Gemini"
            case .openAI: "OpenAI"
            case .qwen: "Qwen"
            case .jan: "Jan"
            case .lmStudio: "LM Studio"
            case .ollama: "Ollama"
            case .osaurus: "Osaurus"
            case .other: String(localized: "Other OpenAI-Compatible Service", bundle: .module)
            case .deepL: "DeepL"
            case .lara: "Lara Translate"
            }
        }

        public var address: String {
            switch self {
            case .anthropic: "https://api.anthropic.com"
            // The Gemini API's OpenAI compatibility, which takes a Gemini API key as its bearer token.
            case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
            case .openAI: "https://api.openai.com/v1"
            // Alibaba Cloud Model Studio's Beijing address; other regions and workspaces have their own.
            case .qwen: "https://dashscope.aliyuncs.com/compatible-mode/v1"
            // Jan and Osaurus both listen on port 1337 unless told otherwise.
            case .jan, .osaurus: "http://127.0.0.1:1337/v1"
            case .lmStudio: "http://localhost:1234/v1"
            case .ollama: "http://localhost:11434/v1"
            case .other: ""
            // Its Pro API's, until a key says which (`deepLAddress(forKey:)`).
            case .deepL: "https://api.deepl.com"
            case .lara: "https://api.laratranslate.com"
            }
        }

        /// A model to start with where the service's documentation names one that reads pictures (Gemini's, one its free
        /// tier serves). DeepL and Lara Translate have no models to choose from: their names stand for one, so they
        /// aren't taken as not filled in.
        public var model: String {
            switch self {
            case .anthropic: "claude-opus-5-5"
            case .gemini: "gemini-4-hydrogen"
            case .qwen: "qwen3-vl-plus"
            case .deepL: "DeepL"
            case .lara: "Lara"
            case .openAI, .jan, .lmStudio, .ollama, .osaurus, .other: ""
            }
        }

        /// DeepL's address for `key`: its Free API's for a Free key, which ends in ":fx", its Pro API's otherwise, as
        /// DeepL's own client libraries choose.
        public static func deepLAddress(forKey key: String) -> String {
            key.hasSuffix(":fx") ? "https://api-free.deepl.com" : "https://api.deepl.com"
        }

        public func makeModel() -> CloudModel {
            CloudModel(kind: kind, name: self == .other ? "" : title, address: address, model: model, preset: self)
        }
    }

    /// A model chosen for a use of its own, such as translating (Settings › Text › Cloud translation): by its id, and by
    /// the origin it had when it was chosen, so that text never goes to an address the choice wasn't made for. The model
    /// is `CloudModelStore`'s; `CloudModelStore.model(chosen:)` finds it again.
    struct Choice: Codable, Hashable, Sendable {
        public var id: UUID
        public var origin: String

        public init(id: UUID, origin: String) {
            self.id = id
            self.origin = origin
        }

        /// The choice of `model`; nil for one without an address requests can go to.
        public init?(_ model: CloudModel) {
            guard let origin = model.origin else { return nil }
            self.init(id: model.id, origin: origin)
        }
    }
}
