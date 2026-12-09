import SwiftUI
import NextupKit

/// A title with its place in a chart (Top 10, What Should I Watch), for rails of numbered cards.
struct RankedItem: Identifiable {
    let rank: Int
    let item: MediaItem
    var id: String { item.id }

    /// Numbers the titles from 1, in order.
    static func ranked<S: Sequence>(_ items: S) -> [RankedItem] where S.Element == MediaItem {
        items.enumerated().map { RankedItem(rank: $0.offset + 1, item: $0.element) }
    }
}
