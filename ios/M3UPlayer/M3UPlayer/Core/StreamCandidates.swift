import Foundation

enum StreamCandidates {
    /// Адреса, которые стоит попробовать по очереди.
    ///
    /// AVPlayer не воспроизводит «сырой» MPEG-TS по HTTP, но IPTV-панели типа Xtream
    /// обычно отдают тот же канал как HLS по соседнему адресу `.m3u8`.
    static func urls(for url: URL) -> [URL] {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return [url] }
        let path = parts.percentEncodedPath

        if path.lowercased().hasSuffix(".ts") {
            parts.percentEncodedPath = String(path.dropLast(3)) + ".m3u8"
            return parts.url.map { [$0, url] } ?? [url]
        }

        // http://host/user/pass/123 или http://host/live/user/pass/123
        var segments = path.split(separator: "/").map(String.init)
        if segments.count == 4, segments[0] == "live" { segments.removeFirst() }
        if segments.count == 3, segments[2].allSatisfy(\.isNumber) {
            parts.percentEncodedPath = "/live/" + segments.joined(separator: "/") + ".m3u8"
            return parts.url.map { [url, $0] } ?? [url]
        }
        return [url]
    }
}
