import AppKit
import ScreenCaptureKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var pins: [PinController] = []
    private var lastWindows: [SCWindow] = []
    private var noPermissionMode = false

    /// System/desktop windows that must never appear in the picker.
    private let blockedBundles: Set<String> = [
        "com.apple.dock",
        "com.apple.WallpaperAgent",
        "com.apple.wallpaper.agent",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.systemuiserver",
        "com.apple.WindowManager",
        "com.apple.Spotlight",
        "com.apple.screencaptureui",
        "com.apple.loginwindow"
    ]

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "pin.fill",
                                           accessibilityDescription: "PinTop")
        rebuildMenu()

        if let idx = CommandLine.arguments.firstIndex(of: "--pin"),
           idx + 1 < CommandLine.arguments.count {
            autoPin(bundleID: CommandLine.arguments[idx + 1])
        }

        if CommandLine.arguments.contains("--debug-windows") {
            Task { @MainActor in
                await dumpWindows()
                NSApp.terminate(nil)
            }
        }
    }

    // MARK: main menu

    private func rebuildMenu() {
        let menu = NSMenu()
        let pinItem = NSMenuItem(title: "Закрепить окно сверху…",
                                 action: #selector(chooseWindow),
                                 keyEquivalent: "p")
        pinItem.target = self
        menu.addItem(pinItem)

        if !pins.isEmpty {
            menu.addItem(.separator())
            let all = NSMenuItem(title: "Открепить все",
                                 action: #selector(unpinAll),
                                 keyEquivalent: "")
            all.target = self
            menu.addItem(all)
        }
        menu.addItem(.separator())
        let diag = NSMenuItem(title: "Диагностика окон…",
                              action: #selector(showDiagnostics),
                              keyEquivalent: "")
        diag.target = self
        menu.addItem(diag)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Выход",
                              action: #selector(NSApplication.terminate(_:)),
                              keyEquivalent: "q")
        menu.addItem(quit)
        statusItem.menu = menu
    }

    // MARK: picker

    @objc private func chooseWindow() {
        guard ensurePermissions() else { return }
        Task { @MainActor in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false,
                                                                                 onScreenWindowsOnly: true)
                self.lastWindows = self.suitableWindows(from: content)
                self.showPicker()
            } catch {
                self.alert("Не удалось получить список окон",
                           "\(error.localizedDescription)\n\nПроверьте разрешение Screen Recording.")
            }
        }
    }

    private func suitableWindows(from content: SCShareableContent) -> [SCWindow] {
        let myBundle = Bundle.main.bundleIdentifier
        var result: [SCWindow] = []
        for w in content.windows {
            guard let app = w.owningApplication else { continue }
            let bundle = app.bundleIdentifier
            if bundle == myBundle { continue }
            if blockedBundles.contains(bundle) { continue }
            // Normal app windows only; desktop/Dock/wallpaper live on other layers.
            if w.windowLayer != 0 { continue }
            if !w.isOnScreen { continue }
            if w.frame.width <= 80 || w.frame.height <= 60 { continue }
            if app.applicationName.isEmpty { continue }
            result.append(w)
        }
        result.sort { $0.frame.width * $0.frame.height > $1.frame.width * $1.frame.height }
        return result
    }

    private func showPicker() {
        guard !lastWindows.isEmpty else {
            alert("Нет подходящих окон", "Откройте нужное приложение и повторите.")
            return
        }
        let menu = NSMenu()
        let header = NSMenuItem(title: "Выберите окно", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        var seen: [String: Int] = [:]
        for (i, w) in lastWindows.enumerated() {
            let app = w.owningApplication?.applicationName ?? "?"
            let title = (w.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var label = title.isEmpty ? app : "\(app) — \(title)"
            let count = (seen[label] ?? 0) + 1
            seen[label] = count
            if count > 1 { label += "  (\(count))" }

            let item = NSMenuItem(title: label,
                                  action: #selector(pinPicked(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.tag = i
            if let pid = w.owningApplication?.processID {
                item.image = icon(for: pid)
            }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let cancel = NSMenuItem(title: "Отмена", action: #selector(cancelPicker), keyEquivalent: "")
        cancel.target = self
        menu.addItem(cancel)
        statusItem.menu = menu

        // Open the picker menu right away: the previous menu has just closed,
        // so schedule the click on the next runloop turn.
        DispatchQueue.main.async { [weak self] in
            self?.statusItem.button?.performClick(nil)
        }
    }

    @objc private func cancelPicker() { rebuildMenu() }

    @objc private func pinPicked(_ sender: NSMenuItem) {
        guard lastWindows.indices.contains(sender.tag) else { return }
        pin(window: lastWindows[sender.tag])
    }

    private func pin(window: SCWindow) {
        let controller = PinController(source: window)
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.pins.removeAll { $0 === controller }
            self.rebuildMenu()
        }
        pins.append(controller)
        controller.start()
        rebuildMenu()
    }

    private func autoPin(bundleID: String) {
        Task { @MainActor in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false,
                                                                                 onScreenWindowsOnly: true)
                let windows = self.suitableWindows(from: content)
                guard let w = windows.first(where: { $0.owningApplication?.bundleIdentifier == bundleID }) else {
                    NSLog("PinTop: no window for \(bundleID)")
                    return
                }
                self.lastWindows = windows
                self.pin(window: w)
            } catch {
                NSLog("PinTop: autoPin error \(error)")
            }
        }
    }

    @objc private func unpinAll() {
        let current = pins
        pins.removeAll()
        current.forEach { $0.close() }
        rebuildMenu()
    }

    // MARK: diagnostics

    @objc private func showDiagnostics() {
        Task { @MainActor in
            await dumpWindows()
            let path = NSHomeDirectory() + "/PinTop/windows-debug.txt"
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        }
    }

    private func dumpWindows() async {
        var lines: [String] = []
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false,
                                                                             onScreenWindowsOnly: true)
            lines.append("total: \(content.windows.count)")
            lines.append("bundle | app | title | x,y,w,h | layer | onScreen | id")
            for w in content.windows {
                let app = w.owningApplication
                let f = w.frame
                let title = (w.title ?? "<nil>").replacingOccurrences(of: "\n", with: " ")
                lines.append("\(app?.bundleIdentifier ?? "-") | \(app?.applicationName ?? "-") | \(title) | \(Int(f.minX)),\(Int(f.minY)),\(Int(f.width)),\(Int(f.height)) | \(w.windowLayer) | \(w.isOnScreen) | \(w.windowID)")
            }
            lines.append("--- suitable (picker) ---")
            for w in suitableWindows(from: content) {
                let app = w.owningApplication?.applicationName ?? "?"
                let title = (w.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                lines.append(title.isEmpty ? app : "\(app) — \(title)")
            }
        } catch {
            lines.append("ERROR: \(error)")
        }
        let path = NSHomeDirectory() + "/PinTop/windows-debug.txt"
        try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    // MARK: permissions

    private func ensurePermissions() -> Bool {
        let screenOK = CGPreflightScreenCaptureAccess()
        if screenOK { return true }
        let axOK = AXIsProcessTrusted()
        _ = axOK

        if noPermissionMode {
            let sr = screenOK ? "есть" : "нет"
            let ax = axOK ? "есть" : "нет"
            let text = "Screen Recording: " + sr + "\n" +
                       "Accessibility: " + ax + "\n\n" +
                       "Включите PinTop в обоих разделах Privacy & Security и нажмите «Перезапустить»."
            alert("Разрешения всё ещё не выданы", text)
            return false
        }

        let missing: [String] = ["Screen Recording"]

        let a = NSAlert()
        a.messageText = "Нужны разрешения: " + missing.joined(separator: ", ")
        a.informativeText = "1. Откроется System Settings → Privacy & Security.\n2. Включите PinTop в указанных разделах.\n3. Вернитесь и нажмите «Перезапустить»."
        a.alertStyle = .informational
        a.addButton(withTitle: "Открыть настройки")
        a.addButton(withTitle: "Перезапустить")
        a.addButton(withTitle: "Закрыть")
        let resp = a.runModal()

        switch resp {
        case .alertFirstButtonReturn:
            if !screenOK { openPrivacyPane(forScreen: true) } else { openPrivacyPane(forScreen: false) }
            noPermissionMode = true
            if !screenOK { _ = CGRequestScreenCaptureAccess() }
            return false
        case .alertSecondButtonReturn:
            relaunch()
            return false
        default:
            noPermissionMode = true
            return false
        }
    }

    private func openPrivacyPane(forScreen: Bool) {
        let anchor = forScreen ? "Privacy_ScreenCapture" : "Privacy_Accessibility"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-n", path]
        try? task.run()
        NSApp.terminate(nil)
    }

    private func icon(for pid: pid_t) -> NSImage? {
        NSWorkspace.shared.runningApplications
            .first { $0.processIdentifier == pid }?.icon
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.alertStyle = .warning
        a.runModal()
    }
}
