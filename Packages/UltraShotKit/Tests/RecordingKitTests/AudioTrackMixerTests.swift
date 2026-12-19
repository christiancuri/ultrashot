import AVFoundation
import CoreMedia
import Foundation
@testable import RecordingKit
import Testing

/// Builds a short MP4 shaped like a recording with system audio and microphone (video, a silent
/// stereo track, a mono tone track), mixes it, and checks the result has one audible audio track.
@Suite("Audio track mixer", .timeLimit(.minutes(1)))
struct AudioTrackMixerTests {
    private static let seconds = 2
    private static let sampleRate = 48_000

    @Test func mixesTwoAudioTracksIntoOneAudibleTrack() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "mixer-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        try await Self.writeTwoTrackMovie(to: url)
        #expect(try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).count == 2)

        try await AudioTrackMixer.mixAudioTracks(in: url)

        let asset = AVURLAsset(url: url)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        #expect(audio.count == 1)
        #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
        let format = try #require(try await audio.first?.load(.formatDescriptions).first)
        #expect(format.audioStreamBasicDescription?.mChannelsPerFrame == 2)
        let duration = try await asset.load(.duration).seconds
        #expect(abs(duration - Double(Self.seconds)) < 0.2)
        // The tone came from the second (microphone) track: it must be in the mix.
        #expect(try await Self.peak(of: asset) > 0.1)
    }

    @Test func leavesSingleAudioTrackFilesAlone() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "mixer-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        try await Self.writeTwoTrackMovie(to: url, secondTrack: false)
        let before = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date

        try await AudioTrackMixer.mixAudioTracks(in: url)

        let after = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        #expect(before == after)
        #expect(try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).count == 1)
    }

    // MARK: Fixtures

    private static func writeTwoTrackMovie(to url: URL, secondTrack: Bool = true) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: VideoEncoding.videoSettings(size: PixelSize(width: 64, height: 64), frameRate: 10))
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64,
            kCVPixelBufferHeightKey as String: 64
        ])
        let silent = AVAssetWriterInput(mediaType: .audio, outputSettings: VideoEncoding.audioSettings(channels: 2))
        let tone = AVAssetWriterInput(mediaType: .audio, outputSettings: VideoEncoding.audioSettings(channels: 1))
        // Real-time inputs don't wait on each other's interleaving, so the tracks can be
        // written one after the other.
        for input in [video, silent, tone] { input.expectsMediaDataInRealTime = true }
        writer.add(video)
        writer.add(silent)
        if secondTrack { writer.add(tone) }
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<(seconds * 10) {
            while !video.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &buffer)
            adaptor.append(try #require(buffer), withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        try await appendAudio(to: silent, channels: 2, amplitude: 0)
        if secondTrack { try await appendAudio(to: tone, channels: 1, amplitude: 0.5) }
        video.markAsFinished()
        silent.markAsFinished()
        if secondTrack { tone.markAsFinished() }
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    /// `seconds` of a 440 Hz sine (or silence) as 16-bit PCM, in 1024-frame buffers.
    private static func appendAudio(to input: AVAssetWriterInput, channels: Int, amplitude: Double) async throws {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: UInt32(2 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(2 * channels),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 16, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format
        )
        let chunk = 1024
        var start = 0
        while start < seconds * sampleRate {
            let frames = min(chunk, seconds * sampleRate - start)
            var samples = [Int16](repeating: 0, count: frames * channels)
            for index in 0..<frames {
                let value = Int16(amplitude * 32_767 * sin(2 * .pi * 440 * Double(start + index) / Double(sampleRate)))
                for channel in 0..<channels { samples[index * channels + channel] = value }
            }
            let byteCount = samples.count * 2
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(
                allocator: nil, memoryBlock: nil, blockLength: byteCount, blockAllocator: nil,
                customBlockSource: nil, offsetToData: 0, dataLength: byteCount, flags: 0, blockBufferOut: &block
            )
            let blockBuffer = try #require(block)
            samples.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                _ = CMBlockBufferReplaceDataBytes(with: base, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: byteCount)
            }
            var sample: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: blockBuffer, formatDescription: try #require(format), sampleCount: frames,
                presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(sampleRate)),
                packetDescriptions: nil, sampleBufferOut: &sample
            )
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            input.append(try #require(sample))
            start += frames
        }
    }

    /// Largest absolute sample of the asset's audio, decoded to float.
    private static func peak(of asset: AVAsset) async throws -> Float {
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        reader.add(output)
        #expect(reader.startReading())
        var peak: Float = 0
        while let sample = output.copyNextSampleBuffer(), let block = sample.dataBuffer {
            let data = try block.dataBytes()
            data.withUnsafeBytes { raw in
                for value in raw.bindMemory(to: Float.self) { peak = max(peak, abs(value)) }
            }
        }
        return peak
    }
}
