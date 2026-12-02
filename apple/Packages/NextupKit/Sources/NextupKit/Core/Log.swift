import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// A plain-text log in `Documents/Logs`, which the Files app shows under On My iPhone → Nextup.
/// `nextup.log` holds only the current run: each launch starts it empty, after moving the last
/// run to `nextup-previous.log` (so a crash's backtrace survives the relaunch). Crashes (signals and Objective-C exceptions) are written
/// to the same file with a backtrace before the app goes down.
///
/// Never log a full URL: addon and debrid links carry account keys. Use `Log.redact(_:)`.
public enum Log {
    public static var folder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Logs", isDirectory: true)
    }

    /// The file being written for this run, once `start()` has run.
    public static var currentFile: URL? { writer.file }

    /// Opens today's file, writes a header and installs the crash handlers. Call once at launch.
    public static func start(header: String) {
        writer.open()
        write("— Nextup started · \(header)")
        installCrashHandlers()
    }

    public static func info(_ message: String, _ category: String = "app") {
        write("[\(category)] \(message)")
    }

    public static func error(_ message: String, _ category: String = "app") {
        write("[\(category)] ERROR \(message)")
    }

    /// `https://host/…/file.mkv` without the path segments in between or the query, where keys live.
    public static func redact(_ url: URL?) -> String {
        guard let url else { return "-" }
        if url.isFileURL { return "file …/\(url.lastPathComponent)" }
        let last = url.pathComponents.count > 2 ? "/…/" + url.lastPathComponent : url.path
        return "\(url.scheme ?? "?")://\(url.host ?? "?")\(last)"
    }

    /// Error text with the NSError domain and code, and any underlying error, which AVFoundation hides.
    public static func describe(_ error: Error?) -> String {
        guard let error else { return "-" }
        let ns = error as NSError
        var text = "\(ns.localizedDescription) (\(ns.domain) \(ns.code))"
        if let reason = ns.localizedFailureReason { text += " reason: \(reason)" }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            text += " ← \(underlying.localizedDescription) (\(underlying.domain) \(underlying.code))"
        }
        return text
    }

    private static func write(_ line: String) {
        writer.append("\(timestamp()) \(line)\n")
    }

    private static func timestamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f.string(from: Date())
    }

    private static let writer = Writer()

    private final class Writer: @unchecked Sendable {
        private let lock = NSLock()
        private var handle: FileHandle?
        private(set) var file: URL?

        func open() {
            lock.lock(); defer { lock.unlock() }
            guard handle == nil else { return }
            let fm = FileManager.default
            try? fm.createDirectory(at: Log.folder, withIntermediateDirectories: true)
            let url = Log.folder.appendingPathComponent("nextup.log")
            let previous = Log.folder.appendingPathComponent("nextup-previous.log")
            if fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: previous)
                try? fm.moveItem(at: url, to: previous)
            }
            fm.createFile(atPath: url.path, contents: nil)
            handle = try? FileHandle(forWritingTo: url)
            file = url
            crashFD = handle?.fileDescriptor ?? -1
            prune()
        }

        func append(_ text: String) {
            lock.lock(); defer { lock.unlock() }
            if handle == nil { return }
            try? handle?.write(contentsOf: Data(text.utf8))
        }

        private func prune() {
            let files = (try? FileManager.default.contentsOfDirectory(at: Log.folder, includingPropertiesForKeys: nil)) ?? []
            // Older daily files from before one-file-per-run.
            let keep: Set<String> = ["nextup.log", "nextup-previous.log"]
            for old in files where old.pathExtension == "log" && !keep.contains(old.lastPathComponent) {
                try? FileManager.default.removeItem(at: old)
            }
            let reports = files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
            for old in reports.dropFirst(10) { try? FileManager.default.removeItem(at: old) }
        }
    }

    // MARK: Crashes

    private static func installCrashHandlers() {
        NSSetUncaughtExceptionHandler { exception in
            let stack = exception.callStackSymbols.joined(separator: "\n")
            Log.writer.append("\n*** CRASH: uncaught exception \(exception.name.rawValue): \(exception.reason ?? "")\n\(stack)\n")
        }
        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE] {
            signal(sig, crashSignalHandler)
        }
    }
}

/// File descriptor of today's log, for the signal handler (which may only make async-signal-safe calls).
nonisolated(unsafe) private var crashFD: Int32 = -1

private func crashSignalHandler(_ sig: Int32) {
    if crashFD >= 0 {
        let name: StaticString
        switch sig {
        case SIGABRT: name = "\n*** CRASH: SIGABRT (abort, often a Swift runtime error such as a force unwrap or index out of range)\n"
        case SIGSEGV: name = "\n*** CRASH: SIGSEGV (bad memory access)\n"
        case SIGBUS: name = "\n*** CRASH: SIGBUS (bad memory access)\n"
        case SIGILL: name = "\n*** CRASH: SIGILL\n"
        case SIGTRAP: name = "\n*** CRASH: SIGTRAP (Swift runtime trap: force unwrap of nil, array index out of range, overflow…)\n"
        default: name = "\n*** CRASH: fatal signal\n"
        }
        _ = name.withUTF8Buffer { Darwin.write(crashFD, $0.baseAddress, $0.count) }
        var frames = [UnsafeMutableRawPointer?](repeating: nil, count: 64)
        let count = backtrace(&frames, 64)
        backtrace_symbols_fd(&frames, count, crashFD)
    }
    signal(sig, SIG_DFL)
    raise(sig)
}
