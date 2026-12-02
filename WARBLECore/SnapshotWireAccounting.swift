import Foundation

/// Where the bytes of one outgoing snapshot went. Log-only: the encoders
/// fill this in as they pack, nothing on the wire depends on it.
///
/// The section sizes are **before** LZFSE (what each part costs to pack);
/// `wireBytes` is what actually left the phone. When `compressed` is false
/// the sections add up to `wireBytes` exactly, so the two always tell the
/// same story. A keyframe is a binary plist, so its `otherBytes` also hold
/// the plist's own framing and keys.
public struct SnapshotWireAccounting: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case keyframe
        case delta
    }

    public var kind: Kind
    /// Bytes on the wire, final (after compression), set once the packet is built.
    public var wireBytes = 0
    /// Packet framing: magic, version, sequence, type and the delta's flag byte.
    public var headerBytes = 0
    public var carBytes = 0
    /// The per-car acknowledged input ticks, with their count.
    public var tickBytes = 0
    public var boltBytes = 0
    public var ropeBytes = 0
    /// Everything else: clock, phase, laps, finish order, plist framing.
    public var otherBytes = 0
    /// Whether LZFSE shrank the body.
    public var compressed = false

    public init(kind: Kind) {
        self.kind = kind
    }

    /// The packet before compression: header plus every section.
    public var rawBytes: Int {
        headerBytes + carBytes + tickBytes + boltBytes + ropeBytes + otherBytes
    }
}

/// A window's worth of `SnapshotWireAccounting`, as sums and maxima so the
/// five-second log line can print averages per snapshot.
public struct SnapshotSendStats: Sendable, Equatable {
    public var keyframes = 0
    public var deltas = 0
    public var wireBytes = 0
    public var headerBytes = 0
    public var carBytes = 0
    public var tickBytes = 0
    public var boltBytes = 0
    public var ropeBytes = 0
    public var otherBytes = 0
    public var keyframeWireBytes = 0
    public var deltaWireBytes = 0
    public var largestWireBytes = 0
    public var largestKeyframeBytes = 0
    public var largestDeltaBytes = 0
    public var compressed = 0

    public init() {}

    public var count: Int { keyframes + deltas }

    public mutating func add(_ packet: SnapshotWireAccounting) {
        switch packet.kind {
        case .keyframe:
            keyframes += 1
            keyframeWireBytes += packet.wireBytes
            largestKeyframeBytes = max(largestKeyframeBytes, packet.wireBytes)
        case .delta:
            deltas += 1
            deltaWireBytes += packet.wireBytes
            largestDeltaBytes = max(largestDeltaBytes, packet.wireBytes)
        }
        wireBytes += packet.wireBytes
        headerBytes += packet.headerBytes
        carBytes += packet.carBytes
        tickBytes += packet.tickBytes
        boltBytes += packet.boltBytes
        ropeBytes += packet.ropeBytes
        otherBytes += packet.otherBytes
        largestWireBytes = max(largestWireBytes, packet.wireBytes)
        if packet.compressed { compressed += 1 }
    }

    public var rawBytes: Int {
        headerBytes + carBytes + tickBytes + boltBytes + ropeBytes + otherBytes
    }

    /// Average bytes per snapshot of a sum, rounded; zero with no snapshots.
    public func average(_ total: Int) -> Int {
        count > 0 ? Int((Double(total) / Double(count)).rounded()) : 0
    }
}

/// What a guest did with the snapshots that reached it this window.
public struct SnapshotReceiveStats: Sendable, Equatable {
    public var keyframes = 0
    public var deltas = 0
    /// Refused as older than (or equal to) one already applied.
    public var stale = 0
    /// Deltas that named a keyframe this guest does not hold.
    public var noBase = 0

    public init() {}

    public var isEmpty: Bool { keyframes + deltas + stale + noBase == 0 }
}
