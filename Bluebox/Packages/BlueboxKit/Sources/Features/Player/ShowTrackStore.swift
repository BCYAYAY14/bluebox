import Domain
import Persistence
import Playback

/// Keeps a profile's audio and subtitle picks per show across players: each
/// play opens a new `PlayerSession`, whose own memory ends with it, so a pick
/// (or Off) made in one episode would be lost on the next.
extension AppModel {
    /// The current profile's picks, by show (`AppSettings.showKey`).
    var showTrackMemory: ShowTrackMemory {
        _ = showTrackRevision
        return prefs.value(ShowTrackMemory.self, for: ProfileSettingKey.showTracks(currentProfileID)) ?? ShowTrackMemory()
    }

    func updateShowTracks(_ change: (inout ShowTrackMemory) -> Void) {
        var memory = showTrackMemory
        change(&memory)
        prefs.set(memory, for: ProfileSettingKey.showTracks(currentProfileID))
        showTrackRevision += 1
    }

    /// Hands `session` the show's picks as each item starts, and keeps every pick made in it.
    func keepShowTracks(on session: PlayerSession) {
        session.showTrackChoices = { [weak self] key in
            self?.showTrackMemory.entry(for: AppSettings.showKey(for: key))
        }
        let profile = currentProfileID
        session.onTrackChosen = { [weak self] key, audio, subtitle in
            guard let self, self.currentProfileID == profile else { return }
            // An episode's language stays local until the viewer saves it.
            // Explicit Off and the existing audio and movie choices still stick.
            if key.seriesKey != nil, let subtitle, !subtitle.isOff { return }
            updateShowTracks { $0.remember(audio: audio, subtitle: subtitle, for: AppSettings.showKey(for: key)) }
        }
        // A subtitle file chosen for a title is kept with it (`KeptSubtitleStore`).
        session.onSubtitleFileChosen = { [weak session] key, url in
            _ = try? KeptSubtitleStore.shared.keep(url, for: key, duration: session?.snapshot.duration)
        }
    }
}
