import CoreGraphics
import Testing
@testable import OMSAnnotate

@MainActor
struct ImageSizeRegressionTests {
    private func model(_ width: Int = 1600, _ height: Int = 900, scale: CGFloat = 2) -> ImageSizeModel {
        ImageSizeModel(document: AnnotationDocument(pixelSize: CGSize(width: width, height: height), scale: scale))
    }

    @Test func onlyHalvingATwoTimesSourceOffersOneTimes() throws {
        let source = AnnotationDocument(pixelSize: CGSize(width: 100, height: 60), scale: 2)
        #expect(ImageSizeModel(document: source).isRetina)
        let enlarged = try #require(source.applying(.resize(to: CGSize(width: 200, height: 120))))
        #expect(enlarged.scale == 4)
        #expect(!ImageSizeModel(document: enlarged).isRetina)
        #expect(!model(scale: 2.25).isRetina)
        #expect(!model(scale: 1.75).isRetina)
    }

    @Test func bothSidesMustMatchTheRoundedPreset() {
        let odd = model(101, 99)
        odd.setPercent(50)
        #expect(odd.sizing.size == CGSize(width: 51, height: 50))
        #expect(odd.selectedPreset == 50)
        odd.updateScaleText("")
        #expect(odd.selectedPreset == nil)
        odd.updateScaleText(" 50.00% ")
        #expect(odd.selectedPreset == 50 && odd.scaleText == " 50.00% ")

        let unlocked = model()
        unlocked.setKeepsProportions(false)
        unlocked.updateWidthText(" 0800 ")
        #expect(unlocked.widthText == " 0800 " && unlocked.heightText == "900")
        #expect(unlocked.selectedPreset == nil)
        unlocked.updateHeightText("0450")
        #expect(unlocked.heightText == "0450" && unlocked.widthText == "800")
        #expect(unlocked.selectedPreset == 50)
        unlocked.updateWidthText(" ")
        #expect(!unlocked.canResize && unlocked.selectedPreset == nil)
    }

    @Test func identicalRoundedPresetsDoNotSelectMoreThanOneChip() {
        let tiny = model(3, 3)
        tiny.updateWidthText("2")
        #expect(tiny.selectedPreset == nil)
        for percent in [50.0, 75.0] {
            tiny.setPercent(percent)
            #expect(tiny.sizing.size == CGSize(width: 2, height: 2))
            #expect(tiny.selectedPreset == percent)
        }
    }

    @Test func typedDimensionsCheckTheUnclampedOppositeSideInEachDirection() {
        let landscape = model(2000, 100)
        landscape.updateHeightText(" 50 ")
        #expect(landscape.heightText == " 50 " && landscape.widthText == "1000" && landscape.selectedPreset == 50)
        landscape.updateHeightText("900")
        #expect(!landscape.allowed && !landscape.canResize)
        let portrait = model(100, 2000)
        portrait.updateWidthText("0050")
        #expect(portrait.widthText == "0050" && portrait.heightText == "1000" && portrait.selectedPreset == 50)
        portrait.updateWidthText("900")
        #expect(!portrait.allowed && !portrait.canResize)
        for sizing in [portrait, landscape] {
            sizing.setKeepsProportions(false)
            sizing.updateWidthText(String(Int.max))
            #expect(!sizing.canResize)
            sizing.updateHeightText(String(Int.max))
            #expect(!sizing.canResize)
            sizing.updateScaleText("1e308")
            #expect(!sizing.canResize && sizing.selectedPreset == nil)
            sizing.updateScaleText("12.50")
            #expect(sizing.canResize && sizing.scaleText == "12.50")
        }
    }

    @Test func aClampedPresetCannotMatchAnotherValidSize() {
        let large = model(9000, 400)
        large.setPercent(200)
        #expect(!large.canResize && large.selectedPreset == nil)
        large.setKeepsProportions(false)
        large.updateWidthText("16384")
        #expect(large.canResize && large.sizing.height == 800)
        #expect(large.selectedPreset == nil)
        #expect(AnnotationDocument.fitsPixelBudget(CGSize(width: 10_000, height: 10_000)))
        #expect(!AnnotationDocument.fitsPixelBudget(CGSize(width: 10_001, height: 10_000)))
        #expect(!AnnotationDocument.fitsPixelBudget(CGSize(width: 16_385, height: 1)))
    }
}
