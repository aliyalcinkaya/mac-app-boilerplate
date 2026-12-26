import Accessibility
import ShellCore
import SwiftUI

public extension View {
    /// Shows `WindowModel.toast` at the bottom of the window. Apply once per window.
    func shellToasts() -> some View { modifier(ToastHost()) }
}

private struct ToastHost: ViewModifier {
    @Environment(WindowModel.self) private var window
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let toast = window.toast {
                    ToastView(toast: toast) { if window.toast?.id == toast.id { window.toast = nil } }
                        .onHover { isHovered = $0 }
                        .padding(20)
                        .id(toast.id)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: window.toast?.id)
            .onChange(of: window.toast?.id, initial: true) {
                isHovered = false
                if let toast = window.toast { AccessibilityNotification.Announcement(toast.announcement).post() }
            }
            .task(id: Timing(toast: window.toast?.id, isHovered: isHovered)) {
                guard let toast = window.toast, let time = toast.lifetime(isHovered: isHovered, voiceOver: voiceOver) else { return }
                try? await Task.sleep(for: time)
                if !Task.isCancelled, window.toast?.id == toast.id { window.toast = nil }
            }
    }

    private struct Timing: Equatable { let toast: UUID?; let isHovered: Bool }
}

extension Toast {
    /// Longer with something to click. It waits for the pointer, and for a VoiceOver user to reach the button.
    func lifetime(isHovered: Bool, voiceOver: Bool) -> Duration? {
        isHovered || voiceOver && action != nil ? nil : .seconds(action == nil ? 4 : 9)
    }

    var announcement: String { actionTitle.map { "\(text). \(String(localized: $0))" } ?? text }
}

private struct ToastView: View {
    let toast: Toast
    let close: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(verbatim: toast.text).lineLimit(3)
            if let action = toast.action {
                Button(toast.actionTitle ?? "Undo") { action(); close() }
            }
            Button("Dismiss", systemImage: "xmark", action: close).labelStyle(.iconOnly).buttonStyle(.borderless).help("Dismiss")
        }
        .padding(.vertical, 10)
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(maxWidth: 480)
        .fixedSize(horizontal: false, vertical: true)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .contain)
    }
}
