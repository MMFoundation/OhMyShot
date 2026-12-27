import OMSCore
import Testing
@testable import OMSUI

struct PinColorParsingTests {
    @Test func copiedCSSAlphaUsesADecimalPointAndRoundTrips() throws {
        for (alpha, decimal) in [(0.0, "0"), (0.501, "0.5"), (0.246, "0.25")] {
            let color = PinColor(srgbRed: 0.2, green: 0.4, blue: 1, alpha: alpha)
            for format in [ColorFormat.rgb, .hsl, .oklch, .displayP3] {
                let css = color.string(in: format)
                #expect(css.hasSuffix(" \(decimal))"))
                let parsed = try #require(PinColor.parse(css))
                #expect(abs(parsed.alpha - (alpha * 100).rounded() / 100) < 0.0001)
            }
        }
    }

    @Test func malformedSeparatorsLeaveClipboardTextAsText() {
        for text in [
            "rgb(255,,0,0)", "rgb(255/0/0)", "rgb(255,0,0,)", "rgb(,255,0,0)", "rgb(255, ,0,0)",
            "rgba(255,0,0 / 0.5)", "rgb(255 0 0 0.5)", "rgb(255 0 0 / )", "rgb(255 0 0 // 1)",
            "rgb(255 0 / 0 1)", "hsl(0,100% 50%)", "hsla(0 100% 50%,0.5)", "oklch(1, 0, 0)",
            "oklch(1 0 0 / 50% / 0)", "color(display-p3,1,0,0)", "color(display-p3 1 0 0 0.5)",
        ] {
            #expect(PinColor.parse(text) == nil, "\(text)")
        }
        #expect(PinColor.parse("rgba( 255 , 0 , 0 , 50% )")?.hex == "#FF000080")
        #expect(PinColor.parse("rgb(255\t0\n0/50%)")?.hex == "#FF000080")
        #expect(PinColor.parse("hsl(0 100% 50% / .5)")?.hex == "#FF000080")
    }

    @Test func unitChannelsAcceptPercentagesAndNoneButAlphaStillNeedsANumber() {
        #expect(PinColor.parse("oklch(none none none)")?.hex == "#000000")
        #expect(PinColor.parse("oklch(100% 0% none / 0%)")?.alpha == 0)
        #expect(PinColor.parse("color(display-p3 0% 100% none / 100%)")?.alpha == 1)
        for text in ["oklch(101% 0 0)", "oklch(1 0 0 / none)", "color(display-p3 none 0 1 / none)",
                     "color(display-p3 -0.1% 0 1)", "color(display-p3 0 0 1.1)", "color(display-p3 0 0 1 / 101%)"] {
            #expect(PinColor.parse(text) == nil)
        }
    }
}
