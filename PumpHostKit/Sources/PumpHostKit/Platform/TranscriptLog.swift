import Foundation
import os

/// An `os_log` sink for the host transcript.
///
/// Apps that collect `OSLogStore` entries per subsystem — Trio does, keyed by
/// pump plugin identifier — get the transcript in their exported log for free.
/// Nothing here is private data: the host redacts before it hands a line over.
public enum TranscriptLog {
    public static func sink(subsystem: String, category: String = "transcript") -> @Sendable (String) -> Void {
        let logger = os.Logger(subsystem: subsystem, category: category)
        return { line in logger.log("\(line, privacy: .public)") }
    }
}

public extension TranscriptLog {
    /// A plain-text sink, for the lines that must survive a flow the app has
    /// not wired a logger into yet — setup and pairing, above all.
    ///
    /// Appends with a timestamp and never blocks the caller for long: one
    /// serial queue, one file handle. The host redacts before it gets here.
    static func fileSink(at url: URL) -> @Sendable (String) -> Void {
        let queue = DispatchQueue(label: "PumpHostKit.transcript", qos: .utility)
        return { line in
            queue.async {
                let text = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
                guard let bytes = text.data(using: .utf8) else { return }
                try? FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                if let handle = try? FileHandle(forWritingTo: url) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: bytes)
                } else {
                    try? bytes.write(to: url)
                }
            }
        }
    }
}
