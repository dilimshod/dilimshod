import SwiftUI

struct PlayerView: View {
    let playlistID: UUID
    @State private var model: PlayerModel
    @Environment(PlaylistStore.self) private var store
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    init(playlistID: UUID, queue: [Channel], channel: Channel) {
        self.playlistID = playlistID
        _model = State(initialValue: PlayerModel(queue: queue, channel: channel))
    }

    private var isLandscape: Bool { verticalSizeClass == .compact }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                video
                    .frame(height: isLandscape ? geometry.size.height : geometry.size.width * 9 / 16)
                if !isLandscape {
                    controls
                    Divider()
                    queueList
                }
            }
        }
        .background(isLandscape ? Color.black : Color(.systemBackground))
        .navigationTitle(model.channel.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isLandscape ? .hidden : .visible, for: .navigationBar)
        .task { model.start() }
    }

    private var video: some View {
        ZStack {
            Color.black
            VideoView(player: model.player)
            if case .failed(let message) = model.state {
                VStack(spacing: 12) {
                    Text(message)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                    Button("Повторить", systemImage: "arrow.clockwise") { model.retry() }
                        .buttonStyle(.borderedProminent)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .foregroundStyle(.white)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.channel.name).font(.headline).lineLimit(1)
                Text(status)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("playerStatus")
            }
            Spacer()
            Button("Предыдущий канал", systemImage: "backward.end.fill") { model.previous() }
                .disabled(!model.hasPrevious)
            Button("Следующий канал", systemImage: "forward.end.fill") { model.next() }
                .disabled(!model.hasNext)
            FavoriteButton(channel: model.channel, playlistID: playlistID)
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .padding()
    }

    private var status: String {
        switch model.state {
        case .loading: "Загрузка…"
        case .playing: "Воспроизведение"
        case .paused: "Пауза"
        case .failed: "Ошибка"
        }
    }

    private var queueList: some View {
        ScrollViewReader { proxy in
            List(model.queue) { channel in
                Button { model.open(channel) } label: {
                    ChannelRow(channel: channel, isCurrent: channel.id == model.channel.id)
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
            .onAppear { proxy.scrollTo(model.channel.id, anchor: .center) }
            .onChange(of: model.channel.id) { _, id in withAnimation { proxy.scrollTo(id) } }
        }
    }
}
