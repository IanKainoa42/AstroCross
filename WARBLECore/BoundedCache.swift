import Foundation

/// A small dictionary that drops the oldest entries when it is full.
/// Image caches for skies and star fields use this so a lobby prewarm of
/// every online track is still there at GO, and a long series cannot pile
/// a new bitmap per race.
public struct BoundedCache<Key: Hashable, Value> {
    public let maximum: Int
    private var items: [Key: Value] = [:]
    private var order: [Key] = []

    public init(maximum: Int) {
        self.maximum = max(1, maximum)
    }

    public var count: Int { items.count }

    public subscript(key: Key) -> Value? {
        get { items[key] }
        set {
            if let newValue {
                set(newValue, for: key)
            } else {
                remove(key)
            }
        }
    }

    public mutating func set(_ value: Value, for key: Key) {
        if items[key] != nil {
            order.removeAll { $0 == key }
        }
        items[key] = value
        order.append(key)
        while items.count > maximum, let old = order.first {
            remove(old)
        }
    }

    public mutating func remove(_ key: Key) {
        items[key] = nil
        order.removeAll { $0 == key }
    }

    public mutating func removeAll() {
        items.removeAll()
        order.removeAll()
    }

    /// Width and height snapped to `step` points, so a lobby prewarm and
    /// the race view (HUD insets a little) still share a key.
    public static func snapped(_ size: CGSize, step: Int = 64) -> (width: Int, height: Int) {
        let step = max(1, step)
        func snap(_ value: CGFloat) -> Int {
            max(step, (Int(value.rounded(.down)) / step) * step)
        }
        return (snap(size.width), snap(size.height))
    }
}
