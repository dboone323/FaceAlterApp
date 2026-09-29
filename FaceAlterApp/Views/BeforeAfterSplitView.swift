import SwiftUI

/// An interactive split-view comparison slider allowing users to swipe or drag
/// a divider across the canvas to compare the raw un-altered camera feed with the
/// altered face warp in real time.
public struct BeforeAfterSplitView<Base: View, Altered: View>: View {
    @Binding public var splitPosition: CGFloat // 0.0 (all base) ... 1.0 (all altered)
    public let base: Base
    public let altered: Altered

    public init(
        splitPosition: Binding<CGFloat>,
        @ViewBuilder base: () -> Base,
        @ViewBuilder altered: () -> Altered
    ) {
        self._splitPosition = splitPosition
        self.base = base()
        self.altered = altered()
    }

    public var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let dividerX = max(0, min(w, w * splitPosition))

            ZStack(alignment: .leading) {
                // Base un-altered layer (full frame)
                base
                    .frame(width: w, height: h)

                // Altered face layer (masked to right side of divider)
                altered
                    .frame(width: w, height: h)
                    .mask(
                        HStack(spacing: 0) {
                            Spacer()
                                .frame(width: dividerX)
                            Rectangle()
                                .frame(width: max(0, w - dividerX))
                        }
                        .frame(width: w, height: h)
                    )

                // Vertical Divider Line
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 2.5, height: h)
                    .offset(x: dividerX - 1.25)
                    .shadow(color: .black.opacity(0.4), radius: 3)

                // Circular Drag Handle
                Button(action: {}) {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 32, height: 32)
                        .overlay(
                            HStack(spacing: 3) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 9, weight: .bold))
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .foregroundColor(.black)
                        )
                        .shadow(color: .black.opacity(0.35), radius: 4)
                }
                .buttonStyle(.plain)
                .offset(x: dividerX - 16, y: h / 2 - 16)
                .accessibilityIdentifier(UIElementID.Warp.splitHandle)
                .accessibilityLabel("Comparison Split Handle")
                .accessibilityHint("Drag to move the comparison divider, or swipe up or down to adjust it")
                .accessibilityValue(String(format: "%.2f", splitPosition))
                // The Button's action is intentionally empty (drag does the work),
                // so expose VoiceOver adjustment directly: swipe up/down moves
                // the divider without needing the drag gesture.
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment:
                        splitPosition = min(1.0, splitPosition + 0.05)
                    case .decrement:
                        splitPosition = max(0.0, splitPosition - 0.05)
                    @unknown default:
                        break
                    }
                }
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            let newX = max(0, min(w, value.location.x))
                            splitPosition = w > 0 ? newX / w : 0.5
                        }
                )
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(UIElementID.Warp.splitSlider)
        }
    }
}
