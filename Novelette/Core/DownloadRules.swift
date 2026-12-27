import Foundation

/// What is said about downloads, and the choices there are.
enum DownloadRules {
    /// iOS gives an app that was left about half a minute.
    static let stay = "Keep Novelette open until it's done."
    /// Before a large one.
    static let takesTime = "They download one after another. Keep Novelette open and the screen on until it's done: iOS stops them soon after you leave, and they go on when you are back."
    /// More than this at once asks first.
    static let askAbove = 100

    static func said(_ queued: Int) -> String {
        queued == 0 ? "Nothing new to download" : "\(queued) \(queued == 1 ? "chapter" : "chapters") queued. \(stay)"
    }

    static func saidBook(_ title: String) -> String { "“\(title)” is on its way. \(stay)" }

    // MARK: Keep Next on This Device

    static let keptDefault = 5
    static let keptChoices = [3, 5, 10, 20]
    /// What was chosen here; anything else counts as not chosen.
    static func kept(_ saved: Int?) -> Int { saved.flatMap { keptChoices.contains($0) ? $0 : nil } ?? keptDefault }

    /// How many chapters keeping the next `new` of these novels comes to at most, where the next `old` were
    /// kept before. `unread`: of each, nil where it isn't known.
    static func kept(next new: Int, before old: Int, unread: [Int?]) -> Int {
        var sum = 0
        for left in unread {
            let most = max(0, left ?? new)
            sum += max(0, min(new, most) - min(old, most))
        }
        return sum
    }
}

/// How far a queue is, counted from when it was last empty: what is added on the way makes it longer,
/// what is taken out shorter. A chapter that failed has had its turn.
struct DownloadCount: Equatable {
    private(set) var total = 0

    /// `pending`: how many there were still to come before these.
    mutating func added(_ new: Int, pending: Int) { total = (pending == 0 ? 0 : max(total, pending)) + new }
    mutating func removed(_ gone: Int) { total = max(0, total - gone) }

    /// The one whose turn it is, of how many; nil with none to come.
    func place(pending: Int) -> (at: Int, of: Int)? {
        guard pending > 0 else { return nil }
        // Restored at launch, only what is left of it is known.
        let all = max(total, pending)
        return (all - pending + 1, all)
    }
}

/// The pill in the Library while something is on its way.
struct DownloadPill: Equatable {
    var text: String
    var symbol = "arrow.down.circle"
    var spoken: String

    init?(place: (at: Int, of: Int)?, waiting: Bool, books: Int) {
        guard place != nil || books > 0 else { return nil }
        if let place, waiting {
            text = "\(place.of - place.at + 1) waiting"
            symbol = "wifi.slash"
            spoken = "\(place.of - place.at + 1) downloads waiting for a connection"
        } else if let place {
            text = "\(place.at) of \(place.of)"
            spoken = "Downloading chapter \(place.at) of \(place.of)"
        } else {
            text = books == 1 ? "1 book" : "\(books) books"
            spoken = "Downloading \(text)"
        }
    }
}
