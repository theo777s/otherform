import AppKit
import QuickLookUI
import SwiftUI

// MARK: - Window with Spacebar Quick Look + Native Liquid Glass

final class OtherformWindow: NSWindow, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    weak var model: Model?

    override func keyDown(with event: NSEvent) {
        if let model, !(firstResponder is NSTextView), !model.items.isEmpty,
           event.modifierFlags.intersection([.command,.control,.option]).isEmpty {
            let current = model.items.firstIndex { $0.id == model.selectedID } ?? 0
            let step = model.viewMode == .list ? 1 : 4
            if let delta = [123: -1, 124: 1, 125: step, 126: -step][Int(event.keyCode)] {
                let next = min(model.items.count-1, max(0, current + delta))
                if event.modifierFlags.contains(.shift) {
                    let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    withAnimation(reduced ? nil : .spring(duration: 0.26, bounce: 0.0)) {
                        model.reorder(model.items[current].id, to: model.items[next].id)
                    }
                } else { model.selectedID = model.items[next].id }
                return
            }
            if event.keyCode == 51 && !model.busy {
                model.removeItem(model.items[current].id)
                return
            }
        }
        if event.keyCode == 49 && !(firstResponder is NSTextView) {
            if let model, !model.items.isEmpty {
                model.toggleQuickLook()
                return
            }
        }
        super.keyDown(with: event)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        return model?.quickLookTargetURL != nil
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        return model?.quickLookTargetURL != nil ? 1 : 0
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        return model?.quickLookTargetURL as NSURL?
    }
}

// MARK: - App Delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Model()
    var window: OtherformWindow?
    private var appearanceObservation: NSKeyValueObservation?
    private var launchedHeadless = false
    private var didShowWindow = false
    private var activeHeadlessJobs = 0

    private func syncDockIcon() {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let name = isDark ? "AppIcon-Dark" : "AppIcon"
        if let url = Bundle.main.url(forResource: name, withExtension: "icns") ?? Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Start silent so headless Finder right-click conversions never flash a Dock icon or window.
        NSApp.setActivationPolicy(.prohibited)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()

        let args = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-") }
        if !args.isEmpty {
            ensureWindowVisible()
            model.add(args.map { URL(fileURLWithPath: $0) })
            return
        }

        // Give LaunchServices one runloop tick to deliver a headless `otherform://` URL before showing the window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, !self.launchedHeadless, !self.didShowWindow else { return }
            self.ensureWindowVisible()
        }
    }

    private func ensureWindowVisible() {
        if let window {
            NSApp.setActivationPolicy(.regular)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            didShowWindow = true
            return
        }

        NSApp.setActivationPolicy(.regular)
        syncDockIcon()
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.syncDockIcon() }
        }
        setupMainMenu()

        let win = OtherformWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.model = model
        win.title = "Otherform"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isOpaque = false
        win.backgroundColor = .clear
        win.isMovableByWindowBackground = true
        win.standardWindowButton(.zoomButton)?.isEnabled = false
        let host = NSHostingView(rootView: OtherformView(model: model))
        // The model sizes the window from the measured canvas; don't let SwiftUI's ideal size pin a minimum.
        host.sizingOptions = []
        win.contentView = host

        window = win
        model.window = win
        model.recoverInterrupted()
        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            self?.model.verifyOutputExistence()
        }
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        didShowWindow = true

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.model.checkForUpdates(interactive: false)
        }
    }

    private func setupMainMenu() {
        let menu = NSMenu()

        let appItem = NSMenuItem(); menu.addItem(appItem)
        let appMenu = NSMenu(); appItem.submenu = appMenu
        appMenu.addItem(withTitle: "About Otherform", action: #selector(about), keyEquivalent: "").target = self
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu()
        appMenu.addItem(services)
        NSApp.servicesMenu = services.submenu
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Otherform", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Otherform", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let fileItem = NSMenuItem(); menu.addItem(fileItem)
        let fileMenu = NSMenu(title: "File"); fileItem.submenu = fileMenu
        fileMenu.addItem(withTitle: "Add Files…", action: #selector(addFiles), keyEquivalent: "o").target = self
        fileMenu.addItem(withTitle: "Quick Look", action: #selector(quickLookSelected), keyEquivalent: " ").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Convert", action: #selector(startConversion), keyEquivalent: "\r").target = self
        fileMenu.addItem(withTitle: "Clear Completed", action: #selector(clearCompleted), keyEquivalent: "").target = self
        fileMenu.addItem(withTitle: "Clear All", action: #selector(clearAll), keyEquivalent: "").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let editItem = NSMenuItem(); menu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit"); editItem.submenu = editMenu
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        let pasteItem = editMenu.addItem(withTitle: "Paste", action: #selector(pasteFilesOrClipboard), keyEquivalent: "v")
        pasteItem.target = self
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let viewItem = NSMenuItem(); menu.addItem(viewItem)
        let viewMenu = NSMenu(title: "View"); viewItem.submenu = viewMenu
        viewMenu.addItem(withTitle: "as Icons", action: #selector(showIcons), keyEquivalent: "1").target = self
        viewMenu.addItem(withTitle: "as List", action: #selector(showList), keyEquivalent: "2").target = self

        let windowItem = NSMenuItem(); menu.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window"); windowItem.submenu = windowMenu
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = menu
    }

    @objc private func showIcons() { model.viewMode = .icons }
    @objc private func showList() { model.viewMode = .list }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(showIcons) { item.state = model.viewMode == .icons ? .on : .off }
        if item.action == #selector(showList) { item.state = model.viewMode == .list ? .on : .off }
        return true
    }

    // MARK: - Headless Finder Conversion (Windowless + Auto-Quit)

    private func presentFailure(_ urls: [URL], error: Error) {
        ensureWindowVisible()
        if !model.busy { model.add(urls) }
        model.message = String(error.localizedDescription.prefix(110))
        model.updateWindowSize(animated: true)
    }

    private func runHeadlessConversion(urls: [URL], target: String) {
        guard !urls.isEmpty, !target.isEmpty else { return }
        activeHeadlessJobs += 1
        let options = Options()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if target == Model.mergePDFTargetID {
                do { _ = try Engine.mergeToPDF(urls, options: options) }
                catch { DispatchQueue.main.async { self?.presentFailure(urls, error: error) } }
            } else {
                let queue = OperationQueue()
                queue.qualityOfService = .userInitiated
                queue.maxConcurrentOperationCount = Engine.parallelism(urls)
                let group = DispatchGroup()
                for url in urls {
                    group.enter()
                    queue.addOperation {
                        defer { group.leave() }
                        do { _ = try Engine.convert(url, to: target, options: options) }
                        catch { DispatchQueue.main.async { self?.presentFailure([url], error: error) } }
                    }
                }
                group.wait()
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.activeHeadlessJobs = max(0, self.activeHeadlessJobs - 1)
                if self.activeHeadlessJobs == 0 && !self.didShowWindow {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.busy else { return .terminateNow }
        model.cancellation?.cancel()
        let deadline = Date().addingTimeInterval(3.5)
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { timer in
            if !self.model.busy || Date() > deadline {
                timer.invalidate()
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return activeHeadlessJobs == 0
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        ensureWindowVisible()
        return true
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        ensureWindowVisible()
        model.add(filenames.map { URL(fileURLWithPath: $0) })
        sender.reply(toOpenOrPrint: .success)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        var shouldOpenWindow = !files.isEmpty
        if !files.isEmpty {
            ensureWindowVisible()
            model.add(files)
        }
        for url in urls where !url.isFileURL {
            if url.scheme == "otherform", let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                let paths = components.queryItems?.filter { $0.name == "file" }.compactMap(\.value) ?? []
                let fileURLs = paths.map { URL(fileURLWithPath: $0) }
                let target = components.queryItems?.first(where: { $0.name == "target" })?.value ?? ""
                let headless = components.queryItems?.first(where: { $0.name == "headless" })?.value == "1"

                if headless && !target.isEmpty && !fileURLs.isEmpty {
                    if !didShowWindow { launchedHeadless = true }
                    runHeadlessConversion(urls: fileURLs, target: target)
                    continue
                }

                shouldOpenWindow = true
                ensureWindowVisible()
                model.add(fileURLs)
                if !target.isEmpty, model.choices.contains(where: { $0.id == target }) {
                    model.target = target
                }
            }
        }
        if shouldOpenWindow { ensureWindowVisible() }
    }

    @objc func convertService(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else {
            error.pointee = "No files selected."
            return
        }
        if let target = userData, !target.isEmpty {
            if !didShowWindow { launchedHeadless = true }
            runHeadlessConversion(urls: urls, target: target)
            return
        }
        ensureWindowVisible()
        model.add(urls)
    }

    @objc func addFiles() { model.chooseFiles() }
    @objc func pasteFilesOrClipboard() {
        if let responder = window?.firstResponder as? NSTextView {
            responder.paste(nil)
        } else {
            model.pasteFromClipboard()
        }
    }
    @objc func quickLookSelected() { model.toggleQuickLook() }
    @objc func startConversion() { model.start() }
    @objc func clearCompleted() { if !model.busy { model.clearCompleted() } }
    @objc func clearAll() { if !model.busy { model.clearAll() } }
    @objc func checkForUpdates() { model.checkForUpdates(interactive: true) }
    @objc func about() {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Otherform",
            .applicationVersion: Updater.currentVersion,
            .credits: NSAttributedString(
                string: "100% local, hardware-accelerated file conversion.\nBuilt with Apple VideoToolbox, ImageIO, Vision OCR, PDFKit, FFmpeg & libwebp."
            )
        ])
    }
}
