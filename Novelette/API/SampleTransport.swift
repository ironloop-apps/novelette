import Foundation
import UIKit
import SQLite3

/// In-process fake server used only with `-uiTesting`. Every title, author and line
/// of prose here is invented for screenshots; nothing comes from a real catalogue.
typealias J = [String: Any]

struct SampleTransport: Transport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw APIError.network("bad url")
        }
        let path = comps.path
        let q = Dictionary((comps.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        let method = request.httpMethod ?? "GET"
        func ok(_ object: J) -> (Data, HTTPURLResponse) {
            json(200, object)
        }
        func json(_ status: Int, _ object: J) -> (Data, HTTPURLResponse) {
            let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
            return (data, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        let empty = (Data(), HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!)
        // -slowNetwork: answers take as long as a real server's, so the saved library shows first
        // and the server's copy replaces it a moment later, as on a phone.
        let slow = ProcessInfo.processInfo.arguments.contains("-slowNetwork")
        try? await Task.sleep(nanoseconds: slow ? 2_000_000_000 : 60_000_000)
        // -slowShelves: the AI shelves come well after the books, and the open request later still.
        if ProcessInfo.processInfo.arguments.contains("-slowShelves"), method == "GET" {
            if path.hasPrefix("/api/v1/recommendations/") { try? await Task.sleep(nanoseconds: 20_000_000_000) }
            if path == "/api/v1/get" { try? await Task.sleep(nanoseconds: 8_000_000_000) }
        }

        // -answersLater: no answer is in before its sheet has been closed for a while, however slow the
        // machine is to close it.
        if ProcessInfo.processInfo.arguments.contains("-answersLater"), method == "GET",
           ["talk/", "asks/", "explains/"].contains(where: { path.hasPrefix("/api/v1/" + $0) }) {
            let open = await MainActor.run { ["talk", "ask", "explain"].contains { AnswersOnScreen.shows($0) } }
            if open { Sample.answersFrom = Date().addingTimeInterval(8) }
        }

        if let (status, payload) = try SampleBookTools.answer(method, path, request.httpBody) { return json(status, payload) }
        if path == "/api/v1/saved" {
            let sent = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? J) ?? [:]
            return ok(SampleSaved.answer(method, since: Int(q["since"] ?? "") ?? 0, sent))
        }
        if method != "GET" {
            let body = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? J) ?? [:]
            switch true {
            // `-marksRefused`: read marks the server will never take.
            case path.hasPrefix("/api/v1/admin/mark-read/") && ProcessInfo.processInfo.arguments.contains("-marksRefused"):
                return json(422, ["error": "not a chapter of this novel"])
            case path.hasPrefix("/api/v1/admin/mark-read/"):
                SampleReads.mark(path: path, through: q["chapter"], read: method == "POST")
                return empty
            case path == "/api/v1/admin/migrate/execute":
                return ok(["status": "ok", "to": body["to"] ?? "", "read": 2, "matched": ProcessInfo.processInfo.arguments.contains("-migrateLoss") ? 1 : 2])
            case path.hasPrefix("/api/v1/admin/refresh/chapter/"):
                return ok(Sample.chapterJSON(String(path.split(separator: "/").last ?? "")))
            case path.hasPrefix("/api/v1/admin/refresh/novel/"):
                SampleReads.checked(String(path.split(separator: "/").last ?? ""))
                return ok(["status": "queued"])
            case path == "/api/v1/admin/library/bulk":
                let ids = body["novelIds"] as? [String] ?? []
                return ok(["action": body["action"] ?? "", "requested": ids.count, "applied": ids.count, "failed": [J]()])
            case path == "/api/v1/admin/categories" && method == "POST":
                return ok(["id": 9, "name": body["name"] ?? "New", "position": 3, "novelCount": 0, "createdAt": Sample.iso(hoursAgo: 0)])
            case path == "/api/v1/admin/history" && method == "DELETE":
                return ok(["removed": 3])
            case path.hasPrefix("/api/v1/wordbank/words"):
                if method == "DELETE" { SampleExtras.forget(String(path.split(separator: "/").last ?? "")); return ok(["ok": true]) }
                SampleExtras.store(words: body["words"] as? [J] ?? [])
                return ok(["accepted": (body["words"] as? [J])?.count ?? 0, "queued": 0])
            case path == "/api/v1/ai/switches":
                return ok(SampleBriefs.switches(body))
            case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/progress") && method == "PUT":
                var loc = body
                loc["updatedAt"] = Sample.iso(hoursAgo: 0)
                return ok(["locator": loc])
            case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/progress"):
                SampleCast.startOver(String(path.split(separator: "/")[3]))
                return ok(["ok": true])
            case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/finish"):
                SampleBriefs.setFinished(String(path.split(separator: "/")[3]), method == "PUT")
                return empty
            case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/lost"):
                if SampleAI.state == "offline" { throw URLError(.notConnectedToInternet) }
                let (status, payload) = SampleBriefs.lost(book: String(path.split(separator: "/")[3]))
                return json(status, payload)
            case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/clues"):
                return ok(SampleBriefs.clues(book: String(path.split(separator: "/")[3])))
            case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/afterword"):
                let (status, payload) = SampleBriefs.afterword(book: String(path.split(separator: "/")[3]))
                return json(status, payload)
            case path == "/api/v1/recommendations/next":
                let (status, payload) = SampleBriefs.nextRead(again: body["again"] as? Bool ?? false)
                return json(status, payload)
            case path == "/api/v1/recommendations/refresh":
                return ok(SampleBriefs.refresh(start: true))
            case path == "/api/v1/recommendations/dismiss", path == "/api/v1/recommendations/opened":
                return ok(["ok": true])
            case path == "/api/v1/get/search":
                switch SampleExtras.getState {
                case "offline": throw URLError(.notConnectedToInternet)
                case "ratelimit": return (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: nil)!)
                default: return ok(SampleExtras.search(body))
                }
            case path.hasPrefix("/api/v1/get/") && path.hasSuffix("/pick"):
                return ok(SampleExtras.pick(String(path.split(separator: "/")[3]), candidate: body["candidateId"] as? String ?? ""))
            case path.hasPrefix("/api/v1/get/") && method == "DELETE":
                SampleExtras.cancel(String(path.split(separator: "/")[3]))
                return ok(["ok": true])
            case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/ask"):
                let (status, payload) = SampleAsk.postAsk(book: String(path.split(separator: "/")[3]), body: body)
                return json(status, payload)
            case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/explain"):
                let (status, payload) = SampleAsk.postExplain(book: String(path.split(separator: "/")[3]), body: body)
                return json(status, payload)
            default:
                return empty
            }
        }
        switch true {
        case path == "/api/v1/admin/hardcover/search":
            return ok(["results": SampleExtras.hardcoverHits])
        case path == "/api/v1/dictionaries":
            return ok(["dictionaries": [["id": "sample-en", "name": "Sample English", "publisher": "Novelette tests", "license": "Invented for tests",
                                         "schemaVersion": 1, "words": 4, "bytes": 0, "sha256": "sample", "updatedAt": Sample.iso(hoursAgo: 5)] as J]])
        case path.hasPrefix("/api/v1/dictionaries/"):
            return (Sample.dictionaryFile(), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        case path.hasPrefix("/api/v1/genres/"):
            return ok(["items": Sample.novels.prefix(5).map { Sample.summaryJSON($0) } as [J], "hasNextPage": false])
        case path == "/api/v1/listings/recommended":
            return ok(["items": Sample.novels.suffix(5).map { Sample.summaryJSON($0) } as [J], "hasNextPage": false])
        case path.hasSuffix("/related"):
            return ok(["items": Sample.novels.suffix(3).map { Sample.summaryJSON($0) } as [J]])
        case path.hasSuffix("/linked"):
            return ok(["items": [["id": "n-ember-qp", "source": "quietpress", "title": "The Ember Cartographer", "cover": "sample://n-ember",
                                  "chapterCount": 31, "confirmed": true, "sourceEnabled": true] as J]])
        case path == "/api/v1/admin/migrate/search":
            return ok(["from": q["from"] ?? "", "groups": [
                ["source": "quietpress", "items": [["id": "qp-1", "targetId": "n-ember-qp", "source": "quietpress", "title": "The Ember Cartographer",
                                                    "cover": "sample://n-ember", "latestChapter": "Chapter 31"] as J]] as J,
                ["source": "lanternhall", "items": [J](), "error": "Timed out"] as J,
            ]])
        case path == "/api/v1/admin/history" && q["novel"] != nil:
            let novel = q["novel"] ?? ""
            let title = Sample.novels.first { $0.id == novel }?.title ?? ""
            return ok(["items": (1...3).map { i -> J in
                ["chapterId": "\(novel)-c\(i + 1)", "novelId": novel, "novelTitle": title, "source": "sample",
                 "chapterTitle": "Chapter \(i + 1)", "chapterNumber": i + 1, "readAt": Sample.iso(hoursAgo: Double(5 - i))]
            }])
        case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/series-recap"):
            return ok(SampleExtras.seriesRecap(String(path.split(separator: "/")[3])))
        case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/asks"):
            let (status, payload) = SampleAsk.asks(book: String(path.split(separator: "/")[3]))
            return json(status, payload)
        case path.hasPrefix("/api/v1/asks/"):
            let (status, payload) = SampleAsk.getAsk(id: String(path.split(separator: "/")[3]))
            return json(status, payload)
        case path.hasPrefix("/api/v1/explains/"):
            let (status, payload) = SampleAsk.getExplain(id: String(path.split(separator: "/")[3]))
            return json(status, payload)
        case path == "/api/v1/wordbank/words":
            return ok(["items": SampleExtras.words()])
        case path == "/api/v1/ai/switches":
            return ok(SampleBriefs.switches())
        case path.hasPrefix("/api/v1/briefs/"):
            let (status, payload) = SampleBriefs.get(String(path.split(separator: "/")[3]))
            return json(status, payload)
        case path == "/api/v1/recommendations/refresh":
            return ok(SampleBriefs.refresh(start: false))
        case path == "/api/v1/recommendations/books":
            return ok(["generatedAt": Sample.iso(hoursAgo: 6), "items": SampleExtras.nextBooks()])
        case path == "/api/v1/recommendations/discover":
            return ok(["generatedAt": Sample.iso(hoursAgo: 6), "items": SampleExtras.discover()])
        case path == "/api/v1/books/search":
            let words = (q["q"] ?? "").lowercased()
            if words.contains("broken") { return json(500, J()) }
            if words.contains("nowhere") { return ok(["meaning": true, "items": [J]()]) }
            return ok(["meaning": true, "poolDate": "2026-12-27", "items": SamplePool.books])
        case path.hasPrefix("/api/v1/books/pool/"):
            let id = path.split(separator: "/").last.map(String.init) ?? ""
            guard let page = SamplePool.page(id) else { return json(404, J()) }
            return ok(page)
        case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/similar"):
            return ok(SamplePool.similar())
        case path == "/api/v1/catalog/books":
            let items = SampleExtras.catalog()
            return ok(["items": items, "total": items.count])
        case path == "/api/v1/get":
            return ok(["items": SampleExtras.requests()])
        case path.hasPrefix("/api/v1/get/"):
            guard let r = SampleExtras.request(String(path.split(separator: "/")[3])) else { break }
            return ok(r)
        case path == "/api/v1/admin/llm/status":
            switch SampleAI.state {
            case "old": return (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            case "off": return ok(["enabled": false, "state": "off", "counts": J(), "failures": [J]()])
            default: return ok(["enabled": true, "state": "idle", "model": SampleAI.model, "counts": J(), "failures": [J]()])
            }
        case path.hasPrefix("/api/v1/publications/") && (path.hasSuffix("/previously") || path.hasSuffix("/who") || path.hasSuffix("/relations")):
            switch SampleAI.state {
            case "offline": throw URLError(.notConnectedToInternet)
            case "error": return (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!)
            case "old": return (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            default: break
            }
            let id = String(path.split(separator: "/")[3])
            if path.hasSuffix("/who") { return ok(SampleAI.who(book: id, upto: Int(q["upto"] ?? "") ?? 0)) }
            if path.hasSuffix("/relations") { return ok(SampleDiscovery.relations(book: id)) }
            return ok(SampleAI.previously(book: id, before: Int(q["before"] ?? "") ?? 1))
        case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/clues"):
            return ok(SampleBriefs.clues(book: String(path.split(separator: "/")[3])))
        case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/notes"):
            if SampleAI.state == "offline" { throw URLError(.notConnectedToInternet) }
            return ok(SampleCast.marginNotes(position: q["position"].flatMap { Int($0) }))
        case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/find"):
            if SampleDiscovery.findState == "offline" { throw URLError(.notConnectedToInternet) }
            return ok(SampleDiscovery.find(book: String(path.split(separator: "/")[3]), query: q["q"] ?? ""))
        case path == "/api/v1/find":
            if SampleDiscovery.findState == "offline" { throw URLError(.notConnectedToInternet) }
            return ok(SampleDiscovery.find(book: nil, query: q["q"] ?? ""))
        case path == "/api/v1/pick":
            return ok(SampleDiscovery.pick(mood: q["mood"] ?? ""))
        case path == "/api/v1/wrapped":
            let year = Int(q["year"] ?? "") ?? Calendar.current.component(.year, from: Date())
            return ok(SampleDiscovery.wrapped(year: year))
        case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/manifest"):
            let id = String(path.split(separator: "/")[3])
            let book = SampleCast.placed(Sample.books.first { $0["id"] as? String == id } ?? Sample.books[0])
            let order: [J] = (0..<3).map { i in SampleAI.withRecap(["position": i, "linear": true, "resource": ["id": "res-\(i)", "href": "ch\(i).xhtml"] as J], position: i) }
            return ok(["publication": book, "resources": [J](), "readingOrder": order,
                       "navigation": Sample.splitBook ? Sample.splitContents
                           : (0..<3).map { i -> J in ["id": "nav-\(i)", "title": "Part \(i + 1)", "resourceId": "res-\(i)"] }])
        case path.hasPrefix("/api/v1/publications/") && path.split(separator: "/").count == 4:
            let id = String(path.split(separator: "/")[3])
            if id == SampleExtras.arrivedId { return ok(SampleExtras.arrivedBook) }
            var book = SampleCast.placed(Sample.books.first { $0["id"] as? String == id } ?? Sample.books[0])
            // The AI tags come with a book's detail only, as from the server.
            if SampleAI.hasData, book["id"] as? String == "b-1" {
                book["tags"] = ["Epistolary", "Literary Fiction", "Maritime", "Slow Burn", "Found Family"]
                book["contentNotes"] = ["Grief", "Shipwreck"]
            }
            return ok(book)
        case path == "/api/v1/covers":
            // With `-chaptersOffline`, a chapter's own pictures only from this device.
            if (q["url"] ?? "").contains("chart"), ProcessInfo.processInfo.arguments.contains("-chaptersOffline") { throw URLError(.notConnectedToInternet) }
            return (Sample.coverPNG(for: q["url"] ?? ""), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        case path == "/api/v1/genres":
            let groups: [J] = [["source": "lanternhall", "genres": ["fantasy", "mystery", "slice of life"]],
                               ["source": "quietpress", "genres": ["fantasy", "romance"]]]
            let data = (try? JSONSerialization.data(withJSONObject: groups)) ?? Data()
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        case path == "/api/v1/admin/library":
            return ok(["items": Sample.libraryNovels.enumerated().map { i, n -> J in Sample.libraryJSON(n, index: i) }])
        case path == "/api/v1/admin/categories":
            return ok(["items": Sample.categories])
        case path == "/api/v1/admin/reading-progress":
            return ok(["items": Sample.novels.prefix(5).map { n -> J in SampleReads.place(n.id) }])
        case path.hasPrefix("/api/v1/admin/reading-progress/"):
            let id = String(path.split(separator: "/").last ?? "")
            return ok(SampleReads.place(id))
        case path == "/api/v1/admin/jobs":
            return ok(["items": SampleReads.jobs()])
        case path == "/api/v1/home":
            return ok(["updates": Sample.novels.prefix(4).enumerated().map { i, n -> J in
                Sample.summaryJSON(n, extra: ["unreadCount": SampleReads.unread(n.id, [3, 1, 12, 2][i]), "latestChapterAt": Sample.iso(hoursAgo: Double(i * 5 + 1))])
            }])
        // `-historyOffline`: only what was saved last time.
        case path == "/api/v1/admin/history" && ProcessInfo.processInfo.arguments.contains("-historyOffline"):
            throw URLError(.notConnectedToInternet)
        // `-longHistory`: two more pages, each with one novel not on the first.
        case path == "/api/v1/admin/history" && ProcessInfo.processInfo.arguments.contains("-longHistory") && (q["page"] ?? "1") != "1":
            let page = Int(q["page"] ?? "") ?? 2
            let novel = Sample.novels[page == 2 ? 5 : 7]
            let read = Sample.iso(hoursAgo: Double(page * 480))
            let row: J = [
                "day": Sample.day(daysAgo: page * 20), "novelId": novel.id, "novelTitle": novel.title, "novelCover": "sample://\(novel.id)",
                "source": "sample", "chapterCount": 1, "lastChapterNumber": 7, "lastChapterId": "\(novel.id)-c7", "lastChapterTitle": "Chapter 7",
                "firstReadAt": read, "lastReadAt": read,
            ]
            return ok(["items": [row], "hasMore": page < 3])
        case path == "/api/v1/admin/history":
            return ok(["items": Sample.novels.prefix(5).enumerated().map { i, n -> J in [
                "day": Sample.day(daysAgo: i / 2), "novelId": n.id, "novelTitle": n.title, "novelCover": "sample://\(n.id)",
                "source": "sample", "chapterCount": i + 1, "lastChapterNumber": 3 + i, "lastChapterId": "\(n.id)-c\(3 + i)",
                "lastChapterTitle": "Chapter \(3 + i)", "firstReadAt": Sample.iso(hoursAgo: Double(i * 12 + 2)),
                "lastReadAt": Sample.iso(hoursAgo: Double(i * 12 + 1)),
            ] }, "hasMore": ProcessInfo.processInfo.arguments.contains("-longHistory")])
        case path == "/api/v1/admin/sources":
            let sources: [J] = [
                ["key": "lanternhall", "name": "Lantern Hall", "enabled": true, "supportedListings": [["key": "latest", "label": "Latest"], ["key": "popular", "label": "Popular"]] as [J]],
                ["key": "quietpress", "name": "Quiet Press", "enabled": true, "supportedListings": [["key": "latest", "label": "Latest"]] as [J]],
            ]
            return ok(["items": sources])
        case path == "/api/v1/search", path == "/api/v1/live/listing":
            let term = (q["q"] ?? "").lowercased()
            let hits = Sample.novels.filter { term.isEmpty || $0.title.lowercased().contains(term) }
            return ok(["items": hits.map { Sample.summaryJSON($0) } as [J], "hasNextPage": false])
        case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/content"):
            // `-bookLinks`: every paragraph goes back to the first part, with no gap between them to hit.
            // The hidden dot: a link that is the whole of a chapter's first lines is made plain text (BooksView).
            let link = ProcessInfo.processInfo.arguments.contains("-bookLinks")
                ? ("<a style=\"display:block;padding:1em 0;margin:-1em 0\" href=\"/api/v1/publications/b-1/resources/res-0\">", "</a><span hidden>.</span>") : ("", "")
            let items: [J] = (0..<3).map { i in SampleAI.withRecap([
                "position": i, "linear": true, "readable": true,
                "resource": ["id": "res-\(i)", "href": "ch\(i).xhtml", "mediaType": "application/xhtml+xml",
                             "textLength": Sample.paragraphs(i).joined().count,
                             "contentHtml": "<h2>Part \(i + 1)</h2>" + Sample.plate + Sample.paragraphs(i).enumerated()
                                .map { "<p\($0 == Sample.prose.count * 2 ? " id=\"wall\"" : "")>\(link.0)\($1)\(link.1)</p>" }.joined()] as J,
            ], position: i) }
            return ok(["publicationId": "b-1", "revisionId": "r1", "start": 0, "limit": 32, "items": items, "total": 3])
        case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/progress"):
            // `-otherDevice`: read further on another device, and the server is slow to say so. Not at
            // the first opening, which waits for it; after that slower than the slowest machine
            // opens the book, or the place is gone to instead of offered.
            if method == "GET", ProcessInfo.processInfo.arguments.contains("-otherDevice") {
                let first = Sample.firstPlace
                Sample.firstPlace = false
                try? await Task.sleep(nanoseconds: first ? 1_000_000_000 : 30_000_000_000)
                return ok(["locator": ["revisionId": "r1", "resourceId": "res-2", "progression": 0.4, "totalProgression": 0.8,
                                       "updatedAt": Sample.iso(hoursAgo: -1)] as J])
            }
            // `-readElsewhere`: read on elsewhere while the app is out of sight. Not by how often it was asked:
            // the book's page asks too, before the book is open.
            if method == "GET", ProcessInfo.processInfo.arguments.contains("-readElsewhere"), Sample.wasAway {
                return ok(["locator": ["revisionId": "r1", "resourceId": "res-2", "progression": 0, "totalProgression": 0.8,
                                       "updatedAt": Sample.iso(hoursAgo: -1)] as J])
            }
            return ok(["locator": ["revisionId": "r1", "resourceId": "res-1", "progression": 0.3, "totalProgression": 0.42] as J])
        case path.hasPrefix("/api/v1/publications/") && path.contains("/assets/"):
            return (Sample.coverPNG(for: "sample://b-1"), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        case path.hasPrefix("/api/v1/publications/") && path.hasSuffix("/styles"):
            return (Data(), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        case path == "/api/v1/publications":
            return ok(["items": Sample.allBooks])
        case path.hasSuffix("/you-may-like"):
            return ok(["items": Sample.novels.suffix(4).map { Sample.summaryJSON($0) } as [J]])
        case path.hasSuffix("/chapters") && path.hasPrefix("/api/v1/novels/"):
            let id = String(path.split(separator: "/")[3])
            if Sample.unlisted { return ok(["items": [J]()]) }
            return ok(["items": (1...Sample.chapters(in: id)).map { Sample.chapterSummaryJSON(novel: id, number: $0) } as [J]])
        case path.hasPrefix("/api/v1/novels/"):
            let id = String(path.split(separator: "/")[3])
            // The first novel's copy on the other source, which the tours move it to.
            let copy = id == "n-ember-qp"
            guard let n = Sample.byId[copy ? "n-ember" : id] else { break }
            var json = Sample.summaryJSON(n, extra: copy ? ["id": id, "source": "quietpress"] : [:])
            json["description"] = n.blurb
            json["author"] = n.author
            json["chapterCount"] = Sample.chapters(in: id)
            json["chaptersHydrated"] = !Sample.unlisted
            if Sample.unlisted { json["chapterCount"] = 0 }
            return ok(json)
        case path.hasPrefix("/api/v1/chapters/"):
            let id = String(path.split(separator: "/")[3])
            // `-lostChapter`: a chapter its source no longer has.
            if id.hasSuffix("-c17"), ProcessInfo.processInfo.arguments.contains("-lostChapter") { break }
            // `-chaptersOffline`: read lately or downloaded, or not at all.
            if ProcessInfo.processInfo.arguments.contains("-chaptersOffline") { throw URLError(.notConnectedToInternet) }
            // `-brokenChapter 4`: the source won't give that one.
            if Sample.argument("-brokenChapter") == id.components(separatedBy: "-c").last {
                return json(502, ["error": "chapter upstream fetch: lanternhall sent an empty chapter"])
            }
            // `-slowChapter 4`: that chapter takes its source 25 seconds.
            if Sample.argument("-slowChapter") == id.components(separatedBy: "-c").last { try? await Task.sleep(nanoseconds: 25_000_000_000) }
            // For the tours: a slow source, to prove the reader can be closed while loading.
            if ProcessInfo.processInfo.arguments.contains("-slowChapters") { try? await Task.sleep(nanoseconds: 8_000_000_000) }
            return ok(Sample.chapterJSON(id))
        default:
            break
        }
        return (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
    }
}

/// What the tours mark read, kept as the server keeps it. Every novel starts with its first two
/// chapters read.
enum SampleReads {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var changed: [String: Set<Int>] = [:]

    static func isRead(_ novel: String, _ number: Int) -> Bool { lock.withLock { changed[novel]?.contains(number) ?? (number < 3) } }

    static func mark(path: String, through: String?, read: Bool) {
        let id = String(path.split(separator: "/").last ?? "")
        let parts = id.components(separatedBy: "-c")
        let novel = path.contains("/chapter/") ? parts[0] : id
        let one = path.contains("/chapter/") ? Int(parts.last ?? "") : nil
        let last = through?.components(separatedBy: "-c").last.flatMap { Int($0) } ?? Sample.chapters(in: novel)
        let numbers = one.map { $0...$0 } ?? 1...max(1, last)
        lock.withLock {
            let now = changed[novel] ?? [1, 2]
            changed[novel] = read ? now.union(numbers) : now.subtracting(numbers)
        }
    }

    /// Reading a source again finds one new chapter, a moment after it was asked for.
    nonisolated(unsafe) private static var checks: [(novel: String, at: Date)] = []
    static func checked(_ novel: String) { lock.withLock { checks.append((novel, Date())) } }
    static func added(_ novel: String) -> Int { lock.withLock { checks.filter { $0.novel == novel && Date().timeIntervalSince($0.at) > 1.5 }.count } }
    static func jobs() -> [J] {
        lock.withLock {
            checks.enumerated().map { i, c in ["id": i + 1, "target": c.novel, "status": Date().timeIntervalSince(c.at) > 1.5 ? "done" : "running"] }
        }
    }

    private static func furthest(_ novel: String) -> Int { lock.withLock { changed[novel].map { $0.max() ?? 0 } ?? 2 } }

    static func unread(_ novel: String, _ atFirst: Int) -> Int { max(0, atFirst - (furthest(novel) - 2)) }

    static func place(_ novel: String) -> J {
        let next = min(furthest(novel) + 1, Sample.chapters(in: novel))
        return ["novelId": novel, "resumeChapterId": "\(novel)-c\(next)", "resumeChapter": "Chapter \(next)", "resumeChapterNumber": next]
    }
}

enum Sample {
    struct Novel { let id, title, author, blurb: String; let hue: Double; let nsfw: Bool }

    static let chapterCount = 24

    /// `-largeLibrary`: a library the size of a real one (600 novels, 200 books, full-size
    /// covers), so tests see the performance a real library gets.
    static let large = ProcessInfo.processInfo.arguments.contains("-largeLibrary")

    static let generated: [Novel] = large ? (1...593).map { i in
        Novel(id: "n-gen-\(i)", title: "Generated Novel \(i)", author: "Author \(i % 40)",
              blurb: "A generated novel for performance tests.", hue: Double((i * 37) % 100) / 100, nsfw: i % 23 == 0)
    } : []

    static var libraryNovels: [Novel] { Array(novels.prefix(7)) + generated }
    static let byId: [String: Novel] = Dictionary(uniqueKeysWithValues: (novels + generated).map { ($0.id, $0) })

    static var allBooks: [J] {
        guard large else { return books.map(SampleCast.placed) }
        // Skipping the ids the small sample already has (with -aiBooks, b-3 and b-4).
        let taken: Set<String> = Set(books.compactMap { $0["id"] as? String })
        let numbers: [Int] = (3...200).filter { !taken.contains("b-\($0)") }
        return books + numbers.map { i -> J in
            ["id": "b-\(i)", "title": "Generated Book \(i)", "author": "Writer \(i % 30)", "format": "epub",
             "activeRevisionId": "r\(i)", "cover": "sample://b-\(i)", "source": i % 2 == 0 ? "shelf" : "epub",
             "totalProgression": Double(i % 10) / 10, "lastReadAt": iso(hoursAgo: Double(i)),
             "createdAt": iso(hoursAgo: 900), "updatedAt": iso(hoursAgo: 10)]
        }
    }
    /// One long novel, so list performance is exercised the way a real library would.
    static func chapters(in novel: String) -> Int { novel == "n-quill" ? 3000 : chapterCount + SampleReads.added(novel) }

    static let novels: [Novel] = [
        Novel(id: "n-ember", title: "The Ember Cartographer", author: "Ilse Marrow", blurb: "A mapmaker who can only draw places that are burning sets out to chart the last cold city.\n\nWren Halloway has spent eleven years in the counting-house of Lantern Hall, inking the outlines of fires she has never seen. Every map she makes is accurate to the last street, and every one of them is of a place that will be ash by morning. When the clerk brings her a commission for a city that has never burned, she has to decide whether her gift is a warning or a cause.\n\nAcross the northern quarter, the lamplighters keep a list of names nobody is allowed to read aloud. The harbour master owes her a favour he would rather forget, and the bells of the lower town have started ringing at the wrong hour.\n\nSlow-burn adventure with *a lot* of tea.", hue: 0.05, nsfw: false),
        Novel(id: "n-tide", title: "Tidewright", author: "Oren Pell", blurb: "Every seventh wave remembers something. Nell intends to find out what.", hue: 0.55, nsfw: false),
        Novel(id: "n-glass", title: "A Garden of Glass Bells", author: "Mira Tolland", blurb: "A quiet story about a bell-maker, a borrowed orchard, and the winter that would not end.", hue: 0.33, nsfw: false),
        Novel(id: "n-iron", title: "Iron Owl Academy", author: "Dex Hallam", blurb: "The academy takes one student a year. This year it took two by mistake.", hue: 0.62, nsfw: true),
        Novel(id: "n-lamp", title: "Lamplighter's Debt", author: "Corin Vale", blurb: "Owing a favour to the city's lamplighters is never cheap.", hue: 0.12, nsfw: false),
        Novel(id: "n-moss", title: "Moss and Meridian", author: "Juno Abara", blurb: "Two surveyors, one map, and a forest that keeps moving.", hue: 0.27, nsfw: false),
        Novel(id: "n-salt", title: "Salt Crown Regent", author: "Tamsin Rook", blurb: "A regent with no crown and a crown with no kingdom.", hue: 0.75, nsfw: false),
        Novel(id: "n-quill", title: "The Hundredth Quill", author: "Pell Arden", blurb: "A scribe copies the same book ninety-nine times. The hundredth copy is different.", hue: 0.9, nsfw: false),
    ]

    static let categories: [J] = [
        ["id": 1, "name": "Reading", "position": 0, "novelCount": 4],
        ["id": 2, "name": "Plan to read", "position": 1, "novelCount": 2],
        ["id": 3, "name": "Favourites", "position": 2, "novelCount": 1],
    ]

    /// The extra books (a series' second volume, two unread ones) come only with `-aiBooks`.
    /// `-longText`: with descriptions as long as real ones.
    static let books: [J] = {
        let arguments = ProcessInfo.processInfo.arguments
        let all = baseBooks + (arguments.contains("-aiBooks") ? SampleExtras.extraBooks : [])
        guard arguments.contains("-longText"), let long = novels.first(where: { $0.id == "n-ember" })?.blurb else { return all }
        return all.map { book in
            var book = book
            if book["description"] != nil { book["description"] = long }
            return book
        }
    }()

    private static let gap: Double? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-aiGap") else { return nil }
        return i + 1 < args.count ? Double(args[i + 1]) ?? 5 : 5
    }()

    private static let baseBooks: [J] = [
        ["id": "b-1", "title": "Notes from a Lighthouse", "author": "Ada Fenwick", "format": "epub", "activeRevisionId": "r1", "source": "shelf",
         "seriesTitle": "The Lighthouse Years", "seriesIndex": 1, "description": "Letters from a keeper who never once saw the ship she was waiting for.", "cover": "sample://b-1", "totalProgression": 0.42, "createdAt": iso(hoursAgo: 900), "updatedAt": iso(hoursAgo: 10),
         // `-aiGap`: last read five days ago, so opening it offers "previously on"; `-aiGap 20`: twenty.
         "lastReadAt": gap.map { iso(hoursAgo: $0 * 24) as Any } ?? NSNull() as Any],
        ["id": "b-2", "title": "The Patient Orchard", "author": "Lio Brandt", "format": "epub", "activeRevisionId": "r2", "source": "shelf", "totalProgression": 0.9, "finished": true, "createdAt": iso(hoursAgo: 900), "updatedAt": iso(hoursAgo: 10)],
    ]

    static func iso(hoursAgo: Double) -> String {
        ISO8601DateFormatter().string(from: Date().addingTimeInterval(-hoursAgo * 3600))
    }

    static func day(daysAgo: Int) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date().addingTimeInterval(Double(-daysAgo) * 86400))
    }

    static func summaryJSON(_ n: Novel, extra: [String: Any] = [:]) -> [String: Any] {
        var json: [String: Any] = [
            "id": n.id, "source": "lanternhall", "title": n.title, "cover": "sample://\(n.id)",
            "tags": ["Fantasy", "Adventure", "Slow Burn"], "nsfwCover": n.nsfw, "latestChapter": "Chapter \(chapterCount)",
            "status": n.id == "n-glass" ? "completed" : "ongoing",
        ]
        for (k, v) in extra { json[k] = v }
        return json
    }

    /// A tiny dictionary in the server's SQLite format, built on demand.
    static func dictionaryFile() -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sample-dict-\(UUID().uuidString).sqlite")
        var db: OpaquePointer?
        guard sqlite3_open(file.path, &db) == SQLITE_OK else { return Data() }
        let sql = """
        CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE senses (word TEXT, display TEXT, pos TEXT, sense INTEGER, gloss TEXT, synonyms TEXT);
        CREATE TABLE exceptions (inflected TEXT, base TEXT);
        CREATE TABLE pronunciations (word TEXT, ipa TEXT);
        INSERT INTO meta VALUES ('name', 'Sample English'), ('publisher', 'Novelette tests'), ('license', 'Invented for tests'), ('schemaVersion', '1');
        INSERT INTO senses VALUES
          ('burn', 'burn', 'verb', 1, 'to be on fire; to give off flames and heat', 'blaze, flame'),
          ('burn', 'burn', 'noun', 2, 'an injury caused by heat or fire', ''),
          ('map', 'map', 'noun', 1, 'a drawing of an area showing its features and how they relate', 'chart, plan'),
          ('lamplighter', 'lamplighter', 'noun', 1, 'a person who lights and tends street lamps', ''),
          ('city', 'city', 'noun', 1, 'a large and densely populated town', 'metropolis');
        INSERT INTO exceptions VALUES ('cities', 'city');
        INSERT INTO pronunciations VALUES ('burning', 'ˈbɝnɪŋ'), ('burn', 'bɝn'), ('map', 'mæp');
        """
        sqlite3_exec(db, sql, nil, nil, nil)
        sqlite3_close(db)
        defer { try? FileManager.default.removeItem(at: file) }
        return (try? Data(contentsOf: file)) ?? Data()
    }

    static func libraryJSON(_ n: Novel, index: Int) -> [String: Any] {
        summaryJSON(n, extra: [
            "addedAt": iso(hoursAgo: Double(max(500 - index * 30, index))),
            "lastReadAt": index < 5 ? iso(hoursAgo: Double(index * 7 + 1)) as Any : NSNull() as Any,
            "notifyNewChapters": index % 2 == 0, "autoDownloadNewChapters": index == 1,
            "categoryIds": index < 4 ? [1] : (index < 6 ? [2] : [3]),
            "unreadCount": SampleReads.unread(n.id, index < 7 ? [3, 0, 12, 2, 0, 5, 0][index] : index % 9),
        ])
    }

    /// What follows a launch argument.
    static func argument(_ flag: String) -> String? {
        let all = ProcessInfo.processInfo.arguments
        guard let i = all.firstIndex(of: flag), i + 1 < all.count else { return nil }
        return all[i + 1]
    }

    static func chapterSummaryJSON(novel: String, number: Int) -> [String: Any] {
        var json: [String: Any] = [
            "id": "\(novel)-c\(number)", "novelId": novel, "source": "lanternhall",
            "title": number == 1 ? "Chapter 1: The Cold City" : "Chapter \(number)", "number": number,
            "publishedAt": iso(hoursAgo: Double((chapterCount - number) * 30)),
        ]
        if SampleReads.isRead(novel, number) { json["lastReadAt"] = iso(hoursAgo: Double(50 - number)) }
        if number == 20 { json["hasImages"] = true }
        if number == 20 || number == 19 { json["cached"] = true }
        return json
    }

    /// `-otherDevice`: the place hasn't been asked for yet.
    nonisolated(unsafe) static var firstPlace = true

    /// `-readElsewhere`: the app has been in the background. Listened for from the first time it is asked.
    static var wasAway: Bool { _ = listening; return away }
    nonisolated(unsafe) private static var away = false
    nonisolated(unsafe) private static let listening: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in away = true }

    /// `-answersLater`: none is in before this.
    nonisolated(unsafe) static var answersFrom = Date.distantPast

    /// `-lateChapterList 6`: for so many seconds the server has no novel's chapters yet.
    private static let started = Date()
    static var unlisted: Bool {
        guard let late = argument("-lateChapterList").flatMap(Double.init) else { return false }
        return Date().timeIntervalSince(started) < late
    }

    /// `-bookPicture`: a picture at the start of each part.
    static let plate = ProcessInfo.processInfo.arguments.contains("-bookPicture")
        ? "<p><img alt=\"The harbour\" src=\"/api/v1/publications/b-1/assets/harbour\"></p>" : ""

    /// `-splitBook`: files that aren't chapters. One chapter starts two thirds into the first file and
    /// fills the second; the thanks are the third.
    static let splitBook = ProcessInfo.processInfo.arguments.contains("-splitBook")
    static let splitContents: [J] = [
        ["id": "nav-0", "title": "The Mapmaker", "resourceId": "res-0"],
        ["id": "nav-1", "title": "The Harbour Wall", "resourceId": "res-0", "fragment": "wall"],
        ["id": "nav-2", "title": "Acknowledgements", "resourceId": "res-2"],
    ]

    static let prose: [String] = [
        "The map was still warm when Wren unrolled it across the counting-house table, and the ink of the northern quarter had not yet stopped smoking.",
        "She weighted the corners with whatever was nearest: a brass inkwell, a cold teacup, the stub of a candle that had never once agreed to stay lit.",
        "“You drew this last night,” said the clerk. It was not a question, and she did not answer it.",
        "Outside, the bells of the lower town began their slow argument about the hour. Nobody in the city had trusted them for years, but everyone still listened.",
        "There is a particular kind of quiet that settles over a room when two people are both deciding how much to lie. Wren had learned to enjoy it.",
        "The clerk turned the map toward the window. In the grey light the burning streets looked almost peaceful, like embers banked for the night.",
        "“The cold city isn't on any chart,” he said at last. “Not one that survived, anyway.”",
        "“Then I'll be the first,” she said, and folded the map along creases that had not been there a moment before.",
        "They walked the length of the harbour wall without speaking. Gulls wheeled overhead, complaining about everything, which seemed fair.",
        "By the time the lamplighters came out, the plan had become something with edges. Not a good plan, but one that could be held.",
    ]

    /// The sample books' text: the same in every part, or one that names a cast (SampleCast).
    static func paragraphs(_ part: Int) -> [String] { SampleCast.enabled ? SampleCast.paragraphs(part: part) : prose + prose + prose }

    static func chapterJSON(_ id: String) -> [String: Any] {
        let parts = id.components(separatedBy: "-c")
        let novel = parts.first ?? "n-ember"
        let number = Int(parts.last ?? "1") ?? 1
        var paragraphs: [String] = []
        var blocks: [[String: Any]] = []
        func add(_ tag: String, _ text: String, html: String? = nil) {
            paragraphs.append(text)
            var b: [String: Any] = ["tag": tag, "text": text]
            if let html { b["html"] = html }
            blocks.append(b)
        }
        add("h2", "Part \(number): Embers")
        // `-chapterPicture`: one at the start of each chapter.
        if ProcessInfo.processInfo.arguments.contains("-chapterPicture") {
            add("p", "", html: "<img src=\"https://img.example.invalid/chart-\(number).png\" alt=\"A chart\">")
        }
        // `-shortNext`: the chapter after the one being read is much shorter.
        let rounds = number == 4 && ProcessInfo.processInfo.arguments.contains("-shortNext") ? 1 : 4
        for round in 0..<rounds {
            for (i, p) in prose.enumerated() {
                if round == 0 && i == 2 {
                    add("p", "It was, she thought, entirely too warm for a map.",
                        html: "It was, she thought, <em>entirely</em> too warm for a <strong>map</strong>.")
                }
                if round == 1 && i == 5 { add("blockquote", "Draw only what burns, and burn only what you have drawn.") }
                add("p", p)
            }
        }
        var json: [String: Any] = [
            "id": id, "novelId": novel, "source": "lanternhall", "title": number == 1 ? "Chapter 1: The Cold City" : "Chapter \(number)",
            "number": number, "url": "https://lanternhall.example.invalid/\(id)", "contentParagraphs": paragraphs, "contentBlocks": blocks, "wordCount": 1900, "estimatedMinutes": 8,
        ]
        if number > 1 { json["previousChapter"] = ["id": "\(novel)-c\(number - 1)", "title": "Chapter \(number - 1)", "number": number - 1] as J }
        if number < chapters(in: novel) { json["nextChapter"] = ["id": "\(novel)-c\(number + 1)", "title": "Chapter \(number + 1)", "number": number + 1] as J }
        return json
    }

    static func coverPNG(for url: String) -> Data {
        let id = url.replacingOccurrences(of: "sample://", with: "")
        let hue = byId[id]?.hue ?? 0.45
        let title = byId[id]?.title ?? (id == "b-1" ? "Notes from a Lighthouse" : id == "b-2" ? "The Patient Orchard" : nil)
            ?? SampleExtras.coverTitles[id] ?? id
        // Real covers are large; the big sample uses real-world sizes so decoding cost shows up.
        let size = large ? CGSize(width: 900, height: 1350) : CGSize(width: 300, height: 450)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            let top = UIColor(hue: hue, saturation: 0.55, brightness: 0.55, alpha: 1)
            let bottom = UIColor(hue: hue, saturation: 0.7, brightness: 0.25, alpha: 1)
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1])!
            ctx.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            UIColor(white: 1, alpha: 0.18).setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 60, y: 90, width: 180, height: 180))
            let style = NSMutableParagraphStyle(); style.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont(name: "Literata-Bold", size: 30) ?? UIFont.boldSystemFont(ofSize: 30),
                .foregroundColor: UIColor.white, .paragraphStyle: style,
            ]
            (title as NSString).draw(in: CGRect(x: 24, y: 300, width: size.width - 48, height: 140), withAttributes: attrs)
        }
        return image.pngData() ?? Data()
    }
}

/// The server's AI book tools, faked for the tours. `-aiState` picks a state: full (default),
/// empty (on, nothing written yet), off (turned off on the server), old (a server without
/// them), offline (their requests fail to connect) or error (the server answers 500).
enum SampleAI {
    static let state: String = {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-aiState"), i + 1 < args.count { return args[i + 1] }
        return "full"
    }()

    /// Recaps and tags come with the book itself, so they show even when the AI requests fail.
    static var hasData: Bool { ["full", "offline", "error"].contains(state) }

    static let model = "claude"

    static let recaps: [Int: String] = [
        0: "Wren unrolls a map of the northern quarter that is still smoking from the fire it foretold. The clerk asks her to chart the cold city, which no surviving map records, and she agrees before she has decided whether her gift is a warning or a cause.",
        1: "Wren and the clerk walk the harbour wall to the lower town, where the bells ring at the wrong hour. The harbour master grudgingly admits he owes her a favour, and by the time the lamplighters come out the two of them have a plan with edges.",
    ]

    /// The saved place is in Part 2, so only Part 1 is finished and recapped.
    static func withRecap(_ item: J, position: Int) -> J {
        guard hasData, position < 1, let text = recaps[position] else { return item }
        var item = item
        item["recap"] = ["text": text, "model": model, "generatedAt": Sample.iso(hoursAgo: 3)] as J
        item["line"] = "Wren unrolls a map that is still smoking, and agrees to chart the cold city."
        return item
    }

    static func previously(book: String, before: Int) -> J {
        var json: J = ["publicationId": book, "before": max(before, 0), "requestedBefore": before,
                       "available": false, "source": "none", "text": "", "sections": [J]()]
        // b-3 (with `-aiBooks`) has never been read: nothing of its own to recap.
        guard state == "full", before > 0, book != "b-3" else { return json }
        let sections = (0..<min(before, 2)).map { ["position": $0, "label": "Part \($0 + 1)", "recap": recaps[$0] ?? ""] as J }
        json["available"] = true
        json["sections"] = sections
        json["model"] = model
        json["generatedAt"] = Sample.iso(hoursAgo: 3)
        if before == 1 {
            // A stitched paragraph exists for exactly this boundary.
            json["source"] = "previously_on"
            json["text"] = "Wren showed the clerk a map of the northern quarter that was still smoking from the fire it foretold. He asked her to chart the cold city, a place no surviving map records, and she said yes before deciding whether her gift is a warning or a cause."
        } else {
            json["source"] = "recaps"
            json["text"] = sections.compactMap { $0["recap"] as? String }.joined(separator: "\n\n")
        }
        return json
    }

    static let names: [(String, String, Int, Int)] = [
        ("Wren Halloway", "A mapmaker at Lantern Hall whose maps show places shortly before they burn.", 0, 2),
        ("The clerk", "Brings Wren her commissions and asks her to chart the cold city.", 0, 2),
        ("Lantern Hall", "The counting-house where Wren has inked maps for eleven years.", 0, 1),
        ("The cold city", "A city that has never burned and that no surviving map records.", 0, 2),
        ("The lower-town bells", "Bells nobody trusts to keep the hour, though everyone still listens.", 0, 1),
        ("The lamplighters", "Keep a list of names nobody is allowed to read aloud.", 1, 1),
        ("The harbour master", "Owes Wren a favour he would rather forget.", 1, 1),
    ]

    static func who(book: String, upto: Int) -> J {
        if SampleCast.enabled, state == "full", book == "b-1" { return SampleCast.who(book: book, upto: upto) }
        var items: [J] = []
        if state == "full", book != "b-3" {
            for (name, description, position, mentions) in names where position <= upto {
                let first: J = ["position": position, "label": "Part \(position + 1)"]
                let kind = ["Lantern Hall": "group", "The lamplighters": "group", "The cold city": "place", "The lower-town bells": "term"][name] ?? "person"
                items.append(["name": name, "kind": kind, "description": description, "firstAppearance": first, "mentions": mentions])
            }
        }
        return ["publicationId": book, "upto": upto, "requestedUpto": upto, "items": items]
    }
}

/// The second set of AI tools, faked for the tours: a series' story so far, word explanations, the
/// two recommendation shelves and "Get it". `-aiBooks` adds the books they need; `-aiState empty`
/// makes everything "not written yet"; `-getState notfound|ratelimit|offline` breaks Get it.
enum SampleExtras {
    static var enabled: Bool { ProcessInfo.processInfo.arguments.contains("-aiBooks") }
    static let getState: String = {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-getState"), i + 1 < args.count { return args[i + 1] }
        return "ok"
    }()

    /// `-seriesGap`: the second volume of The Lighthouse Years isn't in the library.
    static let seriesGap = ProcessInfo.processInfo.arguments.contains("-seriesGap")

    /// `-openedOnly`: that second volume was opened once, and closed again at its cover.
    static let openedOnly = ProcessInfo.processInfo.arguments.contains("-openedOnly")

    static let extraBooks: [J] = [
        ["id": "b-3", "title": "Letters to the Keeper", "author": "Ada Fenwick", "format": "epub", "activeRevisionId": "r3", "source": "shelf",
         "seriesTitle": "The Lighthouse Years", "seriesIndex": seriesGap ? 3 : 2, "description": "The second winter at the light, and a reply at last.",
         "totalProgression": openedOnly ? 0.0 as Any : NSNull(), "tags": openedOnly ? ["Epistolary", "Literary Fiction", "Maritime", "Slow Burn", "Quiet", "Winter", "Found Family", "Small Community", "Isolation"] as Any : NSNull(),
         "cover": "sample://b-3", "createdAt": Sample.iso(hoursAgo: 40), "updatedAt": Sample.iso(hoursAgo: 40)],
        ["id": "b-4", "title": "The Salt Archive", "author": "Mira Okafor", "format": "epub", "activeRevisionId": "r4", "source": "shelf",
         "description": "A records clerk finds a drowned town's ledgers in a tide cave.", "cover": "sample://b-4",
         "createdAt": Sample.iso(hoursAgo: 300), "updatedAt": Sample.iso(hoursAgo: 300)],
        ["id": "b-5", "title": "A Map of Quiet Hours", "author": "Tomas Reyes", "format": "epub", "activeRevisionId": "r5", "source": "epub",
         "cover": "sample://b-5", "createdAt": Sample.iso(hoursAgo: 500), "updatedAt": Sample.iso(hoursAgo: 500)],
    ]

    static let model = SampleAI.model

    static let coverTitles = ["b-3": "Letters to the Keeper", "b-4": "The Salt Archive", "b-5": "A Map of Quiet Hours",
                              "d-101": "The Glass Lantern", "d-102": "Harbour of Small Hours", "d-103": "The Cartographer's Daughter",
                              "d-201": "The Glass Lantern", "d-202": "The Tide Clerk", "d-203": "Ninety Days of Ice", "d-204": "Harbour of Small Hours",
                              "d-205": "Letters Never Posted", "d-206": "The Beekeeper's Ledger", "d-207": "The Long Ascent",
                              "d-208": "Files from the Drowned Office", "d-209": "Salt and Signal",
                              "d-301": "What the Fog Kept", "d-302": "A Lamp for the Drowned Boats"]

    // MARK: Series

    static func seriesRecap(_ id: String) -> J {
        guard enabled, id == "b-3" else {
            let series: Any = id == "b-1" ? ["key": "s1", "title": "The Lighthouse Years", "volume": 1] as J : NSNull()
            return ["publicationId": id, "series": series,
                    "available": false, "items": [J](), "storySoFar": NSNull()]
        }
        let ready = SampleAI.state == "full"
        var first: J = ["publicationId": "b-1", "title": "Notes from a Lighthouse", "author": "Ada Fenwick", "volume": 1,
                        "coverage": "read-so-far", "status": ready ? "ready" : "pending"]
        if ready {
            first["recap"] = "Maren takes the keeper's post at Gull Rock and starts writing letters to a ship that was promised and never seen. The supply boat's skipper warns her the light has outlasted three keepers.\n\nThrough the first winter she keeps the lamp, mends the lens and argues with the gulls, and her letters grow from reports into a diary of everything she is not saying aloud.\n\nWho's who: Maren Holt, the keeper; Tobias Crane, the supply boat's skipper; the Harbour Board, who sent her."
            first["model"] = model
            first["generatedAt"] = Sample.iso(hoursAgo: 8)
        }
        let story: Any = ready ? ["text": "Maren Holt has kept the Gull Rock light through one hard winter, writing letters to a ship she was promised would come. Tobias Crane brings her supplies and the town's gossip; the Harbour Board sends nothing but instructions. By the time you stopped, she had begun to suspect the ship was never sent at all.", "model": model, "generatedAt": Sample.iso(hoursAgo: 8)] as J : NSNull()
        return ["publicationId": id, "series": ["key": "s1", "title": "The Lighthouse Years", "volume": 2] as J, "available": true,
                "items": [first], "storySoFar": story]
    }

    // MARK: Word bank

    private static let lock = NSLock()
    private static var saved: [String: J] = [:]
    private static var gets: [String: J] = [:]
    private static var made = 0
    private static var pickedAt: [String: Date] = [:]

    static func store(words: [J]) {
        lock.lock(); defer { lock.unlock() }
        for w in words { if let id = w["id"] as? String { saved[id] = w } }
    }

    static func forget(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        saved[id] = nil
    }

    static func words() -> [J] {
        lock.lock(); defer { lock.unlock() }
        return saved.values.map { w in
            var item = w
            item["updatedAt"] = Sample.iso(hoursAgo: 0.01)
            switch SampleAI.state {
            case "empty": item["status"] = "pending"
            case "error": item["status"] = "failed"
            default:
                item["status"] = "ready"
                let word = (w["word"] as? String ?? "").lowercased()
                item["enrichment"] = [
                    "meaning": word.hasPrefix("burn") ? "Here it means the map's streets are on fire as she draws them, not burnt long ago." : "Used here in its everyday sense.",
                    "sense": word.hasPrefix("burn") ? "verb: to be on fire; to give off flames and heat" : "a common word",
                    "example": "The last lamp was still *burning* when the boat came in.",
                    "hook": "Think of a candle: a flame that is **burning** is happening now.",
                    "model": model, "generatedAt": Sample.iso(hoursAgo: 0.01),
                ] as J
            }
            return item
        }
    }

    /// `-savedPassages`: highlights in a book and in a web novel, one kept by an older version, and a word.
    static var passages: [WordbankEntry] {
        guard ProcessInfo.processInfo.arguments.contains("-savedPassages") else { return [] }
        func at(_ days: Double) -> Date { Date().addingTimeInterval(-days * 86_400) }
        func inBook(_ words: String, _ part: Int, _ progression: Double, _ days: Double) -> WordbankEntry {
            WordbankEntry(kind: .passage, word: words, sentence: words, publicationId: "b-1", publicationTitle: "Notes from a Lighthouse",
                          resourceId: "res-\(part)", progression: progression, quoteHighlight: words, createdAt: at(days))
        }
        let ember = "The Ember Cartographer"
        return [
            WordbankEntry(kind: .passage, word: "Wren had learned to enjoy it.", sentence: "", publicationTitle: ember, createdAt: at(1),
                          chapter: ChapterSpot(novelId: "n-ember", chapterId: "n-ember-c1", title: "Chapter 1", offset: 1800)),
            inBook("a cold teacup", 2, 0.05, 2),
            inBook("the bells of the lower town", 0, 0.1, 3),
            WordbankEntry(kind: .passage, word: "the ink had not yet stopped smoking", sentence: "", publicationTitle: ember, createdAt: at(40)),
            WordbankEntry(kind: .word, word: "smoking", lemma: "smoke", sentence: "The ink had not yet stopped smoking.", publicationTitle: ember, createdAt: at(4),
                          chapter: ChapterSpot(novelId: "n-ember", chapterId: "n-ember-c1", title: "Chapter 1", offset: 110)),
        ]
    }

    // MARK: Shelves

    static func nextBooks() -> [J] {
        guard enabled, SampleAI.state == "full" else { return [] }
        return [
            ["publicationId": "b-3", "rank": 1, "reason": "the next book in The Lighthouse Years, picking up the following winter", "model": model,
             "title": "Letters to the Keeper", "author": "Ada Fenwick", "cover": "sample://b-3"],
            ["publicationId": "b-4", "rank": 2, "reason": "quiet literary mystery with a patient, coastal mood like Notes from a Lighthouse", "model": model,
             "title": "The Salt Archive", "author": "Mira Okafor", "cover": "sample://b-4"],
            ["publicationId": "b-5", "rank": 3, "reason": "short, gentle chapters for an evening", "model": model,
             "title": "A Map of Quiet Hours", "author": "Tomas Reyes", "cover": "sample://b-5"],
        ]
    }

    static func discover() -> [J] {
        guard enabled, SampleAI.state == "full" else { return [] }
        // `-discoverLanes`: as a server that sorts its suggestions by idea.
        if ProcessInfo.processInfo.arguments.contains("-discoverLanes") { return lanePicks }
        guard SampleBriefs.showsOtherPicks else { return firstPicks }
        return otherBooks.enumerated().map { i, b in b.merging(["rank": i + 1, "reason": "something you haven't been shown", "model": model]) { $1 } }
    }

    /// Mixed, as the server sends them: near ones, two ideas to the side, one idea further off.
    private static var lanePicks: [J] {
        let picks: [(title: String, author: String, year: Int, lane: String, idea: String?, reason: String)] = [
            ("The Glass Lantern", "Ilse Marrow", 2019, "close", nil,
             "You loved how Notes from a Lighthouse let silence do the talking. This keeper has a light that shows the drowned, and the same patience with what she won't look at."),
            ("The Tide Clerk", "Benno Ashdown", 2014, "sideways", "Work as a way of life",
             "A customs officer counts cargo for forty years and slowly counts himself out. The detail of the job carries the story, as the lamp does in yours."),
            ("Ninety Days of Ice", "Runa Solvik", 2020, "new", "Alone against the weather",
             "True diaries of a winter on a drifting station. No plot to speak of, but the loneliness you like has never been this cold."),
            ("Harbour of Small Hours", "Corin Vale", 2021, "close", nil,
             "Quiet night scenes in a port town, by the author of The Patient Orchard, which you gave five stars."),
            ("Letters Never Posted", "Amara Quill", 2011, "sideways", "Told in papers and letters",
             "A marriage told only through the letters neither of them sent. You read The Lighthouse Years for the letters; here they are all there is."),
            ("The Beekeeper's Ledger", "Tove Hallam", 2017, "sideways", "Work as a way of life",
             "One year of hives, weather and debts, kept in a ledger that starts to answer back."),
            ("The Long Ascent", "Idris Pell", 2008, "new", "Alone against the weather",
             "Two climbers, one rope and a decision told from both ends of it. Short, exact and hard to put down."),
            ("Files from the Drowned Office", "Kit Sorrow", 2023, "sideways", "Told in papers and letters",
             "Memos, minutes and one missing colleague: a ghost story filed in triplicate."),
            ("Salt and Signal", "Ilse Marrow", 2022, "close", nil,
             "A radio operator hears a ship that sank a century ago. Closest in mood to the chapters you lingered on last month."),
        ]
        return picks.enumerated().map { i, p in
            var b: J = ["hardcoverId": 201 + i, "title": p.title, "author": p.author, "year": p.year, "cover": "sample://d-\(201 + i)", "rating": 4.1,
                        "source": "ai", "rank": i + 1, "reason": p.reason, "model": model, "lane": p.lane, "tags": ["Literary Fiction"],
                        "description": "A made-up book for the tours, with a short synopsis of its own."]
            if let idea = p.idea { b["idea"] = idea }
            return b
        }
    }

    private static var firstPicks: [J] {
        [
            ["hardcoverId": 101, "slug": "the-glass-lantern", "url": "https://hardcover.app/books/the-glass-lantern", "title": "The Glass Lantern",
             "author": "Ilse Marrow", "year": 2019, "cover": "sample://d-101", "rating": 4.21, "tags": ["Fantasy", "Slow Burn", "Maritime"],
             "source": "want-to-read", "rank": 1, "reason": "on your Want to Read list, and the same patient seaside mood", "model": model,
             "description": "A lamp that shows the drowned. A keeper who will not look. On a coast where every ship is someone's last, Mara Fenn tends the one light the harbour fears, until a stranger asks her to lend it out for a single night."],
            ["hardcoverId": 102, "title": "Harbour of Small Hours", "author": "Corin Vale", "year": 2021, "cover": "sample://d-102", "rating": 3.94,
             "tags": ["Literary Fiction"], "source": "similar", "rank": 2, "reason": "similar to The Patient Orchard, which you rated highly", "model": model],
            ["hardcoverId": 103, "title": "The Cartographer's Daughter", "author": "Juno Abara", "year": 2016, "cover": "sample://d-103",
             "rating": 4.05, "source": "similar", "rank": 3, "reason": "maps, secrets and a quiet coastal town", "model": model],
        ]
    }

    /// The whole pool: the picks plus books found by author, series and genre.
    static func catalog() -> [J] {
        guard enabled, SampleAI.state == "full" else { return [] }
        let shelfOnly: Set<String> = ["rank", "reason", "model"]
        var all: [J] = firstPicks.map { (book: J) -> J in book.filter { !shelfOnly.contains($0.key) } }
        all += otherBooks
        all += seriesPool
        return all
    }

    private static var otherBooks: [J] {
        [
            ["hardcoverId": 104, "title": "Salt and Signal", "author": "Ilse Marrow", "year": 2022, "cover": "sample://d-104", "rating": 4.1,
             "tags": ["Fantasy", "Maritime"], "source": "author", "vibe": "Storm-lit and tender: a radio operator hears a ship that sank a century ago."],
            ["hardcoverId": 105, "title": "The Ninth Bell", "author": "Petra Lune", "year": 2025, "cover": "sample://d-105", "rating": 3.8,
             "tags": ["Horror", "Slow Burn"], "source": "genre-new", "vibe": "A quiet dread that tightens chapter by chapter."],
            ["hardcoverId": 106, "title": "Orchard Year", "author": "Corin Vale", "year": 2018, "cover": "sample://d-106", "rating": 4.3,
             "tags": ["Literary Fiction", "Slow Burn"], "source": "genre-popular"],
        ]
    }

    /// What Hardcover finds for the series: one that is here, two that aren't, and somebody else's.
    static let hardcoverHits: [J] = [
        ["bookId": 300, "title": "Notes from a Lighthouse", "authors": ["Ada Fenwick"], "year": 2016],
        ["bookId": 301, "title": "What the Fog Kept", "authors": ["Ada Fenwick"], "year": 2018, "slug": "what-the-fog-kept", "coverUrl": "sample://d-301"],
        ["bookId": 302, "title": "A Lamp for the Drowned Boats", "authors": ["Ada Fenwick"], "year": 2022, "coverUrl": "sample://d-302"],
        ["bookId": 303, "title": "Lighthouse Years", "authors": ["Per Holm"], "year": 1998],
    ]

    /// `-seriesPool`: the server knows which one is the missing volume.
    static var seriesPool: [J] {
        guard ProcessInfo.processInfo.arguments.contains("-seriesPool") else { return [] }
        return [["hardcoverId": 301, "title": "What the Fog Kept", "author": "Ada Fenwick", "year": 2018, "cover": "sample://d-301", "source": "series",
                 "description": "The second winter at the light, told in the letters that did arrive.", "seriesTitle": "Lighthouse Years", "seriesPosition": 2]]
    }

    // MARK: Get it

    static let arrivedId = "b-6"
    static let arrivedBook: J = ["id": arrivedId, "title": "The Glass Lantern", "author": "Ilse Marrow", "format": "epub", "activeRevisionId": "r6",
                                 "source": "epub", "cover": "sample://d-101", "createdAt": Sample.iso(hoursAgo: 0), "updatedAt": Sample.iso(hoursAgo: 0)]

    static func search(_ body: J) -> J {
        lock.lock(); defer { lock.unlock() }
        made += 1
        let id = "g\(made)"
        let title = body["title"] as? String ?? ""
        var r: J = ["id": id, "title": title, "author": body["author"] ?? "", "hardcoverId": body["hardcoverId"] ?? NSNull(),
                    "pick": NSNull(), "createdAt": Sample.iso(hoursAgo: 0), "updatedAt": Sample.iso(hoursAgo: 0)]
        if getState == "notfound" {
            r["status"] = "not_found"
            r["candidates"] = [J]()
        } else {
            r["status"] = "choose"
            r["detail"] = "pick one to send it to the download client"
            r["candidates"] = [
                ["id": "c1", "title": "\(title) [MOBI]", "author": body["author"] ?? "", "format": "mobi", "size": "2.1 MiB", "seeders": 310, "leechers": 1, "language": "ENG"],
                ["id": "c2", "title": "\(title) (Illustrated Edition) [EPUB] [VIP]", "author": body["author"] ?? "", "format": "epub", "size": "7.0 MiB",
                 "seeders": 85, "leechers": 0, "freeleech": true, "vip": true, "language": "ENG"],
                ["id": "c3", "title": "\(title) [EPUB]", "author": body["author"] ?? "", "format": "epub", "size": "1.4 MiB", "seeders": 120, "leechers": 2, "language": "ENG"],
                ["id": "c4", "title": "\(title) — Audiobook [M4B]", "author": body["author"] ?? "", "format": "m4b", "size": "412 MiB", "seeders": 0, "leechers": 0, "language": "ENG"],
            ] as [J]
        }
        gets[id] = r
        return r
    }

    static func pick(_ id: String, candidate: String) -> J {
        lock.lock(); defer { lock.unlock() }
        guard var r = gets[id] else { return [:] }
        let picked = (r["candidates"] as? [J])?.first { $0["id"] as? String == candidate }
        r["status"] = "sent"
        r["pick"] = ["candidateId": candidate, "title": picked?["title"] ?? ""] as J
        gets[id] = r
        pickedAt[id] = Date()
        return current(r)
    }

    static func cancel(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        gets[id] = nil
    }

    /// A picked request moves on by itself: sent, then ingesting, then in the library.
    private static func current(_ r: J) -> J {
        guard let id = r["id"] as? String, let at = pickedAt[id] else { return r }
        var r = r
        let elapsed = Date().timeIntervalSince(at)
        // Only the first book of the sample arrives; another stays with the seedbox.
        if (r["title"] as? String) != (arrivedBook["title"] as? String) { return r }
        if elapsed > 20 { r["status"] = "available"; r["publicationId"] = arrivedId }
        else if elapsed > 10 { r["status"] = "ingesting" }
        r["updatedAt"] = Sample.iso(hoursAgo: 0)
        return r
    }

    static func request(_ id: String) -> J? {
        lock.lock(); defer { lock.unlock() }
        return gets[id].map(current)
    }

    static func requests() -> [J] {
        lock.lock(); defer { lock.unlock() }
        return gets.values.map(current)
    }
}

/// Single questions and "Explain", faked for the UI tours. `-askState` picks: default, failed,
/// ratelimit, off, or slow (never finishes).
enum SampleAsk {
    static let state: String = {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-askState"), i + 1 < args.count { return args[i + 1] }
        return "default"
    }()

    private struct AskRecord {
        var id: String
        var book: String
        var question: String
        var status: String
        var answer: String?
        var citations: [J]?
        var model: String?
        var error: String?
        var createdAt: String
        var answeredAt: String?
        var polls: Int = 0

        var json: J {
            var out: J = [
                "id": id,
                "publicationId": book,
                "question": question,
                "status": status,
                "createdAt": createdAt,
            ]
            if let answer { out["answer"] = answer }
            if let citations { out["citations"] = citations }
            if let model { out["model"] = model }
            if let error { out["error"] = error }
            if let answeredAt { out["answeredAt"] = answeredAt }
            return out
        }
    }

    private struct ExplainRecord {
        var id: String
        var book: String
        var position: Int
        var selectedText: String
        var status: String
        var explanation: String?
        var model: String?
        var error: String?
        var cached: Bool
        var createdAt: String
        var answeredAt: String?
        var polls: Int = 0

        var json: J {
            var out: J = [
                "id": id,
                "publicationId": book,
                "position": position,
                "selectedText": selectedText,
                "status": status,
                "cached": cached,
                "createdAt": createdAt,
            ]
            if let explanation { out["explanation"] = explanation }
            if let model { out["model"] = model }
            if let error { out["error"] = error }
            if let answeredAt { out["answeredAt"] = answeredAt }
            return out
        }
    }

    private static let lock = NSLock()
    private static var nextAskNumber = 1
    private static var nextExplainNumber = 1
    private static var asksById: [String: AskRecord] = [
        "ask-0": AskRecord(
            id: "ask-0",
            book: "b-1",
            question: "Why does the clerk want Wren to draw the cold city?",
            status: "done",
            answer: "Every map Wren inks shows a place that is about to burn [1], and the clerk tells her the cold city does not appear on any surviving chart [2].",
            citations: [
                [
                    "number": 1,
                    "position": 0,
                    "sectionLabel": "Part 1",
                    "snippet": "The map was still warm when Wren unrolled it across the counting-house table.",
                    "locator": [
                        "revisionId": "r1",
                        "resourceId": "res-0",
                        "href": "ch0.xhtml",
                        "position": 0,
                        "progression": 0.05,
                        "totalProgression": 0.02,
                        "highlight": "The map was still warm when Wren unrolled it",
                    ] as J,
                    "score": 0.92,
                ] as J,
                [
                    "number": 2,
                    "position": 0,
                    "sectionLabel": "Part 1",
                    "snippet": "“The cold city isn't on any chart,” he said at last.",
                    "locator": [
                        "revisionId": "r1",
                        "resourceId": "res-0",
                        "href": "ch0.xhtml",
                        "position": 0,
                        "progression": 0.25,
                        "totalProgression": 0.08,
                        "highlight": "“The cold city isn't on any chart,” he said",
                    ] as J,
                    "score": 0.88,
                ] as J,
            ],
            model: SampleAI.model,
            createdAt: Sample.iso(hoursAgo: 2),
            answeredAt: Sample.iso(hoursAgo: 1.9)
        ),
    ]
    private static var askOrder: [String] = ["ask-0"]
    private static var explainsById: [String: ExplainRecord] = [:]
    private static var explainCache: [String: String] = [:]

    static func asks(book: String) -> (Int, J) {
        if state == "off" { return (501, ["error": "feature off"]) }
        lock.lock(); defer { lock.unlock() }
        // Server sends newest first; the app sorts oldest first itself.
        let list = askOrder.reversed().compactMap { asksById[$0] }.filter { $0.book == book }.map(\.json)
        return (200, ["items": list])
    }

    static func postAsk(book: String, body: J) -> (Int, J) {
        switch state {
        case "off": return (501, ["error": "feature off"])
        case "ratelimit": return (429, ["error": "too many requests"])
        default: break
        }
        let raw = (body["question"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, raw.count <= 500 else { return (400, ["error": "invalid question"]) }
        lock.lock(); defer { lock.unlock() }
        let id = "ask-\(nextAskNumber)"
        nextAskNumber += 1
        let record = AskRecord(
            id: id,
            book: book,
            question: raw,
            status: "queued",
            createdAt: Sample.iso(hoursAgo: 0)
        )
        asksById[id] = record
        askOrder.append(id)
        return (202, record.json)
    }

    static func getAsk(id: String) -> (Int, J) {
        if state == "off" { return (501, ["error": "feature off"]) }
        lock.lock(); defer { lock.unlock() }
        guard var record = asksById[id] else { return (404, ["error": "not found"]) }
        if record.status == "done" || record.status == "failed" { return (200, record.json) }
        record.polls += 1
        switch state {
        case "slow":
            record.status = "running"
        case "failed":
            if record.polls >= 2 {
                record.status = "failed"
                record.error = "The model timed out before finishing."
            } else {
                record.status = "queued"
            }
        default:
            if record.polls >= 2 {
                record.status = "done"
                record.answer = "Wren's ink stays warm when she draws a place about to burn [1], and by dusk she and the clerk walk the harbour wall with a plan [2]."
                record.citations = [
                    [
                        "number": 1,
                        "position": 0,
                        "sectionLabel": "Part 1",
                        "snippet": "The map was still warm when Wren unrolled it across the counting-house table.",
                        "locator": [
                            "revisionId": "r1",
                            "resourceId": "res-0",
                            "href": "ch0.xhtml",
                            "position": 0,
                            "progression": 0.05,
                            "totalProgression": 0.02,
                            "highlight": "The map was still warm when Wren unrolled it",
                        ] as J,
                        "score": 0.91,
                    ] as J,
                    [
                        "number": 2,
                        "position": 1,
                        "sectionLabel": "Part 2",
                        "snippet": "They walked the length of the harbour wall without speaking.",
                        "locator": [
                            "revisionId": "r1",
                            "resourceId": "res-1",
                            "href": "ch1.xhtml",
                            "position": 1,
                            "progression": 0.25,
                            "totalProgression": 0.42,
                            "highlight": "They walked the length of the harbour wall",
                        ] as J,
                        "score": 0.86,
                    ] as J,
                ]
                record.model = SampleAI.model
                record.answeredAt = Sample.iso(hoursAgo: 0)
            } else {
                record.status = "queued"
            }
        }
        asksById[id] = record
        return (200, record.json)
    }

    static func postExplain(book: String, body: J) -> (Int, J) {
        switch state {
        case "off": return (501, ["error": "feature off"])
        case "ratelimit": return (429, ["error": "too many requests"])
        default: break
        }
        let text = (body["selectedText"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 1500 else { return (400, ["error": "invalid selection"]) }
        let locator = body["locator"] as? J
        let resourceId = locator?["resourceId"] as? String ?? "res-0"
        let position = Int(resourceId.split(separator: "-").last ?? "") ?? 0

        lock.lock(); defer { lock.unlock() }
        let cacheKey = "\(book)|\(text)"
        if state == "default", let existingId = explainCache[cacheKey], var existing = explainsById[existingId] {
            if existing.status == "done" {
                existing.cached = true
                return (200, existing.json)
            }
            return (202, existing.json)
        }
        let id = "exp-\(nextExplainNumber)"
        nextExplainNumber += 1
        let record = ExplainRecord(
            id: id,
            book: book,
            position: position,
            selectedText: text,
            status: "queued",
            cached: false,
            createdAt: Sample.iso(hoursAgo: 0)
        )
        explainsById[id] = record
        explainCache[cacheKey] = id
        return (202, record.json)
    }

    static func getExplain(id: String) -> (Int, J) {
        if state == "off" { return (501, ["error": "feature off"]) }
        lock.lock(); defer { lock.unlock() }
        guard var record = explainsById[id] else { return (404, ["error": "not found"]) }
        if record.status == "done" || record.status == "failed" { return (200, record.json) }
        record.polls += 1
        switch state {
        case "slow":
            record.status = "running"
        case "failed":
            if record.polls >= 2 {
                record.status = "failed"
                record.error = "The model timed out before finishing."
            } else {
                record.status = "queued"
            }
        default:
            if record.polls >= 2, Date() >= Sample.answersFrom {
                record.status = "done"
                record.explanation = "Wren's maps carry the heat of the fires they foretell, so the ink is still warm and smoking even as she unrolls the parchment on the counting-house table."
                record.model = SampleAI.model
                record.answeredAt = Sample.iso(hoursAgo: 0)
            } else {
                record.status = "queued"
            }
        }
        explainsById[id] = record
        return (200, record.json)
    }
}

/// Fakes for the four AI discovery endpoints: Find in Book / Search Inside Books,
/// the people's ties, books for a mood, and Year in Books.
enum SampleDiscovery {
    private static func arg(_ flag: String, default value: String) -> String {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: flag), i + 1 < args.count { return args[i + 1] }
        return value
    }

    static var findState: String { arg("-findState", default: "default") }
    static var pickState: String { arg("-pickState", default: "default") }
    static var wrappedState: String { arg("-wrappedState", default: "default") }

    private static let lock = NSLock()
    private static var pickPolls: [String: Int] = [:]

    // MARK: Find

    static func find(book: String?, query: String) -> J {
        let index: J = findState == "building"
            ? ["indexed": 1, "total": 3]
            : ["indexed": 3, "total": 3]

        if findState == "none" {
            return [
                "query": query,
                "mode": "semantic",
                "booksSearched": book == nil ? 2 : 1,
                "results": [J](),
                "index": index,
            ]
        }

        let b1Results: [J] = [
            [
                "publicationId": "b-1",
                "title": "Notes from a Lighthouse",
                "position": 0,
                "sectionLabel": "Part 1",
                "snippet": "The map was still warm when Wren unrolled it across the counting-house table, and the ink of the northern quarter had not yet stopped smoking.",
                "sentence": "The map was still warm when Wren unrolled it across the counting-house table, and the ink of the northern quarter had not yet stopped smoking.",
                "score": 0.94,
                "match": "semantic",
                "locator": [
                    "revisionId": "r1",
                    "resourceId": "res-0",
                    "href": "ch0.xhtml",
                    "position": 0,
                    "progression": 0.05,
                    "totalProgression": 0.02,
                    "highlight": "The map was still warm when Wren unrolled it",
                ] as J,
            ] as J,
            [
                "publicationId": "b-1",
                "title": "Notes from a Lighthouse",
                "position": 1,
                "sectionLabel": "Part 2",
                "snippet": "…They walked the length of the harbour wall without speaking. Gulls wheeled overhead, complaining about everything…",
                "sentence": "They walked the length of the harbour wall without speaking.",
                "score": 0.87,
                "match": "semantic",
                "locator": [
                    "revisionId": "r1",
                    "resourceId": "res-1",
                    "href": "ch1.xhtml",
                    "position": 1,
                    "progression": 0.28,
                    "totalProgression": 0.42,
                    "highlight": "They walked the length of the harbour wall",
                ] as J,
            ] as J,
        ]

        if let book {
            let filtered = book == "b-1" ? b1Results : []
            return [
                "query": query,
                "mode": "semantic",
                "booksSearched": 1,
                "results": filtered,
                "index": index,
            ]
        }

        let b2Results: [J] = [
            [
                "publicationId": "b-2",
                "title": "The Patient Orchard",
                "position": 0,
                "sectionLabel": "Part 1",
                "snippet": "In the grey light the pruned orchard trees looked like maps drawn in charcoal against the frost.",
                "sentence": "In the grey light the pruned orchard trees looked like maps drawn in charcoal against the frost.",
                "score": 0.82,
                "match": "semantic",
                "locator": [
                    "revisionId": "r2",
                    "resourceId": "res-0",
                    "href": "ch0.xhtml",
                    "position": 0,
                    "progression": 0.14,
                    "totalProgression": 0.10,
                    "highlight": "the pruned orchard trees looked like maps drawn in charcoal",
                ] as J,
            ] as J,
        ]

        return [
            "query": query,
            "mode": "semantic",
            "booksSearched": 2,
            "results": b1Results + b2Results,
            "index": index,
        ]
    }

    // MARK: Relations

    static func relations(book: String) -> J {
        guard SampleAI.state == "full", book == "b-1" else {
            return ["publicationId": book, "upto": 0, "requestedUpto": 0, "nodes": [J](), "edges": [J]()]
        }
        if SampleCast.enabled { return SampleCast.relations(book: book) }
        let part1: J = ["position": 0, "label": "Part 1"]
        let nodes: [J] = [
            ["name": "Wren Halloway", "description": "A mapmaker at Lantern Hall.", "firstAppearance": part1],
            ["name": "The clerk", "description": "Brings Wren her commissions.", "firstAppearance": part1],
            ["name": "Lantern Hall", "description": "The counting-house.", "firstAppearance": part1],
            ["name": "The cold city", "description": "A city on no surviving chart.", "firstAppearance": part1],
            ["name": "The lower-town bells", "description": "Bells nobody trusts to keep the hour.", "firstAppearance": part1],
        ]
        let edges: [J] = [
            ["a": "Wren Halloway", "b": "The clerk", "kind": "works-for", "label": "inked commissions", "directed": true, "since": part1],
            ["a": "Wren Halloway", "b": "The clerk", "kind": "ally", "label": "quiet partnership", "directed": false, "since": part1],
            ["a": "Wren Halloway", "b": "Lantern Hall", "kind": "works-for", "label": "eleven years", "directed": true, "since": part1],
            ["a": "The clerk", "b": "Lantern Hall", "kind": "works-for", "label": "counting-house clerk", "directed": true, "since": part1],
            ["a": "Wren Halloway", "b": "The cold city", "kind": "other", "label": "charted from smoke", "directed": false, "since": part1],
        ]
        return [
            "publicationId": book,
            "upto": 0,
            "requestedUpto": 0,
            "nodes": nodes,
            "edges": edges,
        ]
    }

    // MARK: Books for a mood

    static func pick(mood: String) -> J {
        lock.lock()
        let count = pickPolls[mood, default: 0] + 1
        pickPolls[mood] = count
        lock.unlock()

        let quickItems: [J] = [
            [
                "publicationId": "b-1",
                "title": "Notes from a Lighthouse",
                "author": "Ada Fenwick",
                "cover": "sample://b-1",
                "lengthChars": 280_000,
                "estHours": 3.4,
                "reason": "short coastal letters matching the mood",
            ],
            [
                "publicationId": "b-2",
                "title": "The Patient Orchard",
                "author": "Lio Brandt",
                "cover": "sample://b-2",
                "lengthChars": 240_000,
                "estHours": 2.9,
                "reason": "quiet seasonal pace in your library",
            ],
        ]

        let realItems: [J] = [
            [
                "publicationId": "b-2",
                "title": "The Patient Orchard",
                "author": "Lio Brandt",
                "cover": "sample://b-2",
                "lengthChars": 240_000,
                "estHours": 3.0,
                "reason": "unhurried chapters set in a winter orchard, tailored to “\(mood)”",
            ],
            [
                "publicationId": "b-1",
                "title": "Notes from a Lighthouse",
                "author": "Ada Fenwick",
                "cover": "sample://b-1",
                "lengthChars": 280_000,
                "estHours": 3.4,
                "reason": "intimate epistolary mystery with quiet maritime tension",
            ],
        ]

        switch pickState {
        case "limited":
            return [
                "mood": mood,
                "items": [J](),
                "pending": false,
                "limited": true,
                "error": "Too many picks this hour. Try again later.",
            ]
        case "fallback":
            return [
                "mood": mood,
                "items": quickItems,
                "pending": false,
                "fallback": true,
            ]
        case "slow":
            return [
                "mood": mood,
                "items": quickItems,
                "pending": true,
                "model": SampleAI.model,
            ]
        default:
            if count == 1 {
                return [
                    "mood": mood,
                    "items": quickItems,
                    "pending": true,
                    "model": SampleAI.model,
                ]
            }
            return [
                "mood": mood,
                "items": realItems,
                "pending": false,
                "model": SampleAI.model,
            ]
        }
    }

    // MARK: Wrapped (Year in Books)

    static func wrapped(year: Int) -> J {
        let currentYear = Calendar.current.component(.year, from: Date())
        if wrappedState == "empty" || year > currentYear || year <= currentYear - 2 {
            return [
                "period": ["key": "\(year)", "kind": "year", "from": "\(year)-01-01", "to": "\(year)-12-31"] as J,
                "booksFinished": [J](),
            ]
        }

        if year == currentYear - 1 {
            let b2: J = [
                "publicationId": "b-2",
                "title": "The Patient Orchard",
                "author": "Lio Brandt",
                "cover": "sample://b-2",
                "startedAt": "\(year)-10-01T10:00:00Z",
                "finishedAt": "\(year)-10-12T20:00:00Z",
                "rating": 4.5,
                "pages": 312,
                "chars": 490_000,
            ]
            return [
                "period": ["key": "\(year)", "kind": "year", "from": "\(year)-01-01", "to": "\(year)-12-31"] as J,
                "booksFinished": [b2],
                "pagesOrChars": ["chars": 490_000, "pages": 312, "pagesEstimated": true] as J,
                "hoursRead": 9.0,
                "readingDays": 14,
                "topAuthors": [["name": "Lio Brandt", "count": 1] as J],
                "longestBook": b2,
                "summary": ["status": "ready", "text": "A quieter year of reading, anchored by The Patient Orchard."] as J,
            ]
        }

        let b1: J = [
            "publicationId": "b-1",
            "title": "Notes from a Lighthouse",
            "author": "Ada Fenwick",
            "cover": "sample://b-1",
            "startedAt": "\(year)-08-10T09:00:00Z",
            "finishedAt": "\(year)-08-22T18:00:00Z",
            "rating": 5.0,
            "pages": 428,
            "chars": 680_000,
        ]
        let b2: J = [
            "publicationId": "b-2",
            "title": "The Patient Orchard",
            "author": "Lio Brandt",
            "cover": "sample://b-2",
            "startedAt": "\(year)-03-02T10:00:00Z",
            "finishedAt": "\(year)-03-05T21:00:00Z",
            "rating": 4.5,
            "pages": 312,
            "chars": 560_000,
        ]
        let summary: J = wrappedState == "pending"
            ? ["status": "pending"]
            : ["status": "ready", "text": "You spent \(year) with quiet coastal stories and patient mysteries, reading across thirty-four days and finishing two memorable books."]

        return [
            "period": ["key": "\(year)", "kind": "year", "from": "\(year)-01-01", "to": "\(year)-12-31"] as J,
            "booksFinished": [b1, b2],
            "booksStarted": [b1, b2],
            "pagesOrChars": ["chars": 1_240_000, "pages": 740, "pagesEstimated": false] as J,
            "hoursRead": 18.5,
            "readingDays": 34,
            "longestStreak": ["days": 9, "from": "\(year)-08-10", "to": "\(year)-08-18"] as J,
            "busiestMonth": ["month": "\(year)-08", "readingDays": 15, "booksFinished": 1] as J,
            "topGenres": [["name": "Literary Fiction", "count": 2] as J, ["name": "Maritime", "count": 1] as J],
            "topAuthors": [["name": "Ada Fenwick", "count": 1] as J, ["name": "Lio Brandt", "count": 1] as J],
            "longestBook": b1,
            "fastestFinish": b2,
            "topRated": [b1, b2],
            "summary": summary,
        ]
    }
}
