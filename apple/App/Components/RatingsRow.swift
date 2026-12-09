import SwiftUI
import NextupKit

/// The title's scores in the user's order, each after its service's own icon (IMDb, the
/// Tomatometer's tomato or splat, the Popcornmeter's bucket, Metacritic in its score colour, ...),
/// all drawn the same size.
struct RatingsRow: View {
    let ratings: [Rating]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            chips
            ScrollView(.horizontal, showsIndicators: false) { chips }
        }
    }

    private var chips: some View {
        HStack(spacing: 16) {
            ForEach(ratings) { rating in
                HStack(spacing: 6) {
                    RatingIcon(rating: rating)
                    Text(rating.display).font(.subheadline.weight(.bold)).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(rating.source.title): \(rating.display)")
            }
        }
        .fixedSize()
    }
}

/// A rating service's icon at a fixed size. Rotten Tomatoes' icons follow its rules: the fresh
/// tomato or full popcorn at 60% and up, the splat or tipped bucket below, and the Certified Fresh
/// and Verified Hot badges (a little larger, as they carry text) only when Rotten Tomatoes has
/// designated the title. Metacritic follows its own colours: green 61 and up, yellow 40 to 60, red below.
struct RatingIcon: View {
    let source: RatingSource
    var score: Double = 100
    var certified = false
    var size: CGFloat = 18

    init(rating: Rating, size: CGFloat = 18) {
        source = rating.source
        score = rating.score
        certified = rating.certified
        self.size = size
    }

    init(source: RatingSource, size: CGFloat = 18) {
        self.source = source
        self.size = size
    }

    var body: some View {
        let badge = certified && (source == .rottenTomatoes || source == .rottenTomatoesAudience)
        Image(Self.asset(source, score: score, certified: certified))
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: badge ? size * 1.4 : size, height: badge ? size * 1.4 : size)
            .padding(.vertical, badge ? -size * 0.2 : 0)
            .accessibilityHidden(true)
    }

    static func asset(_ source: RatingSource, score: Double, certified: Bool) -> String {
        let fresh = score >= 60
        switch source {
        case .imdb: return "rating-imdb"
        case .rottenTomatoes:
            return certified ? "rating-rt-certified-fresh" : fresh ? "rating-rt-fresh" : "rating-rt-rotten"
        case .rottenTomatoesAudience:
            return certified ? "rating-rt-verified-hot" : fresh ? "rating-rt-hot" : "rating-rt-stale"
        case .metacritic, .metacriticUser:
            return score >= 61 ? "rating-metacritic-good" : score >= 40 ? "rating-metacritic-mixed" : "rating-metacritic-poor"
        case .letterboxd: return "rating-letterboxd"
        case .trakt: return "rating-trakt"
        case .tmdb: return "rating-tmdb"
        }
    }
}
