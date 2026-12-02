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
        /// Wire v68: snapshot residuals as zigzag varints, not an LZFSE'd
        /// binary plist, so an eight-car field fits 30 Hz in the budget.
        case snapshotDelta = 5
    }

    static func matches(_ data: Data) -> Bool {
        data.starts(with: magic)
    }

    static func encode(_ envelope: WireEnvelope) throws -> Data? {
        var ignored: SnapshotWireAccounting?
        return try encode(envelope, accounting: &ignored)
    }

    /// As `encode`, and for a snapshot delta also says where its bytes went
    /// (log-only; the packet is the same either way).
    static func encode(_ envelope: WireEnvelope, accounting: inout SnapshotWireAccounting?) throws -> Data? {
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
        case let .snapshotDelta(delta):
            guard let packed = encodeSnapshotDelta(delta, accounting: &accounting) else { return nil }
            type = .snapshotDelta
            body = packed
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
        case .snapshotDelta:
            payload = .snapshotDelta(try decodeSnapshotDelta(data, at: &offset))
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

// MARK: - Snapshot deltas (wire v68)

extension CompactWire {
    /// Most entries any one array in a delta may claim; a malformed count
    /// cannot make the decoder allocate past this.
    static let maximumDeltaArray = 4096
    private static let deltaCompressedFlag: UInt8 = 1

    /// The delta's fields as varints: residuals zigzagged so a still or
    /// slow value is one byte, ticks and counts unsigned, the float
    /// weapons left exact. LZFSE is applied only when it wins. Lossless:
    /// a decoded delta equals the one encoded. `nil` (a tick before its
    /// keyframe) falls back to the plist path.
    static func encodeSnapshotDelta(_ delta: SnapshotDelta) -> Data? {
        var ignored: SnapshotWireAccounting?
        return encodeSnapshotDelta(delta, accounting: &ignored)
    }

    static func encodeSnapshotDelta(_ delta: SnapshotDelta, accounting: inout SnapshotWireAccounting?) -> Data? {
        guard delta.tick >= delta.baseTick, delta.race >= 0, delta.lapsToWin >= 0,
              delta.finishOrder.count <= maximumDeltaArray,
              delta.inputTicks.count <= maximumDeltaArray,
              delta.cars.count <= maximumDeltaArray,
              delta.bolts.count <= maximumDeltaArray,
              delta.ropes.count <= maximumDeltaArray,
              let phase = phaseCode(delta.phase) else { return nil }
        var raw = Data()
        raw.reserveCapacity(64 + delta.cars.count * 2)
        raw.appendVarint(delta.baseTick)
        raw.appendVarint(delta.tick - delta.baseTick)
        raw.appendVarint(UInt64(delta.race))
        raw.append(phase)
        raw.appendLE(delta.elapsed.bitPattern)
        raw.appendLE(delta.timeScale.bitPattern)
        raw.appendLE(delta.slowSeconds.bitPattern)
        raw.appendVarint(UInt64(delta.lapsToWin))
        raw.appendVarint(UInt64(delta.finishOrder.count))
        raw.append(contentsOf: delta.finishOrder)
        let afterMeta = raw.count
        raw.appendVarint(UInt64(delta.inputTicks.count))
        for tick in delta.inputTicks { raw.appendVarint(UInt64(tick)) }
        let afterTicks = raw.count
        raw.appendVarint(UInt64(delta.cars.count))
        for residual in delta.cars { raw.appendVarint(zigzag(residual)) }
        let afterCars = raw.count
        var afterFloats: [Int] = []
        for floats in [delta.bolts, delta.ropes] {
            raw.appendVarint(UInt64(floats.count))
            for value in floats { raw.appendLE(value.bitPattern) }
            afterFloats.append(raw.count)
        }
        var packet = SnapshotWireAccounting(kind: .delta)
        packet.headerBytes = headerSize + 1
        packet.otherBytes = afterMeta
        packet.tickBytes = afterTicks - afterMeta
        packet.carBytes = afterCars - afterTicks
        packet.boltBytes = afterFloats[0] - afterCars
        packet.ropeBytes = afterFloats[1] - afterFloats[0]
        if let squeezed = try? (raw as NSData).compressed(using: .lzfse) as Data, squeezed.count < raw.count {
            packet.compressed = true
            packet.wireBytes = headerSize + 1 + squeezed.count
            accounting = packet
            return Data([deltaCompressedFlag]) + squeezed
        }
        packet.wireBytes = headerSize + 1 + raw.count
        accounting = packet
        return Data([0]) + raw
    }

    static func decodeSnapshotDelta(_ data: Data, at offset: inout Int) throws -> SnapshotDelta {
        guard data.count > offset else { throw WireProtocolError.malformed }
        let flags = data[offset]
        offset += 1
        let body: Data
        if flags & deltaCompressedFlag != 0 {
            do {
                body = try (Data(data[offset...]) as NSData).decompressed(using: .lzfse) as Data
            } catch {
                throw WireProtocolError.malformed
            }
        } else {
            body = Data(data[offset...])
        }
        offset = data.count
        var at = 0
        func varint() throws -> UInt64 {
            guard let value = body.readVarint(at: &at) else { throw WireProtocolError.malformed }
            return value
        }
        func count() throws -> Int {
            let value = try varint()
            guard value <= UInt64(maximumDeltaArray) else { throw WireProtocolError.malformed }
            return Int(value)
        }
        let baseTick = try varint()
        let (tick, overflow) = baseTick.addingReportingOverflow(try varint())
        let raceValue = try varint()
        guard !overflow, raceValue <= UInt64(Int32.max), body.count > at else { throw WireProtocolError.malformed }
        guard let phase = phaseFromCode(body[at]) else { throw WireProtocolError.malformed }
        at += 1
        guard body.count >= at + 20 else { throw WireProtocolError.malformed }
        let elapsed = Double(bitPattern: body.readLE(at: &at))
        let timeScale = Float(bitPattern: body.readLE(at: &at))
        let slowSeconds = Double(bitPattern: body.readLE(at: &at))
        let laps = try varint()
        guard laps <= UInt64(Int32.max) else { throw WireProtocolError.malformed }
        let finishCount = try count()
        guard body.count >= at + finishCount else { throw WireProtocolError.malformed }
        let finishOrder = [UInt8](body[at ..< at + finishCount])
        at += finishCount
        var inputTicks: [UInt32] = []
        for _ in 0 ..< (try count()) {
            let value = try varint()
            guard value <= UInt64(UInt32.max) else { throw WireProtocolError.malformed }
            inputTicks.append(UInt32(value))
        }
        var cars: [Int16] = []
        let carCount = try count()
        cars.reserveCapacity(carCount)
        for _ in 0 ..< carCount {
            guard let residual = unzigzag(try varint()) else { throw WireProtocolError.malformed }
            cars.append(residual)
        }
        var floatArrays: [[Float]] = []
        for _ in 0 ..< 2 {
            let n = try count()
            guard body.count >= at + n * 4 else { throw WireProtocolError.malformed }
            var floats: [Float] = []
            floats.reserveCapacity(n)
            for _ in 0 ..< n { floats.append(Float(bitPattern: body.readLE(at: &at))) }
            floatArrays.append(floats)
        }
        guard at == body.count,
              cars.count.isMultiple(of: RaceSnapshot.fieldsPerCar),
              floatArrays[0].count.isMultiple(of: 4),
              floatArrays[1].count.isMultiple(of: 4)
        else { throw WireProtocolError.malformed }
        return SnapshotDelta(
            baseTick: baseTick,
            race: Int(raceValue),
            tick: tick,
            phase: phase,
            elapsed: elapsed,
            timeScale: timeScale,
            slowSeconds: slowSeconds,
            lapsToWin: Int(laps),
            finishOrder: finishOrder,
            inputTicks: inputTicks,
            cars: cars,
            bolts: floatArrays[0],
            ropes: floatArrays[1]
        )
    }

    private static func phaseCode(_ phase: RacePhase) -> UInt8? {
        switch phase {
        case .countdown: 0
        case .racing: 1
        case .finished: 2
        }
    }

    private static func phaseFromCode(_ code: UInt8) -> RacePhase? {
        switch code {
        case 0: .countdown
        case 1: .racing
        case 2: .finished
        default: nil
        }
    }

    static func zigzag(_ value: Int16) -> UInt64 {
        let wide = Int64(value)
        return UInt64(bitPattern: (wide << 1) ^ (wide >> 63))
    }

    static func unzigzag(_ value: UInt64) -> Int16? {
        let decoded = Int64(bitPattern: value >> 1) ^ -Int64(bitPattern: value & 1)
        guard decoded >= Int64(Int16.min), decoded <= Int64(Int16.max) else { return nil }
        return Int16(decoded)
    }
}

private extension Data {
    mutating func appendVarint(_ value: UInt64) {
        var rest = value
        while rest >= 0x80 {
            append(UInt8(truncatingIfNeeded: rest) | 0x80)
            rest >>= 7
        }
        append(UInt8(rest))
    }

    func readVarint(at offset: inout Int) -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while offset < count, shift < 64 {
            let byte = self[startIndex + offset]
            offset += 1
            value |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
        }
        return nil
    }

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
