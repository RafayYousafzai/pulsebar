import AppKit
import CoreAudio
import Foundation
import Observation

public struct ManagedAudioApp: Identifiable {
    public let id: String // Canonical bundleID
    public var displayName: String
    public var icon: NSImage
    public var representativePID: pid_t
    public var processObjectIDs: [AudioObjectID]
    public var isRunningOutput: Bool
    public var volume: Float
    public var isMuted: Bool
    /// `nil` means System Default output device.
    public var customOutputDeviceUID: String?
    public var meterLevel: Float

    public var requiresActiveTap: Bool {
        abs(volume - 1.0) > 0.005 || isMuted || customOutputDeviceUID != nil
    }
}

@MainActor
@Observable
public final class AudioMixerEngine {
    /// Short 1.2s buffer only to prevent row flicker during instant track-skips.
    private static let trackSkipGraceSeconds: CFAbsoluteTime = 1.2
    /// Hold row for 3.5s after manual user interaction so it never vanishes mid-drag if audio pauses.
    private static let interactionHoldSeconds: CFAbsoluteTime = 3.5

    public private(set) var outputDevices: [AudioOutputDevice] = []
    public private(set) var defaultOutputDeviceID: AudioObjectID?
    public private(set) var defaultOutputDeviceUID: String?
    public private(set) var masterVolume: Float = 1.0
    public private(set) var isMasterMuted: Bool = false
    public private(set) var canControlMasterVolume: Bool = true
    public private(set) var apps: [ManagedAudioApp] = []
    public private(set) var isPopoverVisible: Bool = false

    public var onAppsStructureChanged: (() -> Void)?

    public let preferences: PreferencesStore
    private let deviceManager: AudioDeviceManager

    private let preferencesQueue = DispatchQueue(label: "com.rafay.pulsebar.prefs-io", qos: .utility)
    private let hardwareVolumeQueue = DispatchQueue(label: "com.rafay.pulsebar.hw-volume", qos: .userInteractive)
    private let processListenerQueue = DispatchQueue(label: "com.rafay.pulsebar.process-listener")
    private var lastMasterSliderWriteTime: CFAbsoluteTime = 0

    private var processListListener: CoreAudioListenerToken?
    private var perProcessListeners: [AudioObjectID: [CoreAudioListenerToken]] = [:]
    private var tapControllers: [String: ProcessTapController] = [:]
    private var lastAudioActiveTime: [String: CFAbsoluteTime] = [:]
    private var lastUserInteractionTime: [String: CFAbsoluteTime] = [:]

    private var meterTimer: Timer?
    private var processRefreshPending = false
    private var pendingPreferences: [String: AppAudioPreference] = [:]
    private var preferencesFlushItem: DispatchWorkItem?
    private var deviceRebuildWorkItem: DispatchWorkItem?
    private var graceExpiryWorkItem: DispatchWorkItem?
    private var workspaceTerminationObserver: NSObjectProtocol?
    private var appWillTerminateObserver: NSObjectProtocol?

    public init(
        preferences: PreferencesStore = PreferencesStore(),
        deviceManager: AudioDeviceManager = AudioDeviceManager()
    ) {
        self.preferences = preferences
        self.deviceManager = deviceManager
    }

    public func start() {
        outputDevices = deviceManager.listOutputDevices()
        defaultOutputDeviceID = deviceManager.defaultOutputDeviceID()
        defaultOutputDeviceUID = deviceManager.defaultOutputDeviceUID()
        refreshMasterVolumeState()

        deviceManager.onDevicesChanged = { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleHardwareDeviceCheck()
            }
        }
        deviceManager.onDefaultDeviceChanged = { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleHardwareDeviceCheck()
            }
        }
        deviceManager.onMasterVolumeChanged = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if CFAbsoluteTimeGetCurrent() - self.lastMasterSliderWriteTime < 0.20 {
                    return
                }
                self.refreshMasterVolumeState()
            }
        }
        deviceManager.startMonitoring()

        processListListener = CoreAudioListenerToken(
            objectID: CoreAudioHelpers.systemObject,
            selector: kAudioHardwarePropertyProcessObjectList,
            queue: processListenerQueue
        ) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleProcessRefresh()
            }
        }

        workspaceTerminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleProcessRefresh()
            }
        }

        appWillTerminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.shutdown()
            }
        }

        refreshAudioProcesses()
    }

    public func shutdown() {
        flushPendingPreferences()
        preferencesQueue.sync {} // make sure the last settings reach disk before quitting
        stopVisibleTimers()
        deviceRebuildWorkItem?.cancel()
        deviceRebuildWorkItem = nil
        graceExpiryWorkItem?.cancel()
        graceExpiryWorkItem = nil

        processListListener?.invalidate()
        processListListener = nil
        for tokens in perProcessListeners.values {
            for token in tokens { token.invalidate() }
        }
        perProcessListeners.removeAll()
        deviceManager.stopMonitoring()

        if let obs = workspaceTerminationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceTerminationObserver = nil
        }
        if let obs = appWillTerminateObserver {
            NotificationCenter.default.removeObserver(obs)
            appWillTerminateObserver = nil
        }

        for controller in tapControllers.values {
            controller.teardown()
        }
        tapControllers.removeAll()
    }

    // MARK: - Panel Visibility & Live Updates

    public func setPopoverVisible(_ visible: Bool) {
        guard isPopoverVisible != visible else { return }
        isPopoverVisible = visible

        if visible {
            checkAndApplyHardwareDeviceChanges()
            refreshMasterVolumeState()
            refreshAudioProcesses()
            startVisibleTimers()
        } else {
            stopVisibleTimers()
            reconcileAllTaps()
            for idx in apps.indices {
                apps[idx].meterLevel = 0.0
            }
        }
    }

    private func startVisibleTimers() {
        stopVisibleTimers()

        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollMeters()
            }
        }
        // No process polling: the ProcessObjectList / IsRunningOutput / IsRunning listeners
        // already report every change, and grace-period expiry is scheduled explicitly.
    }

    private func stopVisibleTimers() {
        meterTimer?.invalidate()
        meterTimer = nil
    }

    private func pollMeters() {
        guard isPopoverVisible else { return }
        for idx in apps.indices {
            let bundleID = apps[idx].id
            let prev = apps[idx].meterLevel
            var next: Float
            if apps[idx].isMuted {
                next = 0
            } else if let tap = tapControllers[bundleID], apps[idx].isRunningOutput {
                let raw = tap.consumeMeterLevel()
                next = raw >= prev ? raw : (prev * 0.72 + raw * 0.28)
            } else {
                next = prev * 0.65
                if next < 0.01 { next = 0 }
            }
            // Writing an unchanged value still invalidates the row (@Observable doesn't compare),
            // so only write real changes.
            if abs(next - prev) > 0.004 || (next == 0 && prev != 0) {
                apps[idx].meterLevel = next
            }
        }
    }

    /// Coalesces bursts of CoreAudio notifications (a browser starting spawns several helper
    /// processes, each firing listeners) into one refresh.
    private func scheduleProcessRefresh() {
        guard !processRefreshPending else { return }
        processRefreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.processRefreshPending = false
                self.refreshAudioProcesses()
            }
        }
    }

    // MARK: - Master Output Controls

    public var selectedDefaultOutputDevice: AudioOutputDevice? {
        if let id = defaultOutputDeviceID,
           let match = outputDevices.first(where: { $0.id == id }) {
            return match
        }
        return outputDevices.first
    }

    public func selectDefaultOutputDevice(_ device: AudioOutputDevice) {
        guard device.id != defaultOutputDeviceID else { return }
        if deviceManager.setDefaultOutputDevice(id: device.id) {
            defaultOutputDeviceID = device.id
            defaultOutputDeviceUID = device.uid
            refreshMasterVolumeState()
            reconcileAllTaps()
        }
    }

    public func setMasterVolume(_ value: Float) {
        let clamped = min(max(value, 0.0), 1.0)
        masterVolume = clamped
        if clamped > 0.005 && isMasterMuted {
            isMasterMuted = false
        }
        lastMasterSliderWriteTime = CFAbsoluteTimeGetCurrent()
        let dm = deviceManager
        hardwareVolumeQueue.async {
            dm.setMasterVolume(clamped)
        }
    }

    public func toggleMasterMute() {
        let next = !isMasterMuted
        isMasterMuted = next
        lastMasterSliderWriteTime = CFAbsoluteTimeGetCurrent()
        let dm = deviceManager
        hardwareVolumeQueue.async {
            dm.setMasterMute(next)
        }
    }

    // MARK: - Per-App Controls

    public func setAppVolume(_ volume: Float, for bundleID: String) {
        guard let idx = apps.firstIndex(where: { $0.id == bundleID }) else { return }
        let clamped = min(max(volume, 0.0), 1.0)
        apps[idx].volume = clamped
        if clamped > 0.005 && apps[idx].isMuted {
            apps[idx].isMuted = false
        }
        lastUserInteractionTime[bundleID] = CFAbsoluteTimeGetCurrent()
        persistAppPreference(apps[idx])
        reconcileTap(for: apps[idx])
    }

    public func toggleAppMute(for bundleID: String) {
        guard let idx = apps.firstIndex(where: { $0.id == bundleID }) else { return }
        apps[idx].isMuted.toggle()
        if apps[idx].isMuted {
            apps[idx].meterLevel = 0.0
        }
        lastUserInteractionTime[bundleID] = CFAbsoluteTimeGetCurrent()
        persistAppPreference(apps[idx])
        reconcileTap(for: apps[idx])
    }

    public func setAppOutputDevice(uid: String?, for bundleID: String) {
        guard let idx = apps.firstIndex(where: { $0.id == bundleID }) else { return }
        apps[idx].customOutputDeviceUID = uid
        lastUserInteractionTime[bundleID] = CFAbsoluteTimeGetCurrent()
        persistAppPreference(apps[idx])
        reconcileTap(for: apps[idx])
    }

    public func resetAllAppSettings() {
        // Drop unsaved slider changes and reset on the same queue as writes, so a queued
        // write can't resurrect a setting that was just reset.
        pendingPreferences.removeAll()
        preferencesFlushItem?.cancel()
        preferencesFlushItem = nil
        let store = preferences
        preferencesQueue.async { store.resetAll() }
        for idx in apps.indices {
            apps[idx].volume = 1.0
            apps[idx].isMuted = false
            apps[idx].customOutputDeviceUID = nil
        }
        for controller in tapControllers.values {
            controller.teardown()
        }
        tapControllers.removeAll()
    }

    private func persistAppPreference(_ app: ManagedAudioApp) {
        let pref = AppAudioPreference(
            volume: app.volume,
            isMuted: app.isMuted,
            preferredOutputDeviceUID: app.customOutputDeviceUID
        )
        // Debounced: dragging a slider would otherwise JSON-encode and write every tick.
        pendingPreferences[app.id] = pref
        preferencesFlushItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.flushPendingPreferences() }
        }
        preferencesFlushItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    private func flushPendingPreferences() {
        preferencesFlushItem?.cancel()
        preferencesFlushItem = nil
        let batch = pendingPreferences
        pendingPreferences.removeAll()
        guard !batch.isEmpty else { return }
        let store = preferences
        preferencesQueue.async {
            for (appID, pref) in batch { store.setPreference(pref, for: appID) }
        }
    }

    /// Saved preference, including a change still waiting to be written.
    private func savedPreference(for appID: String) -> AppAudioPreference {
        pendingPreferences[appID] ?? preferences.preference(for: appID)
    }

    // MARK: - Hardware Device Change Detection

    private func refreshMasterVolumeState() {
        canControlMasterVolume = deviceManager.canControlMasterVolume()
        masterVolume = deviceManager.getMasterVolume()
        isMasterMuted = deviceManager.getMasterMute()
    }

    private func scheduleHardwareDeviceCheck() {
        deviceRebuildWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.checkAndApplyHardwareDeviceChanges()
            }
        }
        deviceRebuildWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    private func checkAndApplyHardwareDeviceChanges() {
        let newDevices = deviceManager.listOutputDevices()
        let newDefaultID = deviceManager.defaultOutputDeviceID()
        let newDefaultUID = deviceManager.defaultOutputDeviceUID()

        guard newDevices != outputDevices || newDefaultID != defaultOutputDeviceID || newDefaultUID != defaultOutputDeviceUID else {
            return
        }

        outputDevices = newDevices
        defaultOutputDeviceID = newDefaultID
        defaultOutputDeviceUID = newDefaultUID
        refreshMasterVolumeState()
        reconcileAllTaps()
    }

    // MARK: - Live Process Discovery & Automatic Removal When Audio Stops

    public func refreshAudioProcesses() {
        let now = CFAbsoluteTimeGetCurrent()
        let snapshot = ProcessResolver.snapshotAudioApps()
        syncPerProcessListeners(with: snapshot)

        let previousIDs = apps.map(\.id)
        var existingByID: [String: ManagedAudioApp] = [:]
        for app in apps {
            existingByID[app.id] = app
        }

        let liveSnapshotIDs = Set(snapshot.map(\.id))
        lastAudioActiveTime = lastAudioActiveTime.filter { liveSnapshotIDs.contains($0.key) }
        lastUserInteractionTime = lastUserInteractionTime.filter { liveSnapshotIDs.contains($0.key) }

        var nextApps: [ManagedAudioApp] = []
        var hasPendingGraceExpiry = false

        for group in snapshot {
            if group.isRunningOutput {
                lastAudioActiveTime[group.id] = now
            }

            let withinTrackSkipGrace = (now - (lastAudioActiveTime[group.id] ?? -1000)) < Self.trackSkipGraceSeconds
            let withinInteractionHold = (now - (lastUserInteractionTime[group.id] ?? -1000)) < Self.interactionHoldSeconds

            if !group.isRunningOutput && (withinTrackSkipGrace || withinInteractionHold) {
                hasPendingGraceExpiry = true
            }

            let shouldDisplay = group.isRunningOutput || withinTrackSkipGrace || withinInteractionHold
            guard shouldDisplay else { continue }

            let savedPref = savedPreference(for: group.id)

            if var current = existingByID[group.id] {
                current.displayName = group.displayName
                current.representativePID = group.representativePID
                current.processObjectIDs = group.processObjectIDs
                current.isRunningOutput = group.isRunningOutput
                nextApps.append(current)
            } else {
                nextApps.append(
                    ManagedAudioApp(
                        id: group.id,
                        displayName: group.displayName,
                        icon: ProcessResolver.icon(for: group),
                        representativePID: group.representativePID,
                        processObjectIDs: group.processObjectIDs,
                        isRunningOutput: group.isRunningOutput,
                        volume: savedPref.volume,
                        isMuted: savedPref.isMuted,
                        customOutputDeviceUID: savedPref.preferredOutputDeviceUID,
                        meterLevel: 0.0
                    )
                )
            }
        }

        nextApps.sort {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }

        let nextIDs = nextApps.map(\.id)
        let nextIDSet = Set(nextIDs)

        // Tear down taps for any app that stopped playing or quit
        for (bundleID, tap) in tapControllers where !nextIDSet.contains(bundleID) {
            tap.teardown()
            tapControllers.removeValue(forKey: bundleID)
        }

        self.apps = nextApps
        reconcileAllTaps()

        if previousIDs != nextIDs {
            onAppsStructureChanged?()
        }

        // Schedule one cleanup pass after the grace period expires (panel open or closed),
        // so rows and background taps for apps that stopped playing go away on time.
        if hasPendingGraceExpiry {
            graceExpiryWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    self?.refreshAudioProcesses()
                }
            }
            graceExpiryWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.trackSkipGraceSeconds + 0.2, execute: item)
        }
    }

    private func syncPerProcessListeners(with groups: [ResolvedAudioAppGroup]) {
        var allLiveObjectIDs = Set<AudioObjectID>()
        for group in groups {
            for objID in group.processObjectIDs {
                allLiveObjectIDs.insert(objID)
            }
        }

        for (objID, tokens) in perProcessListeners where !allLiveObjectIDs.contains(objID) {
            for token in tokens { token.invalidate() }
            perProcessListeners.removeValue(forKey: objID)
        }

        for objID in allLiveObjectIDs where perProcessListeners[objID] == nil {
            let notifyChange: @Sendable () -> Void = { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleProcessRefresh()
                }
            }
            perProcessListeners[objID] = [
                CoreAudioListenerToken(
                    objectID: objID,
                    selector: kAudioProcessPropertyIsRunningOutput,
                    queue: processListenerQueue,
                    handler: notifyChange
                ),
                CoreAudioListenerToken(
                    objectID: objID,
                    selector: kAudioProcessPropertyIsRunning,
                    queue: processListenerQueue,
                    handler: notifyChange
                )
            ]
        }
    }

    private func desiredConfiguration(for app: ManagedAudioApp) -> ProcessTapController.Configuration? {
        guard !app.processObjectIDs.isEmpty else { return nil }

        let keepWarmWhileDragging = isPopoverVisible && tapControllers[app.id] != nil
        guard app.requiresActiveTap || keepWarmWhileDragging else {
            return nil
        }

        let targetDevice: AudioOutputDevice?
        if let customUID = app.customOutputDeviceUID,
           let connectedCustom = outputDevices.first(where: { $0.uid == customUID }) {
            targetDevice = connectedCustom
        } else {
            targetDevice = selectedDefaultOutputDevice
        }

        guard let resolved = targetDevice else { return nil }
        return ProcessTapController.Configuration(
            outputDeviceUID: resolved.uid,
            sampleRate: resolved.sampleRate
        )
    }

    private func reconcileAllTaps() {
        for app in apps {
            reconcileTap(for: app)
        }
    }

    private func reconcileTap(for app: ManagedAudioApp) {
        guard let targetConfig = desiredConfiguration(for: app) else {
            if let existing = tapControllers.removeValue(forKey: app.id) {
                existing.teardown()
            }
            return
        }

        if let existing = tapControllers[app.id] {
            if existing.configuration == targetConfig {
                existing.updateVolume(app.volume, isMuted: app.isMuted)
                if Set(app.processObjectIDs) != Set(existing.tappedObjectIDs) {
                    if !existing.updateTappedProcesses(app.processObjectIDs) {
                        existing.teardown()
                        tapControllers.removeValue(forKey: app.id)
                    } else {
                        return
                    }
                } else {
                    return
                }
            } else {
                existing.teardown()
                tapControllers.removeValue(forKey: app.id)
            }
        }

        if let created = ProcessTapController(
            bundleID: app.id,
            processObjectIDs: app.processObjectIDs,
            configuration: targetConfig,
            volume: app.volume,
            isMuted: app.isMuted
        ) {
            tapControllers[app.id] = created
        }
    }
}
