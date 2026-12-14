import Foundation

/// Session-only. Index zero always means the immutable queue source.
struct OutputHistory: Equatable {
    struct Batch: Equatable {
        let id: UUID
        var files: [URL]
        var bytes: Int64
        let reusable: Bool

        init(id: UUID = UUID(), files: [URL], bytes: Int64, reusable: Bool) {
            self.id = id
            self.files = files
            self.bytes = bytes
            self.reusable = reusable
        }
    }

    private(set) var batches: [Batch] = []
    private(set) var selection = 0
    var current: Batch? { selection == 0 ? nil : batches[selection - 1] }

    mutating func select(_ index: Int) {
        guard (0...batches.count).contains(index) else { return }
        selection = index
    }

    mutating func record(_ files: [URL], bytes: Int64, merged: Bool = false) {
        guard !files.isEmpty else { return }
        // An export can reuse a deleted filename before the next Finder check.
        let newPaths = Set(files)
        for index in batches.indices.reversed() {
            batches[index].files.removeAll { newPaths.contains($0) }
            if batches[index].files.isEmpty { batches.remove(at: index) }
        }
        batches.append(Batch(files: files, bytes: bytes, reusable: files.count == 1 && !merged))
        if batches.count > 12 { batches.removeFirst() }
        selection = batches.count
    }

    /// Run on a worker. Retain temporarily inaccessible files and prune only confirmed deletions.
    func checked() -> OutputHistory {
        var result = OutputHistory()
        var selected: Int?
        for (index, batch) in batches.enumerated() {
            var bytes: Int64 = 0
            var unknown = false
            let remaining = batch.files.filter { url in
                do {
                    let values = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
                    if values.isDirectory == true { return false }
                    bytes += Int64(values.fileSize ?? 0)
                    return true
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                    return false
                } catch {
                    unknown = true
                    return true
                }
            }
            guard !remaining.isEmpty else { continue }
            result.batches.append(Batch(id: batch.id, files: remaining, bytes: unknown ? batch.bytes : bytes, reusable: batch.reusable))
            result.selection = result.batches.count
            if selection == index + 1 { selected = result.selection }
        }
        if selection == 0 { result.select(0) }
        else if let selected { result.select(selected) }
        return result
    }
}
