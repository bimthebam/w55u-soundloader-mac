import Foundation
import IOKit
import IOUSBHost

/// USB driver for the W55U01 programmer (see docs/usb-protocol.md).
///
/// The W55U01 programmer is a composite USB device (VID 0x0416, PID 0x9391) with two HID
/// interfaces that are driven exclusively through feature reports (report ID 0).
/// macOS does not bind its HID driver to them (they have no input reports), so the feature
/// reports are sent as plain HID class control requests (SET_REPORT / GET_REPORT) via IOUSBHost:
///  - command interface: 5-byte reports  [OP p0 p1 p2 p3]  -> reply [OP r0 r1 r2 r3]
///  - data interface:    2048-byte pages, address auto-increments on the device
public final class W55UDevice: FlashProgrammer {
    public static let vendorID = 0x0416
    public static let productID = 0x9391
    static let commandSize = 5
    static let pageSize = 2048
    static let spiBlockSize = 0x10000

    public enum Op: UInt8 {
        case session = 0x51      // Q
        case flashInfo = 0x52    // R
        case initFlash = 0x53    // S
        case erase = 0x54        // T
        case setAddress = 0x55   // U
        case version = 0x5A      // Z
        case getBP1 = 0x5C, setBP1 = 0x5D, getBP0 = 0x5E, setBP0 = 0x5F
    }

    /// Known SPI flash parts (class 2).
    /// id1 -> (total size, erase ms per block)
    static let spiTable: [UInt8: (size: Int, eraseMs: Int)] = [
        0x10: (0x20000, 2000), 0x50: (0x20000, 2000),
        0x11: (0x40000, 2000), 0x51: (0x40000, 2000),
        0x12: (0x80000, 2000), 0x52: (0x80000, 2000),
        0x13: (0x100000, 2000), 0x53: (0x100000, 2000),
        0x14: (0x200000, 2000), 0x15: (0x400000, 2000),
        0x16: (0x800000, 2000), 0x17: (0x1000000, 2000),
        0x32: (0x200000, 2000), 0x42: (0x200000, 2000),
        0x9D: (0x40000, 1000),
    ]

    /// Optional trace of every report (for debugging against a USB capture).
    public var trace: ((String) -> Void)?

    private final class Port {
        let intf: IOUSBHostInterface
        let number: UInt16
        let reportDescriptor: [UInt8]
        init(_ intf: IOUSBHostInterface, _ number: UInt16, _ rd: [UInt8]) { self.intf = intf; self.number = number; self.reportDescriptor = rd }
    }
    private let cmd: Port
    private let data: Port
    private var totalSize = 0
    private var eraseMsPerBlock = 2000
    private var isOpen = true

    // MARK: - Open / close

    /// Opens the first attached programmer and starts a session ('Q' 1).
    public init(index: Int = 0) throws {
        let match = IOServiceMatching("IOUSBHostInterface") as NSMutableDictionary
        match["IOPropertyMatch"] = ["idVendor": Self.vendorID, "idProduct": Self.productID]
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &it) == kIOReturnSuccess else {
            throw FlashProgrammerError.deviceNotFound
        }
        defer { IOObjectRelease(it) }

        // Group interfaces by physical device (locationID); keep devices with exactly two.
        var byDevice: [Int: [Port]] = [:]
        while case let svc = IOIteratorNext(it), svc != 0 {
            defer { IOObjectRelease(svc) }
            let loc = (IORegistryEntryCreateCFProperty(svc, "locationID" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber)?.intValue ?? 0
            do {
                let intf = try IOUSBHostInterface(__ioService: svc, options: [], queue: nil, interestHandler: nil)
                let n = UInt16(intf.interfaceDescriptor.pointee.bInterfaceNumber)
                let rd = (try? Self.controlIn(intf, requestType: 0x81, request: 0x06, value: 0x2200, index: n, length: 256)) ?? []
                byDevice[loc, default: []].append(Port(intf, n, rd))
            } catch {
                throw FlashProgrammerError.io("Cannot open interface: \(error.localizedDescription)")
            }
        }
        let groups = byDevice.filter { $0.value.count == 2 }.sorted { $0.key < $1.key }
        guard index < groups.count else {
            byDevice.values.joined().forEach { $0.intf.destroy() }
            throw FlashProgrammerError.deviceNotFound
        }
        for (i, g) in groups.enumerated() where i != index { g.value.forEach { $0.intf.destroy() } }
        // The data interface declares a 2048-byte feature report (Report Count 0x0800 -> 96 00 08).
        let pair = groups[index].value
        let isData: (Port) -> Bool = { p in
            let rd = p.reportDescriptor
            return rd.count >= 3 && (0..<rd.count - 2).contains { rd[$0] == 0x96 && rd[$0 + 1] == 0x00 && rd[$0 + 2] == 0x08 }
        }
        if let d = pair.first(where: isData), let c = pair.first(where: { !isData($0) }) {
            cmd = c; data = d
        } else {
            let sorted = pair.sorted { $0.number < $1.number }
            cmd = sorted[0]; data = sorted[1]
        }

        let reply = try command(.session, [1, 0, 0, 0])
        guard reply[1] == 0 else { throw FlashProgrammerError.io("Session start rejected (\(Self.hex(reply)))") }
        Thread.sleep(forTimeInterval: 0.1)
    }

    public func close() {
        guard isOpen else { return }
        isOpen = false
        try? releaseBus()
        _ = try? command(.session, [2, 0, 0, 0])
        cmd.intf.destroy()
        data.intf.destroy()
    }

    deinit { close() }

    /// Diagnostic description of the matched interfaces.
    public var interfaceInfo: String {
        "cmd:  interface \(cmd.number), report descriptor \(Self.hex(cmd.reportDescriptor))\n" +
        "data: interface \(data.number), report descriptor \(Self.hex(data.reportDescriptor))"
    }

    // MARK: - Low level

    @discardableResult
    func command(_ op: Op, _ p: [UInt8] = [0, 0, 0, 0]) throws -> [UInt8] {
        try setFeature(cmd, [op.rawValue] + p)
        let r = try getFeature(cmd, Self.commandSize)
        guard r[0] == op.rawValue else {
            throw FlashProgrammerError.io(String(format: "Unexpected reply to 0x%02X: %@", op.rawValue, Self.hex(r)))
        }
        return r
    }

    /// HID SET_REPORT (feature, report ID 0).
    private func setFeature(_ port: Port, _ bytes: [UInt8]) throws {
        if port === cmd { trace?("→ \(Self.hex(bytes))") }
        let req = IOUSBDeviceRequest(bmRequestType: 0x21, bRequest: 0x09, wValue: 0x0300, wIndex: port.number, wLength: UInt16(bytes.count))
        let buf = NSMutableData(bytes: bytes, length: bytes.count)
        var sent = 0
        do {
            try port.intf.__send(req, data: buf, bytesTransferred: &sent, completionTimeout: 5)
        } catch {
            throw FlashProgrammerError.io("SET_REPORT to interface \(port.number): \(error.localizedDescription)")
        }
    }

    /// HID GET_REPORT (feature, report ID 0).
    private func getFeature(_ port: Port, _ size: Int) throws -> [UInt8] {
        let r: [UInt8]
        do {
            r = try Self.controlIn(port.intf, requestType: 0xA1, request: 0x01, value: 0x0300, index: port.number, length: size)
        } catch {
            throw FlashProgrammerError.io("GET_REPORT from interface \(port.number): \(error.localizedDescription)")
        }
        if port === cmd { trace?("← \(Self.hex(r))") }
        guard r.count >= size else { throw FlashProgrammerError.io("Reply too short (\(r.count) instead of \(size) bytes)") }
        return r
    }

    static func controlIn(_ intf: IOUSBHostInterface, requestType: UInt8, request: UInt8, value: UInt16, index: UInt16, length: Int) throws -> [UInt8] {
        let req = IOUSBDeviceRequest(bmRequestType: requestType, bRequest: request, wValue: value, wIndex: index, wLength: UInt16(length))
        let buf = NSMutableData(length: length)!
        var got = 0
        try intf.__send(req, data: buf, bytesTransferred: &got, completionTimeout: 5)
        return [UInt8]((buf as Data).prefix(got))
    }

    // MARK: - Flash operations

    public func getBP0() throws -> [UInt8] { Array(try command(.getBP0)[1...4]) }
    public func setBP0(_ v: [UInt8]) throws { try command(.setBP0, Array(v.prefix(4))) }

    public struct FlashInfo: CustomStringConvertible {
        public let flashClass: UInt8, id1: UInt8, id2: UInt8, extra: UInt8
        public var totalSize: Int?
        public var description: String {
            String(format: "class=%d id1=0x%02X id2=0x%02X r5=0x%02X size=%@", flashClass, id1, id2, extra, totalSize.map { "\($0 / 1024) KiB" } ?? "unknown")
        }
    }

    /// 'R' with class 0 = auto-detect.
    public func flashInfo() throws -> FlashInfo {
        let r = try command(.flashInfo)
        var info = FlashInfo(flashClass: r[1], id1: r[2], id2: r[3], extra: r[4], totalSize: nil)
        // Only class and id1 are meaningful for SPI; the remaining reply bytes are stale
        // leftovers of the previous report (observed: "52 02 13 C0 00" after "5F 97 BF C0 00").
        if r[1] == 2, let e = Self.spiTable[r[2]] {
            info.totalSize = e.size
            totalSize = e.size
            eraseMsPerBlock = e.eraseMs
        }
        return info
    }

    /// Hands the SPI bus to the programmer, like the original before every access.
    func acquireBus() throws {
        var bp = try getBP0()
        bp[0] &= 0xBF; bp[1] &= 0xBF; bp[2] |= 0x40; bp[3] = 0
        try setBP0(bp)
        Thread.sleep(forTimeInterval: 0.05)
    }

    /// Returns the bus to the target chip.
    func releaseBus() throws {
        var bp = try getBP0()
        bp[0] |= 0x40; bp[1] |= 0x40; bp[2] |= 0x40; bp[3] = 0
        try setBP0(bp)
    }

    // MARK: - FlashProgrammer

    /// Detects the SPI flash size in 64 KiB blocks.
    public func readFlashBlocks() throws -> Int? {
        try acquireBus()
        defer { try? releaseBus() }
        let info = try flashInfo()
        guard info.flashClass == 2 else { return nil }
        var blocks = (info.totalSize ?? 0) / Self.spiBlockSize
        if info.id1 == 0x9D {
            // Bit-banged JEDEC-style ID read for this part (as in the original tool).
            let id = try bitBangReadID()
            if (id >> 16) & 0xFF == 0x9D, id & 0xFF == 0x7F {
                switch (id >> 8) & 0xFF {
                case 0x7D: blocks = 4
                case 0x7E: blocks = 8
                default: blocks = 0
                }
            }
        }
        return blocks > 0 ? blocks : nil
    }

    /// Sends 0xAB over a bit-banged SPI on BP0 and clocks in 48 bits.
    private func bitBangReadID() throws -> UInt64 {
        var bp = try getBP0()
        bp[1] = (bp[1] & 0xAA) | 0x02
        bp[0] = (bp[0] | 0x10) & 0xBA
        bp[2] |= 0x17
        try setBP0(bp)
        bp[0] &= 0xEF            // CS low
        try setBP0(bp)
        var out: UInt8 = 0xAB
        for _ in 0..<8 {
            if out & 0x80 != 0 { bp[0] |= 0x04 } else { bp[0] &= 0xFB }
            try setBP0(bp)
            bp[0] |= 0x01; try setBP0(bp)
            bp[0] &= 0xFE; try setBP0(bp)
            out <<= 1
        }
        var value: UInt64 = 0
        for _ in 0..<48 {
            bp[0] |= 0x01
            try setBP0(bp)
            bp = try getBP0()
            value = value << 1 | UInt64((bp[0] & 0x02) != 0 ? 1 : 0)
            bp[0] &= 0xFE
            try setBP0(bp)
        }
        bp[0] |= 0x10            // CS high
        try setBP0(bp)
        return value
    }

    public func setFlashInfo(totalBytes: Int) throws {
        try acquireBus()
        let info = try flashInfo()
        guard info.flashClass == 2 else {
            throw FlashProgrammerError.io("No SPI flash detected (\(info))")
        }
        if totalBytes > 0 { totalSize = totalBytes }
    }

    public func eraseBlocks(start: Int, count: Int) throws {
        guard count > 0 else { return }
        guard (start + count - 1) * Self.spiBlockSize < totalSize else {
            throw FlashProgrammerError.io("Erase range outside flash memory")
        }
        var blk = start
        var left = count
        while left > 0 {
            let n = min(32, left)
            try setAddress(UInt32(blk * Self.spiBlockSize))
            try setFeature(cmd, [Op.erase.rawValue, UInt8(n), UInt8(Self.spiBlockSize >> 9), 0, 0])
            try poll(.erase, timeoutMs: eraseMsPerBlock * n)
            blk += n
            left -= n
        }
    }

    /// Writes `bytes` starting at a page-aligned address. The flash must be erased first.
    /// A partial last page is padded with 0xFF (the erased state) instead of read-modify-write.
    public func program(_ bytes: Data, at address: Int) throws {
        guard !bytes.isEmpty else { return }
        guard address % Self.pageSize == 0 else { throw FlashProgrammerError.io("Address not 2 KiB aligned") }
        guard address + bytes.count - 1 < totalSize else { throw FlashProgrammerError.io("Write range outside flash memory") }
        var buf = [UInt8](bytes)
        let rem = buf.count % Self.pageSize
        if rem != 0 { buf += [UInt8](repeating: 0xFF, count: Self.pageSize - rem) }

        try setAddress(UInt32(address))
        for p in stride(from: 0, to: buf.count, by: Self.pageSize) {
            let page = Array(buf[p..<p + Self.pageSize])
            try setFeature(data, page)
            let r = try getFeature(cmd, Self.commandSize)
            let sum = page.reduce(UInt16(0)) { $0 &+ UInt16($1) }
            guard UInt16(r[1]) | UInt16(r[2]) << 8 == sum else {
                _ = try? getFeature(cmd, Self.commandSize)
                throw FlashProgrammerError.io(String(format: "Checksum error at address 0x%X", address + p))
            }
        }
    }

    /// Reads `count` bytes from a page-aligned address (for verification).
    public func read(at address: Int, count: Int) throws -> Data {
        guard address % Self.pageSize == 0 else { throw FlashProgrammerError.io("Address not 2 KiB aligned") }
        let pages = (count + Self.pageSize - 1) / Self.pageSize
        try setAddress(UInt32(address))
        var out = Data()
        for _ in 0..<pages {
            let page = try getFeature(data, Self.pageSize)
            let r = try getFeature(cmd, Self.commandSize)
            let sum = page.reduce(UInt16(0)) { $0 &+ UInt16($1) }
            guard UInt16(r[1]) | UInt16(r[2]) << 8 == sum else { throw FlashProgrammerError.io("Checksum error while reading") }
            out.append(contentsOf: page)
        }
        return out.prefix(count)
    }

    private func setAddress(_ a: UInt32) throws {
        let le = withUnsafeBytes(of: a.littleEndian, Array.init)
        let r = try command(.setAddress, le)
        guard Array(r[1...4]) == le else { throw FlashProgrammerError.io("Address not acknowledged: \(Self.hex(r))") }
    }

    private func poll(_ op: Op, timeoutMs: Int) throws {
        var elapsed = 0
        while true {
            let r = try getFeature(cmd, Self.commandSize)
            guard r[0] == op.rawValue else { throw FlashProgrammerError.io("Unexpected reply: \(Self.hex(r))") }
            if r[1] == 0 { return }
            Thread.sleep(forTimeInterval: 0.1)
            elapsed += 100
            if elapsed >= timeoutMs { throw FlashProgrammerError.io("Timeout while \(op == .erase ? "erasing" : "initialising")") }
        }
    }

    // MARK: - Helpers

    static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined(separator: " ") }

    static func describe(_ r: IOReturn) -> String {
        String(cString: mach_error_string(r)) + String(format: " (0x%08X)", r)
    }
}
