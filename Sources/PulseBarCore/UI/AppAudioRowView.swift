import SwiftUI

public struct AppAudioRowView: View {
    public let app: ManagedAudioApp
    public let outputDevices: [AudioOutputDevice]
    public let onVolumeChange: (Float) -> Void
    public let onToggleMute: () -> Void
    public let onSelectDevice: (String?) -> Void

    @Environment(\.colorScheme) private var colorScheme

    public init(
        app: ManagedAudioApp,
        outputDevices: [AudioOutputDevice],
        onVolumeChange: @escaping (Float) -> Void,
        onToggleMute: @escaping () -> Void,
        onSelectDevice: @escaping (String?) -> Void
    ) {
        self.app = app
        self.outputDevices = outputDevices
        self.onVolumeChange = onVolumeChange
        self.onToggleMute = onToggleMute
        self.onSelectDevice = onSelectDevice
    }

    private var customDevice: AudioOutputDevice? {
        guard let uid = app.customOutputDeviceUID else { return nil }
        return outputDevices.first(where: { $0.uid == uid })
    }

    private var muteSymbol: String {
        if app.isMuted || app.volume <= 0.005 {
            return "speaker.slash.fill"
        } else if app.volume < 0.5 {
            return "speaker.wave.1.fill"
        } else {
            return "speaker.wave.2.fill"
        }
    }

    public var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button(action: onToggleMute) {
                    ZStack(alignment: .bottomTrailing) {
                        Image(nsImage: app.icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 22, height: 22)
                            .opacity(app.isMuted ? 0.45 : (app.isRunningOutput ? 1.0 : 0.78))

                        if app.isRunningOutput && !app.isMuted {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6, height: 6)
                                .overlay(Circle().stroke(Color.black.opacity(0.30), lineWidth: 0.8))
                                .offset(x: 2, y: 2)
                        }
                    }
                }
                .buttonStyle(.plain)
                .help(app.isMuted ? "Unmute \(app.displayName)" : "Mute \(app.displayName)")

                Text(app.displayName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(app.isRunningOutput ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if outputDevices.count > 1 || app.customOutputDeviceUID != nil {
                    Menu {
                        Button {
                            onSelectDevice(nil)
                        } label: {
                            Label(
                                "System Default",
                                systemImage: app.customOutputDeviceUID == nil ? "checkmark" : "speaker.wave.2"
                            )
                        }

                        Divider()

                        ForEach(outputDevices) { dev in
                            Button {
                                onSelectDevice(dev.uid)
                            } label: {
                                Label(
                                    dev.name,
                                    systemImage: app.customOutputDeviceUID == dev.uid ? "checkmark" : dev.symbolName
                                )
                            }
                        }
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: customDevice?.symbolName ?? "arrow.triangle.branch")
                                .font(.system(size: 9.5, weight: .semibold))
                            if let custom = customDevice {
                                Text(custom.name)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .lineLimit(1)
                                    .frame(maxWidth: 74)
                            }
                        }
                        .foregroundStyle(customDevice != nil ? Color.accentColor : Color.primary.opacity(0.70))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(customDevice != nil
                                      ? Color.accentColor.opacity(0.18)
                                      : (colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.059)))
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Route \(app.displayName) to a specific output device")
                }

                Text(app.isMuted ? "Mute" : "\(Int(round(app.volume * 100)))%")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(app.isMuted ? Color.red.opacity(0.9) : .secondary)
                    .frame(width: 34, alignment: .trailing)
            }

            HStack(spacing: 8) {
                Button(action: onToggleMute) {
                    Image(systemName: muteSymbol)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(app.isMuted ? Color.red : Color.primary.opacity(0.72))
                        .frame(width: 22, height: 18)
                }
                .buttonStyle(.plain)
                .help(app.isMuted ? "Unmute" : "Mute")

                SmoothVolumeSlider(
                    value: Binding(
                        get: { app.volume },
                        set: { onVolumeChange($0) }
                    ),
                    isMuted: app.isMuted,
                    meterLevel: app.meterLevel,
                    onResetDoubleTap: {
                        onVolumeChange(1.0)
                    }
                )
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill((colorScheme == .dark ? Color.white.opacity(0.075) : Color.black.opacity(0.049)))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder((colorScheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.07)), lineWidth: 0.6)
                )
        )
    }
}
