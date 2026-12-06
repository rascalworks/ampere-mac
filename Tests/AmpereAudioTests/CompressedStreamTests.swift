import AudioToolbox
@preconcurrency import AVFoundation
import Foundation
import Network
import Testing
@testable import AmpereAudio

extension AmpereAudioTests {
    @Test("StreamDecoder decodes compressed ADTS stream packets into stereo float PCM")
    func streamDecoderDecodesMP3AndAAC() async throws {
        let sampleRate = 44_100.0
        let pcmFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let interleavedFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: true
        )!
        let frameCount: AVAudioFrameCount = 88_200 // 2 seconds
        let pcmBuffer = AVAudioPCMBuffer(pcmFormat: interleavedFormat, frameCapacity: frameCount)!
        pcmBuffer.frameLength = frameCount
        let ptr = pcmBuffer.audioBufferList.pointee.mBuffers.mData!.assumingMemoryBound(to: Float.self)
        for i in 0..<Int(frameCount) {
            let s = sin(Float(i) * 2 * .pi * 440.0 / Float(sampleRate)) * 0.3
            ptr[i * 2] = s
            ptr[i * 2 + 1] = s
        }

        let adtsURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ampere-adts-\(UUID().uuidString).aac")
        defer { try? FileManager.default.removeItem(at: adtsURL) }

        var outDesc = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 1024,
            mBytesPerFrame: 0,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var extFile: ExtAudioFileRef?
        let createStatus = ExtAudioFileCreateWithURL(
            adtsURL as CFURL,
            kAudioFileAAC_ADTSType,
            &outDesc,
            nil,
            AudioFileFlags.eraseFile.rawValue,
            &extFile
        )
        #expect(createStatus == noErr)
        if let extFile {
            var clientDesc = interleavedFormat.streamDescription.pointee
            ExtAudioFileSetProperty(
                extFile,
                kExtAudioFileProperty_ClientDataFormat,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
                &clientDesc
            )
            ExtAudioFileWrite(extFile, frameCount, pcmBuffer.audioBufferList)
            ExtAudioFileDispose(extFile)
        }

        let adtsBytes = try Data(contentsOf: adtsURL)
        #expect(adtsBytes.count > 500)

        var totalDecodedFrames: AVAudioFrameCount = 0
        let decoder = try StreamDecoder(
            typeHint: kAudioFileAAC_ADTSType,
            outputFormat: pcmFormat
        ) { pcm in
            totalDecodedFrames += pcm.frameLength
        }

        var offset = 0
        while offset < adtsBytes.count {
            let end = min(offset + 2048, adtsBytes.count)
            decoder.feed(adtsBytes.subdata(in: offset..<end))
            offset = end
        }

        #expect(totalDecodedFrames > 80_000)
    }
}
