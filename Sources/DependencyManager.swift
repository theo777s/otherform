import Foundation

struct ToolStatus: Equatable {
    let hasFFmpeg: Bool
    let hasFFprobe: Bool
    let hasWebP: Bool
    var allReady: Bool { hasFFmpeg && hasFFprobe && hasWebP }
    var missingNames: [String] {
        var names: [String] = []
        if !hasFFmpeg || !hasFFprobe { names.append("FFmpeg") }
        if !hasWebP { names.append("WebP") }
        return names
    }
}

enum DependencyManager {
    static func inspect() -> ToolStatus {
        func works(_ name: String) -> Bool {
            guard let tool = Engine.tool(name) else { return false }
            let process = Process()
            process.executableURL = tool
            process.arguments = ["-version"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let done = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in done.signal() }
            do { try process.run() } catch { return false }
            guard done.wait(timeout: .now() + 5) == .success else {
                if process.isRunning { process.terminate() }
                return false
            }
            return process.terminationStatus == 0
        }
        let names = ["ffmpeg", "ffprobe", "cwebp", "dwebp"]
        var results = [Bool](repeating: false, count: names.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: names.count) { index in
            let ok = works(names[index])
            lock.lock()
            results[index] = ok
            lock.unlock()
        }

        return ToolStatus(
            hasFFmpeg: results[0],
            hasFFprobe: results[1],
            hasWebP: results[2] && results[3]
        )
    }
}
