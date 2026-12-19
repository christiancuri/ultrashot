import AVFoundation

/// Mixes the audio tracks of a finished recording into one.
///
/// A recording with both system audio and the microphone is written with one track per source.
/// QuickTime plays every track, but most players and messaging apps (WhatsApp, Slack, Teams)
/// play only the first audio track, so the microphone went missing there. This rewrites the
/// file with the video copied as-is and a single stereo AAC track mixing all audio tracks.
enum AudioTrackMixer {
    /// Rewrites `url` in place when it has more than one audio track; otherwise does nothing.
    static func mixAudioTracks(in url: URL) async throws {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard audioTracks.count > 1 else { return }
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let mixed = url.deletingLastPathComponent()
            .appending(path: ".\(UUID().uuidString)-mixed.mp4", directoryHint: .notDirectory)
        do {
            try await write(asset: asset, videoTracks: videoTracks, audioTracks: audioTracks, to: mixed)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: mixed)
        } catch {
            try? FileManager.default.removeItem(at: mixed)
            throw error
        }
    }

    private static func write(asset: AVAsset, videoTracks: [AVAssetTrack], audioTracks: [AVAssetTrack], to output: URL) async throws {
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = []

        for track in videoTracks {
            let formats = try await track.load(.formatDescriptions)
            let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: formats.first)
            input.transform = try await track.load(.preferredTransform)
            try add(readerOutput, to: reader, input, to: writer)
            pairs.append((readerOutput, input))
        }

        let mixOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: VideoEncoding.audioSettings(channels: 2))
        try add(mixOutput, to: reader, audioInput, to: writer)
        pairs.append((mixOutput, audioInput))

        guard reader.startReading() else {
            throw RecordingError.writerFailed(reader.error?.localizedDescription ?? "cannot read the recording")
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw RecordingError.writerFailed(writer.error?.localizedDescription ?? "cannot write the mixed recording")
        }
        writer.startSession(atSourceTime: .zero)

        let copy = Copy(reader: reader, writer: writer)
        await withTaskGroup(of: Void.self) { group in
            for (index, pair) in pairs.enumerated() {
                let transfer = Transfer(output: pair.0, input: pair.1)
                group.addTask { await copy.pump(transfer, label: "RecordingKit.AudioTrackMixer.\(index)") }
            }
        }

        guard reader.status == .completed else {
            writer.cancelWriting()
            throw RecordingError.writerFailed(reader.error?.localizedDescription ?? "reading the recording failed")
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw RecordingError.writerFailed(writer.error?.localizedDescription ?? "writing the mixed recording failed")
        }
    }

    private static func add(_ output: AVAssetReaderOutput, to reader: AVAssetReader, _ input: AVAssetWriterInput, to writer: AVAssetWriter) throws {
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output), writer.canAdd(input) else {
            throw RecordingError.writerFailed("cannot mix the audio tracks")
        }
        reader.add(output)
        writer.add(input)
    }

    /// One reader output feeding one writer input. AVFoundation objects are used from a single
    /// serial queue per transfer, as `requestMediaDataWhenReady` requires.
    private struct Transfer: @unchecked Sendable {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
    }

    /// Only touched on the transfer's serial queue.
    private final class PumpState: @unchecked Sendable {
        var done = false
    }

    private struct Copy: @unchecked Sendable {
        let reader: AVAssetReader
        let writer: AVAssetWriter

        func pump(_ transfer: Transfer, label: String) async {
            let queue = DispatchQueue(label: label)
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let state = PumpState()
                transfer.input.requestMediaDataWhenReady(on: queue) {
                    while !state.done, transfer.input.isReadyForMoreMediaData {
                        guard reader.status == .reading, writer.status == .writing,
                              let sample = transfer.output.copyNextSampleBuffer(),
                              transfer.input.append(sample) else {
                            state.done = true
                            transfer.input.markAsFinished()
                            continuation.resume()
                            return
                        }
                    }
                }
            }
        }
    }
}
