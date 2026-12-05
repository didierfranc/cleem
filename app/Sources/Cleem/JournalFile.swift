import Foundation
import os

/// Copies the log to ~/Library/Logs/Cleem/journal.log (macOS) or Documents/Logs (iOS)
/// and to the system log (subsystem: the app's bundle identifier).
final class JournalFile: @unchecked Sendable {
    static let shared = JournalFile()

    let url: URL
    private let handle: FileHandle?
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "dev.cleem.app", category: "ble")
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private init() {
        #if os(macOS)
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Cleem")
        #else
        // iOS: the app's Documents folder (visible in Files if enabled).
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs")
        #endif
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("journal.log")
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
        write(line: "=== Cleem started ===")
    }

    func write(_ entry: LogEntry) {
        var line = "\(formatter.string(from: entry.date)) \(entry.kind.rawValue) \(entry.text)"
        if let hex = entry.hex { line += "  | hex: \(hex)" }
        write(line: line)
        logger.log("\(entry.kind.rawValue, privacy: .public) \(entry.text, privacy: .public)")
    }

    private func write(line: String) {
        handle?.write(Data((line + "\n").utf8))
    }
}
