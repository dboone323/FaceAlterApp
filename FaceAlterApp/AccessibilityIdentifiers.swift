import Foundation

/// Centralized, type-safe accessibility identifiers shared across the app
/// and UI testing suites. Eliminates magic strings and keeps selectors synchronized.
public enum UIElementID {
    public enum Main {
        public static let cameraView = "mainCameraView"
        public static let styledPreviewImage = "styledPreviewImage"
        public static let referencePhotoScrollView = "mainReferencePhotoScrollView"
        public static let takeReferenceButton = "mainTakeReferenceButton"
        public static let choosePhotoButton = "mainChoosePhotoButton"
        public static let warpButton = "mainWarpButton"
        public static let model3DButton = "main3DModelButton"
        public static let recordVideoButton = "mainRecordVideoButton"
        public static let applyStyleButton = "mainApplyStyleButton"
        public static let stylePicker = "mainStylePicker"
        public static let presetStrip = "mainPresetStrip"
    }

    public enum Warp {
        public static let blendedImage = "warpScreenBlendedImage"
        public static let backButton = "warpScreenBackButton"
        public static let uploadReferenceButton = "warpScreenUploadReferenceButton"
        public static let openRecordingButton = "warpScreenOpenRecordingButton"
        public static let blendSettingsPanel = "warpScreenBlendSettingsPanel"
        public static let filterPicker = "warpScreenFilterPicker"
        public static let blendModePicker = "warpScreenBlendModePicker"
        public static let strengthSlider = "warpScreenStrengthSlider"
        public static let edgeFeatherSlider = "warpScreenEdgeFeatherSlider"
        public static let brightnessSlider = "warpScreenBrightnessSlider"
        public static let contrastSlider = "warpScreenContrastSlider"
        public static let temperatureSlider = "warpScreenTemperatureSlider"
        public static let captureStillButton = "warpScreenCaptureStillButton"
        public static let recordVideoButton = "warpScreenRecordVideoButton"
        public static let telemetryBadge = "warpScreenTelemetryBadge"
        public static let splitSlider = "warpScreenSplitSlider"
        public static let splitHandle = "warpScreenSplitHandle"
        public static let presetStrip = "warpScreenPresetStrip"
        public static let toggleLandmarksButton = "warpScreenToggleLandmarksButton"
        public static let toggleMeshButton = "warpScreenToggleMeshButton"
        public static let toggleARButton = "warpScreenToggleARButton"
        public static let toggleSplitButton = "warpScreenToggleSplitButton"
        public static let collapseButton = "warpScreenCollapseButton"
    }

    public enum Viewer3D {
        public static let closeButton = "face3DViewerCloseButton"
        public static let exportButton = "face3DViewerExportButton"
        public static let titleLabel = "face3DViewerTitleLabel"
    }

    public enum Overlays {
        public static let landmarkOverlay = "landmarkOverlay"
        public static let realityKitOverlay = "realityKitOverlay"
        public static let arFeatureOverlay = "arFeatureOverlay"
    }
}
