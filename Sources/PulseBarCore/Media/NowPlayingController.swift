import AppKit
import ApplicationServices
import Foundation
import Observation

public struct NowPlayingItem: Equatable {
    public let bundleID: String
    public var appName: String
    public var title: String
    public var subtitle: String
    public var isPlaying: Bool
    public var icon: NSImage
}

@MainActor
@Observable
public final class NowPlayingController {
    public private(set) var currentItem: NowPlayingItem?

    private static let nxKeyTypePlay: Int32 = 16
    private static let nxKeyTypeNext: Int32 = 17
    private static let nxKeyTypePrevious: Int32 = 18

    private var spotifyObserver: NSObjectProtocol?
    private var musicObserver: NSObjectProtocol?
    private var notifiedTrackItem: NowPlayingItem?
    private var activeAudioFallbackItem: NowPlayingItem?
    private let scriptQueue = DispatchQueue(label: "com.rafay.pulsebar.applescript", qos: .userInitiated)

    public init() {}

    public func start() {
        let dnc = DistributedNotificationCenter.default()

        spotifyObserver = dnc.addObserver(
            forName: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            let info = Self.extractStringFields(from: note.userInfo)
            MainActor.assumeIsolated {
                self?.handlePlayerNotification(
                    bundleID: "com.spotify.client",
                    defaultAppName: "Spotify",
                    info: info
                )
            }
        }

        musicObserver = dnc.addObserver(
            forName: NSNotification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            let info = Self.extractStringFields(from: note.userInfo)
            MainActor.assumeIsolated {
                self?.handlePlayerNotification(
                    bundleID: "com.apple.Music",
                    defaultAppName: "Music",
                    info: info
                )
            }
        }
    }

    public func stop() {
        let dnc = DistributedNotificationCenter.default()
        if let obs = spotifyObserver {
            dnc.removeObserver(obs)
            spotifyObserver = nil
        }
        if let obs = musicObserver {
            dnc.removeObserver(obs)
            musicObserver = nil
        }
    }

    nonisolated private static func extractStringFields(from userInfo: [AnyHashable: Any]?) -> [String: String] {
        guard let userInfo else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in userInfo {
            guard let key = k as? String else { continue }
            if let str = v as? String {
                out[key] = str
            }
        }
        return out
    }

    private func handlePlayerNotification(
        bundleID: String,
        defaultAppName: String,
        info: [String: String]
    ) {
        let state = (info["Player State"] ?? "").lowercased()
        if state == "stopped" || state.isEmpty {
            if notifiedTrackItem?.bundleID == bundleID {
                notifiedTrackItem = nil
                recomputeCurrentItem()
            }
            return
        }

        let title = info["Name"] ?? defaultAppName
        let artist = info["Artist"] ?? ""
        let album = info["Album"] ?? ""
        let subtitle = !artist.isEmpty ? artist : (!album.isEmpty ? album : defaultAppName)
        let isPlaying = (state == "playing")

        let icon = appIcon(forBundleID: bundleID)
        notifiedTrackItem = NowPlayingItem(
            bundleID: bundleID,
            appName: defaultAppName,
            title: title,
            subtitle: subtitle,
            isPlaying: isPlaying,
            icon: icon
        )
        recomputeCurrentItem()
    }

    /// Updates fallback Now Playing state from CoreAudio's live active-output app list
    /// so browsers (Safari, Chrome, Arc) and video players (VLC, IINA) always get media controls.
    public func updateFromActiveAudioApps(_ apps: [ManagedAudioApp]) {
        // Check if notified player quit
        if let notified = notifiedTrackItem,
           NSRunningApplication.runningApplications(withBundleIdentifier: notified.bundleID).isEmpty {
            notifiedTrackItem = nil
        }

        // Prefer actively outputting media/browser apps over communication apps
        let communicationBundles: Set<String> = [
            "us.zoom.xos",
            "com.hnc.Discord",
            "com.tinyspeck.slackmacgap",
            "com.microsoft.teams2",
            "com.apple.FaceTime"
        ]

        let playingApps = apps.filter { $0.isRunningOutput && !communicationBundles.contains($0.id) }
        if let primary = playingApps.first {
            activeAudioFallbackItem = NowPlayingItem(
                bundleID: primary.id,
                appName: primary.displayName,
                title: primary.displayName,
                subtitle: "Playing Audio",
                isPlaying: true,
                icon: primary.icon
            )
        } else if let prev = activeAudioFallbackItem,
                  apps.contains(where: { $0.id == prev.bundleID }) {
            // Keep paused state briefly while app remains in session list
            var paused = prev
            paused.isPlaying = false
            paused.subtitle = "Paused"
            activeAudioFallbackItem = paused
        } else {
            activeAudioFallbackItem = nil
        }

        recomputeCurrentItem()
    }

    private func recomputeCurrentItem() {
        if let notified = notifiedTrackItem, notified.isPlaying {
            currentItem = notified
        } else if let fallback = activeAudioFallbackItem, fallback.isPlaying {
            if let notified = notifiedTrackItem, notified.bundleID == fallback.bundleID {
                var merged = notified
                merged.isPlaying = true
                currentItem = merged
            } else {
                currentItem = fallback
            }
        } else if let notified = notifiedTrackItem {
            currentItem = notified
        } else {
            currentItem = activeAudioFallbackItem
        }
    }

    // MARK: - Transport Actions

    public func togglePlayPause() {
        guard let item = currentItem else { return }
        if item.bundleID == "com.spotify.client" || item.bundleID == "com.apple.Music" {
            var updated = item
            updated.isPlaying.toggle()
            currentItem = updated
            if notifiedTrackItem?.bundleID == item.bundleID {
                notifiedTrackItem = updated
            }
            runAppleScriptCommand("playpause", bundleID: item.bundleID)
        } else {
            postMediaKey(Self.nxKeyTypePlay)
        }
    }

    public func nextTrack() {
        guard let item = currentItem else { return }
        if item.bundleID == "com.spotify.client" || item.bundleID == "com.apple.Music" {
            runAppleScriptCommand("next track", bundleID: item.bundleID)
        } else {
            postMediaKey(Self.nxKeyTypeNext)
        }
    }

    public func previousTrack() {
        guard let item = currentItem else { return }
        if item.bundleID == "com.spotify.client" || item.bundleID == "com.apple.Music" {
            runAppleScriptCommand("previous track", bundleID: item.bundleID)
        } else {
            postMediaKey(Self.nxKeyTypePrevious)
        }
    }

    public func activatePlayerApp() {
        guard let bundleID = currentItem?.bundleID,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            return
        }
        app.activate()
    }

    private func runAppleScriptCommand(_ command: String, bundleID: String) {
        let source = "tell application id \"\(bundleID)\" to \(command)"
        scriptQueue.async {
            var error: NSDictionary?
            if let script = NSAppleScript(source: source) {
                script.executeAndReturnError(&error)
            }
        }
    }

    private func postMediaKey(_ keyCode: Int32) {
        if !AXIsProcessTrusted() {
            let promptKey = "AXTrustedCheckOptionPrompt" as CFString
            let options = [promptKey: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }

        func sendKey(down: Bool) {
            let flags: UInt = down ? 0xa00 : 0xb00
            let data1 = Int((keyCode << 16) | Int32(down ? 0xa00 : 0xb00))
            guard let nsEvent = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: flags),
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            ) else { return }
            nsEvent.cgEvent?.post(tap: .cghidEventTap)
        }

        sendKey(down: true)
        sendKey(down: false)
    }

    private func appIcon(forBundleID bundleID: String) -> NSImage {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
           let icon = app.icon {
            icon.size = NSSize(width: 28, height: 28)
            return icon
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 28, height: 28)
            return icon
        }
        return NSImage(systemSymbolName: "music.note", accessibilityDescription: "Media")
            ?? NSImage(size: NSSize(width: 28, height: 28))
    }
}
