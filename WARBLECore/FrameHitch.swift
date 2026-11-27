import Foundation

/// Names a long frame so the next stall in a link log says which call ran long.
/// Threshold is high enough that ordinary 30–70 ms guest work is silent, but a
/// 200 ms hitch or a multi-second freeze is written once.
public enum FrameHitch: Sendable {
    public static let logThreshold: TimeInterval = 0.200

    public static func message(milliseconds: Int, location: String) -> String {
        "HITCH \(milliseconds) MS IN \(location)"
    }

    public static func betweenFramesMessage(milliseconds: Int) -> String {
        "HITCH \(milliseconds) MS BETWEEN FRAMES"
    }

    public static func shouldLog(duration: TimeInterval, threshold: TimeInterval = logThreshold) -> Bool {
        duration >= threshold
    }
}
