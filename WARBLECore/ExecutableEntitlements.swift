import Foundation

/// Reads an entitlements entry out of a signed executable.
///
/// The code signature stores the entitlements plist as bytes in the binary.
/// A store profile that drops a capability removes that entry, and some
/// system calls trap when it is missing, so callers check here first.
public enum ExecutableEntitlements {
    /// True when `key` is followed within 400 bytes by `value`, the layout of
    /// one plist entry in the signature.
    public static func contains(key: String, value: String, in bytes: Data) -> Bool {
        let keyBytes = Data(key.utf8)
        let valueBytes = Data(value.utf8)
        guard let keyRange = bytes.range(of: keyBytes) else { return false }
        let end = bytes.index(keyRange.upperBound, offsetBy: 400, limitedBy: bytes.endIndex) ?? bytes.endIndex
        return bytes[keyRange.upperBound..<end].range(of: valueBytes) != nil
    }
}
