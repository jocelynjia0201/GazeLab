#if SELFTEST
import Foundation
import Darwin
import CoreGraphics
import ImageIO

private func testContext(_ width: Int, _ height: Int) -> CGContext {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

private func buttonFixture(_ role: String = "AXButton", subrole: String? = nil,
                           parents: [GazeElementGuard.Role] = [], label: String = "确认") -> GazeElementGuard.Lookup {
    .found(.init(appName: "示例", bundleID: "local.fixture", windowTitle: label,
                 target: .init(role: role, subrole: subrole), ancestors: parents,
                 title: label, description: label, frame: CGRect(x: 10, y: 20, width: 30, height: 40)))
}

private func exerciseBridgeMedia() {
    let bounds = CGRect(x: -1600, y: 40, width: 1600, height: 1000)
    for scale: CGFloat in [1, 2] {
        let pixels = CGSize(width: 1600 * scale, height: 1000 * scale)
        for (x, left, dx) in [(0, 0, 0), (800, 580, 220), (1600, 1160, 440)] {
            for (y, top, dy) in [(0, 0, 0), (500, 370, 130), (1000, 740, 260)] {
                let plan = GazeCropMath.plan(point: CGPoint(x: x - 1600, y: y + 40),
                                             screenBounds: bounds, pixelSize: pixels)!
                precondition(plan.cropRect == CGRect(x: left - 1600, y: top + 40, width: 440, height: 260))
                precondition(plan.cropPixelRect == CGRect(x: CGFloat(left) * scale, y: CGFloat(top) * scale,
                                                          width: 440 * scale, height: 260 * scale))
                precondition(plan.crosshairInCrop == CGPoint(x: min(CGFloat(dx) * scale, 440 * scale - 1),
                                                              y: min(CGFloat(dy) * scale, 260 * scale - 1)))
            }
        }
    }
    let fractional = GazeCropMath.plan(point: CGPoint(x: -799.7, y: 540.3), screenBounds: bounds,
                                       pixelSize: CGSize(width: 3200, height: 2000))!
    precondition(fractional.crosshairInCrop == CGPoint(x: 440, y: 260))
    let near = GazeCropMath.plan(point: CGPoint(x: -5, y: 49), screenBounds: bounds, pixelSize: bounds.size,
                                 widthPt: Int.max, heightPt: Int.min)!
    precondition(near.cropRect == CGRect(x: -800, y: 40, width: 800, height: 120))
    precondition(near.crosshairInCrop == CGPoint(x: 795, y: 9))
    let limit = GazeCropMath.plan(point: .zero, screenBounds: bounds, pixelSize: bounds.size,
                                  widthPt: 0, heightPt: 10000)!
    precondition(limit.cropRect.size == CGSize(width: 160, height: 600))
    precondition(GazeCropMath.plan(point: .zero, screenBounds: .zero, pixelSize: bounds.size) == nil)
    print("PASS gaze crop: center, all four sides and corners at 1x/2x, offset display and size clamps")

    let canvas = testContext(200, 200)
    canvas.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    canvas.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
    let full = canvas.makeImage()!
    let rect = CGRect(x: 20, y: 15, width: 160, height: 120)
    let plain = GazeCropMath.renderCrop(from: full, cropPixelRect: rect, crosshair: nil)!
    let marked = GazeCropMath.renderCrop(from: full, cropPixelRect: rect, crosshair: CGPoint(x: 8, y: 12))!
    precondition(plain != marked && marked.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
    let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(marked as CFData, nil)!, 0, nil)!
    precondition(image.width == 160 && image.height == 120)
    let check = testContext(160, 120)
    check.draw(image, in: CGRect(x: 0, y: 0, width: 160, height: 120))
    let rgba = check.data!.assumingMemoryBound(to: UInt8.self)
    func blue(_ x: Int, _ y: Int) -> UInt8 { rgba[(y * 160 + x) * 4 + 2] }
    precondition(blue(8, 12) == 0 && blue(16, 12) > 180 && blue(8, 20) > 180 && blue(16, 107) == 0)
    print("PASS gaze crop: in-memory PNG dimensions, top-left orientation, clear center and optional crosshair")

    for lookup in [buttonFixture("AXSecureTextField"), buttonFixture(subrole: "axSECUREtextfield"),
                   buttonFixture(parents: [.init(role: "AXGroup", subrole: nil),
                                           .init(role: "AXTextField", subrole: "Secure")])] {
        let result = GazeElementGuard.response(lookup)
        precondition(result["state"] as? String == "blocked_sensitive" && result.count == 2)
    }
    let safe = GazeElementGuard.response(buttonFixture("AXTextField", label: String(repeating: "名", count: 150)))
    for key in ["title", "description", "window_title"] { precondition((safe[key] as? String)?.count == 120) }
    precondition(Set(safe.keys) == ["ok", "state", "app_name", "bundle_id", "window_title",
                                    "role", "title", "description", "frame"])
    print("PASS gaze element: secure roles and ancestors suppress all text, bounded labels and no input body")
}


func exerciseGazeBridge() {
    let screen = CGRect(x: -1600, y: 40, width: 1600, height: 1000)
    let point = CGPoint(x: 0.25, y: 0.5)
    let store = GazeFocusStore()
    store.update(point, at: 0)
    precondition(store.snapshot(at: 0).state == "unavailable")
    store.configure(trackingActive: true, screenBounds: screen)
    store.update(point, at: 0)
    precondition(store.snapshot(at: 0.159).state == "moving")
    let expired = store.snapshot(at: FollowTracker.lifetime)
    precondition(expired.current == nil && expired.recent == nil && expired.state == "unavailable")
    print("PASS gaze bridge: disabled by default and live point expires at 160 ms")

    for (i, x) in [0.24, 0.25, 0.25, 0.26].enumerated() {
        store.update(CGPoint(x: x, y: 0.5), at: 1 + Double(i) * 0.05, wide: i == 3, approximate: i == 3)
    }
    let settled = store.snapshot(at: 1.16)
    precondition(settled.state == "settled" && settled.current?.approximate == true)
    precondition(settled.recent?.point == point && settled.recent?.screenPoint == CGPoint(x: -1200, y: 540))
    precondition(settled.recent?.ageMs == 10 && settled.recent?.durationMs == 150 && settled.recent?.wide == true)
    store.update(CGPoint(x: 0.8, y: 0.8), at: 1.2)
    let moving = store.snapshot(at: 1.21)
    precondition(moving.state == "moving" && moving.current?.point.x == 0.8 && moving.recent?.point == point)
    print("PASS gaze bridge: median, offset display, wide pose and moving away")

    store.markUnavailable(at: 1.22)
    let lost = store.snapshot(at: 1.23)
    precondition(lost.state == "recent_only" && lost.current == nil && lost.json["current"] is NSNull)
    precondition(store.recentFixation(within: 1, at: 1.23) == nil)
    precondition(store.recentFixation(at: 2.51) == nil)
    precondition(store.recentFixation(within: 2000, at: 3)?.ageMs == 1850)
    precondition(store.recentFixation(within: Int.max, at: 3.01) == nil)
    precondition(store.snapshot(at: 3.3).state == "unavailable")
    print("PASS gaze bridge: loss preserves only bounded recent fixation, never replays live data")

    for i in 0..<4 {
        if i == 2 { store.markUnavailable(at: 4.09) }
        store.update(point, at: 4 + Double(i) * 0.05)
    }
    precondition(store.snapshot(at: 4.16).state == "moving")
    store.clearGaze()
    store.configure(trackingActive: true, screenBounds: screen)
    for i in 0..<4 {
        store.update(CGPoint(x: i % 2 == 0 ? 0.22 : 0.28, y: 0.5), at: 5 + Double(i) * 0.05)
    }
    precondition(store.snapshot(at: 5.16).recent == nil)
    for i in 0..<4 { store.update(point, at: 6 + Double(i) * 0.04) }
    precondition(store.snapshot(at: 6.13).recent == nil)
    print("PASS gaze bridge: no fixation across loss, excessive horizontal spread or short dwell")

    for i in 0...300 { store.update(point, at: 10 + Double(i) * 0.01) }
    let long = store.snapshot(within: 3000, at: 13)
    precondition(long.recent?.durationMs == 2000 && long.state == "settled")
    precondition(store.snapshot(at: 13.17).state == "recent_only")
    store.configure(trackingActive: true, screenBounds: screen.offsetBy(dx: 1, dy: 0))
    precondition(store.snapshot(at: 13.18).state == "unavailable")
    for i in 0..<5 { store.update(point, at: 14 + Double(i) * 0.05) }
    store.clearGaze()
    let cleared = store.snapshot(at: 14.21)
    precondition(!cleared.trackingActive && cleared.current == nil && cleared.recent == nil)
    print("PASS gaze bridge: ring wrap, timeout, screen change and full reset")

    exerciseBridgeMedia()
    let directory = "/private/tmp/GazeLab-test-" + UUID().uuidString
    let path = directory + "/mcp.sock"
    defer { try? FileManager.default.removeItem(atPath: directory) }
    var entry = stat()
    let canvas = testContext(800, 600)
    let bytes = canvas.data!.assumingMemoryBound(to: UInt8.self)
    var seed: UInt32 = 42
    for i in 0..<(800 * 600) {
        seed = seed &* 1664525 &+ 1013904223
        bytes[4 * i] = UInt8(truncatingIfNeeded: seed >> 24)
        bytes[4 * i + 3] = 255
    }
    let synthetic = canvas.makeImage()!
    let bridge = GazeBridge(socketPath: path, cropProvider: { _, plan in
        if plan.cropRect.width == 160 { return .permissionRequired }
        if plan.cropRect.width == 800 { return .region(synthetic) }
        return .full(synthetic)
    }, elementProvider: { point in
        switch point.x {
        case 200: return buttonFixture()
        case 400: return buttonFixture(parents: [.init(role: "AXSecureTextField", subrole: nil)])
        case 600: return .permissionRequired("示例")
        default: return .noElement
        }
    })
    guard bridge.start() else { print("FAIL temporary Unix socket creation"); exit(1) }
    defer { bridge.stop() }
    precondition(lstat(directory, &entry) == 0 && entry.st_mode & 0o777 == 0o700)
    precondition(lstat(path, &entry) == 0 && entry.st_mode & S_IFMT == S_IFSOCK && entry.st_mode & 0o777 == 0o600)
    precondition(!GazeBridge(socketPath: path).start())
    print("PASS gaze bridge: private directory and socket permissions, active listener protected")

    func connectClient() -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        precondition(fd >= 0)
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        precondition(setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0)
        precondition(withGazeSocketAddress(path) { Darwin.connect(fd, $0, $1) } == 0)
        return fd
    }
    func query(_ line: String) -> [String: Any] {
        let fd = connectClient()
        defer { close(fd) }
        let bytes = Array((line + "\n").utf8)
        precondition(bytes.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) } == bytes.count)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)
        while data.last != 10 {
            let n = recv(fd, &buffer, buffer.count, 0)
            precondition(n > 0 && data.count < 12 * 1024 * 1024)
            data.append(contentsOf: buffer.prefix(n))
        }
        return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }
    let status = query(#"{"op":"status"}"#)
    precondition(status["online"] as? Bool == true && status["mcp_enabled"] as? Bool == true)
    precondition(status["tracking_active"] as? Bool == false && status["has_live_gaze"] as? Bool == false)
    bridge.store.configure(trackingActive: true, screenBounds: screen, pixels: CGSize(width: 3200, height: 2000))
    let time = now()
    for i in 0...4 { bridge.store.update(point, at: time - Double(4 - i) * 0.05) }
    let focus = query(#"{"op":"focus","lookback_ms":1500}"#)
    let live = focus["current"] as? [String: Any]
    precondition(focus["state"] as? String == "settled" && live?["screen_x"] as? Int == -1200)
    precondition(live?["pixel_x"] as? Int == 800 && live?["pixel_y"] as? Int == 1000)
    bridge.markUnavailable(at: now())
    precondition(query(#"{"op":"focus"}"#)["state"] as? String == "recent_only")
    bridge.clearGaze()
    precondition(query(#"{"op":"focus"}"#)["state"] as? String == "unavailable")
    print("PASS gaze bridge: real status and focus requests including display pixels")

    for bad in ["{", "[]", #"{"op":"click"}"#, #"{"op":"focus","lookback_ms":false}"#, String(repeating: "x", count: 4097)] {
        precondition(query(bad)["ok"] as? Bool == false)
    }
    precondition(query(#"{"op":"status"}"#)["ok"] as? Bool == true)
    print("PASS gaze bridge: malformed, unknown and oversized requests safely rejected")

    for op in ["crop", "element"] {
        let empty = query(#"{"op":"\#(op)"}"#)
        precondition(empty["state"] as? String == "unavailable" && empty["ok"] as? Bool == true)
    }
    for bad in [#"{"op":"crop","width":159}"#, #"{"op":"crop","width":801}"#,
                #"{"op":"crop","height":119}"#, #"{"op":"crop","height":601}"#,
                #"{"op":"crop","width":null}"#, #"{"op":"element","width":160}"#,
                #"{"op":"crop","crosshair":1}"#, #"{"op":"element","lookback_ms":199}"#] {
        precondition(query(bad)["ok"] as? Bool == false)
    }
    print("PASS gaze media socket: missing gaze, invalid dimensions, crosshair and lookback")

    let display = CGRect(x: 0, y: 0, width: 800, height: 600)
    bridge.store.configure(trackingActive: true, screenBounds: display, pixels: display.size)
    let start = now()
    for i in 0...4 { bridge.store.update(point, at: start - 0.7 + Double(i) * 0.05) }
    bridge.store.update(CGPoint(x: 0.75, y: 0.5), at: now())
    let crop = query(#"{"op":"crop"}"#)
    precondition(crop["source"] as? String == "current" && crop["mime_type"] as? String == "image/png")
    precondition(crop["image_width"] as? Int == 440 && crop["image_height"] as? Int == 260)
    precondition((crop["crosshair_in_crop"] as? [String: Int]) == ["x": 240, "y": 130])
    let png = Data(base64Encoded: crop["image_base64"] as! String)!
    precondition(png.count > 16384 && png.starts(with: [137, 80, 78, 71]))
    bridge.markUnavailable(at: now())
    let recent = query(#"{"op":"crop","crosshair":false}"#)
    precondition(recent["source"] as? String == "recent_fixation" && recent["state"] as? String == "recent_only")
    let expected = GazeCropMath.renderCrop(from: synthetic, cropPixelRect: CGRect(x: 0, y: 170, width: 440, height: 260),
                                            crosshair: nil)!
    precondition(recent["image_base64"] as? String == expected.base64EncodedString())
    precondition(query(#"{"op":"crop","lookback_ms":200}"#)["state"] as? String == "unavailable")
    let denied = query(#"{"op":"crop","width":160}"#)
    precondition(denied["ok"] as? Bool == false && denied["code"] as? String == "screen_permission_required")
    let button = query(#"{"op":"element"}"#)
    precondition(button["role"] as? String == "AXButton" && button["title"] as? String == "确认")
    precondition(button["value"] == nil && button["AXValue"] == nil)
    print("PASS gaze media socket: large PNG, live priority, recent fallback, permission and read-only button")

    for (x, state) in [(0.5, "blocked_sensitive"), (0.75, "permission_required"), (0.0, "no_element")] {
        bridge.store.update(CGPoint(x: x, y: 0.5), at: now())
        let response = query(#"{"op":"element","lookback_ms":1500}"#)
        precondition(response["state"] as? String == state && response["title"] == nil)
        if state == "blocked_sensitive" { precondition(response.count == 2) }
        if state == "permission_required" { precondition(response["app_name"] as? String == "示例") }
    }
    bridge.store.update(point, at: now())
    let region = query(#"{"op":"crop","width":800,"height":600}"#)
    precondition(region["image_width"] as? Int == 800 && region["image_height"] as? Int == 600)
    print("PASS gaze media socket: secure ancestor, denied app, absent control and pre-cropped image")

    let idle = connectClient()
    bridge.stop()
    precondition(lstat(path, &entry) != 0 && errno == ENOENT)
    close(idle)
    precondition(bridge.start())
    precondition(query(#"{"op":"status"}"#)["has_live_gaze"] as? Bool == false)
    bridge.stop()
    precondition(symlink("absent", path) == 0 && !bridge.start())
    precondition(lstat(path, &entry) == 0 && entry.st_mode & S_IFMT == S_IFLNK)
    precondition(unlink(path) == 0)
    precondition(FileManager.default.createFile(atPath: path, contents: nil) && !bridge.start())
    precondition(lstat(path, &entry) == 0 && entry.st_mode & S_IFMT == S_IFREG)
    precondition(unlink(path) == 0)
    print("PASS gaze bridge: immediate stop, restart, symlink and ordinary file protection")

    let stale = socket(AF_UNIX, SOCK_STREAM, 0)
    precondition(stale >= 0 && withGazeSocketAddress(path) { Darwin.bind(stale, $0, $1) } == 0)
    close(stale)
    var temporary: GazeBridge? = GazeBridge(socketPath: path)
    precondition(temporary!.start())
    temporary = nil
    precondition(lstat(path, &entry) != 0 && errno == ENOENT)
    print("PASS gaze bridge: stale socket recovery and deinit cleanup")
}
#endif
