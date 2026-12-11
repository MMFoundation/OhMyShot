import OMSCore
import SwiftUI

extension CloudModel.Preset {
    /// The service's model as `store` keeps it, or as it starts for a service never chosen: what Settings' menus list
    /// the service by, under the heading its address puts it.
    func model(in store: CloudModelStore) -> CloudModel {
        store.savedModel(self) ?? makeModel()
    }
}

/// What Settings › Text › Cloud translation's menu offers: Off, or a service, by the model kept for it
/// (`CloudModelStore.savedModel(_:)`).
enum CloudTranslationChoice: Hashable {
    case off
    case service(CloudModel.Preset)
}

/// Settings › Text › Cloud translation's menu: Off, then each service under a heading: Translation Services (DeepL,
/// Lara Translate), Cloud AI, and Local AI, the models served on this Mac or the local network, so the ones that keep
/// the text off the internet are told apart. Every AI service is listed, set up under Cloud reading or not: by the model
/// kept for it once it can translate ("Claude · claude-opus-5-5"), else by its name; Other only once it has an address,
/// under the heading its address puts it.
struct CloudTranslationMenu: View {
    let store: CloudModelStore

    /// An AI service the menu lists, by the model kept for it, or as it starts for a service never chosen.
    struct Offer: Identifiable {
        let preset: CloudModel.Preset
        let model: CloudModel

        var id: CloudModel.Preset { preset }
    }

    var body: some View {
        let ready = Set(store.configuredModels.map(\.id))
        let offers = Self.offers(in: store)
        Text("Off", bundle: .module).tag(CloudTranslationChoice.off)
        Section {
            ForEach(CloudModel.Preset.allCases.filter(\.onlyTranslates)) { preset in
                Text(verbatim: preset.title).tag(CloudTranslationChoice.service(preset))
            }
        } header: {
            Text("Translation Services", bundle: .module)
        }
        Section {
            ForEach(offers.filter { !$0.model.isLocal }) { offer in
                Text(verbatim: Self.title(of: offer.model, ready: ready.contains(offer.model.id))).tag(CloudTranslationChoice.service(offer.preset))
            }
        } header: {
            Text("Cloud AI", bundle: .module)
        }
        Section {
            ForEach(offers.filter(\.model.isLocal)) { offer in
                Text(verbatim: Self.title(of: offer.model, ready: ready.contains(offer.model.id))).tag(CloudTranslationChoice.service(offer.preset))
            }
        } header: {
            Text("Local AI", bundle: .module)
        }
    }

    /// The AI services, in Cloud reading's order: each by the model kept for it, or a fresh one for a service never
    /// chosen; Other, which has no address to start with, only once it has one.
    static func offers(in store: CloudModelStore) -> [Offer] {
        CloudModel.Preset.allCases.filter { !$0.onlyTranslates }.compactMap { preset in
            let model = preset.model(in: store)
            return model.origin == nil ? nil : Offer(preset: preset, model: model)
        }
    }

    /// An item's title: the model's name, and the model's own once it can translate.
    static func title(of model: CloudModel, ready: Bool) -> String {
        ready ? "\(model.displayName) · \(model.model)" : model.displayName
    }
}

/// Settings › Text › Cloud translation, while Lara Translate is chosen: its access key, the ID and the secret Lara makes
/// as a pair, typed under the menu and kept in the Keychain once Test has traded them for a token at Lara, which
/// translates nothing. A saved key shows a lock and a small Clear, which asks first, as DeepL's does.
struct LaraKeySetting: View {
    let store: CloudModelStore
    @State private var id = ""
    @State private var secret = ""
    @State private var test = SettingsTestState.idle
    @State private var testTask: Task<Void, Never>?
    @State private var confirmingClearKey = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    label(Text("Access key ID", bundle: .module))
                    TextField(text: typing($id), prompt: prompt) { Text("Access key ID", bundle: .module) }
                        .labelsHidden()
                        .onSubmit(runTest)
                        .frame(width: 250)
                }
                GridRow {
                    label(Text("Access key secret", bundle: .module))
                    HStack(spacing: 6) {
                        SecureField(text: typing($secret), prompt: prompt) { Text("Access key secret", bundle: .module) }
                            .labelsHidden()
                            .onSubmit(runTest)
                        if hasKey {
                            Image(systemName: "lock.fill")
                                .foregroundStyle(.secondary)
                                .help(Text("Saved in the Keychain. Type a new key to replace it.", bundle: .module))
                                .accessibilityHidden(true)
                            Button {
                                confirmingClearKey = true
                            } label: {
                                Text("Clear", bundle: .module)
                            }
                            .controlSize(.small)
                            .help(Text("Remove saved API key from the Keychain", bundle: .module))
                        }
                    }
                    .frame(width: 250)
                }
            }
            if typedKey != nil {
                SettingsWarning(Text("This key isn’t saved yet. Press Test to check it and save it.", bundle: .module))
                    .frame(maxWidth: 340, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isTyping || !hasKey {
                SettingsWarning(Text("Enter the access key ID and secret.", bundle: .module))
                    .frame(maxWidth: 340, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SettingsTestRow(state: test, title: Text("Test", bundle: .module), cancel: cancelTest, run: runTest)
        }
        .confirmationDialog(
            Text("Remove saved API key?", bundle: .module),
            isPresented: $confirmingClearKey,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                store.clearKey(for: .lara)
                id = ""
                secret = ""
                cancelTest()
            } label: {
                Text("Remove Key", bundle: .module)
            }
        } message: {
            Text("The API key saved for \(CloudModel.Preset.lara.title) will be deleted from the Keychain.", bundle: .module)
        }
        .onDisappear {
            cancelTest()
            id = ""
            secret = ""
        }
    }

    /// Whether Lara's key is in the Keychain, as last looked up or stored.
    private var hasKey: Bool {
        store.savedModel(.lara).map { store.hasSavedKey($0) } ?? false
    }

    private var prompt: Text {
        hasKey ? Text("Saved in Keychain", bundle: .module) : Text("Required", bundle: .module)
    }

    /// The key typed in both fields, not yet saved; nil while either is empty, as spaces alone are.
    private var typedKey: LaraAccessKey? {
        let key = LaraAccessKey(id: id, secret: secret)
        return key.id.isEmpty || key.secret.isEmpty ? nil : key
    }

    /// Whether anything but spaces is typed in either field.
    private var isTyping: Bool {
        !(id + secret).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func label(_ text: Text) -> some View {
        text
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }

    /// A field's text, whose change stops a Test under way.
    private func typing(_ text: Binding<String>) -> Binding<String> {
        Binding(get: { text.wrappedValue }, set: {
            guard $0 != text.wrappedValue else { return }
            cancelTest()
            text.wrappedValue = $0
        })
    }

    private func cancelTest() {
        testTask?.cancel()
        testTask = nil
        test = .idle
    }

    /// Asks Lara for a token with the typed key, or else the saved one, and keeps a typed key Lara takes. Getting a token
    /// translates nothing (`CloudReader.checkLaraKey`).
    private func runTest() {
        cancelTest()
        let typed = typedKey
        guard typed != nil || (!isTyping && hasKey) else {
            test = .failed(String(localized: "Enter the access key ID and secret.", bundle: .module))
            return
        }
        let model = store.prepare(.lara)
        let reader = CloudReader(secrets: store.secrets(typing: typed?.stored, for: model), sessionConfiguration: CloudReader.testConfiguration)
        test = .running
        testTask = Task {
            do {
                try await reader.checkLaraKey(with: model)
                guard !Task.isCancelled else { return }
                if let typed {
                    try store.setKey(typed.stored, for: .lara)
                    id = ""
                    secret = ""
                }
                test = .succeeded(String(localized: "Lara Translate accepted the access key.", bundle: .module))
            } catch {
                guard !Task.isCancelled else { return }
                test = error is CancellationError ? .idle : .failed(error.localizedDescription)
            }
        }
    }
}
