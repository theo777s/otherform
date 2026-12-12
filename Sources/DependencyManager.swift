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
        let ff = works("ffmpeg")
        let fp = works("ffprobe")
        let cw = works("cwebp")
        let dw = works("dwebp")

        return ToolStatus(
            hasFFmpeg: ff,
            hasFFprobe: fp,
            hasWebP: cw && dw
        )
    }
}
