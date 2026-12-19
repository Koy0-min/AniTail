import SwiftUI

/// Poster-style card used on the home feed, search results, and library.
struct AnimeCard: View {
    let anime: Anime

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AsyncImage(url: anime.coverImageURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                case .failure:
                    placeholder(systemImage: "exclamationmark.triangle")
                case .empty:
                    placeholder(systemImage: "photo")
                        .overlay { ProgressView() }
                @unknown default:
                    placeholder(systemImage: "photo")
                }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text(anime.title)
                .font(.footnote.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            HStack(spacing: 6) {
                if let score = anime.averageScore {
                    Label("\(score)", systemImage: "star.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.yellow)
                }
                if let format = anime.formatLabel {
                    Text(format)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func placeholder(systemImage: String) -> some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(.quaternary)
            .overlay {
                Image(systemName: systemImage)
                    .foregroundStyle(.secondary)
            }
    }
}

#Preview {
    AnimeCard(
        anime: Anime(
            id: 1,
            title: "Sample Anime With A Really Long Title That Wraps",
            averageScore: 82,
            format: "TV"
        )
    )
    .frame(width: 140)
    .padding()
}