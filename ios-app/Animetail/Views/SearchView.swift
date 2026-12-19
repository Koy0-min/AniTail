import SwiftUI

struct SearchView: View {
    @State private var query = ""
    @State private var filters = SearchFilters()
    @State private var showFilters = false
    @State private var results: [Anime] = []
    @State private var isLoading = false
    @State private var hasSearched = false
    @State private var errorMessage: String?

    /// `.task(id:)` re-runs the search whenever the query or filters change.
    private var searchKey: String {
        "\(query)|\(filters)"
    }

    private var filterTitle: String {
        filters.activeCount > 0 ? "Filters (\(filters.activeCount))" : "Filters"
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && results.isEmpty {
                    ProgressView("Searching…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, results.isEmpty {
                    errorState(errorMessage)
                } else if results.isEmpty {
                    emptyState
                } else {
                    resultsGrid
                }
            }
            .navigationTitle("Search")
            .searchable(text: $query, prompt: "Title, genre…")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showFilters = true
                    } label: {
                        Label(filterTitle, systemImage: "line.3.horizontal.decrease.circle")
                    }
                }
            }
            .navigationDestination(for: Anime.self) { AnimeDetailView(anime: $0) }
            .sheet(isPresented: $showFilters) {
                NavigationStack {
                    SearchFilterSheet(filters: $filters)
                }
            }
            .task(id: searchKey) { await runSearch() }
        }
    }

    private var resultsGrid: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 140), spacing: 12)],
                spacing: 16
            ) {
                ForEach(results) { anime in
                    NavigationLink(value: anime) {
                        AnimeCard(anime: anime)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(hasSearched ? "No results" : "Search anime", systemImage: "magnifyingglass")
        } description: {
            Text(
                hasSearched
                    ? "Nothing matched the current search and filters. Try adjusting them."
                    : "Find shows through AniList's public catalog — search or open Filters."
            )
        }
    }

    private func errorState(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Search failed", systemImage: "wifi.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button("Retry") { Task { await runSearch() } }
        }
    }

    private func runSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Filters alone are enough to search — no minimum query length then.
        guard trimmed.count >= 2 || filters.activeCount > 0 else {
            results = []
            errorMessage = nil
            hasSearched = false
            return
        }

        // Debounce so typing doesn't fire a request per keystroke.
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled else { return }

        isLoading = true
        defer {
            isLoading = false
            hasSearched = true
        }
        do {
            results = try await AniListClient.shared.search(trimmed, filters: filters)
            errorMessage = nil
        } catch {
            results = []
            errorMessage = error.localizedDescription
        }
    }
}

/// Filter editor presented from the Search toolbar. Changes apply live (the
/// search behind the sheet re-runs via its `task(id:)`); Done just dismisses.
private struct SearchFilterSheet: View {
    @Binding var filters: SearchFilters
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section("Genres") {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 100), spacing: 8)],
                    spacing: 8
                ) {
                    ForEach(SearchFilters.genreOptions, id: \.self) { genre in
                        genreChip(genre)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Format") {
                Picker("Format", selection: $filters.format) {
                    Text("Any").tag(String?.none)
                    ForEach(SearchFilters.formatOptions) { option in
                        Text(option.label).tag(String?.some(option.value))
                    }
                }
            }

            Section("Status") {
                Picker("Status", selection: $filters.status) {
                    Text("Any").tag(String?.none)
                    ForEach(SearchFilters.statusOptions) { option in
                        Text(option.label).tag(String?.some(option.value))
                    }
                }
            }

            Section("Sort by") {
                Picker("Sort", selection: $filters.sort) {
                    Text("Relevance (default)").tag(String?.none)
                    ForEach(SearchFilters.sortOptions) { option in
                        Text(option.label).tag(String?.some(option.value))
                    }
                }
            }
        }
        .navigationTitle("Filters")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Reset") { filters = SearchFilters() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }

    private func genreChip(_ genre: String) -> some View {
        let selected = filters.genres.contains(genre)
        return Text(genre)
            .font(.caption)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(
                Capsule().fill(selected ? Theme.brand.opacity(0.2) : Color(.secondarySystemBackground))
            )
            .overlay {
                Capsule().strokeBorder(selected ? Theme.brand : .clear, lineWidth: 1)
            }
            .foregroundStyle(selected ? Theme.brand : .primary)
            .contentShape(Capsule())
            .onTapGesture { toggleGenre(genre) }
    }

    private func toggleGenre(_ genre: String) {
        if let index = filters.genres.firstIndex(of: genre) {
            filters.genres.remove(at: index)
        } else {
            filters.genres.append(genre)
        }
    }
}

#Preview {
    SearchView()
}