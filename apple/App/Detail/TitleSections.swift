import SwiftUI
import NextupKit

/// The title's logo when TMDB has one, else its name in large type.
struct TitleLogo: View {
    let title: String
    let logoURL: URL?
    let compact: Bool

    var body: some View {
        if let logoURL {
            AsyncImage(url: logoURL) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit()
                } else {
                    text.opacity(phase.error == nil ? 0 : 1)
                }
            }
            .frame(maxWidth: compact ? 300 : 420, maxHeight: compact ? 120 : 140)
            .accessibilityLabel(title)
        } else {
            text
        }
    }

    private var text: some View {
        Text(title)
            .font(compact ? .largeTitle.bold() : .title.bold())
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .minimumScaleFactor(0.7)
    }
}

/// Tagline, full synopsis and the facts table (director, studio, release, language…).
struct AboutTitleSection: View {
    let item: MediaItem
    let detail: MediaDetail

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("About").font(.title3.weight(.bold))
            if !detail.genreRefs.isEmpty || !detail.studioRefs.isEmpty {
                // Genres and studios open their own pages, like cast members.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(detail.genreRefs) { genre in
                            NavigationLink(value: BrowseSource.genre(genre, item.kind)) { Text(genre.name) }
                        }
                        ForEach(detail.studioRefs) { studio in
                            NavigationLink(value: BrowseSource.company(studio, item.kind)) {
                                Label(studio.name, systemImage: studio.role == "network" ? "tv" : "building.2")
                            }
                        }
                    }
                }
                .scrollClipDisabled()
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 8) {
                ForEach(rows, id: \.0) { row in
                    GridRow {
                        Text(row.0).foregroundStyle(.secondary)
                        Text(row.1)
                    }
                }
            }
            .font(.subheadline)
        }
        .frame(maxWidth: 820, alignment: .leading)
    }

    private var rows: [(String, String)] {
        var rows: [(String, String)] = []
        // Writers have no faces in the rail, so they keep a line here.
        if !detail.writers.isEmpty { rows.append((detail.writers.count > 1 ? "Writers" : "Writer", detail.writers.joined(separator: ", "))) }
        if !detail.genres.isEmpty && detail.genreRefs.isEmpty { rows.append(("Genres", detail.genres.joined(separator: ", "))) }
        if let date = detail.releaseDate {
            rows.append((item.kind == .movie ? "Released" : "First aired", date.formatted(date: .long, time: .omitted)))
        }
        if let status = detail.status { rows.append(("Status", status)) }
        if item.kind == .series, let count = detail.episodeCount, count > 0 { rows.append(("Episodes", "\(count)")) }
        if let runtime = Format.runtime(detail.runtimeMinutes) { rows.append(("Runtime", runtime)) }
        if !detail.studios.isEmpty && detail.studioRefs.isEmpty { rows.append((item.kind == .movie ? "Studio" : "Network", detail.studios.joined(separator: ", "))) }
        if let language = detail.originalLanguage { rows.append(("Language", language)) }
        if let budget = detail.budget { rows.append(("Budget", budget.formatted(.currency(code: "USD").precision(.fractionLength(0))))) }
        if let revenue = detail.revenue { rows.append(("Box office", revenue.formatted(.currency(code: "USD").precision(.fractionLength(0))))) }
        return rows
    }
}

/// Streaming services, free options, rentals and purchases in the user's region (TMDB, data
/// from JustWatch). Each logo opens TMDB's page, which links on to the service.
struct WhereToWatchSection: View {
    let providers: WatchProviders

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Where to Watch").font(.title3.weight(.bold))
            ForEach(providers.groups) { group in
                VStack(alignment: .leading, spacing: 8) {
                    Text(group.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(group.providers) { provider in
                                logo(provider)
                            }
                        }
                    }
                    .scrollClipDisabled()
                }
            }
            Text("Availability from JustWatch via TMDB.").font(.caption).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: 820, alignment: .leading)
    }

    @ViewBuilder
    private func logo(_ provider: TMDBRef) -> some View {
        let content = VStack(spacing: 6) {
            ArtworkImage(url: provider.imageURL)
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text(provider.name).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: 72)
        if let link = providers.link {
            Link(destination: link) { content }.buttonStyle(.plain)
        } else {
            content
        }
    }
}
