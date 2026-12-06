import Foundation
import ServiceManagement

public struct AppAudioPreference: Codable, Equatable, Sendable {
    public var volume: Float
    public var isMuted: Bool
    public var preferredOutputDeviceUID: String?

    public init(
        volume: Float = 1.0,
        isMuted: Bool = false,
        preferredOutputDeviceUID: String? = nil
    ) {
        self.volume = min(max(volume, 0.0), 1.0)
        self.isMuted = isMuted
        self.preferredOutputDeviceUID = preferredOutputDeviceUID
    }

    public var isCustomized: Bool {
        abs(volume - 1.0) > 0.005 || isMuted || preferredOutputDeviceUID != nil
    }
}

public enum MenuBarIconStyle: String, CaseIterable, Codable, Sendable {
    case equalizerCircle = "equalizerCircle"
    case speaker = "speaker"
    case volumePills = "volumePills"

    public var title: String {
        switch self {
        case .equalizerCircle: return "Equalizer Circle"
        case .speaker: return "Speaker"
        case .volumePills: return "Control Pills"
        }
    }
}

public final class PreferencesStore: @unchecked Sendable {
    private static let appPrefsKey = "pulsebar.appAudioPreferences.v1"
    private static let iconStyleKey = "pulsebar.menuBarIconStyle.v1"

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var cache: [String: AppAudioPreference] = [:]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.appPrefsKey),
           let decoded = try? JSONDecoder().decode([String: AppAudioPreference].self, from: data) {
            self.cache = decoded
        }
    }

    public func preference(for bundleID: String) -> AppAudioPreference {
        lock.lock()
        defer { lock.unlock() }
        return cache[bundleID] ?? AppAudioPreference()
    }

    public func setPreference(_ pref: AppAudioPreference, for bundleID: String) {
        lock.lock()
        if pref.isCustomized {
            cache[bundleID] = pref
        } else {
            cache.removeValue(forKey: bundleID)
        }
        let snapshot = cache
        lock.unlock()

        persist(snapshot)
    }

    public func allPreferences() -> [String: AppAudioPreference] {
        lock.lock()
        defer { lock.unlock() }
        return cache
    }

    public func resetAll() {
        lock.lock()
        cache.removeAll()
        lock.unlock()
        defaults.removeObject(forKey: Self.appPrefsKey)
    }

    private func persist(_ snapshot: [String: AppAudioPreference]) {
        if snapshot.isEmpty {
            defaults.removeObject(forKey: Self.appPrefsKey)
            return
        }
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: Self.appPrefsKey)
        }
    }

    public var menuBarIconStyle: MenuBarIconStyle {
        get {
            guard let raw = defaults.string(forKey: Self.iconStyleKey),
                  let style = MenuBarIconStyle(rawValue: raw) else {
                return .equalizerCircle
            }
            return style
        }
        set {
            defaults.set(newValue.rawValue, forKey: Self.iconStyleKey)
            NotificationCenter.default.post(name: .pulseBarIconStyleDidChange, object: nil)
        }
    }

    public var launchAtLoginEnabled: Bool {
        get {
            SMAppService.mainApp.status == .enabled
        }
        set {
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                // Ignore if running outside /Applications during local dev
            }
        }
    }
}

public extension Notification.Name {
    static let pulseBarIconStyleDidChange = Notification.Name("com.rafay.pulsebar.iconStyleDidChange")
}
