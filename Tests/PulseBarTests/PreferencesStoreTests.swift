import Foundation
import Testing
@testable import PulseBarCore

@Suite("PreferencesStore Persistence Tests")
struct PreferencesStoreTests {
    @Test("Saves, reloads, prunes default, and resets per-app preferences")
    func saveReloadAndReset() {
        let suiteName = "com.rafay.pulsebar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store1 = PreferencesStore(defaults: defaults)
        #expect(store1.preference(for: "com.spotify.client") == AppAudioPreference())

        let custom = AppAudioPreference(
            volume: 0.42,
            isMuted: false,
            preferredOutputDeviceUID: "BuiltInSpeakerDevice"
        )
        store1.setPreference(custom, for: "com.spotify.client")

        // Reload in a fresh instance to verify JSON persistence
        let store2 = PreferencesStore(defaults: defaults)
        let loaded = store2.preference(for: "com.spotify.client")
        #expect(abs(loaded.volume - 0.42) < 0.0001)
        #expect(loaded.isMuted == false)
        #expect(loaded.preferredOutputDeviceUID == "BuiltInSpeakerDevice")

        // Returning to 100% / unmuted / System Default prunes entry cleanly
        store2.setPreference(AppAudioPreference(volume: 1.0, isMuted: false, preferredOutputDeviceUID: nil), for: "com.spotify.client")
        #expect(store2.allPreferences().isEmpty)

        // ResetAll clears multiple saved apps
        store2.setPreference(AppAudioPreference(volume: 0.25, isMuted: true), for: "com.google.Chrome")
        #expect(!store2.allPreferences().isEmpty)
        store2.resetAll()
        #expect(store2.allPreferences().isEmpty)
    }
}
