import SwiftUI
import NextupKit

struct RatingsSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            if !model.hasRatingProvider {
                Section {
                    Label("Add an OMDb or MDBList key to see more than TMDB's score.", systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(model.preferences.ratingOrderFull) { source in
                    Toggle(isOn: Binding(
                        get: { !model.preferences.hiddenRatings.contains(source) },
                        set: { on in
                            if on { model.preferences.hiddenRatings.remove(source) } else { model.preferences.hiddenRatings.insert(source) }
                        }
                    )) {
                        HStack(spacing: 12) {
                            RatingIcon(source: source, size: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(source.title)
                                Text(source.providers).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onMove { from, to in
                    var order = model.preferences.ratingOrderFull
                    order.move(fromOffsets: from, toOffset: to)
                    model.preferences.ratingOrder = order
                }
            } header: {
                Text("Shown on Title Pages")
            } footer: {
                Text("Drag to set the order. MDBList supplies every score; OMDb covers IMDb, Rotten Tomatoes critics and Metacritic.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Ratings")
        #if os(iOS)
        .toolbar { EditButton() }
        #endif
    }
}
