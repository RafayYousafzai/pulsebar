import AppKit
import CoreAudio
import Darwin
import Foundation

public struct ResolvedAudioAppGroup: Identifiable, Sendable {
    public let id: String // Canonical bundle ID or executable identifier
    public let displayName: String
    public let bundleURL: URL?
    public let representativePID: pid_t
    public var processObjectIDs: [AudioObjectID]
    public var isRunningOutput: Bool

    public init(
        id: String,
        displayName: String,
        bundleURL: URL?,
        representativePID: pid_t,
        processObjectIDs: [AudioObjectID],
        isRunningOutput: Bool
    ) {
        self.id = id
        self.displayName = displayName
        self.bundleURL = bundleURL
        self.representativePID = representativePID
        self.processObjectIDs = processObjectIDs
        self.isRunningOutput = isRunningOutput
    }
}

public enum ProcessResolver {
    private typealias ResponsiblePIDFn = @convention(c) (pid_t) -> pid_t

    private static let responsiblePIDLookup: ResponsiblePIDFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        return unsafeBitCast(sym, to: ResponsiblePIDFn.self)
    }()

    /// Extracts the outermost `.app` bundle path from an executable or helper path.
    /// Example: `/Applications/Google Chrome.app/Contents/Frameworks/.../Google Chrome Helper.app/Contents/MacOS/...`
    /// -> `/Applications/Google Chrome.app`
    public static func outermostAppBundleURL(fromExecutablePath path: String) -> URL? {
        guard !path.isEmpty else { return nil }
        let components = (path as NSString).pathComponents
        var currentPath = ""
        for comp in components {
            if comp == "/" {
                currentPath = "/"
                continue
            }
            if currentPath == "/" {
                currentPath = "/\(comp)"
            } else {
                currentPath = "\(currentPath)/\(comp)"
            }
            if comp.hasSuffix(".app") {
                return URL(fileURLWithPath: currentPath, isDirectory: true)
            }
        }
        return nil
    }

    public static func executablePath(forPID pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }

    public static func parentPID(of pid: pid_t) -> pid_t? {
        guard pid > 1 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        let rc = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        guard rc == 0, size > 0 else { return nil }
        let ppid = info.kp_eproc.e_ppid
        return ppid > 1 && ppid != pid ? ppid : nil
    }

    /// Walks responsibility & parent PID chains to locate the top-level user-facing application PID.
    public static func resolveHostPID(from startPID: pid_t) -> pid_t {
        if let fn = responsiblePIDLookup {
            let resp = fn(startPID)
            if resp > 1 && resp != startPID {
                return resp
            }
        }

        var current = startPID
        var bestCandidate = startPID
        for _ in 0..<6 {
            if let app = NSRunningApplication(processIdentifier: current),
               app.activationPolicy == .regular {
                bestCandidate = current
            }
            guard let parent = parentPID(of: current) else { break }
            current = parent
        }
        if let app = NSRunningApplication(processIdentifier: current),
           app.activationPolicy == .regular {
            bestCandidate = current
        }
        return bestCandidate
    }

    private static let ignoredSystemBundlePrefixes: [String] = [
        "com.apple.audio.",
        "com.apple.coreaudiod",
        "com.apple.SpeechRecognitionCore",
        "com.apple.accessibility.",
        "com.apple.systemsound",
        "com.apple.UniversalAccess",
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.NotificationCenter",
        "com.apple.WindowManager",
        "com.apple.Siri"
    ]

    public static func shouldIgnoreSystemDaemon(bundleID: String, executableName: String) -> Bool {
        for prefix in ignoredSystemBundlePrefixes where bundleID.hasPrefix(prefix) {
            return true
        }
        let ignoredBinaries: Set<String> = ["coreaudiod", "audiomxd", "avconferenced", "heard", "OSDUIHelper", "loginwindow"]
        return ignoredBinaries.contains(executableName)
    }

    @MainActor
    public static func snapshotAudioApps() -> [ResolvedAudioAppGroup] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let processObjects = CoreAudioHelpers.getObjectIDArray(
            CoreAudioHelpers.systemObject,
            selector: kAudioHardwarePropertyProcessObjectList
        )

        var grouped: [String: ResolvedAudioAppGroup] = [:]

        for objID in processObjects {
            guard let rawPID = CoreAudioHelpers.getPID(objID),
                  rawPID > 1,
                  rawPID != myPID else {
                continue
            }

            let isRunningOutput = (CoreAudioHelpers.getUInt32(objID, selector: kAudioProcessPropertyIsRunningOutput) ?? 0) != 0
            let rawBundleID = CoreAudioHelpers.getString(objID, selector: kAudioProcessPropertyBundleID) ?? ""

            let hostPID = resolveHostPID(from: rawPID)
            if hostPID == myPID { continue }

            let rawExecPath = executablePath(forPID: rawPID) ?? ""
            let hostExecPath = executablePath(forPID: hostPID) ?? rawExecPath

            // Prefer outermost .app bundle from hostPID, then rawPID
            let outerBundleURL = outermostAppBundleURL(fromExecutablePath: hostExecPath)
                ?? outermostAppBundleURL(fromExecutablePath: rawExecPath)

            var resolvedBundleID = ""
            var displayName = ""
            var finalBundleURL = outerBundleURL
            var finalPID = hostPID

            if let bundleURL = outerBundleURL, let bundle = Bundle(url: bundleURL) {
                resolvedBundleID = bundle.bundleIdentifier ?? ""
                displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? bundleURL.deletingPathExtension().lastPathComponent
            }

            if let runningApp = NSRunningApplication(processIdentifier: hostPID) {
                if resolvedBundleID.isEmpty {
                    resolvedBundleID = runningApp.bundleIdentifier ?? ""
                }
                if displayName.isEmpty {
                    displayName = runningApp.localizedName ?? ""
                }
                if finalBundleURL == nil {
                    finalBundleURL = runningApp.bundleURL
                }
            }

            // Special fallback for WebKit GPU XPC process if responsibility lookup didn't map it
            if (rawBundleID.hasPrefix("com.apple.WebKit.") || resolvedBundleID.hasPrefix("com.apple.WebKit.")),
               let safari = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").first {
                resolvedBundleID = "com.apple.Safari"
                displayName = safari.localizedName ?? "Safari"
                finalBundleURL = safari.bundleURL
                finalPID = safari.processIdentifier
            }

            if resolvedBundleID.isEmpty {
                resolvedBundleID = !rawBundleID.isEmpty
                    ? rawBundleID
                    : (URL(fileURLWithPath: hostExecPath).lastPathComponent.isEmpty ? "pid.\(hostPID)" : URL(fileURLWithPath: hostExecPath).lastPathComponent)
            }

            let execName = URL(fileURLWithPath: hostExecPath).lastPathComponent
            if shouldIgnoreSystemDaemon(bundleID: resolvedBundleID, executableName: execName) && !isRunningOutput {
                continue
            }
            if resolvedBundleID == "com.rafay.pulsebar" {
                continue
            }

            if displayName.isEmpty {
                displayName = execName.isEmpty ? resolvedBundleID : execName
            }

            if var existing = grouped[resolvedBundleID] {
                if !existing.processObjectIDs.contains(objID) {
                    existing.processObjectIDs.append(objID)
                }
                existing.isRunningOutput = existing.isRunningOutput || isRunningOutput
                grouped[resolvedBundleID] = existing
            } else {
                grouped[resolvedBundleID] = ResolvedAudioAppGroup(
                    id: resolvedBundleID,
                    displayName: displayName,
                    bundleURL: finalBundleURL,
                    representativePID: finalPID,
                    processObjectIDs: [objID],
                    isRunningOutput: isRunningOutput
                )
            }
        }

        return Array(grouped.values)
    }

    @MainActor
    public static func icon(for group: ResolvedAudioAppGroup) -> NSImage {
        if let url = group.bundleURL {
            let img = NSWorkspace.shared.icon(forFile: url.path)
            img.size = NSSize(width: 28, height: 28)
            return img
        }
        if let app = NSRunningApplication(processIdentifier: group.representativePID),
           let icon = app.icon {
            icon.size = NSSize(width: 28, height: 28)
            return icon
        }
        let fallback = NSImage(systemSymbolName: "music.note.list", accessibilityDescription: group.displayName)
            ?? NSImage(size: NSSize(width: 28, height: 28))
        return fallback
    }
}
