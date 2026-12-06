import AppKit
import SwiftUI

public struct PopoverRootView: View {
    public let engine: AudioMixerEngine
    public let nowPlaying: NowPlayingController
    public var onStructureChanged: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @State private var launchAtLogin: Bool = false
    @State private var iconStyle: MenuBarIconStyle = .equalizerCircle

    public init(
        engine: AudioMixerEngine,
        nowPlaying: NowPlayingController,
        onStructureChanged: (() -> Void)? = nil
    ) {
        self.engine = engine
        self.nowPlaying = nowPlaying
        self.onStructureChanged = onStructureChanged
    }

    private var layoutFingerprint: Int {
        var hasher = Hasher()
        hasher.combine(min(engine.apps.count, 6))
        hasher.combine(nowPlaying.currentItem != nil)
        return hasher.finalize()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            MasterVolumeSection(engine: engine)

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Applications")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)

                    Spacer()

                    if engine.apps.contains(where: { $0.requiresActiveTap }) {
                        Button("Reset") {
                            engine.resetAllAppSettings()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .help("Reset all app volumes and routes to 100% System Default")
                    }
                }
                .padding(.horizontal, 4)

                if engine.apps.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Text("No apps playing audio")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 14)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.white.opacity(colorScheme == .dark ? 0.06 : 0.30))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.11 : 0.45), lineWidth: 0.5)
                            )
                    )
                } else if engine.apps.count <= 5 {
                    VStack(spacing: 7) {
                        appRows
                    }
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(spacing: 7) {
                            appRows
                        }
                    }
                    .frame(maxHeight: 295)
                }
            }

            NowPlayingBarView(controller: nowPlaying)

            HStack {
                Text("Double-click any slider to reset")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.75))

                Spacer()

                Menu {
                    Menu("Menu Bar Icon") {
                        ForEach(MenuBarIconStyle.allCases, id: \.rawValue) { style in
                            Button {
                                iconStyle = style
                                engine.preferences.menuBarIconStyle = style
                            } label: {
                                if iconStyle == style {
                                    Label(style.title, systemImage: "checkmark")
                                } else {
                                    Text(style.title)
                                }
                            }
                        }
                    }

                    Toggle("Launch at Login", isOn: Binding(
                        get: { launchAtLogin },
                        set: { newVal in
                            launchAtLogin = newVal
                            engine.preferences.launchAtLoginEnabled = newVal
                        }
                    ))

                    Button("Reset All App Volumes") {
                        engine.resetAllAppSettings()
                    }

                    Divider()

                    Button("Quit PulseBar") {
                        NSApplication.shared.terminate(nil)
                    }
                    .keyboardShortcut("q")
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 22)
                        .background(
                            Circle()
                                .fill(Color.white.opacity(colorScheme == .dark ? 0.08 : 0.35))
                        )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(.horizontal, 4)
        }
        .padding(13)
        .frame(width: 332)
        .onAppear {
            launchAtLogin = engine.preferences.launchAtLoginEnabled
            iconStyle = engine.preferences.menuBarIconStyle
        }
        .onChange(of: layoutFingerprint) { _, _ in
            onStructureChanged?()
        }
    }

    @ViewBuilder
    private var appRows: some View {
        ForEach(engine.apps) { app in
            AppAudioRowView(
                app: app,
                outputDevices: engine.outputDevices,
                onVolumeChange: { newVol in
                    engine.setAppVolume(newVol, for: app.id)
                },
                onToggleMute: {
                    engine.toggleAppMute(for: app.id)
                },
                onSelectDevice: { deviceUID in
                    engine.setAppOutputDevice(uid: deviceUID, for: app.id)
                }
            )
        }
    }
}
