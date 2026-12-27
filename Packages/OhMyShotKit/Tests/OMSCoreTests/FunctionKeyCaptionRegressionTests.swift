import AppKit
import Carbon.HIToolbox
import OMSMedia
import Testing

struct FunctionKeyCaptionRegressionTests {
    @Test func allFunctionKeysAreNamedShortcutsAndUnknownCodesAreNot() {
        let codes = [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        ]
        var caption = KeystrokeCaption(mode: .shortcuts)
        for (index, code) in codes.enumerated() {
            let key = Keystroke(keyCode: UInt16(code), modifiers: [], characters: "", keyCharacters: "")
            #expect(KeystrokeCaption.isShortcut(key))
            let shown = caption.add(key)
            #expect(shown && caption.text == "F\(index + 1)")
        }
        let unknown = Keystroke(keyCode: .max, modifiers: [], characters: "a", keyCharacters: "a")
        #expect(!KeystrokeCaption.isShortcut(unknown))
        let shown = caption.add(unknown)
        #expect(!shown && caption.text == "F20")
    }
}
