import SwiftUI
import NextupKit

/// A coloured tile for one TMDB genre, opening its page. The colour and symbol come from the genre,
/// so the same genre looks the same for movies and shows.
struct GenreTile: View {
    let genre: TMDBRef
    let kind: MediaKind
    var height: CGFloat = 76

    var body: some View {
        let style = Self.style(for: genre.id)
        NavigationLink(value: BrowseSource.genre(genre, kind)) {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: [style.color, style.color.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: style.symbol)
                    .font(.system(size: height * 0.55, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.25))
                    .rotationEffect(.degrees(-12))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .offset(x: 6, y: -2)
                Text(genre.name)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .padding(12)
            }
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: Theme.corner + 4, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.corner + 4, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(genre.name)
    }

    /// TMDB's movie and TV genre ids, each with a system colour and symbol.
    static func style(for id: Int) -> (color: Color, symbol: String) {
        switch id {
        case 28, 10759: return (.red, "flame.fill")                      // Action, Action & Adventure
        case 12: return (.orange, "map.fill")                            // Adventure
        case 16: return (.pink, "paintpalette.fill")                     // Animation
        case 35: return (.yellow, "face.smiling.inverse")                // Comedy
        case 80: return (.gray, "magnifyingglass")                       // Crime
        case 99: return (.teal, "camera.fill")                           // Documentary
        case 18: return (.indigo, "theatermasks.fill")                   // Drama
        case 10751, 10762: return (.green, "figure.2.and.child.holdinghands") // Family, Kids
        case 14: return (.purple, "wand.and.stars")                      // Fantasy
        case 36: return (.brown, "building.columns.fill")                // History
        case 27: return (Color(red: 0.42, green: 0.08, blue: 0.14), "moon.fill") // Horror
        case 10402: return (.pink, "music.note")                         // Music
        case 9648: return (.cyan, "questionmark.circle.fill")            // Mystery
        case 10749: return (.red, "heart.fill")                          // Romance
        case 878, 10765: return (.blue, "sparkles")                      // Science Fiction, Sci-Fi & Fantasy
        case 10770: return (.mint, "tv.fill")                            // TV Movie
        case 53: return (.orange, "bolt.fill")                           // Thriller
        case 10752, 10768: return (.brown, "shield.fill")                // War, War & Politics
        case 37: return (.orange, "sun.max.fill")                        // Western
        case 10763: return (.blue, "newspaper.fill")                     // News
        case 10764: return (.mint, "person.3.fill")                      // Reality
        case 10766: return (.purple, "heart.text.square.fill")           // Soap
        case 10767: return (.teal, "mic.fill")                           // Talk
        default: return (.accentColor, "film.fill")
        }
    }
}
