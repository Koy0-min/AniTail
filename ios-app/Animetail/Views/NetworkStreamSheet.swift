import SwiftUI

/// Port of Animetail's "Network stream": play a direct link in the built-in player.
struct NetworkStreamSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var referer = ""
    @State private var session: PlaybackSession?

    private var url: URL? {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/video.m3u8", text: $link)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Video URL")
                } footer: {
                    Text("Direct MP4 or HLS (.m3u8) links. Not saved to library or history.")
                }
                Section("Referer (optional)") {
                    TextField("https://example.com/", text: $referer)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .navigationTitle("Network stream")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Play") { play() }.disabled(url == nil)
                }
            }
            .fullScreenCover(item: $session) { VideoPlayerView(session: $0) }
        }
    }

    private func play() {
        guard let url else { return }
        var headers: [String: String] = [:]
        let ref = referer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ref.isEmpty { headers["Referer"] = ref }
        let episode = ExtensionEpisode(number: 1, href: url.absoluteString, title: url.lastPathComponent)
        session = PlaybackSession(
            anime: Anime(id: -1, title: url.host() ?? "Network stream"),
            episode: episode,
            allEpisodes: [episode],
            sources: [StreamSource(url: url, headers: headers, subtitleURL: nil, quality: nil)],
            sourceId: nil,
            sourceName: "Network stream"
        )
    }
}
