import Foundation

/// What History's rows lead to. Foundation-only, for the unit tests.
enum HistoryLogic {
    /// `rows` newest first; `place`: where reading the novel goes on, as far as this device knows.
    static func resume(_ row: HistoryGroup, in rows: [HistoryGroup], place: String?) -> String? {
        let newest = rows.first { $0.novelId == row.novelId }?.id == row.id
        return newest ? place ?? row.lastChapterId : row.lastChapterId
    }
}
