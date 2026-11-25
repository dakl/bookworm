import Combine
import MediaPlayer

/// The media keys, headphone buttons and the Now Playing panel.
@MainActor
final class NowPlaying {
    private let narrator: Narrator
    private var title = ""
    private var updates: Set<AnyCancellable> = []

    init(narrator: Narrator, title: some Publisher<String, Never>) {
        self.narrator = narrator
        let commands = MPRemoteCommandCenter.shared()
        on(commands.playCommand) { $0.play() }
        on(commands.pauseCommand) { $0.pause() }
        on(commands.togglePlayPauseCommand) { $0.toggle() }
        on(commands.previousTrackCommand) { $0.skip(-1) }
        on(commands.nextTrackCommand) { $0.skip(1) }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            DispatchQueue.main.async {
                guard let self, self.narrator.duration > 0 else { return }
                self.narrator.seek(to: event.positionTime / self.narrator.duration)
            }
            return .success
        }
        // After the change, not during it: a published value is announced before it is set.
        title.removeDuplicates().map { [weak self] title in { self?.title = title } }
            .merge(
                with: narrator.$isPlaying.removeDuplicates().map { _ in {} },
                narrator.$currentSentence.removeDuplicates().map { _ in {} },
                narrator.$rate.removeDuplicates().map { _ in {} }
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] change in
                change()
                self?.update()
            }
            .store(in: &updates)
    }

    private func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (Narrator) -> Void) {
        command.addTarget { [weak narrator] _ in
            DispatchQueue.main.async { if let narrator { action(narrator) } }
            return .success
        }
    }

    private func update() {
        let center = MPNowPlayingInfoCenter.default()
        guard narrator.duration > 0 else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyPlaybackDuration: narrator.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: narrator.fraction * narrator.duration,
            MPNowPlayingInfoPropertyPlaybackRate: narrator.isPlaying ? narrator.rate : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: narrator.rate,
        ]
        center.playbackState = narrator.isPlaying ? .playing : .paused
    }
}
