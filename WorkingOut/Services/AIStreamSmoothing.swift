import Foundation

enum AIStreamSmoothing {
    static func appendableDelta(previous: String, current: String) -> String {
        guard !current.isEmpty else { return "" }
        guard !previous.isEmpty else { return current }

        // The stream consumers are append-only. If a snapshot backtracks or
        // revises already-rendered text, there is no safe delta to append.
        // Waiting for a later monotonic snapshot avoids output such as
        // "Take 3 sets4 sets".
        guard current.hasPrefix(previous) else { return "" }
        return String(current.dropFirst(previous.count))
    }

    static func wordChunked(_ text: String, maxChunkChars: Int = 42) -> [String] {
        guard !text.isEmpty else { return [] }
        let chunkLimit = max(8, maxChunkChars)

        var chunks: [String] = []
        var buffer = ""

        func flush() {
            guard !buffer.isEmpty else { return }
            chunks.append(buffer)
            buffer.removeAll(keepingCapacity: true)
        }

        for character in text {
            buffer.append(character)

            if character == "\n" {
                flush()
                continue
            }

            if buffer.count < chunkLimit {
                continue
            }

            if character.isWhitespace || ",.;:!?".contains(character) {
                flush()
                continue
            }

            if let splitIndex = buffer.lastIndex(where: { $0.isWhitespace }) {
                let cut = buffer.index(after: splitIndex)
                let head = String(buffer[..<cut])
                let tail = String(buffer[cut...])
                chunks.append(head)
                buffer = tail
            } else {
                flush()
            }
        }

        flush()
        return chunks
    }
}
