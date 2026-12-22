import MediaPlayer
import UIKit

/// The phone settings that make iOS show a still picture instead of moving
/// lock screen artwork. Apple names Low Power Mode, Reduce Motion and Auto-Play
/// Animated Images (shown in code as video autoplay), Low Data Mode and heat.
/// Low Data Mode isn't checked here.
struct LockScreenDiagnostics: Equatable, Sendable {
    var lowPowerMode: Bool
    var reduceMotion: Bool
    var videoAutoplay: Bool
    var supportsTallArtwork: Bool
    var animatedKeys: [String]
    var h264Refused: Bool
    var hot = false

    @MainActor
    static var current: LockScreenDiagnostics {
        LockScreenDiagnostics(
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            reduceMotion: UIAccessibility.isReduceMotionEnabled,
            videoAutoplay: UIAccessibility.isVideoAutoplayEnabled,
            supportsTallArtwork: LockScreenArt.isSupported,
            animatedKeys: MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys.sorted(),
            h264Refused: ClipWriter.h264Refused,
            hot: [.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
        )
    }

    /// What stops moving artwork, in words for Settings. Empty when nothing does.
    var blockers: [String] {
        var result: [String] = []
        if !supportsTallArtwork { result.append("This iPhone doesn't show moving artwork on the lock screen (iOS 26 or later is needed).") }
        if lowPowerMode { result.append("Low Power Mode is on. iOS shows a still picture until it's off.") }
        if reduceMotion { result.append("Reduce Motion is on (Settings → Accessibility → Motion).") }
        if !videoAutoplay { result.append("Auto-Play Animated Images is off (Settings → Accessibility → Motion).") }
        if hot { result.append("The iPhone is hot. iOS may show a still picture until it cools down.") }
        return result
    }

    var summary: String {
        "low power \(lowPowerMode ? "on" : "off"), reduce motion \(reduceMotion ? "on" : "off"), "
            + "auto-play \(videoAutoplay ? "on" : "off"), H.264 \(h264Refused ? "refused" : "ok"), keys \(animatedKeys)"
    }

    /// Notifications after which `current` may have changed.
    static let changes: [Notification.Name] = [
        .NSProcessInfoPowerStateDidChange,
        ProcessInfo.thermalStateDidChangeNotification,
        UIAccessibility.reduceMotionStatusDidChangeNotification,
        UIAccessibility.videoAutoplayStatusDidChangeNotification,
    ]
}
