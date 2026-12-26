import Foundation
import Observation

enum PlaylistError: LocalizedError {
    case badAddress
    case http(Int)
    case unreadable
    case empty
    case hlsFile

    var errorDescription: String? {
        switch self {
        case .badAddress: "Проверьте адрес: нужна ссылка вида http://… или https://…"
        case .http(let code): "Сервер ответил ошибкой \(code)."
        case .unreadable: "Не удалось прочитать текст плейлиста."
        case .empty: "В файле не найдено ни одного канала. Возможно, это не M3U-плейлист."
        case .hlsFile: "Это фрагмент одного HLS-потока, а не список каналов. Добавьте его по ссылке."
        }
    }
}

@MainActor @Observable
final class PlaylistStore {
    private(set) var playlists: [Playlist] = []
    /// Ошибка, которую нужно показать пользователю.
    var errorMessage: String?

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var cache: [UUID: [Channel]] = [:]
    private var indexURL: URL { folder.appending(path: "index.json") }

    init(folder: URL = .applicationSupportDirectory.appending(path: "Playlists")) {
        self.folder = folder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: indexURL.path) {
                playlists = try JSONDecoder().decode([Playlist].self, from: Data(contentsOf: indexURL))
            }
        } catch {
            // Не затираем повреждённый файл при следующем сохранении.
            try? FileManager.default.moveItem(
                at: indexURL, to: folder.appending(path: "index-\(UUID().uuidString).broken"))
            errorMessage = "Не удалось загрузить сохранённые плейлисты: \(error.localizedDescription)"
        }
    }

    // MARK: - Добавление

    func add(name: String, address: String) async throws {
        let url = try Self.normalize(address)
        let content = try await Self.download(url)
        try insert(name: name.isEmpty ? (url.host ?? "Плейлист") : name, source: url, content: content)
    }

    func add(file: URL) async throws {
        let content = try await Self.read(file)
        try insert(name: file.deletingPathExtension().lastPathComponent, source: nil, content: content)
    }

    func addDemo() {
        do {
            let content = try Self.makeContent(Data(Self.demo.utf8), source: nil)
            try insert(name: "Демо", source: nil, content: content)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Чтение и изменение

    func channels(of id: UUID) async throws -> [Channel] {
        if let cached = cache[id] { return cached }
        guard let playlist = playlists.first(where: { $0.id == id }) else { return [] }
        let channels = try await Self.parseSaved(contentURL(id), source: playlist.source)
        cache[id] = channels
        return channels
    }

    /// Загружает плейлист заново. При ошибке сохранённая копия остаётся нетронутой.
    func refresh(_ id: UUID) async throws {
        guard let source = playlists.first(where: { $0.id == id })?.source else { return }
        let content = try await Self.download(source)
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        try content.data.write(to: contentURL(id), options: .atomic)
        cache[id] = content.channels
        playlists[index].channelCount = content.channels.count
        playlists[index].updatedAt = .now
        save()
    }

    func rename(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].name = name
        save()
    }

    func delete(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        cache[id] = nil
        save()
        try? FileManager.default.removeItem(at: contentURL(id))
    }

    func isFavorite(_ channel: Channel, in id: UUID) -> Bool {
        playlists.first { $0.id == id }?.favorites.contains(channel.favoriteKey) ?? false
    }

    func toggleFavorite(_ channel: Channel, in id: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        if playlists[index].favorites.remove(channel.favoriteKey) == nil {
            playlists[index].favorites.insert(channel.favoriteKey)
        }
        save()
    }

    // MARK: - Внутреннее

    private struct Content: Sendable {
        let data: Data
        let channels: [Channel]
    }

    private func contentURL(_ id: UUID) -> URL { folder.appending(path: "\(id.uuidString).m3u") }

    private func insert(name: String, source: URL?, content: Content) throws {
        let playlist = Playlist(name: name, source: source,
                                channelCount: content.channels.count, updatedAt: .now)
        try content.data.write(to: contentURL(playlist.id), options: .atomic)
        cache[playlist.id] = content.channels
        playlists.append(playlist)
        save()
    }

    private func save() {
        do {
            try JSONEncoder().encode(playlists).write(to: indexURL, options: .atomic)
        } catch {
            errorMessage = "Не удалось сохранить изменения: \(error.localizedDescription)"
        }
    }

    nonisolated static func normalize(_ address: String) throws -> URL {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, !text.contains("://") { text = "http://" + text }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host?.isEmpty == false
        else { throw PlaylistError.badAddress }
        return url
    }

    // Функции ниже nonisolated async: загрузка и разбор идут не в главном потоке.

    private nonisolated static func download(_ url: URL) async throws -> Content {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw PlaylistError.http(http.statusCode)
        }
        return try makeContent(data, source: url)
    }

    private nonisolated static func read(_ file: URL) async throws -> Content {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        return try makeContent(Data(contentsOf: file), source: nil)
    }

    private nonisolated static func parseSaved(_ file: URL, source: URL?) async throws -> [Channel] {
        try makeContent(Data(contentsOf: file), source: source).channels
    }

    private nonisolated static func makeContent(_ data: Data, source: URL?) throws -> Content {
        guard let text = M3UParser.decode(data) else { throw PlaylistError.unreadable }
        if M3UParser.isHLSManifest(text) {
            // Ссылка ведёт сразу на поток: показываем её как единственный канал.
            guard let source else { throw PlaylistError.hlsFile }
            let channel = Channel(id: 0, name: source.lastPathComponent, group: nil,
                                  logo: nil, url: source, userAgent: nil)
            return Content(data: data, channels: [channel])
        }
        let channels = M3UParser.parse(text, baseURL: source)
        if channels.isEmpty { throw PlaylistError.empty }
        return Content(data: data, channels: channels)
    }

    /// Открытые тестовые потоки Apple и Mux.
    private nonisolated static let demo = """
    #EXTM3U
    #EXTINF:-1 group-title="Apple",BipBop 16x9
    https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_16x9/bipbop_16x9_variant.m3u8
    #EXTINF:-1 group-title="Apple",BipBop fMP4
    https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8
    #EXTINF:-1 group-title="Mux",Big Buck Bunny
    https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8
    """
}
