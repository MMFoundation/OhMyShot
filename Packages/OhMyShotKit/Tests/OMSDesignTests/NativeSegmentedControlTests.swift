import AppKit
import SwiftUI
import Testing
@testable import OMSDesign

@MainActor
struct NativeSegmentedControlTests {
    @Test func indexedSelectionAndInvalidIndexPolicyArePerPicker() {
        let control = NSSegmentedControl(labels: ["Dark", "Light"], trackingMode: .selectOne, target: nil, action: nil)
        var selected = "Dark"
        let binding = Binding(get: { selected }, set: { selected = $0 })
        let options = [("Dark", "Dark"), ("Light", "Light")]
        let tone = NativeSegmentedControl(
            selection: binding, options: options, accessibilityLabel: "Tone", invalidSelection: "Dark"
        ).makeCoordinator()
        control.selectedSegment = 1
        tone.changed(control)
        #expect(selected == "Light")
        control.selectedSegment = -1
        let ordinary = NativeSegmentedControl(
            selection: binding, options: options, accessibilityLabel: "Type", distribution: .fillProportionally
        ).makeCoordinator()
        ordinary.changed(control)
        #expect(selected == "Light")
        tone.changed(control)
        #expect(selected == "Dark")
    }
}
