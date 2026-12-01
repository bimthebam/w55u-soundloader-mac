import Foundation

/// The write workflow of the original tool, UI-independent.
public struct Loader {
    public static let programChunk = 4096

    public enum Step: Equatable, Sendable {
        case converting(String)
        case packing
        case connecting
        case erasing
        case programming(Double)
        case done
    }

    public enum LoaderError: LocalizedError {
        case noFiles
        case tooLarge(needed: Int, available: Int)

        public var errorDescription: String? {
            switch self {
            case .noFiles: return String(localized: "No audio files selected.")
            case let .tooLarge(needed, available):
                return String(localized: "Not enough flash memory: \(needed / 1024) KiB needed, \(available / 1024) KiB available.")
            }
        }
    }

    public let encoder: SoundEncoder

    public init(encoder: SoundEncoder) { self.encoder = encoder }

    /// Converts and packs all files into the flash image.
    public func buildImage(files: [URL], sampleRate: UInt32, led: FlashImage.LED = .level,
                           progress: (Step) -> Void) throws -> Data {
        guard !files.isEmpty else { throw LoaderError.noFiles }
        var sounds: [Data] = []
        for url in files.prefix(FlashImage.maxSounds) {
            progress(.converting(url.lastPathComponent))
            let pcm = try AudioDecoder.decode(url: url)
            sounds.append(try encoder.encode(channels: pcm.channels, sourceRate: pcm.sampleRate, targetRate: sampleRate))
        }
        progress(.packing)
        return FlashImage.build(sounds: sounds, sampleRate: sampleRate, led: led)
    }

    /// Erases and programs the image. Mirrors the original: erase only the blocks that are written.
    public static func write(image: Data, flash: FlashImage.FlashSize, to device: FlashProgrammer,
                      progress: (Step) -> Void) throws {
        let blocks = (image.count + FlashImage.blockSize - 1) / FlashImage.blockSize
        // The original requires strictly more flash blocks than needed (header area reserve).
        guard flash.blocks > blocks else { throw LoaderError.tooLarge(needed: image.count, available: flash.bytes - FlashImage.blockSize) }

        progress(.connecting)
        try device.setFlashInfo(totalBytes: flash.bytes)
        progress(.erasing)
        try device.eraseBlocks(start: 0, count: blocks)
        var offset = 0
        while offset < image.count {
            let n = min(Self.programChunk, image.count - offset)
            try device.program(image.subdata(in: offset..<offset + n), at: offset)
            offset += n
            progress(.programming(Double(offset) / Double(image.count)))
        }
        progress(.done)
    }
}
