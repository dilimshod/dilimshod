import Foundation

struct Channel: Identifiable, Hashable, Sendable {
    /// Порядковый номер в плейлисте: ссылки и названия в реальных плейлистах повторяются.
    let id: Int
    let name: String
    let group: String?
    let logo: URL?
    let url: URL
    let userAgent: String?

    var favoriteKey: String { url.absoluteString }
}

struct Playlist: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var name: String
    /// `nil`, если плейлист импортирован из файла.
    var source: URL?
    var channelCount: Int
    var updatedAt: Date
    var favorites: Set<String> = []
}

struct ChannelGroup: Identifiable, Hashable, Sendable {
    let name: String
    let channels: [Channel]
    var id: String { name }

    static let ungrouped = "Без группы"

    /// Группирует каналы, сохраняя порядок групп из плейлиста.
    static func make(from channels: [Channel]) -> [ChannelGroup] {
        var order: [String] = []
        var buckets: [String: [Channel]] = [:]
        for channel in channels {
            let name = channel.group ?? ungrouped
            if buckets[name] == nil { order.append(name) }
            buckets[name, default: []].append(channel)
        }
        return order.map { ChannelGroup(name: $0, channels: buckets[$0] ?? []) }
    }
}
