// Adapted from Open Computer Use (d6958b09). See OpenComputerUse-LICENSE.txt.
import Carbon.HIToolbox
import CoreGraphics
import Foundation

public struct ParsedKeyPress: Sendable {
    public struct Modifier: Sendable {
        public let flag: CGEventFlags
        public let keyCode: CGKeyCode
    }

    public let keyCode: CGKeyCode
    public let modifiers: [Modifier]
    public let displayValue: String
}

public enum KeyPressParser {
    public static func parse(_ specification: String) throws -> ParsedKeyPress {
        let tokens = specification
            .split(separator: "+", maxSplits: 5, omittingEmptySubsequences: false)
            .map { normalize(String($0)) }

        guard (1...5).contains(tokens.count), let keyToken = tokens.last, !keyToken.isEmpty else {
            throw ComputerUseFailure.invalidArguments("Specify a key with up to four distinct modifiers.")
        }

        var modifiers: [ParsedKeyPress.Modifier] = []
        for token in tokens.dropLast() {
            let modifier = try parseModifier(token)
            guard !modifiers.contains(where: { $0.flag == modifier.flag }) else {
                throw ComputerUseFailure.invalidArguments("Duplicate modifier '\(token)'.")
            }
            modifiers.append(modifier)
        }
        let keyCode: CGKeyCode
        if let namedKey = keyCodeMap[keyToken] {
            keyCode = namedKey
        } else if keyToken.utf16.count == 1, let character = keyToken.utf16.first,
                  (33...126).contains(character) {
            guard let mapped = characterKey(character, modifiers: modifiers) else {
                throw ComputerUseFailure.unavailable("The current keyboard layout cannot send '\(keyToken)' with these modifiers.")
            }
            keyCode = mapped.key
            if mapped.shift && !modifiers.contains(where: { $0.flag == .maskShift }) {
                modifiers.append(try parseModifier("shift"))
            }
        } else {
            throw ComputerUseFailure.invalidArguments("unsupported key '\(specification)'")
        }

        return ParsedKeyPress(
            keyCode: keyCode,
            modifiers: modifiers,
            displayValue: keyToken
        )
    }

    private static func characterKey(_ character: UniChar, modifiers: [ParsedKeyPress.Modifier]) -> (key: CGKeyCode, shift: Bool)? {
        if !Thread.isMainThread {
            return DispatchQueue.main.sync { characterKey(character, modifiers: modifiers) }
        }
        guard let input = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        let keyboard = UInt32(LMGetKbdType())
        let command = modifiers.contains { $0.flag == .maskCommand } ? UInt32(cmdKey >> 8) : 0
        let shift = UInt32(shiftKey >> 8)

        return withExtendedLifetime(data) {
            // Some layouts report "=" for both Command and Command-Shift on the "+" key.
            for flags in command == 0 ? [0, shift] : [command, command | shift, shift] {
                for key in CGKeyCode(0)...CGKeyCode(kVK_ANSI_Grave) {
                    var deadKey: UInt32 = 0
                    var length = 0
                    var characters = [UniChar](repeating: 0, count: 4)
                    let result = UCKeyTranslate(layout, key, UInt16(kUCKeyActionDown), flags, keyboard,
                                                0, &deadKey, characters.count, &length, &characters)
                    if result == noErr, deadKey == 0, length == 1, characters[0] == character {
                        return (key, flags & shift != 0)
                    }
                }
            }
            return nil
        }
    }

    private static func parseModifier(_ token: String) throws -> ParsedKeyPress.Modifier {
        switch token {
        case "cmd", "command", "super", "meta":
            return ParsedKeyPress.Modifier(flag: .maskCommand, keyCode: CGKeyCode(kVK_Command))
        case "shift":
            return ParsedKeyPress.Modifier(flag: .maskShift, keyCode: CGKeyCode(kVK_Shift))
        case "option", "alt":
            return ParsedKeyPress.Modifier(flag: .maskAlternate, keyCode: CGKeyCode(kVK_Option))
        case "control", "ctrl":
            return ParsedKeyPress.Modifier(flag: .maskControl, keyCode: CGKeyCode(kVK_Control))
        default:
            throw ComputerUseFailure.invalidArguments("unsupported modifier '\(token)'")
        }
    }

    private static func normalize(_ value: String) -> String {
        let token = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
        switch token {
        case "plus": return "+"
        case "minus": return "-"
        default: return token
        }
    }

    private static let keyCodeMap: [String: CGKeyCode] = [
        "return": CGKeyCode(kVK_Return),
        "enter": CGKeyCode(kVK_Return),
        "tab": CGKeyCode(kVK_Tab),
        "space": CGKeyCode(kVK_Space),
        "spacebar": CGKeyCode(kVK_Space),
        "escape": CGKeyCode(kVK_Escape),
        "esc": CGKeyCode(kVK_Escape),
        "backspace": CGKeyCode(kVK_Delete),
        "delete": CGKeyCode(kVK_ForwardDelete),
        "del": CGKeyCode(kVK_ForwardDelete),
        "forwarddelete": CGKeyCode(kVK_ForwardDelete),
        "up": CGKeyCode(kVK_UpArrow),
        "down": CGKeyCode(kVK_DownArrow),
        "left": CGKeyCode(kVK_LeftArrow),
        "right": CGKeyCode(kVK_RightArrow),
        "home": CGKeyCode(kVK_Home),
        "end": CGKeyCode(kVK_End),
        "pageup": CGKeyCode(kVK_PageUp),
        "page_up": CGKeyCode(kVK_PageUp),
        "prior": CGKeyCode(kVK_PageUp),
        "pagedown": CGKeyCode(kVK_PageDown),
        "page_down": CGKeyCode(kVK_PageDown),
        "next": CGKeyCode(kVK_PageDown),
        "caps_lock": CGKeyCode(kVK_CapsLock),
        "f1": CGKeyCode(kVK_F1),
        "f2": CGKeyCode(kVK_F2),
        "f3": CGKeyCode(kVK_F3),
        "f4": CGKeyCode(kVK_F4),
        "f5": CGKeyCode(kVK_F5),
        "f6": CGKeyCode(kVK_F6),
        "f7": CGKeyCode(kVK_F7),
        "f8": CGKeyCode(kVK_F8),
        "f9": CGKeyCode(kVK_F9),
        "f10": CGKeyCode(kVK_F10),
        "f11": CGKeyCode(kVK_F11),
        "f12": CGKeyCode(kVK_F12),
        "kp_0": CGKeyCode(kVK_ANSI_Keypad0),
        "kp_1": CGKeyCode(kVK_ANSI_Keypad1),
        "kp_2": CGKeyCode(kVK_ANSI_Keypad2),
        "kp_3": CGKeyCode(kVK_ANSI_Keypad3),
        "kp_4": CGKeyCode(kVK_ANSI_Keypad4),
        "kp_5": CGKeyCode(kVK_ANSI_Keypad5),
        "kp_6": CGKeyCode(kVK_ANSI_Keypad6),
        "kp_7": CGKeyCode(kVK_ANSI_Keypad7),
        "kp_8": CGKeyCode(kVK_ANSI_Keypad8),
        "kp_9": CGKeyCode(kVK_ANSI_Keypad9),
        "kp_enter": CGKeyCode(kVK_ANSI_KeypadEnter),
        "kp_equal": CGKeyCode(kVK_ANSI_KeypadEquals),
        "kp_multiply": CGKeyCode(kVK_ANSI_KeypadMultiply),
        "kp_add": CGKeyCode(kVK_ANSI_KeypadPlus),
        "kp_subtract": CGKeyCode(kVK_ANSI_KeypadMinus),
        "kp_decimal": CGKeyCode(kVK_ANSI_KeypadDecimal),
        "kp_divide": CGKeyCode(kVK_ANSI_KeypadDivide),
    ]
}
