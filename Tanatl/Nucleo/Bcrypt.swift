import CryptoKit
import Foundation

/// The key derivation that OpenSSH uses to protect private keys with a passphrase (bcrypt_pbkdf).
enum BcryptPbkdf {
    private final class Blowfish {
        private var words: [UInt32] = blowfishPi // P has 18 words. The four S boxes follow with 256 each.

        private static func encrypt(_ w: UnsafeMutablePointer<UInt32>, _ left: inout UInt32, _ right: inout UInt32) {
            @inline(__always) func mix(_ x: UInt32) -> UInt32 {
                let a = w[18 + Int(x >> 24)] &+ w[274 + Int((x >> 16) & 255)]
                return (a ^ w[530 + Int((x >> 8) & 255)]) &+ w[786 + Int(x & 255)]
            }
            var l = left, r = right
            var i = 0
            while i < 16 {
                l ^= w[i]
                r ^= mix(l)
                r ^= w[i + 1]
                l ^= mix(r)
                i += 2
            }
            left = r ^ w[17]
            right = l ^ w[16]
        }

        func expand(_ data: [UInt32]?, _ key: [UInt32]) {
            words.withUnsafeMutableBufferPointer { buffer in
                let w = buffer.baseAddress!
                for i in 0..<18 { w[i] ^= key[i & 15] }
                var l: UInt32 = 0, r: UInt32 = 0
                var j = 0, i = 0
                while i < 1042 {
                    if let data {
                        l ^= data[j]
                        r ^= data[j + 1]
                        j = (j + 2) & 15
                    }
                    Blowfish.encrypt(w, &l, &r)
                    w[i] = l
                    w[i + 1] = r
                    i += 2
                }
            }
        }

        func encrypt(_ block: inout [UInt32]) {
            words.withUnsafeMutableBufferPointer { buffer in
                for i in stride(from: 0, to: block.count, by: 2) {
                    var l = block[i], r = block[i + 1]
                    Blowfish.encrypt(buffer.baseAddress!, &l, &r)
                    block[i] = l
                    block[i + 1] = r
                }
            }
        }
    }

    private static func bigEndian(_ bytes: [UInt8]) -> [UInt32] {
        stride(from: 0, to: bytes.count, by: 4).map { i in bytes[i..<i + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
    }

    private static func hash(_ password: [UInt32], _ salt: [UInt8]) -> [UInt8] {
        let salt = bigEndian(Array(SHA512.hash(data: salt)))
        let cipher = Blowfish()
        cipher.expand(salt, password)
        for _ in 0..<64 {
            cipher.expand(nil, salt)
            cipher.expand(nil, password)
        }
        var block = bigEndian(Array("OxychromaticBlowfishSwatDynamite".utf8))
        for _ in 0..<64 { cipher.encrypt(&block) }
        return block.flatMap { word in (0..<4).map { UInt8(truncatingIfNeeded: word >> (8 * UInt32($0))) } }
    }

    static func derive(password: [UInt8], salt: [UInt8], count: Int, rounds: Int) -> [UInt8] {
        let secret = bigEndian(Array(SHA512.hash(data: password)))
        let stride = (count + 31) / 32
        let amount = (count + stride - 1) / stride
        var key = [UInt8](repeating: 0, count: count)
        var left = count
        var block = 1
        while left > 0 {
            let number = [UInt8(truncatingIfNeeded: block >> 24), UInt8(truncatingIfNeeded: block >> 16),
                          UInt8(truncatingIfNeeded: block >> 8), UInt8(truncatingIfNeeded: block)]
            var last = hash(secret, salt + number)
            var out = last
            for _ in 1..<max(rounds, 1) {
                last = hash(secret, last)
                for i in 0..<32 { out[i] ^= last[i] }
            }
            var written = 0
            for i in 0..<min(amount, left) {
                let place = i * stride + block - 1
                if place >= count { break }
                key[place] = out[i]
                written += 1
            }
            left -= written
            block += 1
        }
        return key
    }
}
