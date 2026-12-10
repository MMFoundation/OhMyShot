import AppKit
import CoreGraphics
import Darwin
import Foundation
import OMSCore
import QuartzCore
import ScreenCaptureKit
import Testing
@testable import OMSRecording

@MainActor
struct ReplayCaptureBenchmarks {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMS_REPLAY_CAPTURE_BENCHMARK"] == "1"))
    func armAndBufferOwnWindow() async throws {
        let window = Self.movingWindow()
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        let content = try await SCShareableContent.currentProcess
        let target = try #require(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let fps = ProcessInfo.processInfo.environment["OMS_REPLAY_CAPTURE_FPS"].flatMap(Int.init) ?? SettingsStore.defaultReplayFrameRate
        try #require(SettingsStore.replayFrameRates.contains(fps))
        let buffer = ReplayBuffer(.init(
            filter: filter, width: 1670, height: 1080, framesPerSecond: fps, duration: 300,
            prefersHEVC: true, showsCursor: false, capturesSystemAudio: false, microphone: nil
        ))

        try await measureLoad(of: nil, fps: fps)
        let started = ProcessInfo.processInfo.systemUptime
        var lastPulse = started
        var longestGap = 0.0
        func pulse() {
            let now = ProcessInfo.processInfo.systemUptime
            longestGap = max(longestGap, now - lastPulse)
            lastPulse = now
        }
        let heartbeat = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        heartbeat.schedule(deadline: .now(), repeating: .milliseconds(2), leeway: .nanoseconds(0))
        heartbeat.setEventHandler { MainActor.assumeIsolated { pulse() } }
        heartbeat.resume()
        defer { heartbeat.cancel() }
        try await buffer.start()
        pulse()
        heartbeat.cancel()
        print("REPLAY_ARM fps=\(fps) elapsed_ms=\((lastPulse - started) * 1000) main_gap_ms=\(longestGap * 1000)")

        do {
            try await Task.sleep(for: .seconds(1))
            try await measureLoad(of: buffer, fps: fps)
        } catch {
            await buffer.stop()
            throw error
        }
        await buffer.stop()
        #expect(!buffer.isRunning)
        #expect(buffer.stats.videoSampleCount == 0)
    }

    private func measureLoad(of buffer: ReplayBuffer?, fps: Int) async throws {
        let daemons = try Self.daemonSeconds()
        let frames = buffer?.stats.videoSampleCount ?? 0
        let startCPU = Self.cpuSeconds()
        let start = ProcessInfo.processInfo.systemUptime
        try await Task.sleep(for: .seconds(4), tolerance: .zero)
        let seconds = ProcessInfo.processInfo.systemUptime - start
        let cpu = (Self.cpuSeconds() - startCPU) / seconds * 100
        let added = (buffer?.stats.videoSampleCount ?? 0) - frames
        let after = try Self.daemonSeconds()
        let system = daemons.keys.sorted().map { key in
            let change = (after[key, default: 0] - daemons[key, default: 0]) / seconds * 100
            return "\(key)=\(String(format: "%.2f", change))"
        }.joined(separator: " ")
        print("REPLAY_CAPTURE fps=\(buffer == nil ? 0 : fps) encoded=\(added) seconds=\(seconds) process_cpu_pct=\(cpu) \(system)")
        if buffer != nil { #expect(added > 0) }
    }

    private static func movingWindow() -> NSWindow {
        _ = NSApplication.shared
        let bounds = CGRect(x: 0, y: 0, width: 835, height: 540)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        let view = NSView(frame: bounds)
        view.wantsLayer = true
        window.contentView = view
        let strip = CALayer()
        strip.frame = bounds.insetBy(dx: 0, dy: -32)
        strip.backgroundColor = CGColor(gray: 0.9, alpha: 1)
        for y in stride(from: 0, to: Int(strip.bounds.height), by: 32) {
            let line = CALayer()
            line.frame = CGRect(x: 30, y: CGFloat(y), width: bounds.width - 60, height: 9)
            line.backgroundColor = CGColor(gray: 0.15, alpha: 1)
            strip.addSublayer(line)
        }
        view.layer?.addSublayer(strip)
        let scroll = CABasicAnimation(keyPath: "transform.translation.y")
        scroll.fromValue = 0
        scroll.toValue = -32
        scroll.duration = 0.4
        scroll.repeatCount = .infinity
        strip.add(scroll, forKey: "scroll")
        return window
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    private static func daemonSeconds() throws -> [String: Double] {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "time=,ucomm="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        try ps.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()
        var times: [String: Double] = [:]
        for row in text.split(separator: "\n") {
            let fields = row.split(whereSeparator: \.isWhitespace)
            guard fields.count == 2,
                  fields[1] == "WindowServer" || fields[1] == "replayd" || fields[1].hasPrefix("VTEncoderXPC") else { continue }
            let seconds = fields[0].split(separator: ":").compactMap { Double($0) }.reduce(0) { $0 * 60 + $1 }
            times[String(fields[1]), default: 0] += seconds
        }
        return times
    }
}
