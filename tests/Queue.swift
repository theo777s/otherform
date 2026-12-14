import AppKit
import SwiftUI

@main enum QueueTests {
    static func wait(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(15)
        while !condition() {
            precondition(Date() < deadline, "Queue timed out")
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    // Exercise AppKit hit testing. Calling Model.start directly misses stale SwiftUI button targets.
    static func repeatButton(_ model: Model) {
        let window = OtherformWindow(
            contentRect: NSRect(x: -4000, y: 0, width: 560, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.model = model
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        let host = NSHostingView(rootView: OtherformView(model: model))
        host.sizingOptions = []
        window.contentView = host
        model.window = window
        window.orderBack(nil)
        defer { window.orderOut(nil); model.window = nil }
        func settle(_ delay: Double) { RunLoop.main.run(until: Date().addingTimeInterval(delay)) }
        settle(0.65)
        for (index, target) in ["jpg", "png", "webp", "jpg", "png", "webp"].enumerated() {
            model.target = target
            settle(0.15)
            let previous = model.completionID
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: 480, y: 28), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: index + 1, clickCount: 1, pressure: 1
                )!
                window.sendEvent(event)
                settle(0.04)
            }
            wait { !model.busy && model.completionID == previous + 1 }
            precondition(model.items.allSatisfy {
                $0.displayURL.pathExtension == target && FileManager.default.fileExists(atPath: $0.displayURL.path)
            })
            settle(0.24)
        }
        print("PASS repeated native Convert Again button clicks with two images")
    }

    static func main() throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "repeatSource")
        defer { defaults.set(previous, forKey: "repeatSource") }
        defaults.removeObject(forKey: "repeatSource")
        let model = Model()
        precondition(model.repeatSource == .original)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("sample.csv")
        let original = Data("name,value\na,1\n".utf8)
        try original.write(to: source)
        do {
            let queue = Model()
            let savedMode = defaults.object(forKey: "viewMode")
            defer { defaults.set(savedMode, forKey: "viewMode") }
            queue.viewMode = .icons
            let b = root.appendingPathComponent("b.csv")
            let c = root.appendingPathComponent("c.csv")
            for url in [b, c] { try original.write(to: url) }
            queue.add([source])
            queue.add([b, c])
            queue.selectedID = queue.items.last?.id
            queue.undoLastAdded()
            precondition(queue.items.map(\.url) == [source] && queue.selectedID == queue.items.first?.id)
            precondition(queue.poofBurst?.origins.count == 2)
            let burst = queue.poofBurst?.id
            queue.undoLastAdded()
            precondition(queue.items.isEmpty && queue.selectedID == nil && !queue.canUndoAddition)
            precondition(queue.poofBurst?.id != burst && queue.poofBurst?.origins.count == 1)
            queue.add([source])
            queue.add([b, c])
            queue.removeItem(queue.items[1].id)
            queue.undoLastAdded()
            precondition(queue.items.map(\.url) == [source] && queue.poofBurst?.origins.count == 1)
            queue.removeItem(queue.items[0].id)
            precondition(!queue.canUndoAddition)
            queue.viewMode = .list
            queue.add([source])
            precondition(queue.acceptDrop([b, c].map { NSItemProvider(contentsOf: $0)! }))
            wait { queue.items.count == 3 }
            precondition(queue.items.map(\.url) == [source, b, c])
            let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 532, height: 48))
            scroll.documentView = NSView(frame: CGRect(x: 0, y: 0, width: 532, height: 96))
            scroll.contentView.scroll(to: CGPoint(x: 0, y: 24))
            queue.queueScrollView = scroll
            queue.undoLastAdded()
            precondition(queue.items.map(\.url) == [source])
            precondition(queue.poofBurst?.origins.map(\.y) == [38, 62])
            print("PASS multi-provider drop order, single Undo and simulated list scrolling")
            for url in [source, b, c] { precondition((try? Data(contentsOf: url)) == original) }
            print("PASS batch Undo, rapid bursts, selection, removal pruning and original file safety")
        }
        model.start()
        precondition(!model.busy)
        model.add([source])
        let id = model.items[0].id
        model.target = "json"
        model.start()
        model.start()
        wait { !model.busy }
        let first = model.items[0].displayURL
        precondition(first.pathExtension == "json" && model.items[0].history.batches.count == 1)
        model.target = "md"
        model.start(only: id)
        wait { !model.busy }
        let second = model.items[0].displayURL
        precondition(second.pathExtension == "md")
        model.selectVersion(1, for: id)
        precondition(model.quickLookTargetURL == first)
        model.selectVersion(0, for: id)
        precondition(model.quickLookTargetURL == source)
        model.selectVersion(2, for: id)
        precondition(model.items[0].url == source)
        model.target = "png"
        model.start()
        precondition(!model.busy && model.items[0].displayURL == second)
        model.target = "json"
        model.start()
        model.cancellation?.cancel()
        wait { !model.busy }
        precondition(model.items[0].history.batches.count == 2)
        try fm.removeItem(at: source)
        model.start()
        wait { !model.busy }
        precondition(model.items[0].state == .failed && model.quickLookTargetURL == second)
        try original.write(to: source)
        model.add([source])
        precondition(model.items[0].id == id && model.items[0].history.batches.count == 2)
        model.start()
        wait { !model.busy }
        let third = model.items[0].displayURL
        precondition(third != first && third.pathExtension == "json")
        try fm.removeItem(at: third)
        model.verifyOutputExistence()
        wait { model.items[0].displayURL == second }
        try fm.removeItem(at: second)
        try fm.removeItem(at: first)
        model.verifyOutputExistence()
        wait { model.items[0].state == .ready }
        let unchanged = try Data(contentsOf: source)
        precondition(unchanged == original && model.items[0].displayURL == source)
        let extra = root.appendingPathComponent("second.tsv")
        try "a\tb".write(to: extra, atomically: false, encoding: .utf8)
        model.start()
        wait { !model.busy }
        model.add([extra])
        model.target = "md"
        model.start()
        wait { !model.busy }
        precondition(model.items[0].history.batches.count == 2 && model.items[1].state == .done)
        precondition(model.items.allSatisfy { $0.displayURL.pathExtension == "md" })
        let earlier = model.items.map(\.displayURL)
        model.target = "json"
        model.start()
        wait { !model.busy }
        precondition(model.completionCount == 2)
        precondition(model.items.allSatisfy { $0.displayURL.pathExtension == "json" })
        let repeated = model.items.map(\.displayURL)
        model.start()
        wait { !model.busy }
        precondition(Set(model.items.map(\.displayURL) + repeated + earlier).count == 6)
        precondition((earlier + repeated).allSatisfy { fm.fileExists(atPath: $0.path) })
        try fm.removeItem(at: model.items[1].displayURL)
        model.verifyOutputExistence()
        wait { model.items[1].displayURL == repeated[1] }
        model.target = "csv"
        model.start()
        wait { !model.busy }
        precondition(model.items.allSatisfy { $0.displayURL.pathExtension == "csv" && $0.displayURL != $0.url })
        print("PASS whole list, including completed rows, changed target, same target and deleted export")
        model.clearAll()
        precondition(model.items.isEmpty && fm.fileExists(atPath: source.path))
        model.add([source])
        model.target = "json"
        model.start()
        wait { !model.busy }
        let exported = model.items[0].displayURL
        try Data(#"[["name","value"],["latest","42"]]"#.utf8).write(to: exported)
        model.repeatSource = .latest
        precondition(Model().repeatSource == .latest)
        model.selectVersion(0, for: model.items[0].id)
        model.target = "tsv"
        model.start()
        wait { !model.busy }
        let fromLatest = try String(contentsOf: model.items[0].displayURL, encoding: .utf8)
        precondition(fromLatest.contains("latest"))
        model.repeatSource = .original
        model.start(only: model.items[0].id)
        wait { !model.busy }
        let fromOriginal = try String(contentsOf: model.items[0].displayURL, encoding: .utf8)
        precondition(fromOriginal.contains("a\t1") && !fromOriginal.contains("latest"))
        try fm.removeItem(at: source)
        model.target = "md"
        model.start()
        wait { !model.busy }
        precondition(model.items[0].state == .done && model.items[0].displayURL.pathExtension == "md")
        try original.write(to: source)
        precondition(model.choices.contains { $0.id == "rtf" })
        model.target = "rtf"
        precondition(model.activeFiles.first?.url.pathExtension == "md")
        model.repeatSource = .latest
        model.target = "json"
        precondition(model.activeFiles.first?.url == source)
        model.start()
        wait { !model.busy }
        precondition(model.items[0].state == .done)
        try fm.removeItem(at: model.items[0].displayURL)
        model.target = "tsv"
        model.start()
        wait { !model.busy }
        precondition(model.items[0].state == .done)
        model.clearAll()
        print("PASS preferred sources, persistence, browsing independence and bidirectional compatibility and deletion fallback")

        let fixture = URL(fileURLWithPath: "Assets/IconExports/otherform-iOS-Default-1024@1x.png")
        let images = ["one.png", "two.png"].map { root.appendingPathComponent($0) }
        for image in images { try fm.copyItem(at: fixture, to: image) }
        model.add(images)
        repeatButton(model)
        model.clearAll()
        model.add(images)
        model.target = Model.mergePDFTargetID
        model.start()
        wait { !model.busy }
        let merged = model.items[0].displayURL
        precondition(merged.pathExtension == "pdf" && model.items[1].displayURL == merged)
        precondition(model.activeFiles.map(\.url) == images)
        model.start()
        wait { !model.busy }
        let latest = model.items[0].displayURL
        precondition(latest != merged && model.items[1].displayURL == latest)
        try fm.removeItem(at: latest)
        model.verifyOutputExistence()
        wait { model.items.allSatisfy { $0.displayURL == merged } }
        model.removeItem(model.items[0].id)
        precondition(model.items.count == 1 && fm.fileExists(atPath: merged.path))
        model.clearAll()
        print("PASS repeated merge, shared deletion fallback and participant removal")

        // Regression: chained Prefer Latest Conversions keeps original stem without "(1) (1)" accumulation
        let chainSource = root.appendingPathComponent("chain.png")
        try fm.copyItem(at: fixture, to: chainSource)
        model.repeatSource = .latest
        model.add([chainSource])
        model.target = "png"
        model.start(); wait { !model.busy }
        let firstChain = model.items[0].displayURL
        precondition(firstChain.lastPathComponent == "chain (1).png")
        model.start(); wait { !model.busy }
        let secondChain = model.items[0].displayURL
        precondition(secondChain.lastPathComponent == "chain (2).png")
        model.start(); wait { !model.busy }
        let thirdChain = model.items[0].displayURL
        precondition(thirdChain.lastPathComponent == "chain (3).png")

        // Regression: deleted viewed version resolves consistently to surviving version before original
        try fm.removeItem(at: thirdChain)
        let resolved = model.resolvedActionURLs(for: model.items[0].id)
        precondition(resolved == [secondChain] && model.quickLookTargetURL == secondChain)

        // Regression: reused filename gets a distinct Batch.id so stale thumbnails cannot be reused
        let previousBatchID = model.items[0].history.batches.last?.id
        model.verifyOutputExistence()
        wait { model.items[0].displayURL == secondChain }
        model.start(); wait { !model.busy }
        precondition(model.items[0].displayURL == thirdChain)
        precondition(model.items[0].history.batches.last?.id != previousBatchID)
        // Regression: delayed 5th preview arriving while viewing Original (selection == 0) must not crash
        var previewItem = QueueItem(url: chainSource)
        let dummyImage = NSImage(size: NSSize(width: 16, height: 16))
        for idx in 1...5 {
            previewItem.history.record([root.appendingPathComponent("p\(idx).png")], bytes: 100)
        }
        previewItem.history.select(0)
        for batch in previewItem.history.batches {
            previewItem.setPreview(dummyImage, for: batch.id)
        }
        precondition(previewItem.previews.count <= 4)

        model.clearAll()
        print("PASS chained naming, deleted-version resolution, and batch-scoped thumbnail identity")

        // Regression: tool update checks must return immediately on the main thread (never block UI/LogoPulse)
        DependencyManager.clearVersionCache()
        let callStart = CFAbsoluteTimeGetCurrent()
        DependencyManager.checkForAllToolUpdates { _ in }
        let callElapsed = CFAbsoluteTimeGetCurrent() - callStart
        precondition(callElapsed < 0.05, "checkForAllToolUpdates blocked main thread for \(callElapsed)s")

        // Regression: inspect() captures tool versions in parallel and warms the version cache
        let inspected = DependencyManager.inspect()
        precondition(inspected.hasFFmpeg && inspected.ffmpegVersion != nil)
        precondition(inspected.hasWebP && inspected.webpVersion != nil)
        let cacheStart = CFAbsoluteTimeGetCurrent()
        let cachedFFmpeg = DependencyManager.ffmpegVersion()
        let cachedWebP = DependencyManager.webpVersion()
        let cacheElapsed = CFAbsoluteTimeGetCurrent() - cacheStart
        precondition(cachedFFmpeg == inspected.ffmpegVersion && cachedWebP == inspected.webpVersion)
        precondition(cacheElapsed < 0.05, "cached version lookup took \(cacheElapsed)s")
        print("PASS non-blocking tool update check and parallel version cache")

        // Regression: queue-native web link lifecycle (add, dedupe, mixed state, remove, in-place transition)
        let webURL = URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!
        model.addLink(webURL)
        precondition(model.items.count == 1 && model.hasPendingLinks && model.pendingLinkCount == 1 && !model.hasLocalFiles)
        precondition(model.choices.isEmpty && model.resolvedActionURLs(for: model.items[0].id).isEmpty)
        model.addLink(webURL)
        precondition(model.items.count == 1)
        let linkID = model.items[0].id

        let localSample = root.appendingPathComponent("mixed.png")
        try fm.copyItem(at: fixture, to: localSample)
        model.add([localSample])
        precondition(model.items.count == 2 && model.hasPendingLinks && model.hasLocalFiles && model.choices.isEmpty)

        model.removeItem(linkID)
        precondition(model.items.count == 1 && !model.hasPendingLinks && model.hasLocalFiles && !model.choices.isEmpty)

        model.addLink(webURL)
        let secondLinkID = model.items.last!.id
        precondition(model.hasPendingLinks && model.choices.isEmpty)
        let downloadedCopy = root.appendingPathComponent("downloaded.png")
        try fm.copyItem(at: fixture, to: downloadedCopy)
        model.completeLinkDownload(for: secondLinkID, files: [downloadedCopy])
        model.refreshChoices()
        precondition(model.items.count == 2 && !model.hasPendingLinks && model.hasLocalFiles)
        precondition(model.items.last!.id == secondLinkID && model.items.last!.url == downloadedCopy && !model.items.last!.isPendingLink)
        precondition(!model.choices.isEmpty)
        model.clearAll()
        print("PASS queue-native links: dedupe, mixed state, removal and in-place transition")

        // Regression: Enter while loading metadata arms autoStartAfterLoad and auto-starts when loading finishes
        let autoSource = root.appendingPathComponent("autostart.csv")
        try original.write(to: autoSource)
        model.add([autoSource])
        model.target = "json"
        model.items[0].isLoadingMetadata = true
        model.triggerPrimaryAction()
        precondition(model.autoStartAfterLoad && !model.busy)
        model.items[0].isLoadingMetadata = false
        model.maybeRunAutoStart()
        precondition(!model.autoStartAfterLoad && model.busy)
        wait { !model.busy }
        precondition(model.items[0].state == .done && model.items[0].displayURL.pathExtension == "json")

        // Regression: Hold-Escape poof clear populates poofBurst origins, clears queue, and resets hold/auto-start
        model.clearHoldProgress = 1.0
        model.autoStartAfterLoad = true
        model.triggerPoofClearAll()
        precondition(model.items.isEmpty && model.clearHoldProgress == 0 && !model.autoStartAfterLoad)
        precondition(model.poofBurst != nil && model.poofBurst!.origins.count == 1)
        model.poofBurst = nil
        print("PASS auto-start after load and hold-Escape poof clear")

        // Regression: Cmd+Z after armed autoStartAfterLoad clears autoStartAfterLoad (even with remaining files)
        // and emptying via undoLastAdded() resets limitText/losslessWebP/allowResize
        model.add([autoSource])
        model.limitText = "10"
        model.losslessWebP = true
        model.allowResize = true
        model.addLink(webURL)
        model.triggerPrimaryAction()
        precondition(model.autoStartAfterLoad)
        model.undoLastAdded()
        precondition(model.items.count == 1 && !model.hasPendingLinks && !model.autoStartAfterLoad)
        model.undoLastAdded()
        precondition(model.items.isEmpty && model.limitText.isEmpty && !model.losslessWebP && !model.allowResize)
        model.poofBurst = nil

        // Regression: short-screen fileViewportHeight shrinks cleanly down to 76pt floor without overflowing
        model.add([localSample])
        let shortViewport = model.fileViewportHeight(forVisibleHeight: 560)
        precondition(shortViewport >= 76 && shortViewport < 300)
        model.clearAll()
        print("PASS undo autoStartAfterLoad/option reset and short-screen viewport clamping")

        print("PASS queue repeat, validation, cancellation, failure, browsing, deletion, mixed queue and clear")
    }
}
