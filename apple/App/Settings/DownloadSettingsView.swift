import SwiftUI
import NextupKit

struct DownloadSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker("For Shows", selection: $model.preferences.seriesDownload) {
                    ForEach(SeriesDownload.allCases) { Text($0.title).tag($0) }
                }
                if model.preferences.seriesDownload == .next {
                    Stepper("Next \(model.preferences.nextEpisodeCount) Episodes",
                            value: $model.preferences.nextEpisodeCount, in: 2...20)
                }
            } footer: {
                Text("Several episodes always use the best source for each. What a single Download does is set in Sources & Filters.")
            }

            Section {
                Picker("Highest Quality", selection: $model.preferences.downloadMaxQuality) {
                    Text("No Limit").tag(0)
                    ForEach([StreamQuality.uhd2160, .hd1080, .hd720, .sd], id: \.self) { Text($0.label).tag($0.rawValue) }
                }
                #if os(iOS)
                Toggle("Download Over Cellular", isOn: $model.preferences.downloadOverCellular)
                #endif
            } footer: {
                Text("Applies when Nextup picks the source. Sources you choose yourself download as they are.")
            }

            Section {
                LabeledContent("Used by Downloads", value: Format.bytes(model.downloads.usedBytes) ?? "None")
                if let free = DownloadManager.availableBytes, let text = Format.bytes(free) {
                    LabeledContent("Available", value: text)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Downloads")
    }
}
