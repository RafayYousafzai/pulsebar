import Foundation
import Testing
@testable import PulseBarCore

@Suite("ProcessResolver Path & Daemon Filtering Tests")
struct ProcessResolverTests {
    @Test("Resolves nested Chrome audio helper back to outer Google Chrome.app")
    func chromeHelperBundleResolution() {
        let helperPath = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/131.0.0.0/Helpers/Google Chrome Helper (Plugin).app/Contents/MacOS/Google Chrome Helper (Plugin)"
        let resolved = ProcessResolver.outermostAppBundleURL(fromExecutablePath: helperPath)
        #expect(resolved?.path == "/Applications/Google Chrome.app")
    }

    @Test("Resolves nested Electron Spotify helper back to outer Spotify.app")
    func spotifyHelperBundleResolution() {
        let helperPath = "/Applications/Spotify.app/Contents/Frameworks/Spotify Helper (Renderer).app/Contents/MacOS/Spotify Helper (Renderer)"
        let resolved = ProcessResolver.outermostAppBundleURL(fromExecutablePath: helperPath)
        #expect(resolved?.path == "/Applications/Spotify.app")
    }

    @Test("Returns nil for bare command-line daemon executable paths")
    func daemonPathReturnsNil() {
        let daemonPath = "/usr/sbin/coreaudiod"
        #expect(ProcessResolver.outermostAppBundleURL(fromExecutablePath: daemonPath) == nil)
    }

    @Test("Filters background system audio daemons while keeping user apps")
    func daemonFilter() {
        #expect(ProcessResolver.shouldIgnoreSystemDaemon(bundleID: "com.apple.audio.DriverHelper", executableName: "DriverHelper"))
        #expect(ProcessResolver.shouldIgnoreSystemDaemon(bundleID: "", executableName: "coreaudiod"))
        #expect(!ProcessResolver.shouldIgnoreSystemDaemon(bundleID: "com.spotify.client", executableName: "Spotify"))
        #expect(!ProcessResolver.shouldIgnoreSystemDaemon(bundleID: "com.apple.Music", executableName: "Music"))
    }
}
