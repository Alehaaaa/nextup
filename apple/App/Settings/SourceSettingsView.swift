import SwiftUI
import NextupKit

/// Sources & Filters: what Play and Download do, how sources are sorted, and the filters read off
/// each release name (quality range, codec, HDR, size). The same page opens from the Filters button
/// in the sources sheet, so changes show up in the list straight away.
struct SourceSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker("When You Press Play", selection: $model.preferences.playMode) {
                    ForEach(PlayMode.allCases) { Text($0.title).tag($0) }
                }
                Picker("When You Press Download", selection: $model.preferences.downloadMode) {
                    ForEach(DownloadMode.allCases) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Automatic Choice")
            } footer: {
                Text("Nextup picks the first source that passes your filters and opens, trying the next if one fails. Long-press a title or episode to choose a source yourself.")
            }

            Section {
                Picker("Sort By", selection: $model.preferences.sourceSort) {
                    ForEach(SourceSort.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Cached Sources First", isOn: $model.preferences.cachedFirst)
            } header: {
                Text("Order")
            }

            SourceFilterSections()
        }
        .formStyle(.grouped)
        .navigationTitle("Sources & Filters")
    }
}

/// The filter sections on their own, shared by Settings and the sources sheet.
struct SourceFilterSections: View {
    @Environment(AppModel.self) private var model

    private let qualities: [StreamQuality] = [.uhd2160, .hd1080, .hd720, .sd]

    var body: some View {
        @Bindable var model = model
        let filters = $model.preferences.sourceFilters
        Section {
            Picker("Lowest", selection: filters.minQuality) {
                Text("Any").tag(0)
                ForEach(qualities.reversed(), id: \.self) { Text($0.label).tag($0.rawValue) }
            }
            Picker("Highest", selection: $model.preferences.maxQuality) {
                Text("Any").tag(0)
                ForEach(qualities, id: \.self) { Text($0.label).tag($0.rawValue) }
            }
            Toggle("Hide CAM and Telesync", isOn: $model.preferences.hideLowQualitySources)
        } header: {
            Text("Quality")
        }

        Section {
            ForEach(SourceFilters.codecChoices) { codec in
                Toggle(codec.title, isOn: Binding(
                    get: { model.preferences.sourceFilters.codecs.isEmpty || model.preferences.sourceFilters.codecs.contains(codec.id) },
                    set: { on in toggleCodec(codec.id, on: on) }
                ))
            }
            Picker("Dynamic Range", selection: filters.dynamicRange) {
                ForEach(DynamicRangeFilter.allCases) { Text($0.title).tag($0) }
            }
        } header: {
            Text("Video")
        } footer: {
            Text("Read from the release name. Releases that don't name a codec are always kept. Turn off H.265 if your device struggles with it.")
        }

        Section {
            Picker("Smallest", selection: filters.minSizeGB) {
                Text("Any").tag(0.0)
                ForEach(SourceFilters.sizeSteps.filter { $0 <= 20 }, id: \.self) { Text(SourceFilters.sizeLabel($0)).tag($0) }
            }
            Picker("Largest", selection: filters.maxSizeGB) {
                Text("Any").tag(0.0)
                ForEach(SourceFilters.sizeSteps, id: \.self) { Text(SourceFilters.sizeLabel($0)).tag($0) }
            }
            if model.preferences.sourceFilters.minSizeGB > 0 || model.preferences.sourceFilters.maxSizeGB > 0 {
                Toggle("Hide Sources Without a Size", isOn: filters.hideUnknownSize)
            }
        } header: {
            Text("File Size")
        } footer: {
            if model.preferences.sourceFilters.maxSizeGB > 0,
               model.preferences.sourceFilters.minSizeGB > model.preferences.sourceFilters.maxSizeGB {
                Text("The smallest size is above the largest, so nothing will pass.").foregroundStyle(.red)
            } else {
                Text("For episodes, a whole-season pack counts at its full size.")
            }
        }

        TagListSection(title: "Prefer Sources With",
                       footer: "Sources whose release name has these words move up the list; more matches rank higher. Cached sources still come first when that’s on.",
                       tags: filters.preferredTags)
        TagListSection(title: "Hide Sources With",
                       footer: "Sources whose release name has any of these words are hidden. Words match whole, ignoring case, so \"ita\" doesn't hide \"italian\".",
                       tags: filters.ignoredTags, tint: .red)

        if model.preferences.activeSourceFilterCount > 0 || !model.preferences.sourceFilters.preferredTags.isEmpty {
            Section {
                Button("Reset Filters", role: .destructive) {
                    model.preferences.sourceFilters = SourceFilters()
                    model.preferences.maxQuality = 0
                    model.preferences.hideLowQualitySources = true
                }
            }
        }
    }

    /// Codecs are stored as "keep only these"; all on is the same as no filter.
    private func toggleCodec(_ id: String, on: Bool) {
        let all = Set(SourceFilters.codecChoices.map(\.id))
        var kept = model.preferences.sourceFilters.codecs.isEmpty ? all : model.preferences.sourceFilters.codecs
        if on { kept.insert(id) } else { kept.remove(id) }
        // Switching every codec off would hide everything; keep the one just turned off instead.
        if kept.isEmpty { return }
        model.preferences.sourceFilters.codecs = kept == all ? [] : kept
    }
}

/// The sources sheet's Filters button: the same filters, in a small sheet of its own.
struct SourceFiltersSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form { SourceFilterSections() }
                .formStyle(.grouped)
                .navigationTitle("Filters")
                .inlineTitle()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }
}
