// Adapted from Open Computer Use (d6958b09). See OpenComputerUse-LICENSE.txt.
import ApplicationServices
import CoreGraphics
import Foundation

enum MouseButtonKind: String {
    case left
    case right
    case middle

    var cgButton: CGMouseButton {
        switch self {
        case .left:
            return .left
        case .right:
            return .right
        case .middle:
            return .center
        }
    }

    var downEvent: CGEventType {
        switch self {
        case .left:
            return .leftMouseDown
        case .right:
            return .rightMouseDown
        case .middle:
            return .otherMouseDown
        }
    }

    var upEvent: CGEventType {
        switch self {
        case .left:
            return .leftMouseUp
        case .right:
            return .rightMouseUp
        case .middle:
            return .otherMouseUp
        }
    }
}

@available(macOS 14, *)
enum TargetedInput {
    static func clickTargeted(at point: CGPoint, button: MouseButtonKind, clickCount: Int, pid: pid_t,
                              cancelPoint: CGPoint, validate: () throws -> Void) throws {
        guard let source = CGEventSource(stateID: .privateState) else {
            throw ComputerUseFailure.message("Failed to create app-post event source.")
        }

        try validate()
        try postMouseEvent(type: .mouseMoved, source: source, point: point, button: button.cgButton, clickState: 0, pid: pid)
        for click in 1...clickCount {
            let release = try MacComputerUse.reportPartialInput(pid: pid, alreadySent: click > 1) {
                let event = try mouseRelease(source: source, point: cancelPoint, button: button, clickState: click)
                try validate()
                try postMouseEvent(type: button.downEvent, source: source, point: point, button: button.cgButton, clickState: click, pid: pid)
                return event
            }
            defer { release.postToPid(pid) }
            try MacComputerUse.reportPartialInput(pid: pid, alreadySent: true) {
                try validate()
                try MacComputerUse.checkBackground(pid: pid)
                release.location = point
            }
        }
    }

    // The release is allocated before pressing and is only posted after our own
    // press succeeds. Cleanup must not require a still-valid action lease.
    static func withPressedMouseButton(press: () throws -> Void, release: () -> Void, body: () throws -> Void) throws {
        try press()
        defer { release() }
        try body()
    }

    private static func mouseRelease(source: CGEventSource?, point: CGPoint, button: MouseButtonKind, clickState: Int) throws -> CGEvent {
        guard let event = CGEvent(mouseEventSource: source, mouseType: button.upEvent, mouseCursorPosition: point, mouseButton: button.cgButton) else {
            throw ComputerUseFailure.message("Failed to prepare mouse release before pressing.")
        }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        return event
    }

    static func dragTargeted(from start: CGPoint, to end: CGPoint, pid: pid_t, cancelPoint: CGPoint,
                             validatePath: () throws -> Void, validateDrop: () throws -> Void,
                             validateEndpoints: () throws -> Void) throws {
        guard let source = CGEventSource(stateID: .privateState) else {
            throw ComputerUseFailure.message("Failed to create targeted event source.")
        }
        // Release outside the desktop if the validated drop cannot finish.
        let release = try mouseRelease(source: source, point: cancelPoint, button: .left, clickState: 1)
        try validateEndpoints()
        try postMouseEvent(type: .mouseMoved, source: source, point: start, button: .left, clickState: 1, pid: pid)
        try withPressedMouseButton(press: {
            try validateEndpoints()
            try postMouseEvent(type: .leftMouseDown, source: source, point: start, button: .left, clickState: 1, pid: pid)
        }, release: { release.postToPid(pid) }) {
            try MacComputerUse.reportPartialInput(pid: pid, alreadySent: true) {
                let steps = dragStepCount(from: start, to: end)
                for step in 1...steps {
                    let progress = CGFloat(step) / CGFloat(steps)
                    let point = CGPoint(x: start.x + ((end.x - start.x) * progress), y: start.y + ((end.y - start.y) * progress))
                    try validatePath()
                    if step == steps { try validateDrop() }
                    try postMouseEvent(type: .leftMouseDragged, source: source, point: point, button: .left, clickState: 1, pid: pid)
                }
                try validatePath()
                try validateDrop()
                try MacComputerUse.checkBackground(pid: pid)
                release.location = end
            }
        }
    }

    static func moveDesktop(to point: CGPoint) throws {
        try postMouseEvent(type: .mouseMoved, source: nil, point: point, button: .left, clickState: 0, pid: nil)
    }

    static func clickDesktop(at point: CGPoint, button: MouseButtonKind, count: Int) throws {
        try moveDesktop(to: point)
        for click in 1...count {
            try ComputerUseSocket.requireActiveSession()
            let release = try mouseRelease(source: nil, point: point, button: button, clickState: click)
            try postMouseEvent(type: button.downEvent, source: nil, point: point, button: button.cgButton, clickState: click, pid: nil)
            release.post(tap: .cghidEventTap)
        }
    }

    static func dragDesktop(from start: CGPoint, to end: CGPoint) throws {
        let release = try mouseRelease(source: nil, point: start, button: .left, clickState: 1)
        try moveDesktop(to: start)
        try withPressedMouseButton(press: {
            try postMouseEvent(type: .leftMouseDown, source: nil, point: start, button: .left, clickState: 1, pid: nil)
        }, release: { release.post(tap: .cghidEventTap) }) {
            let steps = dragStepCount(from: start, to: end)
            for step in 1...steps {
                let fraction = CGFloat(step) / CGFloat(steps)
                let point = CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
                try postMouseEvent(type: .leftMouseDragged, source: nil, point: point, button: .left, clickState: 1, pid: nil)
                release.location = point
            }
        }
    }

    static func scrollDesktop(at point: CGPoint, vertical: Bool, delta: Int32) throws {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: vertical ? delta : 0, wheel2: vertical ? 0 : delta, wheel3: 0) else {
            throw ComputerUseFailure.message("Could not create the scroll event.")
        }
        try moveDesktop(to: point)
        try ComputerUseSocket.requireActiveSession()
        event.location = point
        event.post(tap: .cghidEventTap)
    }

    static func typeDesktopText(_ text: String, validate: () throws -> Void) throws {
        // CGEvent accepts short UTF-16 strings. Never split a surrogate pair or change the clipboard.
        let units = Array(text.utf16)
        var start = 0
        do {
            while start < units.count {
                var end = min(start + 16, units.count)
                if (0xD800...0xDBFF).contains(units[end - 1]) { end -= 1 }
                let chunk = Array(units[start..<end])
                guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                      let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else {
                    throw ComputerUseFailure.message("Could not create the text event.")
                }
                try validate()
                for event in [down, up] {
                    event.flags = []
                    event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    event.post(tap: .cghidEventTap)
                }
                start = end
                Thread.sleep(forTimeInterval: 0.008)
            }
        } catch where start > 0 {
            throw ComputerUseFailure.message("action_unverified: Partial text sent. Observe before retrying.")
        }
    }

    static func pressKey(_ specification: String, pid: pid_t?, validate: () throws -> Void) throws {
        let parsed = try KeyPressParser.parse(specification)
        guard let source = CGEventSource(stateID: .privateState) else {
            throw ComputerUseFailure.message("Failed to create key event source.")
        }
        var events: [CGEvent] = []
        var activeFlags: CGEventFlags = []

        for modifier in parsed.modifiers {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: modifier.keyCode, keyDown: true) else {
                throw ComputerUseFailure.message("Failed to create modifier key down event.")
            }

            activeFlags.insert(modifier.flag)
            event.flags = activeFlags
            events.append(event)
        }

        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: parsed.keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: parsed.keyCode, keyDown: false) else {
            throw ComputerUseFailure.message("Failed to create key event.")
        }

        keyDown.flags = activeFlags
        keyUp.flags = activeFlags
        events += [keyDown, keyUp]

        for modifier in parsed.modifiers.reversed() {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: modifier.keyCode, keyDown: false) else {
                throw ComputerUseFailure.message("Failed to create modifier key up event.")
            }

            activeFlags.remove(modifier.flag)
            event.flags = activeFlags
            events.append(event)
        }

        let current = try KeyPressParser.parse(specification)
        guard current.keyCode == parsed.keyCode,
              current.modifiers.map(\.keyCode) == parsed.modifiers.map(\.keyCode) else {
            throw ComputerUseFailure.unavailable("The keyboard layout changed before dispatch. Observe again.")
        }
        try validate()
        if let pid {
            try MacComputerUse.checkBackground(pid: pid)
            for event in events { event.postToPid(pid) }
        } else {
            for event in events { event.post(tap: .cghidEventTap) }
        }
    }

    static func dragStepCount(from start: CGPoint, to end: CGPoint) -> Int {
        let distance = hypot(end.x - start.x, end.y - start.y)
        return min(max(Int((distance / 4).rounded(.up)), 10), 60)
    }

    private static func postMouseEvent(type: CGEventType, source: CGEventSource?, point: CGPoint, button: CGMouseButton, clickState: Int, pid: pid_t?) throws {
        if let pid {
            try MacComputerUse.checkBackground(pid: pid)
        } else {
            try ComputerUseSocket.requireActiveSession()
        }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
            throw ComputerUseFailure.message("Failed to create mouse event \(type.rawValue).")
        }

        event.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        if let pid { event.postToPid(pid) }
        else { event.post(tap: .cghidEventTap) }
        Thread.sleep(forTimeInterval: type == .leftMouseDragged && pid == nil ? 0.009 : 0.03)
    }
}
