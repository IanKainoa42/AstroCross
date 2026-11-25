import Foundation

/// Compact on-wire framing for the high-frequency packets (inputs, acks,
/// pings). The binary-plist envelope is ~110-140 B before any payload is
/// counted — a pong is 142 B, of which 66 B is bplist framing and 17 B
/// apiece is a `UInt64` stored as a 16-byte integer. There is no
/// fingerprint on these packets; build agreement lives on the hello
/// handshake and the envelope version. `AC28` packets carry that version
/// in two bytes and pack the rest.
enum CompactWire {
    static let magic: [UInt8] = [0x41, 0x43, 0x32, 0x38] // AC28
    static var magicData: Data { Data(magic) }

    static let headerSize = 11

    enum PacketType: UInt8 {
        case input = 1
        case snapshotAck = 2
        case ping = 3
        case pong = 4
    }

    static func matches(_ data: Data) -> Bool {
        data.starts(with: magic)
    }

    static func encode(_ envelope: WireEnvelope) throws -> Data? {
        var body = Data()
        let type: PacketType
        switch envelope.payload {
        case let .input(seat, race, values):
            type = .input
            try encodeInput(seat: seat, race: race, values: values, into: &body)
        case let .snapshotAck(tick):
            type = .snapshotAck
            body.appendLE(tick)
        case let .ping(nanoseconds):
            type = .ping
            body.appendLE(nanoseconds)
        case let .pong(nanoseconds):
            type = .pong
            body.appendLE(nanoseconds)
        default:
            return nil
        }
        var data = Data(magic)
        data.appendLE(envelope.version)
        data.appendLE(UInt32(truncatingIfNeeded: envelope.sequence))
        data.append(type.rawValue)
        data.append(body)
        return data
    }

    static func decode(_ data: Data) throws -> WireEnvelope {
        guard data.count >= headerSize, matches(data) else {
            throw WireProtocolError.malformed
        }
        var offset = 4
        let version: UInt16 = data.readLE(at: &offset)
        guard version == WireEnvelope.currentVersion else {
            throw WireProtocolError.unsupportedVersion(version)
        }
        let sequence32: UInt32 = data.readLE(at: &offset)
        guard let type = PacketType(rawValue: data[offset]) else {
            throw WireProtocolError.malformed
        }
        offset += 1
        let sequence = UInt64(sequence32)
        let payload: WirePayload
        switch type {
        case .input:
            payload = try decodeInput(data, at: &offset)
        case .snapshotAck:
            guard data.count >= offset + 8 else { throw WireProtocolError.malformed }
            payload = .snapshotAck(tick: data.readLE(at: &offset))
        case .ping:
            guard data.count >= offset + 8 else { throw WireProtocolError.malformed }
            payload = .ping(nanoseconds: data.readLE(at: &offset))
        case .pong:
            guard data.count >= offset + 8 else { throw WireProtocolError.malformed }
            payload = .pong(nanoseconds: data.readLE(at: &offset))
        }
        guard offset == data.count else { throw WireProtocolError.malformed }
        return WireEnvelope(version: version, sequence: sequence, payload: payload)
    }

    /// `baseTick` + RLE runs of packed torque and buttons. A held pad for
    /// the whole window is one run (four bytes). `launchReaction` is sent
    /// once, when present, not per tick.
    private static func encodeInput(seat: Int, race: Int, values: [PlayerInput], into data: inout Data) throws {
        // A gapped or duplicated window (clock jump after a snapshot, or
        // a resume) is trimmed to the trailing contiguous run instead of
        // throwing: on build 126 that throw aborted the send, the guest
        // logged one "UNRELIABLE SEND FAILED: malformed", and pads never
        // left the phone.
        let samples = GuestInputWindow.sanitized(values)
        guard !samples.isEmpty, samples.count <= 255,
              let first = samples.first, let last = samples.last,
              last.tick >= first.tick,
              last.tick - first.tick + 1 == UInt64(samples.count) else {
            throw WireProtocolError.malformed
        }
        // The window is the trailing contiguous run; a gap never ships,
        // so a buggy sender cannot shift ticks on the host.
        data.append(UInt8(clamping: seat))
        data.appendLE(UInt16(clamping: race))
        var flags: UInt8 = 0
        var reaction: Double?
        var reactionOffset: UInt8 = 0
        for (index, sample) in samples.enumerated() {
            if let value = sample.launchReaction {
                flags |= 1
                reaction = value
                reactionOffset = UInt8(index)
            }
        }
        data.append(flags)
        if let reaction {
            data.appendLE(Float32(reaction).bitPattern)
            data.append(reactionOffset)
        }
        data.appendLE(UInt32(truncatingIfNeeded: first.tick))
        data.append(UInt8(samples.count))
        // High bits of a tick past UInt32. If a race ever ran that long the
        // low 32 bits still identify ticks inside a 24-tick window.
        var index = 0
        while index < samples.count {
            let pad = samples[index]
            var length = 1
            while index + length < samples.count,
                  length < 255,
                  samples[index + length].hasSamePackedPad(as: pad) {
                length += 1
            }
            data.append(UInt8(length))
            data.appendLE(pad.packedTorque)
            data.append(pad.packedButtons)
            index += length
        }
    }

    private static func decodeInput(_ data: Data, at offset: inout Int) throws -> WirePayload {
        guard data.count >= offset + 8 else { throw WireProtocolError.malformed }
        let seat = Int(data[offset]); offset += 1
        let race: UInt16 = data.readLE(at: &offset)
        let flags = data[offset]; offset += 1
        var reaction: Double?
        var reactionOffset = 0
        if flags & 1 != 0 {
            guard data.count >= offset + 5 else { throw WireProtocolError.malformed }
            let bits: UInt32 = data.readLE(at: &offset)
            reaction = Double(Float32(bitPattern: bits))
            reactionOffset = Int(data[offset]); offset += 1
        }
        guard data.count >= offset + 5 else { throw WireProtocolError.malformed }
        let baseTick: UInt32 = data.readLE(at: &offset)
        let count = Int(data[offset]); offset += 1
        guard count > 0 else { throw WireProtocolError.malformed }
        var values: [PlayerInput] = []
        values.reserveCapacity(count)
        while values.count < count {
            guard data.count >= offset + 4 else { throw WireProtocolError.malformed }
            let length = Int(data[offset]); offset += 1
            guard length > 0, values.count + length <= count else { throw WireProtocolError.malformed }
            let torque: Int16 = data.readLE(at: &offset)
            let buttons = data[offset]; offset += 1
            for _ in 0 ..< length {
                let tick = UInt64(baseTick) &+ UInt64(values.count)
                values.append(.unpacked(tick: tick, packedTorque: torque, packedButtons: buttons))
            }
        }
        guard values.count == count else { throw WireProtocolError.malformed }
        if flags & 1 != 0 {
            guard values.indices.contains(reactionOffset), let reaction else {
                throw WireProtocolError.malformed
            }
            values[reactionOffset].launchReaction = reaction
        }
        return .input(seat: seat, race: Int(race), values: values)
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }

    func readLE<T: FixedWidthInteger>(at offset: inout Int) -> T {
        let size = MemoryLayout<T>.size
        precondition(count >= offset + size)
        let value = self[offset ..< offset + size].withUnsafeBytes { raw in
            raw.loadUnaligned(as: T.self)
        }
        offset += size
        return T(littleEndian: value)
    }
}
