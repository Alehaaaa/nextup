import SwiftUI
import NextupKit

/// The Downloads tab: everything saved to this device as a poster grid with Type and Status
/// filters, like the Flutter app. Shows group their episodes; the full queue is one tap away in
/// the Download Manager.
struct DownloadsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.play) private var play
    @AppStorage("nextup.downloads.type") private var kindFilter: KindFilter = .all
    @AppStorage("nextup.downloads.status") private var status: DownloadStatusFilter = .all

    var body: some View {
        let groups = DownloadGroup.make(from: model.downloads.records)
            .filter { kindFilter.includes($0.item.kind) && status.includes($0) }
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if groups.isEmpty {
                    ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                                           description: Text(emptyMessage))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                } else {
                    LazyVGrid(columns: Theme.posterGrid, alignment: .leading, spacing: 22) {
                        ForEach(groups) { group in
                            card(group)
                        }
                    }
                }
                Text(storageLine)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical)
        }
        .task { await model.syncDownloadsFolder() }
        .refreshable { await model.syncDownloadsFolder() }
        .navigationTitle("Downloads")
        .rootTitle()
        .navigationSubtitle(subtitle(groups.count))
        .toolbar {
            ToolbarItem(placement: .primaryAction) { TypeMenu(selection: $kindFilter) }
            ToolbarItem(placement: .primaryAction) { statusMenu }
            if !model.configuredDebrid.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink { CloudView() } label: {
                        Label("Cloud", systemImage: "cloud")
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                NavigationLink { DownloadManagerView() } label: {
                    Label("Download Manager", systemImage: "list.bullet")
                }
            }
            SettingsToolbarItem()
        }
    }

    private var emptyMessage: String {
        if kindFilter != .all || status != .all { return "Nothing matches these filters." }
        return "Movies and episodes you download appear here and play without a connection."
    }

    private func subtitle(_ count: Int) -> String {
        var parts = [count == 1 ? "1 title" : "\(count) titles"]
        if kindFilter != .all { parts.append(kindFilter.title) }
        if status != .all { parts.append(status.title) }
        return parts.joined(separator: " · ")
    }

    private var storageLine: String {
        let used = Format.bytes(model.downloads.usedBytes) ?? "Nothing"
        guard let free = Format.bytes(DownloadManager.availableBytes) else { return "\(used) used" }
        #if os(iOS)
        let place = "\nFiles app → Nextup → Downloads stays in step with this page."
        #else
        let place = ""
        #endif
        return "\(used) used · \(free) available" + place
    }

    private var statusMenu: some View {
        ToolbarPickerMenu(title: "Status", systemImage: "line.3.horizontal.decrease.circle", options: DownloadStatusFilter.allCases,
                          selection: $status, isActive: status != .all) { $0.title }
    }

    /// Opens the same detail page as Home (cached, so it works offline); Play and the rest are in
    /// the hold menu.
    /// A file copied in by hand that matched no title has no page, so it plays straight away.
    @ViewBuilder
    private func card(_ group: DownloadGroup) -> some View {
        let sweep = group.sweep
        let poster = PosterCard(item: group.item, caption: group.caption,
                                downloadFraction: sweep?.fraction, downloadStatus: sweep?.status)
        Group {
            if group.item.imdbID == nil, group.item.tmdbID == nil, !group.isShow, let record = group.finished.first {
                Button { playLocal(record) } label: { poster }
            } else {
                NavigationLink(value: group.item) { poster }
            }
        }
        .buttonStyle(.plain)
        .contextMenu { menu(for: group) }
    }

    @ViewBuilder
    private func menu(for group: DownloadGroup) -> some View {
        let downloads = model.downloads
        if !group.isShow, let record = group.finished.first {
            Button { playLocal(record) } label: { Label("Play", systemImage: "play") }
        }
        ForEach(group.active) { record in
            switch record.state {
            case .downloading, .queued:
                Button { downloads.pause(record.id) } label: {
                    Label(group.isShow ? "Pause \(record.displayTitle)" : "Pause", systemImage: "pause")
                }
            case .paused, .failed:
                Button { downloads.resume(record.id) } label: {
                    Label(record.state == .failed ? "Retry" : "Resume", systemImage: "arrow.clockwise")
                }
            case .finished:
                EmptyView()
            }
        }
        if group.item.kind == .series {
            AutoDownloadPicker(item: group.item)
        }
        TitleContextMenu(item: group.item)
        Button(role: .destructive) {
            for record in group.records { downloads.delete(record.id) }
        } label: {
            Label(group.isShow ? "Delete All Episodes" : "Delete", systemImage: "trash")
        }
    }

    private func playLocal(_ record: DownloadRecord) {
        guard let url = model.downloads.localURL(for: record.id) else { return }
        play?.callAsFunction(PlaybackRequest(url: url, item: record.item, season: record.season, episode: record.episode,
                                             episodeTitle: record.episodeTitle, sourceLabel: "Downloaded"))
    }
}

/// The Status filter on Downloads.
enum DownloadStatusFilter: String, CaseIterable, Identifiable {
    case all, downloaded, downloading
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "All"
        case .downloaded: return "Downloaded"
        case .downloading: return "Downloading"
        }
    }

    func includes(_ group: DownloadGroup) -> Bool {
        switch self {
        case .all: return true
        case .downloaded: return !group.finished.isEmpty
        case .downloading: return !group.active.isEmpty
        }
    }
}

/// One title on the Downloads grid: a movie's file, or every episode of a show.
struct DownloadGroup: Identifiable {
    var item: MediaItem
    var records: [DownloadRecord]
    var id: String { item.id }

    var isShow: Bool { records.contains { $0.season != nil } }
    var finished: [DownloadRecord] { records.filter { $0.state == .finished } }
    var active: [DownloadRecord] { records.filter { $0.state != .finished } }

    /// The sweep over the poster while anything of this title is still arriving.
    var sweep: (fraction: Double, status: String?)? {
        let active = self.active
        guard let first = active.first else { return nil }
        guard isShow else { return (first.fraction, first.sweepStatus) }
        if active.count == 1 {
            return (first.fraction, first.sweepStatus ?? first.episodeCode)
        }
        let status = active.allSatisfy { $0.state == .paused } ? "Paused" : "\(active.count) episodes"
        return (active.combinedFraction, status)
    }

    var caption: String {
        if isShow {
            var parts: [String] = []
            let done = finished.count
            if done > 0 { parts.append(done == 1 ? "1 episode" : "\(done) episodes") }
            if !active.isEmpty { parts.append("\(active.count) downloading") }
            return parts.joined(separator: " · ")
        }
        if let record = finished.first { return Format.bytes(record.totalBytes) ?? "Downloaded" }
        guard let record = active.first else { return "" }
        switch record.state {
        case .failed: return "Failed"
        case .paused: return "Paused"
        case .queued: return "Waiting"
        default:
            // The percentage is on the poster; the caption says how much has arrived.
            guard let received = Format.bytes(record.receivedBytes), let total = Format.bytes(record.totalBytes) else { return "Downloading" }
            return "\(received) of \(total)"
        }
    }

    /// Newest first, one entry per title.
    static func make(from records: [DownloadRecord]) -> [DownloadGroup] {
        var order: [String] = []
        var byID: [String: DownloadGroup] = [:]
        for record in records.sorted(by: { $0.addedAt > $1.addedAt }) {
            if byID[record.item.id] == nil {
                order.append(record.item.id)
                byID[record.item.id] = DownloadGroup(item: record.item, records: [])
            }
            byID[record.item.id]?.records.append(record)
        }
        return order.compactMap { byID[$0] }
    }
}

/// The Auto-Download submenu for a show: keep its next episodes on the device, counted from where
/// Continue Watching is. Finishing an episode queues the next one.
struct AutoDownloadPicker: View {
    @Environment(AppModel.self) private var model
    let item: MediaItem
    /// The counts straight in the menu it sits in, instead of an "Auto-Download" submenu.
    var inline = false
    static let counts = [0, 1, 2, 3, 5, 10]

    var body: some View {
        let picker = Picker(selection: Binding(get: { model.downloads.autoDownloadCount(for: item.id) },
                                  set: { model.setAutoDownload(item, count: $0) })) {
            ForEach(Self.counts, id: \.self) { count in
                Text(Self.title(count)).tag(count)
            }
        } label: {
            Label("Auto-Download", systemImage: "arrow.down.circle.dotted")
        }
        if inline {
            picker.pickerStyle(.inline)
        } else {
            picker.pickerStyle(.menu)
        }
    }

    static func title(_ count: Int) -> String {
        switch count {
        case 0: return "Off"
        case 1: return "Next Episode"
        default: return "Next \(count) Episodes"
        }
    }
}
