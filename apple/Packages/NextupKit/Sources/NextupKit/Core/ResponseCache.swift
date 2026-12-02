import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Answers from metadata services kept in memory and on disk, so screens opening again (or another
/// screen asking for the same thing) don't fetch it again. Each caller decides how long an answer
/// stays fresh. Requests already on their way are shared, and when the network fails a stale copy
/// is better than nothing.
public actor ResponseCache {
    public static let shared = ResponseCache()

    struct Entry { let data: Data; let at: Date }

    private var memory: [String: Entry] = [:]
    private var order: [String] = []
    private var inFlight: [String: Task<Data, Error>] = [:]
    private let directory: URL?
    private let memoryLimit = 400

    public init(directory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("Responses", isDirectory: true)) {
        self.directory = directory
        if let directory { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    }

    public static func key(_ parts: String...) -> String {
        let joined = parts.joined(separator: "|")
        #if canImport(CryptoKit)
        return SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
        #else
        return String(format: "%016llx", ChannelSchedule.stableHash(joined))
        #endif
    }

    private func entry(_ key: String) -> Entry? {
        if let hit = memory[key] { return hit }
        guard let file = directory?.appendingPathComponent(key),
              let data = try? Data(contentsOf: file),
              let at = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else { return nil }
        let entry = Entry(data: data, at: at)
        remember(key, entry)
        return entry
    }

    private func remember(_ key: String, _ entry: Entry) {
        if memory.updateValue(entry, forKey: key) == nil { order.append(key) }
        if order.count > memoryLimit { memory[order.removeFirst()] = nil }
    }

    func store(_ key: String, _ data: Data) {
        let entry = Entry(data: data, at: Date())
        remember(key, entry)
        if let file = directory?.appendingPathComponent(key) { try? data.write(to: file, options: .atomic) }
    }

    /// Fresh data from the cache, else `fetch` (shared with anyone already asking), else stale data.
    public func data(_ key: String, maxAge: TimeInterval, fetch: @escaping @Sendable () async throws -> Data) async throws -> Data {
        let cached = entry(key)
        if let cached, Date().timeIntervalSince(cached.at) < maxAge { return cached.data }
        let task: Task<Data, Error>
        if let running = inFlight[key] {
            task = running
        } else {
            task = Task { try await fetch() }
            inFlight[key] = task
        }
        do {
            let data = try await task.value
            inFlight[key] = nil
            store(key, data)
            return data
        } catch {
            inFlight[key] = nil
            if let cached, !(error is CancellationError) { return cached.data }
            throw error
        }
    }

    public func remove(_ key: String) {
        memory[key] = nil
        if let file = directory?.appendingPathComponent(key) { try? FileManager.default.removeItem(at: file) }
    }

    /// Everything, for Settings → Clear Cache.
    public func clear() {
        memory = [:]
        order = []
        if let directory {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    public func size() -> Int64 {
        guard let directory, let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}
