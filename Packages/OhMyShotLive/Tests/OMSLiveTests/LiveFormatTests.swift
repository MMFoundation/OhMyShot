import Testing
import OMSLive

struct LiveFormatTests {
    @Test func boundsCanvasAndEncoderInputs() {
        #expect(LiveFormat().isValid)
        #expect(!LiveFormat(width: 721).isValid)
        #expect(!LiveFormat(height: .max).isValid)
        #expect(!LiveFormat(framesPerSecond: 0).isValid)
        #expect(!LiveFormat(bitrateKbps: .max).isValid)
    }
}
