import Foundation

/// Real-time telemetry produced during each frame composition of the warp pipeline.
/// Exposed through accessibility attributes on the rendered image view so that UI
/// tests can deterministically verify that a genuine face alteration occurred
/// without mocks or stubs.
public struct WarpExecutionTelemetry: Sendable, Equatable {
    public let isAltered: Bool
    public let controlPointCount: Int
    public let activeFilter: String
    public let blendMode: String
    public let activePreset: String
    public let renderDurationMs: Double
    public let faceDetected: Bool
    public let mouthOpen: Bool
    public let fps: Double

    public init(
        isAltered: Bool = false,
        controlPointCount: Int = 0,
        activeFilter: String = "None",
        blendMode: String = "Normal",
        activePreset: String = "None",
        renderDurationMs: Double = 0.0,
        faceDetected: Bool = false,
        mouthOpen: Bool = false,
        fps: Double = 0.0
    ) {
        self.isAltered = isAltered
        self.controlPointCount = controlPointCount
        self.activeFilter = activeFilter
        self.blendMode = blendMode
        self.activePreset = activePreset
        self.renderDurationMs = renderDurationMs
        self.faceDetected = faceDetected
        self.mouthOpen = mouthOpen
        self.fps = fps
    }

    /// Serialized key-value summary designed specifically for deterministic UI testing assertions.
    public var accessibilitySummary: String {
        "altered:\(isAltered);preset:\(activePreset.lowercased());points:\(controlPointCount);filter:\(activeFilter.lowercased());mode:\(blendMode.lowercased());mouthOpen:\(mouthOpen);face:\(faceDetected)"
    }

    /// User-friendly label for the on-screen HUD telemetry badge.
    public var displayBadgeText: String {
        if isAltered {
            return String(format: "%@ • %d pts • %.1fms • %.0f fps", activePreset, controlPointCount, renderDurationMs, fps)
        } else if faceDetected {
            return "Tracking Face • Unaltered"
        } else {
            return "Searching for Face..."
        }
    }
}
