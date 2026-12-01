import Foundation
import SoundLoaderCore

// Diagnostic CLI for the W55U programmer.
//   sltool info                       – interfaces, BP0, flash ID
//   sltool read <addr> <len> <out>    – dump flash (addr 2 KiB aligned, hex with 0x allowed)
//   sltool image <out.bin> <rate> <file>…  – build a flash image without writing it
//   sltool write <image.bin>          – erase + program an image (uses detected flash size)
// Add -v anywhere to trace every command report.

var args = Array(CommandLine.arguments.dropFirst())
let verbose = args.contains("-v")
args.removeAll { $0 == "-v" }

func num(_ s: String) -> Int { s.hasPrefix("0x") ? Int(s.dropFirst(2), radix: 16)! : Int(s)! }
func open() throws -> W55UDevice {
    let d = try W55UDevice()
    if verbose { d.trace = { print($0) } }
    return d
}

do {
    switch args.first {
    case "info":
        let d = try open()
        defer { d.close() }
        print(d.interfaceInfo)
        print("BP0:", try d.getBP0().map { String(format: "%02X", $0) }.joined(separator: " "))
        let blocks = try d.readFlashBlocks()
        print("Flash:", blocks.map { "\($0) blocks = \($0 * 64) KiB" } ?? "not detected")
    case "read" where args.count == 4:
        let d = try open()
        defer { d.close() }
        _ = try d.readFlashBlocks()
        try d.setFlashInfo(totalBytes: 0)
        let data = try d.read(at: num(args[1]), count: num(args[2]))
        try data.write(to: URL(fileURLWithPath: args[3]))
        print("\(data.count) bytes read")
    case "encode" where args.count == 4:
        let pcm = try AudioDecoder.decode(url: URL(fileURLWithPath: args[1]))
        let start = Date()
        let rbf = try MDPCMEncoder().encode(channels: pcm.channels, sourceRate: pcm.sampleRate, targetRate: UInt32(num(args[3])))
        try rbf.write(to: URL(fileURLWithPath: args[2]))
        print("\(pcm.channels.count) channel(s), \(pcm.channels[0].count) Samples @ \(pcm.sampleRate) Hz -> \(rbf.count) Bytes in \(String(format: "%.2f", Date().timeIntervalSince(start))) s")
    case "image" where args.count >= 4:
        let loader = Loader(encoder: try defaultEncoder())
        let img = try loader.buildImage(files: args[3...].map { URL(fileURLWithPath: $0) }, sampleRate: UInt32(num(args[2]))) { print($0) }
        try img.write(to: URL(fileURLWithPath: args[1]))
        print("\(img.count) bytes")
    case "write" where args.count == 2:
        let img = try Data(contentsOf: URL(fileURLWithPath: args[1]))
        let d = try open()
        defer { d.close() }
        guard let blocks = try d.readFlashBlocks(), let size = FlashImage.FlashSize(rawValue: blocks) else {
            throw FlashProgrammerError.io("Flash size not detected")
        }
        try Loader.write(image: img, flash: size, to: d) { step in
            if case let .programming(p) = step { print(String(format: "\rWriting %3.0f %%", p * 100), terminator: "") } else { print(step) }
        }
        print()
    default:
        print("Usage: sltool [-v] info | encode <in> <out.rbf> <rate> | read <addr> <len> <out> | image <out> <rate> <files…> | write <image>")
        exit(2)
    }
} catch {
    FileHandle.standardError.write("Error: \(error.localizedDescription)\n".data(using: .utf8)!)
    exit(1)
}
