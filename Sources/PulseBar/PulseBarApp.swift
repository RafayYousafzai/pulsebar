import AppKit
import PulseBarCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var engine: AudioMixerEngine?
    private var statusBar: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if MoveToApplications.offerIfNeeded() { return }

        let mixerEngine = AudioMixerEngine()
        mixerEngine.start()

        self.engine = mixerEngine
        self.statusBar = StatusBarController(engine: mixerEngine)
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine?.shutdown()
    }
}

@main
enum PulseBarMain {
    @MainActor
    private static var retainedDelegate: AppDelegate?

    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        app.run()
    }
}
