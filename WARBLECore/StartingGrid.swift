import Foundation

/// Who starts where. The engine places ships by slot, pole first; this says
/// which car takes each slot. A pure function of things every board at the
/// table already agrees on, so a guest builds the same grid as its host.
public enum StartingGrid {
    /// Car indices front to back: `order[0]` is on pole.
    ///
    /// - After any race on this field (a Grand Prix round, or the plain race
    ///   before): that race's order reversed, last place on pole and the
    ///   winner at the back (Ian, 2026-10-28), so whoever won has to come
    ///   through the field.
    /// - A lone pilot with a `form` (0 = has been winning everything, 1 =
    ///   has been finishing last): the pilot qualifies where their recent
    ///   races put them, and the rivals fill in around them fastest first,
    ///   the way a K1 grid is set from lap times.
    /// - Otherwise the grid as it always was: rivals in pace order ahead,
    ///   pilots behind them, the host last.
    public static func order(field: Int, pilots: Int, series: GrandPrix? = nil, form: Double? = nil) -> [Int] {
        let field = max(1, field)
        let people = max(1, min(field, pilots))
        if let series, series.cars == field, let last = series.lastRace, seats(last, field: field) {
            return last.reversed()
        }
        // Rivals are numbered fastest first (`TrackEngine.pace(forCar:)`).
        let rivals = Array(people ..< field)
        if people == 1, let form {
            let slot = Int((min(1, max(0, form)) * Double(field - 1)).rounded())
            var order = rivals
            order.insert(0, at: min(slot, order.count))
            return order
        }
        return rivals + (0 ..< people).reversed()
    }

    /// A lone pilot dropped into a random slot, rivals in pace order around
    /// them: the first race of a launch, before this sitting has any results
    /// to qualify from. `slot` 0 is pole.
    public static func order(field: Int, pilotSlot slot: Int) -> [Int] {
        var order = Array(1 ..< max(1, field))
        order.insert(0, at: min(max(0, slot), order.count))
        return order
    }

    /// Whether `order` can seat a field of `field`: every car once.
    static func seats(_ order: [Int], field: Int) -> Bool {
        order.count == field && Set(order) == Set(0 ..< field)
    }
}

/// How a pilot has been finishing lately, so their next grid can be set
/// from it. Each race is a share of the field beaten: 0 for a win, 1 for
/// last. Only the last few count, so a pilot who improves moves up quickly.
public struct PilotForm: Codable, Equatable, Sendable {
    public static let racesKept = 5

    public private(set) var recent: [Double]

    public init(recent: [Double] = []) {
        self.recent = Array(recent.suffix(Self.racesKept))
    }

    /// Nil until the pilot has raced a field.
    public var rating: Double? {
        recent.isEmpty ? nil : recent.reduce(0, +) / Double(recent.count)
    }

    /// Counts a finish. A time trial (a field of one) says nothing about a
    /// grid, so it is skipped.
    public mutating func record(place: Int, field: Int) {
        guard field > 1 else { return }
        let share = Double(min(field, max(1, place)) - 1) / Double(field - 1)
        recent.append(share)
        if recent.count > Self.racesKept { recent.removeFirst(recent.count - Self.racesKept) }
    }
}

/// The pilot's form, kept on this device between launches.
public final class PilotFormStore: @unchecked Sendable {
    public static let shared = PilotFormStore()

    private static let key = "AstroCross.PilotForm"
    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var form: PilotForm {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: Self.key),
              let form = try? JSONDecoder().decode(PilotForm.self, from: data) else { return PilotForm() }
        return form
    }

    public func record(place: Int, field: Int) {
        var form = self.form
        form.record(place: place, field: field)
        lock.lock()
        defer { lock.unlock() }
        if let data = try? JSONEncoder().encode(form) { defaults.set(data, forKey: Self.key) }
    }
}
