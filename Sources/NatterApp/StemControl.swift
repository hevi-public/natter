import Foundation
import MediaPlayer
import NatterAppModel

/// Routes system media remote commands to the mic toggle while a push-to-talk
/// or toggle conversation is running.
///
/// An AirPods stem press reaches third-party macOS apps only one way: as a
/// play/pause media command delivered to the system's current Now Playing
/// app. So while active, this registers the app as Now Playing with a
/// placeholder item — the stem then toggles the mic instead of controlling
/// music. Trade-offs, by design:
///   - a press is a discrete toggle (the OS reserves press-and-hold for
///     Siri / noise control, so true hold-to-talk over the stem is impossible),
///   - whatever music app was Now Playing loses the stem until deactivation,
///   - media keys on the keyboard also route here while active.
/// Only activated for mic modes that use it; open-mic conversations never
/// touch the media session.
@MainActor
final class StemControl: StemControlling {
    private var active = false

    func activate(onToggle: @escaping @MainActor () -> Void) {
        guard !active else { return }
        active = true

        let center = MPRemoteCommandCenter.shared()
        for command in [center.togglePlayPauseCommand, center.playCommand, center.pauseCommand] {
            command.isEnabled = true
            command.addTarget { _ in
                Task { @MainActor in onToggle() }
                return .success
            }
        }

        let info = MPNowPlayingInfoCenter.default()
        info.nowPlayingInfo = [
            MPMediaItemPropertyTitle: "Natter — stem press toggles the mic",
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
        ]
        info.playbackState = .playing
    }

    func deactivate() {
        guard active else { return }
        active = false

        let center = MPRemoteCommandCenter.shared()
        for command in [center.togglePlayPauseCommand, center.playCommand, center.pauseCommand] {
            command.removeTarget(nil)
            command.isEnabled = false
        }

        let info = MPNowPlayingInfoCenter.default()
        info.playbackState = .stopped
        info.nowPlayingInfo = nil
    }
}
