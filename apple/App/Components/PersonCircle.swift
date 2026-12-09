import SwiftUI
import NextupKit

/// A round photo with the name and role under it, opening that person's page. Used in a title's
/// Cast & Crew and in Search.
struct PersonCircle: View {
    let person: TMDBRef
    var size: CGFloat = 72

    var body: some View {
        NavigationLink(value: BrowseSource.person(TMDBRef(id: person.id, name: person.name, imageURL: person.imageURL))) {
            VStack(spacing: 6) {
                ArtworkImage(url: person.imageURL)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .overlay {
                        if person.imageURL == nil {
                            Image(systemName: "person.fill").font(.title2).foregroundStyle(.secondary)
                        }
                    }
                Text(person.name).font(.caption.weight(.medium)).lineLimit(1)
                Text(person.role ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: size + 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
