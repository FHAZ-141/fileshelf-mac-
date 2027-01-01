import AppKit
import Foundation

enum ShelfTriggerReason: Sendable {
    case shake
    case screenEdge
    case shiftKey
}

@MainActor
final class ShakeDetector {
    var shakeEnabled: Bool = true
    var edgeTriggerEnabled: Bool = true
    var shiftTriggerEnabled: Bool = true

    // Tunable parameters (updated live from SettingsStore)
    var minSegmentLength: CGFloat = 15.0
    var shakeWindowSeconds: TimeInterval = 0.35
    var requiredReversals: Int = 3
    var edgeThresholdPt: CGFloat = 6.0
    var edgeDwellSeconds: TimeInterval = 0.15

    var onTrigger: ((ShelfTriggerReason) -> Void)?
    var onTriggeredDragEnded: (() -> Void)?

    private let reversalDotThreshold: CGFloat = -0.45   // > ~117 deg direction reversal
    private let pauseResetSeconds: TimeInterval = 0.30
    private let triggerCooldownSeconds: TimeInterval = 0.8
    private let edgeVerticalMarginRatio: CGFloat = 0.15 // Middle 70% avoids Hot Corners

    private var globalMonitor: Any?
    private var isTrackingMouseDown = false
    private var dragCountAtMouseDown: Int = 0
    private var lastIdleDragCount: Int = 0
    private var hasTriggeredInCurrentDrag = false
    private var lastTriggerTime: TimeInterval = 0

    // Segment accumulation state
    private var segmentAnchor: CGPoint?
    private var lastSegmentVector: CGVector?
    private var lastDraggedTime: TimeInterval = 0
    private var reversalTimestamps: [TimeInterval] = []

    // Edge dwell state
    private var edgeDwellWorkItem: DispatchWorkItem?
    private var isCurrentlyInEdgeZone = false

    // Shift-while-dragging state (active ONLY during an active drag -> 0 idle CPU, 0 permissions)
    private var shiftWasDownBeforeDrag = false
    private var shiftPollTimer: Timer?

    func apply(settings: SettingsStore) {
        shakeEnabled = settings.shakeEnabled
        minSegmentLength = CGFloat(settings.shakeMinSegmentPt)
        shakeWindowSeconds = settings.shakeWindowMs / 1000.0
        requiredReversals = settings.shakeRequiredReversals
        edgeTriggerEnabled = settings.edgeTriggerEnabled
        edgeThresholdPt = CGFloat(settings.edgeThresholdPt)
        edgeDwellSeconds = settings.edgeDwellMs / 1000.0
        shiftTriggerEnabled = settings.shiftTriggerEnabled
    }

    func start() {
        stop()
        lastIdleDragCount = NSPasteboard(name: .drag).changeCount
        dragCountAtMouseDown = lastIdleDragCount

        // Only monitor drag lifecycle mouse events -> 0 permissions and 0 idle CPU wakeups.
        let mask: NSEvent.EventTypeMask = [
            .leftMouseDown,
            .leftMouseDragged,
            .leftMouseUp
        ]

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            let eventType = event.type
            Task { @MainActor [weak self] in
                self?.handleGlobalEvent(type: eventType)
            }
        }
    }

    func stop() {
        if let monitor = globalMonitor {
            NSEvent.removeMonitor(monitor)
            globalMonitor = nil
        }
        resetDragState()
    }

    private func handleGlobalEvent(type: NSEvent.EventType) {
        switch type {
        case .leftMouseDown:
            // Read ONLY changeCount (never contents) to avoid any clipboard privacy prompt.
            let count = NSPasteboard(name: .drag).changeCount
            dragCountAtMouseDown = count
            lastIdleDragCount = count
            isTrackingMouseDown = true
            hasTriggeredInCurrentDrag = false
            shiftWasDownBeforeDrag = NSEvent.modifierFlags.contains(.shift)
            resetMotionState()

        case .leftMouseDragged:
            guard shakeEnabled || edgeTriggerEnabled || shiftTriggerEnabled else { return }
            guard !hasTriggeredInCurrentDrag else { return }

            let currentDragCount = NSPasteboard(name: .drag).changeCount
            let isDraggingContent: Bool
            if isTrackingMouseDown {
                isDraggingContent = (currentDragCount != dragCountAtMouseDown)
            } else {
                // Supports trackpad three-finger drag where .leftMouseDown may not fire.
                isDraggingContent = (currentDragCount != lastIdleDragCount)
            }

            guard isDraggingContent else {
                cancelEdgeDwell()
                stopShiftPollTimer()
                return
            }

            let now = CACurrentMediaTime()
            guard now - lastTriggerTime >= triggerCooldownSeconds else { return }

            if shiftTriggerEnabled {
                if checkShiftTrigger(now: now) {
                    return
                }
                startShiftPollTimerIfNeeded()
            }

            let location = NSEvent.mouseLocation
            if shakeEnabled {
                processShakeSample(at: location, now: now)
            }
            if !hasTriggeredInCurrentDrag && edgeTriggerEnabled {
                processEdgeDwell(at: location)
            }

        case .leftMouseUp:
            let didTrigger = hasTriggeredInCurrentDrag
            lastIdleDragCount = NSPasteboard(name: .drag).changeCount
            resetDragState()
            if didTrigger {
                onTriggeredDragEnded?()
            }

        default:
            break
        }
    }

    private func processShakeSample(at location: CGPoint, now: TimeInterval) {
        if lastDraggedTime > 0 && (now - lastDraggedTime) > pauseResetSeconds {
            resetShakeBuffer()
        }
        lastDraggedTime = now

        guard let anchor = segmentAnchor else {
            segmentAnchor = location
            return
        }

        let dx = location.x - anchor.x
        let dy = location.y - anchor.y
        let distance = hypot(dx, dy)

        guard distance >= minSegmentLength else { return }

        let vector = CGVector(dx: dx / distance, dy: dy / distance)
        segmentAnchor = location

        if let prev = lastSegmentVector {
            let dot = prev.dx * vector.dx + prev.dy * vector.dy
            if dot <= reversalDotThreshold {
                reversalTimestamps.append(now)
                reversalTimestamps.removeAll { (now - $0) > shakeWindowSeconds }

                if reversalTimestamps.count >= requiredReversals {
                    fireTrigger(.shake, now: now)
                    return
                }
            }
        }

        lastSegmentVector = vector
    }

    private func processEdgeDwell(at location: CGPoint) {
        let inEdge = isPointInActiveScreenEdge(location)
        isCurrentlyInEdgeZone = inEdge

        if inEdge {
            guard edgeDwellWorkItem == nil else { return }
            let workItem = DispatchWorkItem { [weak self] in
                guard let self,
                      self.edgeTriggerEnabled,
                      !self.hasTriggeredInCurrentDrag,
                      self.isCurrentlyInEdgeZone else { return }
                let latestLocation = NSEvent.mouseLocation
                guard self.isPointInActiveScreenEdge(latestLocation) else { return }
                self.fireTrigger(.screenEdge, now: CACurrentMediaTime())
            }
            edgeDwellWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + edgeDwellSeconds, execute: workItem)
        } else {
            cancelEdgeDwell()
        }
    }

    private func isPointInActiveScreenEdge(_ point: CGPoint) -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) })
                ?? NSScreen.main else {
            return false
        }

        let frame = screen.frame
        let minY = frame.minY + frame.height * edgeVerticalMarginRatio
        let maxY = frame.maxY - frame.height * edgeVerticalMarginRatio
        guard point.y >= minY && point.y <= maxY else { return false }

        let nearLeft = point.x <= frame.minX + edgeThresholdPt
        let nearRight = point.x >= frame.maxX - edgeThresholdPt
        return nearLeft || nearRight
    }

    private func fireTrigger(_ reason: ShelfTriggerReason, now: TimeInterval) {
        hasTriggeredInCurrentDrag = true
        lastTriggerTime = now
        resetMotionState()
        onTrigger?(reason)
    }

    private func resetDragState() {
        isTrackingMouseDown = false
        hasTriggeredInCurrentDrag = false
        resetMotionState()
    }

    private func resetMotionState() {
        resetShakeBuffer()
        cancelEdgeDwell()
        stopShiftPollTimer()
    }

    @discardableResult
    private func checkShiftTrigger(now: TimeInterval) -> Bool {
        let shiftDown = NSEvent.modifierFlags.contains(.shift)
        if !shiftDown {
            // Once user releases Shift (if it was held for range-select), allow a fresh press to trigger.
            shiftWasDownBeforeDrag = false
            return false
        }
        if !shiftWasDownBeforeDrag {
            fireTrigger(.shiftKey, now: now)
            return true
        }
        return false
    }

    private func startShiftPollTimerIfNeeded() {
        guard shiftPollTimer == nil else { return }
        // Runs ONLY while actively dragging content so pressing Shift with a stationary cursor works too.
        shiftPollTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.shiftTriggerEnabled, !self.hasTriggeredInCurrentDrag else {
                    self?.stopShiftPollTimer()
                    return
                }
                let now = CACurrentMediaTime()
                guard now - self.lastTriggerTime >= self.triggerCooldownSeconds else { return }
                _ = self.checkShiftTrigger(now: now)
            }
        }
    }

    private func stopShiftPollTimer() {
        shiftPollTimer?.invalidate()
        shiftPollTimer = nil
    }

    private func resetShakeBuffer() {
        segmentAnchor = nil
        lastSegmentVector = nil
        lastDraggedTime = 0
        reversalTimestamps.removeAll()
    }

    private func cancelEdgeDwell() {
        isCurrentlyInEdgeZone = false
        edgeDwellWorkItem?.cancel()
        edgeDwellWorkItem = nil
    }
}
