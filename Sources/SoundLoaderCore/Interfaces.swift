import Foundation

/// Turns 16-bit PCM (any channel count, at its source rate) into the chip's sound format (.rbf contents).
public protocol SoundEncoder: Sendable {
    func encode(channels: [[Int16]], sourceRate: UInt32, targetRate: UInt32) throws -> Data
}

/// The W55U programmer as seen by the app.
public protocol FlashProgrammer: AnyObject {
    /// Number of 64 KiB blocks of the attached SPI flash, or nil if it cannot be identified.
    func readFlashBlocks() throws -> Int?
    func setFlashInfo(totalBytes: Int) throws
    func eraseBlocks(start: Int, count: Int) throws
    func program(_ data: Data, at address: Int) throws
    func close()
}

public enum FlashProgrammerError: LocalizedError {
    case deviceNotFound
    case notImplemented(String)
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .deviceNotFound: return String(localized: "No Sound Loader device found on USB.")
        case let .notImplemented(what): return String(localized: "Not implemented: \(what)")
        case let .io(msg): return String(localized: "USB error: \(msg)")
        }
    }
}

/// The encoder used by app and CLI.
public func defaultEncoder() throws -> SoundEncoder { MDPCMEncoder() }
