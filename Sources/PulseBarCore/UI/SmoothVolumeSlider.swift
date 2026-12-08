import SwiftUI

public struct SmoothVolumeSlider: View {
    @Binding public var value: Float
    public var isMuted: Bool
    public var isEnabled: Bool
    public var prominent: Bool
    public var meterLevel: Float
    public var onResetDoubleTap: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false
    @State private var localDragValue: Float?

    public init(
        value: Binding<Float>,
        isMuted: Bool = false,
        isEnabled: Bool = true,
        prominent: Bool = false,
        meterLevel: Float = 0.0,
        onResetDoubleTap: (() -> Void)? = nil
    ) {
        self._value = value
        self.isMuted = isMuted
        self.isEnabled = isEnabled
        self.prominent = prominent
        self.meterLevel = meterLevel
        self.onResetDoubleTap = onResetDoubleTap
    }

    public var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let isDragging = (localDragValue != nil)
            let effectiveValue = localDragValue ?? value
            let clamped = CGFloat(min(max(effectiveValue, 0.0), 1.0))
            let activeRatio = (isMuted && !isDragging) ? 0.0 : clamped

            let baseHeight: CGFloat = prominent ? 18.0 : 11.0
            let hoverHeight: CGFloat = prominent ? 20.0 : 13.0
            let trackHeight: CGFloat = (isHovering || isDragging) ? hoverHeight : baseHeight
            let fillWidth = max(0, min(width, activeRatio * width))
            let meterWidth = max(0, min(width, CGFloat(min(max(meterLevel, 0.0), 1.0)) * width * activeRatio))

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.09))
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder((colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.049)), lineWidth: 0.5)
                    )
                    .frame(height: trackHeight)

                if meterWidth > 2 && !isMuted {
                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.cyan.opacity(0.55),
                                    Color.mint.opacity(0.80)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(trackHeight, meterWidth), height: trackHeight)
                }

                if fillWidth > 0.5 {
                    Capsule(style: .continuous)
                        .fill(
                            (isMuted && !isDragging)
                                ? Color.secondary.opacity(0.32)
                                : (colorScheme == .dark ? Color.white.opacity(0.93) : Color.black.opacity(0.09))
                        )
                        .frame(width: max(trackHeight * 0.65, fillWidth), height: trackHeight)
                }

                if !prominent && isEnabled && (isHovering || isDragging || fillWidth < trackHeight) {
                    let knobSize = trackHeight + 3.0
                    Circle()
                        .fill(Color.white)
                        .shadow(color: Color.black.opacity(0.22), radius: 2, x: 0, y: 1)
                        .frame(width: knobSize, height: knobSize)
                        .offset(x: min(max(0, fillWidth - knobSize * 0.5), max(0, width - knobSize)))
                }
            }
            .transaction { tx in
                if isDragging {
                    tx.animation = nil
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        guard isEnabled else { return }
                        let next = Float(min(max(drag.location.x / width, 0.0), 1.0))
                        localDragValue = next
                        value = next
                    }
                    .onEnded { _ in
                        localDragValue = nil
                    }
            )
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    guard isEnabled else { return }
                    localDragValue = nil
                    onResetDoubleTap?()
                }
            )
            .onHover { hovering in
                isHovering = hovering
            }
        }
        .frame(height: prominent ? 22 : 18)
        .opacity(isEnabled ? 1.0 : 0.45)
    }
}
