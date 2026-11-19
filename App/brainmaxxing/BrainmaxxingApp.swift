import AppKit
import DigestCore
import SwiftUI

/// `--hidden` (the 10:00 launchd job): no window, menu bar item only, post the daily notification.
enum LaunchOptions {
    static let hidden = CommandLine.arguments.contains("--hidden")
}

/// `--nightly-run` (the launchd run agent): no UI. This binary is the one the user approves for the Keychain item
/// in the GUI, so it reads the key and becomes `digest-cli run --if-due` with the key in its environment.
enum NightlyRun {
    @MainActor static func exec() -> Never {
        let cli = RunController.cliURL?.path ?? "digest-cli"
        // A refused read is not fatal here: digest-cli then tries its own access and logs why if that fails too.
        if let key = try? KeychainStore.resolveAnthropicKey(mode: .nonInteractive) { setenv("ANTHROPIC_API_KEY", key, 1) }
        execv(cli, [strdup(cli), strdup("run"), strdup("--if-due"), nil])
        FileHandle.standardError.write(Data("error: cannot start \(cli): \(String(cString: strerror(errno)))\n".utf8))
        exit(1)
    }
}

@main
enum Main {
    @MainActor static func main() {
        if CommandLine.arguments.contains(LaunchAgent.nightlyRunFlag) { NightlyRun.exec() }
        BrainmaxxingApp.main()
    }
}

struct BrainmaxxingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        // A single `Window` rather than a `WindowGroup`: "Open", the notification and the menu bar must bring back the
        // one main window, never stack duplicates.
        Window("brainmaxxing", id: AppModel.mainWindowID) {
            MainWindow()
                .environment(model)
        }
        // No state restoration, so every launch uses this: about 80% of the screen it opens on, at most 1280x820.
        .defaultWindowPlacement { _, context in
            let visible = context.defaultDisplay.visibleRect.size
            return WindowPlacement(.center, size: CGSize(width: min(1280, visible.width * 0.8), height: min(820, visible.height * 0.8)))
        }
        .defaultLaunchBehavior(LaunchOptions.hidden ? .suppressed : .presented)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates...") { delegate.updater.checkForUpdates() }
                    .disabled(!delegate.updater.isEnabled)
            }
            CommandGroup(after: .newItem) {
                Button("Make Digest Now") { model.requestManualRun(categories: nil) }
                    .disabled(model.runner.isRunning)
            }
        }

        MenuBarExtra {
            MenuBarContent(updater: delegate.updater)
                .environment(model)
        } label: {
            MenuBarLabel()
                .environment(model)
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let updater = Updater()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(LaunchOptions.hidden ? .accessory : .regular)
        let model = AppModel.shared
        NotificationController.shared.install(model: model)
        Task {
            await model.start()
            if !LaunchOptions.hidden {
                model.evaluateOnboarding()
                await model.warnIfKeyDenied()
            }
            await NotificationController.shared.requestAuthorizationIfNeeded()
            if LaunchOptions.hidden { await NotificationController.shared.postDailyIfNeeded() }
            NotificationController.shared.scheduleDaily()
        }
    }

    /// A chat answer or a run in flight is stopped first, and the quit waits (<= 10 s) until its usage is recorded.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = AppModel.shared
        guard model.chat.isSending || model.runner.isRunning else { return .terminateNow }
        Task {
            await model.stopForQuit(limit: .seconds(10))
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// The app lives on in the menu bar after the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening the app again (Dock, Finder, Spotlight) after a `--hidden` launch: the window comes back with the Dock icon
    /// and the main menu, not as a window of an accessory app.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppModel.shared.showMainWindow()
        return false
    }
}
