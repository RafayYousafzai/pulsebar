import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

private final class TapRenderState: @unchecked Sendable {
    let targetGainBits: Atomic<UInt32>
    let isMutedFlag: Atomic<UInt32>
    let peakLevelBits: Atomic<UInt32>
    let tapInputStartIndex: Int

    /// Accessed exclusively on the single real-time CoreAudio IO thread.
    var currentGain: Float

    init(
        initialGain: Float,
        isMuted: Bool,
        tapInputStartIndex: Int
    ) {
        let startGain: Float = isMuted ? 0.0 : initialGain
        self.targetGainBits = Atomic<UInt32>(initialGain.bitPattern)
        self.isMutedFlag = Atomic<UInt32>(isMuted ? 1 : 0)
        self.peakLevelBits = Atomic<UInt32>(Float(0.0).bitPattern)
        self.tapInputStartIndex = tapInputStartIndex
        self.currentGain = startGain
    }
}

private func pulseBarTapIOProc(
    inDevice: AudioObjectID,
    inNow: UnsafePointer<AudioTimeStamp>,
    inInputData: UnsafePointer<AudioBufferList>,
    inInputTime: UnsafePointer<AudioTimeStamp>,
    outOutputData: UnsafeMutablePointer<AudioBufferList>,
    inOutputTime: UnsafePointer<AudioTimeStamp>,
    inClientData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let inClientData else { return noErr }
    let state = Unmanaged<TapRenderState>.fromOpaque(inClientData).takeUnretainedValue()

    let targetGain = Float(bitPattern: state.targetGainBits.load(ordering: .relaxed))
    let isMuted = state.isMutedFlag.load(ordering: .relaxed) != 0

    let peak = DSPBufferProcessor.processAudioBuffers(
        input: inInputData,
        tapInputStartIndex: state.tapInputStartIndex,
        output: outOutputData,
        currentGain: &state.currentGain,
        targetGain: targetGain,
        isMuted: isMuted
    )

    let prevPeak = Float(bitPattern: state.peakLevelBits.load(ordering: .relaxed))
    let merged = max(peak, prevPeak * 0.85)
    state.peakLevelBits.store(merged.bitPattern, ordering: .relaxed)

    return noErr
}

public final class ProcessTapController {
    public struct Configuration: Equatable, Sendable {
        public let outputDeviceUID: String
        public let sampleRate: Double

        public init(outputDeviceUID: String, sampleRate: Double) {
            self.outputDeviceUID = outputDeviceUID
            self.sampleRate = sampleRate
        }
    }

    public let bundleID: String
    public let configuration: Configuration
    private(set) public var tappedObjectIDs: [AudioObjectID]

    private var tapDescription: CATapDescription?
    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var retainedState: Unmanaged<TapRenderState>?
    private var isStarted = false

    public init?(
        bundleID: String,
        processObjectIDs: [AudioObjectID],
        configuration: Configuration,
        volume: Float,
        isMuted: Bool
    ) {
        guard !processObjectIDs.isEmpty else { return nil }
        self.bundleID = bundleID
        self.configuration = configuration
        self.tappedObjectIDs = processObjectIDs

        let desc = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        desc.name = "PulseBar.\(bundleID)"
        desc.isPrivate = true
        // .mutedWhenTapped guarantees coreaudiod restores direct hardware audio immediately if PulseBar stops/quits.
        desc.muteBehavior = .mutedWhenTapped
        if #available(macOS 26.0, *) {
            desc.isProcessRestoreEnabled = true
        }

        var createdTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(desc, &createdTapID)
        guard tapStatus == noErr, createdTapID != kAudioObjectUnknown else {
            return nil
        }
        self.tapDescription = desc
        self.tapID = createdTapID

        let aggUID = "\(AudioDeviceManager.pulseBarAggregatePrefix)\(UUID().uuidString)"
        let tapDict: [String: Any] = [
            kAudioSubTapUIDKey as String: desc.uuid.uuidString,
            kAudioSubTapDriftCompensationKey as String: 1,
            kAudioSubTapDriftCompensationQualityKey as String: kAudioAggregateDriftCompensationHighQuality
        ]
        let subDeviceDict: [String: Any] = [
            kAudioSubDeviceUIDKey as String: configuration.outputDeviceUID,
            kAudioSubDeviceInputChannelsKey as String: 0,
            kAudioSubDeviceDriftCompensationKey as String: 0
        ]

        // Continuous clock-locked aggregate device (tapAutoStart = 0 prevents start/stop gating glitches)
        let aggComposition: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "PulseBar-\(bundleID)",
            kAudioAggregateDeviceUIDKey as String: aggUID,
            kAudioAggregateDeviceIsPrivateKey as String: 1,
            kAudioAggregateDeviceIsStackedKey as String: 0,
            kAudioAggregateDeviceTapAutoStartKey as String: 0,
            kAudioAggregateDeviceMainSubDeviceKey as String: configuration.outputDeviceUID,
            kAudioAggregateDeviceClockDeviceKey as String: configuration.outputDeviceUID,
            kAudioAggregateDeviceSubDeviceListKey as String: [subDeviceDict],
            kAudioAggregateDeviceTapListKey as String: [tapDict]
        ]

        var createdAggID = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggComposition as CFDictionary, &createdAggID)
        guard aggStatus == noErr, createdAggID != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(createdTapID)
            self.tapID = AudioObjectID(kAudioObjectUnknown)
            return nil
        }
        self.aggregateDeviceID = createdAggID

        // Ensure aggregate nominal sample rate matches target output hardware
        if let currentAggRate = CoreAudioHelpers.getFloat64(createdAggID, selector: kAudioDevicePropertyNominalSampleRate),
           abs(currentAggRate - configuration.sampleRate) > 1.0 {
            var rateAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            if CoreAudioHelpers.isPropertySettable(createdAggID, selector: kAudioDevicePropertyNominalSampleRate) {
                var targetRate = Float64(configuration.sampleRate)
                _ = AudioObjectSetPropertyData(
                    createdAggID,
                    &rateAddr,
                    0,
                    nil,
                    UInt32(MemoryLayout<Float64>.size),
                    &targetRate
                )
            }
        }

        // Compute exact tap buffer start index using kAudioTapPropertyFormat so planar stereo L/R is never split
        let aggInputStreams = CoreAudioHelpers.getStreamSummary(createdAggID, scope: kAudioDevicePropertyScopeInput).bufferCount
        let tapExpectedBuffers = Self.expectedTapBufferCount(tapID: createdTapID)
        let tapStartIndex = max(0, aggInputStreams - tapExpectedBuffers)

        let linearGain = DSPBufferProcessor.volumeToLinearGain(volume)
        let state = TapRenderState(
            initialGain: linearGain,
            isMuted: isMuted,
            tapInputStartIndex: tapStartIndex
        )
        let unmanaged = Unmanaged.passRetained(state)
        self.retainedState = unmanaged

        var createdIOProcID: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcID(
            createdAggID,
            pulseBarTapIOProc,
            unmanaged.toOpaque(),
            &createdIOProcID
        )
        guard ioStatus == noErr, let validIOProc = createdIOProcID else {
            unmanaged.release()
            self.retainedState = nil
            AudioHardwareDestroyAggregateDevice(createdAggID)
            AudioHardwareDestroyProcessTap(createdTapID)
            self.aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
            self.tapID = AudioObjectID(kAudioObjectUnknown)
            return nil
        }
        self.ioProcID = validIOProc

        if tapStartIndex > 0 {
            disableHardwareInputStreams(
                deviceID: createdAggID,
                ioProcID: validIOProc,
                totalInputStreams: aggInputStreams,
                disabledPrefixCount: tapStartIndex
            )
        }

        let startStatus = AudioDeviceStart(createdAggID, validIOProc)
        guard startStatus == noErr else {
            teardown()
            return nil
        }
        self.isStarted = true
    }

    private static func expectedTapBufferCount(tapID: AudioObjectID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(tapID, &address) else { return 1 }
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd) == noErr else {
            return 1
        }
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        return isNonInterleaved ? max(Int(asbd.mChannelsPerFrame), 1) : 1
    }

    private func disableHardwareInputStreams(
        deviceID: AudioObjectID,
        ioProcID: AudioDeviceIOProcID,
        totalInputStreams: Int,
        disabledPrefixCount: Int
    ) {
        guard totalInputStreams > disabledPrefixCount,
              let streamsOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) else {
            return
        }
        let byteSize = streamsOffset + totalInputStreams * MemoryLayout<UInt32>.size
        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: byteSize,
            alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment
        )
        defer { rawPtr.deallocate() }
        memset(rawPtr, 0, byteSize)

        let usagePtr = rawPtr.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        usagePtr.pointee.mIOProc = unsafeBitCast(ioProcID, to: UnsafeMutableRawPointer.self)
        usagePtr.pointee.mNumberStreams = UInt32(totalInputStreams)

        let flagsPtr = rawPtr.advanced(by: streamsOffset).assumingMemoryBound(to: UInt32.self)
        for idx in 0..<totalInputStreams {
            flagsPtr[idx] = (idx < disabledPrefixCount) ? 0 : 1
        }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIOProcStreamUsage,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &address) {
            _ = AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(byteSize), rawPtr)
        }
    }

    public func updateVolume(_ volume: Float, isMuted: Bool) {
        guard let state = retainedState?.takeUnretainedValue() else { return }
        let linear = DSPBufferProcessor.volumeToLinearGain(volume)
        state.targetGainBits.store(linear.bitPattern, ordering: .relaxed)
        state.isMutedFlag.store(isMuted ? 1 : 0, ordering: .relaxed)
    }

    @discardableResult
    public func updateTappedProcesses(_ newObjectIDs: [AudioObjectID]) -> Bool {
        guard !newObjectIDs.isEmpty else { return false }
        if Set(newObjectIDs) == Set(tappedObjectIDs) {
            return true
        }
        guard tapID != kAudioObjectUnknown, let desc = tapDescription else { return false }
        desc.processes = newObjectIDs
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyDescription,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard CoreAudioHelpers.isPropertySettable(tapID, selector: kAudioTapPropertyDescription) else {
            return false
        }
        var unmanagedDesc: Unmanaged<CATapDescription> = Unmanaged.passUnretained(desc)
        let size = UInt32(MemoryLayout<Unmanaged<CATapDescription>>.size)
        let status = withUnsafeMutablePointer(to: &unmanagedDesc) { ptr in
            AudioObjectSetPropertyData(tapID, &address, 0, nil, size, ptr)
        }
        if status == noErr {
            tappedObjectIDs = newObjectIDs
            return true
        }
        return false
    }

    public func consumeMeterLevel() -> Float {
        guard let state = retainedState?.takeUnretainedValue() else { return 0.0 }
        let rawPeak = Float(bitPattern: state.peakLevelBits.load(ordering: .relaxed))
        let decayed = rawPeak * 0.55
        state.peakLevelBits.store((decayed < 0.0001 ? 0.0 : decayed).bitPattern, ordering: .relaxed)
        return DSPBufferProcessor.linearPeakToMeterLevel(rawPeak)
    }

    public func teardown() {
        if isStarted, aggregateDeviceID != kAudioObjectUnknown, let ioProc = ioProcID {
            AudioDeviceStop(aggregateDeviceID, ioProc)
            isStarted = false
        }
        if aggregateDeviceID != kAudioObjectUnknown, let ioProc = ioProcID {
            AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProc)
            ioProcID = nil
        }
        if let unmanaged = retainedState {
            retainedState = nil
            unmanaged.release()
        }
        if aggregateDeviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        tapDescription = nil
    }

    deinit {
        teardown()
    }
}
