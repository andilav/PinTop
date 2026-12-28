import AppKit
import ScreenCaptureKit
import CoreMedia

private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Small draggable handle in the top-left corner. Double-click closes the pin.
private final class HandleView: NSView {
    weak var controller: PinController?
    private var grab: NSPoint = .zero

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            controller?.close()
            return
        }
        grab = NSEvent.mouseLocation
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let controller else { return }
        let now = NSEvent.mouseLocation
        controller.moveBy(dx: now.x - grab.x, dy: now.y - grab.y)
        grab = now
    }

    override func mouseUp(with event: NSEvent) { NSCursor.pop() }
}

@MainActor
final class PinController: NSObject, SCStreamOutput, SCStreamDelegate {
    private let source: SCWindow
    private let pid: pid_t
    private let bundleID: String?
    private let bodyPanel: FloatingPanel
    private let handlePanel: FloatingPanel
    private let imageLayer = CALayer()
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "ru.pintop.stream")
    private var timer: Timer?
    private var lastActivation = Date.distantPast
    var onClose: (() -> Void)?

    private let handleSize: CGFloat = 26
    private let appName: String
    private let windowTitle: String

    init(source: SCWindow) {
        self.source = source
        self.pid = source.owningApplication?.processID ?? 0
        self.bundleID = source.owningApplication?.bundleIdentifier
        self.appName = source.owningApplication?.applicationName ?? "?"
        self.windowTitle = source.title ?? ""

        let f = source.frame

        // Mirror: visual only, transparent to the mouse. Clicks pass through
        // to the real window underneath (which we keep active on hover).
        bodyPanel = FloatingPanel(contentRect: f,
                                  styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered,
                                  defer: false)
        bodyPanel.level = .floating
        bodyPanel.isFloatingPanel = true
        bodyPanel.hidesOnDeactivate = false
        bodyPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        bodyPanel.backgroundColor = .black
        bodyPanel.isOpaque = true
        bodyPanel.hasShadow = true
        bodyPanel.ignoresMouseEvents = true

        // Draggable handle, sits above the mirror.
        handlePanel = FloatingPanel(contentRect: CGRect(x: f.maxX - handleSize, y: f.maxY - handleSize,
                                                        width: handleSize, height: handleSize),
                                    styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered,
                                    defer: false)
        handlePanel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        handlePanel.isFloatingPanel = true
        handlePanel.hidesOnDeactivate = false
        handlePanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        handlePanel.backgroundColor = .clear
        handlePanel.isOpaque = false
        handlePanel.hasShadow = false
        handlePanel.ignoresMouseEvents = false

        super.init()

        // Mirror content
        let bodyContent = NSView(frame: CGRect(origin: .zero, size: f.size))
        bodyContent.wantsLayer = true
        imageLayer.frame = bodyContent.bounds
        imageLayer.contentsGravity = .resize
        imageLayer.backgroundColor = NSColor.black.cgColor
        bodyContent.layer?.addSublayer(imageLayer)
        bodyPanel.contentView = bodyContent

        // Handle content
        let handle = HandleView(frame: CGRect(x: 0, y: 0, width: handleSize, height: handleSize))
        handle.controller = self
        handle.wantsLayer = true
        handle.layer?.backgroundColor = NSColor(calibratedWhite: 0.15, alpha: 0.9).cgColor
        handle.layer?.cornerRadius = 7

        let icon = NSImageView(frame: CGRect(x: 4, y: 4, width: handleSize - 8, height: handleSize - 8))
        icon.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "PinTop")
        icon.contentTintColor = .white
        icon.imageScaling = .scaleProportionallyUpOrDown
        handle.addSubview(icon)
        handle.toolTip = "Перетащите, чтобы переместить. Двойной клик — закрыть."
        handlePanel.contentView = handle
    }

    func start() {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let cfg = SCStreamConfiguration()
        cfg.width = Int(source.frame.width * scale)
        cfg.height = Int(source.frame.height * scale)
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        cfg.showsCursor = false
        cfg.scalesToFit = true
        cfg.queueDepth = 3

        let filter = SCContentFilter(desktopIndependentWindow: source)
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        do {
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        } catch {
            NSLog("PinTop: addStreamOutput \(error)")
            close()
            return
        }
        stream = s
        Task { [weak self] in
            guard let self, let s = self.stream else { return }
            do { try await s.startCapture() } catch { NSLog("PinTop: startCapture \(error)"); self.close() }
        }

        syncFrame()
        bodyPanel.orderFrontRegardless()
        handlePanel.orderFrontRegardless()

        timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.syncFrame()
                self?.ensureSourceActiveIfHovered()
            }
        }
    }

    @objc private func closeTapped() { close() }

    func close() {
        timer?.invalidate()
        timer = nil
        if let stream {
            Task { try? await stream.stopCapture() }
        }
        stream = nil
        bodyPanel.orderOut(nil)
        handlePanel.orderOut(nil)
        onClose?()
        onClose = nil
    }

    func moveBy(dx: CGFloat, dy: CGFloat) {
        if dx == 0 && dy == 0 { return }
        bodyPanel.setFrameOrigin(NSPoint(x: bodyPanel.frame.origin.x + dx,
                                         y: bodyPanel.frame.origin.y + dy))
        handlePanel.setFrameOrigin(NSPoint(x: handlePanel.frame.origin.x + dx,
                                           y: handlePanel.frame.origin.y + dy))
    }

    private func syncFrame() {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow],
                                                    CGWindowID(source.windowID)) as? [[String: Any]],
              let b = list.first?[kCGWindowBounds as String] as? [String: CGFloat],
              let x = b["X"], let y = b["Y"], let w = b["Width"], let h = b["Height"],
              let screen = NSScreen.screens.first
        else { return }

        let screenH = screen.frame.maxY
        let bodyCocoa = CGRect(x: x, y: screenH - y - h, width: w, height: h)
        if !bodyPanel.frame.equalTo(bodyCocoa) {
            bodyPanel.setFrame(bodyCocoa, display: true)
        }
        let handleCocoa = CGRect(x: x + w - handleSize, y: screenH - y - handleSize,
                                 width: handleSize, height: handleSize)
        if !handlePanel.frame.equalTo(handleCocoa) {
            handlePanel.setFrame(handleCocoa, display: true)
        }
    }

    private func isSourceActive() -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    /// Keep the real window in front while the pointer is over the mirror, so
    /// clicks that pass through land in the source window, not in another app.
    private func ensureSourceActiveIfHovered() {
        guard bodyPanel.frame.contains(NSEvent.mouseLocation) else { return }
        guard !isSourceActive() else { return }
        guard Date().timeIntervalSince(lastActivation) > 0.5 else { return }
        lastActivation = Date()
        activateSource()
    }

    private func activateSource() {
        if let bundle = bundleID, !bundle.isEmpty {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-b", bundle]
            try? p.run()
        } else if pid > 0 {
            NSRunningApplication(processIdentifier: pid)?.activate(options: [])
        }
    }

    // MARK: SCStreamOutput

    nonisolated func stream(_ stream: SCStream,
                            didOutputSampleBuffer sb: CMSampleBuffer,
                            of type: SCStreamOutputType) {
        guard type == .screen else { return }
        guard sb.isValid, sb.imageBuffer != nil else { return }
        guard let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = arr.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus),
              status == .complete
        else { return }

        let buffer = sb.imageBuffer
        Task { @MainActor [weak self] in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.imageLayer.contents = buffer
            CATransaction.commit()
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in self?.close() }
    }
}
