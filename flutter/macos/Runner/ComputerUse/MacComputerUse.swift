import AppKit
import ApplicationServices
import ImageIO
import os
import ScreenCaptureKit

enum ComputerUseFailure: LocalizedError {
    case invalidArguments(String)
    case message(String)
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .message(let detail): return detail
        case .invalidArguments(let detail), .unavailable(let detail): return "background_unavailable: \(detail)"
        }
    }
}

@available(macOS 14, *)
enum MacComputerUse {
    static let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "卡皮远控"
    private static let textLimit = 8192 // Matches the MCP tool schemas in src/computer_use/mod.rs.

    fileprivate struct Window: Sendable {
        let id: CGWindowID
        let pid: pid_t
        let title: String
        let application: String
        let bounds: CGRect
        let layer: Int

        var selector: String { "window:\(id)" }
    }

    fileprivate struct ObservedControl {
        let element: AXUIElement
        let name: String
        let record: [String: Any]
    }

    enum Observation {
        case window(WindowObservation)
        case application(URL, String)
        case desktop(DesktopObservation)
    }

    struct DesktopObservation {
        let display: CGDirectDisplayID
        let bounds: CGRect
        let pid: pid_t
        let window: AXUIElement?
        let focus: AXUIElement?
    }

    struct WindowObservation {
        fileprivate let window: Window
        fileprivate let controls: [ObservedControl]
        fileprivate let focusIndex: Int?
        fileprivate let hasScreenshot: Bool
    }

    static func perform(_ request: [String: Any], observation: inout Observation?) throws -> [String: Any] {
        let tool = try string(request, "tool")
        let previous = observation
        observation = nil
        if tool == "list_apps" {
            let descriptions = windows().map {
                "\($0.selector) \($0.application) — \($0.title) (pid \($0.pid))"
                    .replacingOccurrences(of: "\r", with: "\\r")
                    .replacingOccurrences(of: "\n", with: "\\n")
            }
            return ["ok": true, "text": descriptions.joined(separator: "\n")]
        }

        if tool == "get_desktop_state" {
            return try desktopSnapshot(request, observation: &observation)
        }
        if tool != "get_app_state", !AXIsProcessTrusted() {
            throw ComputerUseFailure.unavailable("请在系统设置中为\(MacComputerUse.appName)开启「辅助功能」权限。")
        }
        if request["display_id"] != nil {
            guard case let .desktop(desktop) = previous,
                  request["display_id"] as? CGDirectDisplayID == desktop.display,
                  request["expected_pid"] as? pid_t == desktop.pid else {
                throw ComputerUseFailure.unavailable("Call get_desktop_state again before desktop input.")
            }
            return try desktopAction(tool, request, desktop)
        }
        let selector = try string(request, "app")
        let matches = matchingWindows(selector)
        if matches.isEmpty, tool == "get_app_state", let (url, identifier) = installedApplication(selector) {
            observation = .application(url, identifier)
            return ["ok": true, "snapshot": ["app": ["name": selector, "bundleIdentifier": identifier], "canOpen": true]]
        }
        if tool == "open_app" {
            guard case let .application(url, identifier) = previous, matches.isEmpty,
                  let current = installedApplication(selector), current == (url, identifier) else {
                throw ComputerUseFailure.unavailable("The application changed. Call get_app_state again.")
            }
            return try openApplication(url, identifier: identifier)
        }
        guard matches.count == 1, let window = matches.first else {
            throw ComputerUseFailure.unavailable("No unique window for \(selector). Choose a window ID from list_apps.")
        }
        if tool == "get_app_state" {
            return ["ok": true, "snapshot": try snapshot(window, request: request, observation: &observation)]
        }

        guard case let .window(previousObservation) = previous, previousObservation.window.id == window.id,
              previousObservation.window.pid == window.pid, previousObservation.window.bounds == window.bounds,
              request["expected_pid"] as? Int == Int(window.pid),
              request["windowHandle"] as? Int == Int(window.id),
              let savedBounds = request["windowBounds"] as? [String: CGFloat],
              rectangle(savedBounds) == window.bounds else {
            throw ComputerUseFailure.unavailable("The target changed. Call get_app_state again.")
        }

        let application = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(application, 0.25)
        let root = try accessibilityWindow(window, application: application)
        let observedControls = previousObservation.controls
        if let observedRoot = observedControls.first, !CFEqual(observedRoot.element, root) {
            throw ComputerUseFailure.unavailable("The Accessibility window changed. Observe again.")
        }
        let control = try (request["element"] as? [String: Any]).map { reference in
            guard let index = reference["index"] as? Int, observedControls.indices.contains(index) else {
                throw ComputerUseFailure.unavailable("The selected control was not observed.")
            }
            return try resolveControl(observedControls[index], root: root, window: window)
        }
        guard let (previousPID, previousWindow) = foregroundWindow() else {
            throw ComputerUseFailure.unavailable("Cannot identify the foreground window.")
        }
        try checkBackground(pid: window.pid)

        var point: CGPoint?
        var click: (MouseButtonKind, Int)?
        switch tool {
        case "click":
            guard control == nil || (request["x"] == nil && request["y"] == nil) else {
                throw ComputerUseFailure.invalidArguments("Provide either element_index or both x and y.")
            }
            let buttonName = request["mouse_button"] as? String ?? "left"
            let count = request["click_count"] as? Int ?? 1
            guard let button = MouseButtonKind(rawValue: buttonName), (1...3).contains(count) else {
                throw ComputerUseFailure.invalidArguments("Invalid button or click count.")
            }
            if let control {
                guard buttonName == "left", count == 1, actions(control).contains(kAXPressAction) else {
                    throw ComputerUseFailure.unavailable("The selected control does not support a single accessibility click.")
                }
                try requireEnabled(control)
                try checkBackground(pid: window.pid)
                try succeeded(AXUIElementPerformAction(control, kAXPressAction as CFString), "Press failed.")
                point = frame(control).map { CGPoint(x: $0.midX, y: $0.midY) }
            } else {
                guard previousObservation.hasScreenshot else {
                    throw ComputerUseFailure.unavailable("Coordinate actions require a screenshot from the current observation.")
                }
                let target = try screenPoint(request, x: "x", y: "y", bounds: window.bounds)
                let hit = try pointerControl(at: target, observedControls: observedControls, root: root, window: window)
                try TargetedInput.clickTargeted(at: target, button: button, clickCount: count, pid: window.pid,
                                                cancelPoint: try outsideDesktopPoint()) {
                    try requireUniquePointerTarget(window, from: target)
                    try requireHit(hit, at: target, application: application)
                }
                point = target
            }
            click = (button, count)
        case "scroll":
            let direction = try string(request, "direction")
            guard ["up", "down", "left", "right"].contains(direction) else {
                throw ComputerUseFailure.invalidArguments("Unsupported scroll direction.")
            }
            let pages = request["pages"] as? Double ?? 1
            guard pages.isFinite, (0.1...10).contains(pages) else {
                throw ComputerUseFailure.invalidArguments("pages must be between 0.1 and 10.")
            }
            guard pages == pages.rounded(.towardZero), let control,
                  let (scrollbar, button) = scrollPageTarget(control, direction: direction) else {
                throw ComputerUseFailure.unavailable("Scrolling requires whole pages and a selected scroll area or bar with a page control.")
            }
            guard let observedButton = observedControls.first(where: { CFEqual($0.element, button) }) else {
                throw ComputerUseFailure.unavailable("The page control was absent from the observation.")
            }
            try requireEnabled(control)
            for page in 0..<Int(pages) {
                try reportPartialInput(pid: window.pid, alreadySent: page > 0) {
                    let target = try resolveControl(observedButton, root: root, window: window, checkFrame: page == 0)
                    guard let (currentBar, currentButton) = scrollPageTarget(control, direction: direction),
                          CFEqual(scrollbar, currentBar), CFEqual(target, currentButton) else {
                        throw ComputerUseFailure.unavailable("The page control changed. Observe again.")
                    }
                    try requireEnabled(target)
                    try checkBackground(pid: window.pid)
                    try succeeded(AXUIElementPerformAction(target, kAXPressAction as CFString), "Scrolling may have partly occurred. Observe the window before retrying.")
                }
            }
            point = frame(button).map { CGPoint(x: $0.midX, y: $0.midY) }
        case "drag":
            guard previousObservation.hasScreenshot else {
                throw ComputerUseFailure.unavailable("Coordinate actions require a screenshot from the current observation.")
            }
            let start = try screenPoint(request, x: "from_x", y: "from_y", bounds: window.bounds)
            let end = try screenPoint(request, x: "to_x", y: "to_y", bounds: window.bounds)
            let source = try pointerControl(at: start, observedControls: observedControls, root: root, window: window)
            let destination = try pointerControl(at: end, observedControls: observedControls, root: root, window: window)
            let validatePath = {
                try requireUniquePointerTarget(window, from: start, to: end)
            }
            let validateDrop = { try requireHit(destination, at: end, application: application) }
            try TargetedInput.dragTargeted(from: start, to: end, pid: window.pid, cancelPoint: try outsideDesktopPoint(),
                                           validatePath: validatePath, validateDrop: validateDrop) {
                try validatePath()
                try requireHit(source, at: start, application: application)
                try validateDrop()
            }
            point = end
        case "type_text":
            let text = try inputText(request, "text")
            let target = try control ?? resolveObservedFocus(previousObservation, root: root, window: window)
            let role = attribute(target, kAXRoleAttribute) as? String ?? ""
            guard [kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String].contains(role),
                  attribute(target, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else {
                throw ComputerUseFailure.unavailable("Focus a text control in the target app or use set_value.")
            }
            try requireEnabled(target)
            var editableSelection = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(target, kAXSelectedTextAttribute as CFString, &editableSelection) == .success,
                  editableSelection.boolValue else {
                throw ComputerUseFailure.unavailable("The selected text cannot be written through Accessibility. Try set_value.")
            }
            if control == nil {
                _ = try requireObservedFocus(target, application: application, root: root, window: window)
            }
            try checkBackground(pid: window.pid)
            try succeeded(AXUIElementSetAttributeValue(target, kAXSelectedTextAttribute as CFString, text as CFString), "Text insertion failed.")
            point = frame(target).map { CGPoint(x: $0.midX, y: $0.midY) }
        case "press_key":
            let focused = try resolveObservedFocus(previousObservation, root: root, window: window)
            try requireEnabled(focused)
            try TargetedInput.pressKey(try string(request, "key"), pid: window.pid) {
                _ = try requireObservedFocus(focused, application: application, root: root, window: window)
            }
            point = frame(focused).map { CGPoint(x: $0.midX, y: $0.midY) }
        case "set_value":
            guard let control else { throw ComputerUseFailure.invalidArguments("element_index is required.") }
            let value = try inputText(request, "value", allowEmpty: true)
            let element = control
            try requireEnabled(element)
            guard attribute(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else {
                throw ComputerUseFailure.unavailable("Secure text fields are unavailable through this tool.")
            }
            var settable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success,
                  settable.boolValue, let current = attribute(element, kAXValueAttribute) else {
                throw ComputerUseFailure.unavailable("The target value is not editable.")
            }
            let valueType = CFGetTypeID(current)
            let replacement: CFTypeRef
            switch valueType {
            case CFStringGetTypeID(): replacement = value as CFString
            case CFNumberGetTypeID(): replacement = try numberValue(value)
            case CFBooleanGetTypeID():
                switch value.lowercased() {
                case "true", "1": replacement = kCFBooleanTrue
                case "false", "0": replacement = kCFBooleanFalse
                default: throw ComputerUseFailure.invalidArguments("value must be true or false.")
                }
            default: throw ComputerUseFailure.unavailable("The target value type cannot be written.")
            }
            try checkBackground(pid: window.pid)
            try succeeded(AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, replacement), "Write failed.")
            let deadline = Date().addingTimeInterval(0.6)
            while true {
                if let observed = attribute(element, kAXValueAttribute),
                   CFGetTypeID(observed) == valueType, CFEqual(observed, replacement) { break }
                guard Date() < deadline else {
                    throw ComputerUseFailure.message("action_unverified: the value was written but could not be verified. Observe before retrying.")
                }
                Thread.sleep(forTimeInterval: 0.03)
            }
            point = frame(element).map { CGPoint(x: $0.midX, y: $0.midY) }
        default:
            throw ComputerUseFailure.invalidArguments("Unknown tool \(tool).")
        }

        // Posting to a PID can succeed before the target processes the event.
        Thread.sleep(forTimeInterval: 0.12)
        guard let (currentPID, currentWindow) = foregroundWindow(),
              currentPID == previousPID, currentWindow == previousWindow else {
            resetOpenComputerUseVisualCursor()
            return ["ok": false, "error": "foreground_changed: action may have been delivered; observe before retrying."]
        }
        try ComputerUseSocket.requireActiveSession()
        if let point, window.bounds.contains(point), windows().contains(where: { $0.id == window.id && $0.pid == window.pid }) {
            drawCursor(at: point, in: window, root: root, click: click)
        }
        return ["ok": true, "text": tool == "set_value" ? "Value verified." : "Action delivered. Observe the window to verify its effect."]
    }

    private static func checkDesktop() throws {
        try ComputerUseSocket.requireActiveSession()
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionOnConsoleKey] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else {
            throw ComputerUseFailure.unavailable("The desktop is locked or inactive.")
        }
    }

    private static func desktopFocus() -> AXUIElement? {
        asElement(attribute(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute))
    }

    private static func desktopSnapshot(_ request: [String: Any], observation: inout Observation?) throws -> [String: Any] {
        try checkDesktop()
        let display = request["display_id"] as? CGDirectDisplayID ?? CGMainDisplayID()
        let bounds = CGDisplayBounds(display)
        guard CGDisplayIsActive(display) != 0, !bounds.isEmpty,
              let app = NSWorkspace.shared.frontmostApplication else {
            throw ComputerUseFailure.unavailable("The requested display or desktop is unavailable.")
        }
        resetOpenComputerUseVisualCursor()
        let window = foregroundWindow()?.1
        let focus = desktopFocus()
        guard let image = capture(bounds, display: display) else {
            throw ComputerUseFailure.message("无法截取桌面。请检查\(appName)的屏幕录制权限和显示器状态。")
        }
        try checkDesktop()
        guard foregroundPID() == app.processIdentifier, CGDisplayBounds(display) == bounds else {
            throw ComputerUseFailure.unavailable("Desktop changed during capture. Call get_desktop_state again.")
        }
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success, displays.contains(display) else {
            throw ComputerUseFailure.unavailable("The display is no longer available.")
        }
        observation = .desktop(DesktopObservation(display: display, bounds: bounds, pid: app.processIdentifier,
                                                   window: window, focus: focus))
        return ["ok": true, "snapshot": [
            "displayID": display, "displayIDs": displays, "windowBounds": jsonFrame(bounds),
            "app": ["name": app.localizedName ?? "", "pid": app.processIdentifier],
            "screenshotPngBase64": image.0.base64EncodedString(),
        ]]
    }

    private static func desktopAction(_ tool: String, _ request: [String: Any], _ desktop: DesktopObservation) throws -> [String: Any] {
        func validate() throws {
            try checkDesktop()
            guard CGDisplayIsActive(desktop.display) != 0, CGDisplayBounds(desktop.display) == desktop.bounds,
                  foregroundPID() == desktop.pid else {
                throw ComputerUseFailure.unavailable("Desktop changed before input. Call get_desktop_state again.")
            }
            if foregroundWindow()?.1 != desktop.window {
                throw ComputerUseFailure.unavailable("Window changed before input. Call get_desktop_state again.")
            }
            if tool == "type_text" || tool == "press_key" {
                guard desktopFocus() == desktop.focus else {
                    throw ComputerUseFailure.unavailable("Focus changed before input. Call get_desktop_state again.")
                }
                if let focus = desktop.focus, attribute(focus, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole {
                    throw ComputerUseFailure.unavailable("Cannot send keystrokes to a secure text field.")
                }
            }
        }
        switch tool {
        case "press_key":
            try TargetedInput.pressKey(try string(request, "key"), pid: nil, validate: validate)
        case "type_text":
            try TargetedInput.typeDesktopText(try inputText(request, "text"), validate: validate)
        case "drag":
            let start = try screenPoint(request, x: "from_x", y: "from_y", bounds: desktop.bounds)
            let end = try screenPoint(request, x: "to_x", y: "to_y", bounds: desktop.bounds)
            try validate()
            try TargetedInput.dragDesktop(from: start, to: end)
        case "click", "move", "scroll":
            let point = try screenPoint(request, x: "x", y: "y", bounds: desktop.bounds)
            try validate()
            if tool == "click" {
                guard let button = MouseButtonKind(rawValue: request["mouse_button"] as? String ?? "left"),
                      let count = request["click_count"] as? Int, (1...3).contains(count) else {
                    throw ComputerUseFailure.invalidArguments("Invalid button or click count.")
                }
                try TargetedInput.clickDesktop(at: point, button: button, count: count)
            } else if tool == "scroll" {
                let direction = try string(request, "direction")
                guard let pages = request["pages"] as? Double, (0.1...10).contains(pages),
                      ["up", "down", "left", "right"].contains(direction) else {
                    throw ComputerUseFailure.invalidArguments("Invalid scroll direction or pages.")
                }
                let vertical = direction == "up" || direction == "down"
                let distance = (vertical ? desktop.bounds.height : desktop.bounds.width) * pages * 0.8
                let delta = Int32(distance.rounded()) * (direction == "up" || direction == "left" ? 1 : -1)
                try TargetedInput.scrollDesktop(at: point, vertical: vertical, delta: delta)
            } else {
                try TargetedInput.moveDesktop(to: point)
            }
        default:
            throw ComputerUseFailure.invalidArguments("Unsupported desktop action.")
        }
        Thread.sleep(forTimeInterval: 0.15)
        return ["ok": true, "text": "Desktop input sent. Use get_desktop_state to verify its effect."]
    }

    static func checkBackground(pid: pid_t) throws {
        guard pid > 0, pid != getpid(), let foreground = foregroundPID(), foreground != pid else {
            throw ComputerUseFailure.unavailable("The target is in use in the foreground.")
        }
        try ComputerUseSocket.requireActiveSession()
    }

    static func reportPartialInput<T>(pid: pid_t, alreadySent: Bool, _ send: () throws -> T) throws -> T {
        do { return try send() }
        catch where alreadySent {
            let status = foregroundPID() == pid ? "foreground_changed" : "action_unverified"
            throw ComputerUseFailure.message("\(status): Part of the action was sent. Observe before retrying. \(error.localizedDescription)")
        }
    }

    private static func outsideDesktopPoint() throws -> CGPoint {
        let readScreens = { currentVisualCursorScreenMappings().map(\.screenStateFrame) }
        let screens = Thread.isMainThread ? readScreens() : DispatchQueue.main.sync(execute: readScreens)
        guard let minX = screens.map(\.minX).min(), let minY = screens.map(\.minY).min() else {
            throw ComputerUseFailure.unavailable("Cannot identify the desktop bounds for pointer cleanup.")
        }
        return CGPoint(x: minX - 1, y: minY - 1)
    }

    private static func foregroundPID() -> pid_t? {
        // NSWorkspace.shared is thread-safe, so this final check does not wait for the UI.
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    private static func foregroundWindow() -> (pid_t, AXUIElement?)? {
        guard let pid = foregroundPID() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(app, 0.25) == .success else { return nil }
        var rawWindow: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &rawWindow)
        guard foregroundPID() == pid else { return nil }
        if status == .noValue { return (pid, nil) }
        guard status == .success, let window = asElement(rawWindow) else { return nil }
        return (pid, window)
    }

    private static func snapshot(_ window: Window, request: [String: Any], observation: inout Observation?) throws -> [String: Any] {
        let application = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(application, 0.25)
        var result: [String: Any] = [
            "app": ["name": window.application, "pid": Int(window.pid)],
            "windowTitle": window.title, "windowHandle": Int(window.id), "windowBounds": jsonFrame(window.bounds),
            "elementCoordinates": "window_points",
        ]
        var collected: [ObservedControl] = []
        var initialFocus: AXUIElement?
        if request["include_ax"] as? Bool ?? true {
            do {
                guard AXIsProcessTrusted() else {
                    throw ComputerUseFailure.message("请在系统设置中为\(MacComputerUse.appName)开启「辅助功能」权限。")
                }
                let root = try accessibilityWindow(window, application: application)
                initialFocus = try? keyboardTarget(application, root: root, window: window)
                let deadline = Date().addingTimeInterval(2)
                var queue: [(AXUIElement, [Int])] = [(root, [])]
                var cursor = 0
                while cursor < queue.count, collected.count < 400, Date() < deadline {
                    let (element, path) = queue[cursor]
                    cursor += 1
                    let name = controlName(element)
                    let properties = record(element, name: name, index: collected.count, path: path, window: window)
                    collected.append(ObservedControl(element: element, name: name, record: properties))
                    if path.count < 32 {
                        for (index, child) in children(element).prefix(400 - queue.count).enumerated() {
                            queue.append((child, path + [index]))
                        }
                    }
                }
                result["elements"] = collected.map(\.record)
                result["treeTruncated"] = cursor < queue.count || queue.count == 400
            } catch {
                result["accessibilityUnavailable"] = error.localizedDescription
            }
        }
        if request["include_screenshot"] as? Bool ?? true {
            if let image = capture(window.bounds, window: window) {
                result["screenshotPngBase64"] = image.0.base64EncodedString()
                result["screenshotWidth"] = image.1
                result["screenshotHeight"] = image.2
            } else {
                result["screenshotUnavailable"] = "无法捕获窗口。请检查\(MacComputerUse.appName)的屏幕录制权限和目标窗口状态。"
            }
        }
        guard windows().contains(where: { $0.id == window.id && $0.pid == window.pid && $0.bounds == window.bounds }) else {
            throw ComputerUseFailure.unavailable("The window moved during observation. Observe again.")
        }
        let hasScreenshot = result["screenshotPngBase64"] != nil
        if !collected.isEmpty || hasScreenshot {
            var focusIndex: Int?
            if let root = collected.first?.element,
               let confirmed = try? requireObservedFocus(initialFocus, application: application, root: root, window: window),
               let index = collected.firstIndex(where: { CFEqual($0.element, confirmed) }) {
                result["focusedElementIndex"] = index
                focusIndex = index
            }
            observation = .window(WindowObservation(window: window, controls: collected, focusIndex: focusIndex, hasScreenshot: hasScreenshot))
        }
        return result
    }

    private static func windows() -> [Window] {
        guard let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                  let name = row[kCGWindowOwnerName as String] as? String,
                  let rawBounds = row[kCGWindowBounds as String] as? [String: CGFloat],
                  let bounds = rectangle(rawBounds), bounds.width >= 32, bounds.height >= 32,
                  let layer = row[kCGWindowLayer as String] as? Int, layer == 0, pid != getpid() else { return nil }
            return Window(id: id, pid: pid, title: row[kCGWindowName as String] as? String ?? "", application: name,
                          bounds: bounds, layer: layer)
        }
    }

    private static func matchingWindows(_ selector: String) -> [Window] {
        windows().filter { window in
            if selector.hasPrefix("window:") { return selector == window.selector }
            if String(window.pid) == selector || window.application.caseInsensitiveCompare(selector) == .orderedSame { return true }
            guard let url = NSRunningApplication(processIdentifier: window.pid)?.bundleURL else { return false }
            return matchesApplication(url, selector)
        }
    }

    private static func matchesApplication(_ url: URL, _ name: String) -> Bool {
        url.pathExtension.caseInsensitiveCompare("app") == .orderedSame &&
            (url.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(name) == .orderedSame ||
             FileManager.default.displayName(atPath: url.path).caseInsensitiveCompare(name) == .orderedSame)
    }

    private static func installedApplication(_ name: String) -> (URL, String)? {
        // Include Utilities and Safari's system location without interpreting the selector as a path.
        let folders = FileManager.default.urls(for: .allApplicationsDirectory, in: [.userDomainMask, .localDomainMask, .systemDomainMask])
            .map { $0.resolvingSymlinksInPath() }
        let matches = Set(folders.flatMap { folder in
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        }.filter { matchesApplication($0, name) }
            .map { $0.resolvingSymlinksInPath() })
        guard matches.count == 1, let url = matches.first, folders.contains(url.deletingLastPathComponent()),
              let bundle = Bundle(url: url), bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL",
              let identifier = bundle.bundleIdentifier, identifier != Bundle.main.bundleIdentifier else { return nil }
        return (url, identifier)
    }

    private static func openApplication(_ url: URL, identifier: String) throws -> [String: Any] {
        guard let foreground = foregroundPID(),
              !NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains(where: { $0.processIdentifier == foreground }) else {
            throw ComputerUseFailure.unavailable("The target is in use in the foreground.")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.promptsUserIfNeeded = false
        let completion = DispatchSemaphore(value: 0)
        let launched = OSAllocatedUnfairLock(initialState: false)
        try ComputerUseSocket.requireActiveSession()
        NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
            if error == nil, let app, !app.isTerminated, app.bundleIdentifier == identifier,
               app.bundleURL?.resolvingSymlinksInPath() == url {
                launched.withLock { $0 = true }
            }
            completion.signal()
        }
        guard completion.wait(timeout: .now() + 10) == .success, launched.withLock({ $0 }) else {
            throw ComputerUseFailure.message("action_unverified: Could not confirm application launch. Check list_apps before retrying.")
        }
        try ComputerUseSocket.requireActiveSession()
        guard foregroundPID() == foreground else {
            throw ComputerUseFailure.message("foreground_changed: The application may have opened. Check list_apps before retrying.")
        }
        return ["ok": true, "text": "Application running. Check list_apps to verify its window."]
    }

    private static func accessibilityWindow(_ window: Window, application: AXUIElement) throws -> AXUIElement {
        let matches = (attribute(application, kAXWindowsAttribute) as? [AXUIElement] ?? []).filter { element in
            guard frame(element) == window.bounds else { return false }
            let title = attribute(element, kAXTitleAttribute) as? String ?? ""
            return window.title.isEmpty || title == window.title
        }
        guard matches.count == 1, let root = matches.first else {
            throw ComputerUseFailure.unavailable("Could not identify the Accessibility window unambiguously.")
        }
        return root
    }

    private static func resolveControl(_ control: ObservedControl, root: AXUIElement, window: Window, checkFrame: Bool = true) throws -> AXUIElement {
        let observed = control.record
        guard let path = observed["path"] as? [Int], let index = observed["index"] as? Int, path.count <= 32 else {
            throw ComputerUseFailure.invalidArguments("Invalid element reference.")
        }
        var element = root
        for step in path {
            let candidates = children(element)
            guard candidates.indices.contains(step) else { throw ComputerUseFailure.unavailable("Element expired.") }
            element = candidates[step]
        }
        guard CFEqual(element, control.element) else {
            throw ComputerUseFailure.unavailable("The observed control was replaced. Observe again.")
        }
        let name = controlName(element)
        guard name == control.name else {
            throw ComputerUseFailure.unavailable("Element changed. Observe before acting.")
        }
        let actual = record(element, name: name, index: index, path: path, window: window)
        for key in ["controlType", "identifier"] where actual[key] as? String != observed[key] as? String {
            throw ComputerUseFailure.unavailable("Element changed. Observe before acting.")
        }
        guard !checkFrame || actual["frame"] as? [String: CGFloat] == observed["frame"] as? [String: CGFloat] else {
            throw ComputerUseFailure.unavailable("Element moved. Observe before acting.")
        }
        return element
    }

    private static func controlName(_ element: AXUIElement) -> String {
        attribute(element, kAXTitleAttribute) as? String ?? attribute(element, kAXDescriptionAttribute) as? String ?? ""
    }

    private static func record(_ element: AXUIElement, name: String, index: Int, path: [Int], window: Window) -> [String: Any] {
        var result: [String: Any] = [
            "index": index, "path": path, "controlType": attribute(element, kAXRoleAttribute) as? String ?? "",
            "name": String(name.prefix(320)),
            "identifier": attribute(element, kAXIdentifierAttribute) as? String ?? "",
            "actions": actions(element),
        ]
        if let geometry = frame(element) {
            result["frame"] = jsonFrame(geometry.offsetBy(dx: -window.bounds.minX, dy: -window.bounds.minY))
        }
        if attribute(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
           let value = attribute(element, kAXValueAttribute) {
            if let text = value as? String { result["value"] = String(text.prefix(500)) }
            else if let number = value as? NSNumber, number.doubleValue.isFinite { result["value"] = number }
        }
        return result
    }

    private static func keyboardTarget(_ app: AXUIElement, root: AXUIElement, window: Window) throws -> AXUIElement {
        guard let currentWindow = asElement(attribute(app, kAXFocusedWindowAttribute)), CFEqual(currentWindow, root),
              let focused = asElement(attribute(app, kAXFocusedUIElementAttribute)),
              let owner = asElement(attribute(focused, kAXWindowAttribute)), CFEqual(owner, root),
              let frame = frame(focused), window.bounds.intersects(frame) else {
            throw ComputerUseFailure.unavailable("Only the target app's focused window can receive background keys.")
        }
        return focused
    }

    private static func requireObservedFocus(_ observed: AXUIElement?, application: AXUIElement, root: AXUIElement, window: Window) throws -> AXUIElement {
        guard let observed, CFEqual(try keyboardTarget(application, root: root, window: window), observed) else {
            throw ComputerUseFailure.unavailable("The focused control was not observed or has changed. Observe again.")
        }
        return observed
    }

    private static func resolveObservedFocus(_ observation: WindowObservation, root: AXUIElement, window: Window) throws -> AXUIElement {
        guard let index = observation.focusIndex else {
            throw ComputerUseFailure.unavailable("No focused control was identified in the observation.")
        }
        return try resolveControl(observation.controls[index], root: root, window: window)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        guard AXUIElementSetMessagingTimeout(element, 0.25) == .success else { return nil }
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func asElement(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func actions(_ element: AXUIElement) -> [String] {
        guard AXUIElementSetMessagingTimeout(element, 0.25) == .success else { return [] }
        var names: CFArray?
        return AXUIElementCopyActionNames(element, &names) == .success ? names as? [String] ?? [] : []
    }

    private static func scrollPageTarget(_ element: AXUIElement, direction: String) -> (AXUIElement, AXUIElement)? {
        let vertical = direction == "up" || direction == "down"
        let scrollBar: AXUIElement
        switch attribute(element, kAXRoleAttribute) as? String {
        case kAXScrollAreaRole:
            let name = vertical ? kAXVerticalScrollBarAttribute : kAXHorizontalScrollBarAttribute
            guard let bar = asElement(attribute(element, name)) else { return nil }
            scrollBar = bar
        case kAXScrollBarRole:
            let orientation = vertical ? kAXVerticalOrientationValue : kAXHorizontalOrientationValue
            guard attribute(element, kAXOrientationAttribute) as? String == orientation else { return nil }
            scrollBar = element
        default:
            return nil
        }
        let subrole = direction == "up" || direction == "left" ? kAXDecrementPageSubrole : kAXIncrementPageSubrole
        let matches = children(scrollBar).filter { attribute($0, kAXSubroleAttribute) as? String == subrole }
        guard matches.count == 1, let button = matches.first, actions(button).contains(kAXPressAction) else { return nil }
        return (scrollBar, button)
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let rawOrigin = attribute(element, kAXPositionAttribute), CFGetTypeID(rawOrigin) == AXValueGetTypeID(),
              let rawSize = attribute(element, kAXSizeAttribute), CFGetTypeID(rawSize) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(rawOrigin as! AXValue, .cgPoint, &origin),
              AXValueGetValue(rawSize as! AXValue, .cgSize, &size) else { return nil }
        let geometry = CGRect(origin: origin, size: size)
        return CursorRestingAnchor.isUsable(geometry) ? geometry : nil
    }

    private static func elementAt(_ point: CGPoint, application: AXUIElement) -> AXUIElement? {
        var element: AXUIElement?
        return AXUIElementCopyElementAtPosition(application, Float(point.x), Float(point.y), &element) == .success ? element : nil
    }

    private static func pointerControl(at point: CGPoint, observedControls: [ObservedControl], root: AXUIElement, window: Window) throws -> AXUIElement {
        let localPoint = CGPoint(x: point.x - window.bounds.minX, y: point.y - window.bounds.minY)
        let candidates = observedControls.compactMap { control -> (ObservedControl, [Int])? in
            guard let values = control.record["frame"] as? [String: CGFloat], rectangle(values)?.contains(localPoint) == true,
                  let path = control.record["path"] as? [Int] else { return nil }
            return (control, path)
        }
        guard let (target, path) = candidates.max(by: { $0.1.count < $1.1.count }), !path.isEmpty,
              candidates.allSatisfy({ path.starts(with: $0.1) }) else {
            throw ComputerUseFailure.unavailable("The point does not identify a unique observed accessibility control.")
        }
        let control = try resolveControl(target, root: root, window: window)
        try requireEnabled(control)
        return control
    }

    private static func requireHit(_ control: AXUIElement, at point: CGPoint, application: AXUIElement) throws {
        guard let hit = elementAt(point, application: application), CFEqual(hit, control) else {
            throw ComputerUseFailure.unavailable("The point no longer hits the observed control. Observe again.")
        }
    }

    private static func requireEnabled(_ element: AXUIElement) throws {
        if attribute(element, kAXEnabledAttribute) as? Bool == false {
            throw ComputerUseFailure.unavailable("The target control is disabled.")
        }
    }

    private static func succeeded(_ error: AXError, _ detail: String) throws {
        if error == .cannotComplete {
            throw ComputerUseFailure.message("action_unverified: Accessibility did not confirm delivery. The action may have been sent. Observe before retrying.")
        }
        guard error == .success else { throw ComputerUseFailure.unavailable("\(detail) AXError \(error.rawValue).") }
    }

    private static func screenPoint(_ request: [String: Any], x: String, y: String, bounds: CGRect) throws -> CGPoint {
        guard let x = request[x] as? CGFloat, let y = request[y] as? CGFloat else {
            throw ComputerUseFailure.invalidArguments("Provide window coordinates.")
        }
        let point = CGPoint(x: bounds.minX + x, y: bounds.minY + y)
        guard point.x.isFinite, point.y.isFinite, bounds.contains(point) else {
            throw ComputerUseFailure.unavailable("Point is outside the target window.")
        }
        return point
    }

    private static func requireUniquePointerTarget(_ window: Window, from start: CGPoint, to end: CGPoint? = nil) throws {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else {
            throw ComputerUseFailure.unavailable("Cannot verify the target window for coordinate input.")
        }
        // A PID-only event cannot select among sibling windows along the drag path.
        // Checking its enclosing rectangle keeps the operation conservative.
        let dragBounds = end.map { point in
            CGRect(x: min(start.x, point.x), y: min(start.y, point.y),
                   width: max(1, abs(point.x - start.x)), height: max(1, abs(point.y - start.y)))
        }
        var confirmed = false
        for row in rows where row[kCGWindowOwnerPID as String] as? pid_t == window.pid {
            guard let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let values = row[kCGWindowBounds as String] as? [String: CGFloat],
                  let bounds = rectangle(values) else { continue }
            if id == window.id {
                confirmed = bounds == window.bounds
            } else if bounds.contains(start) || end.map(bounds.contains) == true || dragBounds.map(bounds.intersects) == true {
                throw ComputerUseFailure.unavailable("Another window of the target app overlaps the requested pointer path.")
            }
        }
        guard confirmed else { throw ComputerUseFailure.unavailable("The target window moved or is off screen. Observe again.") }
    }

    private static func string(_ request: [String: Any], _ key: String, allowEmpty: Bool = false) throws -> String {
        guard let value = request[key] as? String, allowEmpty || !value.isEmpty else {
            throw ComputerUseFailure.invalidArguments("Missing argument \(key).")
        }
        return value
    }

    private static func inputText(_ request: [String: Any], _ key: String, allowEmpty: Bool = false) throws -> String {
        let value = try string(request, key, allowEmpty: allowEmpty)
        guard value.unicodeScalars.count <= textLimit, !value.utf8.contains(0) else {
            throw ComputerUseFailure.invalidArguments("\(key) must contain at most \(textLimit) characters and no NUL characters.")
        }
        return value
    }

    private static func numberValue(_ value: String) throws -> NSNumber {
        if let integer = Int64(value) { return NSNumber(value: integer) }
        let locale = Locale(identifier: "en_US_POSIX")
        let digits = value.prefix { $0 != "e" && $0 != "E" }.filter(\.isNumber)
        let significant = digits.drop(while: { $0 == "0" }).reversed().drop(while: { $0 == "0" })
        guard let number = Double(value), number.isFinite, significant.count <= 17,
              number != 0 || significant.isEmpty,
              let requested = Decimal(string: value, locale: locale),
              Decimal(string: String(number), locale: locale) == requested else {
            throw ComputerUseFailure.invalidArguments("value cannot be represented as a finite number without changing it.")
        }
        return NSNumber(value: number)
    }

    private static func rectangle(_ values: [String: CGFloat]) -> CGRect? {
        guard let x = values["x"] ?? values["X"], let y = values["y"] ?? values["Y"],
              let width = values["width"] ?? values["Width"], let height = values["height"] ?? values["Height"] else { return nil }
        let bounds = CGRect(x: x, y: y, width: width, height: height)
        return CursorRestingAnchor.isUsable(bounds) ? bounds : nil
    }

    private static func jsonFrame(_ frame: CGRect) -> [String: CGFloat] {
        ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height]
    }

    private static func capture(_ bounds: CGRect, window: Window? = nil, display: CGDirectDisplayID? = nil) -> (Data, Int, Int)? {
        let completion = DispatchSemaphore(value: 0)
        let result = CaptureResult()
        let task = Task.detached {
            defer { completion.signal() }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
                  !Task.isCancelled else { return }
            let filter: SCContentFilter
            if let window, let target = content.windows.first(where: {
                $0.windowID == window.id && $0.owningApplication?.processID == window.pid
            }) {
                filter = SCContentFilter(desktopIndependentWindow: target)
            } else if let display, let target = content.displays.first(where: { $0.displayID == display }) {
                filter = SCContentFilter(display: target, excludingWindows: [])
            } else { return }
            let config = SCStreamConfiguration()
            let scale = min(1, 1400 / max(bounds.width, bounds.height))
            config.width = max(1, Int((bounds.width * scale).rounded()))
            config.height = max(1, Int((bounds.height * scale).rounded()))
            config.showsCursor = display != nil
            config.ignoreShadowsSingleWindow = true
            guard let image = try? await SCScreenshotManager.captureImage(
                contentFilter: filter, configuration: config
            ), !Task.isCancelled else { return }
            guard let output = CFDataCreateMutable(nil, 0),
                  let writer = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(writer, image, nil)
            guard CGImageDestinationFinalize(writer) else { return }
            result.store((output as Data, image.width, image.height))
        }
        guard completion.wait(timeout: .now() + 5) == .success else {
            task.cancel()
            return nil
        }
        return result.read()
    }

    private static func drawCursor(at point: CGPoint, in window: Window, root: AXUIElement?, click: (MouseButtonKind, Int)?) {
        VisualCursorSupport.performOnMain { generation in
            guard currentVisualCursorScreenMappings().contains(where: { $0.screenStateFrame.contains(point) }) else { return }
            CursorWindowFrameTracker.register(windowID: window.id, element: root)
            let target = CursorTargetWindow(windowID: window.id, layer: window.layer)
            let anchor = CursorRestingAnchor(windowID: window.id, layer: window.layer,
                                             windowLocalPoint: CGPoint(x: point.x - window.bounds.minX, y: point.y - window.bounds.minY),
                                             windowBounds: window.bounds)
            let location = visualCursorAppKitPoint(fromScreenStatePoint: point)
            await SoftwareCursorOverlay.moveCursor(to: location, in: target, anchor: anchor, generation: generation)
            guard VisualCursorSupport.canAnimate(generation) else { return }
            if let (button, count) = click {
                await SoftwareCursorOverlay.pulseClick(at: location, clickCount: count, mouseButton: button, in: target, anchor: anchor, generation: generation)
            } else {
                SoftwareCursorOverlay.settle(at: location, in: target, anchor: anchor)
            }
        }
    }

    private final class CaptureResult: @unchecked Sendable {
        private let lock = NSLock()
        private var value: (Data, Int, Int)?

        func store(_ value: (Data, Int, Int)) {
            lock.lock()
            defer { lock.unlock() }
            self.value = value
        }

        func read() -> (Data, Int, Int)? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }
}
