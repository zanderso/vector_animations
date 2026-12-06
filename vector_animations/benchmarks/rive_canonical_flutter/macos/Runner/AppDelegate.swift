import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  static var launchStartNs: UInt64 = DispatchTime.now().uptimeNanoseconds

  override init() {
    AppDelegate.launchStartNs = DispatchTime.now().uptimeNanoseconds
    super.init()
  }

  override func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.activate(ignoringOtherApps: true)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
