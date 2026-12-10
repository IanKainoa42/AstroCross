import Foundation

/// The last thing the frame said, waiting for the audio queue to hear it.
///
/// A held sound (an engine loop) is told its volume, pitch and place every
/// frame. Asked straight on the main thread, each of those is a lock on the
/// audio graph, and whenever the audio queue was inside `play()` (about
/// 20 ms, a handful at the green) the frame waited behind it: build 150's
/// host log has the whole start in one `HITCH 82-128 MS IN thrusters`. Here the
/// frame only drops the newest values in a box and, if nobody is already on
/// the way, queues ONE drain; a hundred frames of asks while the queue is
/// busy collapse into a single call with the latest values.
public final class CoalescedAudioCall<Value>: @unchecked Sendable {
    private let queue: AudioQueue
    private let apply: @Sendable (Value) -> Void
    private let lock = NSLock()
    private var latest: Value?
    private var drainQueued = false

    /// `apply` runs on the audio queue, with the newest value, never on the caller.
    public init(queue: AudioQueue, apply: @escaping @Sendable (Value) -> Void) {
        self.queue = queue
        self.apply = apply
    }

    /// Replaces whatever was waiting and returns at once. Never touches the
    /// audio system. False if the queue was full and nothing is on the way
    /// (the next post tries again).
    @discardableResult
    public func post(_ value: Value) -> Bool {
        lock.lock()
        latest = value
        if drainQueued { lock.unlock(); return true }
        drainQueued = true
        lock.unlock()
        let queued = queue.submit { [self] in drain() }
        if !queued {
            lock.lock(); drainQueued = false; lock.unlock()
        }
        return queued
    }

    private func drain() {
        lock.lock()
        let value = latest
        latest = nil
        drainQueued = false
        lock.unlock()
        if let value { apply(value) }
    }

    /// Whether a value is waiting for the queue. For tests.
    public var isPending: Bool {
        lock.lock(); defer { lock.unlock() }
        return latest != nil
    }
}

/// A yes/no the main thread can read without waiting on anyone: whether the
/// audio engine is up. `AVAudioEngine.isRunning` takes the engine's own lock,
/// which the audio queue holds while it plays a node, so the frame reads this
/// copy instead and the queue (and the engine's starter) keep it current.
public final class AudioStateFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag: Bool

    public init(_ initial: Bool = false) { flag = initial }

    public var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return flag }
        set { lock.lock(); flag = newValue; lock.unlock() }
    }
}
