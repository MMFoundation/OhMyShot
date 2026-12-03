import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSCapture

@MainActor
struct OverlayPanelTests {
    private final class WeakPanelReference {
        weak var value: OverlayPanel?

        init(_ panel: OverlayPanel) { value = panel }
    }

    private func displays() -> [DisplayInfo] {
        [CGPoint.zero, CGPoint(x: 800, y: 0), CGPoint(x: 0, y: 600)].enumerated().map { index, origin in
            DisplayInfo(
                id: CGDirectDisplayID(index + 1), name: "Display \(index + 1)",
                frame: CGRect(origin: origin, size: CGSize(width: 800, height: 600)),
                pixelSize: CGSize(width: 800, height: 600), backingScale: 1, maximumPotentialEDR: 1
            )
        }
    }

    private func solidFrame(on display: DisplayInfo) throws -> CapturedFrame {
        let width = Int(display.pixelSize.width)
        let height = Int(display.pixelSize.height)
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return CapturedFrame(image: try #require(context.makeImage()), hdrImage: nil, displayID: display.id, frame: display.frame)
    }

    @Test func joinsTheActiveFullscreenAppSpace() {
        let panel = OverlayPanel(frame: CGRect(x: 0, y: 0, width: 100, height: 100))

        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.canJoinAllApplications))
        #expect(!panel.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    @Test func preparedPanelsAreReusedAcrossCaptureSessions() throws {
        let displays = displays()
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: displays) },
            capturer: ScreenCapturer(content: ShareableContentCache())
        )
        controller.presentsPanels = false
        controller.freezesScreen = false
        defer { controller.cancel() }

        controller.prepare()
        let prepared = try displays.map { try #require(controller.debugPanel(for: $0.id)) }
        let frames = try Dictionary(uniqueKeysWithValues: displays.map { ($0.id, try solidFrame(on: $0)) })
        controller.injectedFrames = frames
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        let first = try displays.map { try #require(controller.debugPanel(for: $0.id)) }
        controller.cancel()

        controller.injectedFrames = frames
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        let second = try displays.map { try #require(controller.debugPanel(for: $0.id)) }

        for index in displays.indices {
            #expect(prepared[index] === first[index])
            #expect(first[index] === second[index])
            #expect(second[index].frame == displays[index].frame)
        }
    }

    @Test func anIdleSpaceChangeRefreshesPanelsOnceAndTheNextCaptureReusesThem() async throws {
        let displays = displays()
        let notifications = NotificationCenter()
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: displays) },
            capturer: ScreenCapturer(content: ShareableContentCache()),
            spaceNotifications: notifications,
            panelRefreshDelay: .milliseconds(80)
        )
        controller.presentsPanels = false
        controller.freezesScreen = false
        defer { controller.cancel() }

        controller.prepare()
        let prepared = try displays.map { try #require(controller.debugPanel(for: $0.id)) }
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        #expect(controller.debugHasScheduledPanelRefresh)
        try await Task.sleep(for: .milliseconds(40))
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(50))
        let beforeRefresh = try displays.map { try #require(controller.debugPanel(for: $0.id)) }
        #expect(zip(prepared, beforeRefresh).allSatisfy { pair in pair.0 === pair.1 })
        for _ in 0..<200 {
            let didRefresh = displays.indices.allSatisfy { index in
                controller.debugPanel(for: displays[index].id) !== prepared[index]
            }
            if didRefresh { break }
            try await Task.sleep(for: .milliseconds(5))
        }

        let refreshed = try displays.map { try #require(controller.debugPanel(for: $0.id)) }
        #expect(zip(prepared, refreshed).allSatisfy { pair in pair.0 !== pair.1 })
        try await Task.sleep(for: .milliseconds(100))
        let afterDebounce = try displays.map { try #require(controller.debugPanel(for: $0.id)) }
        #expect(zip(refreshed, afterDebounce).allSatisfy { pair in pair.0 === pair.1 })
        #expect(!controller.debugHasScheduledPanelRefresh)
        controller.injectedFrames = try Dictionary(uniqueKeysWithValues: displays.map { ($0.id, try solidFrame(on: $0)) })
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        let used = try displays.map { try #require(controller.debugPanel(for: $0.id)) }
        #expect(zip(refreshed, used).allSatisfy { pair in pair.0 === pair.1 })
    }

    @Test func repeatedIdleSpaceChangesReleaseReplacedPanels() async throws {
        let displays = displays()
        let notifications = NotificationCenter()
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: displays) },
            capturer: ScreenCapturer(content: ShareableContentCache()),
            spaceNotifications: notifications,
            panelRefreshDelay: .milliseconds(10)
        )
        controller.presentsPanels = false
        controller.prepare()

        for _ in 0..<4 {
            let oldPanels = try displays.map { display in
                WeakPanelReference(try #require(controller.debugPanel(for: display.id)))
            }
            notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
            for _ in 0..<200 {
                if oldPanels.allSatisfy({ $0.value == nil }) { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(oldPanels.allSatisfy { $0.value == nil })
        }
        #expect(!controller.debugHasScheduledPanelRefresh)
    }

    @Test func aSpaceChangeDuringCaptureDefersPanelRefreshUntilTheSessionEnds() async throws {
        let displays = displays()
        let notifications = NotificationCenter()
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: displays) },
            capturer: ScreenCapturer(content: ShareableContentCache()),
            spaceNotifications: notifications,
            panelRefreshDelay: .milliseconds(20)
        )
        controller.presentsPanels = false
        controller.freezesScreen = false
        defer { controller.cancel() }

        controller.prepare()
        let prepared = try displays.map { try #require(controller.debugPanel(for: $0.id)) }
        controller.injectedFrames = try Dictionary(uniqueKeysWithValues: displays.map { ($0.id, try solidFrame(on: $0)) })
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(50))

        #expect(controller.isActive)
        let duringCapture = try displays.map { try #require(controller.debugPanel(for: $0.id)) }
        #expect(zip(prepared, duringCapture).allSatisfy { pair in pair.0 === pair.1 })

        controller.cancel()
        #expect(controller.debugHasScheduledPanelRefresh)
        for _ in 0..<200 {
            let didRefresh = displays.indices.allSatisfy { index in
                controller.debugPanel(for: displays[index].id) !== duringCapture[index]
            }
            if didRefresh { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let refreshed = try displays.map { try #require(controller.debugPanel(for: $0.id)) }
        #expect(zip(duringCapture, refreshed).allSatisfy { pair in pair.0 !== pair.1 })
    }

    @Test func beginRefreshesOnlyStalePanelsWhenTheSpaceRefreshIsPending() throws {
        let displays = displays()
        let notifications = NotificationCenter()
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: displays) },
            capturer: ScreenCapturer(content: ShareableContentCache()),
            spaceNotifications: notifications,
            panelRefreshDelay: .seconds(10)
        )
        controller.presentsPanels = false
        controller.freezesScreen = false
        defer { controller.cancel() }

        controller.prepare()
        let prepared = try displays.map { try #require(controller.debugPanel(for: $0.id)) }
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        controller.injectedFrames = try Dictionary(uniqueKeysWithValues: displays.map { ($0.id, try solidFrame(on: $0)) })
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        let refreshed = try displays.map { try #require(controller.debugPanel(for: $0.id)) }
        #expect(zip(prepared, refreshed).allSatisfy { pair in pair.0 !== pair.1 })
    }

    @Test func prepareRebuildsPanelsWhenDisplayGeometryChanges() throws {
        let firstDisplay = DisplayInfo(
            id: 1, name: "Display", frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            pixelSize: CGSize(width: 1600, height: 1200), backingScale: 2, maximumPotentialEDR: 1
        )
        let secondDisplay = DisplayInfo(
            id: 1, name: "Display", frame: CGRect(x: 0, y: 0, width: 1000, height: 700),
            pixelSize: CGSize(width: 2000, height: 1400), backingScale: 2, maximumPotentialEDR: 1
        )
        var layout = DisplayLayout(displays: [firstDisplay])
        let controller = OverlayController(
            layoutProvider: { layout }, capturer: ScreenCapturer(content: ShareableContentCache())
        )
        defer { controller.cancel() }

        controller.prepare()
        let prepared = try #require(controller.debugPanel(for: firstDisplay.id))
        let addedDisplay = DisplayInfo(
            id: 2, name: "Added", frame: CGRect(x: 1000, y: 0, width: 800, height: 600),
            pixelSize: CGSize(width: 1600, height: 1200), backingScale: 2, maximumPotentialEDR: 1
        )
        layout = DisplayLayout(displays: [secondDisplay, addedDisplay])
        controller.prepare()

        let refreshed = try #require(controller.debugPanel(for: secondDisplay.id))
        let added = try #require(controller.debugPanel(for: addedDisplay.id))
        #expect(prepared !== refreshed)
        #expect(refreshed.frame == secondDisplay.frame)

        layout = DisplayLayout(displays: [addedDisplay])
        controller.prepare()
        #expect(controller.debugPanel(for: secondDisplay.id) == nil)
        #expect(controller.debugPanel(for: addedDisplay.id) === added)
    }
}
