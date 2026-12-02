import Foundation

/// AllDebrid API v4 (https://docs.alldebrid.com), the same calls the Flutter app makes:
/// magnet/upload (its `ready` flag is the cache check), magnet/files, link/unlock (+ link/delayed).
public struct AllDebridClient: DebridProvider {
    public let service = DebridService.allDebrid
    private let base = "https://api.alldebrid.com/v4"
    private let apiKey: String
    private let http: HTTPClient

    public init(apiKey: String, http: HTTPClient = .shared) {
        self.apiKey = apiKey
        self.http = http
    }

    private var auth: [String: String] { ["Authorization": "Bearer \(apiKey)"] }

    struct Envelope<T: Decodable>: Decodable {
        struct Failure: Decodable { let code: String?; let message: String? }
        let status: String
        let data: T?
        let error: Failure?
    }

    private func call<T: Decodable>(_ type: T.Type, _ method: String, _ path: String, form: [String: String] = [:],
                                    version: String = "v4") async throws -> T {
        let root = base.replacingOccurrences(of: "/v4", with: "/\(version)")
        let (data, response) = try await http.data(method, try URL.build("\(root)/\(path)"), headers: auth,
                                                   body: form.isEmpty ? .none : .form(form), timeout: 30)
        guard let envelope = try? JSONDecoder().decode(Envelope<T>.self, from: data) else {
            throw DebridError.provider("AllDebrid returned an invalid response (\(response.statusCode)).")
        }
        guard envelope.status == "success", let value = envelope.data else {
            throw DebridError.provider(envelope.error?.message ?? "AllDebrid request failed (\(response.statusCode)).")
        }
        return value
    }

    public func account() async throws -> DebridAccount {
        struct Response: Decodable {
            struct User: Decodable { let username: String?; let isPremium: Bool?; let premiumUntil: Double? }
            let user: User
        }
        let user = try await call(Response.self, "GET", "user").user
        let until = user.premiumUntil.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        return DebridAccount(username: user.username ?? "AllDebrid", premiumUntil: until, isPremium: user.isPremium ?? false)
    }

    struct Uploaded: Decodable {
        struct Magnet: Decodable {
            struct Failure: Decodable { let message: String? }
            let id: Int?
            let ready: Bool?
            let error: Failure?
        }
        let magnets: [Magnet]
    }

    struct FilesResponse: Decodable {
        struct Magnet: Decodable { let files: [Node]? }
        let magnets: [Magnet]
    }

    /// A file (`n`, `s`, `l`) or a folder (`n`, `e`).
    struct Node: Decodable {
        let n: String?
        let s: Int64?
        let l: String?
        let e: [Node]?
    }

    struct Unlocked: Decodable { let link: String?; let filename: String?; let delayed: FlexibleString? }
    struct Delayed: Decodable { let status: Int?; let link: String? }

    public func resolve(magnet: String, hint: FileHint) async throws -> ResolvedStream {
        let uploaded = try await call(Uploaded.self, "POST", "magnet/upload", form: ["magnets[]": magnet])
        guard let entry = uploaded.magnets.first else { throw DebridError.provider("AllDebrid did not accept this source.") }
        if let message = entry.error?.message { throw DebridError.provider(message) }
        guard let id = entry.id else { throw DebridError.provider("AllDebrid did not return a magnet id.") }
        guard entry.ready == true else {
            // Not cached: remove it again so it does not queue a download on the account.
            _ = try? await call(EmptyData.self, "POST", "magnet/delete", form: ["id": String(id)])
            throw DebridError.notCached(service.displayName)
        }

        let tree = try await call(FilesResponse.self, "POST", "magnet/files", form: ["id[]": String(id)])
        var links: [String] = []
        var files: [TorrentFile] = []
        func flatten(_ nodes: [Node], _ parent: String) {
            for node in nodes {
                let path = parent.isEmpty ? (node.n ?? "") : "\(parent)/\(node.n ?? "")"
                if let children = node.e { flatten(children, path); continue }
                guard let link = node.l, !link.isEmpty else { continue }
                files.append(TorrentFile(id: links.count, path: path, bytes: node.s ?? 0))
                links.append(link)
            }
        }
        flatten(tree.magnets.first?.files ?? [], "")
        guard let file = FilePicker.pick(files, hint: FileHint(fileIndex: nil, filename: hint.filename,
                                                               season: hint.season, episode: hint.episode)) else {
            throw DebridError.noPlayableFile
        }

        let unlocked = try await call(Unlocked.self, "POST", "link/unlock", form: ["link": links[file.id]])
        var direct = unlocked.link ?? ""
        if direct.isEmpty, let delayed = unlocked.delayed?.value, delayed != "0" {
            for _ in 0..<12 where direct.isEmpty {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                let state = try await call(Delayed.self, "POST", "link/delayed", form: ["id": delayed])
                if state.status == 3 { throw DebridError.provider("AllDebrid could not prepare this file.") }
                if state.status == 2 { direct = state.link ?? "" }
            }
        }
        guard let url = URL(string: direct), !direct.isEmpty else { throw DebridError.provider("AllDebrid did not return a link.") }
        return ResolvedStream(url: url, filename: unlocked.filename ?? file.name, sizeBytes: file.bytes)
    }
}

struct EmptyData: Decodable {}

/// AllDebrid sends some ids as numbers and some as strings.
struct FlexibleString: Decodable {
    let value: String
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let int = try? container.decode(Int.self) { value = String(int) } else { value = try container.decode(String.self) }
    }
}

extension AllDebridClient: DebridCloud {
    struct Status: Decodable {
        struct Magnet: Decodable {
            let id: Int
            let filename: String?
            let size: Int64?
            let status: String?
            let statusCode: Int?
            let downloaded: Int64?
            let uploadDate: Double?
        }
        let magnets: [Magnet]

        enum CodingKeys: String, CodingKey { case magnets }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // A list normally, but some API versions key it by id.
            if let list = try? container.decode([Magnet].self, forKey: .magnets) {
                magnets = list
            } else if let single = try? container.decode(Magnet.self, forKey: .magnets) {
                magnets = [single]
            } else if let keyed = try? container.decode([String: Magnet].self, forKey: .magnets) {
                magnets = Array(keyed.values)
            } else {
                magnets = []
            }
        }
    }

    public func cloudItems() async throws -> [CloudItem] {
        // magnet/status only exists on v4.1 now; v4 answers "endpoint discontinued".
        let status = try await call(Status.self, "POST", "magnet/status", version: "v4.1")
        return status.magnets.map { magnet in
            let size = magnet.size ?? 0
            let ready = magnet.statusCode == 4
            let progress = ready ? 1 : (size > 0 ? Double(magnet.downloaded ?? 0) / Double(size) : 0)
            return CloudItem(id: String(magnet.id), name: magnet.filename ?? "Magnet \(magnet.id)", bytes: size,
                             added: magnet.uploadDate.map { Date(timeIntervalSince1970: $0) },
                             progress: min(max(progress, 0), 1), isReady: ready, status: magnet.status ?? "")
        }
        .sorted { ($0.added ?? .distantPast) > ($1.added ?? .distantPast) }
    }

    public func cloudFiles(of item: CloudItem) async throws -> [CloudFile] {
        let tree = try await call(FilesResponse.self, "POST", "magnet/files", form: ["id[]": item.id])
        var files: [CloudFile] = []
        func flatten(_ nodes: [Node], _ parent: String) {
            for node in nodes {
                let path = parent.isEmpty ? (node.n ?? "") : "\(parent)/\(node.n ?? "")"
                if let children = node.e { flatten(children, path); continue }
                files.append(CloudFile(id: String(files.count), path: path, bytes: node.s ?? 0, link: node.l))
            }
        }
        flatten(tree.magnets.first?.files ?? [], "")
        return files
    }

    public func cloudLink(for file: CloudFile, in item: CloudItem) async throws -> ResolvedStream {
        guard let link = file.link, !link.isEmpty else { throw DebridError.provider("AllDebrid has not finished this file yet.") }
        let unlocked = try await call(Unlocked.self, "POST", "link/unlock", form: ["link": link])
        var direct = unlocked.link ?? ""
        if direct.isEmpty, let delayed = unlocked.delayed?.value, delayed != "0" {
            for _ in 0..<12 where direct.isEmpty {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                let state = try await call(Delayed.self, "POST", "link/delayed", form: ["id": delayed])
                if state.status == 3 { throw DebridError.provider("AllDebrid could not prepare this file.") }
                if state.status == 2 { direct = state.link ?? "" }
            }
        }
        guard let url = URL(string: direct), !direct.isEmpty else { throw DebridError.provider("AllDebrid did not return a link.") }
        return ResolvedStream(url: url, filename: unlocked.filename ?? file.name, sizeBytes: file.bytes)
    }

    public func deleteCloudItem(_ item: CloudItem) async throws {
        _ = try await call(EmptyData.self, "POST", "magnet/delete", form: ["id": item.id])
    }
}
