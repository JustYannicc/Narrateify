import SwiftUI
import AppKit

/// A small standalone window for typing or pasting text and narrating it
/// directly — so you don't have to select text in another app first. Opened
/// from the menu or the Quick Narrate hotkey.
@MainActor
final class QuickNarrateWindow: NSObject, NSWindowDelegate {
    static let shared = QuickNarrateWindow()
    private var window: NSWindow?

    func show() {
        // Accessory apps don't activate on their own; bring us forward so the
        // text field can take focus and keystrokes.
        NSApp.activate(ignoringOtherApps: true)

        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(
            rootView: QuickNarrateView(onClose: { [weak self] in self?.close() })
                .environmentObject(AppState.shared)
        )
        let w = NSWindow(contentViewController: hosting)
        w.title = "Quick Narrate"
        w.styleMask = [.titled, .closable, .resizable]
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.setContentSize(NSSize(width: 460, height: 260))
        w.center()
        w.makeKeyAndOrderFront(nil)
        window = w
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        // Drop the window so the next open starts with a fresh, empty editor.
        window = nil
    }
}

/// A review window that pre-fills the editor with text (e.g. cleaned screenshot
/// OCR) so the user can fix it before narrating. A fresh window each time.
@MainActor
final class TextReviewWindow: NSObject, NSWindowDelegate {
    static let shared = TextReviewWindow()
    private var window: NSWindow?

    func show(text: String, title: String) {
        NSApp.activate(ignoringOtherApps: true)
        window?.close()

        let hosting = NSHostingController(
            rootView: QuickNarrateView(initialText: text,
                                       onClose: { [weak self] in self?.window?.close() })
                .environmentObject(AppState.shared)
        )
        let w = NSWindow(contentViewController: hosting)
        w.title = title
        w.styleMask = [.titled, .closable, .resizable]
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.setContentSize(NSSize(width: 480, height: 380))
        w.center()
        w.makeKeyAndOrderFront(nil)
        window = w
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

/// The Quick Narrate panel contents.
struct QuickNarrateView: View {
    @EnvironmentObject var state: AppState
    @State private var text: String
    @FocusState private var focused: Bool
    let onClose: () -> Void

    init(initialText: String = "", onClose: @escaping () -> Void) {
        _text = State(initialValue: initialText)
        self.onClose = onClose
    }

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The window title already names it; no second heading in here.
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.body)
                    .focused($focused)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                if text.isEmpty {
                    // On the editor's first line: 6 pt padding + TextKit's 5 pt line fragment padding.
                    Text("Type or paste text, or a link to read the article")
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 11).padding(.top, 6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 120, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(focused ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.25),
                              lineWidth: focused ? 1.5 : 1))
            .animation(.easeOut(duration: 0.15), value: focused)

            HStack(spacing: 10) {
                Button {
                    if let s = NSPasteboard.general.string(forType: .string) { text = s }
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                .help("Replace the text with the clipboard")
                Text(footnote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .monospacedDigit()
                Spacer(minLength: 0)
                Button("Cancel", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("Narrate") { narrate() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmed.isEmpty)
                    .help("Narrate (⌘↩)")
            }
        }
        .padding(16)
        .frame(minWidth: 440, maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
        .onAppear { focused = true }
    }

    /// Character count once there's text; until then, which languages it listens for.
    private var footnote: String {
        if !trimmed.isEmpty {
            if AppState.bareURL(in: trimmed) != nil { return "Reads the article at this link" }
            return "\(trimmed.count.formatted()) characters"
        }
        return state.narrator.settings.languages.map(\.displayName).joined(separator: " · ")
    }

    private func narrate() {
        guard !trimmed.isEmpty else { return }
        // A bare URL is fetched and read as an article; anything else is spoken
        // directly.
        if let url = AppState.bareURL(in: trimmed) {
            state.narrateURL(url)
        } else {
            state.narrate(trimmed)
        }
        onClose()
    }
}
