import AppKit
import SwiftUI

/// A full-width, single-selection picker with localized labels supplied by its host.
@MainActor
package struct NativeSegmentedControl<Value: Equatable>: NSViewRepresentable {
    @Binding private var selection: Value
    private let options: [(Value, String)]
    private let accessibilityLabel: String
    private let accessibilityValue: String?
    private let distribution: NSSegmentedControl.Distribution
    private let monospacedDigits: Bool
    private let invalidSelection: Value?

    package init(
        selection: Binding<Value>, options: [(Value, String)], accessibilityLabel: String,
        accessibilityValue: String? = nil, distribution: NSSegmentedControl.Distribution = .fillEqually,
        monospacedDigits: Bool = false, invalidSelection: Value? = nil
    ) {
        _selection = selection
        self.options = options
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityValue = accessibilityValue
        self.distribution = distribution
        self.monospacedDigits = monospacedDigits
        self.invalidSelection = invalidSelection
    }

    package func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    package func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: options.map(\.1), trackingMode: .selectOne,
            target: context.coordinator, action: #selector(Coordinator.changed(_:))
        )
        control.controlSize = .regular
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sync(control)
        return control
    }

    package func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.picker = self
        if control.segmentCount != options.count { control.segmentCount = options.count }
        for (index, (_, title)) in options.enumerated() where control.label(forSegment: index) != title {
            control.setLabel(title, forSegment: index)
        }
        sync(control)
    }

    private func sync(_ control: NSSegmentedControl) {
        control.segmentDistribution = distribution
        if monospacedDigits {
            control.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        }
        if let index = options.firstIndex(where: { $0.0 == selection }), control.selectedSegment != index {
            control.selectedSegment = index
        }
        control.setAccessibilityLabel(accessibilityLabel)
        if let accessibilityValue { control.setAccessibilityValue(accessibilityValue) }
    }

    @MainActor
    package final class Coordinator: NSObject {
        fileprivate var picker: NativeSegmentedControl

        fileprivate init(_ picker: NativeSegmentedControl) {
            self.picker = picker
        }

        @objc func changed(_ sender: NSSegmentedControl) {
            let index = sender.selectedSegment
            if picker.options.indices.contains(index) {
                picker.selection = picker.options[index].0
            } else if let fallback = picker.invalidSelection {
                picker.selection = fallback
            }
        }
    }
}
