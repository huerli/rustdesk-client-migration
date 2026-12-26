import Cocoa
import FlutterMacOS

/// Only the controlled-side --cm process attaches its Flutter view here.
final class CmStatusBar: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let channel: FlutterMethodChannel
    private let dot = CALayer()
    private var outsideClick: Any?
    private var escapeKey: Any?

    init?(window: NSWindow, channel: FlutterMethodChannel) {
        self.channel = channel
        super.init()
        guard let button = item.button, let controller = window.contentViewController else {
            NSStatusBar.system.removeStatusItem(item)
            return nil
        }
        item.isVisible = false
        button.target = self
        button.action = #selector(toggle)
        button.image = Self.screenIcon()
        button.imagePosition = .imageLeading
        button.wantsLayer = true
        dot.cornerRadius = 3.5
        dot.borderWidth = 1
        dot.borderColor = NSColor.white.cgColor
        button.layer?.addSublayer(dot)

        // Keep the original window (owned by window_manager) hidden. The
        // popover reuses the same engine, channels and connection manager.
        window.orderOut(nil)
        window.contentViewController = nil
        popover.contentViewController = controller
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.delegate = self
    }

    private static func screenIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            let path = NSBezierPath(roundedRect: NSRect(x: 1, y: 4, width: 17, height: 12),
                                    xRadius: 2, yRadius: 2)
            path.lineWidth = 1.5
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: NSPoint(x: 9.5, y: 4))
            path.line(to: NSPoint(x: 9.5, y: 1))
            path.move(to: NSPoint(x: 6.5, y: 1))
            path.line(to: NSPoint(x: 12.5, y: 1))
            path.move(to: NSPoint(x: 7, y: 12))
            path.line(to: NSPoint(x: 5, y: 10))
            path.line(to: NSPoint(x: 7, y: 8))
            path.move(to: NSPoint(x: 5, y: 10))
            path.line(to: NSPoint(x: 14, y: 10))
            path.move(to: NSPoint(x: 12, y: 12))
            path.line(to: NSPoint(x: 14, y: 10))
            path.line(to: NSPoint(x: 12, y: 8))
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func toggle() {
        channel.invokeMethod("onCmStatusBarAction", arguments: ["action": "toggle_card"])
    }

    func update(_ state: [String: Any]) {
        guard let button = item.button else { return }
        guard state["visible"] as? Bool == true else {
            popover.close()
            item.isVisible = false
            return
        }
        let count = state["count"] as? Int ?? 1
        let title = count > 1 ? " \(count)" : ""
        if button.title != title { button.title = title }
        button.toolTip = state["label"] as? String
        button.setAccessibilityLabel(button.toolTip ?? "RustDesk")
        if !item.isVisible { item.isVisible = true }
        let color: NSColor
        switch state["icon"] as? String {
        case "pending": color = .systemOrange
        case "connected_unread": color = .systemRed
        case "voice": color = .systemBlue
        default: color = .systemGreen
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.backgroundColor = color.cgColor
        dot.frame = CGRect(x: button.bounds.midX + (count > 1 ? -1 : 3),
                           y: button.bounds.midY - 9, width: 7, height: 7)
        CATransaction.commit()

        guard state["open"] as? Bool == true else {
            popover.close()
            return
        }
        let height = state["height"] as? Double ?? 240
        let size = NSSize(width: 320, height: CGFloat(height))
        if popover.contentSize != size { popover.contentSize = size }
        if !popover.isShown {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func popoverDidShow(_ notification: Notification) {
        // A transient popover would close before the status button action
        // arrives, turning a second click into a reopen.
        stopMonitoring()
        outsideClick = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in self?.dismiss() }
        escapeKey = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            self?.dismiss()
            return nil
        }
    }

    private func dismiss() {
        channel.invokeMethod("onCmStatusBarAction", arguments: ["action": "collapse_card"])
    }

    func popoverDidClose(_ notification: Notification) {
        stopMonitoring()
    }

    private func stopMonitoring() {
        if let monitor = outsideClick { NSEvent.removeMonitor(monitor) }
        if let monitor = escapeKey { NSEvent.removeMonitor(monitor) }
        outsideClick = nil
        escapeKey = nil
    }

    func clear(restoringTo window: NSWindow) {
        stopMonitoring()
        popover.close()
        // Keep Flutter alive for the asynchronous shutdown reply even if
        // the popover never acquired a window of its own.
        if let controller = popover.contentViewController {
            popover.contentViewController = nil
            window.contentViewController = controller
        }
        NSStatusBar.system.removeStatusItem(item)
    }
}
