import SwiftUI

struct ChannelRow: View {
    let channel: Channel
    var isCurrent = false

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: channel.logo) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Image(systemName: "tv").foregroundStyle(.secondary)
            }
            .frame(width: 44, height: 32)
            .accessibilityHidden(true)
            Text(channel.name)
                .fontWeight(isCurrent ? .semibold : .regular)
                .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                .lineLimit(2)
            Spacer(minLength: 0)
            if isCurrent {
                Image(systemName: "play.fill")
                    .foregroundStyle(.tint)
                    .accessibilityLabel("Сейчас воспроизводится")
            }
        }
        .contentShape(.rect)
    }
}

struct FavoriteButton: View {
    let channel: Channel
    let playlistID: UUID
    @Environment(PlaylistStore.self) private var store

    var body: some View {
        let isFavorite = store.isFavorite(channel, in: playlistID)
        Button(isFavorite ? "Убрать из избранного" : "В избранное",
               systemImage: isFavorite ? "star.fill" : "star") {
            store.toggleFavorite(channel, in: playlistID)
        }
        .tint(.yellow)
    }
}

/// Строки каналов внутри `List`; нажатие открывает плеер через `selection`.
struct ChannelRows: View {
    let channels: [Channel]
    let playlistID: UUID
    @Binding var selection: Channel?

    var body: some View {
        ForEach(channels) { channel in
            Button { selection = channel } label: { ChannelRow(channel: channel) }
                .buttonStyle(.plain)
                .swipeActions { FavoriteButton(channel: channel, playlistID: playlistID) }
        }
    }
}

/// Содержимое одной группы, всех каналов или избранного.
struct ChannelListView: View {
    let title: String
    let channels: [Channel]
    let playlistID: UUID
    @State private var query = ""
    @State private var found: [Channel]?
    @State private var selection: Channel?

    private var visible: [Channel] { found ?? channels }

    var body: some View {
        List { ChannelRows(channels: visible, playlistID: playlistID, selection: $selection) }
            .listStyle(.plain)
            .overlay {
                if channels.isEmpty {
                    ContentUnavailableView("Здесь пусто", systemImage: "star",
                                           description: Text("Смахните канал влево и нажмите на звезду."))
                } else if visible.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Название канала")
            .channelSearch(query: query, in: channels, result: $found)
            .navigationDestination(item: $selection) { channel in
                PlayerView(playlistID: playlistID, queue: visible, channel: channel)
            }
    }
}

private struct ChannelSearch: ViewModifier {
    let query: String
    let channels: [Channel]
    @Binding var result: [Channel]?

    private struct Key: Equatable {
        let query: String
        let channels: [Channel]
    }

    func body(content: Content) -> some View {
        content.task(id: Key(query: query, channels: channels)) {
            let text = query.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { result = nil; return }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let matches = await Self.filter(channels, by: text)
            if !Task.isCancelled { result = matches }
        }
    }

    // В плейлистах бывают десятки тысяч каналов, поэтому ищем не в главном потоке.
    private nonisolated static func filter(_ channels: [Channel], by text: String) async -> [Channel] {
        channels.filter { $0.name.localizedStandardContains(text) }
    }
}

extension View {
    /// Ищет с задержкой; `result` равен `nil`, когда запрос пуст.
    func channelSearch(query: String, in channels: [Channel], result: Binding<[Channel]?>) -> some View {
        modifier(ChannelSearch(query: query, channels: channels, result: result))
    }
}
