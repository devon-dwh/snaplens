import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Represents a frozen Retina screenshot of one display along with detected on-screen window rectangles
/// in display-local top-left point coordinates (matching `CaptureCanvasView` where `isFlipped == true`).
struct DisplayCaptureSnapshot: @unchecked Sendable {
    let displayID: CGDirectDisplayID
    let screen: NSScreen
    let image: CGImage
    let displaySizePoints: CGSize
    let backingScaleFactor: CGFloat
    /// Ordered front-to-back in display-local top-left coordinates.
    let windowRects: [DetectedWindowRect]

    var pixelScaleX: CGFloat {
        displaySizePoints.width > 0 ? CGFloat(image.width) / displaySizePoints.width : backingScaleFactor
    }

    var pixelScaleY: CGFloat {
        displaySizePoints.height > 0 ? CGFloat(image.height) / displaySizePoints.height : backingScaleFactor
    }

    /// Crops the Retina CGImage using a rectangle in display-local top-left point coordinates.
    func croppedCGImage(for localRect: CGRect) -> CGImage? {
        let clamped = localRect.intersection(CGRect(origin: .zero, size: displaySizePoints))
        guard clamped.width >= 1, clamped.height >= 1 else { return nil }

        let pixelRect = CGRect(
            x: floor(clamped.minX * pixelScaleX),
            y: floor(clamped.minY * pixelScaleY),
            width: max(1, round(clamped.width * pixelScaleX)),
            height: max(1, round(clamped.height * pixelScaleY))
        ).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))

        guard pixelRect.width >= 1, pixelRect.height >= 1 else { return nil }
        return image.cropping(to: pixelRect)
    }
}

struct DetectedWindowRect: Sendable, Equatable {
    let rect: CGRect
    let ownerName: String
    let title: String
}

enum ScreenCaptureError: LocalizedError {
    case permissionDenied
    case noDisplaysFound
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得「屏幕录制」权限，请在系统设置中授权 SnapLens 后重试。"
        case .noDisplaysFound:
            return "未检测到可用显示器。"
        case .captureFailed(let detail):
            return "屏幕截取失败：\(detail)"
        }
    }
}

/// Captures crisp full-Retina snapshots across all connected displays via ScreenCaptureKit
/// and collects front-to-back window bounds for WeChat-style hover window detection.
@MainActor
enum ScreenCaptureEngine {
    static var hasScreenRecordingPermission: Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    static func requestScreenRecordingPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    static func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    static func captureAllDisplays() async throws -> [DisplayCaptureSnapshot] {
        guard hasScreenRecordingPermission else {
            _ = requestScreenRecordingPermission()
            throw ScreenCaptureError.permissionDenied
        }

        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            throw ScreenCaptureError.noDisplaysFound
        }

        let primaryHeight = screens.first?.frame.height ?? 0
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }

        let myPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps = content.applications.filter { $0.processID == myPID }
        let scDisplaysByID = Dictionary(uniqueKeysWithValues: content.displays.map { ($0.displayID, $0) })

        // Collect front-to-back window geometry using CGWindowListCopyWindowInfo for exact Z-order.
        let rawWindows = collectOnScreenWindows(excludingPID: myPID)

        var results: [DisplayCaptureSnapshot] = []
        for screen in screens {
            guard let displayID = screen.displayID,
                  let scDisplay = scDisplaysByID[displayID] else {
                continue
            }

            let scale = screen.backingScaleFactor
            let displaySize = screen.frame.size
            let pixelWidth = max(1, Int(round(displaySize.width * scale)))
            let pixelHeight = max(1, Int(round(displaySize.height * scale)))

            let filter = SCContentFilter(
                display: scDisplay,
                excludingApplications: excludedApps,
                exceptingWindows: []
            )
            let config = SCStreamConfiguration()
            config.width = pixelWidth
            config.height = pixelHeight
            config.showsCursor = false
            config.capturesAudio = false
            config.scalesToFit = false
            config.pixelFormat = kCVPixelFormatType_32BGRA
            if let csName = screen.colorSpace?.cgColorSpace?.name {
                config.colorSpaceName = csName
            } else {
                config.colorSpaceName = CGColorSpace.displayP3
            }

            do {
                let cgImage = try await SCScreenshotManager.captureImage(
                    contentFilter: filter,
                    configuration: config
                )

                // Convert screen frame from AppKit global bottom-left to CG global top-left.
                let displayCGRect = CGRect(
                    x: screen.frame.minX,
                    y: primaryHeight - screen.frame.maxY,
                    width: displaySize.width,
                    height: displaySize.height
                )

                let localWindows: [DetectedWindowRect] = rawWindows.compactMap { win in
                    let clipped = win.cgRect.intersection(displayCGRect)
                    guard clipped.width >= 36, clipped.height >= 28 else { return nil }
                    let localRect = CGRect(
                        x: clipped.minX - displayCGRect.minX,
                        y: clipped.minY - displayCGRect.minY,
                        width: clipped.width,
                        height: clipped.height
                    )
                    return DetectedWindowRect(
                        rect: localRect,
                        ownerName: win.ownerName,
                        title: win.title
                    )
                }

                results.append(
                    DisplayCaptureSnapshot(
                        displayID: displayID,
                        screen: screen,
                        image: cgImage,
                        displaySizePoints: displaySize,
                        backingScaleFactor: scale,
                        windowRects: localWindows
                    )
                )
            } catch {
                throw ScreenCaptureError.captureFailed(error.localizedDescription)
            }
        }

        if results.isEmpty {
            throw ScreenCaptureError.noDisplaysFound
        }
        return results
    }

    private struct RawWindowEntry {
        let cgRect: CGRect
        let ownerName: String
        let title: String
    }

    private static func collectOnScreenWindows(excludingPID: pid_t) -> [RawWindowEntry] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let infoList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var entries: [RawWindowEntry] = []
        for info in infoList {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  pid != excludingPID else {
                continue
            }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            // Keep normal application windows and floating panels, skip wallpaper & system overlay layers.
            guard layer >= 0 && layer <= 25 else { continue }

            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1.0
            guard alpha > 0.05 else { continue }

            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            if owner == "Window Server" || owner == "Control Center" || owner == "Notification Center" {
                continue
            }

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.width >= 36,
                  rect.height >= 28 else {
                continue
            }

            let title = info[kCGWindowName as String] as? String ?? ""
            entries.append(RawWindowEntry(cgRect: rect, ownerName: owner, title: title))
        }
        return entries
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        guard let num = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(num.uint32Value)
    }
}
