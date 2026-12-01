import Foundation

/// Encoder for the Winbond "WMdM" (WN-MDPCM) `.rbf` format, producing output byte-identical to the
/// original Windows Sound Loader. See docs/rbf-format.md.
///
/// Floating point: the original runs x87 code with 53-bit precision, i.e. every operation is an IEEE
/// double operation, and values stored to `float` variables are rounded to single precision.
/// This port does the same: all arithmetic in Double, `f32()` exactly where the original stores a
/// float, and the original summation order (no vectorised dot products).
public struct MDPCMEncoder: SoundEncoder {
    public init() {}

    public func encode(channels: [[Int16]], sourceRate: UInt32, targetRate: UInt32) throws -> Data {
        guard let first = channels.first, !first.isEmpty else { throw EncoderError.empty }
        let resampled = channels.map { Resampler.resample($0, from: Int(sourceRate), to: Int(targetRate)) }
        let s12 = Self.to12BitMono(resampled)
        guard s12.count >= Self.short else { throw EncoderError.tooShort }
        return Self.buildRBF(s12: s12, rate: targetRate)
    }

    public enum EncoderError: LocalizedError {
        case empty, tooShort
        public var errorDescription: String? {
            switch self {
            case .empty: return String(localized: "The audio file contains no samples.")
            case .tooShort: return String(localized: "The audio file is too short.")
            }
        }
    }

    // MARK: - Container

    static let long = 65, short = 17

    static func buildRBF(s12: [Int], rate: UInt32) -> Data {
        var out = Data("WMdM".utf8)
        out.append(UInt8(rate & 0xFF))
        out.append(UInt8((rate >> 8) & 0xFF))
        out.append(contentsOf: encodeFrames(s12))
        out.append(0xFF) // end of stream
        out.append(0x00) // trailer
        return out
    }

    // MARK: - PCM preparation (16→12 bit, mono mixdown)

    static func to12BitMono(_ chans: [[Int16]]) -> [Int] {
        let conv: [[Int]] = chans.map { ch in
            ch.map { v in
                let m = abs(Int(v)) >> 4
                return min(2047, max(-2048, v < 0 ? -m : m))
            }
        }
        let nch = conv.count
        if nch == 1 { return conv[0].map { $0 + 0x800 } }
        let n = conv.map(\.count).min() ?? 0
        var out = [Int](repeating: 0, count: n)
        for i in 0..<n {
            var s = 0
            for c in conv { s += c[i] }
            out[i] = min(2047, max(-2048, s / nch)) + 0x800 // Swift `/` truncates toward zero like idiv
        }
        return out
    }

    // MARK: - Frame split

    static func splitFrames(_ n: Int) -> (long: Int, short: Int) {
        if n <= short { return (0, 1) }
        var a = n / long
        var r = n % long
        let b = r / short, rem = r % short
        var best = (a: a, b: b, rem: rem)
        var curB = b
        while a > 0 {
            if best.rem == 0 || a <= curB { break }
            r += long
            a -= 1
            curB = r / short
            let m = r % short
            if m < best.rem { best = (a, curB, m) }
        }
        if best.rem != 0 { best.b += 1 }
        return (best.a, best.b)
    }

    // MARK: - Bitstream writer

    static func encodeFrames(_ s12: [Int]) -> [UInt8] {
        let total = s12.count
        let (n65, n17) = splitFrames(total)
        let enc = WNEncoder()
        var frames: [WNEncoder.Frame] = []
        frames.reserveCapacity(n65 + n17)

        var pos = 0
        func feed(_ n: Int) {
            var smp = [Int](repeating: 0, count: n)
            for i in 0..<n {
                let k = pos + i
                smp[i] = k < total ? Int(Int16(truncatingIfNeeded: (s12[k] - 0x800) << 4)) : 0
            }
            if let f = enc.process(smp) { frames.append(f) }
            pos += n
        }
        for _ in 0..<n65 { feed(long) }
        for _ in 0..<n17 { feed(short) }
        while let f = enc.process([]) { frames.append(f) }

        var out: [UInt8] = []
        out.reserveCapacity(frames.count * 42)
        for f in frames {
            let (t, groups) = f.length == long ? (0, 8) : (2, 2)
            let s0 = f.firstSample / 16 + 0x800
            out.append(UInt8(truncatingIfNeeded: ((s0 >> 3) & 1) << 7 | (f.stepIndex & 15) << 3 | t))
            out.append(UInt8(truncatingIfNeeded: s0 >> 4))
            for g in 0..<groups {
                let grp = f.codes[(8 * g)..<(8 * g + 8)]
                var sign: UInt8 = 0
                for (k, v) in grp.enumerated() where v < 0 { sign |= 1 << k }
                out.append(sign)
                let a = grp.startIndex
                for m in 0..<4 {
                    let lo = abs(grp[a + 2 * m]) & 15, hi = abs(grp[a + 2 * m + 1]) & 15
                    out.append(UInt8(hi << 4 | lo))
                }
            }
        }
        return out
    }
}

@inline(__always) private func f32(_ x: Double) -> Double { Double(Float(x)) }

// MARK: - WN-MDPCM core

final class WNEncoder {
    struct Frame {
        let stepIndex: Int
        let length: Int
        let firstSample: Int   // reconstructed 16-bit value of sample 0
        let codes: [Int]       // signed codes of samples 1..L-1
    }

    static let order = 10
    static let thresholds = (0..<16).map { (123 + 124 * $0) << 4 }
    static let steps = (0..<16).map { (8 * ($0 + 1)) << 4 }
    static let window: [Double] = {
        let c = Double(bitPattern: 0x3FA4_3B8D_A2B3_F1DB) // 0.03951685534591195
        return (0..<160).map { f32(0.54 - cos(Double($0) * c) * 0.46) }
    }()

    private var buf = [Int](repeating: 0, count: 240)
    private var cnt = 48
    private var queue: [Int] = []
    private var rec = [Int](repeating: 0, count: 81)
    private var lpc = [Double](repeating: 0, count: 11)
    private var lpcPrev = [Double](repeating: 0, count: 11)
    // weighting filter
    private var a1 = [Double](repeating: 0, count: 10)
    private var a2 = [Double](repeating: 0, count: 10)
    private var st = [Double](repeating: 0, count: 10)
    private var sv = [Double](repeating: 0, count: 10)

    @inline(__always) private func runFilter(_ x: Double) -> Double {
        var y = x
        for j in 0..<10 { y = y - a2[j] * st[9 - j] }
        var out = f32(y)
        for j in 0..<10 { out = f32(st[9 - j] * a1[j] + out) }
        for i in 0..<9 { st[i] = st[i + 1] }
        st[9] = f32(y)
        return out
    }

    private static func maxAbs(_ v: [Int], _ L: Int) -> Int {
        var m = 0
        for j in 0..<L {
            let d = abs(min(32767, max(-32767, v[j + 1] - v[j])))
            if d > m { m = d }
        }
        return m
    }

    private static func select(_ maxabs: Int) -> (Int, Int) {
        let idx = thresholds.firstIndex { maxabs <= $0 } ?? 15
        return (idx, steps[idx])
    }

    private static func roundFirst(_ v: Int) -> Int { (v + 64) & ~127 }

    private static func autocorr(_ x: [Double]) -> [Double] {
        let n = x.count, p = order
        var r = [Double](repeating: 0, count: p + 1)
        for k in 0...p {
            var acc = 0.0
            for i in 0..<(n - k) { acc = f32(x[i + k] * x[i] + acc) }
            r[k] = acc
        }
        if r[0] <= 0.1 {
            r[0] = 1 // original bug: r[1..p] are kept
        } else {
            let r0 = r[0]
            for k in 1...p { r[k] = f32(r[k] / r0) }
            r[0] = 1
        }
        return r
    }

    private static func levinson(_ r: [Double]) -> [Double]? {
        let p = order
        var K = [Double](repeating: 0, count: p + 1)
        var E = [Double](repeating: 0, count: p + 1)
        var M = [[Double]](repeating: [Double](repeating: 0, count: p + 1), count: p + 1)
        E[0] = r[0]
        for i in 1...p {
            var acc = 0.0
            if i > 1 { for k in 1..<i { acc = acc + r[i - k] * M[k][i - 1] } }
            let s = r[i] - acc
            let e = E[i - 1]
            if abs(e) * 0.999 <= abs(s) { return nil }
            K[i] = f32(s / e)
            M[i][i] = K[i]
            if i > 1 { for j in 1..<i { M[j][i] = f32(M[j][i - 1] - M[i - j][i - 1] * K[i]) } }
            E[i] = f32((1.0 - K[i] * K[i]) * e)
        }
        var lpc = [Double](repeating: 0, count: p + 1)
        for i in 1...p { lpc[i] = f32(M[i][p] * -1.0) }
        return lpc
    }

    /// Feeds one frame (empty = flush). Returns a finished frame once enough look-ahead is buffered.
    func process(_ samples: [Int]) -> Frame? {
        let n = samples.count
        if n > 0 {
            precondition(240 - cnt >= n, "frame not accepted")
            for i in 0..<n { buf[cnt + i] = samples[i] }
            queue.append(n)
            cnt += n
            for i in cnt..<240 { buf[i] = 0 }
        }
        guard cnt >= 160 || (cnt > 48 && n == 0) else { return nil }
        let L = queue[0]
        for j in 0..<L { rec[1 + j] = buf[48 + j] }

        // LPC analysis (Hamming window, order 10)
        var wx = [Double](repeating: 0, count: 160)
        for i in 0..<160 { wx[i] = f32(Double(buf[i]) * Self.window[i]) }
        if var l = Self.levinson(Self.autocorr(wx)) {
            l[0] = lpc[0]
            lpc = l
            lpcPrev = l
        } else {
            lpc = lpcPrev
        }
        for k in 1...Self.order {
            var v1 = lpc[k], v2 = lpc[k]
            for _ in 0..<k { v1 = f32(v1 * 0.9); v2 = f32(v2 * 0.5) }
            a1[k - 1] = v1
            a2[k - 1] = v2
        }

        // Pass 2: analysis-by-synthesis with LPC noise weighting
        let (idx2, step2) = Self.select(Self.maxAbs(rec, L))
        var codes = [Int](repeating: 0, count: L)
        let bestStart = f32(1e6)
        for j in 0..<L {
            let target = rec[j + 1], prev = rec[j]
            var bestC = -15
            var bestE = bestStart
            for c in -15...15 {
                st = sv
                var v = c * step2 + prev
                if j == 0 { v = Self.roundFirst(v) }
                var e = runFilter(f32(Double(target - v)))
                if e < 0 { e = -e }
                if e < bestE { bestC = c; bestE = e }
            }
            st = sv
            var c = bestC
            var v = c * step2 + prev
            if v >= 32767 {
                for _ in 0..<3 { c -= 1; v = c * step2 + prev; if v < 32767 { break } }
            }
            if v <= -32767 {
                for _ in 0..<3 { c += 1; v = c * step2 + prev; if v > -32767 { break } }
            }
            if j == 0 { v = Self.roundFirst(v) }
            rec[j + 1] = Int(Int16(truncatingIfNeeded: v))
            _ = runFilter(f32(Double(target - v)))
            sv = st
            codes[j] = c
        }
        rec[0] = rec[L]

        // Drop the frame from the analysis buffer
        let rest = cnt - L
        for i in 0..<rest { buf[i] = buf[L + i] }
        for i in rest..<240 { buf[i] = 0 }
        cnt = rest
        queue.removeFirst()

        return Frame(stepIndex: idx2, length: L, firstSample: rec[1], codes: Array(codes[1...]))
    }
}

// MARK: - Resampler

enum Resampler {
    static let piApprox = Double(bitPattern: 0x4009_21FB_4D12_D84A)    // 3.1415926
    static let kaiserBeta = Double(bitPattern: 0x4016_9CF0_307F_23CD)  // 5.65326
    static let kaiserC = Double(bitPattern: 0xC036_C1D2_06C8_711D)     // -22.757111
    static let i0Eps = Double(bitPattern: 0x3E21_2E0B_E826_D695)       // 2e-9

    static let sinc: [[Double]] = (0..<50).map { ph in
        let frac = Double(ph) * 0.02
        return stride(from: 50, through: -50, by: -1).map { k in
            let x = (Double(k) + frac) * piApprox
            return x == 0 ? 1 : sin(x) / x
        }
    }

    static func besselI0(_ x: Double) -> Double {
        let y = x * x
        var s = 1.0, k = 0.0, term = 1.0
        while true {
            k = k + 2.0
            term = term * (y / (k * k))
            s = s + term
            if !(term / s > i0Eps) { return s }
        }
    }

    static func kaiserLowpass(_ a: Double, _ b: Double) -> [Double] {
        let wc = (a + b) * 0.5
        let n = Int(kaiserC / (b - a))
        let M = 1 - 2 * (n / 2)
        let alpha = Double(M) * 0.5
        let alpha2 = alpha * alpha
        let denom = besselI0(kaiserBeta) * piApprox
        return (0...M).map { i in
            let x = Double(i) - alpha
            let ideal = x == 0 ? 1.0 : sin(x * wc) / x
            let arg = (1.0 - (x * x) / alpha2).squareRoot() * kaiserBeta
            return besselI0(arg) * ideal / denom
        }
    }

    @inline(__always) static func clipTrunc(_ y: Double) -> Int {
        if y > 32767 { return 32767 }
        if y < -32767 { return -32767 }
        return Int(y)
    }

    static func resample(_ src: [Int16], from srcRate: Int, to dstRate: Int) -> [Int16] {
        let nIn = src.count
        let ratio = Double(dstRate) / Double(srcRate)
        let nOut = Int(Double(nIn) * (Double(dstRate) / Double(srcRate)) + 0.5)
        var data = src.map(Int.init)
        var off = 0

        if ratio < 1 {
            let c = ratio < 0.97 ? ratio : 0.97
            let h = kaiserLowpass(c * piApprox, (c + 0.1) * piApprox)
            let M = h.count - 1
            var hist = [Double](repeating: 0, count: 202)
            var pos = M
            var filt = [Int](repeating: 0, count: nIn)
            for i in 0..<nIn {
                pos = pos == 0 ? 201 : pos - 1
                hist[pos] = Double(src[i])
                var acc = 0.0
                var j = pos
                for t in 0...M {
                    if j == 202 { j = 0 }
                    acc = acc + hist[j] * h[t]
                    j += 1
                }
                filt[i] = clipTrunc(acc)
            }
            data = filt
            off = M
        }

        @inline(__always) func sample(_ i: Int) -> Double { i >= 0 && i < data.count ? Double(data[i]) : 0 }

        let step = Double(nIn - off) / Double(nOut)
        var ring = [Double](repeating: 0, count: 101)
        for k in 0..<51 { ring[50 + k] = sample(off + k) }
        var rd = off + 51, ci = 0, ce = 0, head = 100
        var P = 0.0
        var out = [Int16](repeating: 0, count: max(0, nOut))
        for i in 0..<max(0, nOut) {
            let t = Double(i) * step
            let cnt = Int(t - P)
            if cnt > 0 {
                for _ in 0..<cnt {
                    head = head == 100 ? 0 : head + 1
                    if ci == ce {
                        rd += ci
                        if rd == nIn { ce = 0; rd = 0 }
                        else if rd + 0x1000 > nIn { ce = nIn - rd }
                        else { ce = 0x1000 }
                        ci = 0
                    }
                    let w = head == 0 ? 100 : head - 1
                    ring[w] = sample(rd + ci)
                    ci += 1
                    P = P + 1.0
                }
            }
            let row = sinc[Int((t - P) * 50.0)]
            var acc = 0.0
            var j = head
            for k in 0..<101 {
                if j == 101 { j = 0 }
                acc = acc + ring[j] * row[k]
                j += 1
            }
            out[i] = Int16(clipTrunc(acc))
        }
        return out
    }
}
