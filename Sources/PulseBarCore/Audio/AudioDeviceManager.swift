import AudioToolbox
import CoreAudio
import Foundation

public struct AudioOutputDevice: Identifiable, Equatable, Hashable, Sendable {
    public let id: AudioObjectID
    public let uid: String
    public let name: String
    public let transportType: UInt32
    public let sampleRate: Double
    public let outputChannels: Int
    public let inputStreamCount: Int

    public var symbolName: String {
        let lower = name.lowercased()
        if lower.contains("airpods max") {
            return "airpodsmax"
        } else if lower.contains("airpods pro") {
            return "airpodspro"
        } else if lower.contains("airpods") {
            return "airpods"
        } else if lower.contains("headphone") || lower.contains("beats") || lower.contains("ear") {
            return "headphones"
        }

        switch transportType {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return "headphones"
        case kAudioDeviceTransportTypeBuiltIn:
            return lower.contains("macbook") || lower.contains("internal") ? "laptopcomputer" : "speaker.wave.2.fill"
        case kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt:
            return "hifispeaker.fill"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return "display"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplayaudio"
        default:
            return "speaker.wave.2.fill"
        }
    }
}

public final class AudioDeviceManager: @unchecked Sendable {
    public static let pulseBarAggregatePrefix = "com.rafay.pulsebar."

    private let listenerQueue = DispatchQueue(label: "com.rafay.pulsebar.device-listener")
    private var systemListeners: [CoreAudioListenerToken] = []
    private var defaultDeviceListeners: [CoreAudioListenerToken] = []
    private var preFallbackMuteVolume: Float = 0.5

    public var onDevicesChanged: (@Sendable () -> Void)?
    public var onDefaultDeviceChanged: (@Sendable () -> Void)?
    public var onMasterVolumeChanged: (@Sendable () -> Void)?

    public init() {}

    public func startMonitoring() {
        stopMonitoring()

        systemListeners = [
            CoreAudioListenerToken(
                objectID: CoreAudioHelpers.systemObject,
                selector: kAudioHardwarePropertyDevices,
                queue: listenerQueue
            ) { [weak self] in
                self?.onDevicesChanged?()
            },
            CoreAudioListenerToken(
                objectID: CoreAudioHelpers.systemObject,
                selector: kAudioHardwarePropertyDefaultOutputDevice,
                queue: listenerQueue
            ) { [weak self] in
                // Re-attach on main: startMonitoring/stopMonitoring mutate the same array there.
                DispatchQueue.main.async { [weak self] in
                    self?.attachDefaultDeviceListeners()
                    self?.onDefaultDeviceChanged?()
                }
            }
        ]
        attachDefaultDeviceListeners()
    }

    public func stopMonitoring() {
        for token in systemListeners { token.invalidate() }
        systemListeners.removeAll()
        for token in defaultDeviceListeners { token.invalidate() }
        defaultDeviceListeners.removeAll()
    }

    deinit {
        stopMonitoring()
    }

    private func attachDefaultDeviceListeners() {
        for token in defaultDeviceListeners { token.invalidate() }
        defaultDeviceListeners.removeAll()

        guard let defaultID = defaultOutputDeviceID() else { return }

        let notifyVolume: @Sendable () -> Void = { [weak self] in
            self?.onMasterVolumeChanged?()
        }
        let notifyDevice: @Sendable () -> Void = { [weak self] in
            self?.onDevicesChanged?()
        }

        defaultDeviceListeners = [
            CoreAudioListenerToken(
                objectID: defaultID,
                selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                scope: kAudioDevicePropertyScopeOutput,
                queue: listenerQueue,
                handler: notifyVolume
            ),
            CoreAudioListenerToken(
                objectID: defaultID,
                selector: kAudioDevicePropertyVolumeScalar,
                scope: kAudioDevicePropertyScopeOutput,
                element: 1,
                queue: listenerQueue,
                handler: notifyVolume
            ),
            CoreAudioListenerToken(
                objectID: defaultID,
                selector: kAudioDevicePropertyMute,
                scope: kAudioDevicePropertyScopeOutput,
                queue: listenerQueue,
                handler: notifyVolume
            ),
            CoreAudioListenerToken(
                objectID: defaultID,
                selector: kAudioDevicePropertyNominalSampleRate,
                queue: listenerQueue,
                handler: notifyDevice
            )
        ]
    }

    public func listOutputDevices() -> [AudioOutputDevice] {
        let allIDs = CoreAudioHelpers.getObjectIDArray(
            CoreAudioHelpers.systemObject,
            selector: kAudioHardwarePropertyDevices
        )

        var devices: [AudioOutputDevice] = []
        for id in allIDs {
            guard let uid = CoreAudioHelpers.getString(id, selector: kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix(Self.pulseBarAggregatePrefix) else {
                continue
            }

            let transport = CoreAudioHelpers.getUInt32(id, selector: kAudioDevicePropertyTransportType) ?? 0
            // Hide aggregate and virtual tap devices so only real hardware/user endpoints appear
            if transport == kAudioDeviceTransportTypeAggregate {
                continue
            }

            let isHidden = CoreAudioHelpers.getUInt32(id, selector: kAudioDevicePropertyIsHidden) ?? 0
            if isHidden != 0 {
                continue
            }

            let outSummary = CoreAudioHelpers.getStreamSummary(id, scope: kAudioDevicePropertyScopeOutput)
            guard outSummary.channelCount > 0 else { continue }

            let inSummary = CoreAudioHelpers.getStreamSummary(id, scope: kAudioDevicePropertyScopeInput)
            let name = CoreAudioHelpers.getString(id, selector: kAudioObjectPropertyName) ?? uid
            let sampleRate = CoreAudioHelpers.getFloat64(id, selector: kAudioDevicePropertyNominalSampleRate) ?? 48_000

            devices.append(
                AudioOutputDevice(
                    id: id,
                    uid: uid,
                    name: name,
                    transportType: transport,
                    sampleRate: sampleRate,
                    outputChannels: outSummary.channelCount,
                    inputStreamCount: inSummary.bufferCount
                )
            )
        }

        return devices.sorted { lhs, rhs in
            if lhs.transportType == kAudioDeviceTransportTypeBuiltIn && rhs.transportType != kAudioDeviceTransportTypeBuiltIn {
                return true
            }
            if lhs.transportType != kAudioDeviceTransportTypeBuiltIn && rhs.transportType == kAudioDeviceTransportTypeBuiltIn {
                return false
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public func defaultOutputDeviceID() -> AudioObjectID? {
        guard let id = CoreAudioHelpers.getUInt32(
            CoreAudioHelpers.systemObject,
            selector: kAudioHardwarePropertyDefaultOutputDevice
        ), id != kAudioObjectUnknown else {
            return nil
        }
        return id
    }

    public func defaultOutputDeviceUID() -> String? {
        guard let id = defaultOutputDeviceID() else { return nil }
        return CoreAudioHelpers.getString(id, selector: kAudioDevicePropertyDeviceUID)
    }

    @discardableResult
    public func setDefaultOutputDevice(id: AudioObjectID) -> Bool {
        CoreAudioHelpers.setUInt32(
            CoreAudioHelpers.systemObject,
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            value: id
        )
    }

    public func canControlMasterVolume() -> Bool {
        guard let id = defaultOutputDeviceID() else { return false }
        if CoreAudioHelpers.isPropertySettable(
            id,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioDevicePropertyScopeOutput
        ) {
            return true
        }
        return CoreAudioHelpers.isPropertySettable(
            id,
            selector: kAudioDevicePropertyVolumeScalar,
            scope: kAudioDevicePropertyScopeOutput,
            element: 1
        )
    }

    public func getMasterVolume() -> Float {
        guard let id = defaultOutputDeviceID() else { return 1.0 }
        if let v = CoreAudioHelpers.getFloat32(
            id,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioDevicePropertyScopeOutput
        ) {
            return min(max(v, 0.0), 1.0)
        }
        if let ch1 = CoreAudioHelpers.getFloat32(
            id,
            selector: kAudioDevicePropertyVolumeScalar,
            scope: kAudioDevicePropertyScopeOutput,
            element: 1
        ) {
            return min(max(ch1, 0.0), 1.0)
        }
        return 1.0
    }

    public func setMasterVolume(_ volume: Float) {
        guard let id = defaultOutputDeviceID() else { return }
        let clamped = min(max(volume, 0.0), 1.0)
        if clamped > 0.005 && getMasterMute() {
            setMasterMute(false)
        }
        if CoreAudioHelpers.setFloat32(
            id,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioDevicePropertyScopeOutput,
            value: clamped
        ) {
            return
        }
        // Per-channel fallback
        _ = CoreAudioHelpers.setFloat32(
            id,
            selector: kAudioDevicePropertyVolumeScalar,
            scope: kAudioDevicePropertyScopeOutput,
            element: 1,
            value: clamped
        )
        _ = CoreAudioHelpers.setFloat32(
            id,
            selector: kAudioDevicePropertyVolumeScalar,
            scope: kAudioDevicePropertyScopeOutput,
            element: 2,
            value: clamped
        )
    }

    public func getMasterMute() -> Bool {
        guard let id = defaultOutputDeviceID() else { return false }
        if let muteVal = CoreAudioHelpers.getUInt32(
            id,
            selector: kAudioDevicePropertyMute,
            scope: kAudioDevicePropertyScopeOutput
        ) {
            return muteVal != 0
        }
        return getMasterVolume() <= 0.001
    }

    public func setMasterMute(_ muted: Bool) {
        guard let id = defaultOutputDeviceID() else { return }
        if CoreAudioHelpers.setUInt32(
            id,
            selector: kAudioDevicePropertyMute,
            scope: kAudioDevicePropertyScopeOutput,
            value: muted ? 1 : 0
        ) {
            return
        }
        // Software fallback for USB DACs without hardware mute switch
        if muted {
            let current = getMasterVolume()
            if current > 0.01 { preFallbackMuteVolume = current }
            _ = CoreAudioHelpers.setFloat32(
                id,
                selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                scope: kAudioDevicePropertyScopeOutput,
                value: 0.0
            )
        } else {
            setMasterVolume(max(preFallbackMuteVolume, 0.15))
        }
    }
}
