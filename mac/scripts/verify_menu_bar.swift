// Author: Zeno Ren
// Run after launching the app: swift mac/scripts/verify_menu_bar.swift /path/to/App.app
// Read-only smoke check; does not access credentials, record audio, or change preferences.
import AppKit
import Foundation

func fail(_ message: String) -> Never {
    print("FAIL: \(message)")
    exit(1)
}

guard CommandLine.arguments.count == 2 else {
    fail("Usage: swift verify_menu_bar.swift /path/to/App.app")
}
let appURL = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
guard let bundle = Bundle(url: appURL), let bundleID = bundle.bundleIdentifier else {
    fail("Cannot read the app bundle")
}
guard bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true else {
    fail("LSUIElement must be enabled to launch without a Dock icon")
}
let applications = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
guard applications.count == 1, let application = applications.first else {
    fail("Expected exactly one running instance of \(bundleID)")
}
guard application.bundleURL?.standardizedFileURL == appURL else {
    fail("The running app is not the bundle being verified")
}
guard application.isFinishedLaunching, !application.isTerminated else {
    fail("The app has not finished launching or has terminated")
}
guard application.activationPolicy == .accessory else {
    fail("Dock is visible; turn off Settings > Show in Dock before this check")
}
print("PASS: LSUIElement is enabled")
print("PASS: one running instance of \(bundleID), pid=\(application.processIdentifier)")
print("PASS: activationPolicy=accessory (hidden from Dock and Command-Tab)")
print("Menu visibility, window close/reopen and the optional Dock toggle need UI verification.")
