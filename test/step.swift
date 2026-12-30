// The card "Found a bug? Have an idea?" waits while a window of Sparkle is open and while a task of the app runs. Runs on a build machine: it opens windows.
// swiftc -parse-as-library test/step.swift PublikReport.swift -F .sparkle -framework Sparkle -Xlinker -rpath -Xlinker "$PWD/.sparkle" -o step-test && ./step-test
import AppKit
import Sparkle
import SwiftUI

@main @MainActor enum StepTest {
    static var bad = 0
    static func check(_ name: String, _ ok: Bool) { print((ok ? "PASS  " : "FAIL  ") + name); if !ok { bad += 1 } }
    static var card: NSWindow? { NSApp.windows.first { $0.title == PublikReport.step.title && $0.isVisible } }
    static func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    static func forget() {
        for key in ["publik-feedback-step"] { UserDefaults.standard.removeObject(forKey: key) }
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.regular)
        Task { await run(); exit(bad == 0 ? 0 : 1) }
        NSApp.run()
    }

    static func run() async {
        forget()
        // The window of an update is a window of Sparkle's own controllers: the module looks for them.
        let alert = NSClassFromString("SUUpdateAlert") as? NSWindowController.Type
        check("SUUpdateAlert is a window controller of the Sparkle bundle", alert.map { Bundle(for: $0).bundleIdentifier == "org.sparkle-project.Sparkle" } == true)

        let driver = SPUStandardUserDriver(hostBundle: .main, delegate: nil)
        driver.showUserInitiatedUpdateCheck {}      // the real window "Checking for updates…"
        await wait(1)
        let update = NSApp.windows.first { $0.isVisible }
        check("the window of Sparkle is open", update != nil)
        var ready = false
        PublikReport.showStepOnce(in: nil) { ready }
        await wait(3)
        check("no card while a task of the app runs", card == nil)
        ready = true
        await wait(4)
        check("no card while the window of Sparkle is open", card == nil && update?.attachedSheet == nil)
        driver.dismissUpdateInstallation()
        await wait(4)
        check("the card opens after the window of Sparkle is closed", card != nil && update?.isVisible == false)
        forget()
    }
}
