import Foundation
import OMSLive
import SwiftUI

struct LiveProfileAdvice: View {
    let format: LiveFormat
    let destination: LiveDestination?

    var body: some View {
        if let advice = LiveRateAdvice.check(format: format, destination: destination) {
            Label {
                switch advice {
                case .youtubeMinimum(let kbps):
                    Text("YouTube lists at least \(kbps) kb/s for this format.")
                case .twitchTarget(let kbps):
                    Text("Twitch suggests \(kbps) kb/s for this format.")
                case .twitchResolution:
                    Text("For standard Twitch broadcasting, try 1080p or lower.")
                }
            } icon: { Image(systemName: "info.circle") }
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct LiveEncoderRehearsalView: View {
    let format: LiveFormat
    @State private var test: UUID?
    @State private var result: LiveEncoderRehearsal.Result?
    @State private var failed = false

    var body: some View {
        HStack(spacing: 10) {
            if test != nil {
                Button("Cancel Test") { test = nil }
            } else {
                Button("Test Encoder") {
                    result = nil
                    failed = false
                    test = UUID()
                }.disabled(!format.isValid)
            }
            Group {
                if test != nil {
                    ProgressView().controlSize(.small)
                    Text("Testing with generated video and audio…")
                } else if let result {
                    VStack(alignment: .leading) {
                        Text("Encoded \(result.frames) of \(result.expected) frames locally.")
                        if !result.successful { Text("Try a lower resolution or frame rate.").foregroundStyle(.orange) }
                    }
                } else if failed {
                    Text("Encoder test failed. Check the format and encoder.").foregroundStyle(.orange)
                } else {
                    Text("Uses generated media. Nothing is captured or sent.")
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: format) {
            test = nil
            failed = false
            result = nil
        }
        .task(id: test) {
            guard let id = test else { return }
            defer { if test == id { test = nil } }
            do {
                let measured = try await LiveEncoderRehearsal.run(format: format)
                if !Task.isCancelled, test == id { result = measured }
            } catch {
                if !Task.isCancelled, test == id { failed = true }
            }
        }
    }
}
