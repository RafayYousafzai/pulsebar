import AppKit
import SwiftUI

public struct PopoverRootView: View {
    public let engine: AudioMixerEngine

    @Environment(\.colorScheme) private var colorScheme
    @State private var launchAtLogin: Bool = false
    @State private var iconStyle: MenuBarIconStyle = .equalizerCircle

    public init(engine: AudioMixerEngine) {
        self.engine = engine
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
                            .fill((colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.042)))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder((colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.063)), lineWidth: 0.5)
                            )
                    )
                } else if engine.apps.count <= 6 {
                    VStack(spacing: 7) {
                        appRows
                    }
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(spacing: 7) {
                            appRows
                        }
                    }
                    .frame(maxHeight: 320)
                }
            }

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
                                .fill((colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.049)))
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
