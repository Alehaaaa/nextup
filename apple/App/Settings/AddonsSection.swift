import SwiftUI
import NextupKit

struct AddonsSection: View {
    @Environment(AppModel.self) private var model
    @State private var url = ""
    @State private var installing = false
    @State private var message: String?

    var body: some View {
        @Bindable var model = model
        Section {
            ForEach($model.addons) { $addon in
                Toggle(isOn: $addon.enabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(addon.manifest.name)
                        Text(capabilities(addon)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { model.removeAddons(at: $0) }
            .onMove { model.moveAddons(from: $0, to: $1) }

            HStack {
                TextField("Addon URL (https:// or stremio://)", text: $url)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                Button(installing ? "Installing…" : "Install") { Task { await install(url) } }
                    .disabled(url.isEmpty || installing)
            }
            if !model.addons.contains(where: { $0.manifest.id == "com.linvo.cinemeta" }) {
                Button("Install Cinemeta (catalogs and metadata)") {
                    Task { await install("https://v3-cinemeta.strem.io/manifest.json") }
                }
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("Addons")
        } footer: {
            Text("Addons are asked for streams in this order. Swipe to remove, drag to reorder.")
        }
    }

    private func capabilities(_ addon: InstalledAddon) -> String {
        let names = addon.manifest.resources.map(\.name)
        return (["v" + addon.manifest.version] + names).joined(separator: " · ")
    }

    private func install(_ raw: String) async {
        installing = true
        defer { installing = false }
        do {
            try await model.install(addonURL: raw)
            url = ""
            message = "Installed."
        } catch {
            message = error.localizedDescription
        }
    }
}
