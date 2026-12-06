import AVFoundation
import Foundation
import os

/// Single-producer, single-consumer stereo ring.
///
/// The decoder writes. The audio render thread reads. Index updates take a lock
/// only for a couple of integers, so a `scheduleBuffer` call can no longer stall
/// the render thread and click while seconds of audio are still queued.
///
/// Sample storage is raw memory allocated once. Swift arrays shared between the
/// decoder and the render thread can trip copy-on-write (a multi-megabyte copy on
/// the writer, then a free on the audio thread when the reader drops the old
/// buffer), which is exactly the kind of work that makes the render thread miss
/// a deadline.
///
/// When the render thread runs dry it pauses itself and counts an underrun, so the
/// pipeline can rebuild a cushion before resuming instead of playing every
/// trickled-in packet the moment it lands (a string of split-second dropouts).
public final class StreamRing: @unchecked Sendable {
    private let capacity: Int
    private let mask: UInt64
    private let left: UnsafeMutablePointer<Float>
    private let right: UnsafeMutablePointer<Float>
    private let lock = OSAllocatedUnfairLock(initialState: State())

    private struct State {
        var read: UInt64 = 0
        var write: UInt64 = 0
        var enabled = false
        var generation = 0
        var sampleRate: Double = 44_100
        var underruns = 0
    }

    init(sampleRate: Double, capacitySeconds: Double = 8) {
        let frames = max(4096, Int(sampleRate * capacitySeconds))
        var power = 1
        while power < frames { power <<= 1 }
        capacity = power
        mask = UInt64(power - 1)
        left = UnsafeMutablePointer<Float>.allocate(capacity: power)
        left.initialize(repeating: 0, count: power)
        right = UnsafeMutablePointer<Float>.allocate(capacity: power)
        right.initialize(repeating: 0, count: power)
        lock.withLock { $0.sampleRate = sampleRate }
    }

    deinit {
        left.deallocate()
        right.deallocate()
    }

    /// Times the render thread ran out of audio while playing. Never reset by
    /// `stopAndClear`, so callers compare against the value they last saw.
    var underrunCount: Int {
        lock.withLock { $0.underruns }
    }

    var sampleRate: Double {
        get { lock.withLock { $0.sampleRate } }
        set { lock.withLock { $0.sampleRate = max(1, newValue) } }
    }

    var queuedSeconds: TimeInterval {
        lock.withLock { state in
            Double(Int(state.write &- state.read)) / state.sampleRate
        }
    }

    var isPlaybackEnabled: Bool {
        lock.withLock { $0.enabled }
    }

    func startPlayback() {
        lock.withLock { $0.enabled = true }
    }

    func stopAndClear() {
        lock.withLock { state in
            state.enabled = false
            state.generation += 1
            state.read = 0
            state.write = 0
        }
    }

    /// Copies decoded non-interleaved stereo into the ring. Returns frames accepted.
    @discardableResult
    func write(_ pcm: AVAudioPCMBuffer) -> Int {
        guard pcm.frameLength > 0, let src = pcm.floatChannelData else { return 0 }
        let channels = Int(pcm.format.channelCount)
        guard channels > 0 else { return 0 }
        let frames = Int(pcm.frameLength)

        let (start, count, generation) = lock.withLock { state -> (UInt64, Int, Int) in
            let free = capacity - Int(state.write &- state.read)
            let n = min(max(0, free - 1), frames)
            return (state.write, n, state.generation)
        }
        guard count > 0 else { return 0 }

        let leftSrc = src[0]
        let rightSrc = channels > 1 ? src[1] : src[0]
        let startIndex = Int(start & mask)
        let firstPart = min(count, capacity - startIndex)
        left.advanced(by: startIndex).update(from: leftSrc, count: firstPart)
        right.advanced(by: startIndex).update(from: rightSrc, count: firstPart)
        let secondPart = count - firstPart
        if secondPart > 0 {
            left.update(from: leftSrc.advanced(by: firstPart), count: secondPart)
            right.update(from: rightSrc.advanced(by: firstPart), count: secondPart)
        }

        lock.withLock { state in
            guard state.generation == generation, state.write == start else { return }
            state.write = start &+ UInt64(count)
        }
        return count
    }

    /// Pulls `frameCount` frames into a non-interleaved render buffer. Missing frames stay silent.
    func render(frameCount: AVAudioFrameCount, into abl: UnsafeMutablePointer<AudioBufferList>) -> AVAudioFrameCount {
        let buffers = UnsafeMutableAudioBufferListPointer(abl)
        let frames = Int(frameCount)
        guard frames > 0, buffers.count >= 1 else { return 0 }

        for buffer in buffers {
            guard let data = buffer.mData else { continue }
            memset(data, 0, frames * MemoryLayout<Float>.size)
        }

        let (start, count, generation) = lock.withLock { state -> (UInt64, Int, Int) in
            guard state.enabled else { return (0, 0, state.generation) }
            let have = Int(state.write &- state.read)
            if have < frames {
                // Ran dry. Stop pulling until the pipeline has rebuilt a cushion.
                state.enabled = false
                state.underruns &+= 1
            }
            return (state.read, min(have, frames), state.generation)
        }
        guard count > 0 else { return 0 }

        let leftDst = buffers[0].mData?.assumingMemoryBound(to: Float.self)
        let rightDst = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : leftDst
        let startIndex = Int(start & mask)
        let firstPart = min(count, capacity - startIndex)
        let secondPart = count - firstPart
        if let leftDst {
            leftDst.update(from: left.advanced(by: startIndex), count: firstPart)
            if secondPart > 0 {
                leftDst.advanced(by: firstPart).update(from: left, count: secondPart)
            }
        }
        if let rightDst, rightDst != leftDst {
            rightDst.update(from: right.advanced(by: startIndex), count: firstPart)
            if secondPart > 0 {
                rightDst.advanced(by: firstPart).update(from: right, count: secondPart)
            }
        }

        lock.withLock { state in
            // `enabled` may have just been cleared by this same pull running dry; the
            // frames were still copied out, so they must still be consumed.
            guard state.generation == generation, state.read == start else { return }
            state.read = start &+ UInt64(count)
        }
        return AVAudioFrameCount(count)
    }
}
