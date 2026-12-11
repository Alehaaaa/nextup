import Foundation
import Observation
import NextupKit

/// One movie or episode saved to the device.
struct DownloadRecord: Codable, Identifiable, Hashable {
    enum State: String, Codable { case queued, downloading, paused, finished, failed }

    var item: MediaItem
    var season: Int?
    var episode: Int?
    var episodeTitle: String?
    var remoteURL: URL
    var filename: String
    var state: State = .queued
    var receivedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var error: String?
    var addedAt = Date()
    /// Session task while it runs (not meaningful across launches; re-matched by URL).
    var taskID: Int?

    /// Same key as playback, so resume positions are shared with streaming.
    var id: String { item.playbackKey(season: season, episode: episode) }

    var fraction: Double { totalBytes > 0 ? Double(receivedBytes) / Double(totalBytes) : 0 }

    var episodeCode: String? {
        guard let season, let episode else { return nil }
        return Episode.formatCode(season: season, episode: episode)
    }

    var displayTitle: String {
        guard let season, let episode else { return item.title }
        return Episode.formatLine(season: season, episode: episode, title: episodeTitle)
    }
}

/// A show that keeps its next few episodes on the device (set on the show's page).
struct AutoDownloadRule: Codable, Hashable, Identifiable {
    var item: MediaItem
    var count: Int
    var id: String { item.id }
}

/// Background downloads with `URLSession`: they keep going when the app is in the background or
/// closed, and finished files play offline with the system player.
@MainActor
@Observable
final class DownloadManager {
    static let sessionIdentifier = "com.alehaaaa.nextup.downloads"

    private(set) var records: [DownloadRecord] = []
    @ObservationIgnored private let defaults: DefaultsStore
    @ObservationIgnored private var session: URLSession!
    @ObservationIgnored private let delegate = DownloadDelegate()
    @ObservationIgnored private var resumeData: [String: Data] = [:]
    @ObservationIgnored var backgroundCompletion: (() -> Void)?
    /// Set from Settings → Downloads; applied per request, so running downloads keep their setting.
    @ObservationIgnored var allowsCellular = true
    private let key = "nextup.downloads.v1"
    private let autoKey = "nextup.downloads.auto.v1"
    /// Shows that keep their next episodes downloaded, by title id.
    private(set) var autoRules: [String: AutoDownloadRule] = [:]
    /// Called for every new download, so the app can keep the title's page for offline use.
    @ObservationIgnored var onStart: (@MainActor (DownloadRecord) -> Void)?
    /// Called (after a short pause) when files appear in or vanish from the Downloads folder.
    @ObservationIgnored var onFolderChange: (@MainActor () -> Void)?
    @ObservationIgnored private var folderWatcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var folderChangeTask: Task<Void, Never>?
    /// Untracked files that are copies of a download already on the device; not matched again.
    @ObservationIgnored private(set) var duplicateFiles: Set<String> = []

    init(defaults: DefaultsStore) {
        self.defaults = defaults
        records = defaults.load([DownloadRecord].self, key: key) ?? []
        autoRules = defaults.load([String: AutoDownloadRule].self, key: autoKey) ?? [:]
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.allowsCellularAccess = true
        delegate.manager = self
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        reconcile()
        watchFolder()
    }

    // MARK: Folder sync

    /// Video files in the Downloads folder that no download knows: copied in with the Files app
    /// (or Finder), or renamed there.
    func untrackedFiles() -> [URL] {
        let known = Set(records.map(\.filename))
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.fileSizeKey],
                                                                 options: [.skipsHiddenFiles])) ?? []
        return files.filter {
            let name = $0.lastPathComponent
            return FilePicker.isVideo(name) && !known.contains(name) && !duplicateFiles.contains(name)
        }
    }

    /// Adds a file found in the folder as a finished download. A file whose download is already
    /// tracked takes over that download when its own file is gone (it was renamed).
    func adopt(file: URL, item: MediaItem, season: Int?, episode: Int?, episodeTitle: String? = nil) {
        let name = file.lastPathComponent
        let values = try? file.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
        let size = Int64(values?.fileSize ?? 0)
        var record = DownloadRecord(item: item, season: season, episode: episode, episodeTitle: episodeTitle,
                                    remoteURL: file, filename: name)
        record.state = .finished
        record.receivedBytes = size
        record.totalBytes = size
        record.addedAt = values?.creationDate ?? Date()
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            let existing = records[index]
            let existingFile = Self.folder.appendingPathComponent(existing.filename)
            guard existing.state == .finished, !FileManager.default.fileExists(atPath: existingFile.path) else {
                duplicateFiles.insert(name)
                return
            }
            records[index].filename = name
            records[index].totalBytes = size
            records[index].receivedBytes = size
        } else {
            records.insert(record, at: 0)
        }
        save()
    }

    /// Drops finished downloads whose file was deleted by hand, and keeps sizes in step with the
    /// files. Returns how many downloads were dropped.
    @discardableResult
    func refreshFromFolder() -> Int {
        var dropped = 0
        var changed = false
        for record in records where record.state == .finished {
            let url = Self.folder.appendingPathComponent(record.filename)
            guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else {
                resumeData[record.id] = nil
                records.removeAll { $0.id == record.id }
                dropped += 1
                changed = true
                continue
            }
            if Int64(size) != record.totalBytes {
                update(record.id, persist: false) { $0.totalBytes = Int64(size); $0.receivedBytes = Int64(size) }
                changed = true
            }
        }
        let present = Set((try? FileManager.default.contentsOfDirectory(atPath: Self.folder.path)) ?? [])
        duplicateFiles.formIntersection(present)
        if changed { save() }
        return dropped
    }

    /// Watches the folder itself, so files added or removed while the app is open show up at once.
    private func watchFolder() {
        let descriptor = open(Self.folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.folderChanged() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        folderWatcher = source
    }

    private func folderChanged() {
        // A copy into the folder fires many events; wait until it settles.
        folderChangeTask?.cancel()
        folderChangeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.onFolderChange?()
        }
    }

    // MARK: Queries

    func record(for id: String) -> DownloadRecord? { records.first { $0.id == id } }

    func localURL(for id: String) -> URL? {
        guard let record = record(for: id), record.state == .finished else { return nil }
        let url = Self.folder.appendingPathComponent(record.filename)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func downloadedEpisodes(of item: MediaItem) -> [DownloadRecord] {
        records.filter { $0.item.id == item.id && $0.season != nil }
    }

    /// Titles with at least one finished file, newest first, for the offline library.
    var library: [DownloadRecord] {
        var seen = Set<String>()
        return records
            .filter { $0.state == .finished }
            .sorted { $0.addedAt > $1.addedAt }
            .filter { seen.insert($0.item.id).inserted }
    }

    var active: [DownloadRecord] { records.filter { $0.state != .finished } }

    // MARK: Actions

    func start(url: URL, item: MediaItem, season: Int?, episode: Int?, episodeTitle: String?, filename: String?) {
        var record = DownloadRecord(item: item, season: season, episode: episode, episodeTitle: episodeTitle,
                                    remoteURL: url, filename: Self.safeFilename(for: item, season: season, episode: episode,
                                                                              original: filename ?? url.lastPathComponent))
        if let existing = records.firstIndex(where: { $0.id == record.id }) {
            if records[existing].state == .finished { return }
            cancelTask(records[existing])
            records.remove(at: existing)
        }
        let task = session.downloadTask(with: request(for: url))
        task.taskDescription = record.id
        record.taskID = task.taskIdentifier
        record.state = .downloading
        records.insert(record, at: 0)
        save()
        task.resume()
        onStart?(record)
    }

    // MARK: Auto-download

    /// How many upcoming episodes this show keeps downloaded; 0 when it doesn't.
    func autoDownloadCount(for id: String) -> Int { autoRules[id]?.count ?? 0 }

    func setAutoDownload(_ item: MediaItem, count: Int) {
        if count > 0 { autoRules[item.id] = AutoDownloadRule(item: item, count: count) } else { autoRules[item.id] = nil }
        defaults.save(autoRules, key: autoKey)
    }

    func pause(_ id: String) {
        guard let record = record(for: id) else { return }
        session.getAllTasks { tasks in
            guard let task = tasks.first(where: { $0.taskDescription == id }) as? URLSessionDownloadTask else { return }
            task.cancel { data in
                Task { @MainActor in
                    self.resumeData[id] = data
                    self.update(id) { $0.state = .paused }
                }
            }
        }
        _ = record
    }

    func resume(_ id: String) {
        guard let record = record(for: id) else { return }
        let task: URLSessionDownloadTask
        if let data = resumeData.removeValue(forKey: id) {
            task = session.downloadTask(withResumeData: data)
        } else {
            task = session.downloadTask(with: request(for: record.remoteURL))
        }
        task.taskDescription = id
        update(id) { $0.state = .downloading; $0.error = nil; $0.taskID = task.taskIdentifier }
        task.resume()
    }

    func delete(_ id: String) {
        guard let record = record(for: id) else { return }
        cancelTask(record)
        try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(record.filename))
        resumeData[id] = nil
        records.removeAll { $0.id == id }
        save()
    }

    func deleteAll(of item: MediaItem) {
        for record in records where record.item.id == item.id { delete(record.id) }
    }

    private func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.allowsCellularAccess = allowsCellular
        request.allowsExpensiveNetworkAccess = allowsCellular
        return request
    }

    /// Space the finished files take.
    var usedBytes: Int64 {
        records.filter { $0.state == .finished }.reduce(0) { $0 + max($1.totalBytes, $1.receivedBytes) }
    }

    /// Free space on the device, for the Downloads footer.
    static var availableBytes: Int64? {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    func isQueued(_ id: String) -> Bool { record(for: id) != nil }

    // MARK: Delegate callbacks

    fileprivate func progress(id: String, received: Int64, total: Int64) {
        update(id, persist: false) {
            $0.receivedBytes = received
            if total > 0 { $0.totalBytes = total }
            $0.state = .downloading
        }
    }

    fileprivate func finished(id: String, file: URL) {
        guard let record = record(for: id) else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        let destination = Self.folder.appendingPathComponent(record.filename)
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: file, to: destination)
            update(id) { $0.state = .finished; $0.receivedBytes = max($0.receivedBytes, $0.totalBytes) }
        } catch {
            update(id) { $0.state = .failed; $0.error = error.localizedDescription }
        }
    }

    fileprivate func failed(id: String, error: Error, resumeData data: Data?) {
        if (error as NSError).code == NSURLErrorCancelled, record(for: id)?.state == .paused { return }
        if let data { resumeData[id] = data }
        update(id) { $0.state = .failed; $0.error = error.localizedDescription }
    }

    fileprivate func sessionFinishedEvents() {
        backgroundCompletion?()
        backgroundCompletion = nil
    }

    // MARK: Plumbing

    /// Documents/Downloads: on iPhone and iPad it shows in the Files app (On My iPhone → Nextup →
    /// Downloads), so files can be copied in or deleted there and the app follows.
    static let folder: URL = {
        let fm = FileManager.default
        let url = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Downloads", isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        // Earlier versions kept downloads out of sight in Application Support: move them over once.
        let old = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Downloads", isDirectory: true)
        if let leftovers = try? fm.contentsOfDirectory(at: old, includingPropertiesForKeys: nil) {
            for file in leftovers where !fm.fileExists(atPath: url.appendingPathComponent(file.lastPathComponent).path) {
                try? fm.moveItem(at: file, to: url.appendingPathComponent(file.lastPathComponent))
            }
            if (try? fm.contentsOfDirectory(atPath: old.path))?.isEmpty == true { try? fm.removeItem(at: old) }
        }
        // Re-creatable from the user's services, so keep it out of iCloud backups.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
        return url
    }()

    static func safeFilename(for item: MediaItem, season: Int?, episode: Int?, original: String) -> String {
        let ext = (original as NSString).pathExtension.isEmpty ? "mp4" : (original as NSString).pathExtension
        var base = item.title
        if let season, let episode { base += " " + Episode.formatCode(season: season, episode: episode) }
        let cleaned = base.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: " ")
        return "\(cleaned).\(ext)"
    }

    private func update(_ id: String, persist: Bool = true, _ change: (inout DownloadRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        change(&records[index])
        if persist { save() }
    }

    private func save() { defaults.save(records, key: key) }

    private func cancelTask(_ record: DownloadRecord) {
        let id = record.id
        session.getAllTasks { tasks in tasks.filter { $0.taskDescription == id }.forEach { $0.cancel() } }
    }

    /// After a relaunch: tasks still running in the session keep their records "downloading";
    /// records that lost their task become paused so the user can resume them.
    private func reconcile() {
        session.getAllTasks { tasks in
            let running = Set(tasks.compactMap(\.taskDescription))
            Task { @MainActor in
                for record in self.records where record.state == .downloading && !running.contains(record.id) {
                    self.update(record.id) { $0.state = .paused }
                }
            }
        }
    }
}

/// URLSession calls back on its own queue; everything is forwarded to the main actor.
private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    weak var manager: DownloadManager?

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription else { return }
        Task { @MainActor [weak manager] in
            manager?.progress(id: id, received: totalBytesWritten, total: totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse,
                                userInfo: [NSLocalizedDescriptionKey: "Server returned \(http.statusCode)"])
            Task { @MainActor [weak manager] in manager?.failed(id: id, error: error, resumeData: nil) }
            return
        }
        // The temporary file is deleted when this method returns, so move it first.
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: location, to: staged)
        } catch {
            Task { @MainActor [weak manager] in manager?.failed(id: id, error: error, resumeData: nil) }
            return
        }
        Task { @MainActor [weak manager] in manager?.finished(id: id, file: staged) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = task.taskDescription else { return }
        let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        Task { @MainActor [weak manager] in manager?.failed(id: id, error: error, resumeData: data) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor [weak manager] in manager?.sessionFinishedEvents() }
    }
}
