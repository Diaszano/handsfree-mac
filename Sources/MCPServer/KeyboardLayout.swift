import Carbon
import CoreGraphics

/// Key code that types `character` on the current keyboard layout without modifiers, lowest code first.
/// The table of `keyCode(named:)` is the US layout, where e.g. `/` and `;` sit on other keys than on ABNT2.
/// Main thread only (Text Input Sources). Nil when the layout cannot type the character unshifted.
@MainActor
func keyCodeForCharacter(_ character: Character) -> CGKeyCode? {
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
        let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
    else { return nil }
    let layoutData = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
    let wanted = String(character).lowercased()
    return layoutData.withUnsafeBytes { bytes -> CGKeyCode? in
        guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
        for code in UInt16(0)..<128 {
            var deadKeys: UInt32 = 0
            var length = 0
            var units = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(
                layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, units.count, &length, &units)
            if status == noErr, length > 0, String(utf16CodeUnits: units, count: length).lowercased() == wanted {
                return code
            }
        }
        return nil
    }
}

/// A one-character key name becomes its key code on the current layout (`keyCode(named:)` accepts numeric names);
/// named keys (Return, f5) and characters the layout cannot type unshifted are left to that table.
@MainActor
func resolveKeyName(_ keyName: String, lookup: @MainActor (Character) -> CGKeyCode? = keyCodeForCharacter) -> String {
    guard keyName.count == 1, let character = keyName.first, let code = lookup(character) else { return keyName }
    // Zero-padded: `keyCode(named:)` reads a bare "0"..."9" as the digit key, not as key code 0...9 (a is code 0)
    let digits = String(code)
    return String(repeating: "0", count: max(0, 3 - digits.count)) + digits
}
