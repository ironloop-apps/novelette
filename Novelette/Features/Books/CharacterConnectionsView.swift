import SwiftUI
import UIKit

// Character connections pushed from a row in Who's Who: a small radial graph at the top
// (hidden from VoiceOver) and the full merged, direction-aware list grouped by kind below.

struct CharacterConnectionsView: View {
    let person: String
    let relations: PublicationRelations
    let label: (Int) -> String?
    /// The reader page's colour: a pushed page draws its own background, white over sepia otherwise.
    var surface: Color? = nil

    @State private var nextPerson: String?

    var body: some View {
        let neighbours = RelationsLogic.topNeighbours(for: person, in: relations, limit: 8)
        let groups = RelationsLogic.groups(for: person, in: relations, label: label)

        List {
            Group {
                if !neighbours.isEmpty {
                    Section {
                        ConnectionsGraphView(
                            person: person,
                            neighbours: neighbours,
                            onSelect: { nextPerson = $0 }
                        )
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    }
                }
                ForEach(groups) { group in
                    Section(group.title) {
                        ForEach(group.entries) { entry in
                            NavigationLink {
                                CharacterConnectionsView(person: entry.name, relations: relations, label: label, surface: surface)
                            } label: {
                                connectionRow(entry)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("connections.row.\(entry.name)")
                        }
                    }
                }
            }
            .readerCards()
        }
        .scrollContentBackground(surface == nil ? .automatic : .hidden)
        .background { if let surface { surface.ignoresSafeArea() } }
        .navigationTitle(person)
        .modifier(ConnectionsSubtitle(text: "Connections"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: Binding(
            get: { nextPerson != nil },
            set: { if !$0 { nextPerson = nil } }
        )) {
            if let target = nextPerson {
                CharacterConnectionsView(person: target, relations: relations, label: label, surface: surface)
            }
        }
    }

    private func connectionRow(_ entry: RelationEntry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(entry.kind.color)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(entry.name)
                    .font(.headline)
            }
            if let detail = entry.detail, !detail.isEmpty {
                Text(detail)
                    .font(.subheadline)
            }
            if let since = entry.sinceText {
                Text(since)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private struct ConnectionsSubtitle: ViewModifier {
        let text: String
        func body(content: Content) -> some View {
            if #available(iOS 26, *) { content.navigationSubtitle(text) } else { content }
        }
    }
}

private struct ConnectionsGraphView: View {
    let person: String
    let neighbours: [RelationNeighbour]
    let onSelect: (String) -> Void

    @Environment(\.readerCard) private var card
    @State private var width: CGFloat = 350
    @State private var voiceOver = UIAccessibility.isVoiceOverRunning

    private var height: CGFloat {
        CGFloat(ConnectionsGraphLayout.recommendedHeight(for: neighbours.count))
    }

    var body: some View {
        let layout = ConnectionsGraphLayout.layout(
            count: neighbours.count,
            width: Double(width),
            height: Double(height)
        )
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                let centerPt = CGPoint(x: layout.center.x, y: layout.center.y)
                for (idx, neighbour) in neighbours.enumerated() where idx < layout.nodes.count {
                    let pt = CGPoint(x: layout.nodes[idx].x, y: layout.nodes[idx].y)
                    var path = Path()
                    path.move(to: centerPt)
                    path.addLine(to: pt)
                    context.stroke(path, with: .color(neighbour.primaryKind.color.opacity(0.75)), lineWidth: 2)
                }
            }
            .accessibilityHidden(true)

            ForEach(Array(neighbours.enumerated()), id: \.element.id) { idx, neighbour in
                // "Other" says nothing: the line alone, with the detail in the list below.
                if idx < layout.labels.count, neighbour.kinds != [.other] {
                    let labelPt = layout.labels[idx]
                    Text(edgeWord(for: neighbour))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(neighbour.primaryKind.color)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background((card ?? Color(.secondarySystemGroupedBackground)).opacity(0.9), in: Capsule())
                        .position(x: labelPt.x, y: labelPt.y)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }

            Text(person)
                .font(.caption.weight(.bold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: layout.centerSize.width)
                // The tint is see-through: a solid base keeps the lines out from behind the name.
                .background(Color.accentColor.opacity(0.16), in: Capsule())
                .background((card ?? Color(.secondarySystemGroupedBackground)), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1.5))
                .position(x: layout.center.x, y: layout.center.y)
                .accessibilityHidden(true)

            ForEach(Array(neighbours.enumerated()), id: \.element.id) { idx, neighbour in
                if idx < layout.nodes.count {
                    let pt = layout.nodes[idx]
                    Button {
                        onSelect(neighbour.name)
                    } label: {
                        Text(neighbour.name)
                            .font(.caption2.weight(.semibold))
                            // Color.primary: in a borderless button the plain .primary style is the tint.
                            .foregroundStyle(Color.primary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .frame(maxWidth: layout.nodeMaxWidth)
                            .background((card ?? Color(.secondarySystemGroupedBackground)), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(neighbour.primaryKind.color.opacity(0.12))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(neighbour.primaryKind.color.opacity(0.5), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.borderless)
                    .position(x: pt.x, y: pt.y)
                    .accessibilityIdentifier("connections.node.\(neighbour.name)")
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
            voiceOver = UIAccessibility.isVoiceOverRunning
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("connections.graph")
        .accessibilityHidden(voiceOver)
    }

    private func edgeWord(for neighbour: RelationNeighbour) -> String {
        if neighbour.kinds.count > 1 {
            return neighbour.kinds.prefix(2).map(\.shortLabel).joined(separator: " · ")
        }
        return neighbour.primaryKind.shortLabel
    }
}

extension RelationKind {
    var color: Color {
        switch self {
        case .family: return .blue
        case .romance: return .pink
        case .ally: return .green
        case .mentor: return .teal
        case .worksFor: return .indigo
        case .rival: return .orange
        case .enemy: return .red
        case .other: return .secondary
        }
    }
}
