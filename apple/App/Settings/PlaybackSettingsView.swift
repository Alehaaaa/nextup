import SwiftUI
import NextupKit

struct PlaybackSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Play Next Episode Automatically", isOn: $model.preferences.autoplayNextEpisode)
                if model.preferences.autoplayNextEpisode {
                    Stepper("Up Next Countdown: \(model.preferences.upNextCountdown) s",
                            value: $model.preferences.upNextCountdown, in: 3...30)
                }
                Toggle("Show Skip Intro", isOn: $model.preferences.showSkipIntro)
                Toggle("Skip Intros Automatically", isOn: $model.preferences.autoSkipIntro)
                Toggle("Show X-Ray", isOn: $model.preferences.showXRay)
                Picker("Subtitles", selection: $model.preferences.subtitleLanguage) {
                    Text("Off").tag("")
                    ForEach(["eng", "spa", "fre", "ger", "ita", "por", "pob", "dut", "rus", "jpn", "kor", "chi", "ara", "tur", "pol"], id: \.self) {
                        Text(SubtitleTrack.languageName($0) + ($0 == "pob" ? " (Brazil)" : "")).tag($0)
                    }
                }
                if model.preferences.showXRay {
                    NavigationLink("Amazon X-Ray") { AmazonXRaySettingsView() }
                }
            } header: {
                Text("Playback")
            } footer: {
                Text("Subtitles turn on in this language when available; the captions button in the player changes them. X-Ray shows who is on screen when the controls are up.")
            }

            Section {
                Toggle("Hide Spoilers", isOn: $model.preferences.hideSpoilers)
            } footer: {
                Text("Blurs the stills, titles and descriptions of episodes you haven't watched yet, on title pages and in Downloads.")
            }

        }
        .formStyle(.grouped)
        .navigationTitle("Playback")
    }
}
