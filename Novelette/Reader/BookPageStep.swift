import WebKit

/// Moving a book's page by one without telling anyone: the place counts only once the turn does.
enum BookPageStep: String {
    case moved, edge
    /// The page didn't answer: still loading, or its process has gone. Says nothing about edges.
    case failed

    @MainActor
    static func peek(_ dir: Int, in web: WKWebView) async -> BookPageStep {
        let answer = try? await web.callAsyncJavaScript(
            "if (atEdge(dir)) return 'edge'; if (!peekStep(dir)) return 'failed'; await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))); return 'moved';",
            arguments: ["dir": dir], in: nil, contentWorld: .page)
        return (answer as? String).flatMap(BookPageStep.init) ?? .failed
    }
}
