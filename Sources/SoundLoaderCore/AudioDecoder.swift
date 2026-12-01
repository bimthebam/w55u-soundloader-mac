import AVFoundation
import Foundation

public enum AudioDecoderError: LocalizedError {
    case unsupported(String)
    case conversionFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .unsupported(name): return String(localized: "\(name): unsupported format (for OGG/WMA please install ffmpeg: brew install ffmpeg).")
        case let .conversionFailed(msg): return String(localized: "Conversion failed: \(msg)")
        }
    }
}

/// 16-bit PCM at the file's own sample rate, one array per channel.
public struct PCMAudio: Sendable {
    public let sampleRate: UInt32
    public let channels: [[Int16]]
}

/// Decodes audio files without resampling; the original tool's resampler is applied by the encoder.
public enum AudioDecoder {
    public static let fileExtensions = ["wav", "mp3", "m4a", "aac", "aif", "aiff", "caf", "flac", "ogg", "wma"]

    public static func decode(url: URL) throws -> PCMAudio {
        do {
            return try decodeWithAVFoundation(url: url)
        } catch {
            guard let ffmpeg = ffmpegPath() else { throw AudioDecoderError.unsupported(url.lastPathComponent) }
            return try decodeWithFFmpeg(ffmpeg, url: url)
        }
    }

    /// Duration in seconds (for display), or nil if unreadable.
    public static func duration(url: URL) -> Double? {
        guard let f = try? AVAudioFile(forReading: url) else { return nil }
        return Double(f.length) / f.fileFormat.sampleRate
    }

    static func decodeWithAVFoundation(url: URL) throws -> PCMAudio {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: false)
        let format = file.processingFormat
        let nch = Int(format.channelCount)
        var chans = [[Int16]](repeating: [], count: nch)
        for c in 0..<nch { chans[c].reserveCapacity(Int(file.length)) }
        let chunk: AVAudioFrameCount = 65_536
        while file.framePosition < file.length {
            guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { break }
            try file.read(into: buf, frameCount: AVAudioFrameCount(min(Int64(chunk), file.length - file.framePosition)))
            let n = Int(buf.frameLength)
            if n == 0 { break }
            guard let data = buf.int16ChannelData else { throw AudioDecoderError.conversionFailed("PCM buffer") }
            for c in 0..<nch { chans[c].append(contentsOf: UnsafeBufferPointer(start: data[c], count: n)) }
        }
        guard let first = chans.first, !first.isEmpty else { throw AudioDecoderError.conversionFailed("no samples") }
        return PCMAudio(sampleRate: UInt32(format.sampleRate.rounded()), channels: chans)
    }

    static func ffmpegPath() -> String? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Fallback for formats AVFoundation can't read (OGG, WMA): convert to a temporary 16-bit WAV.
    static func decodeWithFFmpeg(_ ffmpeg: String, url: URL) throws -> PCMAudio {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = ["-v", "error", "-y", "-i", url.path, "-map_metadata", "-1", "-acodec", "pcm_s16le", tmp.path]
        let err = Pipe()
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw AudioDecoderError.conversionFailed(msg)
        }
        return try decodeWithAVFoundation(url: tmp)
    }
}
