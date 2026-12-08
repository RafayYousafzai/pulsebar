import SwiftUI

public struct MasterVolumeSection: View {
    public let engine: AudioMixerEngine
    @Environment(\.colorScheme) private var colorScheme

    public init(engine: AudioMixerEngine) {
        self.engine = engine
    }

    private var speakerIconName: String {
        if engine.isMasterMuted || engine.masterVolume <= 0.005 {
            return "speaker.slash.fill"
        } else if engine.masterVolume < 0.33 {
            return "speaker.wave.1.fill"
        } else if engine.masterVolume < 0.68 {
            return "speaker.wave.2.fill"
        } else {
            return "speaker.wave.3.fill"
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Sound")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer(minLength: 4)

                if !engine.outputDevices.isEmpty {
                    Menu {
                        ForEach(engine.outputDevices) { device in
                            Button {
                                engine.selectDefaultOutputDevice(device)
                            } label: {
                                Label {
                                    Text(device.name)
                                } icon: {
                                    Image(systemName: device.id == engine.defaultOutputDeviceID ? "checkmark" : device.symbolName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: engine.selectedDefaultOutputDevice?.symbolName ?? "speaker.wave.2.fill")
                                .font(.system(size: 10.5, weight: .medium))
                            Text(engine.selectedDefaultOutputDevice?.name ?? "Output")
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .foregroundStyle(.primary.opacity(0.82))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill((colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.063)))
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder((colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.077)), lineWidth: 0.5)
                                )
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 190, alignment: .trailing)
                }
            }

            HStack(spacing: 10) {
                Button {
                    engine.toggleMasterMute()
                } label: {
                    Image(systemName: speakerIconName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(engine.isMasterMuted ? Color.red : Color.primary.opacity(0.88))
                        .frame(width: 26, height: 26)
                        .background(
                            Circle()
                                .fill(engine.isMasterMuted
                                      ? Color.red.opacity(0.18)
                                      : (colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.067)))
                        )
                }
                .buttonStyle(.plain)
                .help(engine.isMasterMuted ? "Unmute System Output" : "Mute System Output")

                SmoothVolumeSlider(
                    value: Binding(
                        get: { engine.masterVolume },
                        set: { engine.setMasterVolume($0) }
                    ),
                    isMuted: engine.isMasterMuted,
                    isEnabled: engine.canControlMasterVolume,
                    prominent: true
                )

                Text(engine.isMasterMuted ? "Mute" : "\(Int(round(engine.masterVolume * 100)))%")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill((colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.053)))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder((colorScheme == .dark ? Color.white.opacity(0.15) : Color.black.opacity(0.077)), lineWidth: 0.6)
                )
        )
    }
}
