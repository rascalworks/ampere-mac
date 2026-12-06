import AudioToolbox
@preconcurrency import AVFoundation
import Foundation
import os

/// Parses a continuous stream of compressed audio bytes (MP3, AAC/ADTS, AAC-in-ADTS, WAV)
/// using `AudioFileStream` and converts the resulting packets into standard stereo float
/// `AVAudioPCMBuffer` instances ready to be scheduled on `AVAudioPlayerNode`.
public final class StreamDecoder {
    private var streamID: AudioFileStreamID?
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    public private(set) var outputFormat: AVAudioFormat
    public var onPCMBuffer: ((AVAudioPCMBuffer) -> Void)?

    /// Infers the `AudioFileTypeID` hint from an HTTP `Content-Type` header or stream URL.
    /// Returns `0` (let `AudioFileStream` auto-detect from magic/sync bytes) if uncertain,
    /// because many Radio Browser stations report `application/octet-stream` or mislabel MP3/AAC.
    public static func fileTypeHint(mimeType: String?, url: URL? = nil) -> AudioFileTypeID {
        let lowerMime = (mimeType ?? "").lowercased()
        if lowerMime.contains("aac") || lowerMime.contains("aacp") {
            return kAudioFileAAC_ADTSType
        }
        if lowerMime.contains("mpeg") || lowerMime.contains("mp3") {
            return kAudioFileMP3Type
        }
        if lowerMime.contains("mp4") || lowerMime.contains("m4a") {
            return kAudioFileM4AType
        }
        if lowerMime.contains("wav") {
            return kAudioFileWAVEType
        }
        if let ext = url?.pathExtension.lowercased() {
            switch ext {
            case "mp3": return kAudioFileMP3Type
            case "aac": return kAudioFileAAC_ADTSType
            case "m4a", "mp4": return kAudioFileM4AType
            case "wav": return kAudioFileWAVEType
            default: break
            }
        }
        // Default to MP3 so AudioFileStream locks onto sync frames immediately without waiting
        // for a large header probe buffer.
        return kAudioFileMP3Type
    }

    public init(
        typeHint: AudioFileTypeID = kAudioFileMP3Type,
        outputFormat: AVAudioFormat,
        onPCMBuffer: ((AVAudioPCMBuffer) -> Void)? = nil
    ) throws {
        self.outputFormat = outputFormat
        self.onPCMBuffer = onPCMBuffer

        let context = Unmanaged.passUnretained(self).toOpaque()
        var openedID: AudioFileStreamID?

        let status = AudioFileStreamOpen(
            context,
            { clientData, streamID, propertyID, _ in
                let decoder = Unmanaged<StreamDecoder>.fromOpaque(clientData).takeUnretainedValue()
                decoder.handlePropertyChange(streamID: streamID, propertyID: propertyID)
            },
            { clientData, numberBytes, numberPackets, inputData, packetDescriptions in
                let decoder = Unmanaged<StreamDecoder>.fromOpaque(clientData).takeUnretainedValue()
                decoder.handlePackets(
                    byteCount: numberBytes,
                    packetCount: numberPackets,
                    inputData: inputData,
                    packetDescriptions: packetDescriptions
                )
            },
            typeHint,
            &openedID
        )

        guard status == noErr, let openedID else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        self.streamID = openedID
    }

    deinit {
        if let streamID {
            AudioFileStreamClose(streamID)
        }
    }

    /// Feeds raw compressed audio bytes (with ICY metadata already stripped) into the parser.
    public func feed(_ data: Data) {
        guard let streamID, !data.isEmpty else { return }
        let status = data.withUnsafeBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.baseAddress else { return noErr }
            return AudioFileStreamParseBytes(
                streamID,
                UInt32(rawBuffer.count),
                baseAddress,
                []
            )
        }
        if status != noErr {
            let size = data.count
            radioLog.error("parser error \(status) on a \(size)-byte chunk (bytes lost)")
        }
    }

    private func handlePropertyChange(
        streamID: AudioFileStreamID,
        propertyID: AudioFileStreamPropertyID
    ) {
        guard propertyID == kAudioFileStreamProperty_ReadyToProducePackets else { return }

        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioFileStreamGetProperty(
            streamID,
            kAudioFileStreamProperty_DataFormat,
            &asbdSize,
            &asbd
        )
        guard status == noErr, let format = AVAudioFormat(streamDescription: &asbd) else { return }

        self.inputFormat = format
        // Play at the station's own sample rate. Forcing 48 kHz AAC down to 44.1 kHz
        // here makes the ring fill and then drain, because the two clocks disagree.
        let nativeRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : outputFormat.sampleRate
        if let native = AVAudioFormat(standardFormatWithSampleRate: nativeRate, channels: 2) {
            outputFormat = native
        }
        let newConverter = AVAudioConverter(from: format, to: outputFormat)
        // Live decode. The default prime method asks for trailing frames and, when a
        // chunk ends, can fill that hole with silence. That is a periodic stutter.
        newConverter?.primeMethod = .none

        var cookieSize: UInt32 = 0
        var writable: DarwinBoolean = false
        if AudioFileStreamGetPropertyInfo(
            streamID,
            kAudioFileStreamProperty_MagicCookieData,
            &cookieSize,
            &writable
        ) == noErr, cookieSize > 0 {
            var cookie = Data(count: Int(cookieSize))
            let cookieStatus = cookie.withUnsafeMutableBytes { ptr -> OSStatus in
                guard let base = ptr.baseAddress else { return -1 }
                return AudioFileStreamGetProperty(
                    streamID,
                    kAudioFileStreamProperty_MagicCookieData,
                    &cookieSize,
                    base
                )
            }
            if cookieStatus == noErr {
                newConverter?.magicCookie = cookie
            }
        }

        self.converter = newConverter
    }

    private func handlePackets(
        byteCount: UInt32,
        packetCount: UInt32,
        inputData: UnsafeRawPointer,
        packetDescriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?
    ) {
        guard let inputFormat, let converter, packetCount > 0, byteCount > 0 else { return }

        let asbd = inputFormat.streamDescription.pointee
        // VBR streams often report 0 frames per packet. Sizing the output for 1
        // frame drops the rest of the batch: a click at the cut, then a skip.
        let framesPerPacket = max(asbd.mFramesPerPacket, 2048)
        let sampleRateRatio = outputFormat.sampleRate / max(1.0, inputFormat.sampleRate)

        if asbd.mFormatID == kAudioFormatLinearPCM {
            let bytesPerFrame = max(1, asbd.mBytesPerFrame)
            let frameCount = byteCount / bytesPerFrame
            guard frameCount > 0,
                  let srcPCM = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount)
            else { return }
            srcPCM.frameLength = frameCount
            let dstList = srcPCM.mutableAudioBufferList
            if dstList.pointee.mNumberBuffers == 1, let mData = dstList.pointee.mBuffers.mData {
                mData.copyMemory(from: inputData, byteCount: Int(byteCount))
                dstList.pointee.mBuffers.mDataByteSize = byteCount
            }

            let outCapacity = AVAudioFrameCount(Double(frameCount) * sampleRateRatio) + 512
            guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outCapacity) else {
                return
            }

            nonisolated(unsafe) let sendableInput = srcPCM
            final class FeedState: @unchecked Sendable { var fed = false }
            let feedState = FeedState()

            var conversionError: NSError?
            let status = converter.convert(to: pcmBuffer, error: &conversionError) { _, outStatus in
                if feedState.fed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                feedState.fed = true
                outStatus.pointee = .haveData
                return sendableInput
            }
            if (status == .haveData || status == .inputRanDry),
               conversionError == nil,
               pcmBuffer.frameLength > 0 {
                onPCMBuffer?(pcmBuffer)
            }
            return
        }

        // Compressed packets (MP3, AAC/ADTS, etc.): build per-packet descriptors and feed
        // packets through AVAudioConverter so every packet in the batch is decoded.
        let count = Int(packetCount)
        var descs: [AudioStreamPacketDescription] = []
        descs.reserveCapacity(count)

        if let packetDescriptions {
            for i in 0..<count {
                descs.append(packetDescriptions[i])
            }
        } else {
            let bytesPerPacket = asbd.mBytesPerPacket > 0
                ? Int(asbd.mBytesPerPacket)
                : max(1, Int(byteCount) / count)
            var offset: Int64 = 0
            for _ in 0..<count {
                let remaining = max(0, Int(byteCount) - Int(offset))
                let size = min(bytesPerPacket, remaining)
                descs.append(
                    AudioStreamPacketDescription(
                        mStartOffset: offset,
                        mVariableFramesInPacket: 0,
                        mDataByteSize: UInt32(size)
                    )
                )
                offset += Int64(size)
            }
        }

        final class PacketFeeder: @unchecked Sendable {
            let format: AVAudioFormat
            let basePtr: UnsafeRawPointer
            let totalByteCount: Int
            let descriptions: [AudioStreamPacketDescription]
            var index = 0

            init(
                format: AVAudioFormat,
                basePtr: UnsafeRawPointer,
                totalByteCount: Int,
                descriptions: [AudioStreamPacketDescription]
            ) {
                self.format = format
                self.basePtr = basePtr
                self.totalByteCount = totalByteCount
                self.descriptions = descriptions
            }

            func nextBuffer() -> AVAudioCompressedBuffer? {
                guard index < descriptions.count else { return nil }
                let desc = descriptions[index]
                index += 1

                let start = Int(desc.mStartOffset)
                let size = Int(desc.mDataByteSize)
                guard start >= 0, size > 0, start + size <= totalByteCount else { return nil }

                let single = AVAudioCompressedBuffer(
                    format: format,
                    packetCapacity: 1,
                    maximumPacketSize: size
                )
                single.data.copyMemory(from: basePtr.advanced(by: start), byteCount: size)
                single.byteLength = UInt32(size)
                single.packetCount = 1
                if let dstDesc = single.packetDescriptions {
                    dstDesc.pointee = AudioStreamPacketDescription(
                        mStartOffset: 0,
                        mVariableFramesInPacket: desc.mVariableFramesInPacket,
                        mDataByteSize: UInt32(size)
                    )
                }
                return single
            }
        }

        let feeder = PacketFeeder(
            format: inputFormat,
            basePtr: inputData,
            totalByteCount: Int(byteCount),
            descriptions: descs
        )

        var stalled = 0
        while feeder.index < descs.count {
            let packetsLeft = descs.count - feeder.index
            let capacity = AVAudioFrameCount(
                Double(UInt32(packetsLeft) * framesPerPacket) * max(sampleRateRatio, 1)
            ) + 8192
            guard let pcmBuffer = AVAudioPCMBuffer(
                pcmFormat: outputFormat,
                frameCapacity: capacity
            ) else { return }

            let fedBefore = feeder.index
            var conversionError: NSError?
            let status = converter.convert(to: pcmBuffer, error: &conversionError) { _, outStatus in
                if let packetBuffer = feeder.nextBuffer() {
                    outStatus.pointee = .haveData
                    return packetBuffer
                } else {
                    outStatus.pointee = .noDataNow
                    return nil
                }
            }

            if pcmBuffer.frameLength > 0 {
                onPCMBuffer?(pcmBuffer)
            }
            if conversionError != nil || status == .error {
                // The rest of this packet batch is dropped: an audible skip.
                let dropped = descs.count - feeder.index
                let total = descs.count
                let reason = conversionError.map { String(describing: $0) } ?? "status .error"
                radioLog.error("decoder error, dropped \(dropped) of \(total) packets: \(reason, privacy: .public)")
                return
            }
            if feeder.index == fedBefore {
                stalled += 1
                if pcmBuffer.frameLength == 0 || stalled > 3 { return }
            } else {
                stalled = 0
            }
        }
    }
}
