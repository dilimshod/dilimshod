import AVFoundation
import Combine
import Observation

@MainActor @Observable
final class PlayerModel {
    enum State: Equatable {
        case loading, playing, paused
        case failed(String)
    }

    let player = AVPlayer()
    let queue: [Channel]
    private(set) var channel: Channel
    private(set) var state = State.loading

    @ObservationIgnored private var started = false
    @ObservationIgnored private var candidates: [URL] = []
    @ObservationIgnored private var playerObserver: AnyCancellable?
    @ObservationIgnored private var itemObservers: Set<AnyCancellable> = []
    @ObservationIgnored private var timeout: Task<Void, Never>?

    private static let openTimeout = Duration.seconds(20)

    init(queue: [Channel], channel: Channel) {
        self.queue = queue
        self.channel = channel
    }

    /// Повторные вызовы безопасны: экран может появляться снова после полноэкранного режима.
    func start() {
        guard !started else { return }
        started = true
        // Без категории .playback звук пропадает в беззвучном режиме и в фоне.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        open(channel)
        playerObserver = player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in self?.update(status) }
    }

    func open(_ channel: Channel) {
        self.channel = channel
        guard ["http", "https"].contains(channel.url.scheme?.lowercased()) else {
            fail("Протокол \(channel.url.scheme ?? "") не поддерживается в iOS.")
            return
        }
        state = .loading
        candidates = StreamCandidates.urls(for: channel.url)
        playNextCandidate(after: nil)
    }

    func retry() { open(channel) }

    var hasPrevious: Bool { neighbor(-1) != nil }
    var hasNext: Bool { neighbor(1) != nil }
    func previous() { neighbor(-1).map(open) }
    func next() { neighbor(1).map(open) }

    private func neighbor(_ offset: Int) -> Channel? {
        guard let index = queue.firstIndex(where: { $0.id == channel.id }),
              queue.indices.contains(index + offset) else { return nil }
        return queue[index + offset]
    }

    private func playNextCandidate(after error: Error?) {
        guard !candidates.isEmpty else {
            var message = "Канал недоступен или использует формат, который iOS не воспроизводит."
            if let error { message += "\n\(error.localizedDescription)" }
            fail(message)
            return
        }
        clearItemObservers()

        let options = channel.userAgent.map { [AVURLAssetHTTPUserAgentKey: $0] }
        let item = AVPlayerItem(asset: AVURLAsset(url: candidates.removeFirst(), options: options))
        item.externalMetadata = [title(channel.name)]

        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] status in
                switch status {
                case .readyToPlay: self?.timeout?.cancel()
                case .failed: self?.playNextCandidate(after: item?.error)
                default: break
                }
            }
            .store(in: &itemObservers)

        NotificationCenter.default
            .publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                self?.playNextCandidate(
                    after: note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)
            }
            .store(in: &itemObservers)

        timeout = Task { [weak self] in
            try? await Task.sleep(for: Self.openTimeout)
            guard !Task.isCancelled else { return }
            self?.playNextCandidate(after: URLError(.timedOut))
        }

        player.replaceCurrentItem(with: item)
        player.play()
    }

    private func update(_ status: AVPlayer.TimeControlStatus) {
        if case .failed = state { return }
        switch status {
        case .playing: state = .playing
        case .paused: state = .paused
        default: state = .loading
        }
    }

    private func fail(_ message: String) {
        clearItemObservers()
        state = .failed(message)
        player.replaceCurrentItem(with: nil)
    }

    private func clearItemObservers() {
        timeout?.cancel()
        itemObservers.removeAll()
    }

    private func title(_ text: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = .commonIdentifierTitle
        item.value = text as NSString
        item.extendedLanguageTag = "und"
        return item
    }
}
