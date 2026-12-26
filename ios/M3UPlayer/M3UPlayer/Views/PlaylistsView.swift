import SwiftUI
import UniformTypeIdentifiers

struct PlaylistsView: View {
    @Environment(PlaylistStore.self) private var store
    @State private var isAddingLink = false
    @State private var isImporting = false
    @State private var renaming: Playlist?
    @State private var newName = ""

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            List {
                ForEach(store.playlists) { playlist in
                    NavigationLink {
                        PlaylistView(playlistID: playlist.id)
                    } label: {
                        row(playlist)
                    }
                    .swipeActions {
                        Button("Удалить", systemImage: "trash", role: .destructive) {
                            store.delete(playlist.id)
                        }
                        Button("Переименовать", systemImage: "pencil") {
                            newName = playlist.name
                            renaming = playlist
                        }
                    }
                }
            }
            .overlay { if store.playlists.isEmpty { emptyState } }
            .navigationTitle("Плейлисты")
            .toolbar {
                Menu("Добавить", systemImage: "plus") {
                    Button("По ссылке", systemImage: "link") { isAddingLink = true }
                    Button("Из файла", systemImage: "doc") { isImporting = true }
                }
            }
        }
        .sheet(isPresented: $isAddingLink) { AddLinkView() }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.m3uPlaylist, .data]) { result in
            switch result {
            case .success(let url): importFile(url)
            case .failure(let error): store.errorMessage = error.localizedDescription
            }
        }
        .onOpenURL(perform: importFile)
        .alert("Название плейлиста", isPresented: .init(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { playlist in
            TextField("Название", text: $newName)
            Button("Сохранить") { store.rename(playlist.id, to: newName) }
            Button("Отмена", role: .cancel) {}
        }
        .alert("Ошибка", isPresented: .init(
            get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    private func row(_ playlist: Playlist) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(playlist.name).font(.headline)
            Text("Каналов: \(playlist.channelCount) · \(playlist.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Нет плейлистов", systemImage: "list.and.film")
        } description: {
            Text("Добавьте M3U-плейлист по ссылке или из файла.")
        } actions: {
            Button("Добавить по ссылке") { isAddingLink = true }
                .buttonStyle(.borderedProminent)
            Button("Попробовать демо") { store.addDemo() }
        }
    }

    private func importFile(_ url: URL) {
        Task {
            do {
                try await store.add(file: url)
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }
}

private struct AddLinkView: View {
    @Environment(PlaylistStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var name = ""
    @State private var error: String?
    @State private var loading: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section("Ссылка") {
                    TextField("https://example.com/list.m3u", text: $address, axis: .vertical)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section("Название") {
                    TextField("Необязательно", text: $name)
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
            }
            .disabled(loading != nil)
            .navigationTitle("Новый плейлист")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if loading != nil {
                        ProgressView()
                    } else {
                        Button("Добавить", action: add)
                            .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .onDisappear { loading?.cancel() }
        }
    }

    private func add() {
        error = nil
        loading = Task {
            do {
                try await store.add(name: name.trimmingCharacters(in: .whitespaces), address: address)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            loading = nil
        }
    }
}
