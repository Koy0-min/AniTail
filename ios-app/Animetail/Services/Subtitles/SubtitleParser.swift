import Foundation

struct SubtitleCue: Identifiable, Hashable {
    let id = UUID()
    let start: TimeInterval
    let end: TimeInterval
    let text: String
}

/// Lightweight WebVTT (`.vtt`) and SubRip (`.srt`) downloader & parser for
/// rendering external softsubs on top of `AVPlayer`.
enum SubtitleParser {
    static func load(from url: URL, headers: [String: String] = [:]) async throws -> [SubtitleCue] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        let (data, _) = try await URLSession.shared.data(for: request)
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        return parse(text)
    }

    static func parse(_ raw: String) -> [SubtitleCue] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")

        var cues: [SubtitleCue] = []
        for block in blocks {
            let lines = block
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else {
                continue
            }
            let timingLine = lines[timingIndex]
            let parts = timingLine.components(separatedBy: "-->")
            guard parts.count == 2,
                  let start = parseTimestamp(parts[0]),
                  let end = parseTimestamp(parts[1])
            else { continue }

            let payloadLines = lines.dropFirst(timingIndex + 1)
            let joined = payloadLines.joined(separator: "\n")
            let cleaned = stripTags(joined).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                cues.append(SubtitleCue(start: start, end: end, text: cleaned))
            }
        }
        return cues.sorted { $0.start < $1.start }
    }

    static func activeText(in cues: [SubtitleCue], at time: TimeInterval) -> String? {
        for cue in cues {
            if time >= cue.start && time <= cue.end {
                return cue.text
            }
            if cue.start > time {
                break
            }
        }
        return nil
    }

    private static func parseTimestamp(_ raw: String) -> TimeInterval? {
        // Strip VTT cue settings after the timestamp (e.g. "00:01:02.000 align:start").
        let token = raw.trimmingCharacters(in: .whitespaces)
            .split(separator: " ")
            .first
            .map(String.init) ?? ""
        let normalized = token.replacingOccurrences(of: ",", with: ".")
        let pieces = normalized.split(separator: ":").compactMap { Double($0) }
        switch pieces.count {
        case 3:
            return pieces[0] * 3600 + pieces[1] * 60 + pieces[2]
        case 2:
            return pieces[0] * 60 + pieces[1]
        default:
            return nil
        }
    }

    private static func stripTags(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\{\\\\[^}]+\\}", with: "", options: .regularExpression)
    }
}
