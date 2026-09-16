import AVFAudio

/// The recorded sounds, as opposed to the synthesised beeps in
/// `SpatialAudioCenter`. They go through the same environment node, so a hit on
/// the left of the arena still arrives on the left, and they are decoded once
/// at launch rather than on the frame that needs them.
@MainActor
final class SoundBank {
    static let shared = SoundBank()

    enum Cue: String, CaseIterable {
        case goal
        case offsideCyan
        case offsideOrange
        case thrusterCyan
    }

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "soundEnabled") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "soundEnabled")
            if !newValue { stopEverything() }
        }
    }

    var masterVolume: Double {
        get { UserDefaults.standard.object(forKey: "masterVolume") as? Double ?? 1.0 }
        set { UserDefaults.standard.set(max(0, min(1, newValue)), forKey: "masterVolume") }
    }

    var engineVolume: Double {
        get { UserDefaults.standard.object(forKey: "engineVolume") as? Double ?? 0.85 }
        set { UserDefaults.standard.set(max(0, min(1, newValue)), forKey: "engineVolume") }
    }

    var sfxVolume: Double {
        get { UserDefaults.standard.object(forKey: "sfxVolume") as? Double ?? 1.0 }
        set { UserDefaults.standard.set(max(0, min(1, newValue)), forKey: "sfxVolume") }
    }

    var uiVolume: Double {
        get { UserDefaults.standard.object(forKey: "uiVolume") as? Double ?? 0.90 }
        set { UserDefaults.standard.set(max(0, min(1, newValue)), forKey: "uiVolume") }
    }

    private var buffers: [Cue: AVAudioPCMBuffer] = [:]
    /// A small ring of voices, so a second cue does not cut the first off.
    private var voices: [AVAudioPlayerNode] = []
    private var nextVoice = 0
    /// Held sounds get a node of their own -- they have to be stoppable -- and
    /// a speed control, so the note can climb while the pad stays down.
    private var loops: [Cue: AVAudioPlayerNode] = [:]
    private var loopSpeeds: [Cue: AVAudioUnitVarispeed] = [:]
    /// How far each held cue has spooled up, 0 to 1. This is the whole reason
    /// the thruster stops sounding like a clip: the physics thrust is a step
    /// (`FlightTuning` runs initial == maximum with no ramp), so the sense of
    /// an engine winding up has to be kept here, in wall-clock time.
    private var spools: [Cue: Float] = [:]
    private var loaded = false

    private init() {}

    /// Decode every clip up front. Cheap enough to do on the first frame of a
    /// match and much better than discovering the decode cost mid-rally.
    func warm() {
        guard !loaded else { return }
        loaded = true
        let format = SpatialAudioCenter.shared.mixFormat
        let held: Set<Cue> = [.thrusterCyan]
        for cue in Cue.allCases {
            guard let buffer = Self.load(cue.rawValue, into: format, looping: held.contains(cue))
            else { continue }
            buffers[cue] = buffer
        }
        // Replace generic thruster hiss with prominent synthesized 2-stroke motocross engine sound
        if let twoStroke = Self.generateTwoStrokeEngineBuffer(into: format) {
            buffers[.thrusterCyan] = twoStroke
        }
        for _ in 0..<6 {
            voices.append(SpatialAudioCenter.shared.makeVoice(format: format))
        }
        for cue in [Cue.thrusterCyan] {
            let (voice, speed) = SpatialAudioCenter.shared.makePitchedVoice(format: format)
            loops[cue] = voice
            loopSpeeds[cue] = speed
        }
    }

    /// Fire and forget. `positionX` is the arena x, -1 to 1.
    func play(_ cue: Cue, positionX: Float = 0, volume: Float = 1) {
        guard enabled, let buffer = buffers[cue], !voices.isEmpty else { return }
        SpatialAudioCenter.shared.ensureRunning()
        let voice = voices[nextVoice % voices.count]
        nextVoice += 1
        voice.stop()
        let categoryVol = Float(cue == .goal ? uiVolume : sfxVolume)
        voice.volume = volume * Float(masterVolume) * categoryVol
        voice.position = AVAudio3DPoint(x: positionX, y: 0, z: -1)
        voice.scheduleBuffer(buffer, at: nil, options: .interrupts)
        voice.play()
    }

    /// Drive a held cue for one frame. Safe -- expected, in fact -- to call
    /// every frame whether or not the pad is down: the cue swells while it is
    /// held, coasts down when it is let go, and only stops once it has
    /// actually reached silence. A stab and a long burn are different sounds
    /// because a stab never gets far up the swell.
    func driveLoop(_ cue: Cue, pressed: Bool, positionX: Float, dt: Double) {
        guard let voice = loops[cue] else { return }
        let step = Float(max(0, min(dt, 0.1)))
        var level = spools[cue] ?? 0
        if pressed && enabled {
            level = min(1, level + step / Self.spoolUp)
        } else {
            level = max(0, level - step / Self.spoolDown)
        }
        spools[cue] = level

        guard level > 0 else {
            if voice.isPlaying { voice.stop() }
            return
        }
        guard let buffer = buffers[cue] else { return }
        voice.position = AVAudio3DPoint(x: positionX, y: 0, z: -1)
        // The curve is deliberately steep at the bottom: a tap has to make a
        // noise on the frame it happens, or the pad reads as dead. The last
        // two thirds of the swell are the part you only hear on a long burn.
        // Set ahead of `play()`, never after: a fresh node sits at full volume
        // and the render thread can pull a quantum before the assignment
        // lands, which is a bang on the very first press.
        voice.volume = Self.loopPeakVolume * pow(level, 0.45) * Float(masterVolume * engineVolume)
        loopSpeeds[cue]?.rate = Self.loopBaseRate + Self.loopRateClimb * level
        if !voice.isPlaying {
            SpatialAudioCenter.shared.ensureRunning()
            voice.scheduleBuffer(buffer, at: nil, options: [.loops, .interrupts])
            voice.play()
        }
    }

    func stopEverything() {
        for voice in voices { voice.stop() }
        for voice in loops.values { voice.stop() }
        spools.removeAll()
    }

    /// Blip the two-stroke engine to test the volume mix and braap.
    func testTwoStrokeBraap() {
        guard enabled else { return }
        SpatialAudioCenter.shared.ensureRunning()
        driveLoop(.thrusterCyan, pressed: true, positionX: 0, dt: 0.1)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            self.driveLoop(.thrusterCyan, pressed: false, positionX: 0, dt: 0.1)
        }
    }

    /// Seconds from the pad going down to the engine sitting at full song.
    /// Snappy 2-stroke throttle response instead of slow hissing spool.
    private static let spoolUp: Float = 0.16
    /// Seconds from full song to silence once released. Sharp, clean cut-off.
    private static let spoolDown: Float = 0.12
    private static let loopPeakVolume: Float = 0.85
    /// Rev climb through the 2-stroke powerband.
    private static let loopBaseRate: Float = 0.85
    private static let loopRateClimb: Float = 0.85

    /// Generates a rich, raspy 2-stroke motocross engine loop with expansion chamber resonance.
    private static func generateTwoStrokeEngineBuffer(into format: AVAudioFormat, seconds: Double = 1.6) -> AVAudioPCMBuffer? {
        let rate = format.sampleRate
        let frameCount = AVAudioFrameCount(rate * seconds)
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = frameCount

        let f0 = 74.0 // 2-stroke cylinder firing fundamental (~4440 RPM base pulse)
        let twoPi = 2.0 * Double.pi
        let fadeFrames = Int(rate * 0.04)

        for i in 0 ..< Int(frameCount) {
            let t = Double(i) / rate
            let cyclePhase = (t * f0).truncatingRemainder(dividingBy: 1.0)
            
            // 2-stroke expansion chamber combustion pulse (sawtooth with exponential decay)
            var pulse = 0.0
            for h in 1 ... 18 {
                let freq = Double(h) * f0
                // Resonant peak around 850 Hz (expansion chamber tuned pipe)
                let resonanceDist = abs(freq - 850.0) / 320.0
                let pipeResonance = 1.0 + 2.8 / (1.0 + resonanceDist * resonanceDist)
                let weight = (1.0 / pow(Double(h), 0.72)) * pipeResonance
                pulse += sin(twoPi * freq * t) * weight
            }

            // Cylinder combustion rasp & stroke-to-stroke flutter
            let strokeFlutter = sin(twoPi * (f0 * 0.5) * t) * 0.22
            let metallicRasp = (sin(twoPi * 1850.0 * t) * exp(-cyclePhase * 12.0)) * 0.35
            
            var sampleVal = (pulse * 0.38 + strokeFlutter + metallicRasp)
            // Soft clipping (tanh saturation for authentic gritty 2-stroke bite)
            sampleVal = tanh(sampleVal * 1.45) * 0.65

            samples[i] = Float(sampleVal)
        }

        // Seamless equal-power loop crossfade
        for i in 0 ..< fadeFrames {
            let progress = Float(i) / Float(fadeFrames)
            let fadeIn = sin(progress * .pi * 0.5)
            let fadeOut = cos(progress * .pi * 0.5)
            let tailIndex = Int(frameCount) - fadeFrames + i
            let blended = samples[i] * fadeIn + samples[tailIndex] * fadeOut
            samples[i] = blended
        }

        return buffer
    }

    private static let loopSeconds = 2.0
    private static let loopFadeSeconds = 0.03

    /// Decode a bundled clip, convert it to the engine's format, and drop the
    /// silence in front of it. Every one of these files starts with about four
    /// tenths of a second of nothing, and a sound effect that arrives four
    /// tenths of a second after the thing it describes reads as a bug.
    private static func load(
        _ name: String,
        into format: AVAudioFormat,
        looping: Bool = false
    ) -> AVAudioPCMBuffer? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "mp3"),
              let file = try? AVAudioFile(forReading: url) else { return nil }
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
        let trimmed = trimmingLeadIn(converted)
        return looping ? sustainWindow(trimmed) : trimmed
    }

    /// Cut a held clip down to a single loopable second. These recordings have
    /// a shape of their own -- attack, body, then a long fade -- and looping
    /// the whole of one replays that arc on a fixed cycle, which is the part
    /// that still reads as a clip however the envelope is driven. A second of
    /// the steadiest stretch has no arc left to hear.
    ///
    /// The window is found rather than dialled in. The two thrusters settle at
    /// different times, and an offset measured off the files as they are today
    /// would be wrong the moment either one is re-recorded.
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
        // Reserve the crossfade's worth of bins past the window as well: the
        // seam reads samples from beyond the body, so a window allowed to end
        // on the last bin would read off the end of the buffer.
        let tail = (fade + bin - 1) / bin
        guard span > 0, energy.count > span + tail else { return buffer }

        // Only bins carrying real signal are eligible, which is what keeps the
        // search out of the silent lead-in and the fade -- both are flat, and
        // both would otherwise win outright.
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
        // The seam is already continuous -- the sample that opens the loop is
        // the one that followed its last -- so the fade is only there to stop
        // the waveform kinking. Equal power (a^2 + b^2 = 1) rather than a
        // straight blend, or the level dips through the middle of it.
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
        // Back off a couple of milliseconds so the attack is not clipped.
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
