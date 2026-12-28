import Foundation
import OMSLive
import SwiftUI

struct LiveMixerView: View {
    let model: LiveStudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Audio Mixer").font(.headline)
                Spacer()
                LiveMeterView(level: model.master, label: String(localized: "Mix")).frame(maxWidth: 135)
            }
            LiveInputStrip(model: model, input: .computer, name: String(localized: "Computer Audio"))
            Divider()
            LiveInputStrip(model: model, input: .microphone, name: String(localized: "Microphone"))
            Spacer(minLength: 0)
        }
        .padding(12)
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
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Toggle(name, isOn: Binding(get: { enabled }, set: { model.setAudio(input, enabled: $0) }))
                    .disabled((model.audioLocked && !model.reconnectable.contains(input)) || model.audioBusy)
                Spacer()
                Toggle("Mute", isOn: channel.muted)
                    .toggleStyle(.button).disabled(!enabled)
                Button("Effects…") { showEffects = true }
            }
            if input == .microphone && enabled, let device = model.hub.microphoneName {
                Text(verbatim: device)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(Text(verbatim: device))
            }
            LiveMeterView(level: model.levels[input] ?? LiveMeter(), label: name)
            LiveGain(label: String(localized: "Gain"), value: channel.gainDB, limits: -60...12)
            HStack {
                LiveMixSlider(label: String(localized: "Balance"), value: channel.balance,
                              limits: -1...1, divisions: 100)
                Button("Center", systemImage: "arrow.counterclockwise") { channel.balance.wrappedValue = 0 }
                    .labelStyle(.iconOnly).help("Center")
            }
        }
        .controlSize(.small)
        .sheet(isPresented: $showEffects) { LiveEffectsPanel(name: name, channel: channel) }
    }
}

private struct LiveMeterView: View {
    let level: LiveMeter
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            ProgressView(value: Double(level.peak), total: 1)
                .progressViewStyle(.linear).tint(level.clipped ? .red : .green)
                .accessibilityLabel(Text(label))
            Image(systemName: level.clipped ? "exclamationmark.triangle.fill" : "circle")
                .foregroundStyle(level.clipped ? Color.red : .secondary)
                .accessibilityLabel(level.clipped ? String(localized: "Clipping") : String(localized: "Within range"))
        }.controlSize(.small)
    }
}

/// A discrete AppKit slider draws one tick per position. At 201 positions the
/// ticks obscure the track. Round the binding instead, with the same control steps.
private struct LiveMixSlider: View {
    let label: String
    @Binding var value: Float
    let limits: ClosedRange<Float>
    let divisions: Float

    private func set(_ proposed: Float) {
        let rounded = (proposed * divisions).rounded() / divisions
        value = min(limits.upperBound, max(limits.lowerBound, rounded))
    }

    var body: some View {
        Slider(value: Binding(get: { value }, set: set), in: limits) { Text(label) }
            .accessibilityValue(Text(verbatim: divisions == 1 ? "\(Int(value)) dB" : "\(Int((value * 100).rounded()))%"))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: set(value + 1 / divisions)
                case .decrement: set(value - 1 / divisions)
                @unknown default: break
                }
            }
    }
}

private struct LiveGain: View {
    let label: String
    @Binding var value: Float
    let limits: ClosedRange<Float>
    var off: Float?

    var body: some View {
        HStack {
            LiveMixSlider(label: label, value: $value, limits: limits, divisions: 1)
            Group {
                if value == off { Text("Off") }
                else { Text(verbatim: "\(Int(value)) dB") }
            }
            .monospacedDigit().frame(width: 54, alignment: .trailing)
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
            Form {
                LiveGain(label: String(localized: "Noise gate"), value: $channel.gateDB, limits: -80...0, off: -80)
                LiveGain(label: String(localized: "Compressor (4:1)"), value: $channel.compressorDB, limits: -60...0, off: 0)
                Divider()
                LiveGain(label: "160 Hz", value: $channel.lowDB, limits: -12...12)
                LiveGain(label: "1.2 kHz", value: $channel.midDB, limits: -12...12)
                LiveGain(label: "5 kHz", value: $channel.highDB, limits: -12...12)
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
