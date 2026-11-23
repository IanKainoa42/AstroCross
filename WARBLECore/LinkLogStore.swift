import Foundation

/// One matchmaking attempt or accepted invite, plus the lines written
/// during it. Sign-in notes that happen before the first match ride along
/// on that first session rather than becoming a session of their own.
public struct LinkLogSession: Codable, Equatable, Sendable {
    public var startedAt: Date
    public var version: String
    public var build: String
    public var wire: Int
    public var role: String
    public var opponent: String
    public var lines: [String]
    /// False until `beginSession` stamps this as a real match, so pre-match
    /// Game Center notes are not archived as an empty leftover session.
    public var isMatch: Bool

    public init(
        startedAt: Date = Date(timeIntervalSince1970: 0),
        version: String = "",
        build: String = "",
        wire: Int = 0,
        role: String = "",
        opponent: String = "",
        lines: [String] = [],
        isMatch: Bool = false
    ) {
        self.startedAt = startedAt
        self.version = version
        self.build = build
        self.wire = wire
        self.role = role
        self.opponent = opponent
        self.lines = lines
        self.isMatch = isMatch
    }

    public func headerLines(dateFormatter: DateFormatter) -> [String] {
        let time = dateFormatter.string(from: startedAt)
        var meta = ["APP \(version) (\(build))", "WIRE \(wire)"]
        if !role.isEmpty { meta.append(role) }
        if !opponent.isEmpty { meta.append("vs \(opponent)") }
        return [
            "======== SESSION \(time) ========",
            meta.joined(separator: " · "),
        ]
    }
}

/// Rolling on-device link log: the last few sessions, written to disk so a
/// new invite — or an app relaunch after talking between races — does not
/// throw away the host log the pilot still needs to send.
public struct LinkLogStore: Codable, Equatable, Sendable {
    public static let maxSessions = 3
    public static let maxBytes = 256 * 1024
    public static let maxLinesPerSession = 250

    /// Completed sessions, oldest first. `current` is retained in addition;
    /// together they never exceed `maxSessions`.
    public var past: [LinkLogSession]
    public var current: LinkLogSession

    public init(past: [LinkLogSession] = [], current: LinkLogSession = LinkLogSession()) {
        self.past = past
        self.current = current
    }

    public static var defaultURL: URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return root
            .appendingPathComponent("AstroCross", isDirectory: true)
            .appendingPathComponent("link-log.json")
    }

    public static func makeDateFormatter(timeZone: TimeZone = .current) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }

    /// Starts a new match session. An already-started session with lines is
    /// archived first; a not-yet-started current keeps its sign-in lines
    /// and just receives the header.
    public mutating func beginSession(
        at date: Date,
        version: String,
        build: String,
        wire: Int,
        role: String,
        opponent: String,
        maxSessions: Int = Self.maxSessions,
        maxBytes: Int = Self.maxBytes
    ) {
        if current.isMatch {
            if !current.lines.isEmpty { past.append(current) }
            current = LinkLogSession(
                startedAt: date,
                version: version,
                build: build,
                wire: wire,
                role: role,
                opponent: opponent,
                isMatch: true
            )
        } else {
            current.startedAt = date
            current.version = version
            current.build = build
            current.wire = wire
            current.role = role
            current.opponent = opponent
            current.isMatch = true
        }
        trim(maxSessions: maxSessions, maxBytes: maxBytes)
    }

    public mutating func append(
        _ line: String,
        maxLines: Int = Self.maxLinesPerSession,
        maxSessions: Int = Self.maxSessions,
        maxBytes: Int = Self.maxBytes
    ) {
        current.lines.append(line)
        if current.lines.count > maxLines {
            current.lines.removeFirst(current.lines.count - maxLines)
        }
        trim(maxSessions: maxSessions, maxBytes: maxBytes)
    }

    public mutating func updateSession(role: String? = nil, opponent: String? = nil) {
        if let role, !role.isEmpty { current.role = role }
        if let opponent, !opponent.isEmpty { current.opponent = opponent }
    }

    public mutating func trim(
        maxSessions: Int = Self.maxSessions,
        maxBytes: Int = Self.maxBytes
    ) {
        while past.count + (hasContent ? 1 : 0) > maxSessions, !past.isEmpty {
            past.removeFirst()
        }
        while encodedByteCount() > maxBytes, !past.isEmpty {
            past.removeFirst()
        }
        while encodedByteCount() > maxBytes, !current.lines.isEmpty {
            current.lines.removeFirst()
        }
    }

    /// On-screen log: oldest session first, each with a header, so the view
    /// can still scroll to the newest line at the bottom.
    public func chronologicalLines(dateFormatter: DateFormatter = makeDateFormatter()) -> [String] {
        retainedSessions().flatMap { session in
            var lines = session.headerLines(dateFormatter: dateFormatter)
            lines.append("")
            lines += session.lines
            if !session.lines.isEmpty { lines.append("") }
            return lines
        }
    }

    /// Share/copy body: retained sessions, newest first, each with a header.
    public func exportSessionsNewestFirst(dateFormatter: DateFormatter = makeDateFormatter()) -> String {
        retainedSessions().reversed().flatMap { session in
            var lines = session.headerLines(dateFormatter: dateFormatter)
            lines.append("")
            lines += session.lines.isEmpty ? ["(nothing yet)"] : session.lines
            lines.append("")
            return lines
        }.joined(separator: "\n")
    }

    public var hasContent: Bool {
        current.isMatch || !current.lines.isEmpty || !past.isEmpty
    }

    public static func load(from url: URL) -> LinkLogStore {
        guard let data = try? Data(contentsOf: url),
              let store = try? decoder.decode(LinkLogStore.self, from: data)
        else { return LinkLogStore() }
        return store
    }

    public func save(to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.encoder.encode(self).write(to: url, options: .atomic)
    }

    // MARK: - Private

    private func retainedSessions() -> [LinkLogSession] {
        var sessions = past
        if current.isMatch || !current.lines.isEmpty { sessions.append(current) }
        return sessions
    }

    private func encodedByteCount() -> Int {
        (try? Self.encoder.encode(self).count) ?? 0
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
