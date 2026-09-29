import SwiftUI

/// Horizontal selection carousel for face alter presets (None, Male, Female, Alien, Dog, Cat).
/// Embeddable in both ContentView and WarpScreen.
public struct PresetCarouselView: View {
    @Binding public var selectedPreset: FacePresetType
    public var onSelect: ((FacePresetType) -> Void)? = nil

    public init(
        selectedPreset: Binding<FacePresetType>,
        onSelect: ((FacePresetType) -> Void)? = nil
    ) {
        self._selectedPreset = selectedPreset
        self.onSelect = onSelect
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(FacePresetType.allCases) { preset in
                    let isSelected = selectedPreset == preset
                    Button {
                        selectedPreset = preset
                        onSelect?(preset)
                    } label: {
                        VStack(spacing: 4) {
                            ZStack {
                                Circle()
                                    .fill(isSelected ? Color.blue : Color.black.opacity(0.45))
                                    .frame(width: 44, height: 44)
                                    .overlay(
                                        Circle()
                                            .stroke(isSelected ? Color.white : Color.white.opacity(0.2), lineWidth: isSelected ? 2 : 1)
                                    )

                                Image(systemName: iconName(for: preset))
                                    .font(.system(size: 20))
                                    .foregroundColor(isSelected ? .white : .white.opacity(0.85))
                            }

                            Text(preset.displayName)
                                .font(.system(size: 11, weight: isSelected ? .bold : .medium))
                                .foregroundColor(isSelected ? .white : .white.opacity(0.8))
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("presetCard_\(preset.rawValue)")
                    .accessibilityLabel("\(preset.displayName) Preset")
                    .accessibilityHint(preset.subtitle)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 8)
        }
    }

    private func iconName(for preset: FacePresetType) -> String {
        switch preset {
        case .none: return "person.crop.circle"
        case .male: return "figure.stand"
        case .female: return "figure.dress.line.vertical.figure"
        case .alien: return "sparkles"
        case .dog: return "pawprint.fill"
        case .cat: return "heart.fill"
        }
    }
}
