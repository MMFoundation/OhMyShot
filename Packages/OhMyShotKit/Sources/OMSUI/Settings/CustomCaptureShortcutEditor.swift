import AppKit
import Foundation
import KeyboardShortcuts
import OMSCore
import SwiftUI

/// Modal sheet for creating or editing a user-defined capture shortcut and its per-shortcut overrides.
struct CustomCaptureShortcutEditor: View {
    @State var draft: CustomCaptureShortcut
    let isNew: Bool
    let settings: SettingsStore
    let store: CustomCaptureShortcutStore
    let hasDestination: Bool
    let backgrounds: SettingsDependencies.Backgrounds
    let onSaved: (_ shortcut: CustomCaptureShortcut, _ cleared: [KeyboardShortcuts.Name]) -> Void
    let close: () -> Void

    @State private var recordedShortcut: AssignedShortcut?

    init(
        initial: CustomCaptureShortcut,
        isNew: Bool,
        settings: SettingsStore,
        store: CustomCaptureShortcutStore,
        hasDestination: Bool,
        backgrounds: SettingsDependencies.Backgrounds,
        onSaved: @escaping (CustomCaptureShortcut, [KeyboardShortcuts.Name]) -> Void,
        close: @escaping () -> Void
    ) {
        var draft = initial
        draft.pruneInapplicableOverrides()
        _draft = State(initialValue: draft)
        self.isNew = isNew
        self.settings = settings
        self.store = store
        self.hasDestination = hasDestination
        self.backgrounds = backgrounds
        self.onSaved = onSaved
        self.close = close
        let currentShortcut = HotkeyCenter.assignedShortcut(for: initial.keyboardShortcutName)
        _recordedShortcut = State(initialValue: currentShortcut)
    }

    var body: some View {
        let options = draft.resolved(with: settings, hasUploadDestination: hasDestination)
        VStack(spacing: 0) {
            Text(isNew ? String(localized: "New Capture Shortcut", bundle: .module) : String(localized: "Edit Capture Shortcut", bundle: .module))
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)

            SettingsPane(spacing: 10) {
                identitySection
                SettingsDivider()
                CustomShortcutAfterCaptureSection(
                    draft: $draft,
                    settings: settings,
                    hasDestination: hasDestination,
                    options: options
                )
                SettingsDivider()
                CustomShortcutCaptureSection(draft: $draft, settings: settings, allowsTextSnap: options.allowsShortcutTextSnap)
                SettingsDivider()
                CustomShortcutOutputSection(
                    draft: $draft,
                    settings: settings,
                    backgrounds: backgrounds
                )
            }

            Divider()
            footer
        }
        .frame(width: max(paneWidth, 540))
        .frame(minHeight: 460, idealHeight: 590, maxHeight: 720)
        .onChange(of: draft.mode) { _, _ in
            draft.pruneInapplicableOverrides()
        }
        .onChange(of: draft.afterCapture.annotate) { _, _ in
            draft.pruneInapplicableOverrides()
        }
    }

    @ViewBuilder
    private var identitySection: some View {
        EditorRow(Text("Name", bundle: .module)) {
            TextField(text: $draft.name, prompt: Text(verbatim: draft.suggestedTitle)) {
                Text("Name", bundle: .module)
            }
            .labelsHidden()
        }
        EditorRow(Text("Shortcut", bundle: .module), fills: false) {
            VStack(alignment: .leading, spacing: 4) {
                ShortcutRecorder(shortcut: $recordedShortcut)
                    .accessibilityLabel(Text("Shortcut", bundle: .module))
                if let conflictMessage = pendingConflictMessage {
                    Text(conflictMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        EditorRow(Text("Capture", bundle: .module), fills: false) {
            Picker(selection: $draft.mode) {
                ForEach(CustomCaptureShortcut.Mode.allCases, id: \.self) { mode in
                    Text(verbatim: mode.title).tag(mode)
                }
            } label: {
                Text("Capture", bundle: .module)
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private var footer: some View {
        HStack {
            Button {
                draft.resetOverrides()
            } label: {
                Text("Reset Overrides", bundle: .module)
            }
            .disabled(!draft.hasOverrides)
            Spacer()
            Button(role: .cancel, action: close) {
                Text("Cancel", bundle: .module)
            }
            .keyboardShortcut(.cancelAction)
            Button(action: save) {
                Text("Save", bundle: .module)
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var pendingConflictMessage: String? {
        guard let recordedShortcut else { return nil }
        let ownName = draft.keyboardShortcutName
        let allNames = HotkeyCenter.allShortcutNames(customShortcuts: store.shortcuts)
        let conflicting = allNames.filter { $0 != ownName && HotkeyCenter.assignedShortcut(for: $0) == recordedShortcut }
        let titles = ShortcutsSettingsView.shortcutTitles(for: conflicting, customShortcuts: store.shortcuts)
        guard !titles.isEmpty else { return nil }
        let list = ListFormatter.localizedString(byJoining: titles)
        return String(localized: "Will replace the shortcut for \(list) when saved.", bundle: .module)
    }

    private func save() {
        var finalized = draft
        finalized.name = finalized.name.trimmingCharacters(in: .whitespacesAndNewlines)
        finalized.output.background = backgrounds.snapshot.resolved(finalized.output.background)
        guard let saved = store.save(finalized) else { return }
        let cleared = HotkeyCenter.clearOtherAssignments(
            of: recordedShortcut,
            keeping: saved.keyboardShortcutName,
            among: HotkeyCenter.allShortcutNames(customShortcuts: store.shortcuts)
        )
        HotkeyCenter.setAssignedShortcut(recordedShortcut, for: saved.keyboardShortcutName)
        onSaved(saved, cleared)
        close()
    }
}

// MARK: - After Capture Section

private struct CustomShortcutAfterCaptureSection: View {
    @Binding var draft: CustomCaptureShortcut
    let settings: SettingsStore
    let hasDestination: Bool
    let options: ResolvedCaptureOptions

    private var annotateChoices: [CustomCaptureShortcut.AnnotateMode] {
        draft.mode.supportsInPlaceAnnotation
            ? [.none, .editor, .inPlace]
            : [.none, .editor]
    }

    private var suppressesDefaults: Bool {
        draft.afterCapture.suppressesStandardDefaults
    }

    var body: some View {
        EditorRow(
            Text("Annotate", bundle: .module),
            info: draft.mode.supportsInPlaceAnnotation
                ? Text("Open in Editor opens the capture in the annotation window. Mark Up in Place lets you draw directly on the frozen screen.", bundle: .module)
                : nil,
            fills: false
        ) {
            Picker(selection: $draft.afterCapture.annotate) {
                ForEach(annotateChoices, id: \.self) { choice in
                    Text(verbatim: choice.title).tag(choice)
                }
            } label: {
                Text("Annotate", bundle: .module)
            }
            .labelsHidden()
            .fixedSize()
        }

        if draft.afterCapture.annotate != .inPlace {
            EditorRow(Text("Pin", bundle: .module), fills: false) {
                Toggle(isOn: $draft.afterCapture.pin) {
                    Text("Pin to screen", bundle: .module)
                }
            }
            OptionalBoolPicker(
                selection: $draft.afterCapture.copy,
                label: Text("Copy", bundle: .module),
                defaultIsOn: !suppressesDefaults && settings.copyAfterCapture && !(options.uploads && settings.copyLinkAfterUpload)
            )
            OptionalBoolPicker(
                selection: $draft.afterCapture.save,
                label: Text("Save", bundle: .module),
                defaultIsOn: suppressesDefaults ? false : settings.saveAfterCapture
            )
            OptionalBoolPicker(
                selection: $draft.afterCapture.showQuickAccess,
                label: Text("Quick Access", bundle: .module),
                defaultIsOn: suppressesDefaults ? false : settings.showQuickAccess
            )
            if hasDestination || draft.afterCapture.upload != nil {
                OptionalBoolPicker(
                    selection: $draft.afterCapture.upload,
                    label: Text("Upload", bundle: .module),
                    defaultIsOn: !suppressesDefaults && hasDestination && settings.uploadAfterCapture
                )
            }
            if let warning = options.shortcutOutputWarning(hasDestination: hasDestination, keepsHistory: settings.historyRetention != .never) {
                Label {
                    Text(verbatim: warning)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .font(.callout)
                .gridCellColumns(2)
            }
        }
    }
}

extension ResolvedCaptureOptions {
    /// In-place annotation always uses a frozen frame, even when ordinary captures use the live screen.
    var allowsShortcutTextSnap: Bool { freezesScreen || annotate == .inPlace }

    func shortcutOutputWarning(hasDestination: Bool, keepsHistory: Bool) -> String? {
        if explicitlyUploads, !hasDestination {
            return String(localized: "This shortcut requires an upload destination. Add one in Settings › Uploads & Sharing or turn off Upload.", bundle: .module)
        }
        if !copies, !saves, !uploads, !pins, !showsQuickAccess, annotate == .none {
            if keepsHistory { return String(localized: "Captures go only to History.", bundle: .module) }
            return String(localized: "This shortcut has no output. Turn on an action such as Copy or Save to keep the capture.", bundle: .module)
        }
        return nil
    }
}

// MARK: - Capture Behavior Section

private struct CustomShortcutCaptureSection: View {
    @Binding var draft: CustomCaptureShortcut
    let settings: SettingsStore
    let allowsTextSnap: Bool
    @State private var showsMoreCapture = false

    private var hasMoreCaptureOverrides: Bool {
        draft.capture.snapSelectionToText != nil || draft.capture.hidesDesktopIcons != nil
            || draft.capture.windowShadow != nil || draft.capture.windowBackground != nil
    }

    private var showsMoreCaptureDisclosure: Bool {
        draft.mode.supportsTextSnap || draft.mode.supportsDesktopIconHide || (draft.mode.supportsWindowOptions && draft.mode != .window)
    }

    var body: some View {
        if draft.mode.supportsPointer {
            OptionalBoolPicker(
                selection: $draft.capture.showsPointer,
                label: Text("Show pointer", bundle: .module),
                defaultIsOn: settings.screenshotShowsCursor,
                onTitle: String(localized: "Show", bundle: .module),
                offTitle: String(localized: "Hide", bundle: .module)
            )
        }
        if draft.mode.supportsFreeze && draft.afterCapture.annotate != .inPlace {
            OptionalBoolPicker(
                selection: $draft.capture.freezeScreen,
                label: Text("Freeze the screen", bundle: .module),
                defaultIsOn: settings.freezeScreen,
                onTitle: String(localized: "Freeze", bundle: .module),
                offTitle: String(localized: "Live", bundle: .module)
            )
        }
        if draft.mode.supportsSelection {
            CustomShortcutSelectionRow(selection: $draft.capture.selection)
        }
        if draft.mode.supportsLoupe {
            loupeRow
        }
        if draft.mode == .selfTimer {
            selfTimerRow
        }
        if draft.mode == .window {
            windowRows
        }
        if showsMoreCaptureDisclosure {
            GridRow {
                DisclosureGroup(isExpanded: $showsMoreCapture) {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                        if draft.mode.supportsTextSnap {
                            OptionalBoolPicker(
                                selection: $draft.capture.snapSelectionToText,
                                label: Text("Snap to text", bundle: .module),
                                defaultIsOn: settings.snapSelectionToText,
                                disabledReason: allowsTextSnap ? nil : Text("Requires Freeze the screen.", bundle: .module)
                            )
                        }
                        if draft.mode.supportsDesktopIconHide {
                            OptionalBoolPicker(
                                selection: $draft.capture.hidesDesktopIcons,
                                label: Text("Desktop icons", bundle: .module),
                                defaultIsOn: settings.hidesDesktopIconsWhileCapturing,
                                onTitle: String(localized: "Hide", bundle: .module),
                                offTitle: String(localized: "Show", bundle: .module)
                            )
                        }
                        if draft.mode.supportsWindowOptions && draft.mode != .window {
                            windowRows
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    Text("More capture options", bundle: .module)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .gridCellColumns(2)
            }
            .onAppear {
                if hasMoreCaptureOverrides { showsMoreCapture = true }
            }
        }
    }

    private var loupeRow: some View {
        EditorRow(Text("Magnifier", bundle: .module), fills: false) {
            HStack(spacing: 6) {
                OverridePicker(
                    selection: $draft.capture.loupeStyle, label: Text("Magnifier", bundle: .module),
                    inherited: Text("Default (\(settings.captureLoupeStyle.title))", bundle: .module),
                    choices: CaptureLoupeStyle.allCases
                ) { Text(verbatim: $0.title) }
                if (draft.capture.loupeStyle ?? settings.captureLoupeStyle) == .actualSize {
                    OverridePicker(
                        selection: $draft.capture.loupeSize, label: Text("Size", bundle: .module),
                        inherited: Text("Default (\(settings.captureLoupeSize.title))", bundle: .module),
                        choices: CaptureLoupeSize.allCases
                    ) { Text(verbatim: $0.title) }
                }
            }
        }
    }

    private var selfTimerRow: some View {
        EditorRow(Text("Delay", bundle: .module), fills: false) {
            OverridePicker(
                selection: $draft.capture.selfTimerDelay, label: Text("Delay", bundle: .module),
                inherited: Text("Default (\(settings.selfTimerDelay) seconds)", bundle: .module),
                choices: SettingsStore.selfTimerDelays
            ) { Text("\($0) seconds", bundle: .module) }
        }
    }

    @ViewBuilder
    private var windowRows: some View {
        OptionalBoolPicker(
            selection: $draft.capture.windowShadow,
            label: Text("Window shadow", bundle: .module),
            defaultIsOn: settings.windowShadow
        )
        EditorRow(Text("Window background", bundle: .module), fills: false) {
            OverridePicker(
                selection: $draft.capture.windowBackground, label: Text("Window background", bundle: .module),
                inherited: Text("Default (\(Self.windowBackgroundTitle(settings.windowBackground)))", bundle: .module),
                choices: WindowBackground.allCases
            ) { Text(verbatim: Self.windowBackgroundTitle($0)) }
        }
    }

    private static func windowBackgroundTitle(_ background: WindowBackground) -> String {
        switch background {
        case .asScreenshots: String(localized: "Screenshot background", bundle: .module)
        case .transparent: String(localized: "Transparent background", bundle: .module)
        case .desktopWallpaper: String(localized: "Desktop wallpaper", bundle: .module)
        }
    }
}

// MARK: - Selection Style Row (Free / Aspect Ratio / Fixed Size)

struct CustomShortcutSelectionRow: View {
    @Binding var selection: CustomCaptureShortcut.SelectionStyle
    @State private var usesCustomRatio = false

    private enum Kind: Hashable {
        case free
        case aspectRatio
        case fixedSize
    }

    private struct FixedSizePreset: Hashable {
        let width: Int
        let height: Int
    }

    private static let fixedSizePresets: [FixedSizePreset] = [
        .init(width: 1280, height: 720), .init(width: 1920, height: 1080),
        .init(width: 1080, height: 1080), .init(width: 1080, height: 1920), .init(width: 800, height: 600),
    ]

    private var kindBinding: Binding<Kind> {
        Binding(
            get: { Self.kind(of: selection) },
            set: { selection = Self.selection(from: selection, switchingTo: $0) }
        )
    }

    private static func kind(of style: CustomCaptureShortcut.SelectionStyle) -> Kind {
        switch style {
        case .free: .free
        case .aspectRatio: .aspectRatio
        case .fixedSize: .fixedSize
        }
    }

    private static func selection(
        from current: CustomCaptureShortcut.SelectionStyle,
        switchingTo next: Kind
    ) -> CustomCaptureShortcut.SelectionStyle {
        guard kind(of: current) != next else { return current }
        return switch next {
        case .free: .free
        case .aspectRatio: .aspectRatio(width: 16, height: 9)
        case .fixedSize: .fixedSize(width: 1280, height: 720)
        }
    }

    var body: some View {
        EditorRow(Text("Selection", bundle: .module), fills: false) {
            VStack(alignment: .leading, spacing: 6) {
                Picker(selection: kindBinding) {
                    Text("Free", bundle: .module).tag(Kind.free)
                    Text("Aspect Ratio", bundle: .module).tag(Kind.aspectRatio)
                    Text("Fixed Size", bundle: .module).tag(Kind.fixedSize)
                } label: {
                    Text("Selection", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()

                switch selection {
                case .free:
                    EmptyView()
                case .aspectRatio(let width, let height):
                    aspectRatioControls(width: width, height: height)
                case .fixedSize(let width, let height):
                    fixedSizeControls(width: width, height: height)
                }
            }
        }
        .onChange(of: Self.kind(of: selection)) { usesCustomRatio = false }
    }

    /// Custom is a picker choice, independent of the actual dimensions and their rounded label.
    static func ratioPreset(
        selection: Binding<CustomCaptureShortcut.SelectionStyle>, custom: Binding<Bool>
    ) -> Binding<Int?> {
        Binding {
            guard !custom.wrappedValue, let ratio = selection.wrappedValue.aspectRatio else { return nil }
            return AspectRatio.presets.firstIndex(of: ratio)
        } set: { index in
            custom.wrappedValue = index == nil
            guard let index else { return }
            let ratio = AspectRatio.presets[index]
            selection.wrappedValue = .aspectRatio(width: ratio.width, height: ratio.height)
        }
    }

    private func aspectRatioControls(width: Double, height: Double) -> some View {
        HStack(spacing: 6) {
            Picker(selection: Self.ratioPreset(selection: $selection, custom: $usesCustomRatio)) {
                ForEach(AspectRatio.presets.indices, id: \.self) { index in
                    Text(verbatim: AspectRatio.presets[index].label).tag(Int?.some(index))
                }
                Divider()
                Text("Custom", bundle: .module).tag(Int?.none)
            } label: {
                Text("Aspect Ratio", bundle: .module)
            }
            .labelsHidden()
            .fixedSize()

            TextField(
                value: Binding(
                    get: { width },
                    set: { selection = .aspectRatio(width: Self.clampedRatio($0, previous: width), height: height) }
                ),
                format: .number.precision(.fractionLength(0...2))
            ) {
                Text("Width", bundle: .module)
            }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(width: 52)
            .accessibilityLabel(Text("Aspect ratio width", bundle: .module))

            Text(verbatim: ":")
                .foregroundStyle(.secondary)

            TextField(
                value: Binding(
                    get: { height },
                    set: { selection = .aspectRatio(width: width, height: Self.clampedRatio($0, previous: height)) }
                ),
                format: .number.precision(.fractionLength(0...2))
            ) {
                Text("Height", bundle: .module)
            }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(width: 52)
            .accessibilityLabel(Text("Aspect ratio height", bundle: .module))
        }
    }

    private func fixedSizeControls(width: Int, height: Int) -> some View {
        HStack(spacing: 6) {
            TextField(
                value: Binding(
                    get: { width },
                    set: { selection = .fixedSize(width: Self.clampedDimension($0), height: height) }
                ),
                format: .number.grouping(.never)
            ) {
                Text("Width", bundle: .module)
            }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(width: 68)
            .accessibilityLabel(Text("Width in pixels", bundle: .module))

            Text(verbatim: "×")
                .foregroundStyle(.secondary)

            TextField(
                value: Binding(
                    get: { height },
                    set: { selection = .fixedSize(width: width, height: Self.clampedDimension($0)) }
                ),
                format: .number.grouping(.never)
            ) {
                Text("Height", bundle: .module)
            }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(width: 68)
            .accessibilityLabel(Text("Height in pixels", bundle: .module))

            Text("px", bundle: .module)
                .foregroundStyle(.secondary)

            Menu {
                ForEach(Self.fixedSizePresets, id: \.self) { preset in
                    Button {
                        selection = .fixedSize(width: preset.width, height: preset.height)
                    } label: {
                        Text(verbatim: "\(preset.width) × \(preset.height) px")
                    }
                }
            } label: {
                Text("Presets", bundle: .module)
            }
            .fixedSize()
        }
    }

    static func clampedRatio(_ value: Double, previous: Double) -> Double {
        guard value.isFinite else { return previous }
        let range = CustomCaptureShortcut.SelectionStyle.aspectRatioRange
        return min(max(value, range.lowerBound), range.upperBound)
    }

    private static func clampedDimension(_ value: Int) -> Int {
        let range = CustomCaptureShortcut.SelectionStyle.fixedSizeRange
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

// MARK: - Format & Output Section

private struct CustomShortcutOutputSection: View {
    @Binding var draft: CustomCaptureShortcut
    let settings: SettingsStore
    let backgrounds: SettingsDependencies.Backgrounds
    @State private var showsMoreOutput = false

    private var hasMoreOutputOverrides: Bool {
        draft.output.retinaAtOneX != nil || draft.output.convertsToSRGB != nil
            || draft.output.addsBorder != nil || draft.output.addsWatermark != nil
            || draft.output.background != nil || draft.output.clipboardFormat != nil
    }

    private var effectiveFormat: ImageExporter.Format {
        draft.output.format ?? settings.screenshotFormat
    }

    var body: some View {
        EditorRow(Text("Format", bundle: .module), fills: false) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    OverridePicker(
                        selection: $draft.output.format, label: Text("Format", bundle: .module),
                        inherited: Text("Default (\(settings.screenshotFormat.title))", bundle: .module),
                        choices: ImageExporter.Format.allCases
                    ) { Text(verbatim: $0.title) }

                    if draft.output.format == .png {
                        Text("Lossless", bundle: .module)
                            .foregroundStyle(.secondary)
                    }
                }

                if effectiveFormat.isLossy, draft.output.format != nil || draft.output.quality != nil {
                    qualityControls
                }
            }
        }

        GridRow {
            DisclosureGroup(isExpanded: $showsMoreOutput) {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                    OptionalBoolPicker(
                        selection: $draft.output.retinaAtOneX,
                        label: Text("Retina at 1×", bundle: .module),
                        defaultIsOn: settings.savesRetinaAtOneX
                    )
                    OptionalBoolPicker(
                        selection: $draft.output.convertsToSRGB,
                        label: Text("Convert to sRGB", bundle: .module),
                        defaultIsOn: settings.convertsToSRGB
                    )
                    OptionalBoolPicker(
                        selection: $draft.output.addsBorder,
                        label: Text("1 px border", bundle: .module),
                        defaultIsOn: settings.addsBorder
                    )
                    OptionalBoolPicker(
                        selection: $draft.output.addsWatermark,
                        label: Text("Watermark", bundle: .module),
                        defaultIsOn: settings.addsWatermark
                    )
                    if draft.mode.supportsBackground {
                        backgroundRow
                    }
                    clipboardRow
                }
                .padding(.top, 8)
            } label: {
                Text("More output options", bundle: .module)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .gridCellColumns(2)
        }
        .onAppear {
            if hasMoreOutputOverrides { showsMoreOutput = true }
        }
    }

    private var qualityControls: some View {
        HStack(spacing: 8) {
            Text("Quality", bundle: .module)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            ScreenshotQualitySlider(quality: Binding(
                get: { draft.output.quality ?? settings.screenshotQuality },
                set: { draft.output.quality = $0 }
            ))
        }
    }

    private var backgroundRow: some View {
        let presets = backgrounds.snapshot
        let defaultName = presets.automatic.flatMap { presets.names[$0] } ?? String(localized: "None", bundle: .module)
        return EditorRow(Text("Background", bundle: .module), fills: false) {
            Picker(selection: Binding(
                get: { presets.resolved(draft.output.background) },
                set: { draft.output.background = backgrounds.snapshot.resolved($0) }
            )) {
                Text("Default (\(defaultName))", bundle: .module).tag(CustomCaptureShortcut.BackgroundOverride?.none)
                Divider()
                Text("None", bundle: .module).tag(CustomCaptureShortcut.BackgroundOverride?.some(.none))
                if !presets.choices.isEmpty { Divider() }
                ForEach(presets.choices) { preset in
                    Text(preset.name).tag(CustomCaptureShortcut.BackgroundOverride?.some(.preset(preset.id)))
                }
            } label: {
                Text("Background", bundle: .module)
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private var clipboardRow: some View {
        let defaultLabel = Self.clipboardTitle(settings.clipboardFormat)
        return EditorRow(Text("Clipboard", bundle: .module), fills: false) {
            OverridePicker(
                selection: $draft.output.clipboardFormat, label: Text("Clipboard", bundle: .module),
                inherited: Text("Default (\(defaultLabel))", bundle: .module),
                choices: [.pictureOnly, .fileAndPicture]
            ) { Text(verbatim: Self.clipboardTitle($0)) }
        }
    }

    private static func clipboardTitle(_ format: ClipboardFormat) -> String {
        switch format {
        case .pictureOnly: String(localized: "Picture only", bundle: .module)
        case .fileAndPicture: String(localized: "File and picture", bundle: .module)
        }
    }
}

private extension ImageExporter.Format {
    var isLossy: Bool { self != .png }
}

// MARK: - Optional overrides

private struct OverridePicker<Value: Hashable>: View {
    @Binding var selection: Value?
    let label: Text
    let inherited: Text
    let choices: [Value]
    let title: (Value) -> Text

    var body: some View {
        Picker(selection: $selection) {
            inherited.tag(Value?.none)
            Divider()
            ForEach(choices, id: \.self) { choice in
                title(choice).tag(Value?.some(choice))
            }
        } label: { label }
        .labelsHidden()
        .fixedSize()
    }
}

private struct OptionalBoolPicker: View {
    @Binding var selection: Bool?
    let label: Text
    let defaultIsOn: Bool
    var onTitle: String = String(localized: "On", bundle: .module)
    var offTitle: String = String(localized: "Off", bundle: .module)
    var disabledReason: Text?

    var body: some View {
        let defaultLabel = defaultIsOn ? onTitle : offTitle
        EditorRow(label, fills: false) {
            VStack(alignment: .leading, spacing: 4) {
                OverridePicker(
                    selection: $selection, label: label,
                    inherited: Text("Default (\(defaultLabel))", bundle: .module),
                    choices: [true, false]
                ) { Text(verbatim: $0 ? onTitle : offTitle) }
                .disabled(disabledReason != nil)
                if let disabledReason {
                    disabledReason.font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
