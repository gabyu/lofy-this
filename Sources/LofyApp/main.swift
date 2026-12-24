import AppKit
import SwiftUI
import Sparkle
import LofyEngine

/// Borderless windows refuse key status by default; without this the window cannot take keyboard focus.
final class BorderlessWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    var window: NSWindow!
    let model = AppModel()
    let themes = ThemeStore()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        buildMenu()
        let w = BorderlessWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 440),
                                 styleMask: [.borderless, .miniaturizable], backing: .buffered, defer: false)
        w.isMovableByWindowBackground = true          // no title bar: drag from the background
        w.hasShadow = true
        w.isReleasedWhenClosed = false
        w.title = "LOFY This"                        // shown by the Dock and Cmd-Tab
        w.contentView = NSHostingView(rootView: RootView().environmentObject(model).environmentObject(themes))
        w.setContentSize(NSSize(width: 1060, height: 440))
        w.center()
        w.makeKeyAndOrderFront(nil)
        window = w
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    /// Quitting while encoding cancels the job and deletes the partial file, so ask first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.isEncoding else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit while encoding?"
        alert.informativeText = "The encoding will be cancelled and the partial file deleted."
        alert.addButton(withTitle: "Keep encoding")
        alert.addButton(withTitle: "Cancel and quit")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) { model.cancelAndCleanUp() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window?.makeKeyAndOrderFront(nil); return true
    }

    /// Double-click, "Open With", or a file dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        if let u = urls.first { model.load(u) }
    }

    @objc func openFile() { model.openPanel() }
    @objc func nextTheme() { themes.next() }
    @objc func toggleChord() { Chord.enabled.toggle() }
    @objc func toggleMute() { model.toggleMute() }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleChord) { item.state = Chord.enabled ? .on : .off }
        if item.action == #selector(toggleMute) { item.state = model.muted ? .on : .off }
        return true
    }

    /// Sparkle reads the feed address and public key from Info.plist, so it only runs from the built app bundle.
    private let updater: SPUStandardUpdaterController? = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil
        ? nil : SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    private func buildMenu() {
        let main = NSMenu()
        func add(_ menu: NSMenu, _ title: String, _ sel: Selector?, _ key: String, _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil) {
            let item = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.target = target
            menu.addItem(item)
        }
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(); main.addItem(item)
            let m = NSMenu(title: title); item.submenu = m; return m
        }
        let app = submenu("LOFY This")
        add(app, "Hide LOFY This", #selector(NSApplication.hide(_:)), "h")
        add(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        if let updater = updater {
            add(app, "Check for Updates…", #selector(SPUStandardUpdaterController.checkForUpdates(_:)), "", target: updater)
        }
        app.addItem(.separator())
        add(app, "Quit LOFY This", #selector(NSApplication.terminate(_:)), "q")
        let file = submenu("File")
        add(file, "Open…", #selector(openFile), "o", target: self)
        let view = submenu("View")
        add(view, "Next Theme", #selector(nextTheme), "t", target: self)
        add(view, "Play Chord When Done", #selector(toggleChord), "", target: self)
        add(view, "Mute Sound", #selector(toggleMute), "m", [.command, .option], target: self)
        let win = submenu("Window")
        add(win, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        NSApp.mainMenu = main
        NSApp.windowsMenu = win
    }
}

// Test hook: render the end-of-encoding chord to a WAV file without opening the app.
if let i = CommandLine.arguments.firstIndex(of: "--render-chord"), i + 1 < CommandLine.arguments.count {
    Chord.writeWAV(to: CommandLine.arguments[i + 1]); exit(0)
}

// Test hook: offline render of the sound, for listening tests without the UI.
if let i = CommandLine.arguments.firstIndex(of: "--render-sound"), CommandLine.arguments.count >= i + 5 {
    let a = CommandLine.arguments
    SoundDemo.render(input: a[i + 1], character: SoundCharacter(rawValue: a[i + 2]) ?? .wall, pressure: Double(a[i + 3]) ?? 0.5,
                     out: a[i + 4], start: a.count > i + 5 ? Double(a[i + 5]) ?? 60 : 60, seconds: a.count > i + 6 ? Double(a[i + 6]) ?? 12 : 12)
    exit(0)
}

// Test hook: run the real sound engine (extraction, grains, playback, peaks) for a few seconds with simulated progress.
if let i = CommandLine.arguments.firstIndex(of: "--test-sound"), CommandLine.arguments.count >= i + 2 {
    let engine = SoundEngine()
    engine.setOutput(volume: 0.5, muted: false)
    engine.start(source: CommandLine.arguments[i + 1], audioIndex: Int(CommandLine.arguments.count > i + 2 ? CommandLine.arguments[i + 2] : "1") ?? 1) { print($0) }
    var maxL: Float = 0, maxR: Float = 0
    let t0 = Date()
    while Date().timeIntervalSince(t0) < 6 {
        let t = Date().timeIntervalSince(t0)
        engine.update(outTime: 30 + t * 2, speed: 2, pressure: 0.4 + 0.4 * sin(t))   // pretend the encode runs at 2x
        engine.meter.step(now: t, rawL: engine.peakL, rawR: engine.peakR)
        maxL = max(maxL, engine.peakL); maxR = max(maxR, engine.peakR)
        Thread.sleep(forTimeInterval: 0.02)
    }
    engine.stop(); Thread.sleep(forTimeInterval: 1.0)
    print(String(format: "peak L %.3f  R %.3f  (0 would mean silence)", maxL, maxR))
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
