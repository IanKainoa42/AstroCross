import Foundation

public enum WireDecodeIssue: Sendable, Equatable {
    case unsupportedVersion(UInt16)
    case malformed
}

public struct WireDecodeOutcome: Sendable {
    public var envelope: WireEnvelope?
    public var issue: WireDecodeIssue?
    public var decodeMilliseconds: Double

    public init(envelope: WireEnvelope, decodeMilliseconds: Double) {
        self.envelope = envelope
        self.issue = nil
        self.decodeMilliseconds = decodeMilliseconds
    }

    public init(issue: WireDecodeIssue, decodeMilliseconds: Double) {
        self.envelope = nil
        self.issue = issue
        self.decodeMilliseconds = decodeMilliseconds
    }
}

public enum WireEncodeProduct: Sendable {
    case envelope(Data)
    case unreliableSnapshot(WireCodec.UnreliableSnapshotEncoding)
}

public struct WireEncodeOutcome: Sendable {
    public var product: WireEncodeProduct?
    public var encodeMilliseconds: Double
    public var error: String?
    /// Byte breakdown of an encoded snapshot (keyframe or delta); log-only.
    public var snapshotAccounting: SnapshotWireAccounting?

    public static func success(
        _ product: WireEncodeProduct,
        encodeMilliseconds: Double,
        snapshotAccounting: SnapshotWireAccounting? = nil
    ) -> Self {
        Self(
            product: product,
            encodeMilliseconds: encodeMilliseconds,
            error: nil,
            snapshotAccounting: snapshotAccounting
        )
    }

    public static func failure(_ message: String, encodeMilliseconds: Double) -> Self {
        Self(product: nil, encodeMilliseconds: encodeMilliseconds, error: message, snapshotAccounting: nil)
    }
}

/// Decodes inbound wire bytes off the main actor, keeping each sender's
/// packets in arrival order while different senders may decode in parallel.
public actor WireIngress {
    private let codec = WireCodec()
    private var tails: [String: Task<WireDecodeOutcome, Never>] = [:]

    public init() {}

    public func reset() {
        tails.removeAll()
    }

    public func decode(data: Data, playerID: String) async -> WireDecodeOutcome {
        let prior = tails[playerID]
        let task = Task<WireDecodeOutcome, Never> {
            if let prior { _ = await prior.value }
            let started = CFAbsoluteTimeGetCurrent()
            let outcome: WireDecodeOutcome
            do {
                let envelope = try self.codec.decode(data)
                outcome = WireDecodeOutcome(
                    envelope: envelope,
                    decodeMilliseconds: Self.milliseconds(since: started)
                )
            } catch WireProtocolError.unsupportedVersion(let version) {
                outcome = WireDecodeOutcome(
                    issue: .unsupportedVersion(version),
                    decodeMilliseconds: Self.milliseconds(since: started)
                )
            } catch {
                outcome = WireDecodeOutcome(
                    issue: .malformed,
                    decodeMilliseconds: Self.milliseconds(since: started)
                )
            }
            return outcome
        }
        tails[playerID] = task
        return await task.value
    }

    private static func milliseconds(since start: CFAbsoluteTime) -> Double {
        (CFAbsoluteTimeGetCurrent() - start) * 1000
    }
}

/// Encodes outbound wire payloads in submission order so sequence numbers
/// always meet the bytes sent on the link.
public actor WireEgress {
    private let codec = WireCodec()
    private var tail: Task<Void, Never>?

    public init() {}

    public func reset() {
        tail = nil
    }

    public func encodeEnvelope(_ envelope: WireEnvelope) async -> WireEncodeOutcome {
        await chain {
            let started = CFAbsoluteTimeGetCurrent()
            do {
                let (data, accounting) = try self.codec.encodeMeasured(envelope)
                return .success(
                    .envelope(data),
                    encodeMilliseconds: Self.milliseconds(since: started),
                    snapshotAccounting: accounting
                )
            } catch {
                return .failure(String(describing: error), encodeMilliseconds: Self.milliseconds(since: started))
            }
        }
    }

    public func encodeUnreliableSnapshot(sequence: UInt64, snapshot: RaceSnapshot) async -> WireEncodeOutcome {
        await chain {
            let started = CFAbsoluteTimeGetCurrent()
            do {
                let encoded = try self.codec.encodeUnreliableSnapshot(sequence: sequence, snapshot)
                return .success(
                    .unreliableSnapshot(encoded),
                    encodeMilliseconds: Self.milliseconds(since: started),
                    snapshotAccounting: encoded.accounting
                )
            } catch {
                return .failure(String(describing: error), encodeMilliseconds: Self.milliseconds(since: started))
            }
        }
    }

    private func chain(_ work: @escaping @Sendable () -> WireEncodeOutcome) async -> WireEncodeOutcome {
        let prior = tail
        let boxed = UnsafeSendableBox<WireEncodeOutcome>()
        let task = Task<Void, Never> {
            if let prior { await prior.value }
            boxed.value = work()
        }
        tail = task
        await task.value
        return boxed.value
    }

    private static func milliseconds(since start: CFAbsoluteTime) -> Double {
        (CFAbsoluteTimeGetCurrent() - start) * 1000
    }
}

/// One mutable slot passed through a `Task` chain without escaping isolation.
private final class UnsafeSendableBox<Value>: @unchecked Sendable {
    var value: Value!
    init() {}
}