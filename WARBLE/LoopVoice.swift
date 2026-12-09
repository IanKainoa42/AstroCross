import AVFAudio
import WARBLECore

/// A held, pitched loop (an engine layer). The frame only posts what it wants
/// (`Want`); every touch of the player node (its buffers, volume, place, the
/// varispeed's rate, whether it is playing) happens on the audio queue, in one
/// coalesced call. The frame never reads `isPlaying` or any other node
/// property: `armed` below says what was last handed over.
final class LoopVoice: @unchecked Sendable {
    struct Want {
        var buffer: AVAudioPCMBuffer?
        var volume: Float
        var rate: Float
        var positionX: Float
    }

    let node: AVAudioPlayerNode
    private let speed: AVAudioUnitVarispeed
    private let engineUp: AudioStateFlag
    private let queue: AudioQueue
    private let engine: AVAudioEngine
    private var call: CoalescedAudioCall<Want>?
    /// Audio queue only: the buffer last scheduled on the node.
    private var armed: ObjectIdentifier?
    /// Main thread only: the last thing asked for, so a stop can keep the rate.
    private var last = Want(buffer: nil, volume: 0, rate: 1, positionX: 0)

    init(node: AVAudioPlayerNode, speed: AVAudioUnitVarispeed, engine: AVAudioEngine, queue: AudioQueue, engineUp: AudioStateFlag) {
        self.node = node
        self.speed = speed
        self.engine = engine
        self.queue = queue
        self.engineUp = engineUp
        call = CoalescedAudioCall(queue: queue) { [unowned self] want in apply(want) }
    }

    /// Frame side: ask for this much of this loop. Returns at once.
    func drive(buffer: AVAudioPCMBuffer?, volume: Float, rate: Float, positionX: Float) {
        last = Want(buffer: buffer ?? last.buffer, volume: volume, rate: rate, positionX: positionX)
        call?.post(last)
    }

    /// Frame side: mute, keeping the loop where it is (never `stop()` on the frame).
    func mute() {
        guard last.volume != 0 else { return }
        last.volume = 0
        call?.post(last)
    }

    /// Audio queue.
    private func apply(_ want: Want) {
        guard queue.isOpen else { return }
        node.position = AVAudio3DPoint(x: want.positionX, y: 0, z: -1)
        node.volume = want.volume
        speed.rate = want.rate
        guard let buffer = want.buffer else { return }
        let running = engine.isRunning
        engineUp.value = running
        guard running else { armed = nil; return }
        // A stopped node (the engine went down and came back) has lost its
        // buffers: schedule again. A different take replaces the old one.
        if armed != ObjectIdentifier(buffer) || !node.isPlaying {
            node.scheduleBuffer(buffer, at: nil, options: [.loops, .interrupts])
            armed = ObjectIdentifier(buffer)
            if !node.isPlaying { node.play() }
        }
    }
}
