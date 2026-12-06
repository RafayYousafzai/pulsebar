import CoreAudio
import Foundation
import Testing
@testable import PulseBarCore

@Suite("DSPBufferProcessor Real-Time Audio Tests")
struct DSPBufferProcessorTests {
    @Test("Perceptual volume curve endpoints and monotonicity")
    func perceptualCurve() {
        #expect(DSPBufferProcessor.volumeToLinearGain(0.0) == 0.0)
        #expect(DSPBufferProcessor.volumeToLinearGain(1.0) == 1.0)

        let mid = DSPBufferProcessor.volumeToLinearGain(0.5)
        #expect(mid > 0.25 && mid < 0.40)

        var previous: Float = -1.0
        for step in 0...20 {
            let v = Float(step) / 20.0
            let g = DSPBufferProcessor.volumeToLinearGain(v)
            #expect(g >= previous)
            previous = g
        }
    }

    @Test("Interleaved stereo unity pass-through and peak metering")
    func interleavedStereoPassThrough() {
        let frames = 64
        var inSamples = [Float](repeating: 0, count: frames * 2)
        var outSamples = [Float](repeating: -1, count: frames * 2)

        for f in 0..<frames {
            inSamples[f * 2] = 0.5
            inSamples[f * 2 + 1] = -0.75
        }

        var gain: Float = 1.0
        let peak = inSamples.withUnsafeMutableBufferPointer { inBuf in
            outSamples.withUnsafeMutableBufferPointer { outBuf in
                var inABL = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 2,
                        mDataByteSize: UInt32(inBuf.count * MemoryLayout<Float>.size),
                        mData: inBuf.baseAddress
                    )
                )
                var outABL = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 2,
                        mDataByteSize: UInt32(outBuf.count * MemoryLayout<Float>.size),
                        mData: outBuf.baseAddress
                    )
                )
                return DSPBufferProcessor.processAudioBuffers(
                    input: &inABL,
                    tapInputStartIndex: 0,
                    output: &outABL,
                    currentGain: &gain,
                    targetGain: 1.0,
                    isMuted: false
                )
            }
        }

        #expect(abs(peak - 0.75) < 0.0001)
        #expect(abs(outSamples[0] - 0.5) < 0.0001)
        #expect(abs(outSamples[1] - (-0.75)) < 0.0001)
    }

    @Test("Smooth exponential gain ramp prevents abrupt clicks")
    func smoothGainRamping() {
        let frames = 512
        var inSamples = [Float](repeating: 1.0, count: frames * 2)
        var outSamples = [Float](repeating: 0.0, count: frames * 2)
        var gain: Float = 1.0

        _ = inSamples.withUnsafeMutableBufferPointer { inBuf in
            outSamples.withUnsafeMutableBufferPointer { outBuf in
                var inABL = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 2,
                        mDataByteSize: UInt32(inBuf.count * MemoryLayout<Float>.size),
                        mData: inBuf.baseAddress
                    )
                )
                var outABL = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 2,
                        mDataByteSize: UInt32(outBuf.count * MemoryLayout<Float>.size),
                        mData: outBuf.baseAddress
                    )
                )
                return DSPBufferProcessor.processAudioBuffers(
                    input: &inABL,
                    tapInputStartIndex: 0,
                    output: &outABL,
                    currentGain: &gain,
                    targetGain: 0.0,
                    isMuted: true,
                    smoothingCoeff: 0.01
                )
            }
        }

        // Verify sample-to-sample step never jumps more than 0.015 (click-free transition)
        var prev: Float = 1.0
        for f in 0..<frames {
            let sample = outSamples[f * 2]
            #expect(abs(prev - sample) <= 0.015)
            prev = sample
        }
        #expect(gain < 0.01)
    }

    @Test("Stereo tap downmixes cleanly to mono Bluetooth Hands-Free output")
    func stereoToMonoDownmix() {
        let frames = 32
        var inSamples = [Float](repeating: 0, count: frames * 2)
        var outMono = [Float](repeating: 0, count: frames)

        for f in 0..<frames {
            inSamples[f * 2] = 0.8
            inSamples[f * 2 + 1] = 0.2
        }

        var gain: Float = 1.0
        _ = inSamples.withUnsafeMutableBufferPointer { inBuf in
            outMono.withUnsafeMutableBufferPointer { outBuf in
                var inABL = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 2,
                        mDataByteSize: UInt32(inBuf.count * MemoryLayout<Float>.size),
                        mData: inBuf.baseAddress
                    )
                )
                var outABL = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 1,
                        mDataByteSize: UInt32(outBuf.count * MemoryLayout<Float>.size),
                        mData: outBuf.baseAddress
                    )
                )
                return DSPBufferProcessor.processAudioBuffers(
                    input: &inABL,
                    tapInputStartIndex: 0,
                    output: &outABL,
                    currentGain: &gain,
                    targetGain: 1.0,
                    isMuted: false
                )
            }
        }

        for sample in outMono {
            #expect(abs(sample - 0.5) < 0.0001)
        }
    }

    @Test("Multi-channel 6ch output zeros unused channels cleanly")
    func multiChannelSafety() {
        let frames = 16
        var inSamples = [Float](repeating: 0.6, count: frames * 2)
        var outSamples = [Float](repeating: 99.0, count: frames * 6)
        var gain: Float = 1.0

        _ = inSamples.withUnsafeMutableBufferPointer { inBuf in
            outSamples.withUnsafeMutableBufferPointer { outBuf in
                var inABL = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 2,
                        mDataByteSize: UInt32(inBuf.count * MemoryLayout<Float>.size),
                        mData: inBuf.baseAddress
                    )
                )
                var outABL = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 6,
                        mDataByteSize: UInt32(outBuf.count * MemoryLayout<Float>.size),
                        mData: outBuf.baseAddress
                    )
                )
                return DSPBufferProcessor.processAudioBuffers(
                    input: &inABL,
                    tapInputStartIndex: 0,
                    output: &outABL,
                    currentGain: &gain,
                    targetGain: 1.0,
                    isMuted: false
                )
            }
        }

        for f in 0..<frames {
            #expect(abs(outSamples[f * 6 + 0] - 0.6) < 0.0001)
            #expect(abs(outSamples[f * 6 + 1] - 0.6) < 0.0001)
            #expect(outSamples[f * 6 + 2] == 0.0)
            #expect(outSamples[f * 6 + 3] == 0.0)
            #expect(outSamples[f * 6 + 4] == 0.0)
            #expect(outSamples[f * 6 + 5] == 0.0)
        }
    }

    @Test("Resamples cleanly without trailing dropouts when input and output frame counts differ")
    func mismatchedFrameCountResampling() {
        let inFrames = 441
        let outFrames = 480
        var inSamples = [Float](repeating: 0.5, count: inFrames * 2)
        var outSamples = [Float](repeating: 0.0, count: outFrames * 2)
        var gain: Float = 1.0

        _ = inSamples.withUnsafeMutableBufferPointer { inBuf in
            outSamples.withUnsafeMutableBufferPointer { outBuf in
                var inABL = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 2,
                        mDataByteSize: UInt32(inBuf.count * MemoryLayout<Float>.size),
                        mData: inBuf.baseAddress
                    )
                )
                var outABL = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 2,
                        mDataByteSize: UInt32(outBuf.count * MemoryLayout<Float>.size),
                        mData: outBuf.baseAddress
                    )
                )
                return DSPBufferProcessor.processAudioBuffers(
                    input: &inABL,
                    tapInputStartIndex: 0,
                    output: &outABL,
                    currentGain: &gain,
                    targetGain: 1.0,
                    isMuted: false
                )
            }
        }

        // Every single output frame (including trailing frames 441..<480) must be smoothly filled, never 0.0
        for sample in outSamples {
            #expect(abs(sample - 0.5) < 0.0001)
        }
    }
}
