import SwiftUI

/// The small panel shown when clicking the menu bar icon.
struct MenuContent: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "waveform")
                Text("Narrateify").font(.headline)
            }
            Text(state.status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            if let message = state.narrator.readingFailure {
                HStack(alignment: .top) {
                    Text(message).font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { state.narrator.dismissReadingFailure() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).accessibilityLabel("Dismiss reading error")
                }
            }

            if state.audio.hasAudio {
                Divider().padding(.vertical, 2)
                PlayerControls().environmentObject(state)
            }

            Divider().padding(.vertical, 2)

            // The global hotkeys, shown as the user has bound them. (A local
            // .keyboardShortcut here would never fire: the hotkey takes it first.)
            Button { state.narrateSelection() } label: {
                MenuRowLabel("Narrate Selected Text", systemImage: "text.cursor",
                             shortcut: shortcut(.narrateSelection))
            }

            Button { state.narrateScreenshot() } label: {
                MenuRowLabel("Narrate Screenshot", systemImage: "camera.viewfinder",
                             shortcut: shortcut(.narrateScreenshot))
            }

            Button { state.narrateClipboard() } label: {
                MenuRowLabel("Narrate Clipboard Text", systemImage: "doc.on.clipboard",
                             shortcut: shortcut(.narrateClipboard))
            }

            Button { state.showQuickNarrate() } label: {
                MenuRowLabel("Quick Narrate…", systemImage: "text.bubble",
                             shortcut: shortcut(.quickNarrate))
            }

            Button { state.narrateFile() } label: {
                Label("Narrate File…", systemImage: "doc.text")
            }

            if !state.queue.isEmpty {
                QueueSection().environmentObject(state)
            }

            SleepTimerMenu().environmentObject(state)

            Button { state.stop() } label: {
                MenuRowLabel("Stop", systemImage: "stop.fill", shortcut: shortcut(.stop))
            }
            .disabled(!state.audio.hasAudio && !state.isReading)

            Divider().padding(.vertical, 2)

            // Accessory (LSUIElement) apps don't activate on their own, so the
            // Settings window would otherwise open hidden behind other apps —
            // activate alongside SettingsLink so it comes to the front. When the
            // window is already open, highlight the row and point back to it.
            SettingsLink {
                Label(state.settingsWindowOpen ? "Settings (open)" : "Settings…",
                      systemImage: state.settingsWindowOpen ? "gearshape.fill" : "gearshape")
            }
            .buttonStyle(MenuRowButtonStyle(highlighted: state.settingsWindowOpen))
            .simultaneousGesture(TapGesture().onEnded {
                NSApp.activate(ignoringOtherApps: true)
            })
            .animation(.snappy, value: state.settingsWindowOpen)

            if FeedbackReporter.isConfigured {
                Button { FeedbackWindow.shared.show() } label: {
                    Label("Send Feedback…", systemImage: "bubble.left")
                }
            }

            Button(role: .destructive) {
                NSApplication.shared.terminate(nil)
            } label: {
                MenuRowLabel("Quit Narrateify", systemImage: "power", shortcut: "⌘Q")
            }
            .buttonStyle(MenuRowButtonStyle(destructive: true))
            .keyboardShortcut("q")
        }
        .buttonStyle(MenuRowButtonStyle())
        .labelStyle(MenuIconLabelStyle())
        .padding(12)
        .frame(width: 292)
    }

    private func shortcut(_ action: ShortcutAction) -> String {
        state.shortcutStore.shortcut(for: action).display
    }
}

/// Icons in a fixed-width column so every row's title starts at the same x.
struct MenuIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 7) {
            configuration.icon.frame(width: 18)
            configuration.title
        }
    }
}

/// A menu row's icon and title, with its shortcut trailing in secondary text
/// the way a real menu shows it.
struct MenuRowLabel: View {
    let title: String
    let systemImage: String
    var shortcut: String?

    init(_ title: String, systemImage: String, shortcut: String? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.shortcut = shortcut
    }

    var body: some View {
        HStack(spacing: 6) {
            Label(title, systemImage: systemImage)
                .lineLimit(1)
                .layoutPriority(1)          // the title stays whole; a long shortcut gives way
            Spacer(minLength: 8)
            if let shortcut {
                Text(shortcut)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .accessibilityLabel("Shortcut \(shortcut)")
            }
        }
    }
}

/// A menu-row button that highlights on hover (and can stay highlighted, e.g.
/// to indicate the Settings window is already open). Gives the otherwise-static
/// menu-bar panel some life.
struct MenuRowButtonStyle: ButtonStyle {
    var highlighted = false
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        MenuRow(configuration: configuration, highlighted: highlighted, destructive: destructive)
    }

    private struct MenuRow: View {
        let configuration: Configuration
        let highlighted: Bool
        let destructive: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            let tint: Color = destructive ? .red : .accentColor
            let fill = hovering ? 0.22 : (highlighted ? 0.13 : 0.0)
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .foregroundStyle(destructive && hovering ? Color.red : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(tint.opacity(isEnabled ? fill : 0))
                )
                .contentShape(Rectangle())
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { if isEnabled { hovering = $0 } }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
        }
    }
}

/// The reading queue: each waiting item with reorder (▲▼) and remove (✕)
/// controls, plus a Clear-all action.
struct QueueSection: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Label("Queue: \(state.queue.count) waiting", systemImage: "list.bullet")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Clear") { state.clearQueue() }
                    .buttonStyle(.borderless).font(.caption)
            }
            ForEach(Array(state.queue.enumerated()), id: \.element.id) { index, item in
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    queueButton("arrow.up", "Move up") { state.moveQueue(from: [index], to: index - 1) }
                        .disabled(index == 0)
                    queueButton("arrow.down", "Move down") { state.moveQueue(from: [index], to: index + 2) }
                        .disabled(index == state.queue.count - 1)
                    queueButton("xmark.circle.fill", "Remove from queue") { state.removeFromQueue(item) }
                }
                .buttonStyle(.borderless)
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
    }

    private func queueButton(_ symbol: String, _ label: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// A menu to set a sleep timer (auto-pause after N minutes). Shows the remaining
/// time once armed.
struct SleepTimerMenu: View {
    @EnvironmentObject var state: AppState
    private let options = [5, 10, 15, 30, 45, 60]

    var body: some View {
        Menu {
            if state.sleepTimerEnds != nil {
                Button("Turn Off") { state.cancelSleepTimer() }
                Divider()
            }
            ForEach(options, id: \.self) { m in
                Button("\(m) minutes") { state.startSleepTimer(minutes: m) }
            }
        } label: {
            HStack(spacing: 6) {
                if let ends = state.sleepTimerEnds {
                    // Ticks on its own; a plain string would freeze at the minute it was armed.
                    Label {
                        Text("Sleep Timer · \(Text(timerInterval: Date()...max(ends, Date()), countsDown: true))")
                    } icon: { Image(systemName: "moon.zzz.fill") }
                } else {
                    Label("Sleep Timer", systemImage: "moon.zzz")
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        // A button-styled menu picks up MenuRowButtonStyle, so it hovers and
        // lines up like the rows around it.
        .menuStyle(.button)
        .menuIndicator(.hidden)
    }
}

/// Transport controls for the current narration: scrub, play/pause, ±5s.
struct PlayerControls: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { state.audio.currentTime },
                    set: { state.audio.seek(to: $0) }
                ),
                in: 0...max(state.audio.duration, 0.01)
            )

            HStack {
                Text(formatDuration(state.audio.currentTime))
                Spacer()
                Text(formatDuration(state.audio.duration))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            HStack(spacing: 22) {
                Button { state.audio.skip(by: -5) } label: {
                    Image(systemName: "gobackward.5")
                }
                .help("Back 5 seconds")
                .accessibilityLabel("Back 5 seconds")
                Button { state.audio.togglePlayPause() } label: {
                    Image(systemName: state.audio.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 18)
                }
                .accessibilityLabel(state.audio.isPlaying ? "Pause" : "Play")
                Button { state.audio.skip(by: 5) } label: {
                    Image(systemName: "goforward.5")
                }
                .help("Forward 5 seconds")
                .accessibilityLabel("Forward 5 seconds")
                Spacer()
                SpeedMenu().environmentObject(state)
            }
            .imageScale(.large)
            .buttonStyle(.borderless)
            .padding(.top, 2)
        }
    }
}

/// A compact menu to pick playback speed (0.75×–2×). Applies live to the player.
struct SpeedMenu: View {
    @EnvironmentObject var state: AppState
    private let rates: [Float] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    var body: some View {
        Menu {
            ForEach(rates, id: \.self) { r in
                Button {
                    state.audio.rate = r
                } label: {
                    if state.audio.rate == r {
                        Label(format(r), systemImage: "checkmark")
                    } else {
                        Text(format(r))
                    }
                }
            }
        } label: {
            Text(format(state.audio.rate))
                .font(.caption.monospacedDigit())
                .frame(minWidth: 34)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Playback speed")
    }

    private func format(_ r: Float) -> String {
        (r == r.rounded() ? String(format: "%.0f×", r) : String(format: "%.2g×", r))
    }
}
