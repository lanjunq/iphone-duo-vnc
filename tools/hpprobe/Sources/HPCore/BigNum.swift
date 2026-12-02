import Foundation

/// Unsigned big integer arithmetic for SRP: little-endian UInt64 limbs, schoolbook multiply and
/// Montgomery modular exponentiation for an odd modulus. Not constant time; adequate for a client
/// that uses a fresh secret per login.
public enum BigNum {
    public static func limbs(_ bigEndian: [UInt8]) -> [UInt64] {
        if bigEndian.isEmpty { return [0] }
        var out = [UInt64](repeating: 0, count: (bigEndian.count + 7) / 8)
        for (i, byte) in bigEndian.reversed().enumerated() { out[i / 8] |= UInt64(byte) << UInt64((i % 8) * 8) }
        return trimmed(out)
    }

    /// Big-endian bytes left-padded to `width`; nil if the value does not fit.
    public static func bytes(_ x: [UInt64], width: Int) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: x.count * 8)
        for (i, limb) in x.enumerated() {
            for j in 0..<8 { out[out.count - 1 - (i * 8 + j)] = UInt8(truncatingIfNeeded: limb >> UInt64(j * 8)) }
        }
        if out.count > width {
            guard out.prefix(out.count - width).allSatisfy({ $0 == 0 }) else { return nil }
            return Array(out.suffix(width))
        }
        return [UInt8](repeating: 0, count: width - out.count) + out
    }

    /// Minimal big-endian bytes (at least one byte).
    public static func minimalBytes(_ x: [UInt64]) -> [UInt8] {
        let full = bytes(x, width: x.count * 8)!
        let first = full.firstIndex(where: { $0 != 0 }) ?? (full.count - 1)
        return Array(full[first...])
    }

    static func trimmed(_ x: [UInt64]) -> [UInt64] {
        var x = x
        while x.count > 1 && x.last == 0 { x.removeLast() }
        return x
    }

    public static func compare(_ a: [UInt64], _ b: [UInt64]) -> Int {
        let n = max(a.count, b.count)
        var i = n - 1
        while i >= 0 {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x < y ? -1 : 1 }
            i -= 1
        }
        return 0
    }

    public static func isZero(_ a: [UInt64]) -> Bool { a.allSatisfy { $0 == 0 } }

    public static func add(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        let n = max(a.count, b.count)
        var out = [UInt64](repeating: 0, count: n + 1)
        var carry: UInt64 = 0
        for i in 0..<n {
            let (s1, o1) = (i < a.count ? a[i] : 0).addingReportingOverflow(i < b.count ? b[i] : 0)
            let (s2, o2) = s1.addingReportingOverflow(carry)
            out[i] = s2
            carry = (o1 ? 1 : 0) + (o2 ? 1 : 0)
        }
        out[n] = carry
        return trimmed(out)
    }

    /// a - b; requires a >= b.
    public static func sub(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        precondition(compare(a, b) >= 0)
        var out = a
        var borrow: UInt64 = 0
        for i in 0..<out.count {
            let (d1, o1) = out[i].subtractingReportingOverflow(i < b.count ? b[i] : 0)
            let (d2, o2) = d1.subtractingReportingOverflow(borrow)
            out[i] = d2
            borrow = (o1 || o2) ? 1 : 0
        }
        return trimmed(out)
    }

    public static func mul(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        var out = [UInt64](repeating: 0, count: a.count + b.count)
        for i in 0..<a.count {
            var carry: UInt64 = 0
            for j in 0..<b.count {
                let (hi, lo) = a[i].multipliedFullWidth(by: b[j])
                let (s1, o1) = out[i + j].addingReportingOverflow(lo)
                let (s2, o2) = s1.addingReportingOverflow(carry)
                out[i + j] = s2
                carry = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
            }
            out[i + b.count] = carry
        }
        return trimmed(out)
    }
}

/// Arithmetic modulo an odd modulus n using Montgomery multiplication (CIOS).
public struct MontgomeryField {
    public let n: [UInt64]
    let k: Int
    private let nPrime: UInt64
    private let r2: [UInt64]

    public init?(modulus bigEndian: [UInt8]) {
        let limbs = BigNum.limbs(bigEndian)
        guard let low = limbs.first, low & 1 == 1, !(limbs.count == 1 && low < 3) else { return nil }
        n = limbs
        k = limbs.count
        var inv: UInt64 = 1
        for _ in 0..<6 { inv = inv &* (2 &- low &* inv) }
        nPrime = 0 &- inv
        // R^2 mod n by repeated doubling.
        var x = [UInt64](repeating: 0, count: k)
        x[0] = 1
        for _ in 0..<(128 * k) {
            var carry: UInt64 = 0
            for i in 0..<k { let next = x[i] >> 63; x[i] = (x[i] << 1) | carry; carry = next }
            if carry != 0 || BigNum.compare(x, limbs) >= 0 { x = Self.subNoTrim(x, limbs) }
        }
        r2 = x
    }

    private static func subNoTrim(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        var out = a
        var borrow: UInt64 = 0
        for i in 0..<out.count {
            let (d1, o1) = out[i].subtractingReportingOverflow(i < b.count ? b[i] : 0)
            let (d2, o2) = d1.subtractingReportingOverflow(borrow)
            out[i] = d2
            borrow = (o1 || o2) ? 1 : 0
        }
        return out
    }

    private func padded(_ a: [UInt64]) -> [UInt64] { a.count >= k ? Array(a.prefix(k)) : a + [UInt64](repeating: 0, count: k - a.count) }

    /// a * b * R^-1 mod n, for a, b < n.
    func montMul(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        var t = [UInt64](repeating: 0, count: k + 2)
        for i in 0..<k {
            var c: UInt64 = 0
            let ai = a[i]
            for j in 0..<k {
                let (hi, lo) = ai.multipliedFullWidth(by: b[j])
                let (s1, o1) = t[j].addingReportingOverflow(lo)
                let (s2, o2) = s1.addingReportingOverflow(c)
                t[j] = s2
                c = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
            }
            let (sk, ok) = t[k].addingReportingOverflow(c)
            t[k] = sk
            t[k + 1] = ok ? 1 : 0
            let m = t[0] &* nPrime
            let (hi0, lo0) = m.multipliedFullWidth(by: n[0])
            let (_, o0) = t[0].addingReportingOverflow(lo0)
            c = hi0 &+ (o0 ? 1 : 0)
            for j in 1..<k {
                let (hi, lo) = m.multipliedFullWidth(by: n[j])
                let (s1, o1) = t[j].addingReportingOverflow(lo)
                let (s2, o2) = s1.addingReportingOverflow(c)
                t[j - 1] = s2
                c = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
            }
            let (s, o) = t[k].addingReportingOverflow(c)
            t[k - 1] = s
            t[k] = t[k + 1] &+ (o ? 1 : 0)
            t[k + 1] = 0
        }
        var result = Array(t[0..<k])
        if t[k] != 0 || BigNum.compare(result, n) >= 0 { result = Self.subNoTrim(result, n) }
        return result
    }

    /// x mod n for any x (by Montgomery reduction of its 64k-bit chunks).
    public func reduce(_ x: [UInt64]) -> [UInt64] {
        // x = sum chunk_i * R^i; chunk_i mod n is chunk_i - n if needed (chunk < R, may be >= n).
        var acc = [UInt64](repeating: 0, count: k)
        var chunks: [[UInt64]] = []
        var i = 0
        while i < x.count { chunks.append(padded(Array(x[i..<min(i + k, x.count)]))); i += k }
        // Horner from the top chunk: acc = acc * R + chunk  (mod n).
        // acc * R mod n = montMul(acc, R^2 mod n).
        for chunk in chunks.reversed() {
            acc = montMul(acc, r2)
            var c = chunk
            while BigNum.compare(c, n) >= 0 { c = Self.subNoTrim(c, n) }
            acc = addMod(acc, c)
        }
        return acc
    }

    public func addMod(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        let s = BigNum.add(padded(a), padded(b))
        return padded(BigNum.compare(s, n) >= 0 ? BigNum.sub(s, n) : s)
    }

    public func subMod(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        let a = padded(a), b = padded(b)
        if BigNum.compare(a, b) >= 0 { return padded(BigNum.sub(a, b)) }
        return padded(BigNum.sub(BigNum.add(a, n), b))
    }

    /// a * b mod n for a, b < n.
    public func mulMod(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        montMul(montMul(padded(a), padded(b)), r2)
    }

    /// base^exponent mod n; base < n, exponent any size.
    public func pow(_ base: [UInt64], _ exponent: [UInt64]) -> [UInt64] {
        let bm = montMul(padded(base), r2)
        var one = [UInt64](repeating: 0, count: k)
        one[0] = 1
        var acc = montMul(one, r2)
        let e = BigNum.minimalBytes(exponent)
        for byte in e {
            var bit: UInt8 = 0x80
            while bit != 0 {
                acc = montMul(acc, acc)
                if byte & bit != 0 { acc = montMul(acc, bm) }
                bit >>= 1
            }
        }
        return montMul(acc, one)
    }
}
