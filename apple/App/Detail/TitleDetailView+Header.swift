import SwiftUI
import NextupKit

extension TitleDetailView {
    var headerHeight: CGFloat { isCompact ? 560 : 520 }

    /// Full-bleed artwork under the glass toolbar; title, facts and synopsis centered over it.
    var header: some View {
        ZStack(alignment: .bottom) {
            ArtworkImage(url: item.backdropURL ?? item.posterURL)
                .frame(maxWidth: .infinity)
                .frame(height: headerHeight)
                .clipped()
                // Artwork to the screen edges in landscape, not mirrored blur beside it.
                .ignoresSafeArea(edges: .horizontal)
            LinearGradient(stops: [
                .init(color: .clear, location: 0.3),
                .init(color: Theme.background.opacity(0.7), location: 0.72),
                .init(color: Theme.background, location: 1),
            ], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea(edges: .horizontal)
            VStack(spacing: 10) {
                TitleLogo(title: item.title, logoURL: detail?.logoURL, compact: isCompact)
                if let tagline = detail?.tagline, !tagline.isEmpty {
                    Text(tagline)
                        .font(.subheadline.italic())
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if !facts.isEmpty || detail?.certification != nil {
                    HStack(spacing: 8) {
                        if let rating = detail?.certification {
                            Text(rating)
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary, lineWidth: 1))
                        }
                        Text(facts).font(.subheadline.weight(.medium))
                    }
                }
                if !ratings.isEmpty { RatingsRow(ratings: ratings) }
                if let genres = detail?.genres, !genres.isEmpty {
                    Text(genres.prefix(3).joined(separator: " · "))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !item.overview.isEmpty {
                    Text(item.overview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(overviewExpanded ? nil : 3)
                        .frame(maxWidth: 720)
                        .fixedSize(horizontal: false, vertical: true)
                        .onTapGesture { withAnimation(.smooth) { overviewExpanded.toggle() } }
                        .accessibilityHint("Shows the whole synopsis")
                }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity)
    }

    var facts: String {
        var parts: [String] = []
        if let year = item.year { parts.append(String(year)) }
        if item.kind == .series, let seasons = detail?.seasons.count, seasons > 0 {
            parts.append(seasons == 1 ? "1 Season" : "\(seasons) Seasons")
        } else if let runtime = Format.runtime(detail?.runtimeMinutes) {
            parts.append(runtime)
        }
        if ratings.isEmpty, let rating = item.rating, rating > 0 { parts.append(String(format: "★ %.1f", rating)) }
        if item.kind == .series, let status = detail?.status, status == "Ended" || status == "Canceled" { parts.append(status) }
        return parts.joined(separator: " · ")
    }
}
