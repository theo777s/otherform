import AppKit
import QuickLookUI
import SwiftUI

// MARK: - Window with Spacebar Quick Look + Native Liquid Glass

final class OtherformWindow: NSWindow, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    weak var model: Model?

    override func keyDown(with event: NSEvent) {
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
    var window: OtherformWindow!
    private var appearanceObservation: NSKeyValueObservation?

    private func syncDockIcon() {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let name = isDark ? "AppIcon-Dark" : "AppIcon"
        if let url = Bundle.main.url(forResource: name, withExtension: "icns") ?? Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        syncDockIcon()
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.syncDockIcon() }
        }
        let menu = NSMenu()

        let appItem = NSMenuItem(); menu.addItem(appItem)
        let appMenu = NSMenu(); appItem.submenu = appMenu
        appMenu.addItem(withTitle: "About Otherform", action: #selector(about), keyEquivalent: "").target = self
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        appMenu.addItem(withTitle: "Install / Update Media Tools…", action: #selector(updateMediaTools), keyEquivalent: "").target = self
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

        let windowItem = NSMenuItem(); menu.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window"); windowItem.submenu = windowMenu
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = menu

        window = OtherformWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.model = model
        window.title = "Otherform"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = true
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.contentView = NSHostingView(rootView: OtherformView(model: model))

        model.window = window
        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            self?.model.verifyOutputExistence()
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        NSApp.activate(ignoringOtherApps: true)

        let args = Array(CommandLine.arguments.dropFirst())
        if !args.isEmpty {
            model.add(args.filter { !$0.hasPrefix("-") }.map { URL(fileURLWithPath: $0) })
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.model.checkForUpdates(interactive: false)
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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return true
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        model.add(filenames.map { URL(fileURLWithPath: $0) })
        window?.makeKeyAndOrderFront(nil)
        sender.reply(toOpenOrPrint: .success)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.isFileURL { model.add([url]); continue }
            if url.scheme == "otherform", let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                let paths = components.queryItems?.filter { $0.name == "file" }.compactMap(\.value) ?? []
                model.add(paths.map { URL(fileURLWithPath: $0) })
                if let target = components.queryItems?.first(where: { $0.name == "target" })?.value,
                   model.choices.contains(where: { $0.id == target }) {
                    model.target = target
                }
            }
        }
        window?.makeKeyAndOrderFront(nil)
    }

    @objc func convertService(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else {
            error.pointee = "No files selected."
            return
        }
        model.add(urls)
        if let target = userData, model.choices.contains(where: { $0.id == target }) {
            model.target = target
        }
        window.makeKeyAndOrderFront(nil)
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
    @objc func updateMediaTools() {
        let updateExisting = model.toolStatus?.allReady ?? false
        model.installOrUpdateTools(updateExisting: updateExisting)
    }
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
