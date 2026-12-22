import AppKit
import SwiftUI
import Carbon.HIToolbox

final class AppDelegate: NSObject, NSApplicationDelegate {

    private var speechNoticeWindow: NSWindow?
    private let serviceProvider = ServiceProvider()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // When the app is launched as the unit-test host, skip all the live
        // setup (hotkeys, onboarding, network checks) — tests only need the types.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }

        // Run as a background "agent" — no Dock icon, no app menu.
        // (Setting LSUIElement = YES in Info.plist does the same at launch;
        //  this is a belt-and-suspenders fallback.)
        NSApp.setActivationPolicy(.accessory)

        // Make the "Narrate with Narrateify" Service available in the
        // right-click → Services menu of other apps.
        NSApp.servicesProvider = serviceProvider
        NSUpdateDynamicServices()

        registerHotKeys()

        // First launch: show the onboarding wizard (which handles the permission
        // prompts). On later launches, just re-assert the Accessibility prompt.
        if UserDefaults.standard.bool(forKey: OnboardingWindow.didOnboardKey) {
            promptForAccessibilityIfNeeded()
        } else {
            Task { @MainActor in OnboardingWindow.showIfNeeded() }
        }

        Task { @MainActor in showSpeechChangeIfNeeded() }

        // Warm the engines (Edge voice list, Supertonic model if kept loaded)
        // so the first shortcut press reads immediately.
        Task { @MainActor in AppState.shared.warmUpEngines() }

        // Local API for the `narrateify` CLI / MCP server / anything else.
        Task { @MainActor in LocalAPI.shared.start() }

        // Crash reports + Send Feedback. After the hotkeys, so its disk I/O
        // never holds them up.
        FeedbackReporter.start()
        #if DEBUG
        // `-sendTestFeedback "…"`: send one report and quit (checks the DSN end to end).
        if let message = UserDefaults.standard.string(forKey: "sendTestFeedback") {
            Task { @MainActor in
                let result = await AppState.shared.sendFeedback(message)
                print("feedback: \(result)")
                exit(result == .sent ? 0 : 1)
            }
            return
        }
        #endif

        #if DEBUG
        // `-narrateText "…"` reads text on launch — lets the full pipeline be
        // exercised without Accessibility permission or a hotkey.
        if let text = UserDefaults.standard.string(forKey: "narrateText"), !text.isEmpty {
            // `-narrateDelay 5` waits first, to measure warm (post-preload) latency.
            let delay = UserDefaults.standard.double(forKey: "narrateDelay")
            Task { @MainActor in
                // Mimic a hotkey: prewarm, then ~200 ms of "selection capture".
                try? await Task.sleep(for: .seconds(max(0, delay - 0.2)))
                AppState.shared.narrator.prewarmEngines()
                try? await Task.sleep(for: .milliseconds(200))
                AppState.shared.narrate(text)
            }
        }
        Task { @MainActor in SettingsSnapshot.runIfRequested(state: AppState.shared) }
        #endif

        // Quietly check GitHub for a newer release in the background.
        Task { @MainActor in await AppState.shared.updateChecker.check() }
    }

    @MainActor
    private func showSpeechChangeIfNeeded() {
        let state = AppState.shared
        let settings = state.narrator.settings
        guard let engines = settings.speechNotice else { return }
        // A login launch must still serve hotkeys and the local API while
        // the notice is on screen.
        let unserved = settings.profiles.filter { profile in
            !profile.routes.contains { state.narrator.health($0.engine, language: profile.language) == .ok }
        }
        let needsModel = engines.contains(.supertonic) && !state.supertonic.isInstalled && unserved.contains { profile in
            profile.routes.contains { $0.engine == .supertonic } && state.supertonicEngine.supports(profile.language)
        }
        let missing = unserved.filter { profile in
            profile.routes.contains { $0.engine == .apple }
                && !(needsModel && state.supertonicEngine.supports(profile.language)
                     && profile.routes.contains { $0.engine == .supertonic })
        }.map { $0.language.displayName }
        let controller = NSHostingController(rootView: SpeechChangeNotice(
            engines: engines, needsModel: needsModel, missingVoices: missing
        ) { [weak self] download in
            self?.speechNoticeWindow?.close()
            self?.speechNoticeWindow = nil
            if download { state.supertonic.install() }
        })
        let window = NSWindow(contentViewController: controller)
        window.title = "Narrateify"
        window.styleMask = [.titled]
        window.isReleasedWhenClosed = false
        window.setContentSize(controller.view.fittingSize)
        speechNoticeWindow = window
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        settings.dismissSpeechNotice()
    }

    private func registerHotKeys() {
        // Bindings are user-editable (Settings → General → Shortcuts) and
        // persisted; the store registers them all with HotKeyManager.
        MainActor.assumeIsolated { AppState.shared.shortcutStore.applyAll() }
    }

    /// Triggers the system prompt to grant Accessibility access (needed to read
    /// selected text by synthesizing ⌘C). Safe to call every launch.
    private func promptForAccessibilityIfNeeded() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
}
