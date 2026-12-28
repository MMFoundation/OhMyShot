import Foundation
import OMSLive
import SwiftUI

struct LiveMixerView: View {
    let model: LiveStudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Audio Mixer").font(.headline).fixedSize()
                Spacer(minLength: 0)
                LiveMeterView(model: model, input: nil, label: String(localized: "Mix"))
                    .frame(maxWidth: 158)
            }
            .frame(height: 24)
            LiveInputStrip(model: model, input: .computer, name: String(localized: "Computer Audio"))
            Divider()
            LiveInputStrip(model: model, input: .microphone, name: String(localized: "Microphone"))
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, 12).padding(.vertical, 10)
    }
}

private struct LiveInputStrip: View {
    let model: LiveStudioModel
    let input: LiveAudioInput
    let name: String
    @State private var showEffects = false

    var body: some View {
        let enabled = model.enabledAudio.contains(input)
        let channel = Binding(get: { model.channels[input] ?? LiveChannel() },
                              set: { model.setChannel($0, for: input) })
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Toggle(isOn: Binding(get: { enabled }, set: { model.setAudio(input, enabled: $0) })) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: name).font(.callout.weight(.medium)).lineLimit(1)
                        if input == .microphone && enabled, let device = model.hub.microphoneName {
                            Text(verbatim: device).font(.caption2).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).help(Text(verbatim: device))
                        }
                    }
                }
                .disabled((model.audioLocked && !model.reconnectable.contains(input)) || model.audioBusy)
                .frame(maxWidth: .infinity, alignment: .leading)
                Toggle("Mute", isOn: channel.muted)
                    .toggleStyle(.button).tint(.orange).disabled(!enabled).fixedSize()
                Button("Effects…", systemImage: "slider.horizontal.3") { showEffects = true }
                    .labelStyle(.iconOnly).help("Effects…")
            }
            .frame(height: 26)
            LiveMeterView(model: model, input: input, label: name)
            Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 3) {
                LiveMixSlider(label: String(localized: "Gain"), value: channel.gainDB, limits: -60...12)
                LiveMixSlider(label: String(localized: "Balance"), value: channel.balance, limits: -1...1, balance: true)
            }
        }
        .controlSize(.small).font(.callout)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: name))
        .sheet(isPresented: $showEffects) { LiveEffectsPanel(name: name, channel: channel) }
    }
}

/// Read the changing peaks here so audio polling leaves the source controls and sliders alone.
private struct LiveMeterView: View {
    let model: LiveStudioModel
    let input: LiveAudioInput?
    let label: String

    private var inactive: (text: String, symbol: String?)? {
        if let input {
            if model.reconnectable.contains(input) {
                return (String(localized: "Disconnected"), "exclamationmark.triangle.fill")
            }
            if !model.enabledAudio.contains(input) { return (String(localized: "Off"), nil) }
            if model.channels[input]?.muted == true {
                return (String(localized: "Muted"), input == .microphone ? "mic.slash.fill" : "speaker.slash.fill")
            }
        } else {
            if model.enabledAudio.isEmpty { return (String(localized: "Off"), nil) }
            if model.enabledAudio.allSatisfy({ model.channels[$0]?.muted == true }) {
                return (String(localized: "Muted"), "speaker.slash.fill")
            }
        }
        return nil
    }

    var body: some View {
        let inactive = inactive
        let meter = inactive == nil ? (input.map { model.levels[$0] ?? LiveMeter() } ?? model.master) : LiveMeter()
        // Show the last 60 dB before full scale. Silence is distinct from a low or disconnected input.
        let decibels = meter.peak > 0 ? 20 * log10(Double(meter.peak)) : -Double.infinity
        let fraction = max(0, 1 + decibels / 60)
        let tint: Color = meter.clipped ? .red : (decibels >= -6 ? .orange : .green)
        let reading = inactive?.text ?? (meter.clipped ? String(localized: "Clipping") : peakText(decibels))
        HStack(spacing: 6) {
            GeometryReader { proxy in
                Capsule().fill(.quaternary).overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(width: proxy.size.width * fraction)
                }
            }
            .frame(height: 5)
            HStack(spacing: 3) {
                if meter.clipped { Image(systemName: "exclamationmark.triangle.fill") }
                if let symbol = inactive?.symbol { Image(systemName: symbol).foregroundStyle(.orange) }
                Text(verbatim: reading)
            }
            .foregroundStyle(meter.clipped ? .red : .secondary)
            .font(.caption.monospacedDigit())
            .fixedSize()
            .frame(minWidth: 74, alignment: .trailing)
        }
        .accessibilityRepresentation {
            ProgressView(value: Double(meter.peak))
                .accessibilityLabel(Text(verbatim: label))
                .accessibilityValue(Text(verbatim: reading))
                .accessibilityHint(inactive == nil && !meter.clipped ? Text("Within range") : Text(verbatim: ""))
        }
    }

    private func peakText(_ decibels: Double) -> String {
        if !decibels.isFinite { return "−∞ dBFS" }
        if decibels < -60 { return "<−60 dBFS" }
        if decibels > -0.05 { return "<0 dBFS" }
        return decibels.formatted(.number.precision(.fractionLength(1))) + " dBFS"
    }
}

/// A discrete AppKit slider draws one tick per position. At 201 positions the
/// ticks obscure the track. Round the binding instead, with the same control steps.
private struct LiveMixSlider: View {
    let label: String
    @Binding var value: Float
    let limits: ClosedRange<Float>
    var balance = false
    var off: Float?

    private var divisions: Float { balance ? 100 : 1 }

    private var reading: String {
        if value == off { return String(localized: "Off") }
        if balance {
            return value.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always(includingZero: false)))
        }
        return "\(Int(value)) dB"
    }

    private func set(_ proposed: Float) {
        let rounded = (proposed * divisions).rounded() / divisions
        let next = min(limits.upperBound, max(limits.lowerBound, rounded))
        if next != value { value = next }
    }

    var body: some View {
        let reading = reading
        GridRow {
            Text(verbatim: label)
                .frame(minWidth: 54, alignment: .leading)
                .accessibilityHidden(true)
            Slider(value: Binding(get: { value }, set: set), in: limits) { Text(verbatim: label) }
                .labelsHidden()
                .accessibilityValue(Text(verbatim: reading))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: set(value + 1 / divisions)
                    case .decrement: set(value - 1 / divisions)
                    @unknown default: break
                    }
                }
            HStack(spacing: 3) {
                Text(verbatim: reading).monospacedDigit().fixedSize().accessibilityHidden(true)
                if balance {
                    Button("Center", systemImage: "arrow.counterclockwise") { value = 0 }
                        .labelStyle(.iconOnly).help("Center").disabled(value == 0)
                }
            }
            .frame(minWidth: 80, alignment: .trailing)
        }
    }
}

private struct LiveEffectsPanel: View {
    let name: String
    @Binding var channel: LiveChannel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(name).font(.title2.bold())
            Toggle("Bypass effects", isOn: $channel.bypassEffects)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                LiveMixSlider(label: String(localized: "Noise gate"), value: $channel.gateDB, limits: -80...0, off: -80)
                LiveMixSlider(label: String(localized: "Compressor (4:1)"), value: $channel.compressorDB, limits: -60...0, off: 0)
                Divider().gridCellColumns(3)
                LiveMixSlider(label: "160 Hz", value: $channel.lowDB, limits: -12...12)
                LiveMixSlider(label: "1.2 kHz", value: $channel.midDB, limits: -12...12)
                LiveMixSlider(label: "5 kHz", value: $channel.highDB, limits: -12...12)
            }
            .disabled(channel.bypassEffects)
            Text("Gain, balance and mute stay active when effects are bypassed.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Reset Effects") {
                    var fresh = LiveChannel()
                    fresh.muted = channel.muted
                    fresh.gainDB = channel.gainDB
                    fresh.balance = channel.balance
                    channel = fresh
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 445)
    }
}
