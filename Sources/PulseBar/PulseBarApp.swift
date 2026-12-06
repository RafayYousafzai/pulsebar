import AppKit
import PulseBarCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var engine: AudioMixerEngine?
    private var nowPlaying: NowPlayingController?
    private var statusBar: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let mixerEngine = AudioMixerEngine()
        let mediaController = NowPlayingController()

        mixerEngine.onActiveAppsUpdated = { [weak mediaController] activeApps in
            mediaController?.updateFromActiveAudioApps(activeApps)
        }

        mediaController.start()
        mixerEngine.start()

        self.engine = mixerEngine
        self.nowPlaying = mediaController
        self.statusBar = StatusBarController(engine: mixerEngine, nowPlaying: mediaController)
    }

    func applicationWillTerminate(_ notification: Notification) {
        nowPlaying?.stop()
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
