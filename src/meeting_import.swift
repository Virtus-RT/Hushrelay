import AVFAudio
import AVFoundation
import AudioToolbox
import CoreMedia
import Foundation

private let importSampleRate: Double = 16_000
private let importInputFrames: AVAudioFrameCount = 32_768

private struct ImportError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

private func writeImportError(
    _ message: String,
    to destination: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) {
    destination?.pointee = strdup(message)
}

private func importPath(_ pointer: UnsafePointer<CChar>?) -> String? {
    guard let pointer else { return nil }
    return String(cString: pointer)
}

@_cdecl("hushrelay_meeting_import_decode")
public func hushrelayMeetingImportDecode(
    _ inputPath: UnsafePointer<CChar>?,
    _ outputPath: UnsafePointer<CChar>?,
    _ isCancelled: (@convention(c) () -> Int32)?,
    _ errorOutput: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard let inputPath = importPath(inputPath),
          let outputPath = importPath(outputPath),
          let isCancelled
    else {
        writeImportError(
            "The audio import received no file path or cancellation check.",
            to: errorOutput
        )
        return 1
    }
    do {
        let input = URL(fileURLWithPath: inputPath)
        // A video's sound is its audio tracks, which AVAudioFile can't open
        // inside a movie container.
        if movieExtensions.contains(input.pathExtension.lowercased()) {
            try convertMovie(input, to: URL(fileURLWithPath: outputPath), isCancelled: isCancelled)
        } else {
            try convertAudio(input, to: URL(fileURLWithPath: outputPath), isCancelled: isCancelled)
        }
        return 0
    } catch {
        writeImportError(
            (error as? LocalizedError)?.errorDescription ?? error.localizedDescription,
            to: errorOutput
        )
        return 1
    }
}

@_cdecl("hushrelay_meeting_import_free_string")
public func hushrelayMeetingImportFreeString(_ string: UnsafeMutablePointer<CChar>?) {
    free(string)
}

/// Streams `inputURL` to a 16 kHz mono 32-bit float WAV at `outputURL` in
/// bounded blocks, so a long recording never loads whole into memory.
/// `isCancelled` is checked between blocks, and in each input read, so a quit
/// stops decode early enough for the caller to remove its folder.
private func convertAudio(
    _ inputURL: URL,
    to outputURL: URL,
    isCancelled: @convention(c) () -> Int32
) throws {
    let input = try AVAudioFile(forReading: inputURL)
    guard let outputFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: importSampleRate,
        channels: 1,
        interleaved: false
    ) else {
        throw ImportError("Hushrelay could not convert audio to 16 kHz.")
    }
    guard let converter = AVAudioConverter(from: input.processingFormat, to: outputFormat) else {
        throw ImportError("Hushrelay could not read this audio file's format.")
    }
    // Stereo and multichannel files mix down; the converter otherwise keeps
    // one channel and drops the rest.
    converter.downmix = true
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVAudioFileTypeKey: kAudioFileWAVEType,
        AVSampleRateKey: importSampleRate,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ]
    let output = try AVAudioFile(
        forWriting: outputURL,
        settings: settings,
        commonFormat: .pcmFormatFloat32,
        interleaved: false
    )
    // The header is written when the file closes; do it before Rust reads it.
    defer { output.close() }

    let inputFormat = input.processingFormat
    // One output buffer holds a whole input block, so the converter never has
    // to keep a returned input buffer for a later call.
    let ratio = importSampleRate / max(inputFormat.sampleRate, 1)
    let outputFrames = AVAudioFrameCount(
        min(1_048_576, max(1, Int((Double(importInputFrames) * max(1, ratio)).rounded(.up)) + 64))
    )
    guard
        let inputBuffer = AVAudioPCMBuffer(
            pcmFormat: inputFormat,
            frameCapacity: importInputFrames
        ),
        let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: outputFormat,
            frameCapacity: outputFrames
        )
    else {
        throw ImportError("Hushrelay ran out of memory converting this audio file.")
    }

    var inputExhausted = false
    var finished = false
    var failure: Error?
    var wroteFrames: AVAudioFramePosition = 0
    var previousReadShort = false

    while !finished {
        if isCancelled() != 0 {
            throw ImportError("Hushrelay is quitting; the audio was not imported.")
        }
        try autoreleasepool {
            outputBuffer.frameLength = 0
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) {
                _, inputStatus in
                // Once the file has no more audio, keep answering end of
                // stream; a no-data answer would make the converter wait.
                if inputExhausted {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                if isCancelled() != 0 {
                    failure = ImportError("Hushrelay is quitting; the audio was not imported.")
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputBuffer.frameLength = 0
                do {
                    try input.read(into: inputBuffer)
                } catch {
                    let code = (error as NSError).code
                    // A short or malformed file ends at EOF, not as a read
                    // failure. AVAudioFile can answer the tail with a generic
                    // nilError instead of a zero-frame read; at or after the
                    // file's recorded end, or after the previous read was
                    // short (MP3's estimated length can be too high), that is
                    // EOF. A mid-file error after a full read still fails.
                    if code == Int(kAudioFileEndOfFileError)
                        || input.framePosition >= input.length
                        || previousReadShort
                    {
                        inputExhausted = true
                        inputStatus.pointee = .endOfStream
                    } else {
                        failure = ImportError(
                            "Hushrelay could not read the audio at frame \(input.framePosition) of \(input.length): \(error.localizedDescription)"
                        )
                        inputStatus.pointee = .endOfStream
                    }
                    return nil
                }
                if inputBuffer.frameLength == 0 {
                    inputExhausted = true
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                // A short read is not EOF by itself; it only lets a following
                // read error at the tail count as EOF.
                previousReadShort =
                    inputBuffer.frameLength < inputBuffer.frameCapacity
                inputStatus.pointee = .haveData
                return inputBuffer
            }
            if let failure {
                throw failure
            }
            if let conversionError {
                throw conversionError
            }
            // Every status may carry audio: write it before deciding whether
            // the run is over.
            if outputBuffer.frameLength > 0 {
                try output.write(from: outputBuffer)
                wroteFrames += AVAudioFramePosition(outputBuffer.frameLength)
            }
            switch status {
            case .haveData:
                break
            case .inputRanDry:
                // With the input block always answering data or end of
                // stream, this only means the converter has no output and
                // nothing left to read.
                if inputExhausted && outputBuffer.frameLength == 0 {
                    finished = true
                }
            case .endOfStream:
                finished = true
            case .error:
                throw ImportError("Hushrelay could not convert this audio file.")
            @unknown default:
                throw ImportError("Hushrelay could not convert this audio file.")
            }
        }
    }
    if wroteFrames == 0 {
        throw ImportError("The audio file has no sound.")
    }
}

/// Labs › More ways to import meetings: movies whose sound is read through
/// AVAssetReader. The picture is never decoded.
private let movieExtensions: Set<String> = ["mp4", "mov", "m4v"]

private let wavSettings: [String: Any] = [
    AVFormatIDKey: kAudioFormatLinearPCM,
    AVAudioFileTypeKey: kAudioFileWAVEType,
    AVSampleRateKey: importSampleRate,
    AVNumberOfChannelsKey: 1,
    AVLinearPCMBitDepthKey: 32,
    AVLinearPCMIsFloatKey: true,
    AVLinearPCMIsBigEndianKey: false,
    AVLinearPCMIsNonInterleaved: false,
]

/// The asset's audio tracks, loaded on a task this thread waits for: the
/// bridge is called from Hushrelay's own import thread, never the main one.
private func audioTracks(of asset: AVURLAsset) throws -> [AVAssetTrack] {
    final class Box: @unchecked Sendable {
        var result: Result<[AVAssetTrack], Error> = .success([])
    }
    let box = Box()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do {
            box.result = .success(try await asset.loadTracks(withMediaType: .audio))
        } catch {
            box.result = .failure(error)
        }
        done.signal()
    }
    done.wait()
    return try box.result.get()
}

/// Mixes every audio track of a movie down to a 16 kHz mono 32-bit float
/// WAV at `outputURL`, one sample buffer at a time, checking `isCancelled`
/// between buffers like [convertAudio].
private func convertMovie(
    _ inputURL: URL,
    to outputURL: URL,
    isCancelled: @convention(c) () -> Int32
) throws {
    let asset = AVURLAsset(url: inputURL)
    let tracks = try audioTracks(of: asset)
    if tracks.isEmpty {
        throw ImportError("The video has no sound to transcribe.")
    }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: importSampleRate,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ])
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else {
        throw ImportError("Hushrelay could not read this video's sound.")
    }
    reader.add(output)
    guard reader.startReading() else {
        throw ImportError(reader.error?.localizedDescription ?? "Hushrelay could not read this video's sound.")
    }
    defer { reader.cancelReading() }
    guard let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: importSampleRate,
        channels: 1,
        interleaved: false
    ) else {
        throw ImportError("Hushrelay could not convert audio to 16 kHz.")
    }
    let file = try AVAudioFile(
        forWriting: outputURL,
        settings: wavSettings,
        commonFormat: .pcmFormatFloat32,
        interleaved: false
    )
    // The header is written when the file closes; do it before Rust reads it.
    defer { file.close() }

    var wroteFrames: AVAudioFramePosition = 0
    var finished = false
    while !finished {
        if isCancelled() != 0 {
            throw ImportError("Hushrelay is quitting; the audio was not imported.")
        }
        try autoreleasepool {
            guard let sample = output.copyNextSampleBuffer() else {
                finished = true
                return
            }
            let frames = CMSampleBufferGetNumSamples(sample)
            if frames <= 0 {
                return
            }
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(frames)
            ) else {
                throw ImportError("Hushrelay ran out of memory converting this video's sound.")
            }
            buffer.frameLength = AVAudioFrameCount(frames)
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
                sample,
                at: 0,
                frameCount: Int32(frames),
                into: buffer.mutableAudioBufferList
            )
            guard status == noErr else {
                throw ImportError("Hushrelay could not read this video's sound (\(status)).")
            }
            try file.write(from: buffer)
            wroteFrames += AVAudioFramePosition(frames)
        }
    }
    if reader.status == .failed {
        throw ImportError(reader.error?.localizedDescription ?? "Hushrelay could not read this video's sound.")
    }
    if wroteFrames == 0 {
        throw ImportError("The video has no sound to transcribe.")
    }
}
