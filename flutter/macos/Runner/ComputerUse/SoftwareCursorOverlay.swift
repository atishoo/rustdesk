// Adapted from Open Computer Use (d6958b09). See OpenComputerUse-LICENSE.txt.
import AppKit
import CoreGraphics
import Foundation
import QuartzCore

@available(macOS 14, *)
public enum VisualCursorSupport {
    private final class QueueState: @unchecked Sendable {
        let lock = NSLock()
        var generation: UInt64 = 0
    }
    private static let queueState = QueueState()
    @MainActor private static var pending: Task<Void, Never>?

    static var generation: UInt64 {
        queueState.lock.lock(); defer { queueState.lock.unlock() }
        return queueState.generation
    }

    static func isCurrent(_ generation: UInt64) -> Bool { self.generation == generation }

    static func canAnimate(_ generation: UInt64) -> Bool {
        isCurrent(generation) && !Task.isCancelled
    }

    /// Invalidate queued work immediately, including the currently playing
    /// animation. Enqueue cleanup before any work from the next generation.
    static func resetOnMain() {
        queueState.lock.lock()
        queueState.generation &+= 1
        if Thread.isMainThread {
            queueState.lock.unlock()
            MainActor.assumeIsolated { reset() }
        } else {
            let generation = queueState.generation
            DispatchQueue.main.async {
                guard isCurrent(generation) else { return }
                reset()
            }
            queueState.lock.unlock()
        }
    }

    @MainActor private static func reset() {
        pending?.cancel()
        pending = nil
        SoftwareCursorOverlay.reset()
    }

    public static var isEnabled: Bool {
        visualCursorEnabled(environment: ProcessInfo.processInfo.environment)
    }

    /// Keep the latest cursor update and let the previous task unwind before it starts.
    static func performOnMain(_ body: @escaping @MainActor (UInt64) async -> Void) {
        queueState.lock.lock()
        let generation = queueState.generation
        DispatchQueue.main.async {
            guard isCurrent(generation) else { return }
            let previous = pending
            previous?.cancel()
            pending = Task { @MainActor in
                if let previous { await previous.value }
                guard canAnimate(generation) else { return }
                await body(generation)
            }
        }
        queueState.lock.unlock()
    }
}

func visualCursorEnabled(environment: [String: String]) -> Bool {
    guard let rawValue = environment["OPEN_COMPUTER_USE_VISUAL_CURSOR"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
        return true
    }

    return !["0", "false", "no", "off"].contains(rawValue)
}

func visualCursorBurstFloor(environment: [String: String]) -> Double {
    guard let raw = environment["OPEN_COMPUTER_USE_CURSOR_BURST_FLOOR"],
          let value = Double(raw), value.isFinite, value > 0 else { return 0.15 }
    return min(value, 1)
}

func defaultVisualCursorInitialTipPosition(
    windowOrigin: CGPoint = .zero,
    tipAnchor: CGPoint = SoftwareCursorGlyphMetrics.tipAnchor
) -> CGPoint {
    return CGPoint(
        x: windowOrigin.x + tipAnchor.x,
        y: windowOrigin.y + tipAnchor.y
    )
}

func visualCursorRenderBaseHeading(
    artworkNeutralHeading: CGFloat = SoftwareCursorGlyphMetrics.targetNeutralHeading
) -> CGFloat {
    artworkNeutralHeading
}

func visualCursorAppKitForwardHeading(
    renderRotation: CGFloat,
    artworkNeutralHeading: CGFloat = SoftwareCursorGlyphMetrics.targetNeutralHeading
) -> CGFloat {
    -artworkNeutralHeading - renderRotation
}

func visualCursorRuntimeRenderYAxisMultiplier() -> CGFloat {
    // Window placement uses AppKit global coordinates, but glyph render state is
    // still interpreted as CursorMotion's y-down screen state before drawing.
    -1
}

func visualCursorScreenStateVelocity(
    fromRuntimeVelocity velocity: CGVector,
    yAxisMultiplier: CGFloat
) -> CGVector {
    CGVector(dx: velocity.dx, dy: velocity.dy * yAxisMultiplier)
}

/// Tempo multiplier for the next cursor action: 1 when the cursor has been idle
/// for `relaxedGap`, shrinking toward `floor` as actions arrive back to back, the
/// way a hand speeds up through a burst of clicks. `gap` is the idle time since
/// the previous action finished.
func adaptiveCursorTempo(previous: Double, gap: TimeInterval, relaxedGap: TimeInterval = 2, floor: Double) -> Double {
    let calm = min(max(gap / relaxedGap, 0), 1)
    let recovered = previous + (1 - previous) * calm
    return max(min(floor, 1), recovered * (0.6 + 0.4 * calm))
}

func visualCursorPostInteractionIdleTimeout() -> TimeInterval {
    30
}

func visualCursorIdleRotationAmplitude() -> CGFloat {
    0.09
}

struct VisualCursorIdlePose {
    let tipPosition: CGPoint
    let angleOffset: CGFloat
}

func visualCursorIdlePose(restingTipPosition: CGPoint, phase: CGFloat) -> VisualCursorIdlePose {
    VisualCursorIdlePose(
        tipPosition: restingTipPosition,
        angleOffset: sin(phase * 0.8) * visualCursorIdleRotationAmplitude()
    )
}

@available(macOS 14, *)
public func resetOpenComputerUseVisualCursor() {
    VisualCursorSupport.resetOnMain()
}

struct CursorTargetWindow: Equatable, Sendable {
    let windowID: CGWindowID
    let layer: Int
}

struct CursorWindowGeometry {
    let windowSize: CGSize
    let tipAnchor: CGPoint

    func origin(forTipPosition tipPosition: CGPoint) -> CGPoint {
        CGPoint(
            x: tipPosition.x - tipAnchor.x,
            y: tipPosition.y - tipAnchor.y
        )
    }

    func tipPosition(forOrigin origin: CGPoint) -> CGPoint {
        CGPoint(
            x: origin.x + tipAnchor.x,
            y: origin.y + tipAnchor.y
        )
    }
}

private struct CursorArtwork {
    let geometry: CursorWindowGeometry
    static let active = CursorArtwork(
        geometry: CursorWindowGeometry(
            windowSize: SoftwareCursorGlyphMetrics.windowSize,
            tipAnchor: SoftwareCursorGlyphMetrics.tipAnchor
        ),
    )
}

@MainActor
@available(macOS 14, *)
enum SoftwareCursorOverlay {
    private static let artwork = CursorArtwork.active
    private static let renderBaseHeading = visualCursorRenderBaseHeading()
    private static let renderYAxisMultiplier = visualCursorRuntimeRenderYAxisMultiplier()
    private static var panel: CursorPanel?
    private static var cursorView: SoftwareCursorView?
    private static var restingTipPosition: CGPoint?
    private static var displayedTipPosition: CGPoint?
    private static var activeTargetWindow: CursorTargetWindow?
    /// Window frame the current target point was derived from; lets a move
    /// under the cursor be detected and re-derived instead of ignored.
    private static var restingAnchor: CursorRestingAnchor?
    private static var lastAnchorFrame: CGRect?
    private static var visualDynamicsState: CursorVisualDynamicsState?
    private static var idleTimer: Timer?
    private static var hideTimer: Timer?
    private static var idlePhase: CGFloat = 0
    private static var idleTicks = 0
    private static var tempo: Double = 1
    private static var lastInteractionEnd: CFTimeInterval?

    static func moveCursor(
        to targetPoint: CGPoint,
        in targetWindow: CursorTargetWindow?,
        anchor: CursorRestingAnchor?,
        generation: UInt64
    ) async {
        guard VisualCursorSupport.canAnimate(generation), VisualCursorSupport.isEnabled, canPresentOverlay else {
            return
        }

        prepareWindowIfNeeded()
        stopIdleAnimation()
        cancelPendingHide()
        guard configureOrdering(relativeTo: targetWindow) else { return }

        adoptAnchor(anchor)
        lastAnchorFrame = anchor.flatMap { CursorWindowFrameTracker.liveFrame(for: $0.windowID) } ?? anchor?.windowBounds
        let resolvedTarget = liveTargetPoint(targetPoint, anchor: anchor)
        let isFreshStart = displayedTipPosition == nil
        let startPoint = displayedTipPosition ?? defaultInitialTipPosition()
        let now = CACurrentMediaTime()
        tempo = adaptiveCursorTempo(
            previous: tempo,
            gap: lastInteractionEnd.map { now - $0 } ?? .infinity,
            floor: burstTempoFloor
        )
        defer { if VisualCursorSupport.isCurrent(generation) { lastInteractionEnd = CACurrentMediaTime() } }

        panel?.alphaValue = 1
        if isFreshStart {
            visualDynamicsState = CursorVisualDynamicsAnimator.state(at: startPoint, time: CGFloat(dynamicsTime(at: now)))
            placeCursor(using: initialRenderState(at: startPoint), clickProgress: 0)
        } else {
            seedVisualDynamicsIfNeeded(at: startPoint, time: now)
            placeCursor(
                using: advanceVisualDynamics(
                    toward: startPoint,
                    at: now
                ),
                clickProgress: 0
            )
        }

        if distanceBetween(startPoint, resolvedTarget) > 2 {
            await animateMove(from: startPoint, to: resolvedTarget, relativeTo: targetWindow, generation: generation)
        }
    }

    static func pulseClick(
        at targetPoint: CGPoint,
        clickCount: Int,
        mouseButton: MouseButtonKind,
        in targetWindow: CursorTargetWindow?,
        anchor: CursorRestingAnchor?,
        generation: UInt64
    ) async {
        guard VisualCursorSupport.canAnimate(generation), VisualCursorSupport.isEnabled, canPresentOverlay else {
            return
        }

        guard configureOrdering(relativeTo: targetWindow) else { return }
        stopIdleAnimation()
        adoptAnchor(anchor)
        _ = reanchorIfWindowMoved()
        let resolvedTarget = liveTargetPoint(targetPoint, anchor: anchor)
        let now = CACurrentMediaTime()
        seedVisualDynamicsIfNeeded(at: resolvedTarget, time: now)
        restingTipPosition = resolvedTarget
        await animateClickPulse(at: resolvedTarget, clickCount: max(clickCount, 1), mouseButton: mouseButton, generation: generation)
        guard VisualCursorSupport.canAnimate(generation) else { return }
        lastInteractionEnd = CACurrentMediaTime()
        startIdleAnimation()
        scheduleHide(after: visualCursorPostInteractionIdleTimeout())
    }

    static func settle(
        at targetPoint: CGPoint,
        in targetWindow: CursorTargetWindow?,
        anchor: CursorRestingAnchor? = nil
    ) {
        guard VisualCursorSupport.isEnabled, canPresentOverlay else {
            return
        }

        guard configureOrdering(relativeTo: targetWindow) else { return }
        adoptAnchor(anchor)
        _ = reanchorIfWindowMoved()
        let resolvedTarget = liveTargetPoint(targetPoint, anchor: anchor)
        restingTipPosition = resolvedTarget
        placeCursor(
            using: advanceVisualDynamics(
                toward: resolvedTarget,
                at: CACurrentMediaTime()
            ),
            clickProgress: 0
        )
        startIdleAnimation()
        scheduleHide(after: visualCursorPostInteractionIdleTimeout())
    }

    static func reset() {
        stopIdleAnimation()
        cancelPendingHide()
        displayedTipPosition = nil
        restingTipPosition = nil
        activeTargetWindow = nil
        restingAnchor = nil
        lastAnchorFrame = nil
        CursorWindowFrameTracker.forgetAll()
        visualDynamicsState = nil
        tempo = 1
        lastInteractionEnd = nil
        dynamicsClock = 0
        dynamicsClockWall = nil
        dynamicsRate = 1
        panel?.orderOut(nil)
    }

    /// Re-derive a target point that was computed from a snapshot taken before
    /// the window moved. Element frames are window-relative, so the anchored
    /// point follows the window instead of staying on the display it just left.
    private static func liveTargetPoint(_ targetPoint: CGPoint, anchor: CursorRestingAnchor?) -> CGPoint {
        guard let anchor,
              let liveFrame = CursorWindowFrameTracker.liveFrame(for: anchor.windowID),
              let screenStatePoint = anchor.screenStatePoint(liveFrame: liveFrame)
        else {
            return targetPoint
        }

        return screenStatePointToAppKitGlobalPoint(
            fromScreenStatePoint: screenStatePoint,
            screenMappings: currentVisualCursorScreenMappings()
        )
    }

    private static func adoptAnchor(_ anchor: CursorRestingAnchor?) {
        if restingAnchor != anchor {
            restingAnchor = anchor
            lastAnchorFrame = anchor?.windowBounds
        }
        if anchor == nil { CursorWindowFrameTracker.forgetAll() }
    }

    /// Relocate the visible tip, not just its spring target. Otherwise an old
    /// travel velocity can leave it on the previous display after reanchoring.
    @discardableResult
    private static func reanchorIfWindowMoved() -> Bool {
        guard let anchor = restingAnchor,
              let liveFrame = CursorWindowFrameTracker.liveFrame(for: anchor.windowID),
              liveFrame != lastAnchorFrame,
              let screenStatePoint = anchor.screenStatePoint(liveFrame: liveFrame)
        else {
            return false
        }

        let resolvedTarget = screenStatePointToAppKitGlobalPoint(
            fromScreenStatePoint: screenStatePoint,
            screenMappings: currentVisualCursorScreenMappings()
        )
        lastAnchorFrame = liveFrame
        restingTipPosition = resolvedTarget
        visualDynamicsState = CursorVisualDynamicsAnimator.state(at: resolvedTarget, time: CGFloat(dynamicsTime(at: CACurrentMediaTime())))
        placeCursor(
            using: initialRenderState(at: resolvedTarget),
            clickProgress: 0
        )
        return true
    }

    /// Only a process that made an NSApplication (MCP server, app agent) draws
    /// the cursor. A one-shot `call` makes none: its cursor would vanish when it
    /// exits, and played inline on the main thread it held the click until the
    /// glide ended.
    private static var canPresentOverlay: Bool {
        NSApp != nil && !NSScreen.screens.isEmpty
    }

    private static func prepareWindowIfNeeded() {
        guard panel == nil else {
            return
        }

        let panel = CursorPanel(
            contentRect: CGRect(origin: .zero, size: artwork.geometry.windowSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .normal
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.animationBehavior = .none

        let view = SoftwareCursorView(frame: CGRect(origin: .zero, size: artwork.geometry.windowSize))
        panel.contentView = view

        self.panel = panel
        self.cursorView = view
    }

    private static func configureOrdering(relativeTo targetWindow: CursorTargetWindow?, forceReorder: Bool = false) -> Bool {
        guard let panel else { return false }
        guard let targetWindow, isWindowPresent(targetWindow.windowID) else {
            reset()
            return false
        }

        let desiredLevel = NSWindow.Level(rawValue: targetWindow.layer)
        if panel.level != desiredLevel {
            panel.level = desiredLevel
        }

        if shouldReorderCursorPanel(
            activeTargetWindow: activeTargetWindow,
            effectiveTargetWindow: targetWindow,
            panelIsVisible: panel.isVisible,
            forceReorder: forceReorder
        ) {
            panel.order(.above, relativeTo: Int(targetWindow.windowID))
            activeTargetWindow = targetWindow
        }
        return true
    }

    /// Lowest tempo a burst of back-to-back actions can reach (see
    /// `adaptiveCursorTempo`). Default 0.15; OPEN_COMPUTER_USE_CURSOR_BURST_FLOOR
    /// overrides it, 1 turns the speed-up off.
    static let burstTempoFloor = visualCursorBurstFloor(environment: ProcessInfo.processInfo.environment)

    // The drawn tip follows the path through the visual-dynamics springs. Those
    // run on this clock, not wall time: while a move or pulse plays it advances
    // 1 / tempo times faster, so a sped-up animation is the full-length one
    // played faster and still lands on the target. On wall time the springs
    // trail a sped-up glide, so the click pulse starts short of the target.
    private static var dynamicsClock: CFTimeInterval = 0
    private static var dynamicsClockWall: CFTimeInterval?
    private static var dynamicsRate: Double = 1

    private static func dynamicsTime(at wall: CFTimeInterval) -> CFTimeInterval {
        if let last = dynamicsClockWall {
            dynamicsClock += max(0, wall - last) * dynamicsRate
        }
        dynamicsClockWall = wall
        return dynamicsClock
    }

    private static func paceDynamics(_ paced: Bool) {
        _ = dynamicsTime(at: CACurrentMediaTime())
        dynamicsRate = paced ? 1 / max(tempo, 0.001) : 1
    }

    private static func animateMove(from start: CGPoint, to end: CGPoint, relativeTo targetWindow: CursorTargetWindow?, generation: UInt64) async {
        let candidate = bestMotionCandidate(from: start, to: end, relativeTo: targetWindow)
        let path = candidate.path
        // Use the recovered official progress spring timing instead of the older
        // distance-compressed local duration, otherwise medium and long moves feel
        // noticeably faster than the bundled app.
        let duration = OfficialCursorMotionModel.calibratedTravelDuration(
            distance: distanceBetween(start, end),
            measurement: candidate.measurement
        ) * tempo
        let springTargetDuration = OfficialCursorMotionModel.closeEnoughTime
        paceDynamics(true)
        defer { if VisualCursorSupport.isCurrent(generation) { paceDynamics(false) } }
        let startTime = CACurrentMediaTime()
        var progress: CGFloat = 0
        var springState = CursorMotionSpringState()

        while true {
            guard VisualCursorSupport.canAnimate(generation) else { return }
            guard refreshActiveOrdering() else { return }

            if reanchorIfWindowMoved() {
                return
            }

            let elapsed = CGFloat(CACurrentMediaTime() - startTime)
            let normalizedElapsed = (elapsed / max(duration, 0.001)).clamped(to: 0...1)
            let springTime = normalizedElapsed * springTargetDuration
            (progress, springState) = CursorMotionProgressAnimator.advance(
                current: progress,
                state: springState,
                to: springTime
            )

            let sample = path.sample(at: progress)
            placeCursor(
                using: advanceVisualDynamics(
                    toward: sample.point,
                    at: CACurrentMediaTime()
                ),
                clickProgress: 0
            )

            if normalizedElapsed >= 1 || CursorMotionProgressAnimator.isCloseEnough(progress: progress) {
                break
            }

            try? await Task.sleep(nanoseconds: 8_333_333)
        }

        guard VisualCursorSupport.canAnimate(generation) else { return }
        placeCursor(
            using: advanceVisualDynamics(
                toward: end,
                at: CACurrentMediaTime()
            ),
            clickProgress: 0
        )
    }

    private static func bestMotionCandidate(from start: CGPoint, to end: CGPoint, relativeTo targetWindow: CursorTargetWindow?) -> CursorMotionCandidate {
        let bounds = motionBounds(from: start, to: end)
        let candidates = HeadingDrivenCursorMotionModel.makeCandidates(
            start: start,
            end: end,
            bounds: bounds,
            startForward: currentForwardVector(),
            endForward: restingForwardVector()
        )
        let defaultCandidate = HeadingDrivenCursorMotionModel.chooseBestCandidate(from: candidates)
            ?? CursorMotionCandidate(
                identifier: "legacy-fallback",
                kind: .base,
                side: 0,
                tableAScale: nil,
                tableBScale: nil,
                path: CursorMotionPath(start: start, end: end),
                measurement: CursorMotionPath(start: start, end: end).measure(bounds: bounds),
                score: 0
            )

        guard let targetWindow else {
            return defaultCandidate
        }

        let excludingWindowNumber = max(panel?.windowNumber ?? 0, 0)
        let evaluations = candidates.map { candidate in
            (
                candidate: candidate,
                hitCount: windowConstraintHitCount(
                    for: candidate.path,
                    relativeTo: targetWindow,
                    excludingWindowNumber: excludingWindowNumber
                )
            )
        }

        let totalSampleCount = candidates.first?.path.sampledConstraintPoints().count ?? 0
        let bestHitCount = evaluations.map(\.hitCount).max() ?? 0

        if bestHitCount == totalSampleCount, bestHitCount > 0 {
            return evaluations
                .filter { $0.hitCount == bestHitCount }
                .map(\.candidate)
                .sorted(by: candidatePreference)
                .first ?? defaultCandidate
        }

        if bestHitCount > 0 {
            return evaluations
                .filter { $0.hitCount == bestHitCount }
                .map(\.candidate)
                .sorted(by: candidatePreference)
                .first ?? defaultCandidate
        }

        return defaultCandidate
    }

    private static func currentForwardVector() -> CGVector {
        let renderRotation = cursorView?.rotation ?? 0
        return forwardVector(renderRotation: renderRotation)
    }

    private static func restingForwardVector() -> CGVector {
        forwardVector(renderRotation: 0)
    }

    private static func forwardVector(renderRotation: CGFloat) -> CGVector {
        let angle = visualCursorAppKitForwardHeading(renderRotation: renderRotation)
        return CGVector(dx: cos(angle), dy: sin(angle))
    }

    private static func windowConstraintHitCount(
        for path: CursorMotionPath,
        relativeTo targetWindow: CursorTargetWindow,
        excludingWindowNumber: Int
    ) -> Int {
        path.sampledConstraintPoints().reduce(into: 0) { result, point in
            if windowID(at: point, excludingWindowNumber: excludingWindowNumber) == targetWindow.windowID {
                result += 1
            }
        }
    }

    private static func motionBounds(from start: CGPoint, to end: CGPoint) -> CGRect? {
        let startScreen = screen(containing: start) ?? NSScreen.main ?? NSScreen.screens.first
        let endScreen = screen(containing: end) ?? startScreen

        switch (startScreen, endScreen) {
        case let (startScreen?, endScreen?) where startScreen === endScreen:
            return startScreen.visibleFrame
        case let (startScreen?, endScreen?):
            return startScreen.visibleFrame.union(endScreen.visibleFrame)
        case let (screen?, nil), let (nil, screen?):
            return screen.visibleFrame
        default:
            return nil
        }
    }

    private static func candidatePreference(_ lhs: CursorMotionCandidate, _ rhs: CursorMotionCandidate) -> Bool {
        if lhs.measurement.staysInBounds != rhs.measurement.staysInBounds {
            return lhs.measurement.staysInBounds && !rhs.measurement.staysInBounds
        }
        if lhs.score != rhs.score {
            return lhs.score < rhs.score
        }
        return lhs.identifier < rhs.identifier
    }

    private static func windowID(at point: CGPoint, excludingWindowNumber: Int) -> CGWindowID? {
        let windowNumber = NSWindow.windowNumber(
            at: NSPoint(x: point.x, y: point.y),
            belowWindowWithWindowNumber: excludingWindowNumber
        )

        guard windowNumber > 0 else {
            return nil
        }

        return CGWindowID(windowNumber)
    }

    private static func isWindowPresent(_ windowID: CGWindowID) -> Bool {
        guard windowID != 0,
              let windowInfo = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]]
        else {
            return false
        }

        return !windowInfo.isEmpty
    }

    private static func refreshActiveOrdering() -> Bool {
        configureOrdering(relativeTo: activeTargetWindow, forceReorder: true)
    }

    private static func animateClickPulse(at point: CGPoint, clickCount: Int, mouseButton: MouseButtonKind, generation: UInt64) async {
        let pulseBias: CGFloat = mouseButton == .right ? 0.82 : 1
        paceDynamics(true)
        defer { if VisualCursorSupport.isCurrent(generation) { paceDynamics(false) } }

        for pulse in 0..<clickCount {
            let duration = 0.16 * tempo
            let startTime = CACurrentMediaTime()

            while true {
                guard VisualCursorSupport.canAnimate(generation) else { return }
                _ = reanchorIfWindowMoved()
                let elapsed = CACurrentMediaTime() - startTime
                let rawProgress = min(max(elapsed / duration, 0), 1)
                let clickProgress = sin(rawProgress * .pi) * pulseBias

                placeCursor(
                    using: advanceVisualDynamics(
                        toward: restingTipPosition ?? point,
                        at: CACurrentMediaTime()
                    ),
                    clickProgress: clickProgress
                )

                if rawProgress >= 1 {
                    break
                }

                try? await Task.sleep(nanoseconds: 8_333_333)
            }

            if pulse < clickCount - 1 {
                try? await Task.sleep(nanoseconds: UInt64(50_000_000 * tempo))
            }
        }

        guard VisualCursorSupport.canAnimate(generation) else { return }
        placeCursor(
            using: advanceVisualDynamics(
                toward: restingTipPosition ?? point,
                at: CACurrentMediaTime()
            ),
            clickProgress: 0
        )
    }

    private static func startIdleAnimation() {
        stopIdleAnimation()
        guard canPresentOverlay, let restingTipPosition else {
            return
        }

        idlePhase = 0
        idleTicks = 0
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard panel != nil, cursorView != nil else {
                    return
                }

                // A refresh is three window-server round trips; every frame they were most of
                // the sway's cost. At 10 Hz the cursor is back above a raised target window
                // within 0.1 s.
                idleTicks += 1
                if idleTicks % 6 == 0 && !refreshActiveOrdering() {
                    return
                }
                _ = reanchorIfWindowMoved()
                guard let currentTipPosition = self.restingTipPosition else { return }

                idlePhase += 0.05
                let idlePose = visualCursorIdlePose(
                    restingTipPosition: currentTipPosition,
                    phase: idlePhase
                )

                placeCursor(
                    using: advanceVisualDynamics(
                        toward: idlePose.tipPosition,
                        idleAngleOffset: idlePose.angleOffset,
                        at: CACurrentMediaTime()
                    ),
                    clickProgress: 0
                )
            }
        }

        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer

        placeCursor(
            using: advanceVisualDynamics(
                toward: restingTipPosition,
                at: CACurrentMediaTime()
            ),
            clickProgress: 0
        )
    }

    private static func stopIdleAnimation() {
        idleTimer?.invalidate()
        idleTimer = nil
    }

    private static func scheduleHide(after delay: TimeInterval) {
        cancelPendingHide()
        let timer = Timer(timeInterval: delay, repeats: false) { _ in
            MainActor.assumeIsolated {
                hideOverlay()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hideTimer = timer
    }

    private static func cancelPendingHide() {
        hideTimer?.invalidate()
        hideTimer = nil
    }

    private static func hideOverlay() {
        guard let panel else {
            return
        }

        stopIdleAnimation()
        cancelPendingHide()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                panel.orderOut(nil)
                panel.alphaValue = 1
                displayedTipPosition = nil
                restingTipPosition = nil
                activeTargetWindow = nil
                restingAnchor = nil
                lastAnchorFrame = nil
                CursorWindowFrameTracker.forgetAll()
                visualDynamicsState = nil
            }
        }
    }

    private static func defaultInitialTipPosition() -> CGPoint {
        defaultVisualCursorInitialTipPosition(
            windowOrigin: .zero,
            tipAnchor: artwork.geometry.tipAnchor
        )
    }

    private static func initialRenderState(at tipPosition: CGPoint) -> CursorVisualRenderState {
        CursorVisualRenderState(
            tipPosition: tipPosition,
            rotation: 0,
            cursorBodyOffset: CGVector(dx: 0, dy: 0),
            fogOffset: CGVector(dx: 0, dy: 0),
            fogOpacity: CursorVisualDynamicsConfiguration.officialInspired.fogOpacityBase,
            fogScale: 1
        )
    }

    private static func seedVisualDynamicsIfNeeded(at tipPosition: CGPoint, time: CFTimeInterval) {
        guard visualDynamicsState == nil else {
            return
        }

        visualDynamicsState = CursorVisualDynamicsAnimator.state(
            at: tipPosition,
            time: CGFloat(dynamicsTime(at: time))
        )
    }

    private static func advanceVisualDynamics(
        toward targetTipPosition: CGPoint,
        idleAngleOffset: CGFloat = 0,
        at time: CFTimeInterval
    ) -> CursorVisualRenderState {
        seedVisualDynamicsIfNeeded(at: targetTipPosition, time: time)
        let time = dynamicsTime(at: time)

        let result = CursorVisualDynamicsAnimator.advance(
            state: visualDynamicsState ?? CursorVisualDynamicsAnimator.state(at: targetTipPosition, time: CGFloat(time)),
            targetTipPosition: targetTipPosition,
            targetTime: CGFloat(time),
            idleAngleOffset: idleAngleOffset,
            baseHeading: renderBaseHeading,
            renderYAxisMultiplier: renderYAxisMultiplier
        )
        visualDynamicsState = result.state
        return result.renderState
    }

    private static func placeCursor(using renderState: CursorVisualRenderState, clickProgress: CGFloat) {
        guard let panel, let cursorView else {
            return
        }

        panel.setFrameOrigin(artwork.geometry.origin(forTipPosition: renderState.tipPosition))
        cursorView.rotation = renderState.rotation
        cursorView.cursorBodyOffset = renderState.cursorBodyOffset
        cursorView.fogOffset = renderState.fogOffset
        cursorView.fogOpacity = renderState.fogOpacity
        cursorView.fogScale = renderState.fogScale
        cursorView.clickProgress = clickProgress
        cursorView.needsDisplay = true
        displayedTipPosition = renderState.tipPosition
    }

    private static func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) }
    }

    private static func distanceBetween(_ lhs: CGPoint, _ rhs: CGPoint) -> CGFloat {
        hypot(rhs.x - lhs.x, rhs.y - lhs.y)
    }
}

func shouldReorderCursorPanel(
    activeTargetWindow: CursorTargetWindow?,
    effectiveTargetWindow: CursorTargetWindow?,
    panelIsVisible: Bool,
    forceReorder: Bool
) -> Bool {
    forceReorder || activeTargetWindow != effectiveTargetWindow || panelIsVisible == false
}

private final class CursorPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class SoftwareCursorView: NSView {
    var rotation: CGFloat = 0
    var cursorBodyOffset: CGVector = CGVector(dx: 0, dy: 0)
    var fogOffset: CGVector = CGVector(dx: 0, dy: 0)
    var fogOpacity: CGFloat = 0.12
    var fogScale: CGFloat = 1
    var clickProgress: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool {
        false
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        NSColor.clear.setFill()
        dirtyRect.fill()

        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }

        SoftwareCursorGlyphRenderer.draw(
            in: bounds,
            context: context,
            state: SoftwareCursorGlyphRenderState(
                rotation: rotation,
                cursorBodyOffset: cursorBodyOffset,
                fogOffset: fogOffset,
                fogOpacity: fogOpacity,
                fogScale: fogScale,
                clickProgress: clickProgress
            )
        )
    }
}
