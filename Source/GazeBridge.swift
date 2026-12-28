import Foundation
import Darwin
import CoreGraphics

// Only the passive ring writes here. No frames, audio, application names or disk storage.
final class GazeFocusStore: @unchecked Sendable {
    struct Sample {
        let point: CGPoint
        let time: Double
        let wide, approximate: Bool
        let startsRun: Bool
    }
    struct Fixation {
        let point, screenPoint: CGPoint
        let ageMs, durationMs: Int
        let wide: Bool
        fileprivate let end: Double
    }
    struct Screen: Equatable {
        let bounds: CGRect
        let pixels: CGSize?
        let displayID: CGDirectDisplayID?

        func position(_ p: CGPoint) -> CGPoint {
            CGPoint(x: bounds.minX + p.x * bounds.width, y: bounds.minY + p.y * bounds.height)
        }
        var json: [String: Any] {
            var result: [String: Any] = ["x": bounds.minX, "y": bounds.minY,
                                         "width": bounds.width, "height": bounds.height]
            if let pixels {
                result["pixel_width"] = pixels.width
                result["pixel_height"] = pixels.height
            }
            return result
        }
        func coordinates(_ p: CGPoint) -> [String: Any] {
            let absolute = position(p)
            var result: [String: Any] = ["x": p.x, "y": p.y, "screen_x": absolute.x, "screen_y": absolute.y]
            if let pixels, pixels.width > 0, pixels.height > 0 {
                // Pixel indices are local to the selected display, including the last row/column.
                result["pixel_x"] = max(0, min(pixels.width - 1, floor(p.x * pixels.width)))
                result["pixel_y"] = max(0, min(pixels.height - 1, floor(p.y * pixels.height)))
            }
            return result
        }
    }
    struct Snapshot {
        let trackingActive: Bool
        let screen: Screen
        let current: Sample?
        let recent: Fixation?
        let state: String

        var json: [String: Any] {
            var result: [String: Any] = ["ok": true, "state": state, "tracking_active": trackingActive,
                                         "screen": screen.json, "current": NSNull(), "recent_fixation": NSNull()]
            if let current {
                var live = screen.coordinates(current.point)
                live["wide"] = current.wide
                live["approximate"] = current.approximate
                result["current"] = live
            }
            if let recent {
                var fix = screen.coordinates(recent.point)
                fix["age_ms"] = recent.ageMs
                fix["duration_ms"] = recent.durationMs
                fix["wide"] = recent.wide
                result["recent_fixation"] = fix
            }
            return result
        }
    }

    private let lock = NSLock()
    private var trackingActive = false
    private var screen = Screen(bounds: .zero, pixels: nil, displayID: nil)
    private var current: Sample?
    // More than two seconds at 120 Hz. Evicted slots release their sample immediately.
    private var ring = [Sample?](repeating: nil, count: 256)
    private var first = 0, count = 0

    private func dropFirst() {
        ring[first] = nil
        first = (first + 1) % ring.count
        count -= 1
    }
    private func reset() {
        current = nil
        while count > 0 { dropFirst() }
    }
    func configure(trackingActive active: Bool, screenBounds: CGRect, pixels: CGSize? = nil,
                   displayID: CGDirectDisplayID? = nil) {
        lock.withLock {
            let updated = Screen(bounds: screenBounds, pixels: pixels, displayID: displayID)
            if !active || screen != updated { reset() }
            screen = updated
            trackingActive = active && !screenBounds.isEmpty
        }
    }
    func clearGaze() {
        lock.withLock {
            trackingActive = false
            reset()
        }
    }
    private func prune(_ t: Double) {
        while let oldest = ring[first], oldest.time < t - 2 { dropFirst() }
        if let live = current, t >= live.time + FollowTracker.lifetime { current = nil }
    }
    func markUnavailable(at t: Double) {
        lock.withLock {
            prune(t)
            current = nil
        }
    }
    func update(_ point: CGPoint, at t: Double, wide: Bool = false, approximate: Bool = false) {
        lock.withLock {
            guard trackingActive, t.isFinite else { return }
            prune(t)
            guard (0...1).contains(point.x), (0...1).contains(point.y) else { current = nil; return }
            if count > 0, let last = ring[(first + count - 1) % ring.count], t <= last.time { return }
            let sample = Sample(point: point, time: t, wide: wide, approximate: approximate,
                                startsRun: current == nil)
            if count == ring.count { dropFirst() }
            ring[(first + count) % ring.count] = sample
            count += 1
            current = sample
        }
    }
    func recentFixation(within lookbackMs: Int = 1500, at now: Double) -> Fixation? {
        snapshot(within: lookbackMs, at: now).recent
    }
    func snapshot(within lookbackMs: Int = 1500, at now: Double) -> Snapshot {
        // Copy under the lock, then do all median calculations off the camera/UI path.
        let cutoff = now - Double(min(2000, max(200, lookbackMs))) / 1000
        let (active, display, live, samples) = lock.withLock {
            prune(now)
            let samples = (0..<count).compactMap { ring[(first + $0) % ring.count] }
                .filter { $0.time >= cutoff && $0.time <= now }
            return (trackingActive, screen, current.flatMap { $0.time <= now ? $0 : nil }, samples)
        }
        let fix = Self.latest(samples, on: display, at: now)
        let state: String
        if let live {
            state = fix?.end == live.time ? "settled" : "moving"
        } else {
            state = fix == nil ? "unavailable" : "recent_only"
        }
        return Snapshot(trackingActive: active, screen: display, current: live, recent: fix, state: state)
    }

    private static func latest(_ samples: [Sample], on screen: Screen, at now: Double) -> Fixation? {
        guard samples.count >= 4 else { return nil }
        let aspect = screen.bounds.width / screen.bounds.height
        let radius = 0.045
        func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
            hypot((a.x - b.x) * aspect, a.y - b.y)
        }
        // Prefer the newest end and the longest valid suffix ending there. A blink
        // splits runs even if both landings are at exactly the same coordinates.
        for end in stride(from: samples.count - 1, through: 3, by: -1) {
            let last = samples[end]
            var start = end
            while start > 0, !samples[start].startsRun,
                  distance(samples[start - 1].point, last.point) <= 2 * radius {
                start -= 1
            }
            while end - start >= 3 && last.time + 1e-9 >= samples[start].time + 0.15 {
                let group = samples[start...end]
                let center = CGPoint(x: median(group.map { Double($0.point.x) }),
                                     y: median(group.map { Double($0.point.y) }))
                if group.allSatisfy({ distance($0.point, center) <= radius }) {
                    return Fixation(point: center, screenPoint: screen.position(center),
                                    ageMs: Int(((now - last.time) * 1000).rounded()),
                                    durationMs: Int(((last.time - samples[start].time) * 1000).rounded()),
                                    wide: group.contains(where: { $0.wide }), end: last.time)
                }
                start += 1
            }
        }
        return nil
    }
}

// A pathname must fit sun_path including its trailing NUL. Never silently truncate it.
func withGazeSocketAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
    var address = sockaddr_un()
    let bytes = Array(path.utf8) + [UInt8(0)]
    guard !path.isEmpty, !path.utf8.contains(0), bytes.count <= MemoryLayout.size(ofValue: address.sun_path)
        else { return -1 }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    let length = socklen_t(address.sun_len)
    return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, length) }
    }
}

final class GazeBridge {
    static var defaultPath: String {
        ProcessInfo.processInfo.environment["GAZELAB_MCP_SOCKET"] ??
            NSHomeDirectory() + "/Library/Caches/GazeLab/mcp.sock"
    }
    typealias CropProvider = (GazeFocusStore.Screen, GazeCropMath.Plan) -> GazeCropFrame
    typealias ElementProvider = (CGPoint) -> GazeElementGuard.Lookup
    private struct Providers {
        let crop: CropProvider
        let element: ElementProvider
    }
    private let providers: Providers
    private let socketPath: String
    let store = GazeFocusStore()
    private var listener: Listener?

    init(socketPath: String = GazeBridge.defaultPath,
         cropProvider: @escaping CropProvider = { _, _ in .permissionRequired },
         elementProvider: @escaping ElementProvider = { _ in .noElement }) {
        providers = Providers(crop: cropProvider, element: elementProvider)
        self.socketPath = (socketPath as NSString).expandingTildeInPath
    }
    func clearGaze() { store.clearGaze() }
    func markUnavailable(at t: Double) { store.markUnavailable(at: t) }

    // Lifecycle calls are serialized by DesktopSession. The worker owns only
    // Listener, so releasing GazeBridge always closes the service.
    func start() -> Bool {
        if listener != nil { return true }
        guard let service = Listener.open(path: socketPath, store: store, providers: providers) else { return false }
        listener = service
        DispatchQueue(label: "GazeLab.focus", qos: .utility).async { service.run() }
        return true
    }
    func stop() {
        listener?.stop()
        listener = nil
        clearGaze()
    }
    deinit { stop() }

    private final class Listener: @unchecked Sendable {
        private let providers: Providers
        private let path: String, identity: stat, store: GazeFocusStore
        private let lock = NSLock()
        private var server: Int32, client: Int32 = -1

        private init(_ fd: Int32, path: String, identity: stat, store: GazeFocusStore, providers: Providers) {
            self.providers = providers
            server = fd
            self.path = path
            self.identity = identity
            self.store = store
        }
        private static func ownedSocket(_ file: stat) -> Bool {
            (file.st_mode & S_IFMT) == S_IFSOCK && file.st_uid == getuid()
        }
        private static func removeSocket(_ path: String, matching file: stat) -> Bool {
            var entry = stat()
            guard lstat(path, &entry) == 0, ownedSocket(entry),
                  entry.st_dev == file.st_dev, entry.st_ino == file.st_ino else { return false }
            return unlink(path) == 0
        }
        private static func prepare(_ path: String) -> Bool {
            let parent = (path as NSString).deletingLastPathComponent
            var directory = stat()
            if lstat(parent, &directory) != 0 {
                guard errno == ENOENT else { return false }
                do {
                    try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true,
                                                           attributes: [.posixPermissions: 0o700])
                } catch { return false }
            }
            guard lstat(parent, &directory) == 0, (directory.st_mode & S_IFMT) == S_IFDIR,
                  directory.st_uid == getuid(), directory.st_mode & 0o077 == 0 else { return false }
            var old = stat()
            if lstat(path, &old) != 0 { return errno == ENOENT }
            guard ownedSocket(old) else { return false } // Includes symlinks and regular files.
            // A second instance must not take over a running app's socket.
            let probe = socket(AF_UNIX, SOCK_STREAM, 0)
            guard probe >= 0 else { return false }
            defer { close(probe) }
            guard fcntl(probe, F_SETFL, O_NONBLOCK) == 0 else { return false }
            let result = withGazeSocketAddress(path) { Darwin.connect(probe, $0, $1) }
            return result == -1 && errno == ECONNREFUSED && removeSocket(path, matching: old)
        }
        static func open(path: String, store: GazeFocusStore, providers: Providers) -> Listener? {
            guard prepare(path) else { return nil }
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return nil }
            var file = stat()
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
                  withGazeSocketAddress(path, { Darwin.bind(fd, $0, $1) }) == 0,
                  lstat(path, &file) == 0, ownedSocket(file) else {
                close(fd)
                return nil
            }
            guard chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
                close(fd)
                _ = removeSocket(path, matching: file)
                return nil
            }
            return Listener(fd, path: path, identity: file, store: store, providers: providers)
        }
        func stop() {
            lock.withLock {
                guard server >= 0 else { return }
                if client >= 0 { shutdown(client, SHUT_RDWR) }
                close(server)
                server = -1
                _ = Self.removeSocket(path, matching: identity)
            }
        }
        func run() {
            while true {
                let fd = lock.withLock { server }
                guard fd >= 0 else { return }
                var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&event, 1, 250) > 0 else { continue }
                // Recheck under lock after poll. Never accept on a reused descriptor.
                let connection = lock.withLock { () -> Int32 in
                    guard server == fd else { return -1 }
                    client = accept(fd, nil, nil)
                    return client
                }
                guard connection >= 0 else { continue }
                // Drain temporary images and encoded data after each request, even on disconnect.
                autoreleasepool { serve(connection) }
                lock.withLock {
                    close(connection)
                    client = -1
                }
            }
        }
        private func serve(_ fd: Int32) {
            var uid: uid_t = 0, gid: gid_t = 0
            var timeout = timeval(tv_sec: 0, tv_usec: 500_000)
            var writeTimeout = timeval(tv_sec: 2, tv_usec: 0)
            var one: Int32 = 1
            let size = socklen_t(MemoryLayout<timeval>.size)
            guard getpeereid(fd, &uid, &gid) == 0, uid == getuid(),
                  fcntl(fd, F_SETFL, 0) == 0,
                  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0,
                  setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0,
                  setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &writeTimeout, size) == 0 else { return }
            let response = readRequest(fd)
            guard var data = try? JSONSerialization.data(withJSONObject: response, options: .withoutEscapingSlashes) else { return }
            data.append(10)
            data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let n = send(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset, 0)
                    guard n > 0 else { return }
                    offset += n
                }
            }
        }
        private func readRequest(_ fd: Int32) -> [String: Any] {
            var data = Data()
            var bytes = [UInt8](repeating: 0, count: 4097)
            let deadline = now() + 0.5
            while now() < deadline {
                let n = recv(fd, &bytes, bytes.count, 0)
                guard n > 0 else { break }
                let line = bytes.prefix(n).prefix { $0 != 10 }
                guard data.count + line.count <= 4096 else { return ["ok": false, "error": "请求过长"] }
                data.append(contentsOf: line)
                if line.count < n { return reply(data) }
            }
            return ["ok": false, "error": "请求不完整或超时"]
        }
        private struct Request: Decodable {
            let op: String
            let lookback_ms, width, height: Int?
            let crosshair: Bool?
        }

        private func media(_ request: Request) -> [String: Any] {
            let ms = request.lookback_ms ?? 1500
            let width = request.width ?? 440, height = request.height ?? 260
            guard (200...2000).contains(ms), (160...800).contains(width), (120...600).contains(height) else {
                return ["ok": false, "code": "invalid_params", "error": "回看时长或截图尺寸超出范围。"]
            }
            let time = now()
            let snapshot = store.snapshot(within: ms, at: time)
            let screen = snapshot.screen
            let point: CGPoint, source: String, age: Int
            if let live = snapshot.current {
                point = live.point
                source = "current"
                age = Int(((time - live.time) * 1000).rounded())
            } else if let fix = snapshot.recent {
                point = fix.point
                source = "recent_fixation"
                age = fix.ageMs
            } else {
                return ["ok": true, "state": "unavailable", "reason": "暂无实时注视或回看时段内的稳定停顿。"]
            }
            let position = screen.position(point)
            if request.op == "element" {
                // At 100% the mathematical edge belongs to the next display.
                let pixels = screen.pixels ?? screen.bounds.size
                guard pixels.width > 0, pixels.height > 0 else { return GazeElementGuard.response(.noElement) }
                let hit = CGPoint(x: min(position.x, screen.bounds.maxX - 0.5 * screen.bounds.width / pixels.width),
                                  y: min(position.y, screen.bounds.maxY - 0.5 * screen.bounds.height / pixels.height))
                return GazeElementGuard.response(providers.element(hit))
            }
            let failed: [String: Any] = ["ok": false, "code": "capture_failed", "error": "无法截取当前注视区域，请重试。"]
            guard let plan = GazeCropMath.plan(point: position, screenBounds: screen.bounds,
                                               pixelSize: screen.pixels ?? screen.bounds.size,
                                               widthPt: width, heightPt: height) else { return failed }
            let image: CGImage, rect: CGRect
            switch providers.crop(screen, plan) {
            case .permissionRequired:
                return ["ok": false, "code": "screen_permission_required",
                        "error": "需要系统录屏权限才能截取注视区域，请在「系统设置 → 隐私与安全性 → 录屏与系统录音」允许 GazeLab 后重试。"]
            case .failed: return failed
            case .full(let full):
                image = full
                rect = plan.cropPixelRect
            case .region(let region):
                image = region
                rect = CGRect(x: 0, y: 0, width: region.width, height: region.height)
                guard rect.size == plan.cropPixelRect.size else { return failed }
            }
            let cross = plan.crosshairInCrop
            guard let png = GazeCropMath.renderCrop(from: image, cropPixelRect: rect,
                                                     crosshair: request.crosshair == false ? nil : cross)
                else { return failed }
            return ["ok": true, "state": snapshot.state, "source": source, "age_ms": age,
                    "image_base64": png.base64EncodedString(), "mime_type": "image/png",
                    "image_width": rect.width, "image_height": rect.height,
                    "crop_rect": gazeRectJSON(plan.cropRect), "crosshair_in_crop": ["x": cross.x, "y": cross.y],
                    "gaze": screen.coordinates(point)]
        }
        private func reply(_ data: Data) -> [String: Any] {
            guard let request = try? JSONDecoder().decode(Request.self, from: data) else {
                return ["ok": false, "error": "请求格式错误"]
            }
            switch request.op {
            case "status":
                let snapshot = store.snapshot(at: now())
                return ["ok": true, "online": true, "mcp_enabled": true,
                        "tracking_active": snapshot.trackingActive, "has_live_gaze": snapshot.current != nil,
                        "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0",
                        "screen": snapshot.screen.json]
            case "crop", "element":
                // Explicit nulls or unknown fields must not silently trigger a default capture.
                let allowed = request.op == "crop" ? ["op", "lookback_ms", "width", "height", "crosshair"]
                                                   : ["op", "lookback_ms"]
                guard let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      fields.allSatisfy({ allowed.contains($0.key) && !($0.value is NSNull) }) else {
                    return ["ok": false, "code": "invalid_params", "error": "查询参数无效。"]
                }
                return media(request)
            case "focus":
                return store.snapshot(within: request.lookback_ms ?? 1500, at: now()).json
            default:
                return ["ok": false, "error": "未知查询"]
            }
        }
    }
}
