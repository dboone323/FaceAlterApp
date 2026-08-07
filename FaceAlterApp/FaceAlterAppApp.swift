import SwiftUI
import os.log

/// Centralized logging infrastructure for FaceAlterApp
public enum AppLogger {
    public static let subsystem = Bundle.main.bundleIdentifier ?? "com.facealtapp"
    
    public static let camera = os.Logger(subsystem: subsystem, category: "camera")
    public static let warping = os.Logger(subsystem: subsystem, category: "warping")
    public static let recording = os.Logger(subsystem: subsystem, category: "recording")
    public static let photoProcessing = os.Logger(subsystem: subsystem, category: "photoProcessing")
    public static let ui = os.Logger(subsystem: subsystem, category: "ui")
    public static let general = os.Logger(subsystem: subsystem, category: "general")
    public static let arkit = os.Logger(subsystem: subsystem, category: "arkit")
    public static let rawProcessor = os.Logger(subsystem: subsystem, category: "rawProcessor")
}

/// Extension to log errors with standard formatting
extension AppLogger {
    public static func logError(_ logger: os.Logger, category: String, message: String, error: Error? = nil) {
        let errorDesc = error.map { " - \($0.localizedDescription)" } ?? ""
        logger.error("[ERROR] \(category): \(message)\(errorDesc)")
    }
    
    public static func logWarning(_ logger: os.Logger, message: String) {
        logger.warning("[WARN] \(message)")
    }
    
    public static func logDebug(_ logger: os.Logger, message: String) {
        logger.debug("[DEBUG] \(message)")
    }
}

@main
struct FaceAlterAppApp: App {
    init() {
        AppLogger.general.debug("FaceAlterApp starting up")
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
