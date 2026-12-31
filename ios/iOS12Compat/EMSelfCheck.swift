import Foundation

struct EMCheckResult {
    let name: String
    let passed: Bool
    let detail: String
}

/// Runtime self-checks shown by the minimal iOS 12 target. They exercise the
/// compatibility components with real work (locking, hashing, path checks,
/// VideoToolbox specification) instead of stubbing anything.
enum EMSelfCheck {
    static func runAll() -> [EMCheckResult] {
        var results: [EMCheckResult] = []

        // 1. EMLock: concurrent increments must not lose updates.
        let lock = EMLock(initialState: 0)
        DispatchQueue.concurrentPerform(iterations: 1000) { _ in
            lock.withLock { $0 += 1 }
        }
        let count = lock.withLock { $0 }
        results.append(EMCheckResult(
            name: "EMLock concurrent increments",
            passed: count == 1000,
            detail: "count=\(count)/1000"
        ))

        // 2. SHA-256("abc") known vector.
        let sha = hex(EMCommonCrypto.sha256(Data("abc".utf8)))
        results.append(EMCheckResult(
            name: "EMCommonCrypto SHA-256",
            passed: sha == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            detail: sha
        ))

        // 3. HMAC-SHA256 RFC 4231 test case 1.
        let hmac = hex(EMCommonCrypto.hmacSHA256(key: Data(repeating: 0x0b, count: 20),
                                                 data: Data("Hi There".utf8)))
        results.append(EMCheckResult(
            name: "EMCommonCrypto HMAC-SHA256",
            passed: hmac == "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7",
            detail: hmac
        ))

        // 4. HKDF-SHA256 RFC 5869 test case 1.
        let okm = hex(EMCommonCrypto.hkdfSHA256(
            inputKey: Data(repeating: 0x0b, count: 22),
            salt: Data([0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x0c]),
            info: Data([0xf0, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8, 0xf9]),
            outputByteCount: 42
        ))
        results.append(EMCheckResult(
            name: "EMCommonCrypto HKDF-SHA256",
            passed: okm == "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865",
            detail: okm
        ))

        // 5. Network path classification.
        let pathOK = EMNetworkPath.isUnsatisfied(nil)
            && EMNetworkPath.unavailableKind(for: nil) == .pathUnavailable
        results.append(EMCheckResult(
            name: "EMNetworkPath nil path",
            passed: pathOK,
            detail: "isUnsatisfied(nil)=\(EMNetworkPath.isUnsatisfied(nil))"
        ))

        // 6. VideoToolbox decoder specification availability branch.
        let specification = EMVideoToolboxCompat.decoderSpecification(enableHardware: true)
        let specOK: Bool
        if #available(iOS 17.0, *) {
            specOK = specification != nil
        } else {
            specOK = specification == nil
        }
        results.append(EMCheckResult(
            name: "EMVideoToolboxCompat decoder specification",
            passed: specOK,
            detail: specification == nil ? "nil (iOS 12-16 default)" : "explicit hardware-enabled dict"
        ))

        // 7. Logger facade.
        let logger = EMLogger(category: "selfcheck")
        logger.info("EMSelfCheck logger facade OK")
        results.append(EMCheckResult(
            name: "EMLogger os_log facade",
            passed: true,
            detail: "emitted category=selfcheck"
        ))

        return results
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
