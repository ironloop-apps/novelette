import Foundation

/// One thing that happens, as numbers, so an order of events can be shortened and played again.
struct Step: Codable, Hashable {
    var op: Int
    /// 0: the iPhone, 1: the iPad.
    var dev = 0
    var a = 0
    var b = 0
}

struct Situation: Codable, Hashable {
    var area: Int
    /// How it starts. 0 is the plainest choice everywhere.
    var setup: [Int]
    var steps: [Step]
}

/// A rule that didn't hold.
struct Broken: Codable {
    let key: String, rule: String, expected: String, got: String
    /// The step after which it showed: -1 before the first, the number of steps when it did at the end.
    let step: Int
}

/// Everything one situation is played on: simulated clock, deterministic ids, two devices' clock skews,
/// and the trace of broken rules.
@MainActor
final class Stage {
    static let zones: [TimeZone] = ["Asia/Kolkata", "Europe/London", "America/New_York", "Australia/Lord_Howe"]
        .compactMap { TimeZone(identifier: $0) }
    static let zoneNames = ["India", "London", "New York", "Lord Howe Island"]
    static let deviceNames = ["iPhone", "iPad"]

    /// Per-process scratch directory inside --out DIR for areas that touch OfflineStore on disk.
    static var scratchRoot = URL(fileURLWithPath: "/nonexistent")

    var seconds: TimeInterval = 0
    var skews: [TimeInterval] = [0, 0]
    var calendar: Calendar = zoned(.gmt)
    var ids = Dice(seed: 1)
    var zone = 0

    let tells: Bool
    private(set) var lines: [String] = []
    var broken: [String: Broken] = [:]
    var step = 0

    init(tells: Bool) { self.tells = tells }

    nonisolated static func zoned(_ zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }

    func begin(zone: Int, day: (Int, Int, Int), minute: Int, skew: TimeInterval, seed: UInt64) {
        let z = Self.zones.isEmpty ? TimeZone.gmt : Self.zones[zone % Self.zones.count]
        self.zone = zone % max(1, Self.zones.count)
        calendar = Self.zoned(z)
        TimeZone.ReferenceType.default = z
        let comps = DateComponents(year: day.0, month: day.1, day: day.2, hour: minute / 60, minute: minute % 60)
        seconds = calendar.date(from: comps)?.timeIntervalSince1970 ?? 1_800_000_000
        ids = Dice(seed: seed)
        skews = [0, skew]
    }

    var serverNow: Date { Date(timeIntervalSince1970: seconds) }
    /// Never the same millisecond on both: a note is known by when it was written.
    func now(for dev: Int) -> Date { Date(timeIntervalSince1970: seconds + skews[dev] + (dev == 1 ? 0.137 : 0)) }

    func nextUUID() -> UUID {
        let a = ids.next(), b = ids.next()
        func byte(_ v: UInt64, _ i: UInt64) -> UInt8 { UInt8(truncatingIfNeeded: v >> (i * 8)) }
        // Variant 1, version 4 bits so UUID strings match standard UUID formatting everywhere.
        return UUID(uuid: (
            byte(a, 0), byte(a, 1), byte(a, 2), byte(a, 3),
            byte(a, 4), byte(a, 5), (byte(a, 6) & 0x0F) | 0x40, byte(a, 7),
            (byte(b, 0) & 0x3F) | 0x80, byte(b, 1), byte(b, 2), byte(b, 3),
            byte(b, 4), byte(b, 5), byte(b, 6), byte(b, 7)
        ))
    }

    // MARK: Telling

    func say(_ dev: Int? = nil, _ text: @autoclosure () -> String) {
        guard tells else { return }
        let prefix = dev.map { Self.deviceNames[$0] + ": " } ?? ""
        lines.append("\(Self.clock(serverNow, calendar: calendar))  \(prefix)\(text())")
    }

    func check(_ key: String, _ ok: Bool, _ rule: @autoclosure () -> String, expected: @autoclosure () -> String, got: @autoclosure () -> String) {
        guard !ok, broken[key] == nil else { return }
        broken[key] = Broken(key: key, rule: rule(), expected: expected(), got: got(), step: step)
    }

    static func clock(_ d: Date, calendar: Calendar = zoned(.gmt)) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: d)
        func two(_ n: Int?) -> String { let v = n ?? 0; return v < 10 ? "0\(v)" : "\(v)" }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let days = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let wd = days[max(0, min(6, (c.weekday ?? 1) - 1))]
        let mo = months[max(0, min(11, (c.month ?? 1) - 1))]
        return "\(wd) \(c.day ?? 1) \(mo) \(c.year ?? 2027) \(two(c.hour)):\(two(c.minute))"
    }

    static func day(_ d: Date, calendar: Calendar) -> String { String(clock(d, calendar: calendar).dropLast(6)) }
    static func time(_ d: Date, calendar: Calendar) -> String { String(clock(d, calendar: calendar).suffix(5)) }

    // MARK: Time and zones

    static let waits: [(TimeInterval, String)] = [
        (30, "30 seconds pass"),
        (120, "2 minutes pass"),
        (600, "10 minutes pass"),
        (3600, "An hour passes"),
        (6 * 3600, "6 hours pass"),
        (86_400, "A day passes"),
        (3 * 86_400, "3 days pass"),
        (8 * 86_400, "8 days pass"),
    ]

    func pass(_ delta: TimeInterval) { seconds += delta }

    func travel(to z: Int) {
        guard !Self.zones.isEmpty else { return }
        let idx = z % Self.zones.count
        zone = idx
        let tz = Self.zones[idx]
        calendar = Self.zoned(tz)
        TimeZone.ReferenceType.default = tz
        say(nil, "You are in \(Self.zoneNames[idx]) now (both devices follow)")
    }

    // MARK: Ending both ways

    private struct Moment {
        let seconds: TimeInterval, skews: [TimeInterval], calendar: Calendar, ids: Dice, zone: Int, lines: [String]
    }

    private func moment() -> Moment {
        Moment(seconds: seconds, skews: skews, calendar: calendar, ids: ids, zone: zone, lines: lines)
    }

    private func back(to m: Moment) {
        seconds = m.seconds
        skews = m.skews
        calendar = m.calendar
        TimeZone.ReferenceType.default = m.calendar.timeZone
        ids = m.ids
        zone = m.zone
        lines = m.lines
    }

    func endBothWays(_ area: any Area) async -> (ends: [[String: String]], broken: [String: Broken], lines: [String]) {
        let start = moment(), areaSnap = area.snapshot()
        var ends: [[String: String]] = [], told: [String] = []
        for way in [false, true] {
            let before = Set(broken.keys)
            if way {
                back(to: start)
                area.restore(areaSnap)
            }
            say(nil, "Later both devices sync, \(way ? "the iPad" : "the iPhone") first")
            await area.finish(padFirst: way)
            ends.append(area.checkEnd())
            if !way || !Set(broken.keys).subtracting(before).isEmpty { told = lines }
        }
        area.cleanup()
        return (ends, broken, told)
    }
}

/// Something you can do, and how often it comes up.
struct Op {
    let name: String, weight: Int
    var a = 1, b = 1
    var kind = ""
    var choosesFirst = false
}

@MainActor
protocol Area: AnyObject {
    static var title: String { get }
    static var setup: [Int] { get }
    static var ops: [Op] { get }
    init()
    func play(_ s: Situation, on stage: Stage) async
    func finish(padFirst: Bool) async
    func checkEnd() -> [String: String]
    func snapshot() -> Any
    func restore(_ snap: Any)
    func cleanup()
}

extension Area {
    func cleanup() {}
}
