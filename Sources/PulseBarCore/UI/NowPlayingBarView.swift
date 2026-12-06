import SwiftUI

public struct NowPlayingBarView: View {
    public let controller: NowPlayingController
    @Environment(\.colorScheme) private var colorScheme

    public init(controller: NowPlayingController) {
        self.controller = controller
    }

    public var body: some View {
        if let item = controller.currentItem {
            HStack(spacing: 10) {
                Button {
                    controller.activatePlayerApp()
                } label: {
                    HStack(spacing: 9) {
                        Image(nsImage: item.icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 30, height: 30)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(item.title)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Text(item.subtitle)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open \(item.appName)")

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    TransportIconButton(symbol: "backward.fill", size: 11) {
                        controller.previousTrack()
                    }
                    TransportIconButton(
                        symbol: item.isPlaying ? "pause.fill" : "play.fill",
                        size: 13,
                        prominent: true
                    ) {
                        controller.togglePlayPause()
                    }
                    TransportIconButton(symbol: "forward.fill", size: 11) {
                        controller.nextTrack()
                    }
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white.opacity(colorScheme == .dark ? 0.08 : 0.38))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.15 : 0.55), lineWidth: 0.6)
                    )
            )
        }
    }
}

private struct TransportIconButton: View {
    let symbol: String
    let size: CGFloat
    var prominent: Bool = false
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: prominent ? 28 : 24, height: prominent ? 28 : 24)
                .background(
                    Circle()
                        .fill(Color.white.opacity(
                            hovering
                                ? (colorScheme == .dark ? 0.20 : 0.60)
                                : (prominent ? (colorScheme == .dark ? 0.12 : 0.42) : 0.0)
                        ))
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
