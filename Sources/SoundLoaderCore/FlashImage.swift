import Foundation

/// Flash image layout as written by the original Windows "Sound Loader" (see docs/rbf-format.md).
public enum FlashImage {
    public static let maxSounds = 128
    public static let blockSize = 65_536
    public static let systemClock: UInt32 = 6_144_000
    static let headerLength = 16
    static let entrySize = 9   // per-sound descriptor
    static let lengthSize = 4  // per-sound length field

    public enum LED: Equatable, Sendable {
        case level           // 0
        case hz1, hz2, hz3   // 1..3
        case user(on: UInt8, off: UInt8) // in units of 5.3 ms

        var onOff: (UInt8, UInt8) {
            switch self {
            case .level: return (0, 0)
            case .hz1: return (94, 94)
            case .hz2: return (47, 47)
            case .hz3: return (31, 31)
            case let .user(on, off): return (on, off)
            }
        }
    }

    /// Timer prescaler (TMC) and reload value (TMV) for the playback sample rate.
    public static func clockSource(systemClock: UInt32 = systemClock, sampleRate: UInt32) -> (tmc: UInt8, tmv: UInt8) {
        let tmc: UInt8
        let div: UInt32
        if systemClock < 4_000_000 {
            (tmc, div) = sampleRate < 7_900 ? (1, 4) : (0, 2)
        } else if systemClock < 7_000_000 {
            if sampleRate < 6_900 { (tmc, div) = (2, 8) }
            else if sampleRate < 13_700 { (tmc, div) = (1, 4) }
            else { (tmc, div) = (0, 2) }
        } else {
            if sampleRate < 8_900 { (tmc, div) = (2, 8) }
            else if sampleRate < 17_700 { (tmc, div) = (1, 4) }
            else { (tmc, div) = (0, 2) }
        }
        let n = div &* sampleRate
        let q = systemClock % n < n / 2 ? systemClock / n : systemClock / n + 1
        return (tmc, UInt8(truncatingIfNeeded: q &- 1))
    }

    public static func logicalAddress(physical a: UInt32) -> UInt32 {
        let hi = (a >> 16) & 0xFFF
        let lo = a & 0xFFFF
        guard a < 16_777_216 else { return .max }
        if hi != 0 {
            return lo >= 32_768 ? (((hi << 1) + 1) << 16) + lo : ((hi << 1) << 16) + lo + 32_768
        }
        return lo >= 32_768 ? lo + 65_536 : lo
    }

    /// Builds the complete flash image from already encoded sound blobs (.rbf contents).
    public static func build(sounds: [Data], sampleRate: UInt32, led: LED = .level) -> Data {
        precondition(!sounds.isEmpty && sounds.count <= maxSounds)
        let count = sounds.count
        let tableEnd = headerLength + count * (entrySize + lengthSize)
        var img = Data(repeating: 0xFF, count: tableEnd)

        // Global header (16 bytes)
        let (on, off) = led.onOff
        let header: [UInt8] = [
            UInt8(count & 0xFF), UInt8((count >> 8) & 0xFF), 0xFF, 0xFF,
            on, 0, off, 0,
            0xFF, 0xFF, 8, 0xFF,
            8, 0xFF, 16, 0xFF, // product 8, version 16
        ]
        img.replaceSubrange(0..<headerLength, with: header)

        let (tmc, tmv) = clockSource(sampleRate: sampleRate)
        var phys = UInt32(tableEnd)
        for (i, sound) in sounds.enumerated() {
            let la = logicalAddress(physical: phys + 4_194_304)
            let entry: [UInt8] = [
                (tmc << 6) &+ 8, tmv,
                UInt8(la & 0xFF), UInt8((la >> 8) & 0xFF), UInt8((la >> 16) & 0xFF),
                136, 1, UInt8((la >> 24) & 3), 0xFF,
            ]
            let e = headerLength + i * entrySize
            img.replaceSubrange(e..<e + entrySize, with: entry)

            let len = UInt32(sound.count)
            let l = headerLength + count * entrySize + i * lengthSize
            img.replaceSubrange(l..<l + lengthSize, with: withUnsafeBytes(of: len.littleEndian, Array.init))

            img.append(sound)
            phys += len
        }
        return img
    }

    public enum FlashSize: Int, CaseIterable, Identifiable, Sendable {
        case mbit1 = 2, mbit2 = 4, mbit4 = 8, mbit8 = 16, mbit16 = 32, mbit32 = 64, mbit64 = 128, mbit128 = 256
        public var id: Int { rawValue }
        public var blocks: Int { rawValue }
        public var bytes: Int { rawValue * FlashImage.blockSize }
        public var label: String { "\(bytes * 8 / 1_048_576) MBit" }

        /// Seconds of audio that fit, using the original tool's estimate.
        public func capacitySeconds(sampleRate: UInt32) -> Int {
            (bytes - 8192) / 5 / Int(sampleRate)
        }
    }
}
