import SwiftUI

/// Группы каналов одного плейлиста и поиск по всем каналам.
struct PlaylistView: View {
    let playlistID: UUID
    @Environment(PlaylistStore.self) private var store
    @State private var channels: [Channel] = []
    @State private var groups: [ChannelGroup] = []
    @State private var isLoading = true
    @State private var query = ""
    @State private var found: [Channel]?
    @State private var selection: Channel?

    private var playlist: Playlist? { store.playlists.first { $0.id == playlistID } }
    private var favorites: [Channel] {
        guard let keys = playlist?.favorites, !keys.isEmpty else { return [] }
        return channels.filter { keys.contains($0.favoriteKey) }
    }

    var body: some View {
        List {
            if let found {
                ChannelRows(channels: found, playlistID: playlistID, selection: $selection)
            } else if !channels.isEmpty {
                Section {
                    link("Избранное", icon: "star.fill", count: favorites.count) { favorites }
                    link("Все каналы", icon: "tv", count: channels.count) { channels }
                }
                Section("Группы") {
                    ForEach(groups) { group in
                        link(group.name, icon: "folder", count: group.channels.count) { group.channels }
                    }
                }
            }
        }
        .overlay {
            if isLoading {
                ProgressView()
            } else if let found, found.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .navigationTitle(playlist?.name ?? "")
        .searchable(text: $query, prompt: "Поиск по всем каналам")
        .channelSearch(query: query, in: channels, result: $found)
        .navigationDestination(item: $selection) { channel in
            PlayerView(playlistID: playlistID, queue: found ?? channels, channel: channel)
        }
        .toolbar {
            if playlist?.source != nil {
                Button("Обновить", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    .disabled(isLoading)
            }
        }
        .task { await load() }
    }

    private func link(_ title: String, icon: String, count: Int,
                      channels: @escaping () -> [Channel]) -> some View {
        NavigationLink {
            ChannelListView(title: title, channels: channels(), playlistID: playlistID)
        } label: {
            Label(title, systemImage: icon).badge(count)
        }
    }

    private func load() async {
        do {
            channels = try await store.channels(of: playlistID)
            groups = ChannelGroup.make(from: channels)
        } catch {
            store.errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func refresh() async {
        isLoading = true
        do {
            try await store.refresh(playlistID)
        } catch {
            store.errorMessage = "Плейлист не обновлён. \(error.localizedDescription)"
        }
        await load()
    }
}
