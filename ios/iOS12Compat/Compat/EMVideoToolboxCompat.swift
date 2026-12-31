import Foundation
import CoreMedia
import VideoToolbox

/// VideoToolbox compatibility helpers for iOS 12.
///
/// `kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder` and
/// `kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder` are
/// annotated iOS 17.0+ in the current SDK, so iOS 12 code cannot reference the
/// Swift constants. On iOS 12 we pass `nil` as the decoder specification:
/// VideoToolbox then picks its default decoder (hardware when the device has
/// one, which the A7 does for H.264, with software fallback otherwise).
public enum EMVideoToolboxCompat {
    /// Decoder specification dictionary for `VTDecompressionSessionCreate`.
    /// Returns `nil` before iOS 17 so VideoToolbox uses its default selection.
    public static func decoderSpecification(enableHardware: Bool) -> CFDictionary? {
        if #available(iOS 17.0, *) {
            return [
                kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: enableHardware
            ] as CFDictionary
        }
        return nil
    }

    /// Whether the live session reports a hardware decoder.
    /// Returns `nil` before iOS 17, where the query key is unavailable.
    public static func isUsingHardwareAcceleratedVideoDecoder(_ session: VTDecompressionSession) -> Bool? {
        if #available(iOS 17.0, *) {
            var value: Unmanaged<CFTypeRef>?
            let status = VTSessionCopyProperty(
                session,
                key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                allocator: kCFAllocatorDefault,
                valueOut: &value
            )
            guard status == noErr, let value else { return nil }
            return (value.takeRetainedValue() as? NSNumber)?.boolValue
        }
        return nil
    }

    /// Creates a decompression session using the compatibility specification.
    public static func createDecompressionSession(
        formatDescription: CMVideoFormatDescription,
        imageBufferAttributes: CFDictionary?,
        enableHardware: Bool = true
    ) -> (status: OSStatus, session: VTDecompressionSession?) {
        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDescription,
            decoderSpecification: decoderSpecification(enableHardware: enableHardware),
            imageBufferAttributes: imageBufferAttributes,
            outputCallback: nil,
            decompressionSessionOut: &session
        )
        return (status, session)
    }
}
