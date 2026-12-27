import AppKit
import AVFoundation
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
        let system = Self.serviceUsage(from: daemons, to: after, seconds: seconds)
        print("REPLAY_CAPTURE fps=\(buffer == nil ? 0 : fps) encoded=\(added) seconds=\(seconds) process_cpu_pct=\(cpu) \(system)")
        if buffer != nil { #expect(added > 0) }
    }

    /// Opt-in, camera and audio off, using only the synthetic window owned by this process.
    /// Static screens may deliver very few frames. They still need a correct final duration.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMS_RECORDING_CAPTURE_BENCHMARK"] == "1"))
    func stillAndScrollingWindowAt1080p() async throws {
        for moving in [false, true] {
            for fps in [30, 60] {
                try await recordWindow(moving: moving, fps: fps)
            }
        }
    }

    /// The independent-window stream above does not exercise WindowServer lookups
    /// on the frame delivery queue. Use the production admission path as well.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMS_RECORDING_TRACKED_BENCHMARK"] == "1"))
    func trackedScrollingWindowAt1080p60() async throws {
        try await recordWindow(moving: true, fps: 60, tracked: true)
    }

    private func recordWindow(moving: Bool, fps: Int, tracked: Bool = false) async throws {
        let window = Self.movingWindow(width: 960, moving: moving)
        let movie = FileManager.default.temporaryDirectory.appending(path: "OMS-Recorder-\(UUID()).mov")
        window.orderFront(nil)
        defer {
            window.close()
            try? FileManager.default.removeItem(at: movie)
        }
        try await Task.sleep(for: .milliseconds(300))
        let content = try await SCShareableContent.currentProcess
        let own = try #require(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let independent = SCContentFilter(desktopIndependentWindow: own)
        var filter = independent
        var sourceRect: CGRect?
        var tracking: WindowTrackingSource?
        if tracked {
            let displays = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true).displays
            let display = try #require(displays.first { $0.frame.contains(own.frame) })
            // The synthetic window is the only included window. Never capture the entire display.
            filter = SCContentFilter(display: display, including: [own])
            filter.includeMenuBar = false
            sourceRect = own.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            let scene = try #require(WindowCaptureScene.read(windowID: own.windowID, expectedPID: getpid()))
            try #require(scene.isOnScreen && scene.frame == own.frame)
            tracking = WindowTrackingSource(windowFrame: own.frame, displayFrame: display.frame)
        }
        let recorder = try ScreenRecorder(.init(
            filter: filter, sourceRect: sourceRect,
            format: .choose(width: 1920, height: 1080, framesPerSecond: fps, prefersHEVC: false),
            audio: RecordingAudio(system: false, microphone: nil), showsCursor: false, showsClicks: false, movieURL: movie,
            usesDisplayBoundWindowFilter: tracked
        ))
        if let tracking {
            recorder.startWindowTracking(
                windowID: own.windowID, pid: getpid(), applied: tracking, independentFilter: independent,
                isCurrent: { true }, refresh: { _ in tracking }
            )
        }
        let sampleBaseline = moving && fps == 60 && ProcessInfo.processInfo.environment["OMS_RECORDING_SERVICE_BASELINE"] == "1"
        if sampleBaseline { try await Self.measureServicesWhileIdle("before", tracked: tracked) }
        try await recorder.start()
        try await measureRecording(recorder, moving: moving, fps: fps, tracked: tracked, interval: .seconds(60), probe: Self.daemonSeconds)
        if sampleBaseline { try await Self.measureServicesWhileIdle("after", tracked: tracked) }
    }

    private func measureRecording(
        _ recorder: ScreenRecorder, moving: Bool, fps: Int, tracked: Bool, interval: Duration, probe: () throws -> [String: Double]
    ) async throws {
        do {
            let before = try probe()
            let initialFrames = await recorder.currentStatistics().framesWritten
            let counters = Self.usage()
            let started = ContinuousClock.now
            let cpu = Self.cpuSeconds()
            try await Task.sleep(for: interval)
            let seconds = (ContinuousClock.now - started) / .seconds(1)
            let application = (Self.cpuSeconds() - cpu) / seconds * 100
            let endCounters = Self.usage()
            let measuredFrames = await recorder.currentStatistics().framesWritten - initialFrames
            let after = try probe()
            let stopping = ContinuousClock.now
            let stats = try await recorder.stop()
            let stopMS = (ContinuousClock.now - stopping) / .milliseconds(1)
            let asset = AVURLAsset(url: recorder.writer.url)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let track = try #require(tracks.first)
            let size = try await track.load(.naturalSize)
            let length = try await asset.load(.duration).seconds
            #expect(size == CGSize(width: 1920, height: 1080))
            #expect(abs(length - seconds) < 1.5)
            #expect(stats.framesWritten > 0)
            #expect(stats.framesDropped == 0)
            if moving { #expect(stats.framesWritten > fps * 30) }
            let services = Self.serviceUsage(from: before, to: after, seconds: seconds)
            print("RECORDING_CAPTURE fps=\(fps) moving=\(moving) size=\(size) duration=\(length) frames=\(stats.framesWritten) dropped=\(stats.framesDropped) stop_ms=\(stopMS) app=\(application) \(services) tracked=\(tracked)")
            // The final repeated image is counted separately. Only divide by frames
            // written during the sampling interval. Still windows can have none.
            if let start = counters, let end = endCounters, measuredFrames > 0,
               end.ri_instructions > start.ri_instructions, end.ri_cycles >= start.ri_cycles,
               end.ri_energy_nj >= start.ri_energy_nj {
                let frames = UInt64(measuredFrames)
                let instructions = (end.ri_instructions - start.ri_instructions) / frames
                let cycles = (end.ri_cycles - start.ri_cycles) / frames
                let energy = (end.ri_energy_nj - start.ri_energy_nj) / frames
                let total = Double(end.ri_user_time + end.ri_system_time) - Double(start.ri_user_time + start.ri_system_time)
                let performance = Double(end.ri_user_ptime + end.ri_system_ptime) - Double(start.ri_user_ptime + start.ri_system_ptime)
                print("RECORDING_WORK instructions_per_frame=\(instructions) cycles_per_frame=\(cycles) energy_nj_per_frame=\(energy) performance_core_pct=\(100 * performance / max(1, total)) measured_frames=\(frames) seconds=\(seconds)")
            }
        } catch {
            await recorder.cancel()
            throw error
        }
    }

    @Test(arguments: [1, 2])
    func failedServiceProbeCancelsRecording(failedProbe: Int) async throws {
        enum ProbeError: Error { case unavailable }
        let movie = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: movie) }
        let recorder = try ScreenRecorder(.init(
            filter: SCContentFilter(), sourceRect: nil, format: .choose(width: 320, height: 240, framesPerSecond: 30),
            audio: .none, showsCursor: false, showsClicks: false, movieURL: movie
        ))
        try await recorder.start { _ in }
        var calls = 0
        await #expect(throws: ProbeError.unavailable) {
            try await measureRecording(recorder, moving: false, fps: 30, tracked: false, interval: .milliseconds(1)) {
                calls += 1
                if calls == failedProbe { throw ProbeError.unavailable }
                return [:]
            }
        }
        #expect(calls == failedProbe)
        #expect(recorder.state == .finished)
        #expect(!FileManager.default.fileExists(atPath: movie.path(percentEncoded: false)))
    }

    // Keep the animation running without recording. These shared process costs
    // are context for the raw measurements and are never subtracted from them.
    private static func measureServicesWhileIdle(_ phase: String, tracked: Bool) async throws {
        let before = try daemonSeconds()
        let started = ContinuousClock.now
        try await Task.sleep(for: .seconds(15), tolerance: .zero)
        let seconds = (ContinuousClock.now - started) / .seconds(1)
        let services = serviceUsage(from: before, to: try daemonSeconds(), seconds: seconds)
        print("RECORDING_BASELINE phase=\(phase) tracked=\(tracked) seconds=\(seconds) \(services)")
    }

    @Test func serviceCountersIgnoreReplacedProcessesAndNeverReportNegativeTime() {
        let before = ["replayd-42": 1.0, "VTEncoderXPC-1": 3.0, "VTEncoderXPC-2": 4.0]
        let after = ["replayd-42": 1.5, "VTEncoderXPC-1": 3.5, "VTEncoderXPC-2": 4.25]
        #expect(Self.serviceUsage(from: before, to: after, seconds: 10) == "encoder=7.50 replayd=5.00 WindowServer=n/a")
        let restarted = ["replayd-42": 0.2, "VTEncoderXPC-1": 3.5, "VTEncoderXPC-3": 4.25]
        #expect(Self.serviceUsage(from: before, to: restarted, seconds: 10) == "encoder=n/a replayd=n/a WindowServer=n/a")
    }

    private static func serviceUsage(from before: [String: Double], to after: [String: Double], seconds: Double) -> String {
        func cost(_ name: String) -> String {
            let keys = Set(before.keys.filter { $0.hasPrefix(name) })
            guard !keys.isEmpty, keys == Set(after.keys.filter({ $0.hasPrefix(name) })),
                  keys.allSatisfy({ after[$0]! >= before[$0]! }) else { return "n/a" }
            return String(format: "%.2f", keys.reduce(0.0) { $0 + after[$1]! - before[$1]! } / seconds * 100)
        }
        return "encoder=\(cost("VTEncoderXPC")) replayd=\(cost("replayd")) WindowServer=\(cost("WindowServer"))"
    }

    // Process CPU percentage varies with core placement and clock speed. Log
    // the work done as well, where macOS supplies the hardware counters.
    private static func usage() -> rusage_info_v6? {
        var info = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) }
        }
        return status == 0 ? info : nil
    }

    private static func movingWindow(width: CGFloat = 835, moving: Bool = true) -> NSWindow {
        _ = NSApplication.shared
        let bounds = CGRect(x: 0, y: 0, width: width, height: 540)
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
        guard moving else { return window }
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
        ps.arguments = ["-axo", "pid=,time=,ucomm="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        try ps.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()
        var times: [String: Double] = [:]
        for row in text.split(separator: "\n") {
            let fields = row.split(whereSeparator: \.isWhitespace)
            guard fields.count == 3,
                  fields[2] == "WindowServer" || fields[2] == "replayd" || fields[2].hasPrefix("VTEncoderXPC") else { continue }
            let seconds = fields[1].split(separator: ":").compactMap { Double($0) }.reduce(0) { $0 * 60 + $1 }
            times["\(fields[2])-\(fields[0])"] = seconds
        }
        return times
    }
}
