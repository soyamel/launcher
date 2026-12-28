import Foundation

// Read JSONL backwards from a fixed end offset. Keep one block and, only for
// a line crossing a block boundary, the part we still need to reconstruct.
struct RecentLines: IteratorProtocol {
    private let file: FileHandle
    private let floor: UInt64
    private var offset: UInt64
    private var block = Data()
    private var cursor = 0

    init(file: FileHandle, end: UInt64, budget: UInt64) {
        self.file = file
        offset = end
        floor = end - min(end, budget)
    }

    mutating func next() -> Data? {
        var suffix = Data()
        var oversized = false
        while cursor > 0 || offset > floor {
            if cursor == 0 {
                let count = Int(min(65_536, offset - floor))
                offset -= UInt64(count)
                do {
                    try file.seek(toOffset: offset)
                    guard let data = try file.read(upToCount: count), data.count == count else { return nil }
                    block = data
                    cursor = count
                } catch { return nil }
            }
            let newline = block.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                bytes[..<cursor].lastIndex(of: 10)
            }
            let start = newline.map { $0 + 1 } ?? 0
            let part = block[start..<cursor]
            cursor = newline ?? 0
            if part.count + suffix.count >= 512_000 { oversized = true }
            if oversized {
                // Discard the whole event, even when it spans many blocks.
                if newline != nil { oversized = false; suffix = Data() }
                continue
            }
            if newline == nil && offset > floor {
                suffix.insert(contentsOf: part, at: 0)
                continue
            }
            if !suffix.isEmpty { return part + suffix }
            if !part.isEmpty { return part }
        }
        return nil
    }
}
