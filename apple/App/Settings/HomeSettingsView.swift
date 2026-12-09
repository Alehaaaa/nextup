import SwiftUI
import NextupKit

struct HomeSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Featured Carousel", isOn: $model.preferences.showHero)
                Toggle("Landscape Artwork", isOn: $model.preferences.landscapeCards)
                Toggle("Hide Titles and Ratings", isOn: $model.preferences.hideCardTitles)
                Toggle("One Continue Watching Row", isOn: $model.preferences.mergeContinueWatching)
            }
            Section {
                NavigationLink("Home Rows") { HomeEditorView() }
                NavigationLink("Collections") { CollectionsSettingsView() }
            } footer: {
                Text("Choose which rows Home shows and drag them into order. Edit Home at the bottom of Home does the same.")
            }
            Section {
                NavigationLink { QuickAccessSettingsView() } label: {
                    LabeledContent("Quick Access", value: quickAccessSummary)
                }
            } footer: {
                Text("Shortcuts next to Settings at the top right of Home, such as Clips. Pin as many as you like.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Home")
    }

    private var quickAccessSummary: String {
        let pinned = model.preferences.quickAccess
        switch pinned.count {
        case 0: return "None"
        case 1: return pinned[0].title
        default: return "\(pinned.count) pinned"
        }
    }
}
