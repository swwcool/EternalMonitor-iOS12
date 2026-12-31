import Foundation
import CommonCrypto

/// CommonCrypto helpers that replace the CryptoKit primitives available on
/// iOS 13+: SHA-256, HMAC-SHA256 and HKDF-SHA256.
///
/// CommonCrypto is available on iOS 5+ and therefore on iOS 12.5.5. X25519 and
/// ChaCha20-Poly1305 are intentionally not provided here: CommonCrypto has no
/// implementation of either, so the v3 sealed transport stays out of the iOS 12
/// target until a dedicated crypto implementation is chosen.
public enum EMCommonCrypto {
    public static let sha256Length = Int(CC_SHA256_DIGEST_LENGTH)

    /// SHA-256 digest of `data`.
    public static func sha256(_ data: Data) -> Data {
        var digest = [UInt8](repeating: 0, count: sha256Length)
        let bytes = [UInt8](data)
        _ = CC_SHA256(bytes, CC_LONG(bytes.count), &digest)
        return Data(digest)
    }

    /// HMAC-SHA256 of `data` keyed by `key`.
    public static func hmacSHA256(key: Data, data: Data) -> Data {
        var mac = [UInt8](repeating: 0, count: sha256Length)
        let keyBytes = [UInt8](key)
        let dataBytes = [UInt8](data)
        CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA256),
               keyBytes, keyBytes.count,
               dataBytes, dataBytes.count,
               &mac)
        return Data(mac)
    }

    /// Constant-time comparison, for MAC verification.
    public static func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            difference |= a ^ b
        }
        return difference == 0
    }

    /// Whether `mac` is a valid HMAC-SHA256 over `data` with `key`.
    public static func isValidHMACSHA256(_ mac: Data, key: Data, data: Data) -> Bool {
        constantTimeEquals(mac, hmacSHA256(key: key, data: data))
    }

    /// HKDF-SHA256 (RFC 5869) extract-and-expand.
    public static func hkdfSHA256(inputKey: Data, salt: Data, info: Data, outputByteCount: Int) -> Data {
        precondition(outputByteCount > 0 && outputByteCount <= 255 * sha256Length,
                     "HKDF-SHA256 output length out of range")
        let effectiveSalt = salt.isEmpty ? Data(repeating: 0, count: sha256Length) : salt
        let pseudorandomKey = hmacSHA256(key: effectiveSalt, data: inputKey)
        var output = Data()
        var previousBlock = Data()
        var counter: UInt8 = 1
        while output.count < outputByteCount {
            var blockInput = Data()
            blockInput.append(previousBlock)
            blockInput.append(info)
            blockInput.append(counter)
            let block = hmacSHA256(key: pseudorandomKey, data: blockInput)
            output.append(block)
            previousBlock = block
            counter = counter &+ 1
        }
        return output.prefix(outputByteCount)
    }
}
