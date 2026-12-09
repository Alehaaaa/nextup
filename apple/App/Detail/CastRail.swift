import SwiftUI
import NextupKit

/// Directors or creators, then the cast. Each opens the person's page with their credits.
/// Crew first (directors or creators), then the top-billed stars a little larger, then the
/// rest of the cast, each group under its own small heading with a rule between them.
struct CastRail: View {
    let detail: MediaDetail
    let kind: MediaKind

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Cast & Crew").font(.title3.weight(.bold)).padding(.horizontal, Theme.gutter)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 18) {
                    ForEach(Array(groups.enumerated()), id: \.element.title) { index, group in
                        if index > 0 {
                            Divider().frame(height: 96).padding(.top, 26)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            LazyHStack(alignment: .top, spacing: 14) {
                                ForEach(group.people, id: \.self) { person in
                                    PersonCircle(person: person, size: group.size)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, Theme.gutter)
            }
            .scrollClipDisabled()
        }
    }

    private var groups: [CastGroup] {
        var seen = Set<String>()
        let crew = detail.creatorRefs.filter { seen.insert("\($0.id)-\($0.role ?? "")").inserted }
        let cast = detail.cast.map {
            TMDBRef(id: $0.id, name: $0.name, imageURL: $0.profileURL, role: $0.character)
        }.filter { seen.insert("\($0.id)-\($0.role ?? "")").inserted }
        let starCount = min(cast.count, 4)
        return [
            CastGroup(title: kind == .movie ? (crew.count > 1 ? "Directors" : "Director") : "Created By", people: crew, size: 72),
            CastGroup(title: "Starring", people: Array(cast.prefix(starCount)), size: 84),
            CastGroup(title: "Cast", people: Array(cast.dropFirst(starCount)), size: 64),
        ].filter { !$0.people.isEmpty }
    }

    private struct CastGroup {
        let title: String
        let people: [TMDBRef]
        let size: CGFloat
    }
}
