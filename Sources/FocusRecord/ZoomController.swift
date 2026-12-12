import AppKit
import CoreGraphics
import Foundation

/// Monitors global mouse clicks and computes smooth zoom-in / pan / zoom-out state for screen recording.
final class ZoomController: @unchecked Sendable {
    private let lock = NSLock()
    private var globalMonitor: Any?
    private var localMonitor: Any?

    private var isEnabled: Bool = true
    private var targetMaxZoom: CGFloat = 1.8

    // Normalized focus point in Core Image coordinates (0...1, bottom-left origin)
    private var currentFocus: CGPoint = CGPoint(x: 0.5, y: 0.5)
    private var targetFocus: CGPoint = CGPoint(x: 0.5, y: 0.5)

    private var currentZoom: CGFloat = 1.0
    private var lastClickTime: CFTimeInterval = 0
    private var lastUpdateTime: CFTimeInterval = CACurrentMediaTime()
    private var ripples: [(point: CGPoint, time: CFTimeInterval)] = []

    private let holdDuration: CFTimeInterval = 1.6
    private let rippleDuration: CFTimeInterval = 0.55

    func start(enabled: Bool, maxZoom: CGFloat) {
        lock.lock()
        self.isEnabled = enabled
        self.targetMaxZoom = maxZoom
        self.currentZoom = 1.0
        self.currentFocus = CGPoint(x: 0.5, y: 0.5)
        self.targetFocus = CGPoint(x: 0.5, y: 0.5)
        self.lastClickTime = 0
        self.lastUpdateTime = CACurrentMediaTime()
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stopMonitors()
            guard enabled else { return }

            self.globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.recordClick(at: NSEvent.mouseLocation)
            }
            self.localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                self?.recordClick(at: NSEvent.mouseLocation)
                return event
            }
        }
    }

    func stop() {
        DispatchQueue.main.async { [weak self] in
            self?.stopMonitors()
        }
    }

    private func stopMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    private func recordClick(at screenPoint: NSPoint) {
        guard let screenFrame = NSScreen.main?.frame, screenFrame.width > 0, screenFrame.height > 0 else { return }
        let normX = min(max((screenPoint.x - screenFrame.minX) / screenFrame.width, 0.0), 1.0)
        let normY = min(max((screenPoint.y - screenFrame.minY) / screenFrame.height, 0.0), 1.0)

        lock.lock()
        let now = CACurrentMediaTime()
        self.targetFocus = CGPoint(x: normX, y: normY)
        self.lastClickTime = now
        self.ripples.append((point: CGPoint(x: normX, y: normY), time: now))
        if self.ripples.count > 8 {
            self.ripples.removeFirst(self.ripples.count - 8)
        }
        lock.unlock()
    }

    /// Returns the current interpolated (zoomScale, focusPoint) for the current frame.
    func currentTransform() -> (zoom: CGFloat, focus: CGPoint) {
        lock.lock()
        defer { lock.unlock() }

        guard isEnabled else { return (1.0, CGPoint(x: 0.5, y: 0.5)) }

        let now = CACurrentMediaTime()
        let dt = min(max(now - lastUpdateTime, 0.001), 0.05)
        lastUpdateTime = now

        let isHolding = (lastClickTime > 0) && ((now - lastClickTime) < holdDuration)
        let desiredZoom: CGFloat = isHolding ? targetMaxZoom : 1.0

        // Smooth exponential damping
        let zoomSpeed: CGFloat = isHolding ? 8.0 : 5.0
        let zoomAlpha = 1.0 - exp(-zoomSpeed * CGFloat(dt))
        currentZoom += (desiredZoom - currentZoom) * zoomAlpha

        if abs(currentZoom - 1.0) < 0.005 && !isHolding {
            currentZoom = 1.0
        }

        let panSpeed: CGFloat = 10.0
        let panAlpha = 1.0 - exp(-panSpeed * CGFloat(dt))
        let desiredFocus = isHolding ? targetFocus : CGPoint(x: 0.5, y: 0.5)
        currentFocus.x += (desiredFocus.x - currentFocus.x) * panAlpha
        currentFocus.y += (desiredFocus.y - currentFocus.y) * panAlpha

        return (currentZoom, currentFocus)
    }

    /// Returns active click ripples as (normalizedPoint, progress 0...1).
    func activeRipples() -> [(point: CGPoint, progress: CGFloat)] {
        lock.lock()
        defer { lock.unlock() }
        let now = CACurrentMediaTime()
        ripples.removeAll { now - $0.time > rippleDuration }
        return ripples.map { (point: $0.point, progress: CGFloat((now - $0.time) / rippleDuration)) }
    }
}
