import SwiftUI
import NextupKit

/// Edit Home: switch rows on or off and drag them into order, like the Flutter app's Home Rows
/// page (and Cedar's Edit Branch).
struct HomeEditorView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let rows = model.arrangedHomeRows
        List {
            Section {
                ForEach(rows) { row in
                    Toggle(isOn: Binding(get: { model.isHomeRowOn(row) }, set: { model.setHomeRow(row, on: $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title)
                            Text(row.tag.map { "\($0) · \(row.group)" } ?? row.group)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onMove { model.moveHomeRows(rows, from: $0, to: $1) }
            } footer: {
                Text("Drag rows to change their order. New addon catalogs are added at the end.")
            }
            Section("Cards") {
                Toggle("Landscape Artwork", isOn: $model.preferences.landscapeCards)
                Toggle("Hide Titles and Ratings", isOn: $model.preferences.hideCardTitles)
                Toggle("One Continue Watching Row", isOn: $model.preferences.mergeContinueWatching)
                Toggle("One Watchlist Row", isOn: $model.preferences.mergeWatchlists)
                Toggle("Featured Carousel", isOn: $model.preferences.showHero)
            }
            Section {
                Button("Reset to Default Order", role: .destructive) {
                    model.preferences.homeRowOrder = []
                    model.preferences.homeRowVisibility = [:]
                }
            }
        }
        #if os(iOS)
        .environment(\.editMode, .constant(.active))
        #endif
        .navigationTitle("Edit Home")
        .inlineTitle()
    }
}
