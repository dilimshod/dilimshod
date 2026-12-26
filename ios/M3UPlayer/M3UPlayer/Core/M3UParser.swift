import Foundation

enum M3UParser {
    /// Декодирует текст плейлиста: UTF-8, UTF-16 с BOM, иначе Windows-1251.
    static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1251)
    }

    /// `true`, если это не список каналов, а манифест одного HLS-потока.
    static func isHLSManifest(_ text: String) -> Bool {
        text.contains("#EXT-X-STREAM-INF") || text.contains("#EXT-X-TARGETDURATION")
    }

    static func parse(_ text: String, baseURL: URL? = nil) -> [Channel] {
        var channels: [Channel] = []
        var pending = Entry()

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: lineTrim)
            if line.isEmpty { continue }

            if let body = line.dropping(prefix: "#EXTINF:") {
                pending.apply(extinf: body)
            } else if let body = line.dropping(prefix: "#EXTGRP:") {
                pending.group = pending.group ?? body.nonBlank
            } else if let body = line.dropping(prefix: "#EXTVLCOPT:http-user-agent=") {
                pending.userAgent = body.nonBlank
            } else if line.hasPrefix("#") {
                continue
            } else {
                if let channel = pending.channel(id: channels.count, address: line, baseURL: baseURL) {
                    channels.append(channel)
                }
                pending = Entry()
            }
        }
        return channels
    }

    private static let lineTrim = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\u{FEFF}"))

    private struct Entry {
        var name: String?
        var group: String?
        var logo: URL?
        var userAgent: String?

        mutating func apply(extinf body: String) {
            // Запятая внутри кавычек относится к значению атрибута, а не отделяет название.
            var inQuotes = false
            var comma: String.Index?
            for index in body.indices {
                if body[index] == "\"" {
                    inQuotes.toggle()
                } else if body[index] == ",", !inQuotes {
                    comma = index
                    break
                }
            }
            // Непарная кавычка: берём последнюю запятую.
            comma = comma ?? body.lastIndex(of: ",")

            let header = comma.map { body[..<$0] } ?? body[...]
            let attributes = M3UParser.attributes(in: header)
            name = comma.flatMap { String(body[body.index(after: $0)...]).nonBlank }
                ?? attributes["tvg-name"]?.nonBlank
            group = attributes["group-title"]?.nonBlank ?? group
            logo = (attributes["tvg-logo"] ?? attributes["logo"])?.nonBlank.flatMap { URL(string: $0) }
            userAgent = attributes["user-agent"]?.nonBlank ?? userAgent
        }

        func channel(id: Int, address: String, baseURL: URL?) -> Channel? {
            // Формат Kodi: http://host/stream|User-Agent=...&Referer=...
            let parts = address.split(separator: "|", maxSplits: 1)
            guard let first = parts.first,
                  let url = URL(string: String(first), relativeTo: baseURL)?.absoluteURL,
                  url.scheme != nil, url.host != nil
            else { return nil }

            var agent = userAgent
            if agent == nil, parts.count == 2 {
                for option in parts[1].split(separator: "&") {
                    let pair = option.split(separator: "=", maxSplits: 1)
                    if pair.count == 2, pair[0].lowercased() == "user-agent" {
                        agent = String(pair[1]).removingPercentEncoding ?? String(pair[1])
                    }
                }
            }
            let fallback = url.lastPathComponent.nonBlank.flatMap { $0 == "/" ? nil : $0 }
            return Channel(id: id, name: name ?? fallback ?? url.host ?? address,
                           group: group, logo: logo, url: url, userAgent: agent)
        }
    }

    /// Разбирает `key="value"` и `key=value`. Ключи приводятся к нижнему регистру.
    private static func attributes(in header: Substring) -> [String: String] {
        var result: [String: String] = [:]
        var rest = header
        while let equals = rest.firstIndex(of: "=") {
            let key = rest[..<equals].split(separator: " ").last.map { $0.lowercased() } ?? ""
            rest = rest[rest.index(after: equals)...]
            let value: Substring
            if rest.first == "\"" {
                rest = rest.dropFirst()
                let end = rest.firstIndex(of: "\"") ?? rest.endIndex
                value = rest[..<end]
                rest = rest[end...].dropFirst()
            } else {
                let end = rest.firstIndex(of: " ") ?? rest.endIndex
                value = rest[..<end]
                rest = rest[end...]
            }
            if !key.isEmpty { result[key] = String(value) }
        }
        return result
    }
}

private extension String {
    var nonBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    func dropping(prefix: String) -> String? {
        guard let range = range(of: prefix, options: [.anchored, .caseInsensitive]) else { return nil }
        return String(self[range.upperBound...])
    }
}
