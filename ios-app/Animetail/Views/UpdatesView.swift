import SwiftUI

/// Port of Android `UpdatesScreen`. Populated by library update once
/// extension-backed episode fetching lands; until then it shows Android's empty state.
struct UpdatesView: View {
    @State private var segment = 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("Type", selection: $segment) {
                Text("Anime").tag(0)
                Text("Manga").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)

            ContentUnavailableView {
                Label("No recent updates", systemImage: "bell.slash")
            } description: {
                Text("New episodes and chapters from your library will appear here after a library update.")
            }
            .frame(maxHeight: .infinity)
        }
        .navigationTitle("Updates")
    }
}
