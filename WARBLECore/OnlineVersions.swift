import Foundation

/// Single source of truth for online build compatibility.
///
/// **Format version** — bump when a `Codable` wire type or compact (`AC28`) body
/// changes so two boards can no longer decode each other's packets. Carried in
/// every `WireEnvelope.version` byte and enforced at the door on mismatch.
///
/// **Simulation version** — bump when physics, online tracks, or guest-prediction
/// determinism change (`WireFingerprintTests`). Does not ride the envelope; bumps
/// no longer split TestFlight tables when only tuning or feel moved.
public enum OnlineVersions {
    public static let formatVersion: UInt16 = 114
    public static let simulationVersion: UInt16 = 161
}

/// Matchmaking and decode policy for two boards joining the same table.
public enum OnlineCompatibility {
    /// Host-authoritative racing: guests never step the real engine. They must
    /// decode the host (`formatVersion` match). Unequal `simulationVersion`
    /// means more prediction correction, not a hard incompatibility.
    public static func canRaceTogether(peerFormat: UInt16, localFormat: UInt16) -> Bool {
        peerFormat == localFormat
    }

    public static func peerBehindOnFormat(peerFormat: UInt16, localFormat: UInt16) -> Bool {
        peerFormat < localFormat
    }

    public static func peerAheadOnFormat(peerFormat: UInt16, localFormat: UInt16) -> Bool {
        peerFormat > localFormat
    }
}
