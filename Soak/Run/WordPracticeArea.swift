import Foundation
@testable import Novelette

/// Word practice across days, midnight, time zones, changed clocks, offline answers, and undo.
@MainActor
final class WordPracticeArea: Area {
    static let title = "Word practice"

    // Includes DST transitions and midnight crossings.
    static let startDays: [(Int, Int, Int)] = [
        (2027, 1, 11), (2027, 3, 28), (2027, 10, 31), (2027, 3, 14), (2027, 4, 4), (2026, 12, 31),
    ]
    static let startMinutes = [600, 1430, 5, 1410]
    static let skews: [TimeInterval] = [0, 5, -5, 90, -90]

    // zone, day, minute, iPad skew, initial word count
    static let setup = [4, startDays.count, startMinutes.count, skews.count, 3]

    enum Do: Int, CaseIterable {
        case answer, undo, sync, wait, travel, changeClock, restart, deleteWord, joinWords, toggleNet, checkLogic
    }

    static let ops: [Op] = Do.allCases.map { d in
        switch d {
        case .answer: Op(name: "answer", weight: 26, a: 4, b: 4, kind: "answer", choosesFirst: true)
        case .undo: Op(name: "undo", weight: 12, kind: "undo")
        case .sync: Op(name: "sync", weight: 18, a: 4, kind: "sync")
        case .wait: Op(name: "wait", weight: 16, a: waits.count)
        case .travel: Op(name: "travel", weight: 5, a: 4, kind: "zone")
        case .changeClock: Op(name: "changeClock", weight: 6, a: 5, kind: "clock")
        case .restart: Op(name: "restart", weight: 6, kind: "restart")
        case .deleteWord: Op(name: "deleteWord", weight: 3, a: 5, b: 2, kind: "delete")
        case .joinWords: Op(name: "joinWords", weight: 2, a: 5, kind: "join")
        case .toggleNet: Op(name: "toggleNet", weight: 5, a: 2, kind: "net")
        case .checkLogic: Op(name: "checkLogic", weight: 4)
        }
    }

    static let waits: [(TimeInterval, String)] = [
        (300, "5 minutes pass"),
        (540, "9 minutes pass"),
        (600, "10 minutes pass"),
        (3600, "An hour passes"),
        (6 * 3600, "6 hours pass"),
        (86_400, "A day passes"),
        (3 * 86_400, "3 days pass"),
        (15 * 86_400, "15 days pass"),
        (35 * 86_400, "35 days pass"),
    ]

    init() {}

    // MARK: Server Model

    private struct ServerWord {
        var card: PracticeCard
        var review: PracticeReview
        var deleted = false
        var joinedInto: String? = nil
    }

    private struct Server {
        var words: [String: ServerWord] = [:]
        var appliedAnswers: [String: PracticeCard] = [:]
        var lastUndo: (wordId: String, answer: PracticeAnswer, prev: PracticeReview)? = nil
        var down = false
        var withoutMeaning = 1
        var joinedPairs: [(from: String, into: String)] = []
        var deletedIds: [String] = []

        mutating func syncCard(_ id: String) -> PracticeCard? {
            guard var w = words[id], !w.deleted else { return nil }
            w.card.stage = w.review.stage
            w.card.reviews = w.review.reviews
            w.card.lapses = w.review.lapses
            w.card.dueAt = PlaceLogic.stamp(w.review.due)
            words[id] = w
            return w.card
        }

        enum Reply { case card(PracticeCard), status(Int) }

        mutating func answer(wordId: String, answer: PracticeAnswer, answerId: String, answeredAt: Date?, serverNow: Date) -> Reply {
            let resolvedId = words[wordId]?.joinedInto ?? wordId
            guard let w = words[resolvedId], !w.deleted else { return .status(404) }
            if let existing = appliedAnswers[answerId] { return .card(existing) }
            if let at = answeredAt, (at.timeIntervalSince(serverNow) > 60 || serverNow.timeIntervalSince(at) > 40 * 86_400) {
                // Future or far-past timestamp: client retries undated (`WordPractice.sync` 400 handler).
                return .status(400)
            }
            let prev = w.review
            let nextReview = PracticeSchedule.next(prev, answer, now: answeredAt ?? serverNow)
            words[resolvedId]?.review = nextReview
            lastUndo = (resolvedId, answer, prev)
            guard let card = syncCard(resolvedId) else { return .status(404) }
            appliedAnswers[answerId] = card
            return .card(card)
        }

        mutating func deck(limit: Int = 100, serverNow: Date) -> PracticeDeck {
            let active = words.values.filter { !$0.deleted && $0.joinedInto == nil }
            var dueCards: [PracticeCard] = []
            for w in active where w.review.due <= serverNow {
                if let c = syncCard(w.card.id) { dueCards.append(c) }
            }
            dueCards.sort { (PlaceLogic.date($0.dueAt) ?? .distantPast, $0.id) < (PlaceLogic.date($1.dueAt) ?? .distantPast, $1.id) }
            let nextDue = active.filter { $0.review.due > serverNow }.map(\.review.due).min()
            let undo = lastUndo.map { u in
                PracticeUndo(wordId: u.wordId, word: words[u.wordId]?.card.word, answer: u.answer.rawValue, at: PlaceLogic.stamp(serverNow))
            }
            return PracticeDeck(
                due: Array(dueCards.prefix(limit)),
                dueCount: dueCards.count,
                total: active.count,
                withoutMeaning: withoutMeaning,
                nextDueAt: nextDue.map { PlaceLogic.stamp($0) },
                undo: undo
            )
        }

        mutating func undo() -> Reply {
            guard let u = lastUndo, var w = words[u.wordId], !w.deleted else { return .status(409) }
            w.review = u.prev
            words[u.wordId] = w
            lastUndo = nil
            guard let card = syncCard(u.wordId) else { return .status(404) }
            return .card(card)
        }
    }

    // MARK: Device State

    private struct DeviceState {
        var online = true
        var state = PracticeState()
        var clockShift: TimeInterval = 0
        var deletedHere: Set<String> = []
        var appliedJoined = 0
        var appliedDeleted = 0
        var pendingDeck: PracticeDeck? = nil
    }

    private struct Truth {
        var wordTouchedBy: [String: Set<Int>] = [:]
        var clockChanged = false
        var localReview: [[String: PracticeReview]] = [[:], [:]]
    }

    private static let sampleWords = ["susurrus", "petrichor", "vellichor", "halcyon", "umbrage"]
    private static let sampleSentences = [
        "The susurrus of wind filled the hall.",
        "Warm petrichor rose from the lane.",
        "Old bookshops carry a quiet vellichor.",
        "Those halcyon summers felt endless.",
        "She took umbrage at the remark.",
    ]

    private var server = Server()
    private var devs: [DeviceState] = []
    private var truth = Truth()
    private var wordIDs: [String] = []
    private var stage: Stage!

    private struct Snapshot {
        let server: Server
        let devs: [DeviceState]
        let truth: Truth
    }

    func snapshot() -> Any { Snapshot(server: server, devs: devs, truth: truth) }
    func restore(_ snap: Any) {
        guard let s = snap as? Snapshot else { return }
        server = s.server
        devs = s.devs
        truth = s.truth
    }

    private func devNow(_ d: Int) -> Date { stage.now(for: d).addingTimeInterval(devs[d].clockShift) }

    // MARK: Lifecycle

    func play(_ s: Situation, on stage: Stage) async {
        self.stage = stage
        let v = s.setup
        stage.begin(zone: v[0], day: Self.startDays[v[1]], minute: Self.startMinutes[v[2]], skew: Self.skews[v[3]], seed: 37)
        let count = 3 + v[4]
        wordIDs = (0..<count).map { "w\($0 + 1)" }
        server = Server()
        for i in 0..<count {
            let id = wordIDs[i]
            let due = stage.serverNow.addingTimeInterval(Double((i - 2) * 300))
            let card = PracticeCard(
                id: id,
                word: Self.sampleWords[i],
                lemma: Self.sampleWords[i],
                sentence: Self.sampleSentences[i],
                publicationId: "b1",
                bookTitle: "Harbour",
                resourceId: "r\(i + 1)",
                progression: 0.1 * Double(i + 1),
                meaning: "meaning of \(Self.sampleWords[i])",
                stage: 0,
                reviews: 0,
                lapses: 0,
                dueAt: PlaceLogic.stamp(due)
            )
            server.words[id] = ServerWord(card: card, review: PracticeReview(stage: 0, reviews: 0, lapses: 0, due: due))
        }
        devs = [DeviceState(), DeviceState()]
        for d in 0..<2 {
            let deck = server.deck(serverNow: stage.serverNow)
            devs[d].state.merge(deck, now: devNow(d))
            for (id, word) in devs[d].state.words { truth.localReview[d][id] = word.review }
        }
        stage.say(nil, "\(count) words, starting \(Stage.clock(stage.serverNow, calendar: stage.calendar)) in \(Stage.zoneNames[stage.zone])")
        for (i, step) in s.steps.enumerated() {
            stage.step = i
            stage.pass(15)
            perform(step)
        }
        stage.step = s.steps.count
    }

    func finish(padFirst: Bool) async {
        let order = padFirst ? [1, 0] : [0, 1]
        server.down = false
        for d in 0..<2 {
            devs[d].online = true
            devs[d].clockShift = 0
        }
        // Many answers go in parts, so as often as it takes, and once more for the other device to hear.
        for _ in 0..<20 {
            for d in order { syncDevice(d, mode: 0) }
            stage.pass(200)
            if devs.allSatisfy({ $0.state.unsent.isEmpty && $0.pendingDeck == nil }) { break }
        }
        for d in order { syncDevice(d, mode: 0) }
    }

    func checkEnd() -> [String: String] {
        var out: [String: String] = [:]
        for d in 0..<2 {
            stage.check("practice.unsentEmpty", devs[d].state.unsent.isEmpty,
                        "After syncing online, all practice answers have been sent",
                        expected: "0 unsent on \(Stage.deviceNames[d])", got: "\(devs[d].state.unsent.count)")
        }
        let now = stage.serverNow.addingTimeInterval(-160)
        let due0 = devs[0].state.due(now).map(\.card.id), due1 = devs[1].state.due(now).map(\.card.id)
        stage.check("practice.sameDue", due0 == due1,
                    "Once both devices have synced, both show the same words due outside the 60s grace window",
                    expected: "\(due0)", got: "\(due1)")
        stage.check("practice.sameTotal", devs[0].state.total == devs[1].state.total,
                    "Once both devices have synced, total word count matches",
                    expected: "\(devs[0].state.total)", got: "\(devs[1].state.total)")

        // When no word was concurrently answered on both devices with clock shifts, stages match across sync orders.
        let hasConflict = truth.wordTouchedBy.values.contains { $0.count > 1 }
        if !hasConflict && !truth.clockChanged {
            for id in wordIDs {
                if let w = server.words[id], !w.deleted, w.joinedInto == nil {
                    out["word.\(id)"] = "\(w.review.stage):\(w.review.reviews):\(w.review.lapses)"
                }
            }
        }
        return out
    }

    // MARK: Operations

    private func perform(_ s: Step) {
        let d = s.dev
        switch Do(rawValue: s.op) {
        case .answer:
            answerWord(dev: d, wordChoice: s.a, answerIdx: s.b)
        case .undo:
            undoAnswer(dev: d)
        case .sync:
            syncDevice(d, mode: s.a)
        case .wait:
            let w = Self.waits[s.a % Self.waits.count]
            stage.say(nil, w.1)
            stage.pass(w.0)
        case .travel:
            if stage.zone != s.a % Stage.zones.count {
                stage.travel(to: s.a)
            }
        case .changeClock:
            let shifts: [TimeInterval] = [-120, 120, -3600, 3600, 0]
            devs[d].clockShift = shifts[s.a % shifts.count]
            truth.clockChanged = true
            stage.say(d, "clock shifted by \(Int(devs[d].clockShift))s")
        case .restart:
            restartDevice(d)
        case .deleteWord:
            deleteWord(dev: d, wordChoice: s.a, serverSide: s.b == 1)
        case .joinWords:
            joinWords(dev: d, idx: s.a)
        case .toggleNet:
            if s.a == 0 {
                devs[d].online.toggle()
                stage.say(d, devs[d].online ? "comes online" : "goes offline")
            } else {
                server.down.toggle()
                stage.say(nil, server.down ? "server is away (503)" : "server is back")
            }
        case .checkLogic:
            checkLogic(dev: d)
        case .none:
            break
        }
    }

    private func answerWord(dev d: Int, wordChoice: Int, answerIdx: Int) {
        let now = devNow(d)
        let dueList = devs[d].state.due(now)
        let target: PracticeState.Word?
        if !dueList.isEmpty {
            target = dueList[wordChoice % dueList.count]
        } else {
            // Early review of a non-due word.
            let all = devs[d].state.words.values.sorted { $0.card.id < $1.card.id }
            target = all.isEmpty ? nil : all[wordChoice % all.count]
        }
        guard let word = target else { return }
        let answer = PracticeAnswer.allCases[answerIdx % PracticeAnswer.allCases.count]
        let before = word.review
        let early = before.reviews > 0 && now < before.due
        let answerId = stage.nextUUID().uuidString

        devs[d].state.answer(word.card.id, answer, answerId: answerId, now: now)
        stage.check("practice.answerQueued",
                    devs[d].state.unsent.contains(where: { $0.id == answerId && $0.wordId == word.card.id && $0.answer == answer }),
                    "Answering a word queues the answer to be sent to the server",
                    expected: "answer \(answerId) in unsent", got: "missing from unsent")
        let resolved = server.words[word.card.id]?.joinedInto ?? word.card.id
        truth.wordTouchedBy[resolved, default: []].insert(d)
        stage.say(d, "answers \(answer.rawValue) on \(word.card.word)")

        if let after = devs[d].state.words[word.card.id]?.review {
            truth.localReview[d][word.card.id] = after
            stage.check("practice.reviewsInc", after.reviews == before.reviews + 1,
                        "Answering a word increments its review count by 1",
                        expected: "\(before.reviews + 1)", got: "\(after.reviews)")
            let restSeconds = after.due.timeIntervalSince(now)
            if early && answer != .again {
                stage.check("practice.earlyKeepsDue", after.due == before.due,
                            "Remembering an early word keeps its due date unchanged",
                            expected: "\(before.due)", got: "\(after.due)")
            } else if answer == .again {
                stage.check("practice.againTenMin", abs(restSeconds - 600) < 0.01 && after.stage == 0,
                            "Answering Again resets stage to 0 and schedules 10 minutes later",
                            expected: "stage 0, +600s", got: "stage \(after.stage), +\(restSeconds)s")
                if !early && before.stage > 0 {
                    stage.check("practice.lapsesInc", after.lapses == before.lapses + 1,
                                "Answering Again on a word past stage 0 counts a lapse",
                                expected: "\(before.lapses + 1)", got: "\(after.lapses)")
                }
            } else if answer == .hard {
                stage.check("practice.hardRest", after.stage >= max(before.stage, 1) && restSeconds >= 86_400 - 0.01,
                            "Answering Hard schedules at least 1 day later",
                            expected: "stage >= 1, >= 1d", got: "stage \(after.stage), \(restSeconds / 86_400)d")
            } else if answer == .good {
                let minStage = min(before.stage + 1, 8)
                let minDays: Double = before.stage == 0 ? 1 : 3
                stage.check("practice.goodRest", after.stage >= minStage && restSeconds >= minDays * 86_400 - 0.01,
                            "Answering Good advances the stage and schedules a longer rest than Again",
                            expected: "stage >= \(minStage), >= \(minDays)d", got: "stage \(after.stage), \(restSeconds / 86_400)d")
                stage.check("practice.goodNotAgainInterval", PracticeSchedule.interval(restSeconds) != "10 min",
                            "Answering Good never shows the 10-minute Again rest",
                            expected: "longer than 10 min", got: PracticeSchedule.interval(restSeconds))
            } else {
                let minStage = min(before.stage + 2, 8)
                let minDays: Double = before.stage == 0 ? 3 : 7
                stage.check("practice.easyRest", after.stage >= minStage && restSeconds >= minDays * 86_400 - 0.01,
                            "Answering Easy advances two stages and schedules at least 3 days later",
                            expected: "stage >= \(minStage), >= \(minDays)d", got: "stage \(after.stage), \(restSeconds / 86_400)d")
            }
        }
        stage.check("practice.notDueNow", !devs[d].state.due(now).contains(where: { $0.card.id == word.card.id }),
                    "A word just answered is no longer due right now",
                    expected: "not in due(now)", got: "still due")
    }

    private func undoAnswer(dev d: Int) {
        guard let last = devs[d].state.last else { return }
        if devs[d].state.unsent.contains(where: { $0.id == last.id }) {
            let localOnly = devs[d].state.undo()
            stage.check("practice.undoLocal", localOnly == true,
                        "Undoing an unsent answer needs no server call and returns true",
                        expected: "true", got: "\(localOnly.map(String.init) ?? "nil")")
            stage.check("practice.undoRestores", devs[d].state.words[last.wordId]?.review == last.before,
                        "Undoing restores the word's previous review state",
                        expected: "\(last.before)", got: "\(String(describing: devs[d].state.words[last.wordId]?.review))")
            stage.check("practice.undoRemovesUnsent", !devs[d].state.unsent.contains(where: { $0.id == last.id }),
                        "Undoing an unsent answer removes it from the unsent queue",
                        expected: "removed from unsent", got: "still in unsent")
            truth.localReview[d][last.wordId] = last.before
            stage.say(d, "undoes unsent answer on \(last.wordId)")
            return
        }
        guard devs[d].online, !server.down else { return }
        let there = server.deck(limit: 1, serverNow: stage.serverNow).undo
        guard there?.wordId == last.wordId, there?.answer == last.answer.rawValue else { return }
        switch server.undo() {
        case .card(let card):
            _ = devs[d].state.undo()
            devs[d].state.take(card)
            if !devs[d].state.unsent.contains(where: { $0.wordId == card.id }), let r = devs[d].state.words[card.id]?.review {
                truth.localReview[d][card.id] = r
            }
            stage.say(d, "undoes answer on \(card.word) with server")
        case .status:
            break
        }
    }

    private func mergeAndCheck(dev d: Int, deck: PracticeDeck, now: Date) {
        let beforeWords = devs[d].state.words
        devs[d].state.merge(deck, now: now, deleted: devs[d].deletedHere)
        for (id, prevWord) in beforeWords where prevWord.review.due > now.addingTimeInterval(-60) {
            stage.check("practice.graceKept", devs[d].state.words[id] != nil,
                        "A word due within the 60-second clock grace window stays even if the server omits it",
                        expected: "\(id) kept", got: "dropped")
        }
        checkUnsentPreserved(dev: d, now: now)
        let waitingIds = Set(devs[d].state.unsent.map(\.wordId))
        for (id, word) in devs[d].state.words where !waitingIds.contains(id) {
            truth.localReview[d][id] = word.review
        }
    }

    private func checkUnsentPreserved(dev d: Int, now: Date) {
        let dueIds = Set(devs[d].state.due(now).map(\.card.id))
        for u in devs[d].state.unsent {
            if let expected = truth.localReview[d][u.wordId], let actual = devs[d].state.words[u.wordId]?.review {
                stage.check("practice.unsentNotOverwritten", actual == expected,
                            "A word answered here and not yet sent keeps its local state when a server card arrives",
                            expected: "\(expected)", got: "\(actual)")
                if expected.due > now {
                    stage.check("practice.unsentNotDue", !dueIds.contains(u.wordId),
                                "A word answered here and not yet sent does not come back as due from the server's card",
                                expected: "\(u.wordId) not due", got: "due")
                }
            }
        }
    }

    private func syncDevice(_ d: Int, mode: Int) {
        guard devs[d].online, !server.down else { return }
        while devs[d].appliedJoined < server.joinedPairs.count {
            let pair = server.joinedPairs[devs[d].appliedJoined]
            devs[d].state.join(pair.from, into: pair.into)
            if devs[d].state.words[pair.into] != nil {
                truth.localReview[d][pair.into] = devs[d].state.words[pair.into]?.review
            }
            truth.localReview[d][pair.from] = nil
            devs[d].appliedJoined += 1
        }
        while devs[d].appliedDeleted < server.deletedIds.count {
            let id = server.deletedIds[devs[d].appliedDeleted]
            devs[d].state.forget([id])
            truth.localReview[d][id] = nil
            devs[d].deletedHere.insert(id)
            devs[d].appliedDeleted += 1
        }
        if let staleDeck = devs[d].pendingDeck {
            devs[d].pendingDeck = nil
            mergeAndCheck(dev: d, deck: staleDeck, now: devNow(d))
        }
        // Mode 1: start fetching the deck before an answer arrives (stale deck delivered on a later sync).
        if mode == 1 {
            devs[d].pendingDeck = server.deck(serverNow: stage.serverNow)
            stage.say(d, "starts fetching practice deck")
            return
        }
        // Mode 2: deck response arrives while unsent answers are still waiting (e.g. answered while fetching).
        if mode == 2, !devs[d].state.unsent.isEmpty {
            let deck = server.deck(serverNow: stage.serverNow)
            mergeAndCheck(dev: d, deck: deck, now: devNow(d))
            stage.say(d, "receives practice deck while answers wait")
            return
        }
        let loseReply = mode == 3
        var steps = 0
        while steps < 30, let next = devs[d].state.unsent.first {
            steps += 1
            let at = next.at.flatMap(PlaceLogic.date)
            switch server.answer(wordId: next.wordId, answer: next.answer, answerId: next.id, answeredAt: at, serverNow: stage.serverNow) {
            case .card(let card):
                if loseReply && steps == 1 {
                    // Reply was lost: keep in unsent so next sync retries idempotently!
                    stage.say(d, "sends answer for \(next.wordId), reply lost")
                    return
                }
                devs[d].state.unsent.removeAll { $0.id == next.id }
                devs[d].state.take(card)
                checkUnsentPreserved(dev: d, now: devNow(d))
                if !devs[d].state.unsent.contains(where: { $0.wordId == card.id }), let r = devs[d].state.words[card.id]?.review {
                    truth.localReview[d][card.id] = r
                }
            case .status(400) where next.at != nil:
                devs[d].state.sendUndated(next.id)
                stage.check("practice.undatedFallback", devs[d].state.unsent.first(where: { $0.id == next.id })?.at == nil,
                            "When clocks disagree (400), the answer is queued again without a timestamp",
                            expected: "at == nil", got: "still dated")
            case .status(404):
                devs[d].state.unsent.removeAll { $0.id == next.id }
                devs[d].state.forget([next.wordId])
                truth.localReview[d][next.wordId] = nil
            case .status:
                return
            }
        }
        let now = devNow(d)
        let deck = server.deck(serverNow: stage.serverNow)
        mergeAndCheck(dev: d, deck: deck, now: now)
        stage.say(d, "syncs word practice")
    }

    private func restartDevice(_ d: Int) {
        stage.say(d, "restarts word practice")
        let enc = JSONEncoder(), dec = JSONDecoder()
        guard let data = try? enc.encode(devs[d].state),
              let decoded = try? dec.decode(PracticeState.self, from: data) else {
            stage.check("practice.codable", false, "Practice state encodes and decodes across restarts", expected: "decoded", got: "failed")
            return
        }
        stage.check("practice.codableWords", decoded.words == devs[d].state.words && decoded.unsent == devs[d].state.unsent && decoded.last == devs[d].state.last,
                    "Practice words, unsent answers and last undo survive a restart unchanged",
                    expected: "\(devs[d].state.words.count) words, \(devs[d].state.unsent.count) unsent",
                    got: "\(decoded.words.count) words, \(decoded.unsent.count) unsent")
        devs[d].state = decoded
    }

    private func deleteWord(dev d: Int, wordChoice: Int, serverSide: Bool) {
        guard !wordIDs.isEmpty else { return }
        let id = wordIDs[wordChoice % wordIDs.count]
        if serverSide {
            server.words[id]?.deleted = true
            if !server.deletedIds.contains(id) { server.deletedIds.append(id) }
            stage.say(nil, "word \(id) deleted on server")
        } else {
            // In the app, deleting a word also queues deletion through SavedSync so other devices hear of it.
            devs[d].deletedHere.insert(id)
            devs[d].state.forget([id])
            truth.localReview[d][id] = nil
            server.words[id]?.deleted = true
            if !server.deletedIds.contains(id) { server.deletedIds.append(id) }
            stage.check("practice.forgetClears", devs[d].state.words[id] == nil && !devs[d].state.unsent.contains { $0.wordId == id },
                        "Forgetting a word clears its card and unsent answers",
                        expected: "cleared", got: "remained")
            stage.say(d, "deletes word \(id)")
        }
    }

    private func joinWords(dev d: Int, idx: Int) {
        guard wordIDs.count >= 2 else { return }
        let a = wordIDs[idx % wordIDs.count], b = wordIDs[(idx + 1) % wordIDs.count]
        guard a != b, server.words[a]?.joinedInto == nil, server.words[b]?.joinedInto == nil else { return }
        guard let wa = server.words[a], !wa.deleted, let wb = server.words[b], !wb.deleted else { return }
        server.words[a]?.joinedInto = b
        // What was joined into a before is b now too.
        for id in server.words.keys.sorted() where server.words[id]?.joinedInto == a { server.words[id]?.joinedInto = b }
        server.words[a]?.deleted = true
        server.joinedPairs.append((a, b))
        truth.wordTouchedBy[b, default: []].formUnion(truth.wordTouchedBy[a] ?? [])
        _ = wb
        devs[d].state.join(a, into: b)
        if devs[d].state.words[b] != nil {
            truth.localReview[d][b] = devs[d].state.words[b]?.review
        }
        truth.localReview[d][a] = nil
        stage.check("practice.joinUnsent", !devs[d].state.unsent.contains { $0.wordId == a },
                    "Joining two words moves unsent answers onto the surviving word",
                    expected: "no unsent for \(a)", got: "still present")
        stage.say(nil, "joins \(a) into \(b)")
    }

    private func checkLogic(dev d: Int) {
        let now = devNow(d)
        let due = devs[d].state.due(now)
        // Due list must be sorted by (due, id).
        for i in due.indices.dropFirst() {
            let prev = due[i - 1], cur = due[i]
            let ordered = (prev.review.due, prev.card.id) <= (cur.review.due, cur.card.id)
            stage.check("practice.dueOrder", ordered,
                        "Due words appear longest-waiting first",
                        expected: "\(prev.card.id) before \(cur.card.id)", got: "out of order")
        }
        let next = devs[d].state.nextDue(now)
        let summary = PracticeLogic.summary(due: due.count, next: next, waiting: devs[d].state.withoutMeaning, now: now)
        if due.count == 1 {
            stage.check("practice.summaryOne", summary == "1 word to practise",
                        "One due word reads 1 word to practise", expected: "1 word to practise", got: summary)
        } else if due.count > 1 {
            stage.check("practice.summaryMany", summary == "\(due.count) words to practise",
                        "Multiple due words read N words to practise", expected: "\(due.count) words to practise", got: summary)
        } else if next != nil {
            stage.check("practice.summaryNext", summary.hasPrefix("Next word "),
                        "When no word is due and another is scheduled, summary names when the next one is due", expected: "Next word ...", got: summary)
        }

        if let first = devs[d].state.words.values.first {
            let card = first.card
            if let sentence = card.sentence, let parts = PracticeLogic.parts(sentence, word: card.word) {
                stage.check("practice.partsWhole", parts.0 + parts.1 + parts.2 == sentence,
                            "Splitting a sentence around a word keeps the whole sentence",
                            expected: sentence, got: parts.0 + parts.1 + parts.2)
            }
            let place = PracticeLogic.place(for: card)
            let hasBoth = !(card.publicationId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !(card.resourceId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            stage.check("practice.placeCheck", (place != nil) == hasBoth,
                        "A practice word opens in its book only when both book and section are known",
                        expected: "\(hasBoth)", got: "\(place != nil)")
        }
    }
}
