import CoreGraphics
import Foundation
import Testing
@testable import OMSStudio

struct StudioMotionRegressionTests {
    @Test func groupingAndDragAdmissionUseTheRequestedZoomAndCrop() {
        let pair = StudioTelemetry(width: 960, height: 600, pixelsPerPoint: 1, clicks: [
            .init(time: 1, x: 180, y: 300, button: .primary),
            .init(time: 1.5, x: 780, y: 300, button: .primary),
        ])
        #expect(AutoZoom.zooms(for: pair, duration: 4).isEmpty)
        #expect(AutoZoom.zooms(for: pair, duration: 4, options: .init(targetScale: 1.2)).map(\.scale) == [1.2])

        let crop = CGRect(x: 0.25, y: 0.25, width: 0.2, height: 0.2)
        let drag = StudioTelemetry(width: 960, height: 600, pixelsPerPoint: 1, clicks: [
            .init(time: 1, x: 300, y: 200, button: .primary, releaseTime: 1.1, releaseX: 310, releaseY: 200),
        ])
        #expect(AutoZoom.zooms(for: drag, duration: 4, crop: crop).isEmpty)
        let zooms = AutoZoom.zooms(for: drag, duration: 4, crop: crop, options: .init(targetScale: 10))
        #expect(zooms.map(\.scale) == [8])
    }

    @Test func simultaneousAimsRespectTheirOrderInTheCacheAndTheTrack() {
        let telemetry = StudioTelemetry(width: 1000, height: 600, pixelsPerPoint: 1)
        var project = StudioProject(zooms: [
            .init(start: 1, end: 4, scale: 3, isAutomatic: false, target: .init(x: 0.25, y: 0.5)),
            .init(start: 1, end: 4, scale: 3, isAutomatic: false, target: .init(x: 0.75, y: 0.5)),
        ])
        let key = StudioMotionKey(project)
        let first = StudioTrack(telemetry: telemetry, project: project, duration: 5)
        project.shadow = 0
        #expect(key == StudioMotionKey(project))
        let targets = project.zooms.map(\.target)
        project.zooms[0].target = targets[1]
        project.zooms[1].target = targets[0]
        #expect(key != StudioMotionKey(project))
        let second = StudioTrack(telemetry: telemetry, project: project, duration: 5)
        #expect(first.frame(at: 2).centerX == 750)
        #expect(second.frame(at: 2).centerX == 250)
    }

    @Test func followingMouseReachesShortAndLongAimsInsideTheCrop() {
        let telemetry = StudioTelemetry(
            width: 1000, height: 600, pixelsPerPoint: 1, samples: [.init(time: 0, x: 800, y: 480, cursor: 0)]
        )
        let project = StudioProject(zooms: [
            .init(start: 1, end: 1.3, scale: 4, isAutomatic: false, target: .init(x: 0.2, y: 0.2)),
            .init(start: 2, end: 4, scale: 4, isAutomatic: false, target: .init(x: 0, y: 0)),
        ], crop: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8), followMouse: true, followZoomScale: 2)
        let track = StudioTrack(telemetry: telemetry, project: project, duration: 5)
        for time in [1.1, 1.15, 1.2, 2.5, 3, 3.5] {
            let frame = track.frame(at: time)
            #expect(abs(frame.zoom - 4) < 1e-6)
            #expect(abs(frame.centerX - 200) < 1e-6)
            #expect(abs(frame.centerY - 120) < 1e-6)
        }
        #expect(track.frame(at: 0.9).centerX == 700)
        #expect(track.frame(at: 1.5).centerX == 700)
        for frame in track.frames {
            #expect(frame.centerX - 400 / frame.zoom >= 100 - 1e-6)
            #expect(frame.centerY - 240 / frame.zoom >= 60 - 1e-6)
        }
    }

    @Test func zeroDurationAndSmoothedPointerKeepTheRawShapeFromPrerollOnward() {
        let telemetry = StudioTelemetry(width: 1000, height: 600, pixelsPerPoint: 1, samples: [
            .init(time: -1, x: 40, y: 30, cursor: 1), .init(time: -0.1, x: 80, y: 60, cursor: 2),
            .init(time: 0.5, x: 800, y: 500, cursor: 3),
        ])
        let still = StudioTrack(telemetry: telemetry, project: .init(), duration: 0)
        #expect(still.frames.count == 1)
        #expect(still.frame(at: -1) == still.frame(at: 20))
        #expect(still.frame(at: 0).cursor == 2 && still.frame(at: 0).cursorX == 80)
        let moving = StudioTrack(telemetry: telemetry, project: .init(), duration: 1)
        #expect(moving.frame(at: 0.5).cursor == 3 && moving.frame(at: 0.5).cursorX < 800)
        #expect(moving.frame(at: 20) == moving.frames.last)
    }

    @Test func followingMouseDoesNotLeaveACommonAimAtFullScaleHandover() {
        let telemetry = StudioTelemetry(
            width: 1600, height: 900, pixelsPerPoint: 1, samples: [.init(time: 0, x: 1300, y: 450, cursor: 0)]
        )
        let target = StudioProject.Zoom.Spot(x: 0.25, y: 0.5)
        let project = StudioProject(zooms: [
            .init(start: 0, end: 2, scale: 4, isAutomatic: false, target: target),
            .init(start: 2, end: 4, scale: 4, isAutomatic: false, target: target),
        ], followMouse: true, followZoomScale: 2)
        let track = StudioTrack(telemetry: telemetry, project: project, duration: 4)
        for time in [1.95, 2, 2.05] {
            let frame = track.frame(at: time)
            #expect(abs(frame.zoom - 4) < 1e-6 && abs(frame.centerX - 400) < 1e-6)
        }
    }
}
