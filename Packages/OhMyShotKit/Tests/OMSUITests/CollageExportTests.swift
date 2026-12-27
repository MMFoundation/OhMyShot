import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSUI

@MainActor
struct CollageExportTests {
    private func model() throws -> CollageModel {
        let context = try #require(CGContext(
            data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let picture = CollageRenderer.Picture(image: try #require(context.makeImage()), size: CGSize(width: 20, height: 10))
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        return CollageModel(pictures: [picture, picture], scale: 2, defaults: defaults)
    }

    @Test func closingPreventsAllQueuedDeliveriesAndDefersCleanup() async throws {
        for output in [CollageModel.Output.copy, .save, .edit] {
            let model = try model()
            let actions = CollageWindowController.Actions(
                copy: { _, _ in Issue.record("Closed collage copied"); return true },
                save: { _, _ in Issue.record("Closed collage saved"); return true },
                edit: { _, _ in Issue.record("Closed collage opened in editor") }
            )
            model.export(output, actions: actions) { Issue.record("Closed collage reported success") }
            let pending = try #require(model.exportTask)
            #expect(model.isBusy)
            await withCheckedContinuation { done in
                model.release {
                    #expect(!model.isBusy)
                    done.resume()
                }
                #expect(pending.isCancelled)
                #expect(model.entries.isEmpty)
                model.export(output, actions: actions) { Issue.record("Released collage restarted") }
            }
            #expect(model.exportTask == nil)
        }
    }

    @Test func onlyOneDeliveryIsAdmittedAndCancelledSaveCanRetry() async throws {
        let model = try model()
        var delivered: [CollageModel.Output] = []
        var successes = 0
        let actions = CollageWindowController.Actions(
            copy: { _, scale in
                #expect(scale == 2)
                delivered.append(.copy)
                return true
            },
            save: { _, _ in delivered.append(.save); return false },
            edit: { _, _ in delivered.append(.edit) }
        )
        for output in [CollageModel.Output.save, .copy, .edit] {
            model.export(output, actions: actions) { successes += 1 }
            model.export(.edit, actions: actions) { Issue.record("Duplicate export admitted") }
            let task = try #require(model.exportTask)
            await task.value
            #expect(!model.isBusy)
        }
        #expect(delivered == [.save, .copy, .edit])
        #expect(successes == 2)
    }

    @Test func closingWhileSaveIsPendingSuppressesSuccess() async throws {
        let model = try model()
        var saved = false
        let actions = CollageWindowController.Actions(
            copy: { _, _ in false },
            save: { _, _ in
                saved = true
                model.release()
                return true
            },
            edit: { _, _ in }
        )
        model.export(.save, actions: actions) { Issue.record("Announced a cancelled export") }
        let task = try #require(model.exportTask)
        await task.value
        #expect(task.isCancelled && saved)
        #expect(!model.isBusy)
    }
}
