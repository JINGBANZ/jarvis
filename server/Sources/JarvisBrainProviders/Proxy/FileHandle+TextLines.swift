import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

extension FileHandle {
    /// Linux has no `FileHandle.bytes`, and its `readabilityHandler` can miss the end of a pipe, so
    /// this reads on a thread of its own until the writer closes.
    var textLines: AsyncStream<String> {
        let (lines, output) = AsyncStream.makeStream(of: String.self)
        Thread.detachNewThread { [self] in
            var pending = Data()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while true {
                let count = readOnce(fileDescriptor, into: &buffer)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { break }
                pending.append(contentsOf: buffer[..<count])
                while let end = pending.firstIndex(of: UInt8(ascii: "\n")) {
                    output.yield(String(decoding: pending[..<end], as: UTF8.self))
                    pending.removeSubrange(...end)
                }
            }
            if !pending.isEmpty { output.yield(String(decoding: pending, as: UTF8.self)) }
            output.finish()
        }
        return lines
    }
}

// Inside `FileHandle`, `read` names its own method.
private func readOnce(_ descriptor: Int32, into buffer: inout [UInt8]) -> Int {
    read(descriptor, &buffer, buffer.count)
}
