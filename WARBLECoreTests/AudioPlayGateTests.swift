import Foundation
import Testing

/// Guards the recurring AVAudioPlayerNode crash (build 18 and 126):
/// `play()` in the background while the engine still reports running.
/// Every no-argument `.play()` on a player node must go through
/// `SpatialAudioCenter.enqueue` (or the tone's queue block beside it): they run
/// on the audio queue, which refuses when the app is inactive and the engine
/// has been stopped.
@Suite("Audio play gate")
struct AudioPlayGateTests {
    @Test func everyPlayerNodePlayGoesThroughTheAppActiveGate() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let warble = root.appending(path: "WARBLE")
        let files = try FileManager.default.contentsOfDirectory(
            at: warble,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ).filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path }
        #expect(!files.isEmpty, "expected WARBLE app sources next to WARBLECoreTests")

        let call = try NSRegularExpression(pattern: #"\b([A-Za-z_][A-Za-z0-9_]*)\.play\(\)"#)
        var offenders: [String] = []

        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
            let allowedFile = file.lastPathComponent == "SpatialAudioCenter.swift"
            for (index, raw) in lines.enumerated() {
                let line = String(raw)
                let stripped = Self.strippingComment(line)
                let range = NSRange(stripped.startIndex..., in: stripped)
                let matches = call.matches(in: stripped, range: range)
                for match in matches {
                    guard let nameRange = Range(match.range(at: 1), in: stripped) else { continue }
                    let receiver = String(stripped[nameRange])
                    // SoundBank.play(_:positionX:volume:) and SpatialAudioCenter.play(frequency:)
                    // take arguments, so they do not match this pattern. A no-arg
                    // `.play()` is AVAudioPlayerNode.start.
                    if allowedFile, receiver == "node" {
                        continue
                    }
                    offenders.append("\(file.lastPathComponent):\(index + 1): \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }

        #expect(offenders.isEmpty, """
            AVAudioPlayerNode.play() must go through SpatialAudioCenter.enqueue, \
            which is gated on the app being active. Offending call sites:
            \(offenders.joined(separator: "\n"))
            """)
    }

    private static func strippingComment(_ line: String) -> String {
        if let range = line.range(of: "//") {
            return String(line[..<range.lowerBound])
        }
        return line
    }
}
