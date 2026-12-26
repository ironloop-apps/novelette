import SwiftUI

// People: everyone met so far, the ones on this page first. A row opens the person's card, the map
// is one tap away, places and things have their own side, and in a new volume the people of the
// books before are there from the first page. Which part somebody is in is decided in
// Core/PeopleList.swift.

struct PeopleView: View {
    @Environment(\.dismiss) private var dismiss
    let ai: BookAISession
    let people: BookPeople
    let doors: PersonDoors
    /// Whether the map is offered at all.
    let mapped: Bool
    @State private var query = ""
    @State private var things = false
    @State private var castMap: CastMapSource?
    @State private var showCastMap = false

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let places = people.items.filter { !PeopleListLogic.isPerson($0) }
        let found = searching ? PeopleListLogic.search(query, in: people.known) : []
        NavigationStack {
            List {
                Group {
                    if searching {
                        Section { ForEach(found, id: \.name) { row($0) } }
                    } else {
                        if !places.isEmpty { Section { side }.listSectionSpacing(.compact) }
                        if things, !places.isEmpty {
                            Section { ForEach(places, id: \.name) { row($0) } } footer: { footnote }
                        } else {
                            sections
                        }
                    }
                }
                .readerCards()
            }
            // The switch sits right under the search field, without the room a first card gets.
            .contentMargins(.top, places.isEmpty || searching ? nil : 8, for: .scrollContent)
            .accessibilityIdentifier("who.list")
            .readerSurfaceInside()
            .overlay { if searching, found.isEmpty { ContentUnavailableView.search(text: query) } else if people.known.isEmpty { waiting } }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Names")
            .navigationTitle("People")
            .modifier(Subtitle(text: ai.who.flatMap { people.label($0.upto) }.map { "Up to \($0)" }))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if castMap != nil {
                        Button { castMap?.start = nil; showCastMap = true } label: { Label("Cast Map", systemImage: "point.3.connected.trianglepath.dotted") }
                            .accessibilityIdentifier("people.map")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("who.done")
                }
            }
            .task(id: people.known.count) { await people.look() }
            .task(id: ai.who?.upto) {
                guard mapped else { return }
                await ai.loadRelations()
                castMap = CastMapSource.make(relations: ai.relations, who: ai.who, label: people.label)
            }
            .castMap(isPresented: $showCastMap, source: castMap, people: people, doors: leaving)
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: Parts

    private var side: some View {
        Picker("Shows", selection: $things) {
            Text("People").tag(false)
            Text("Places and Things").tag(true)
        }
        .pickerStyle(.segmented)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
        .accessibilityIdentifier("people.side")
    }

    @ViewBuilder private var sections: some View {
        let parts = PeopleListLogic.sections(people.items, earlier: people.earlier, here: people.here)
        ForEach(parts) { part in
            Section {
                ForEach(part.people, id: \.name) { row($0) }
            } header: {
                Text(title(part.part)).textCase(nil).accessibilityIdentifier("people.part.\(part.part.rawValue)")
            } footer: {
                if part.id == parts.last?.id { footnote }
            }
        }
        if people.items.isEmpty, !parts.isEmpty {
            // Only the books before have anybody yet: said once, under them.
            Text(ai.whoState.reason(.names)).font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear).accessibilityIdentifier("ai.waiting")
        }
    }

    /// One volume before this one has a name; several are "earlier books".
    private func title(_ part: PeopleListLogic.Part) -> String {
        let books = Set(people.earlier.map(\.book))
        return part == .earlier && books.count == 1 ? "From \(books.first ?? "")" : part.title
    }

    private var footnote: some View {
        Text("Only from what you've read. \(RecapLogic.attribution(ai.who?.model)); it can make mistakes.")
    }

    /// Nobody yet: why, instead of an empty list.
    @ViewBuilder private var waiting: some View {
        if ai.whoState == .loading {
            ProgressView().accessibilityIdentifier("ai.waiting")
        } else {
            ContentUnavailableView {
                Label("Nobody Yet", systemImage: ai.whoState == .offline ? "wifi.exclamationmark" : "person.2")
            } description: {
                Text(ai.whoState.reason(.names)).accessibilityIdentifier("ai.waiting")
            } actions: {
                if ai.whoState == .offline || ai.whoState == .failed {
                    Button("Try Again") { ai.retryIfFailed() }.glassButton().accessibilityIdentifier("ai.retry")
                }
            }
        }
    }

    private func row(_ item: PublicationWho.Item) -> some View {
        NavigationLink { PersonPage(name: item.name, people: people, doors: opening) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.headline)
                if let description = item.description, !description.isEmpty { Text(description).font(.subheadline) }
                if let line = RecapLogic.appearanceLine(item, label: people.label) {
                    Text(line).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
        }
        .accessibilityIdentifier("who.item.\(item.name)")
    }

    // MARK: Ways out

    /// The map comes up over this list, so the list is there again after it.
    private var opening: PersonDoors {
        var doors = self.doors
        doors.map = castMap == nil ? nil : { name in castMap?.start = name; showCastMap = true }
        return doors
    }

    /// From the map over this list: that goes first, then the list with whatever it leads to.
    private var leaving: PersonDoors {
        func after(_ work: @escaping @MainActor () -> Void) {
            showCastMap = false
            Task { @MainActor in try? await Task.sleep(nanoseconds: 500_000_000); work() }
        }
        let doors = self.doors
        var out = doors
        out.jump = { place, position in after { doors.jump(place, position) } }
        out.mentions = doors.mentions.map { go in { card in after { go(card) } } }
        out.ask = doors.ask.map { go in { question in after { go(question) } } }
        return out
    }

    /// The system subtitle under the title on iOS 26; nothing before it.
    private struct Subtitle: ViewModifier {
        let text: String?
        func body(content: Content) -> some View {
            if #available(iOS 26, *), let text { content.navigationSubtitle(text) } else { content }
        }
    }
}
