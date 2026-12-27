import OMSDesign
import Testing

@MainActor
struct FeedbackResetTests {
    @Test func replacingOneResetLeavesOtherIndicatorsAlone() async {
        var completed: Set<String> = []
        let firstSave = resetFeedback(replacing: nil) { completed.insert("superseded") }
        let copy = resetFeedback(replacing: nil) { completed.insert("copy") }
        let latestSave = resetFeedback(replacing: firstSave) { completed.insert("save") }
        let closedWindow = resetFeedback(replacing: nil) { completed.insert("closed") }
        closedWindow.cancel()
        #expect(firstSave.isCancelled)
        #expect(!copy.isCancelled && !latestSave.isCancelled)
        await firstSave.value
        await closedWindow.value
        await latestSave.value
        await copy.value
        #expect(completed == ["copy", "save"])
    }
}
