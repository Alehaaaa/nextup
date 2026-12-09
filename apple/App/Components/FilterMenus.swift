import SwiftUI
import NextupKit

/// One toolbar button that opens a single choice (Type, Sort…). Its icon fills while the choice
/// isn't the page's default, so a changed filter shows at a glance.
struct ToolbarPickerMenu<Value: Hashable>: View {
    let title: String
    /// An SF Symbol that has a `.fill` variant.
    let systemImage: String
    let options: [Value]
    @Binding var selection: Value
    var isActive: Bool
    let label: (Value) -> String

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.self) { Text(label($0)).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label(title, systemImage: isActive ? systemImage + ".fill" : systemImage)
        }
        .help(title)
    }
}

/// The Type button: All, Movies or Shows.
struct TypeMenu: View {
    @Binding var selection: KindFilter

    var body: some View {
        ToolbarPickerMenu(title: "Type", systemImage: "rectangle.stack", options: KindFilter.allCases,
                          selection: $selection, isActive: selection != .all) { $0.title }
    }
}

/// The Sort button for lists the app holds. `standardTitle` renames the list's own order
/// (the watchlist calls it My Order).
struct SortMenu: View {
    @Binding var selection: TitleSort
    var standardTitle = TitleSort.standard.title

    var body: some View {
        ToolbarPickerMenu(title: "Sort", systemImage: "arrow.up.arrow.down.circle", options: TitleSort.allCases,
                          selection: $selection, isActive: selection != .standard) {
            $0 == .standard ? standardTitle : $0.title
        }
    }
}

/// The Filter button for everything that isn't Type or Sort (genre, status, language…).
struct FilterMenu<Content: View>: View {
    var isActive: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        Menu(content: content) {
            Label("Filter", systemImage: isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .menuActionDismissBehavior(.disabled)
        .help("Filter")
    }
}
