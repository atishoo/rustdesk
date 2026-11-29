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
        try postMouseEventToPid(type: .mouseMoved, source: source, point: point, button: button.cgButton, clickState: 0, pid: pid)
        for click in 1...clickCount {
            let release = try MacComputerUse.reportPartialInput(pid: pid, alreadySent: click > 1) {
                let event = try mouseRelease(source: source, point: cancelPoint, button: button, clickState: click)
                try validate()
                try postMouseEventToPid(type: button.downEvent, source: source, point: point, button: button.cgButton, clickState: click, pid: pid)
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
        try postMouseEventToPid(type: .mouseMoved, source: source, point: start, button: .left, clickState: 1, pid: pid)
        try withPressedMouseButton(press: {
            try validateEndpoints()
            try postMouseEventToPid(type: .leftMouseDown, source: source, point: start, button: .left, clickState: 1, pid: pid)
        }, release: { release.postToPid(pid) }) {
            try MacComputerUse.reportPartialInput(pid: pid, alreadySent: true) {
                let steps = dragStepCount(from: start, to: end)
                for step in 1...steps {
                    let progress = CGFloat(step) / CGFloat(steps)
                    let point = CGPoint(x: start.x + ((end.x - start.x) * progress), y: start.y + ((end.y - start.y) * progress))
                    try validatePath()
                    if step == steps { try validateDrop() }
                    try postMouseEventToPid(type: .leftMouseDragged, source: source, point: point, button: .left, clickState: 1, pid: pid)
                }
                try validatePath()
                try validateDrop()
                try MacComputerUse.checkBackground(pid: pid)
                release.location = end
            }
        }
    }

    static func pressKey(_ specification: String, pid: pid_t, validate: () throws -> Void) throws {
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

            event.flags = activeFlags
            events.append(event)
            activeFlags.remove(modifier.flag)
        }

        guard try KeyPressParser.parse(specification).keyCode == parsed.keyCode else {
            throw ComputerUseFailure.unavailable("The keyboard layout changed before dispatch. Observe again.")
        }
        try validate()
        try MacComputerUse.checkBackground(pid: pid)
        for event in events { event.postToPid(pid) }
    }

    static func dragStepCount(from start: CGPoint, to end: CGPoint) -> Int {
        let distance = hypot(end.x - start.x, end.y - start.y)
        return min(max(Int((distance / 4).rounded(.up)), 10), 60)
    }

    private static func postMouseEventToPid(type: CGEventType, source: CGEventSource, point: CGPoint, button: CGMouseButton, clickState: Int, pid: pid_t) throws {
        try MacComputerUse.checkBackground(pid: pid)
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
            throw ComputerUseFailure.message("Failed to create mouse event \(type.rawValue).")
        }

        event.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        event.postToPid(pid)
        Thread.sleep(forTimeInterval: 0.03)
    }
}
