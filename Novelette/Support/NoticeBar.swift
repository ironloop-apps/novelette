import SwiftUI

/// Something just done, said at the foot of the screen for a few seconds, with a way to take it back
/// where there is one. An alert would ask for a tap to say that all is well.
struct ShownNotice: Identifiable {
    let id = UUID()
    var text: String
    var undo: (() -> Void)?
}

extension View {
    func noticeBar(_ notice: Binding<ShownNotice?>) -> some View { modifier(NoticeBar(notice: notice)) }
}

private struct NoticeBar: ViewModifier {
    @Binding var notice: ShownNotice?

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let notice {
                    HStack(spacing: 12) {
                        Text(notice.text).font(.subheadline).lineLimit(2).accessibilityIdentifier("notice.text")
                        if let undo = notice.undo {
                            Spacer(minLength: 8)
                            Button("Undo") {
                                undo()
                                withAnimation(.snappy) { self.notice = nil }
                            }
                            .font(.subheadline.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                            .accessibilityIdentifier("notice.undo")
                        }
                    }
                    .padding(.horizontal, 18).padding(.vertical, notice.undo == nil ? 11 : 1)
                    .frame(maxWidth: notice.undo == nil ? nil : 480)
                    .glassSurface(in: Capsule())
                    .padding(.horizontal, 16).padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: notice?.id)
            .task(id: notice?.id) {
                guard let shown = notice else { return }
                UIAccessibility.post(notification: .announcement, argument: shown.text)
                try? await Task.sleep(nanoseconds: shown.undo == nil ? 3_000_000_000 : 7_000_000_000)
                if !Task.isCancelled { notice = nil }
            }
    }
}
