#if DEBUG
import AppKit
import Foundation
import OMSCapture
import OMSCore
import OMSOCR
import OSLog

extension DebugHooks {
    private enum AppTextSelection {
        case window(CGWindowID)
        case area(CGRect)
    }

    /// Returns true when `hook` was one of these.
    func handleAppTextHook(_ hook: String, _ url: URL) -> Bool {
        guard hook == "app-text" else { return false }
        // x, y, w, h: an area in AppKit's global points (default: the centered region text-test reads); window=<id> instead
        // reads that window alone, covered or not, asking its own app, as Capture Text does a window. Asks the apps there
        // whatever Settings says, then writes the area's geometry, the windows at its middle, and what was found to
        // debug-snapshots/app-text.json. The texts (Vision's lines, the apps' answers, the merged lines) go in only when
        // only=<app name> owns an explicitly requested window. Areas can span other apps, even
        // where the requested app is in front at their midpoint. The log has numbers alone.
        let only = Self.parameter("only", in: url)
        do {
            if let id = try Self.captureTargetID("window", in: url) {
                Task { await readAppText(.window(id), only: only) }
                return true
            }
        } catch {
            Log.app.error("debug.app-text: invalid window ID")
            return true
        }
        let layout = displays.layout
        guard let display = layout.primary else { return true }
        func number(_ name: String, _ fallback: CGFloat) -> CGFloat? {
            guard Self.hasParameter(name, in: url) else { return fallback }
            guard let value = Self.parameter(name, in: url).flatMap(Double.init), value.isFinite else { return nil }
            return CGFloat(value)
        }
        let bounds = layout.displays.reduce(CGRect.null) { $0.union($1.frame) }
        guard let x = number("x", display.frame.midX - 200), let y = number("y", display.frame.midY - 150),
              let w = number("w", 400), let h = number("h", 300), w > 0, h > 0, w <= bounds.width, h <= bounds.height else {
            Log.app.error("debug.app-text: invalid area")
            return true
        }
        let rect = CGRect(x: x, y: y, width: w, height: h)
        Task { await readAppText(.area(rect), only: only) }
        return true
    }

    static func appTextTarget(_ id: CGWindowID, in list: [[String: Any]], layout: DisplayLayout) -> WindowTarget? {
        guard let info = list.first(where: { $0[kCGWindowNumber as String] as? CGWindowID == id }),
              let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
              let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"],
              x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid > 0 else { return nil }
        let cgFrame = CGRect(x: x, y: y, width: width, height: height)
        let owner = info[kCGWindowOwnerName as String] as? String ?? ""
        return WindowTarget(id: id, frame: layout.flipped(cgFrame), ownerName: owner, title: nil, pid: pid)
    }

    static func permitsAppText(only: String?, target: WindowTarget?, current: WindowTarget?, answers: [AppTextLine]) -> Bool {
        guard let target, target.pid != nil, target == current, let only, !only.isEmpty, target.ownerName == only else { return false }
        return answers.allSatisfy { $0.app == only }
    }

    private struct AppTextReport: Encodable {
        struct Answer: Encodable {
            let line: Int
            let app: String
            let pieces: [String]
        }

        let allowed: Bool
        /// The area as captured (AppKit's global points), the picture's size, and each Vision line's box in it.
        let frame: [CGFloat]
        let pixels: [Int]
        let boxes: [[Int]]
        /// The windows at the area's middle when it was read, front to back.
        let windows: [String]
        let milliseconds: Int
        let points: Int
        let outOfTime: Bool
        let secure: Int
        let vision: [String]
        let answers: [Answer]
        let merged: [String]
        let taken: [Int]
        let source: String?
    }

    private func readAppText(_ selection: AppTextSelection, only: String?) async {
        let allowed = AppText.isAllowed
        do {
            func windowsOnScreen() -> [[String: Any]] {
                CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            }
            let list = windowsOnScreen()
            let layout = displays.layout
            let frame: CapturedFrame
            let target: WindowTarget?
            switch selection {
            case .window(let id):
                guard let selected = Self.appTextTarget(id, in: list, layout: layout) else {
                    Log.app.error("debug.app-text: window unavailable")
                    return
                }
                target = selected
                frame = try await capturer.captureWindow(selected, shadow: false, layout: layout)
            case .area(let rect):
                guard layout.visibleCenter(of: rect) != nil else {
                    Log.app.error("debug.app-text: area unavailable")
                    return
                }
                target = nil
                frame = try await capturer.captureArea(rect, in: layout)
            }
            let lines = try await VisionPipeline(options: .preferred()).recognize(frame.image).lines
            let place = AppTextPlace(frame: frame.frame, scale: CGFloat(frame.image.width) / max(frame.frame.width, 1), pid: target?.pid)
            let reading = await AppText.read(lines.map(\.box), in: place, layout: layout)
            let read = reading.lines.map { AppTextLine(box: $0.box, pieces: $0.pieces, app: $0.app) }
            let merge = AppTextMerge.merged(lines, with: read)
            let milliseconds = Int(reading.duration.components.seconds * 1000 + reading.duration.components.attoseconds / 1_000_000_000_000_000)
            let middle = layout.flipped(CGPoint(x: frame.frame.midX, y: frame.frame.midY))
            let current = target.flatMap { Self.appTextTarget($0.id, in: windowsOnScreen(), layout: layout) }
            let shows = Self.permitsAppText(only: only, target: target, current: current, answers: read)
            let windows = list.compactMap { info -> String? in
                guard let bounds = info[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
                let rect = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
                guard rect.contains(middle) else { return nil }
                return "\(info[kCGWindowOwnerName as String] as? String ?? "") layer \(info[kCGWindowLayer as String] as? Int ?? 0) \(rect)"
            }
            let report = AppTextReport(
                allowed: allowed, frame: [frame.frame.minX, frame.frame.minY, frame.frame.width, frame.frame.height],
                pixels: [frame.image.width, frame.image.height],
                boxes: lines.map { [Int($0.box.minX), Int($0.box.minY), Int($0.box.width), Int($0.box.height)] },
                windows: windows, milliseconds: milliseconds, points: reading.points, outOfTime: reading.outOfTime, secure: reading.secure,
                vision: shows ? lines.map(\.text) : [],
                answers: reading.lines.compactMap { answer in
                    lines.firstIndex { $0.box == answer.box }.map { AppTextReport.Answer(line: $0, app: answer.app, pieces: shows ? answer.pieces : []) }
                },
                merged: shows ? merge.lines.map(\.text) : [], taken: merge.taken, source: merge.source
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            try FileManager.default.createDirectory(at: Self.snapshotDirectory, withIntermediateDirectories: true)
            try encoder.encode(report).write(to: Self.snapshotDirectory.appending(path: "app-text.json"), options: .atomic)
            let changed = merge.changed
            Log.app.notice("debug.app-text allowed=\(allowed, privacy: .public) texts=\(shows, privacy: .public) lines=\(lines.count, privacy: .public) answered=\(reading.lines.count, privacy: .public) taken=\(merge.taken.count, privacy: .public) dropped=\(merge.dropped, privacy: .public) changed=\(changed, privacy: .public) points=\(reading.points, privacy: .public) ms=\(milliseconds, privacy: .public) outOfTime=\(reading.outOfTime, privacy: .public)")
        } catch {
            Log.app.error("debug.app-text failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
#endif
