import AVFAudio
import WARBLECore
#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class SpatialAudioCenter {
    static let shared = SpatialAudioCenter()

    private let engine = AVAudioEngine()
    private let environment = AVAudioEnvironmentNode()
    private let player = AVAudioPlayerNode()
    private let sampleRate = 44_100.0
    /// When false, no player node may be started. Under the `.ambient`
    /// session the engine can still report `isRunning` in the background,
    /// but `AVAudioPlayerNode.play()` raises an NSException (build 18 and
    /// build 126: Role Background, `playAndReturnError:`).
    private(set) var isAppActive = true
    /// Delay before tearing the engine down on resign. A Game Center banner
    /// or Control Center glance is shorter than this; a real backgrounding
    /// still stops the engine so a later `play()` cannot fire under `.ambient`.
    static let resignStopDelay: TimeInterval = 3
    private var resignStopTask: Task<Void, Never>?
    /// Every player-node call (play, schedule, stop, the tone's buffer) runs
    /// here, never on the main thread: the frame asks and moves on. The
    /// `SlowCall` marks stay on the asking side, so an enqueue that ever
    /// holds the frame is still named in the log.
    let audioQueue = AudioQueue(label: "warble.audio.play")
    /// Whether the engine is up, as the audio queue and the engine's starter
    /// last saw it. The frame reads this, never `engine.isRunning`: that
    /// takes the engine's lock, which the audio queue holds for the ~20 ms
    /// of every `play()` (build 150 host: 82-128 ms in `thrusters` at the
    /// green, 29-51 ms in `tone` at the first cue).
    let engineUp = AudioStateFlag(false)

    private init() {
        #if os(iOS)
        isAppActive = UIApplication.shared.applicationState == .active
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
        if isAppActive {
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        #endif
        engine.attach(environment)
        engine.attach(player)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return }
        engine.connect(player, to: environment, format: format)
        engine.attach(slowFilter)
        engine.connect(environment, to: slowFilter, format: nil)
        engine.connect(slowFilter, to: engine.mainMixerNode, format: nil)
        if let band = slowFilter.bands.first {
            band.filterType = .lowPass
            band.frequency = Self.openCutoff
            band.bypass = false
        }
        environment.listenerPosition = AVAudio3DPoint(x: 0, y: 0, z: 0)
        environment.distanceAttenuationParameters.referenceDistance = 1
        player.renderingAlgorithm = .HRTF
        audioQueue.setOpen(isAppActive)
        if isAppActive { try? engine.start() }
        engineUp.value = engine.isRunning
        #if os(iOS)
        // An interruption (a notification sound, a call) stops the engine and
        // leaves it stopped. Start it again when the interruption ends rather
        // than on the next cue — but only if the app is in the foreground.
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            MainActor.assumeIsolated {
                self?.resumeIfActive()
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.setAppActive(false) }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.setAppActive(true) }
        }
        #endif
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeIfActive() }
        }
    }

    /// Scene phase and application notifications both end up here so a race
    /// that keeps ticking in the background cannot start a player node.
    /// Gameplay and netcode are not paused by this.
    func setAppActive(_ active: Bool) {
        if isAppActive == active { return }
        isAppActive = active
        // The gate shuts at once, on this thread: a cue already waiting on
        // the audio queue finds it closed instead of playing into a stopped
        // engine.
        audioQueue.setOpen(active)
        if active {
            resignStopTask?.cancel()
            resignStopTask = nil
            resumeIfActive()
        } else {
            // Block play() immediately (isAppActive is already false;
            // `start(_:)` and `ensureRunning()` no-op). Stop voices now so
            // nothing is mid-buffer, but leave the engine and session up
            // briefly so a Game Center banner does not pay `engine.stop()`
            // / `setActive(false)` on the race frame (build 127 mid-race
            // INACTIVE). After `resignStopDelay` the engine still comes
            // down, which is the #48 background crash fix.
            SoundBank.shared.stopEverything()
            nonisolated(unsafe) let player = self.player
            audioQueue.submitAlways { player.stop() }
            resignStopTask?.cancel()
            resignStopTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Self.resignStopDelay))
                guard let self, !Task.isCancelled, !self.isAppActive else { return }
                // In line behind any cue still waiting, off the main thread.
                nonisolated(unsafe) let engine = self.engine
                let queue = self.audioQueue
                let up = self.engineUp
                queue.submitAlways {
                    guard !queue.isOpen else { return }
                    if engine.isRunning { engine.stop() }
                    up.value = false
                    #if os(iOS)
                    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                    #endif
                }
            }
        }
    }

    /// The format everything on this graph speaks. Handed out so recorded
    /// clips can be converted to it once, at load, instead of per playback.
    var mixFormat: AVAudioFormat {
        AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)
            ?? engine.mainMixerNode.outputFormat(forBus: 0)
    }

    /// Whether a node on this graph may be told to play. `play()` on a node
    /// whose engine is stopped raises an Objective-C exception (a crash),
    /// and the engine is stopped for us by any audio interruption or
    /// configuration change -- a notification sound, a call, a route change.
    /// Also false when the app is not active: `isRunning` is not enough.
    @discardableResult
    func ensureRunning() -> Bool {
        guard isAppActive else { return false }
        if engineUp.value { return true }
        // Not on the frame: `engine.start()` took the main thread for 5.8 s
        // (build 136 host, 15:32:51, inside the scene push) while the route
        // was busy. The frame skips this cue and the next one finds it up.
        startEngineInBackground()
        return false
    }

    /// For setup, off the race frame, where the graph is about to be edited
    /// and a start must finish first.
    @discardableResult
    func ensureRunningNow() -> Bool {
        guard isAppActive else { return false }
        if !engine.isRunning { SlowCall.measure("engine.start") { try? engine.start() } }
        engineUp.value = engine.isRunning
        return engineUp.value
    }

    private let starter = BackgroundStarter(label: "warble.audio.engine-start")

    private func startEngineInBackground() {
        nonisolated(unsafe) let engine = self.engine
        let up = engineUp
        starter.request {
            try? engine.start()
            up.value = engine.isRunning
        }
    }

    /// The only place allowed to invoke `AVAudioPlayerNode.play()`, and it
    /// is never the main thread: the call is queued and returns at once.
    /// An ObjC exception catcher around `play()` was skipped: `playAndReturnError:`
    /// still raises `NSException` (not an `NSError`), and catching that can
    /// leave the engine in an undefined state. The app-active gate (checked
    /// again on the queue, where a resign may have landed since the ask) plus
    /// stopping the engine in the background is the fix.
    ///
    /// Schedules `buffers` on `node` in order, then plays it if it is idle.
    /// `onlyIfIdle` is for loops: a node already playing is left alone, and
    /// a second ask while the first is still queued does nothing.
    /// Returns false when the call was not queued (app inactive, engine down,
    /// or the queue is full); it never waits for the audio system.
    @discardableResult
    func enqueue(
        _ node: AVAudioPlayerNode,
        buffers: [(buffer: AVAudioPCMBuffer, options: AVAudioPlayerNodeBufferOptions)],
        onlyIfIdle: Bool = false,
        volume: Float? = nil,
        positionX: Float? = nil
    ) -> Bool {
        guard ensureRunning() else { return false }
        nonisolated(unsafe) let node = node
        nonisolated(unsafe) let engine = self.engine
        nonisolated(unsafe) let buffers = buffers
        let queue = audioQueue
        let starter = self.starter
        let up = engineUp
        return SlowCall.measure("player.play") {
            queue.submit {
                guard queue.isOpen else { return }
                if onlyIfIdle, node.isPlaying { return }
                if let volume { node.volume = volume }
                if let positionX { node.position = AVAudio3DPoint(x: positionX, y: 0, z: -1) }
                for item in buffers { node.scheduleBuffer(item.buffer, at: nil, options: item.options) }
                guard engine.isRunning else {
                    up.value = false
                    starter.request { try? engine.start(); up.value = engine.isRunning }
                    return
                }
                if !node.isPlaying { node.play() }
            }
        }
    }

    /// Stops voices in line with the cues already asked for.
    func stop(_ nodes: [AVAudioPlayerNode]) {
        nonisolated(unsafe) let nodes = nodes
        audioQueue.submitAlways { for node in nodes { node.stop() } }
    }

    /// Another player node on the same environment, so a caller can hold its
    /// own voice rather than fighting for the shared one.
    func makeVoice(format: AVAudioFormat) -> AVAudioPlayerNode {
        let voice = AVAudioPlayerNode()
        engine.attach(voice)
        engine.connect(voice, to: environment, format: format)
        voice.renderingAlgorithm = .HRTF
        _ = ensureRunningNow()
        return voice
    }

    /// A voice with a speed control ahead of the environment, so a held sound
    /// can climb while it plays. Varispeed moves rate and pitch together,
    /// which is what an engine spooling up actually does. The connection stays
    /// mono end to end because HRTF will not take anything else.
    /// Slow motion closes a low-pass over the whole mix: the world goes
    /// thick while the clock is down, and opens again on a sprint. Most of a
    /// race is slow, so it only takes the top off.
    private let slowFilter = AVAudioUnitEQ(numberOfBands: 1)
    private static let openCutoff: Float = 18_000
    private static let closedCutoff: Float = 5_500

    /// The low-pass follows the clock every frame; the frame only posts the
    /// number it wants, and the audio queue sets the band (an EQ band set on
    /// the frame takes the graph's lock like any other node call).
    private var postedCutoff = SpatialAudioCenter.openCutoff
    private lazy var cutoffCall: CoalescedAudioCall<Float> = {
        nonisolated(unsafe) let filter = slowFilter
        return CoalescedAudioCall(queue: audioQueue) { cutoff in
            guard let band = filter.bands.first, abs(band.frequency - cutoff) > 1 else { return }
            band.frequency = cutoff
        }
    }()

    func setSlowMotion(depth: Double) {
        let d = Float(min(1, max(0, depth)))
        let cutoff = Self.openCutoff * pow(Self.closedCutoff / Self.openCutoff, d)
        guard abs(postedCutoff - cutoff) > 1 else { return }
        postedCutoff = cutoff
        cutoffCall.post(cutoff)
    }

    /// A held loop whose every node touch happens on the audio queue.
    func makeLoopVoice(format: AVAudioFormat) -> LoopVoice {
        let (node, speed) = makePitchedVoice(format: format)
        return LoopVoice(node: node, speed: speed, engine: engine, queue: audioQueue, engineUp: engineUp)
    }

    func makePitchedVoice(format: AVAudioFormat) -> (AVAudioPlayerNode, AVAudioUnitVarispeed) {
        let voice = AVAudioPlayerNode()
        let speed = AVAudioUnitVarispeed()
        engine.attach(voice)
        engine.attach(speed)
        engine.connect(voice, to: speed, format: format)
        engine.connect(speed, to: environment, format: format)
        voice.renderingAlgorithm = .HRTF
        _ = ensureRunningNow()
        return (voice, speed)
    }

    func play(frequency: Double, duration: Double, positionX: Float) {
        SlowCall.measure("tone") { playTone(frequency: frequency, duration: duration, positionX: positionX) }
    }

    /// The buffer is built, scheduled and played on the audio queue, not the
    /// frame; what the frame reads (the sound switches and volumes) is read
    /// here, once, and handed over.
    private func playTone(frequency: Double, duration: Double, positionX: Float) {
        guard SoundBank.shared.enabled else { return }
        guard ensureRunning() else { return }
        let volume = Float(SoundBank.shared.masterVolume * SoundBank.shared.uiVolume)
        let sampleRate = self.sampleRate
        nonisolated(unsafe) let node = self.player
        nonisolated(unsafe) let engine = self.engine
        let queue = audioQueue
        let starter = self.starter
        let up = self.engineUp
        queue.submit {
            guard queue.isOpen,
                  let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return }
            let frameCount = AVAudioFrameCount(sampleRate * duration)
            guard frameCount > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
                  let samples = buffer.floatChannelData?[0] else { return }
            buffer.frameLength = frameCount
            for frame in 0..<Int(frameCount) {
                let progress = Double(frame) / Double(frameCount)
                let envelope = Float(sin(.pi * progress)) * 0.22
                samples[frame] = sin(Float(frame) * Float(2 * Double.pi * frequency / sampleRate)) * envelope
            }
            node.stop()
            node.volume = volume
            node.position = AVAudio3DPoint(x: positionX, y: 0, z: -1)
            node.scheduleBuffer(buffer, at: nil, options: .interrupts)
            guard engine.isRunning else {
                up.value = false
                starter.request { try? engine.start(); up.value = engine.isRunning }
                return
            }
            node.play()
        }
    }

    private func resumeIfActive() {
        guard isAppActive else { return }
        // Rare (activation, an interruption's end, a route change): the one
        // place the engine's own answer is read, because a stop the system
        // made on its own has not told the cached flag.
        engineUp.value = engine.isRunning
        #if os(iOS)
        SlowCall.measure("session.setActive") { try? AVAudioSession.sharedInstance().setActive(true) }
        #endif
        _ = ensureRunning()
    }
}
