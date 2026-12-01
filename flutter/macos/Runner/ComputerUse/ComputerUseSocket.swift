import AppKit
import Darwin
import Foundation

@available(macOS 14, *)
enum ComputerUseSocket {
    private static let listenerQueue = DispatchQueue(label: "com.rustdesk.computer-use.listener", qos: .userInitiated)
    private static let sessionQueue = DispatchQueue(label: "com.rustdesk.computer-use.session", qos: .userInitiated)
    private static let service = ServiceState()
    private static let requestLimit = 256 * 1024
    private enum SessionOrigin: Sendable { case local, remote }
    @MainActor private static var listenerRunning = false
    @MainActor private static weak var approvalWindow: NSWindow?

    static func requireActiveSession() throws {
        guard service.canDispatch else { throw ComputerUseFailure.unavailable("The Computer Use session was closed.") }
    }

    @MainActor
    static func showControls(in window: NSWindow) {
        guard window.attachedSheet == nil else { return }
        let enabled = service.isEnabled
        let alert = NSAlert()
        alert.messageText = "Local Computer Use"
        if listenerRunning && !enabled {
            alert.informativeText = "The local service is starting or stopping."
            alert.addButton(withTitle: "Close")
        } else {
            alert.informativeText = enabled
                ? "Disable local Computer Use and revoke the current session."
                : "Allow local MCP clients to request a Computer Use session through RustDesk."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: enabled ? "Disable" : "Enable")
        }
        alert.beginSheetModal(for: window) { response in
            guard response == .alertSecondButtonReturn else { return }
            if enabled { disable() }
            else { enable(in: window) }
        }
    }

    @MainActor private static func enable(in window: NSWindow) {
        guard !listenerRunning else { return }
        approvalWindow = window
        listenerRunning = true
        listenerQueue.async { [weak window] in
            defer {
                Self.service.disable()
                DispatchQueue.main.async {
                    Self.approvalWindow = nil
                    Self.listenerRunning = false
                }
            }
            do { try Self.listen() }
            catch {
                let message = error.localizedDescription
                NSLog("[RustDesk] Computer Use listener: %@", message)
                DispatchQueue.main.async { [weak window] in
                    guard let window, window.isVisible else { return }
                    let alert = NSAlert()
                    alert.messageText = "Local Computer Use is unavailable"
                    alert.informativeText = message
                    alert.addButton(withTitle: "Close")
                    alert.beginSheetModal(for: window)
                }
            }
        }
    }

    @MainActor private static func disable() {
        service.disable()
        resetOpenComputerUseVisualCursor()
    }

    private static func listen() throws {
        let uid = geteuid()
        var base = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &base, base.count)
        guard length > 1, length <= base.count else {
            throw ComputerUseFailure.message("The macOS user temporary directory is unavailable.")
        }
        let directory = (String(cString: base) as NSString).appendingPathComponent("rustdesk-computer-use")
        let path = directory + "/tool.sock"
        if mkdir(directory, 0o700) == -1 && errno != EEXIST { throw systemError("mkdir") }
        var info = stat()
        guard lstat(directory, &info) == 0, info.st_uid == uid, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              info.st_mode & 0o077 == 0 else {
            throw ComputerUseFailure.message("Untrusted Computer Use directory.")
        }
        let lock = open(directory + "/server.lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw systemError("lock open") }
        defer { close(lock) }
        if flock(lock, LOCK_EX | LOCK_NB) == -1 {
            if errno == EWOULDBLOCK {
                throw ComputerUseFailure.message("Another RustDesk instance is already running Local Computer Use.")
            }
            throw systemError("lock")
        }

        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw systemError("socket") }
        defer { close(listener) }
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let name = Array(path.utf8CString)
        guard name.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw ComputerUseFailure.message("Computer Use socket path is too long.")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { bytes in
            for (index, byte) in name.enumerated() { bytes[index] = UInt8(bitPattern: byte) }
        }
        if unlink(path) == -1 && errno != ENOENT { throw systemError("unlink") }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { throw systemError("bind") }
        defer { unlink(path) }
        guard chmod(path, 0o600) == 0 else { throw systemError("socket permissions") }
        guard Darwin.listen(listener, 4) == 0 else { throw systemError("listen") }
        service.enable()

        var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        while service.isEnabled {
            let result = poll(&ready, 1, 250)
            if result < 0 && errno == EINTR { continue }
            if result < 0 { throw systemError("poll") }
            if result == 0 { continue }
            if ready.revents & Int16(POLLIN) == 0 { throw ComputerUseFailure.message("Computer Use listener stopped.") }
            let client = accept(listener, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                throw systemError("accept")
            }
            guard configure(client, uid: uid) else {
                close(client)
                continue
            }
            guard service.reserve(client) else {
                _ = writeResponse(["ok": false, "error": "session_busy: End the active Computer Use session before connecting."], to: client)
                close(client)
                continue
            }
            requestSession(client)
        }
    }

    private static func configure(_ client: Int32, uid: uid_t) -> Bool {
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard getpeereid(client, &peerUID, &peerGID) == 0, peerUID == uid else { return false }
        _ = fcntl(client, F_SETFD, FD_CLOEXEC)
        var noSignal: Int32 = 1
        var sendTimeout = timeval(tv_sec: 10, tv_usec: 0)
        return setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0 &&
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size)) == 0
    }

    private static func requestSession(_ client: Int32) {
        var peerPID: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &peerPID, &size) == 0, peerPID > 0 else {
            service.release(client)
            return
        }
        let processID = peerPID
        sessionQueue.async {
            guard let origin = readSessionOrigin(client) else {
                service.release(client)
                return
            }
            DispatchQueue.main.async {
                approve(client, processID: processID, origin: origin) { approved in
                    sessionQueue.async {
                        defer { service.release(client) }
                        if approved {
                            serve(client)
                        } else {
                            _ = writeResponse(["ok": false, "error": "session_denied: The session was declined or could not be approved. Keep the main RustDesk window open to approve a new session."], to: client)
                        }
                    }
                }
            }
        }
    }

    private static func readSessionOrigin(_ client: Int32) -> SessionOrigin? {
        var ready = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
        guard poll(&ready, 1, 5_000) == 1, ready.revents & Int16(POLLIN) != 0 else { return nil }
        var marker: UInt8 = 0
        guard recv(client, &marker, 1, 0) == 1 else { return nil }
        switch marker {
        case 76: return .local // L
        case 82: return .remote // R
        default: return nil
        }
    }

    @MainActor private static func approve(_ client: Int32, processID: pid_t, origin: SessionOrigin, completion: @escaping (Bool) -> Void) {
        guard service.owns(client), service.canDispatch, let window = approvalWindow,
              window.isVisible, !window.isMiniaturized, window.attachedSheet == nil else {
            completion(false)
            return
        }
        let alert = NSAlert()
        switch origin {
        case .local:
            alert.messageText = "Allow this local Computer Use session?"
            alert.informativeText = "The local process with PID \(processID) requests permission to observe and control apps using RustDesk. Allow only if you started this session."
        case .remote:
            alert.messageText = "Allow this remote Computer Use session?"
            alert.informativeText = "A remote caller authorized by your configured server requests permission to view app windows and screenshots and interact with apps on this Mac. Approval is for this caller's current session and ends after two minutes of inactivity. Allow only if you expect this remote session."
        }
        alert.addButton(withTitle: "Deny")
        alert.addButton(withTitle: "Allow Session")
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        let timeout = Timer(timeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated {
                if window.attachedSheet === alert.window,
                   !window.isVisible || window.isMiniaturized || !service.canDispatch || ProcessInfo.processInfo.systemUptime >= deadline {
                    window.endSheet(alert.window, returnCode: .abort)
                }
            }
        }
        RunLoop.main.add(timeout, forMode: .common)
        alert.beginSheetModal(for: window) { response in
            timeout.invalidate()
            completion(response == .alertSecondButtonReturn && service.canDispatch &&
                       ProcessInfo.processInfo.systemUptime < deadline)
        }
    }

    private static func serve(_ client: Int32) {
        guard service.owns(client), writeResponse(["ok": true], to: client) else { return }
        // Keep the approved session live across idle periods. Closing the caller ends its approval.
        defer { resetOpenComputerUseVisualCursor() }

        var observation: MacComputerUse.Observation?
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { recv(client, $0.baseAddress, $0.count, 0) }
            if bytesRead < 0 && errno == EINTR { continue }
            guard bytesRead > 0 else { return }
            pending.append(contentsOf: buffer.prefix(bytesRead))
            while let end = pending.firstIndex(of: 10) {
                guard service.owns(client), end - pending.startIndex <= requestLimit else { return }
                let message = pending.prefix(upTo: end)
                let wroteResponse = autoreleasepool { respond(client, message: message, observation: &observation) }
                guard wroteResponse else { return }
                pending.removeSubrange(...end)
            }
            if pending.count > requestLimit { return }
        }
    }

    private static func respond(_ client: Int32, message: Data, observation: inout MacComputerUse.Observation?) -> Bool {
        let response: [String: Any]
        do {
            guard let request = try JSONSerialization.jsonObject(with: message) as? [String: Any] else {
                throw ComputerUseFailure.invalidArguments("Expected an object.")
            }
            response = try MacComputerUse.perform(request, observation: &observation)
        } catch {
            resetOpenComputerUseVisualCursor()
            response = ["ok": false, "error": error.localizedDescription]
        }
        return writeResponse(response, to: client)
    }

    private static func writeResponse(_ response: [String: Any], to client: Int32) -> Bool {
        guard var bytes = try? JSONSerialization.data(withJSONObject: response) else { return false }
        bytes.append(10)
        return bytes.withUnsafeBytes { data in
            guard let start = data.baseAddress else { return false }
            var position = 0
            while position < data.count {
                let written = send(client, start.advanced(by: position), data.count - position, 0)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { return false }
                position += written
            }
            return true
        }
    }

    private static func systemError(_ operation: String) -> ComputerUseFailure {
        .message("\(operation): \(String(cString: strerror(errno)))")
    }

    private final class ServiceState: @unchecked Sendable {
        private let lock = NSLock()
        private var enabled = false
        private var client: Int32?
        private var revoked = false

        var isEnabled: Bool { lock.withLock { enabled } }
        var canDispatch: Bool {
            lock.withLock {
                guard let client, !revoked else { return false }
                var ready = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
                let events = poll(&ready, 1, 0)
                if events == 0 { return true }
                guard events > 0, ready.revents & Int16(POLLERR | POLLHUP | POLLNVAL) == 0 else { return false }
                var next: UInt8 = 0
                // A readable socket may be at EOF. Peek without consuming a queued request.
                return recv(client, &next, 1, MSG_PEEK | MSG_DONTWAIT) > 0
            }
        }

        func enable() { lock.withLock { enabled = true } }

        func disable() {
            lock.withLock {
                enabled = false
                if let client {
                    revoked = true
                    shutdown(client, SHUT_RDWR)
                }
            }
        }

        func reserve(_ fd: Int32) -> Bool {
            lock.withLock {
                guard enabled, client == nil else { return false }
                client = fd
                revoked = false
                return true
            }
        }

        func owns(_ fd: Int32) -> Bool { lock.withLock { client == fd && !revoked } }

        func release(_ fd: Int32) {
            lock.withLock {
                close(fd)
                if client == fd { client = nil }
            }
        }
    }
}
