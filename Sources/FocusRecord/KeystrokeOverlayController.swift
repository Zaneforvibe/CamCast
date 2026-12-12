import AppKit
import SwiftUI

/// Displays a floating, click-through HUD pill at the bottom of the screen for pressed keys & shortcuts.
@MainActor
final class KeystrokeOverlayController: ObservableObject {
    @Published var currentText: String = ""
    @Published var isVisible: Bool = false

    private var panel: NSPanel?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var hideWorkItem: DispatchWorkItem?

    func start() {
        setupPanelIfNeeded()
        stopMonitors()

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleKeyEvent(event)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleKeyEvent(event)
            }
            return event
        }
    }

    func stop() {
        stopMonitors()
        hideWorkItem?.cancel()
        panel?.orderOut(nil)
        isVisible = false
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

    private func setupPanelIfNeeded() {
        guard panel == nil else { return }

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let width: CGFloat = 320
        let height: CGFloat = 56
        let rect = NSRect(
            x: screenFrame.midX - width / 2,
            y: screenFrame.minY + 48,
            width: width,
            height: height
        )

        let newPanel = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.ignoresMouseEvents = true

        let hosting = NSHostingView(rootView: KeystrokeHUDView(controller: self))
        hosting.frame = NSRect(origin: .zero, size: rect.size)
        newPanel.contentView = hosting
        self.panel = newPanel
    }

    private func handleKeyEvent(_ event: NSEvent) {
        let formatted = formatKeyEvent(event)
        guard !formatted.isEmpty else { return }

        currentText = formatted
        isVisible = true
        panel?.orderFrontRegardless()

        hideWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.isVisible = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                if self?.isVisible == false {
                    self?.panel?.orderOut(nil)
                }
            }
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    private func formatKeyEvent(_ event: NSEvent) -> String {
        var parts: [String] = []
        let flags = event.modifierFlags
        if flags.contains(.control) { parts.append("⌃") }
        if flags.contains(.option) { parts.append("⌥") }
        if flags.contains(.shift) { parts.append("⇧") }
        if flags.contains(.command) { parts.append("⌘") }

        let keyName: String
        switch event.keyCode {
        case 36: keyName = "↩"
        case 48: keyName = "⇥"
        case 49: keyName = "Space"
        case 51: keyName = "⌫"
        case 53: keyName = "⎋"
        case 123: keyName = "←"
        case 124: keyName = "→"
        case 125: keyName = "↓"
        case 126: keyName = "↑"
        default:
            let chars = event.charactersIgnoringModifiers?.uppercased() ?? ""
            keyName = chars.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if keyName.isEmpty && parts.isEmpty { return "" }
        if !keyName.isEmpty { parts.append(keyName) }
        return parts.joined(separator: " ")
    }
}

private struct KeystrokeHUDView: View {
    @ObservedObject var controller: KeystrokeOverlayController

    var body: some View {
        ZStack {
            if controller.isVisible && !controller.currentText.isEmpty {
                Text(controller.currentText)
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(
                        Capsule()
                            .fill(.black.opacity(0.75))
                            .overlay(
                                Capsule()
                                    .stroke(.white.opacity(0.25), lineWidth: 1)
                            )
                    )
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .animation(.easeOut(duration: 0.18), value: controller.isVisible)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
