import CoreAudio
import Foundation

public enum DSPBufferProcessor {
    /// Converts a UI slider position (`0.0 ... 1.0`) into a natural perceptual amplitude scalar.
    /// `0.0 -> 0.0`, `0.5 -> ~0.30` (-10.5 dB), `1.0 -> 1.0` (0 dB).
    @inline(__always)
    public static func volumeToLinearGain(_ sliderVolume: Float) -> Float {
        let clamped = min(max(sliderVolume, 0.0), 1.0)
        if clamped <= 0.0005 { return 0.0 }
        if clamped >= 0.9995 { return 1.0 }
        return powf(clamped, 1.75)
    }

    /// Converts a peak linear sample (`0.0 ... 1.0`) into a normalized visual meter height (`0.0 ... 1.0`)
    /// spanning roughly `-48 dBFS ... 0 dBFS`.
    @inline(__always)
    public static func linearPeakToMeterLevel(_ peak: Float) -> Float {
        guard peak > 0.0001 else { return 0.0 }
        let db = 20.0 * log10f(min(peak, 1.0))
        let normalized = (db + 48.0) / 48.0
        return min(max(normalized, 0.0), 1.0)
    }

    @inline(__always)
    private static func readStereoSample(
        frame: Int,
        inCh0: Int,
        inPtr0: UnsafeMutablePointer<Float>,
        inPtr1: UnsafeMutablePointer<Float>?
    ) -> (Float, Float) {
        if inCh0 >= 2 {
            let base = frame * inCh0
            return (inPtr0[base], inPtr0[base + 1])
        } else if let p1 = inPtr1 {
            return (inPtr0[frame], p1[frame])
        } else {
            let mono = inPtr0[frame]
            return (mono, mono)
        }
    }

    /// Real-time safe audio buffer processor.
    /// - Zero heap allocations, zero locks, zero Objective-C or Swift ARC calls.
    /// - Supports interleaved stereo, non-interleaved planar stereo, mono, and multi-channel hardware outputs.
    /// - Automatically performs linear resampling if input and output frame counts ever differ.
    /// - Applies per-frame exponential gain smoothing to prevent clicks/zipper noise during rapid slider movement.
    @inline(__always)
    public static func processAudioBuffers(
        input: UnsafePointer<AudioBufferList>,
        tapInputStartIndex: Int,
        output: UnsafeMutablePointer<AudioBufferList>?,
        currentGain: inout Float,
        targetGain: Float,
        isMuted: Bool,
        smoothingCoeff: Float = 0.004
    ) -> Float {
        let inABL = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard inABL.count > 0 else {
            zeroOutputBuffers(output)
            return 0.0
        }

        var firstValidIndex: Int?
        let startIdx = min(max(tapInputStartIndex, 0), inABL.count - 1)
        for idx in startIdx..<inABL.count {
            if inABL[idx].mData != nil && inABL[idx].mDataByteSize > 0 {
                firstValidIndex = idx
                break
            }
        }
        if firstValidIndex == nil {
            for idx in 0..<startIdx {
                if inABL[idx].mData != nil && inABL[idx].mDataByteSize > 0 {
                    firstValidIndex = idx
                    break
                }
            }
        }

        guard let inIdx0 = firstValidIndex,
              let inRaw0 = inABL[inIdx0].mData else {
            zeroOutputBuffers(output)
            return 0.0
        }

        let inBuf0 = inABL[inIdx0]
        let inCh0 = max(Int(inBuf0.mNumberChannels), 1)
        let inFrames0 = Int(inBuf0.mDataByteSize) / (MemoryLayout<Float>.size * inCh0)
        guard inFrames0 > 0 else {
            zeroOutputBuffers(output)
            return 0.0
        }

        let inPtr0 = inRaw0.assumingMemoryBound(to: Float.self)

        var inPtr1: UnsafeMutablePointer<Float>?
        if inCh0 == 1 && (inIdx0 + 1) < inABL.count,
           let raw1 = inABL[inIdx0 + 1].mData,
           inABL[inIdx0 + 1].mNumberChannels == 1 {
            let frames1 = Int(inABL[inIdx0 + 1].mDataByteSize) / MemoryLayout<Float>.size
            if frames1 >= inFrames0 {
                inPtr1 = raw1.assumingMemoryBound(to: Float.self)
            }
        }

        guard let outRawABL = output else {
            var peak: Float = 0.0
            for frame in 0..<inFrames0 {
                let (left, right) = readStereoSample(frame: frame, inCh0: inCh0, inPtr0: inPtr0, inPtr1: inPtr1)
                let m = max(abs(left), abs(right))
                if m > peak { peak = m }
            }
            return peak
        }

        let outABL = UnsafeMutableAudioBufferListPointer(outRawABL)
        guard outABL.count > 0, let outRaw0 = outABL[0].mData else {
            return 0.0
        }

        for i in 0..<outABL.count {
            if let data = outABL[i].mData, outABL[i].mDataByteSize > 0 {
                memset(data, 0, Int(outABL[i].mDataByteSize))
            }
        }

        let outBuf0 = outABL[0]
        let outCh0 = max(Int(outBuf0.mNumberChannels), 1)
        let outFrames0 = Int(outBuf0.mDataByteSize) / (MemoryLayout<Float>.size * outCh0)
        guard outFrames0 > 0 else { return 0.0 }

        let outPtr0 = outRaw0.assumingMemoryBound(to: Float.self)
        var outPtr1: UnsafeMutablePointer<Float>?
        if outCh0 == 1 && outABL.count >= 2,
           let rawOut1 = outABL[1].mData,
           outABL[1].mNumberChannels >= 1 {
            let outFrames1 = Int(outABL[1].mDataByteSize) / (MemoryLayout<Float>.size * Int(outABL[1].mNumberChannels))
            if outFrames1 >= outFrames0 {
                outPtr1 = rawOut1.assumingMemoryBound(to: Float.self)
            }
        }

        let effectiveTarget: Float = isMuted ? 0.0 : targetGain
        var gain = currentGain
        var peak: Float = 0.0
        let sameFrameCount = (inFrames0 == outFrames0)
        let ratio: Float = sameFrameCount ? 1.0 : Float(inFrames0 - 1) / Float(max(outFrames0 - 1, 1))

        for outFrame in 0..<outFrames0 {
            gain += (effectiveTarget - gain) * smoothingCoeff
            if effectiveTarget == 0.0 && gain < 0.00001 {
                gain = 0.0
            }

            let inL: Float
            let inR: Float
            if sameFrameCount {
                (inL, inR) = readStereoSample(frame: outFrame, inCh0: inCh0, inPtr0: inPtr0, inPtr1: inPtr1)
            } else {
                let srcPos = Float(outFrame) * ratio
                let idx0 = min(max(Int(srcPos), 0), inFrames0 - 1)
                let idx1 = min(idx0 + 1, inFrames0 - 1)
                let frac = srcPos - Float(idx0)
                let (l0, r0) = readStereoSample(frame: idx0, inCh0: inCh0, inPtr0: inPtr0, inPtr1: inPtr1)
                let (l1, r1) = readStereoSample(frame: idx1, inCh0: inCh0, inPtr0: inPtr0, inPtr1: inPtr1)
                inL = l0 + (l1 - l0) * frac
                inR = r0 + (r1 - r0) * frac
            }

            let outL = inL * gain
            let outR = inR * gain

            if outCh0 >= 2 {
                let outBase = outFrame * outCh0
                outPtr0[outBase] = outL
                outPtr0[outBase + 1] = outR
            } else if let o1 = outPtr1 {
                outPtr0[outFrame] = outL
                o1[outFrame] = outR
            } else {
                outPtr0[outFrame] = (outL + outR) * 0.5
            }

            let framePeak = max(abs(outL), abs(outR))
            if framePeak > peak {
                peak = framePeak
            }
        }

        currentGain = gain
        return peak
    }

    @inline(__always)
    private static func zeroOutputBuffers(_ output: UnsafeMutablePointer<AudioBufferList>?) {
        guard let outRaw = output else { return }
        let outABL = UnsafeMutableAudioBufferListPointer(outRaw)
        for i in 0..<outABL.count {
            if let data = outABL[i].mData, outABL[i].mDataByteSize > 0 {
                memset(data, 0, Int(outABL[i].mDataByteSize))
            }
        }
    }
}
