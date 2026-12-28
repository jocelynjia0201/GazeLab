import Foundation
import CoreGraphics
import ImageIO
#if !SELFTEST && !WINDOWTEST
import ScreenCaptureKit
#endif

func gazeRectJSON(_ rect: CGRect) -> [String: CGFloat] {
    ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height]
}

enum GazeCropMath {
    struct Plan {
        let cropRect: CGRect          // Global points, top left origin.
        let cropPixelRect: CGRect     // Display-local pixels.
        let crosshairInCrop: CGPoint  // Pixel index in the PNG, including the last row/column.
    }

    static func plan(point: CGPoint, screenBounds: CGRect, pixelSize: CGSize,
                     widthPt: Int = 440, heightPt: Int = 260) -> Plan? {
        guard !screenBounds.isEmpty, !screenBounds.isInfinite,
              point.x.isFinite, point.y.isFinite,
              pixelSize.width.isFinite, pixelSize.height.isFinite,
              pixelSize.width >= 1, pixelSize.height >= 1 else { return nil }

        func axis(_ point: CGFloat, _ start: CGFloat, _ extent: CGFloat, _ pixels: CGFloat,
                  _ requested: Int) -> (origin: CGFloat, size: CGFloat, pixel: CGFloat, count: CGFloat, hit: CGFloat) {
            let size = min(CGFloat(requested), extent)
            let offset = max(0, min(point - start - size / 2, extent - size))
            let scale = pixels / extent
            let count = min(pixels, max(1, (size * scale).rounded()))
            let pixel = min(pixels - count, floor(offset * scale))
            let hit = min(count - 1, max(0, floor((point - start) * scale) - pixel))
            // Align ScreenCaptureKit’s point rect to the same pixels as CGImage cropping.
            return (start + pixel / scale, count / scale, pixel, count, hit)
        }
        let x = axis(point.x, screenBounds.minX, screenBounds.width, pixelSize.width, min(800, max(160, widthPt)))
        let y = axis(point.y, screenBounds.minY, screenBounds.height, pixelSize.height, min(600, max(120, heightPt)))
        return Plan(cropRect: CGRect(x: x.origin, y: y.origin, width: x.size, height: y.size),
                    cropPixelRect: CGRect(x: x.pixel, y: y.pixel, width: x.count, height: y.count),
                    crosshairInCrop: CGPoint(x: x.hit, y: y.hit))
    }

    static func renderCrop(from fullImage: CGImage, cropPixelRect: CGRect, crosshair: CGPoint?) -> Data? {
        let bounds = CGRect(x: 0, y: 0, width: fullImage.width, height: fullImage.height)
        guard !cropPixelRect.isEmpty, bounds.contains(cropPixelRect),
              var image = fullImage.cropping(to: cropPixelRect) else { return nil }
        if let crosshair {
            let local = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            guard local.contains(crosshair),
                  let context = CGContext(data: nil, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.draw(image, in: local)
            // Quartz draws upwards. Keep the original pixels under the center untouched.
            let x = crosshair.x + 0.5, y = local.height - crosshair.y - 0.5
            let lines = CGMutablePath()
            for sign: CGFloat in [-1, 1] {
                lines.move(to: CGPoint(x: x + sign * 4, y: y))
                lines.addLine(to: CGPoint(x: x + sign * 15, y: y))
                lines.move(to: CGPoint(x: x, y: y + sign * 4))
                lines.addLine(to: CGPoint(x: x, y: y + sign * 15))
            }
            context.setLineCap(.round)
            context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.82)
            context.setLineWidth(3)
            context.addPath(lines)
            context.strokePath()
            context.setStrokeColor(red: 0, green: 0.36, blue: 1, alpha: 0.9)
            context.setLineWidth(1)
            context.addPath(lines)
            context.strokePath()
            guard let marked = context.makeImage() else { return nil }
            image = marked
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
            else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

enum GazeCropFrame {
    case region(CGImage), full(CGImage), permissionRequired, failed
}

#if !SELFTEST && !WINDOWTEST
// Only the serial socket worker waits. A late callback cannot write to a reused socket.
final class GazeScreenCapture: @unchecked Sendable {
    private let ready = DispatchSemaphore(value: 0)
    private var result = GazeCropFrame.failed

    static func capture(_ screen: GazeFocusStore.Screen, _ plan: GazeCropMath.Plan) -> GazeCropFrame {
        guard CGPreflightScreenCaptureAccess() else { return .permissionRequired }
        guard let id = screen.displayID else { return .failed }
        let pending = GazeScreenCapture()
        let task = Task {
            defer { pending.ready.signal() }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard !Task.isCancelled, let display = content.displays.first(where: { $0.displayID == id }),
                      CGDisplayBounds(id) == screen.bounds else { return }
                let excluded = content.applications.filter { $0.processID == getpid() }
                let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
                let config = SCStreamConfiguration()
                config.sourceRect = plan.cropRect.offsetBy(dx: -screen.bounds.minX, dy: -screen.bounds.minY)
                config.width = Int(plan.cropPixelRect.width)
                config.height = Int(plan.cropPixelRect.height)
                config.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                pending.result = .region(image)
            } catch {
                if !CGPreflightScreenCaptureAccess() { pending.result = .permissionRequired }
            }
        }
        guard pending.ready.wait(timeout: .now() + 3) == .success else {
            task.cancel()
            return .failed
        }
        return pending.result
    }
}
#endif

enum GazeElementGuard {
    struct Role {
        let role: String
        let subrole: String?
        var sensitive: Bool {
            role.lowercased().contains("secure") || subrole?.lowercased().contains("secure") == true
        }
    }
    // No field for the editable value. Only these properties can enter the response.
    struct Element {
        let appName, bundleID: String
        let windowTitle: String?
        let target: Role
        let ancestors: [Role]
        let title, description: String?
        let frame: CGRect
    }
    enum Lookup {
        case found(Element), permissionRequired(String), blockedSensitive, noElement
    }

    static func response(_ lookup: Lookup) -> [String: Any] {
        switch lookup {
        case .blockedSensitive:
            return ["ok": true, "state": "blocked_sensitive"]
        case .noElement:
            return ["ok": true, "state": "no_element"]
        case .permissionRequired(let app):
            return ["ok": true, "state": "permission_required", "app_name": String(app.prefix(120)),
                    "reason": "目标应用未授予辅助功能权限，未读取控件。"]
        case .found(let item):
            guard !item.target.sensitive, !item.ancestors.contains(where: { $0.sensitive })
                else { return response(.blockedSensitive) }
            var result: [String: Any] = ["ok": true, "state": "found", "app_name": String(item.appName.prefix(120)),
                                         "bundle_id": item.bundleID, "role": item.target.role,
                                         "frame": gazeRectJSON(item.frame)]
            result["subrole"] = item.target.subrole
            result["window_title"] = item.windowTitle.map { String($0.prefix(120)) }
            result["title"] = item.title.map { String($0.prefix(120)) }
            result["description"] = item.description.map { String($0.prefix(120)) }
            return result
        }
    }
}
