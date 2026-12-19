import SwiftUI

struct HomeView: View {
    @Environment(LibraryStore.self) private var library
    @State private var trending: [Anime] = []
    @State private var season: [Anime] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && trending.isEmpty {
                    loadingState
                } else if let errorMessage, trending.isEmpty {
                    errorState(errorMessage)
                } else {
                    feed
                }
            }
            .navigationTitle("Home")
            .navigationDestination(for: Anime.self) { AnimeDetailView(anime: $0) }
            .refreshable { await load() }
            .task {
                if trending.isEmpty {
                    await load()
                }
            }
        }
    }

    private var feed: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                section("Trending Now") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 12) {
                            ForEach(trending) { anime in
                                NavigationLink(value: anime) {
                                    AnimeCard(anime: anime)
                                        .frame(width: 130)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .scrollClipDisabled()
                    }
                }

                if !library.inProgress.isEmpty {
                    section("Continue Watching") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 12) {
                                ForEach(library.inProgress) { entry in
                                    NavigationLink(value: entry.summaryAnime()) {
                                        continueWatchingCard(for: entry)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .scrollClipDisabled()
                        }
                    }
                }

                section("This Season") {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 140), spacing: 12)],
                        spacing: 16
                    ) {
                        ForEach(season) { anime in
                            NavigationLink(value: anime) {
                                AnimeCard(anime: anime)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
    }

    private var loadingState: some View {
        ProgressView("Loading…")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorState(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Couldn't load home", systemImage: "wifi.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button("Retry") { Task { await load() } }
        }
    }

    private func continueWatchingCard(for entry: LibraryEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            AnimeCard(anime: entry.summaryAnime())
                .frame(width: 130)
            HStack(spacing: 4) {
                Image(systemName: "play.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(Theme.brand)
                Text(entry.progressText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func section<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.title3.bold())
            content()
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            async let trendingResult = AniListClient.shared.trending()
            async let seasonResult = AniListClient.shared.currentSeason()
            trending = try await trendingResult
            season = try await seasonResult
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

#Preview {
    HomeView()
        .environment(LibraryStore(fileName: "preview-home.json"))
}