/// Preset face alteration archetypes inspired by Snapchat Lens Studio and procedural AR filters.
public enum FacePresetType: String, CaseIterable, Identifiable, Sendable {
    case none = "None"
    case male = "Male"
    case female = "Female"
    case alien = "Alien"
    case dog = "Dog"
    case cat = "Cat"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "Custom"
        case .male: return "Male"
        case .female: return "Female"
        case .alien: return "Alien"
        case .dog: return "Dog"
        case .cat: return "Cat"
        }
    }

    public var systemIcon: String {
        switch self {
        case .none: return "person.crop.circle"
        case .male: return "figure.stand"
        case .female: return "figure.dress.line.vertical.figure"
        case .alien: return "sparkles"
        case .dog: return "pawprint.fill"
        case .cat: return "cat.fill" // fallback handled in view if sf-symbol varies
        }
    }

    public var subtitle: String {
        switch self {
        case .none: return "Uploaded reference photo"
        case .male: return "Chiseled jaw & strong brow"
        case .female: return "Glamour taper & eye enhancement"
        case .alien: return "Enlarged eyes & V-chin taper"
        case .dog: return "Puppy ears, snout & tongue"
        case .cat: return "Cat ears, whiskers & cat-eyes"
        }
    }

    /// Color grading filter associated with this preset.
    var defaultFilter: FilterType {
        switch self {
        case .none: return .none
        case .male: return .contrast
        case .female: return .warmth
        case .alien: return .cool
        case .dog: return .fade
        case .cat: return .none
        }
    }
}
