import AVFAudio
import WARBLECore

/// The recorded sounds, as opposed to the synthesised beeps in
/// `SpatialAudioCenter`. They go through the same environment node, so a hit on
/// the left of the arena still arrives on the left, and they are decoded once
/// at launch rather than on the frame that needs them.
@MainActor
final class SoundBank {
    static let shared = SoundBank()

    enum Cue: String, CaseIterable {
        case chime
        case railScrape
        case impactThud
        case engineLoop
        case thrustersBackgroundLayer = "thrustersbackgroundlayer"
        case thrustersRevAlt = "thrustersrevalt"
        case releaseThrottle = "releasethrottle"
        case railScrape2, railScrape3, impactThud2, impactThud3
        case thrustersRevB = "thrustersrevb"
        case thrustersRevC = "thrustersrevc"
        case burstCharge, burstFire, burstFire2
    }

    /// Cues that have takes: one is picked at random each time, so the same
    /// scrape or thud never plays twice in a row.
    private static let takes: [Cue: [Cue]] = [
        .railScrape: [.railScrape, .railScrape2, .railScrape3],
        .impactThud: [.impactThud, .impactThud2, .impactThud3],
        .burstFire: [.burstFire, .burstFire2],
    ]
    private static let revTakes: [Cue] = [.thrustersRevAlt, .thrustersRevB, .thrustersRevC]

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "soundEnabled") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "soundEnabled")
            if !newValue { stopEverything() }
        }
    }

    var masterVolume: Double {
        get { UserDefaults.standard.object(forKey: "masterVolume2") as? Double ?? PreferenceDefaults.masterVolume }
        set { UserDefaults.standard.set(max(0, min(1, newValue)), forKey: "masterVolume2") }
    }

    var engineVolume: Double {
        get { UserDefaults.standard.object(forKey: "engineVolume2") as? Double ?? PreferenceDefaults.engineVolume }
        set { UserDefaults.standard.set(max(0, min(1, newValue)), forKey: "engineVolume2") }
    }

    var sfxVolume: Double {
        get { UserDefaults.standard.object(forKey: "sfxVolume2") as? Double ?? PreferenceDefaults.sfxVolume }
        set { UserDefaults.standard.set(max(0, min(1, newValue)), forKey: "sfxVolume2") }
    }

    var uiVolume: Double {
        get { UserDefaults.standard.object(forKey: "uiVolume") as? Double ?? PreferenceDefaults.uiVolume }
        set { UserDefaults.standard.set(max(0, min(1, newValue)), forKey: "uiVolume") }
    }

    private var buffers: [Cue: AVAudioPCMBuffer] = [:]
    /// A small ring of voices, so a second cue does not cut the first off.
    private var voices: [AVAudioPlayerNode] = []
    private var nextVoice = 0
    /// Dedicated loops for propulsion layers.
    private var bgLoop: LoopVoice?
    private var revLoop: LoopVoice?
    private var revSpool: Float = 0
    private var bgSpool: Float = 0
    private var revSustainTime: Float = 0
    private var loaded = false
    private var revTake: Cue = .thrustersRevAlt
    private var revJitter: Float = 1
    /// A faked turbine note that climbs with the ship's speed.
    private var rumbleLoop: LoopVoice?
    private var rumbleBuffer: AVAudioPCMBuffer?
    private var engineBedLoop: LoopVoice?
    /// Smoothed fraction of terminal speed.
    private var speedShare: Float = 0
    /// RPM bed: gas pulls it up before speed catches; coasting lets it fall.
    private var rpmShare: Float = 0

    private init() {}

    /// Decode every clip up front. Cheap enough to do on the first frame of a
    /// match and much better than discovering the decode cost mid-rally.
    func warm() {
        guard !loaded else {
            keepAlive()
            return
        }
        loaded = true
        let format = SpatialAudioCenter.shared.mixFormat
        let loopingCues: Set<Cue> = [.engineLoop, .thrustersBackgroundLayer, .thrustersRevAlt, .thrustersRevB, .thrustersRevC]
        for cue in Cue.allCases {
            guard let buffer = Self.load(cue.rawValue, into: format, looping: loopingCues.contains(cue))
            else { continue }
            buffers[cue] = buffer
        }
        for _ in 0..<8 {
            voices.append(SpatialAudioCenter.shared.makeVoice(format: format))
        }

        // Dedicated background torch layer loop (clean mono ambient bed)
        bgLoop = SpatialAudioCenter.shared.makeLoopVoice(format: format)

        // Dedicated rev burst layer with pitch/speed modulation
        revLoop = SpatialAudioCenter.shared.makeLoopVoice(format: format)

        rumbleLoop = SpatialAudioCenter.shared.makeLoopVoice(format: format)
        // Rendered from Vital: E1, 6 Hz filter wobble, noise, loops in 4 s.
        rumbleBuffer = Self.load("engineGrowl", into: format, looping: true)

        engineBedLoop = SpatialAudioCenter.shared.makeLoopVoice(format: format)

        silence = Self.silentBuffer(format: format)
        keepAlive()
    }

    /// A short silent loop, so a player node can stay `isPlaying` and a
    /// later cue only has to schedule, not `stop()`/`play()` on the race
    /// frame (those were the 20–95 ms AUD spikes in build 139).
    private var silence: AVAudioPCMBuffer?

    private static func silentBuffer(format: AVAudioFormat, frames: AVAudioFrameCount = 1024) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        if let channels = buffer.floatChannelData {
            for channel in 0 ..< Int(format.channelCount) {
                for i in 0 ..< Int(frames) { channels[channel][i] = 0 }
            }
        }
        return buffer
    }

    /// Start every voice on a silent loop if it is not already playing.
    /// Called at warm and when a session comes back to the foreground.
    func keepAlive() {
        guard loaded else { return }
        _ = SpatialAudioCenter.shared.ensureRunningNow()
        guard let silence else { return }
        for node in voices {
            SpatialAudioCenter.shared.enqueue(node, buffers: [(silence, .loops)], onlyIfIdle: true, volume: 0)
        }
        primeLoops()
    }

    /// Start the four engine loops on their own recorded buffers at volume 0,
    /// in the lobby, so the green only has to turn them up. Run on the audio
    /// queue like every other touch of them, and again when a session comes
    /// back (a node the engine stopped has lost its buffers).
    private func primeLoops() {
        bgLoop?.drive(buffer: buffers[.thrustersBackgroundLayer], volume: 0, rate: 1, positionX: 0)
        revLoop?.drive(buffer: buffers[revTake] ?? buffers[.thrustersRevAlt], volume: 0, rate: 1, positionX: 0)
        rumbleLoop?.drive(buffer: rumbleBuffer, volume: 0, rate: 1, positionX: 0)
        engineBedLoop?.drive(buffer: buffers[.engineLoop], volume: 0, rate: 1, positionX: 0)
    }

    /// Fire and forget. `positionX` is the arena x, -1 to 1.
    func play(_ cue: Cue, positionX: Float = 0, volume: Float = 1) {
        SlowCall.measure("sfx") { playCue(cue, positionX: positionX, volume: volume) }
    }

    private func playCue(_ cue: Cue, positionX: Float, volume: Float) {
        let pick = Self.takes[cue]?.randomElement() ?? cue
        guard enabled, let buffer = buffers[pick], !voices.isEmpty else { return }
        guard SpatialAudioCenter.shared.ensureRunning() else { return }
        let voice = voices[nextVoice % voices.count]
        nextVoice += 1
        let categoryVol = Float(cue == .chime ? uiVolume : sfxVolume)
        scheduleCue(voice, buffer: buffer, label: "sfx.schedule",
                    volume: volume * Float(masterVolume) * categoryVol, positionX: positionX)
    }

    /// Drive the custom Thrust FX layers (subtle background torch + punchy rev burst + release throttle).
    /// `speed` is the ship's speed as a share of full-burn terminal.
    func driveThrusters(pressed: Bool, positionX: Float, dt: Double, speed: Double = 0, gear: Int = 0, rpm: Double? = nil, stalled: Bool = false) {
        SlowCall.measure("thrusters") { driveThrustersNow(pressed: pressed, positionX: positionX, dt: dt, speed: speed, gear: gear, rpm: rpm, stalled: stalled) }
    }

    private func driveThrustersNow(pressed: Bool, positionX: Float, dt: Double, speed: Double, gear: Int, rpm: Double?, stalled: Bool) {
        guard enabled else {
            stopThrusters()
            return
        }
        // A node told to play on a stopped engine is an Objective-C
        // exception: the spool still moves, but nothing starts until the
        // engine is back.
        // Asks for the engine and moves on; the loops below only post what
        // they want and the audio queue does the node work.
        SpatialAudioCenter.shared.ensureRunning()
        let step = Float(max(0, min(dt, 0.1)))
        let livePressed = pressed && !stalled
        // Past terminal (a kicker, a slope) still climbs, up to 1.4x.
        let targetSpeed = Float(max(0, min(speed / 1.4, 1)))
        speedShare = Self.approach(speedShare, targetSpeed, step: step, up: Self.speedSpoolUp, down: Self.speedSpoolDown)

        // 1. Subtle background torch layer
        if livePressed {
            bgSpool = min(1.0, bgSpool + step / Self.spoolUp)
        } else {
            bgSpool = max(0.0, bgSpool - step / Self.spoolDown)
        }

        // In manual gears, pitch tracks the active gear's RPM (with rapid
        // limiter flutter past redline) so upshifts drop pitch and downshifts
        // rev-match cleanly. Direct drive (0) keeps overall speed RPM.
        let targetRPM: Float
        if stalled {
            targetRPM = 0
        } else if gear > 0, let rpm {
            let clamped = Float(max(0, min(1.25, rpm)))
            let atLimiter = livePressed && gear < Gearbox.high && rpm >= Gearbox.redline
            let flutter: Float = atLimiter ? (sin(Float(ProcessInfo.processInfo.systemUptime) * 165) > 0 ? 0.06 : -0.08) : 0
            targetRPM = max(0, min(1.18, clamped * 0.92 + flutter))
        } else {
            let throttleRPM = pow(bgSpool, 0.72) * 0.95
            targetRPM = livePressed ? max(speedShare, throttleRPM) : speedShare
        }
        let spoolUp = gear > 0 ? Float(0.14) : Self.rpmSpoolUp
        let spoolDown = gear > 0 ? Float(0.18) : Self.rpmSpoolDown
        rpmShare = Self.approach(rpmShare, targetRPM, step: step, up: spoolUp, down: spoolDown)
        let speedRate = (1 + Self.speedPitchClimb * rpmShare) * clockRate
        let engineOn = !stalled && (rpmShare > 0.02 || bgSpool > 0.001)
        let presence = stalled ? Float(0) : max(rpmShare, bgSpool * 0.22)

        if let bg = bgLoop, let buffer = buffers[.thrustersBackgroundLayer] {
            let on = !stalled && bgSpool > 0.001
            let volume = 0.42 * pow(bgSpool, 0.6) * Float(masterVolume * engineVolume)
            driveLoop(bg, buffer: buffer, on: on, volume: volume, rate: speedRate, positionX: positionX)
        }

        // 2. Rev burst layer (punchy initial attack over the top, naturally tapering over long burns)
        if livePressed {
            revSpool = min(1.0, revSpool + step / 0.08)
            revSustainTime += step
        } else {
            revSpool = max(0.0, revSpool - step / 0.12)
            revSustainTime = 0
        }

        if revSpool <= 0.001 {
            // Next press: a different engine voice, a hair off in pitch.
            revTake = Self.revTakes.randomElement() ?? .thrustersRevAlt
            revJitter = Float.random(in: 0.94 ... 1.06)
        }
        if let rev = revLoop, let buffer = buffers[revTake] ?? buffers[.thrustersRevAlt] {
            let on = revSpool > 0.001
            let sustainDecay = max(0.40, 1.0 - (revSustainTime / 4.0) * 0.60)
            let revVol = 0.72 * pow(revSpool, 0.5) * sustainDecay * Float(masterVolume * engineVolume)
            let rate = (0.96 + 0.18 * revSpool) * revJitter * speedRate
            driveLoop(rev, buffer: buffer, on: on, volume: revVol, rate: rate, positionX: positionX)
        }

        // 3. Growl: the RPM note, heavy at a crawl and climbing with rpmShare.
        if let rumble = rumbleLoop, let buffer = rumbleBuffer {
            let rumbleRate = 1 + Self.rumblePitchClimb * rpmShare
            let resonance = [Float(1.5), 2.0].map { exp(-pow((rumbleRate - $0) / 0.08, 2)) }.max() ?? 0
            let volume = 0.6 * presence * (0.4 + 0.6 * rpmShare) * (1 + 0.55 * resonance) * Float(masterVolume * engineVolume)
            driveLoop(rumble, buffer: buffer, on: engineOn, volume: volume, rate: rumbleRate * clockRate, positionX: positionX)
        }

        // 4. Two-stroke bed: slow idle to flat-out under the growl.
        if let loop = engineBedLoop, let buffer = buffers[.engineLoop] {
            let volume = Self.loopPeakVolume * pow(presence, 0.82) * Float(masterVolume * engineVolume) * 0.5
            let rate = (Self.loopBaseRate + Self.loopRateClimb * rpmShare) * clockRate
            driveLoop(loop, buffer: buffer, on: engineOn, volume: volume, rate: rate, positionX: positionX)
        }
    }

    /// Immediately fires the release throttle sound on gas cutoff.
    func triggerThrottleRelease(positionX: Float = 0) {
        guard enabled, let buffer = buffers[.releaseThrottle], !voices.isEmpty else { return }
        guard SpatialAudioCenter.shared.ensureRunning() else { return }
        let voice = voices[nextVoice % voices.count]
        nextVoice += 1
        // Release throttle sound: clean blow-off / exhaust cut
        scheduleCue(voice, buffer: buffer, label: "sfx.schedule",
                    volume: 0.65 * Float(masterVolume * engineVolume), positionX: positionX)
    }


    /// Schedule a one-shot and a silent loop behind it, and only `play()`
    /// when the node is idle. `stop()` then `play()` on a live node was
    /// the mid-race AUD hitch (build 139, 20–95 ms once a window).
    private func scheduleCue(_ voice: AVAudioPlayerNode, buffer: AVAudioPCMBuffer, label: String, volume: Float, positionX: Float) {
        var buffers: [(buffer: AVAudioPCMBuffer, options: AVAudioPlayerNodeBufferOptions)] = [(buffer, .interrupts)]
        if let silence { buffers.append((silence, .loops)) }
        // Queued, off the main thread; the mark times only the asking.
        SlowCall.measure(label) {
            SpatialAudioCenter.shared.enqueue(voice, buffers: buffers, volume: volume, positionX: positionX)
        }
    }

    /// Run a looping bed: mute it when it should be quiet, never `stop()`
    /// it on the frame. The frame only posts; the node's volume, place, rate
    /// and buffers are all set on the audio queue (`LoopVoice`), so nothing
    /// here waits on the audio graph's lock.
    private func driveLoop(_ voice: LoopVoice, buffer: AVAudioPCMBuffer, on: Bool, volume: Float, rate: Float, positionX: Float) {
        voice.drive(buffer: buffer, volume: on ? volume : 0, rate: rate, positionX: positionX)
    }

    func stopThrusters() {
        bgLoop?.mute()
        revLoop?.mute()
        rumbleLoop?.mute()
        engineBedLoop?.mute()
        speedShare = 0
        rpmShare = 0
        bgSpool = 0
        revSpool = 0
        revSustainTime = 0
    }

    func stopEverything() {
        SpatialAudioCenter.shared.stop(voices)
        stopThrusters()
    }

    /// Blip the thruster FX to test the dual-layer burst and throttle release.
    func testThrustersBlip() {
        guard enabled else { return }
        SpatialAudioCenter.shared.ensureRunning()
        driveThrusters(pressed: true, positionX: 0, dt: 0.1)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            self.driveThrusters(pressed: false, positionX: 0, dt: 0.1)
            self.triggerThrottleRelease(positionX: 0)
        }
    }

    /// Rate added at the top of the speed range: the recorded layers, then the rumble.
    private static let speedPitchClimb: Float = 0.35
    /// Slow motion sinks the engine: √(timeScale), set by `TrackScene`.
    var clockRate: Float = 1
    private static let rumblePitchClimb: Float = 1.0 // 6 Hz wobble at a crawl, 12 Hz flat out

    private static func approach(_ current: Float, _ target: Float, step: Float, up: Float, down: Float) -> Float {
        let tau = target > current ? up : down
        return current + (target - current) * min(1, step / max(tau, 1e-4))
    }

    /// Throttle on/off for the torch and rev layers.
    private static let spoolUp: Float = 0.16
    private static let spoolDown: Float = 0.22
    /// Speed and RPM note: slower climbs, gentler coasts.
    private static let speedSpoolUp: Float = 0.34
    private static let speedSpoolDown: Float = 0.28
    private static let rpmSpoolUp: Float = 0.42
    private static let rpmSpoolDown: Float = 0.32
    private static let loopPeakVolume: Float = 0.88
    /// Loop pitch and playback speed climb for the two-stroke engine sound.
    private static let loopBaseRate: Float = 0.95
    private static let loopRateClimb: Float = 0.45

    private static let loopSeconds = 2.0
    private static let loopFadeSeconds = 0.03

    /// Decode a bundled clip, convert it to the engine's format, and drop the
    /// silence in front of it. Every one of these files starts with about four
    /// tenths of a second of nothing, and a sound effect that arrives four
    /// tenths of a second after the thing it describes reads as a bug.
    /// Decode a bundled clip, convert it to the engine's format, and drop any
    /// empty silence in front of it. Checks for .wav first, then falls back to .mp3.
    private static func load(
        _ name: String,
        into format: AVAudioFormat,
        looping: Bool = false
    ) -> AVAudioPCMBuffer? {
        let url = Bundle.main.url(forResource: name, withExtension: "wav")
            ?? Bundle.main.url(forResource: name, withExtension: "mp3")
        guard let url, let file = try? AVAudioFile(forReading: url) else { return nil }
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0,
              let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
              (try? file.read(into: source)) != nil else { return nil }

        guard let converter = AVAudioConverter(from: file.processingFormat, to: format) else { return nil }
        let ratio = format.sampleRate / file.processingFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(source.frameLength) * ratio) + 1024
        guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        converter.convert(to: converted, error: &error) { _, status in
            if supplied {
                status.pointee = .endOfStream
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return source
        }
        guard error == nil, converted.frameLength > 0 else { return nil }

        // Specific processing for the custom Thrust FX
        if name == "thrustersbackgroundlayer" {
            return prepareBackgroundLoop(converted)
        } else if name == "thrustersrevalt" {
            return prepareRevAltLoop(converted)
        } else if name == "releasethrottle" {
            return prepareReleaseThrottle(converted)
        }

        let trimmed = trimmingLeadIn(converted)
        return looping ? sustainWindow(trimmed) : trimmed
    }

    /// Prepare a smooth, seamless loop for the subtle background torch layer.
    private static func prepareBackgroundLoop(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        guard let samples = buffer.floatChannelData?[0] else { return buffer }
        let rate = buffer.format.sampleRate
        let totalFrames = Int(buffer.frameLength)
        let fadeFrames = Int(rate * 0.15) // 150ms crossfade
        guard totalFrames > fadeFrames * 2 else { return buffer }

        let loopFrames = totalFrames - fadeFrames
        guard let loop = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(loopFrames)),
              let out = loop.floatChannelData?[0] else { return buffer }
        loop.frameLength = AVAudioFrameCount(loopFrames)
        out.update(from: samples, count: loopFrames)

        // Equal-power crossfade between the tail and head
        for i in 0 ..< fadeFrames {
            let t = Float(i) / Float(fadeFrames)
            out[i] = samples[loopFrames + i] * (1.0 - t).squareRoot() + samples[i] * t.squareRoot()
        }
        return loop
    }

    /// Prepare the rev burst layer with a gentle low-pass filter to retain bass warmth
    /// without harsh high frequencies or boominess.
    private static func prepareRevAltLoop(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        guard let samples = buffer.floatChannelData?[0] else { return buffer }
        let rate = buffer.format.sampleRate
        let totalFrames = Int(buffer.frameLength)
        let fadeFrames = Int(rate * 0.15) // 150ms crossfade
        guard totalFrames > fadeFrames * 2 else { return buffer }

        let loopFrames = totalFrames - fadeFrames
        guard let loop = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(loopFrames)),
              let out = loop.floatChannelData?[0] else { return buffer }
        loop.frameLength = AVAudioFrameCount(loopFrames)
        out.update(from: samples, count: loopFrames)

        for i in 0 ..< fadeFrames {
            let t = Float(i) / Float(fadeFrames)
            out[i] = samples[loopFrames + i] * (1.0 - t).squareRoot() + samples[i] * t.squareRoot()
        }

        // Gentle single-pole low-pass filter (cutoff ~1400 Hz) to tame harsh top-end
        // while preserving the punchy mid/bass body.
        let cutoffFreq: Float = 1400.0
        let rc = 1.0 / (2.0 * Float.pi * cutoffFreq)
        let dt = Float(1.0 / rate)
        let alpha = dt / (rc + dt)
        var prevOut: Float = out[0]
        for i in 0 ..< loopFrames {
            let current = out[i]
            let filtered = prevOut + alpha * (current - prevOut)
            prevOut = filtered
            out[i] = filtered
        }

        return loop
    }

    /// Prepare the release throttle sound with a clean attack and quick lead-in trim.
    private static func prepareReleaseThrottle(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        guard let samples = buffer.floatChannelData?[0] else { return buffer }
        let length = Int(buffer.frameLength)
        var start = 0
        while start < length, abs(samples[start]) < 0.005 { start += 1 }
        start = max(0, start - Int(buffer.format.sampleRate * 0.002))
        guard start > 0, start < length,
              let trimmed = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(length - start)),
              let destination = trimmed.floatChannelData?[0] else { return buffer }
        trimmed.frameLength = AVAudioFrameCount(length - start)
        destination.update(from: samples + start, count: length - start)
        return trimmed
    }

    /// Cut a held clip down to a single loopable second.
    private static func sustainWindow(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        guard buffer.format.channelCount == 1,
              let samples = buffer.floatChannelData?[0] else { return buffer }
        let rate = buffer.format.sampleRate
        let length = Int(buffer.frameLength)
        let bin = max(1, Int(rate * 0.05))
        let fade = max(1, Int(rate * loopFadeSeconds))
        guard length > Int(rate * loopSeconds) + fade + bin else { return buffer }

        var energy: [Float] = []
        energy.reserveCapacity(length / bin)
        for base in stride(from: 0, to: length - bin, by: bin) {
            var sum: Float = 0
            for i in base ..< base + bin { sum += samples[i] * samples[i] }
            energy.append((sum / Float(bin)).squareRoot())
        }
        guard let peak = energy.max(), peak > 0 else { return buffer }

        let span = Int(rate * loopSeconds) / bin
        let tail = (fade + bin - 1) / bin
        guard span > 0, energy.count > span + tail else { return buffer }

        let floorLevel = peak * 0.35
        var bestStart = -1
        var bestFlatness = Float.greatestFiniteMagnitude
        for s in 0 ... (energy.count - span - tail) {
            let window = energy[s ..< s + span]
            guard let low = window.min(), low >= floorLevel, let high = window.max() else { continue }
            let mean = window.reduce(0, +) / Float(span)
            guard mean > 0 else { continue }
            let flatness = (high - low) / mean
            if flatness < bestFlatness {
                bestFlatness = flatness
                bestStart = s
            }
        }
        guard bestStart >= 0 else { return buffer }

        let start = bestStart * bin
        let body = span * bin
        guard let loop = AVAudioPCMBuffer(
                  pcmFormat: buffer.format,
                  frameCapacity: AVAudioFrameCount(body)
              ),
              let out = loop.floatChannelData?[0] else { return buffer }
        loop.frameLength = AVAudioFrameCount(body)
        out.update(from: samples + start, count: body)
        for i in 0 ..< fade {
            let t = Float(i) / Float(fade)
            out[i] = samples[start + body + i] * (1 - t).squareRoot()
                + samples[start + i] * t.squareRoot()
        }

        return loop
    }

    private static func trimmingLeadIn(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        guard let samples = buffer.floatChannelData?[0] else { return buffer }
        let length = Int(buffer.frameLength)
        var start = 0
        while start < length, abs(samples[start]) < 0.004 { start += 1 }
        start = max(0, start - Int(buffer.format.sampleRate * 0.002))
        guard start > 0, start < length,
              let trimmed = AVAudioPCMBuffer(
                  pcmFormat: buffer.format,
                  frameCapacity: AVAudioFrameCount(length - start)
              ),
              let destination = trimmed.floatChannelData?[0] else { return buffer }
        trimmed.frameLength = AVAudioFrameCount(length - start)
        destination.update(from: samples + start, count: length - start)
        return trimmed
    }
}
