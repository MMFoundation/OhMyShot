import Foundation
import Observation

/// The cloud model the person reads with, kept in the app's defaults with its key in the Keychain, and where it reads
/// by itself (Docs/ocr.md › Cloud models).
///
/// One active model at a time: choosing a service in Settings › Text switches to it while preserving each service's
/// saved configuration and Keychain key, and choosing Off disables cloud reading without discarding saved keys. Any
/// saved model set up with its key can translate text too (`configuredModels`, Settings › Text › Cloud translation),
/// as can the services that only translate, DeepL and Lara Translate, set up there.
@MainActor
@Observable
public final class CloudModelStore {
    /// The model, or nil while cloud reading is off.
    public private(set) var model: CloudModel?

    /// Whether every picture in the Recognized Text window is read with the model too, without its button.
    public var readsInPanel: Bool {
        didSet { defaults.set(readsInPanel ? model?.origin : nil, forKey: Key.readsInPanel) }
    }

    /// Whether Capture Text reads with the model (and copies this Mac's reading when it can't).
    public var readsCaptureText: Bool {
        didSet { defaults.set(readsCaptureText ? model?.origin : nil, forKey: Key.readsCaptureText) }
    }

    /// Whether a key is saved, without bringing its value into the interface: looked up once, then kept as keys are
    /// stored and removed here, so the interface never asks the Keychain again (a development build's Keychain asks
    /// the person each time after a rebuild).
    public private(set) var hasKey = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored public let secrets: any SecretStore
    /// Saved configurations per service preset so switching services or turning Off preserves Keychain keys.
    private var savedModels: [String: CloudModel] = [:]
    /// The saved models whose key was in the Keychain when it was last looked up or stored here, so the ones text can be
    /// translated with are told without asking the Keychain again (`configuredModels`).
    private var keyed: Set<UUID> = []

    /// Legacy unscoped field. Requests use only the account for the model's origin.
    public nonisolated static let keyField = "apiKey"

    public nonisolated static func keyField(for model: CloudModel) -> String? {
        model.origin.map { "\(keyField)/\($0)" }
    }

    private enum Key {
        static let model = "cloudModel"
        static let savedModels = "cloudModelsByPreset"
        static let readsInPanel = "cloudReadsInPanel"
        static let readsCaptureText = "cloudReadsCaptureText"
        static let keyed = "cloudModelsWithKey"
        /// The first cut's list of models, the one used last, and the hosts agreed to (34f042b).
        static let firstCutModels = "cloudModels"
        static let firstCutPreferred = "cloudModelPreferred"
        static let firstCutAgreed = "cloudModelsAgreed"
    }

    public init(defaults: UserDefaults = .standard, secrets: any SecretStore) {
        self.defaults = defaults
        self.secrets = secrets
        savedModels = defaults.data(forKey: Key.savedModels).flatMap { try? JSONDecoder().decode([String: CloudModel].self, from: $0) } ?? [:]
        let active = defaults.data(forKey: Key.model).flatMap { try? JSONDecoder().decode(CloudModel.self, from: $0) }
        model = active
        readsInPanel = active?.origin.map { defaults.string(forKey: Key.readsInPanel) == $0 } ?? false
        readsCaptureText = active?.origin.map { defaults.string(forKey: Key.readsCaptureText) == $0 } ?? false
        migrateFirstCut()
        if let model {
            savedModels[Self.presetKey(of: model)] = model
        }
        if let knownKeys = defaults.stringArray(forKey: Key.keyed) {
            keyed = Set(knownKeys.compactMap(UUID.init(uuidString:)))
            hasKey = model.flatMap(savedKey) != nil
        } else {
            // Saved before which ones have a key was kept: each is looked up once.
            let withKey = savedModels.values.filter { savedKey(for: $0) != nil }
            hasKey = withKey.contains { $0 == model }
            keyed = Set(withKey.map(\.id))
            defaults.set(keyed.map(\.uuidString).sorted(), forKey: Key.keyed)
        }
        if let model { note(hasKey: hasKey, for: model) }
    }

    private func savedKey(for model: CloudModel) -> String? {
        Self.keyField(for: model).flatMap { secrets.secret($0, of: model.id) }
    }

    /// Keeps the first cut's last model. Its old key has no verified origin and is not used.
    private func migrateFirstCut() {
        guard let data = defaults.data(forKey: Key.firstCutModels) else { return }
        let listed = (try? JSONDecoder().decode([CloudModel].self, from: data)) ?? []
        let preferred = defaults.string(forKey: Key.firstCutPreferred).flatMap(UUID.init(uuidString:))
        if model == nil, var kept = listed.first(where: { $0.id == preferred }) ?? listed.first {
            kept.preset = kept.preset ?? Self.preset(of: kept)
            model = kept
            persist()
        }
        for other in listed where other.id != model?.id {
            secrets.removeSecret(Self.keyField, of: other.id)
        }
        defaults.removeObject(forKey: Key.firstCutModels)
        defaults.removeObject(forKey: Key.firstCutPreferred)
        defaults.removeObject(forKey: Key.firstCutAgreed)
    }

    /// The service a model was set up from, by its protocol and address.
    static func preset(of model: CloudModel) -> CloudModel.Preset {
        if model.kind == .anthropic { return .anthropic }
        let host = model.host
        return [CloudModel.Preset.openAI, .qwen, .ollama].first { preset in
            preset.makeModel().host == host
        } ?? .other
    }

    /// The model, when it can read: set up, with a key where it needs one.
    public var usableModel: CloudModel? {
        guard let model, model.issue(hasKey: hasKey) == nil else { return nil }
        return model
    }

    /// The model Capture Text reads with, while that is on.
    public var captureTextModel: CloudModel? {
        readsCaptureText ? usableModel : nil
    }

    /// The models set up here that text can be translated with (Settings › Text › Cloud translation), one for each
    /// service in the order the service menu lists them, then DeepL and Lara Translate: the one cloud reading uses, and
    /// the one kept for each service switched away from, each with an address, a model's name, and a key where it needs
    /// one. The Keychain isn't asked: a key is known to be there from when it was last looked up or stored here, and one
    /// deleted from the Keychain since says so when the model is asked (`CloudReadingError.keyMissing`).
    public var configuredModels: [CloudModel] {
        CloudModel.Preset.allCases.compactMap { savedModels[$0.rawValue] }.filter { $0.issue(hasKey: keyed.contains($0.id)) == nil }
    }

    /// DeepL, set up apart from the service that reads pictures, since it only translates (Settings › Text › Cloud
    /// translation); nil until it is first chosen there.
    public var deepLModel: CloudModel? { savedModels[CloudModel.Preset.deepL.rawValue] }

    /// Whether DeepL's key is in the Keychain, as last looked up or stored here.
    public var hasDeepLKey: Bool { deepLModel.map { keyed.contains($0.id) } ?? false }

    /// DeepL, kept from now on, so that it can be chosen before its key is saved.
    public func prepareDeepL() -> CloudModel {
        prepare(.deepL)
    }

    /// The model kept for `preset`'s service: the one cloud reading uses, one switched away from, or one chosen in
    /// Cloud translation; nil for a service never chosen.
    public func savedModel(_ preset: CloudModel.Preset) -> CloudModel? {
        savedModels[preset.rawValue]
    }

    /// Whether `model`'s key is in the Keychain, as last looked up, stored, or removed here.
    public func hasSavedKey(_ model: CloudModel) -> Bool {
        keyed.contains(model.id)
    }

    /// The model kept for `preset`'s service, kept from now on (filled in as the service starts when there was none),
    /// so that it can be chosen in Cloud translation before it is set up.
    public func prepare(_ preset: CloudModel.Preset) -> CloudModel {
        if let model = savedModels[preset.rawValue] { return model }
        let model = preset.makeModel()
        savedModels[preset.rawValue] = model
        persist()
        return model
    }

    /// Stores `key` for the model kept for `preset`'s service, replacing the one there: what Settings' Test keeps for a
    /// service set up under Cloud translation (Lara Translate) once the service has taken it. Empty keeps the one there.
    /// - Throws: `SecretStoreError` if the Keychain refuses.
    public func setKey(_ key: String, for preset: CloudModel.Preset) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = prepare(preset)
        guard let field = Self.keyField(for: model), !key.isEmpty else { return }
        try secrets.setSecret(key, field: field, of: model.id)
        if self.model?.id == model.id { hasKey = true }
        note(hasKey: true, for: model)
    }

    /// Removes the saved service's key. Returns false when the Keychain refuses.
    @discardableResult
    public func clearKey(for preset: CloudModel.Preset) -> Bool {
        clearKey(of: savedModels[preset.rawValue])
    }

    /// DeepL as it would be with `key`, at that kind of key's address (`Preset.deepLAddress(forKey:)`): what Settings'
    /// Test checks the key at before `setDeepLKey` keeps both.
    public func deepLModel(forKey key: String) -> CloudModel {
        var model = prepareDeepL()
        model.address = CloudModel.Preset.deepLAddress(forKey: key.trimmingCharacters(in: .whitespacesAndNewlines))
        return model
    }

    /// Stores DeepL's key and keeps DeepL at that key's address, removing the key stored for its other address. Empty
    /// keeps the one there.
    /// - Throws: `SecretStoreError` if the Keychain refuses.
    public func setDeepLKey(_ key: String) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let previous = deepLModel.flatMap(Self.keyField(for:))
        let model = deepLModel(forKey: key)
        guard let field = Self.keyField(for: model) else { return }
        try secrets.setSecret(key, field: field, of: model.id)
        if let previous, previous != field { secrets.removeSecret(previous, of: model.id) }
        savedModels[CloudModel.Preset.deepL.rawValue] = model
        note(hasKey: true, for: model)
        persist()
    }

    /// Removes DeepL's key from the Keychain.
    @discardableResult
    public func clearDeepLKey() -> Bool {
        clearKey(for: .deepL)
    }

    /// The model `choice` names, while it is one of `configuredModels` at the origin it was chosen at; nil otherwise,
    /// as for a model whose address has changed since, whose key was removed, or that was never chosen.
    public func model(chosen choice: CloudModel.Choice?) -> CloudModel? {
        guard let choice else { return nil }
        return configuredModels.first { $0.id == choice.id && $0.origin == choice.origin }
    }

    /// Switches to the saved or fresh model for `preset`, preserving the previous service's configuration and Keychain
    /// key. Passing nil turns cloud reading off without deleting saved keys.
    public func choose(_ preset: CloudModel.Preset?) {
        let previousOrigin = model?.origin
        if let old = model {
            savedModels[Self.presetKey(of: old)] = old
        }
        if let preset {
            var next = savedModels[preset.rawValue] ?? preset.makeModel()
            next.preset = preset
            savedModels[preset.rawValue] = next
            if previousOrigin != next.origin || next.origin == nil {
                readsInPanel = false
                readsCaptureText = false
            }
            model = next
            hasKey = savedKey(for: next) != nil
            note(hasKey: hasKey, for: next)
        } else {
            model = nil
            hasKey = false
            readsInPanel = false
            readsCaptureText = false
        }
        persist()
    }

    /// Keeps the edited model; a change of origin invalidates automatic sending and selects a different key account.
    public func update(_ edited: CloudModel) {
        guard let model, edited.id == model.id, edited != model else { return }
        if model.origin != edited.origin {
            readsInPanel = false
            readsCaptureText = false
            hasKey = savedKey(for: edited) != nil
            note(hasKey: hasKey, for: edited)
        }
        self.model = edited
        savedModels[Self.presetKey(of: edited)] = edited
        persist()
    }

    /// Stores the model's key, replacing the one there. Empty keeps it.
    /// - Throws: `SecretStoreError` if the Keychain refuses.
    public func setKey(_ key: String) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let model, let field = Self.keyField(for: model), !key.isEmpty else { return }
        try secrets.setSecret(key, field: field, of: model.id)
        secrets.removeSecret(Self.keyField, of: model.id)
        hasKey = true
        note(hasKey: true, for: model)
    }

    /// Explicitly removes the active model's API key. A failed removal leaves Clear available.
    @discardableResult
    public func clearKey() -> Bool {
        clearKey(of: model, includingLegacy: true)
    }

    private func clearKey(of model: CloudModel?, includingLegacy: Bool = false) -> Bool {
        guard let model else { return true }
        guard let field = Self.keyField(for: model) else { return false }
        // Clear the obsolete field first so a failure never removes the usable key or its retry control.
        if includingLegacy, !secrets.removeSecretIfPresent(Self.keyField, of: model.id) { return false }
        guard secrets.removeSecretIfPresent(field, of: model.id) else { return false }
        if self.model?.id == model.id { hasKey = false }
        note(hasKey: false, for: model)
        return true
    }

    /// Keeps whether `model`'s key is in the Keychain, as just looked up, stored, or removed.
    private func note(hasKey: Bool, for model: CloudModel) {
        let changed = hasKey ? keyed.insert(model.id).inserted : keyed.remove(model.id) != nil
        if changed { defaults.set(keyed.map(\.uuidString).sorted(), forKey: Key.keyed) }
    }

    /// The saved key, with `key` for this model as though saved: what Settings' Test reads with before it is stored.
    public func secrets(typing key: String?, for model: CloudModel) -> any SecretStore {
        let typed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let snapshot = InMemorySecretStore()
        if let field = Self.keyField(for: model), let value = typed.isEmpty ? savedKey(for: model) : typed {
            try? snapshot.setSecret(value, field: field, of: model.id)
        }
        return snapshot
    }

    private static func presetKey(of model: CloudModel) -> String {
        (model.preset ?? preset(of: model)).rawValue
    }

    private func persist() {
        if let model {
            defaults.set(try? JSONEncoder().encode(model), forKey: Key.model)
        } else {
            defaults.removeObject(forKey: Key.model)
        }
        if savedModels.isEmpty {
            defaults.removeObject(forKey: Key.savedModels)
        } else {
            defaults.set(try? JSONEncoder().encode(savedModels), forKey: Key.savedModels)
        }
    }
}
