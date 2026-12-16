import AppKit
import Darwin

/// Offers to move the app into Applications when it was opened from anywhere else (usually Downloads).
///
/// An app outside Applications is missing from the Apps list, and macOS runs a downloaded app from a
/// hidden temporary copy (App Translocation), so Open at Login would save a path that disappears.
/// Shared by every BarKit app: the same file is copied into each repo.
@MainActor
enum MoveToApplications {
    private static let dontAskKey = "MoveToApplicationsDontAsk"

    /// Shows the offer when needed, or quietly fixes an app in Applications that macOS still runs from a
    /// temporary copy. Returns true when the app is relaunching from Applications,
    /// in which case the caller should skip the rest of its startup.
    static func offerIfNeeded() -> Bool {
        let running = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let original = originalLocation(of: running)
        if isInApplicationsFolder(original.path) {
            // In Applications, but macOS still runs it from a temporary copy because the download flag
            // survived the move (Finder doesn't always clear it). Clear it and reopen once, silently:
            // the person already chose to open the app, and this is what Finder normally does.
            return original.path != running.path && clearDownloadFlagAndReopen(original)
        }
        if isDeveloperBuild(original.path) { return false }
        if UserDefaults.standard.bool(forKey: dontAskKey) { return false }

        let bundleName = running.lastPathComponent
        let appName = (bundleName as NSString).deletingPathExtension
        guard let folder = destinationFolder() else { return false }
        let destination = folder.appendingPathComponent(bundleName)
        // Already there (however the path is spelled): never replace the copy that is running.
        if isSameFile(destination, running) || isSameFile(destination, original) { return false }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Move \(appName) to your Applications folder?"
        alert.informativeText = "\(appName) is running from \(original.deletingLastPathComponent().lastPathComponent). "
            + "In Applications it shows up with your other apps, and Open at Login keeps working after a restart."
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: "Not Now")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        let response = alert.runModal()
        if alert.suppressionButton?.state == .on {
            UserDefaults.standard.set(true, forKey: dontAskKey)
        }
        guard response == .alertFirstButtonReturn else { return false }

        let fileManager = FileManager.default
        do {
            if fileManager.fileExists(atPath: destination.path) {
                // Replace an older copy of this app only; never touch a different app with the same name.
                guard Bundle(url: destination)?.bundleIdentifier == Bundle.main.bundleIdentifier else {
                    throw MoveError.nameTaken(appName)
                }
                try fileManager.trashItem(at: destination, resultingItemURL: nil)
            }
            try fileManager.copyItem(at: running, to: destination)
        } catch {
            let failure = NSAlert()
            failure.messageText = "Couldn't move \(appName)"
            failure.informativeText = "\(error.localizedDescription)\n\nYou can drag \(appName) into Applications in Finder instead."
            failure.runModal()
            return false
        }

        // The person already chose to open this app (Open Anyway), so the copy in Applications must not
        // be translocated again: drop the download flag, as Finder does when you drag an app there.
        removeQuarantine(at: destination)
        // Remove the copy left in Downloads so the app isn't listed twice. Fine if it fails.
        if original != destination {
            try? fileManager.trashItem(at: original, resultingItemURL: nil)
        }
        relaunch(destination)
        NSApp.terminate(nil)
        return true
    }

    private enum MoveError: LocalizedError {
        case nameTaken(String)
        var errorDescription: String? {
            switch self {
            case .nameTaken(let name): "A different app named \(name) is already in Applications."
            }
        }
    }

    private static func isSameFile(_ first: URL, _ second: URL) -> Bool {
        let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let one = try? first.resourceValues(forKeys: key).fileResourceIdentifier,
              let two = try? second.resourceValues(forKeys: key).fileResourceIdentifier else { return false }
        return one.isEqual(two)
    }

    private static func isInApplicationsFolder(_ path: String) -> Bool {
        let home = NSHomeDirectory()
        return path.hasPrefix("/Applications/") || path.hasPrefix(home + "/Applications/")
    }

    /// Builds from the repos (build/, .build/, dist/, Xcode) are left alone.
    private static func isDeveloperBuild(_ path: String) -> Bool {
        ["/build/", "/.build/", "/dist/", "/DerivedData/"].contains { path.contains($0) }
    }

    /// /Applications when it's writable (any admin account), otherwise ~/Applications.
    private static func destinationFolder() -> URL? {
        if FileManager.default.isWritableFile(atPath: "/Applications") {
            return URL(fileURLWithPath: "/Applications", isDirectory: true)
        }
        let userApps = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Applications", isDirectory: true)
        try? FileManager.default.createDirectory(at: userApps, withIntermediateDirectories: true)
        return FileManager.default.isWritableFile(atPath: userApps.path) ? userApps : nil
    }

    /// Where the app really is on disk when macOS runs it from a translocated copy.
    /// Uses the Security framework's translocation functions, the same ones Finder relies on.
    private static func originalLocation(of url: URL) -> URL {
        typealias IsTranslocated = @convention(c) (CFURL, UnsafeMutablePointer<Bool>, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Bool
        typealias OriginalPath = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
        guard let security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY),
              let isSymbol = dlsym(security, "SecTranslocateIsTranslocatedURL"),
              let originalSymbol = dlsym(security, "SecTranslocateCreateOriginalPathForURL") else { return url }
        let isTranslocated = unsafeBitCast(isSymbol, to: IsTranslocated.self)
        let originalPath = unsafeBitCast(originalSymbol, to: OriginalPath.self)
        var translocated = false
        guard isTranslocated(url as CFURL, &translocated, nil), translocated,
              let original = originalPath(url as CFURL, nil)?.takeRetainedValue() else { return url }
        return original as URL
    }

    /// Returns true when the app is reopening from `url` without the download flag.
    private static func clearDownloadFlagAndReopen(_ url: URL) -> Bool {
        removeQuarantine(at: url)
        // If the flag couldn't be removed (no write access), reopening would loop: keep running instead.
        guard getxattr(url.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) < 0 else { return false }
        relaunch(url)
        NSApp.terminate(nil)
        return true
    }

    private static func removeQuarantine(at url: URL) {
        removexattr(url.path, "com.apple.quarantine", XATTR_NOFOLLOW)
        let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
        while let item = items?.nextObject() as? URL {
            removexattr(item.path, "com.apple.quarantine", XATTR_NOFOLLOW)
        }
    }

    /// Opens the moved copy once this process has quit, so two copies never run at once.
    private static func relaunch(_ url: URL) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while /bin/kill -0 \(pid) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$1\"", "sh", url.path]
        try? task.run()
    }
}
