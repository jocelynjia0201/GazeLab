import Cocoa
import SwiftUI
import Speech
import AVFoundation

private final class CuePanel:NSPanel {
    var collectingKeys = false
    override var canBecomeKey:Bool {collectingKeys}
}

private final class DisplayState:ObservableObject {
    @Published var reference:GazeReference?
    @Published var spokenMark:GazeReference?
    @Published var speechMode = false
    @Published var livePoint:CGPoint?
#if LIQUID_RING || STEADY_RING
    @Published var ringMotion = RingMotion()
#endif
    @Published var approximate = false
    var referenceScreen = CGRect.zero
    @Published var controlBox:CGRect?
    @Published var confirmed = false
    @Published var marker:Aim?
    @Published var holdProgress:Double?
    @Published var cue:CGPoint?
    @Published var aim:Aim?
    @Published var frozen = false
    @Published var message = ""
}

private struct Halo:View {
    @ObservedObject var state:DisplayState
    private var showRing: Bool {
#if STEADY_RING
        state.ringMotion.visible
#else
        state.livePoint != nil
#endif
    }
    var body:some View {
        let shown = state.spokenMark ?? state.reference
        HaloContent(box:state.controlBox,confirmed:state.confirmed,cue:state.cue,progress:state.holdProgress,marker:state.marker,aim:shown == nil ? state.aim:nil,frozen:state.frozen,message:state.message)
            .overlay {
                if showRing {
#if (LIQUID_RING || STEADY_RING) && SOLID_RING
                    LiquidRing(motion:state.ringMotion,approximate:false)
#elseif LIQUID_RING || STEADY_RING
                    LiquidRing(motion:state.ringMotion,approximate:state.approximate)
#else
                    if let point = state.livePoint {FollowRing(point:point,approximate:state.approximate)}
#endif
                }
                else if let shown {
                    ReferenceOutline(reference:shown,screen:state.referenceScreen,
                                     waiting:state.speechMode && state.spokenMark == nil,spoken:state.spokenMark != nil)
                }
            }
    }
}

// Read the published values in the view body and lay out a single snapshot.
private struct HaloContent:View {
    let box:CGRect?
    let confirmed:Bool
    let cue:CGPoint?
    let progress:Double?
    let marker:Aim?
    let aim:Aim?
    let frozen:Bool
    let message:String
    var body:some View {
        GeometryReader { g in
            ZStack {
                Color.clear
                if let cue = cue {
                    Color(red:0.08,green:0.10,blue:0.16)
                    Circle().stroke(.white.opacity(0.48),lineWidth:2).frame(width:56,height:56)
                        .overlay {
                            if let progress {
                                Circle().trim(from:0,to:progress)
                                    .stroke(.cyan,style:StrokeStyle(lineWidth:4,lineCap:.round))
                                    .rotationEffect(.degrees(-90))
                            }
                        }
                        .overlay(Circle().fill(.cyan).frame(width:16,height:16))
                        .position(x:g.size.width*cue.x,y:g.size.height*cue.y)
                } else if let marker = marker {
                    let diameter = max(48,marker.radius*g.size.height*2)
                    PurpleRing().frame(width:diameter,height:diameter)
                        .position(x:g.size.width*marker.point.x,y:g.size.height*marker.point.y)
                } else if let box {
                    let rect = CGRect(x:box.minX*g.size.width,y:box.minY*g.size.height,
                                      width:box.width*g.size.width,height:box.height*g.size.height)
                    RoundedRectangle(cornerRadius:6).strokeBorder(.black.opacity(0.75),lineWidth:5)
                        .overlay(RoundedRectangle(cornerRadius:5).inset(by:1)
                            .stroke(confirmed ? Color.green : Color.cyan,lineWidth:3))
                        .frame(width:rect.width,height:rect.height)
                        .position(x:rect.midX,y:rect.midY)
                } else if let aim = aim {
                    let dia = max(14,aim.radius*g.size.height*2)
                    let tint:Color = frozen ? .orange:Color(red:0,green:0.83,blue:0.94)
                    Circle().fill(tint.opacity(0.08)).frame(width:dia,height:dia)
                        .overlay(Circle().stroke(.black.opacity(0.7),lineWidth:8))
                        .overlay(Circle().stroke(tint,lineWidth:4))
                        .overlay(Circle().fill(tint).frame(width:7,height:7).shadow(radius:1))
                        .position(x:g.size.width*aim.point.x,y:g.size.height*aim.point.y)
                }
                if !message.isEmpty {
                    let atTop = (marker?.point.y ?? box?.midY ?? aim?.point.y ?? 0) > 0.72
                    VStack {
                        if !atTop {Spacer()}
                        Text(message).font(.system(size:15,weight:.semibold))
                            .foregroundStyle(.white).padding(.horizontal,20).padding(.vertical,10)
                            .background(.black.opacity(0.84),in:Capsule())
                        if atTop {Spacer()}
                    }.padding(.top,48).padding(.bottom,(cue?.y ?? 0) > 0.75 ? g.size.height*0.22 : 18)
                }
            }.frame(width:g.size.width,height:g.size.height)
        }
    }
}

@MainActor
final class DesktopSession:NSObject {
#if WINDOWTEST || SELFTEST
    private let bridge = GazeBridge(socketPath: NSTemporaryDirectory() + "GazeLab-" + UUID().uuidString + "/mcp.sock")
#else
    private let bridge = GazeBridge(cropProvider: GazeScreenCapture.capture, elementProvider: MacControl.gazeElement)
#endif
    private(set) var mcpEnabled = false
    var mcpChanged: ((Bool) -> Void)?
    private let mcpItems = NSHashTable<NSMenuItem>.weakObjects()

    @discardableResult
    func setMCPEnabled(_ enabled: Bool) -> Bool {
        if enabled {
            guard bridge.start() else { return false }
        } else {
            bridge.stop()
        }
        mcpEnabled = enabled
        syncBridgeScreen()
        for item in mcpItems.allObjects { item.state = enabled ? .on : .off }
        mcpChanged?(enabled)
        return true
    }

    private func syncBridgeScreen() {
        guard mcpEnabled else { return }
        let id = active ? screenID : CGMainDisplayID()
        let pixels = CGDisplayCopyDisplayMode(id).map { CGSize(width: $0.pixelWidth, height: $0.pixelHeight) }
        bridge.store.configure(trackingActive: trackingReady, screenBounds: CGDisplayBounds(id), pixels: pixels, displayID: id)
    }

    func addMCPItem(to menu: NSMenu) {
        let item = menu.addItem(withTitle:"允许本机 MCP 只读查询",action:#selector(toggleMCP),keyEquivalent:"")
        item.target = self
        item.state = mcpEnabled ? .on : .off
        mcpItems.add(item)
    }

    @objc private func toggleMCP() {
        if !setMCPEnabled(!mcpEnabled) { showMCPError() }
    }
    func showMCPError() {
#if !WINDOWTEST
        let alert = NSAlert()
        alert.messageText = "无法开启本机 MCP"
        alert.informativeText = "请检查是否已有另一份 GazeLab 正在提供查询，或本机连接目录权限不足。"
        alert.runModal()
#endif
    }

    private let display = DisplayState()
    private let shortcuts = MarkerShortcuts()
    private var mode = DesktopMode.standard
    private let camera = Camera(), actions = DesktopActions()
#if WINDOWTEST
    private let mic = WindowTestSpeech()
#else
    private lazy var mic = SpeechInput()
#endif
    private weak var host:NSWindow?
    private var panel:CuePanel?
    enum FollowIntent {case enable, calibrateOnly, recalibrate}
    private var intent:FollowIntent?
    var trackingReady:Bool {following && ready && !fixingSeat}
    private struct DisplayIdentity: Codable, Equatable {
        let vendor, model, serial: UInt32
        let builtin: Bool

        static func current(_ id: CGDirectDisplayID) -> Self {
            Self(vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id),
                 serial: CGDisplaySerialNumber(id), builtin: CGDisplayIsBuiltin(id) != 0)
        }
    }

    private struct Profile: Codable {
        let schemaVersion: Int
        let edgeTracking: Bool
        let display: DisplayIdentity
        let frame, bounds: CGRect
        let plan: TrackingPlan
        let map: ScreenMap, origin: HeadPose, seats: FollowSeats, drift: FollowDrift
        let advisor: PoseAdvisor?, wideOnly: Bool

        var valid: Bool {
            schemaVersion == 1 && edgeTracking == ScreenMap.edgeTracking && origin == drift.origin &&
            [frame, bounds].allSatisfy {
                abs($0.origin.x) <= 1_000_000 && abs($0.origin.y) <= 1_000_000 &&
                (1...65536).contains($0.size.width) && (1...65536).contains($0.size.height)
            }
        }
    }

    private struct CalibrationStore {
        static var defaultPath: String {
#if WINDOWTEST || SELFTEST
            return NSTemporaryDirectory() + "GazeLab-cal-" + UUID().uuidString + "/calibration.json"
#else
            if let path = ProcessInfo.processInfo.environment["GAZELAB_CALIBRATION_PATH"], !path.isEmpty {
                return path
            }
            return NSHomeDirectory() + "/Library/Application Support/GazeLab/calibration.json"
#endif
        }

        let path: String
        private let limit = 262144
        private var name: String { (path as NSString).lastPathComponent }

        // Pin the checked directory for all subsequent operations, including rename.
        private func directory(create: Bool = false) -> Int32? {
            guard !path.utf8.contains(0), !name.isEmpty, name != ".", name != "..", name != "/" else {return nil}
            let parent = (path as NSString).deletingLastPathComponent
            let dir = parent.isEmpty ? "." : parent
            var info = stat()
            if lstat(dir, &info) != 0 {
                guard create, errno == ENOENT else {return nil}
                do {
                    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                           attributes: [.posixPermissions: 0o700])
                } catch {return nil}
                guard lstat(dir, &info) == 0 else {return nil}
            }
            guard info.st_mode & S_IFMT == S_IFDIR else {return nil}
            let fd = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else {return nil}
            var opened = stat()
            guard fstat(fd, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else {
                close(fd)
                return nil
            }
            return fd
        }

        private func regular(_ dir: Int32, allowMissing: Bool) -> Bool {
            var info = stat()
            if lstat(path, &info) != 0 {
                return allowMissing && errno == ENOENT &&
                    fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
            }
            var pinned = stat()
            return info.st_mode & S_IFMT == S_IFREG &&
                (allowMissing || (1...limit).contains(Int(info.st_size))) &&
                fstatat(dir, name, &pinned, AT_SYMLINK_NOFOLLOW) == 0 &&
                pinned.st_dev == info.st_dev && pinned.st_ino == info.st_ino
        }

        func load() -> Profile? {
            guard let dir = directory() else {return nil}
            defer {close(dir)}
            guard regular(dir, allowMissing: false) else {return nil}
            let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else {return nil}
            defer {close(fd)}
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  (1...limit).contains(Int(info.st_size)) else {return nil}
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            guard let data = try? file.read(upToCount: limit + 1), data.count == info.st_size,
                  let result = try? JSONDecoder().decode(Profile.self, from: data), result.valid else {return nil}
            return result
        }

        func save(_ profile: Profile) {
            guard let data = try? JSONEncoder().encode(profile), data.count <= limit,
                  let checked = try? JSONDecoder().decode(Profile.self, from: data), checked.valid,
                  let dir = directory(create: true) else {return}
            defer {close(dir)}
            guard regular(dir, allowMissing: true) else {return}
            let temp = ".calibration-" + UUID().uuidString
            let fd = openat(dir, temp, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else {return}
            defer {close(fd)}
            do {
                try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: data)
                if regular(dir, allowMissing: true), renameat(dir, temp, dir, name) == 0 {return}
            } catch { /* Leave the previous calibration intact. */ }
            unlinkat(dir, temp, 0)
        }

        func clear() {
            guard let dir = directory() else {return}
            defer {close(dir)}
            if regular(dir, allowMissing: true) {unlinkat(dir, name, 0)}
        }
    }

    private let calibrationStore: CalibrationStore
    private var profile: Profile?
    private var displayIdentity: DisplayIdentity?

    init(calibrationPath: String? = nil) {
        calibrationStore = CalibrationStore(path: calibrationPath ?? CalibrationStore.defaultPath)
        profile = calibrationStore.load()
        super.init()
    }

    var hasSavedCalibration: Bool {profile != nil}

    func clearSavedCalibration() {
        profile = nil
        calibrationStore.clear()
    }

    private func restoreCalibration() -> Bool {
        guard following, intent == .enable, let p = profile, p.display == displayIdentity,
              p.frame == screenFrame, p.bounds == screenBounds, p.plan == capturePlan,
              p.edgeTracking == ScreenMap.edgeTracking else {return false}
        map = p.map; referencePose = p.origin; seats = p.seats; drift = p.drift
        poseAdvisor = p.advisor
        wideOnly = p.wideOnly
        qualityItem?.title = "已使用保存的校准"
        releaseCue(reusingProfile:true)
        return true
    }

#if WINDOWTEST
    var testCalibrationPath: String {calibrationStore.path}
    func cleanTestCalibration() {
        clearSavedCalibration()
        let parent = (calibrationStore.path as NSString).deletingLastPathComponent
        rmdir(parent)
    }
#endif

    private var holdTask:Task<Void,Never>?
    private var manual = FollowCalibration()
    private var poseAdvisor:PoseAdvisor?
    private var wideOnly = false
    private var drift:FollowDrift?
    private var seats:FollowSeats?
    private var fixingSeat = false
    private var cueTimeout:DispatchWorkItem?
    private var qualityItem:NSMenuItem?
    private var status:NSStatusItem?
    private var screenID:CGDirectDisplayID = 0
    private var screenFrame = CGRect.zero
    private var screenBounds = CGRect.zero, workArea = CGRect.zero
    private var samples = [[Vec]](), collecting = [Vec]()
    private var map:ScreenMap?
    private var ready = false
    private var trace = ScreenTrace()
    private var control = DesktopControl()
    private var started = 0.0, generation = 0, turn = 0
    private var pending:DispatchWorkItem?
    private var stale:DispatchWorkItem?
    private var markerHidden = false
    private var pinTimer:DispatchWorkItem?
    private var tracker = MarkerTracker()
    private var follow = PassiveRing()
    private var followPose = FollowPoseTracker()
    private var following = false
    private var poses = [HeadPose]()
    private var preparingAudio = false
    private var localLocale:Locale?
    private var localInput:AnyObject?
    private(set) var inputPaused = false
    private var capturePlan = TrackingPlan.recommended
    private var resumeItem:NSMenuItem?
    private var audioTask:Task<Void,Never>?
    private var referencePose:HeadPose?
    private var motion = ReferenceMotion()
    private var calibration = [PoseAdjustment.Sample]()
    private var correction:PoseAdjustment?
    private var sightline = SidebarSightline()
    private var rowFixation = SidebarFixation()
    private var centerOffset = CGPoint.zero
    private var adjustingSince:Double?
    private var adjustPoints = [(CGPoint,HeadPose)]()
    private var selection = ControlSelection()
    private var areaDwell = AreaDwell()
    private var referenceWindow:WindowTarget?
    private var spoken = SpokenReference()
    private var hold:SpokenReference.Hold?
    private var holdCheck:DispatchWorkItem?
    private var holdTicket = 0
    private var probeID = 0,probing = false
    private var lastProbe = -Double.infinity
    private var resultUntil = 0.0
    private var clickTicket = 0
    private var greenSince = Double.infinity
    private var receivedPins = 0
    private var lastPin = ""
    private var pinnedAt = 0.0
    private var markerMenu:NSMenu?
    private var notify:((String)->Void)?
#if SELFTEST
    // Substitute a display and eye samples only. No AppKit windows or device access.
    var active: Bool {host != nil || following}
    var calibrationCue: CGPoint? {display.cue}
    var calibratedPose: HeadPose? {referencePose}
    func startTestTracking(_ request: FollowIntent, frame: CGRect, bounds: CGRect,
                           plan: TrackingPlan = .classic, serial: UInt32 = 3) {
        precondition(!active)
        following = true
        mode = .reference
        intent = request
        screenFrame = frame
        screenBounds = bounds
        capturePlan = plan
        displayIdentity = DisplayIdentity(vendor: 1, model: 2, serial: serial, builtin: true)
        if !restoreCalibration() {nextAnchor()}
    }

    func confirmTestCue(_ sample: EyeSample) {
        precondition(display.cue != nil && manual.beginHold(at: 1))
        for i in 0..<50 {manual.add(sample, at: 1 + Double(i)/25, since: 0)}
        precondition(manual.finishHold(at: 3))
        commitPoint()
    }
#else
    var active:Bool {host != nil}
#endif
#if DEVICECHECK
    // Aggregate diagnostics only. No coordinates, window text or camera data.
    var sidebarCheckState:String {
        guard active,mode == .reference else {return "stopped"}
        guard ready else {return "calibration"}
        if status?.button?.title.contains("头位变化") == true {return "motion"}
        guard let visible = referenceWindow,actions.system.isChatSidebar(visible) else {return "no-window"}
        switch display.reference {
        case .sightline:return "height"
        case .control(let rect):
            guard rect.midX-visible.frame.minX < 230 else {return "other"}
            // Observe only after production selection. Never feed list order back
            // into gaze estimation, scoring or rendering.
            if let hit = selection.target,hit.rect == rect,hit.owner == visible.pid,
               CFGetTypeID(hit.object) == AXUIElementGetTypeID() {
                var node:AXUIElement? = (hit.object as! AXUIElement)
                for _ in 0..<5 {
                    guard let e = node else {break}
                    if MacControl.attribute(e,kAXRoleAttribute) as? String == "AXList",
                       let list = MacControl.frame(e),list.contains(rect),
                       abs(list.height-2*rect.height) < 4 {
                        return rect.midY > list.midY ? "lower-of-two":"upper-of-two"
                    }
                    node = MacControl.element(e,kAXParentAttribute)
                }
            }
            return "left-control"
        case .area:return "area"
        case nil:return tracker.read(at:now()).state.rawValue
        }
    }
#endif

    private func updateWorkArea(_ screen:NSScreen) {
        let visible = screen.visibleFrame
        workArea = CGRect(x:screenBounds.minX+visible.minX-screenFrame.minX,
                          y:screenBounds.minY+screenFrame.maxY-visible.maxY,width:visible.width,height:visible.height)
    }
    func screensChanged(_ screens:[NSScreen]) {
        guard active else {syncBridgeScreen();return}
        // Repeated notifications alone do not invalidate a calibration.
        guard let screen = screens.first(where:{
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == screenID
        }),displayIdentity == .current(screenID),screen.frame == screenFrame,CGDisplayBounds(screenID) == screenBounds else {
            stop("屏幕已切换或尺寸已改变，请重新校准。");return
        }
        updateWorkArea(screen)
        syncBridgeScreen()
    }

    func start(window:NSWindow,plan:TrackingPlan,mode:DesktopMode,intent:FollowIntent? = nil,notify:@escaping (String)->Void) {
        guard !active else {return}
        guard let screen = window.screen ?? NSScreen.main,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            if intent != nil {notify("无法确定当前屏幕，请重试。")}
            return
        }
        self.intent = intent
        display.speechMode = mode == .spokenReference
        following = mode == .followRing
        self.mode = (display.speechMode || following) ? .reference : mode
        host = window
        self.notify = notify
        generation += 1
        let id = generation
        screenID = number.uint32Value
        displayIdentity = .current(screenID)
        screenBounds = CGDisplayBounds(screenID)
        syncBridgeScreen()
        display.referenceScreen = screenBounds
        screenFrame = screen.frame
        let frame = screenFrame
        updateWorkArea(screen)
#if !WINDOWTEST
        if following {
#if TRACKING_ONLY || TRACKING_TEST
            // Only the permission card may prompt, even if access changed since the click.
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                stop("请在使用与权限引导里开启摄像头。"); return
            }
            openPanel(frame, plan: plan, id: id)
#else
            notify("正在核对相机权限。如有系统弹窗，请选择是否允许。")
            CameraStartup.authorizeFollow(isCurrent:{ [weak self] in
                self?.generation == id && self?.active == true
            }) { [weak self] result in
                guard let self else {return}
                switch result {
                case .success:self.openPanel(frame,plan:plan,id:id)
                case .failure(let error):self.stop(error.message)
                }
            }
#endif
            return
        }
        if self.mode == .reference {
            guard AVCaptureDevice.authorizationStatus(for:.video) == .authorized else {
                stop("没有已授权的相机，未启动定位。");return
            }
            if display.speechMode {
                guard #available(macOS 26.0,*),AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else {
                    stop("无法使用已授权的麦克风或本机识别。可用「开始注视光圈」免收音。");return
                }
                audioTask = Task { [weak self] in
                    let locale = await LocalCommandSpeech.installed()
                    guard let self,self.generation == id,!Task.isCancelled else {return}
                    guard let locale else {self.stop("本机未装普通话识别。可用「开始注视光圈」免收音。");return}
                    self.localLocale = locale
                    self.openPanel(frame,plan:plan,id:id)
                }
                return
            }
        }
        if mode == .voiceClick {
            notify("正在核对本机授权与已装普通话识别")
            audioTask = Task { [weak self] in
                var locale:Locale?
                if #available(macOS 26.0,*) {locale = await LocalCommandSpeech.installed()}
                guard let self,self.generation == id,!Task.isCancelled else {return}
                self.localLocale = locale
                if let reason = VoiceAccess.issue(local:locale != nil) {self.stop(reason);return}
                self.openPanel(frame,plan:plan,id:id)
            }
            return
        }
#else
        if mode == .voiceClick && !actions.system.supportsControls {
            stop("缺少辅助功能授权，未启动点选。");return
        }
#endif
        openPanel(frame,plan:plan,id:id)
    }
    private func openPanel(_ frame:CGRect,plan:TrackingPlan,id:Int) {
#if WINDOWTEST
        notify?("后台窗口检查")
        present(frame,plan:plan.livePlan,id:id)
#else
        let mode = self.mode
        let item = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        item.button?.title = "◉ 注视"
        let menu = NSMenu()
        if mode == .voiceClick {
            let resume = menu.addItem(withTitle:"继续语音点选",action:#selector(resumeClick),keyEquivalent:"")
            resume.target = self
            resume.isHidden = true
            resumeItem = resume
        }
        if mode == .reference {
            if following {
                qualityItem = menu.addItem(withTitle:"看稳蓝点，按空格后保持 2 秒",action:nil,keyEquivalent:"")
            }
            let center = menu.addItem(withTitle:"换了坐姿 · 看中心校正",action:#selector(recenter),keyEquivalent:"")
            center.target = self
        }
        addMCPItem(to:menu)
        let stopItem = menu.addItem(withTitle:"结束注视，返回 GazeLab",action:#selector(end),keyEquivalent:"")
        stopItem.target = self
        item.menu = menu
        status = item
        notify?("正在准备桌面注视，可从菜单栏「注视」退出。")
        if mode == .manualMarker {
            present(frame,plan:plan.livePlan,id:id)
            return
        }
        if mode == .voiceClick || mode == .reference {
            present(frame,plan:plan.livePlan,id:id)
            return
        }
        AVCaptureDevice.requestAccess(for:.video) { ok in
            DispatchQueue.main.async { [weak self] in
                guard let self,self.generation == id else {return}
                guard ok else {self.stop("摄像头不可用，仍可使用语音改图。");return}
                if mode == .gazeMarker {self.present(frame,plan:plan.livePlan,id:id)}
                else {self.authorizeSpeech(id,frame:frame,plan:plan.livePlan)}
            }
        }
#endif
    }
#if WINDOWTEST
#if CONTROLTEST
    func injectLocalAudio(_ input:AnyObject) {localInput = input}
#endif
    var hasTestPanel:Bool {panel?.isVisible == true && ready && map != nil}
    var testBox:CGRect? {display.controlBox}
    var testGreen:Bool {display.confirmed}
    var testPose = HeadPose(center:CGPoint(x:640,y:360),span:120,roll:0,yaw:0,pitch:0)
    var testReceivedPins:Int {receivedPins}
    var testMenu:NSMenu? {markerMenu}
    func testConflicts(_ keys:Set<MarkerKey>) {shortcuts.conflicts = keys}
    var testLivePoint:CGPoint? {display.livePoint}
    var testCalibrationStep:((Int,CGPoint)->CGPoint)?
    var testPreview:Aim? {display.aim}
    var testPanel:NSPanel? {panel}
    var testMarker:Aim? {display.marker}
    var testReference:GazeReference? {display.reference}
    var testSpokenMark:GazeReference? {display.spokenMark}
    func testWord(_ time:Double) {heardReference(time)}
    var testBadCalibration = false
    func renderTestOverlay()->CGImage? {
        // Render just our transparent layer into memory. Never capture the screen.
        guard let size = panel?.frame.size else {return nil}
        let renderer = ImageRenderer(content:Halo(state:display).frame(width:size.width,height:size.height))
        let scale = min(1,1000/size.width)
        guard let context = CGContext(data:nil,width:Int(ceil(size.width*scale)),height:Int(ceil(size.height*scale)),
                bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),
                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {return nil}
        context.clear(CGRect(x:0,y:0,width:context.width,height:context.height))
        context.scaleBy(x:scale,y:scale)
        renderer.render { _,draw in draw(context) }
        return context.makeImage()
    }
    func testChart(at point:CGPoint)->Int? {
        guard let frame = panel?.frame,let host else {return nil}
        let screenPoint = NSPoint(x:frame.minX+frame.width*point.x,y:frame.maxY-frame.height*point.y)
        return labels.indices.first { index in
            guard let anchor = host.contentView?.viewWithTag(9000+index) as? ChartAnchor.Anchor else {return false}
            return anchor.bounds.contains(anchor.convert(host.convertPoint(fromScreen:screenPoint),from:nil))
        }
    }
    var testOverlay:Bool {panel?.isVisible == true && panel?.ignoresMouseEvents == true &&
        panel?.styleMask.contains(.nonactivatingPanel) == true && panel?.hidesOnDeactivate == false}
    func testKey(_ key:MarkerKey){shortcuts.simulate(key)}
    var testSystem:TestDesktopSystem {actions.system}
    var testMic:WindowTestSpeech {mic}
    var testAim:Aim? {control.locked}
    var testMessage:String {display.message}
    var testCue:CGPoint? {display.cue}
    var testHolding:Bool {manual.holdStart != nil || display.holdProgress != nil || holdTask != nil}
    func testFinishHold(_ point:CGPoint?) {
        let start = manual.holdStart!
        let end = start + FollowCalibration.holdDuration
        updateHold(at:start+1)
        precondition(display.holdProgress == 0.5 && display.message.contains("1.0 秒"))
        if let point {feed(point,until:end-0.01,frames:57)}
        updateHold(at:end)
        precondition(display.holdProgress == nil)
    }
    var testArea:CGRect {workArea}
    var testBounds:CGRect {screenBounds}
    func feed(_ point:CGPoint,until end:Double,frames:Int = 8) {
        let row = [Double(point.x-0.5)*0.16,Double(point.y-0.5)*0.12]
        let eye = EyeSample(row:row+row+Array(repeating:0,count:80),milliseconds:0,pose:testPose)
        for i in (0..<frames).reversed() {
            accept(CameraFrame(plan:.recommended,time:end-Double(i)*0.035,primary:eye,reference:nil))
        }
    }
#endif
    private func authorizeSpeech(_ id:Int,frame:CGRect,plan:TrackingPlan) {
        SFSpeechRecognizer.requestAuthorization { auth in
            DispatchQueue.main.async { [weak self] in
                guard let self,self.generation == id else {return}
                guard auth == .authorized else {self.stop("本机语音识别不可用");return}
                AVCaptureDevice.requestAccess(for:.audio) { ok in
                    DispatchQueue.main.async { [weak self] in
                        guard let self,self.generation == id else {return}
                        guard ok else {self.stop("麦克风不可用");return}
                        self.present(frame,plan:plan,id:id)
                    }
                }
            }
        }
    }
    private func present(_ frame:CGRect,plan:TrackingPlan,id:Int) {
        capturePlan = plan
        let panel = CuePanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
#if WINDOWTEST
        panel.alphaValue = 0
#endif
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        // Above normal floating palettes, below the menu bar. Only the visual
        // overlay is shared. No screen recording or input monitoring is needed.
        panel.level = mode == .standard ? .floating : NSWindow.Level(rawValue:NSWindow.Level.statusBar.rawValue-1)
        panel.sharingType = .readOnly
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.stationary,.ignoresCycle]
        let overlay = NSHostingView(rootView:Halo(state:display))
        overlay.setAccessibilityHidden(true)
        panel.contentView = overlay
        panel.setFrame(frame,display:true)
        self.panel = panel
        if restoreCalibration() {
            panel.orderFrontRegardless()
            startCamera(id)
            return
        }
        panel.collectingKeys = following
        if mode != .manualMarker {host?.orderOut(nil)}
        panel.orderFrontRegardless()
        if mode == .manualMarker {
            ready = true
            enableMarkers()
            return
        }
        nextAnchor()
        focusCalibration()
#if WINDOWTEST
        if intent != nil {return} // The small-window test supplies its own samples and Space presses.
        for index in (following ? ScreenMap.full : ScreenMap.anchors).indices {
            guard let cue = display.cue else {break}
            let p = testBadCalibration ? ScreenMap.anchors[0] : (testCalibrationStep?(index,cue) ?? cue)
            let row = [Double(p.x-0.5)*0.16,Double(p.y-0.5)*0.12]
            let eye = EyeSample(row:row+row+Array(repeating:0,count:80),milliseconds:0,pose:testPose)
            let base = started
            for i in 0...8 {
                accept(CameraFrame(plan:plan,time:base+0.62+Double(i)*0.10,primary:eye,reference:nil))
            }
            if following {
                precondition(display.cue == cue && manual.index == index)
                func simulatedSpace(_ repeatKey:Bool,_ modifiers:NSEvent.ModifierFlags = [])->Bool {
                    let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:modifiers,
                        timestamp:base+1.44,windowNumber:panel.windowNumber,context:nil,characters:" ",
                        charactersIgnoringModifiers:" ",isARepeat:repeatKey,keyCode:49)!
                    return handleCalibrationKey(event)
                }
                precondition(!simulatedSpace(false,.command))
                precondition(simulatedSpace(true))
                precondition(display.cue == cue && manual.index == index)
                precondition(simulatedSpace(false))
                testFinishHold(p)
            }
        }
#else
        startCamera(id)
        if following {return}
        DispatchQueue.main.asyncAfter(deadline:.now()+32) { [weak self] in
            guard let self,self.generation == id,!self.ready else {return}
            self.stop("没有持续看到双眼，桌面注视已停止。")
        }
#endif
    }
    private func startCamera(_ id:Int) {
#if !WINDOWTEST
        camera.start(capturePlan,passive:following) { [weak self] frame,msg in
            guard let self,self.generation == id,!self.inputPaused else {return}
            guard let frame else {self.stop(msg);return}
            self.accept(frame)
        }
#endif
    }
    // Do not return to the main window or take focus from the editor.
    private func pauseForInput() {
        inputPaused = true
        generation += 1;turn += 1;clickTicket += 1
        stale?.cancel();stale = nil
        pending?.cancel();pending = nil
        stopListening()
        camera.stop()
        tracker = MarkerTracker()
        clearControl()
        display.aim = nil
        resumeItem?.isHidden = false
        markerStatus("点选已暂停","已确认输入光标 · 已暂停收音和点选 · 可让 Skydive 输入")
        let id = generation
        DispatchQueue.main.asyncAfter(deadline:.now()+1.4) { [weak self] in
            guard let self,self.generation == id,self.inputPaused else {return}
            self.panel?.orderOut(nil)
        }
    }
    @objc func resumeClick() {
        guard active,mode == .voiceClick,ready,inputPaused else {return}
        inputPaused = false;generation += 1
        resumeItem?.isHidden = true
        started = now();resultUntil = 0
        markerStatus("点选","请保持校准姿势，重新看向目标")
        panel?.orderFrontRegardless()
        startCamera(generation)
        listen()
    }
    func focusCalibration() {
#if !WINDOWTEST
        if following,let panel,panel.collectingKeys {panel.makeKeyAndOrderFront(nil)}
#endif
    }
    func handleCalibrationKey(_ event:NSEvent)->Bool {
        guard event.keyCode == 49,event.windowNumber == panel?.windowNumber,
              event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty else {return false}
        return handleSpace(repeatKey:event.isARepeat,at:event.timestamp)
    }
    func handleSpace(repeatKey:Bool,at time:Double)->Bool {
        guard following,(!ready || fixingSeat),display.cue != nil,panel?.collectingKeys == true else {return false}
        guard !repeatKey,time >= started,manual.beginHold(at:time) else {return true}
        updateHold(at:time)
#if !WINDOWTEST
        holdTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {try await Task.sleep(for:.milliseconds(40))} catch {return}
                guard let self,self.manual.holdStart == time else {return}
                self.updateHold(at:now())
            }
        }
#endif
        return true
    }
    private func cancelHold() {
        holdTask?.cancel();holdTask = nil
        display.holdProgress = nil
    }
    private func updateHold(at time:Double) {
        guard let start = manual.holdStart,following,display.cue != nil else {return}
        let remaining = start + FollowCalibration.holdDuration - time
        if remaining > 0 {
            display.holdProgress = max(0,1-remaining/FollowCalibration.holdDuration)
            let phase = fixingSeat ? "中心校正" : "校准  \(manual.index+1)/\(ScreenMap.full.count)"
            let seconds = String(format:"%.1f",ceil(remaining*10)/10)
            display.message = "\(phase)    ·    保持注视  \(seconds) 秒    ·    Esc 退出"
            return
        }
        cancelHold()
        guard manual.finishHold(at:time) else {
            display.message = fixingSeat ? "中心未看稳，请按空格重试" : manual.prompt
            return
        }
        commitPoint()
    }
    private func commitPoint() {
        if fixingSeat {
            let segment = manual.groups[0]
            manual = FollowCalibration()
            guard let map,let drift,let pose = HeadPose.baseline(segment.map(\.pose)),
                  let offset = Self.centerCorrection(segment.compactMap { row in
                      map.projected(row.row).map {drift.correct($0,pose:row.pose)}
                  },minimum:6) else {
                display.message = "中心偏差过大或不稳，看稳后再按空格"
                return
            }
            seats?.save(pose,offset:offset)
            wideOnly = true // Never override a personal correction.
            motion = ReferenceMotion()
            releaseCue()
            return
        }
        if manual.index == ScreenMap.anchors.count,manual.coarse == nil {
            stop("初校无法区分不同位置，已关闭相机。");return
        }
        if manual.index < ScreenMap.full.count {nextAnchor();return}
        guard let fit = manual.finish(aspect:screenBounds.width/screenBounds.height) else {
            stop("未得到稳定的校准结果，已关闭相机。");return
        }
        map = fit.map;referencePose = fit.origin;seats = fit.seats
        drift = fit.drift
        poseAdvisor = PoseAdvisor(groups:manual.groups)
        wideOnly = fit.secondSeat
        let error = Int((fit.initialError*screenBounds.height).rounded())
        let choice = fit.secondSeat ? "已适配两种坐姿" : (fit.refined ? "已精调" : "保留初校")
        qualityItem?.title = "初校在 4 个新点平均偏差约 \(error) 点 · \(choice)"
        releaseCue()
    }
    private func releaseCue(reusingProfile:Bool = false) {
        clearFollow()
        followPose.reset()
        manual = FollowCalibration()
        fixingSeat = false
        cueTimeout?.cancel();cueTimeout = nil
        panel?.collectingKeys = false
        if panel?.isKeyWindow == true {panel?.resignKey()}
        ready = true;display.cue = nil;started = now()
        if intent != .calibrateOnly {syncBridgeScreen()}
        markerStatus("注视光圈","")
        guard let intent else {return}
        // Only a completed calibration or seat correction replaces the last good fit.
        if !reusingProfile, let displayIdentity, let map, let referencePose, let seats, let drift {
            let fit = Profile(schemaVersion: 1, edgeTracking: ScreenMap.edgeTracking, display: displayIdentity,
                              frame: screenFrame, bounds: screenBounds, plan: capturePlan,
                              map: map, origin: referencePose, seats: seats, drift: drift,
                              advisor: poseAdvisor, wideOnly: wideOnly)
            profile = fit
            calibrationStore.save(fit)
        }
        if intent == .calibrateOnly {stop("");return}
        if host?.isVisible == false {host?.makeKeyAndOrderFront(nil)}
        notify?("")
    }
    private func scheduleCueTimeout() {
        cueTimeout?.cancel()
        let id = generation,cueStart = started
        let timeout = DispatchWorkItem { [weak self] in
            guard let self,self.generation == id,self.started == cueStart,self.display.cue != nil else {return}
            self.stop("这个点两分钟未确认，已关闭相机。")
        }
        cueTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline:.now()+120,execute:timeout)
    }
    private func nextAnchor() {
        started = now()
        if following {
            display.cue = ScreenMap.full[manual.index]
            display.message = manual.prompt
            scheduleCueTimeout()
            return
        }
        collecting = []
        display.cue = ScreenMap.anchors[samples.count]
        display.message = "跟随蓝点  \(samples.count+1) / 9     ·     菜单栏「注视」可退出"
    }
    @objc func recenter() {
        guard active,mode == .reference,ready,adjustingSince == nil,!fixingSeat else {return}
        bridge.clearGaze()
        if following {
            cancelHold()
            followPose.reset()
            if intent != nil {host?.orderOut(nil)}
            fixingSeat = true;started = now()
            clearFollow();stale?.cancel()
            display.cue = CGPoint(x:0.5,y:0.5)
            markerStatus("校正中","看稳中心，按一次空格后保持注视 2 秒 · Esc 退出")
            panel?.collectingKeys = true
            focusCalibration()
            scheduleCueTimeout()
            return
        }
        adjustingSince = now();adjustPoints.removeAll()
        clearFollow()
        resetSpeechMarks()
        rowFixation = SidebarFixation()
        stale?.cancel();clearControl();tracker = MarkerTracker()
        display.aim = nil;display.cue = CGPoint(x:0.5,y:0.5)
        markerStatus("校正中","用现在的坐姿看中心蓝点，保持两秒")
        let id = generation
        DispatchQueue.main.asyncAfter(deadline:.now()+2.2) { [weak self] in
            guard let self,self.generation == id,self.adjustingSince != nil else {return}
            self.adjustingSince = nil;self.display.cue = nil
            defer {self.adjustPoints.removeAll()}
            guard let origin = HeadPose.baseline(self.adjustPoints.map{$0.1}),
                  let offset = Self.centerCorrection(self.adjustPoints.map{$0.0}) else {
                self.markerStatus("未校正","没有看稳中心，保留原校准");return
            }
            self.referencePose = origin;self.centerOffset = offset;self.motion = ReferenceMotion()
            self.markerStatus("已校正","")
        }
    }
    static func centerCorrection(_ points:[CGPoint],minimum:Int = 8)->CGPoint? {
        guard points.count >= minimum else {return nil}
        let x = median(points.map{Double($0.x)}),y = median(points.map{Double($0.y)})
        guard hypot(x-0.5,y-0.5) <= 0.18,
              points.filter({hypot($0.x-x,$0.y-y)<0.055}).count*5 >= points.count*4 else {return nil}
        return CGPoint(x:0.5-x,y:0.5-y)
    }
    private func accept(_ frame:CameraFrame) {
        let t = frame.time
        guard !inputPaused,t >= started, !ready || map != nil else {return}
        if following && (!ready || fixingSeat) {
            if manual.holdStart != nil {manual.add(frame.primary,at:t,since:started)}
            return
        }
        if let map {
            if following {
                let age = now()-t
                guard let seats,let drift,age >= 0,age < FollowTracker.lifetime else {
                    stale?.cancel()
                    if age >= FollowTracker.lifetime {followPose.timeout()}
                    followPose.reset();clearFollow();return
                }
                let p = followPose.observeEye(frame.primary,map:map,drift:drift,seats:seats,
                                              at:t,aspect:screenBounds.width/screenBounds.height)
                if followPose.changedSeat {
                    bridge.clearGaze()
                    syncBridgeScreen()
                    clearFollow()
                }
                let output = follow.observe(p,tracker:&followPose,eye:frame.primary,
                    votes:poseAdvisor?.predict(frame.primary),seats:seats,
                    correctionOrigin:poseAdvisor == nil ? nil : referencePose,wideOnly:wideOnly,
                    time:t,aspect:screenBounds.width/screenBounds.height)
                updateFollow(output,at:t)
#if !SOLID_RING
                if output.pendingJump {return}
                if frame.primary.row == nil {
                    markerStatus("双眼暂不可见","")
                } else if followPose.paused {
                    markerStatus("头位变化","光圈暂隐 · 坐稳后自动重试，偏移可在「注视」里校正")
                } else {
                    markerStatus("位置超出范围","")
                }
#endif
                return
            }
            var p = frame.primary.row.flatMap(map.point)
            if mode == .reference {
                if let raw = p,let pose = frame.primary.pose {
                    let projected = correction?.correct(raw,pose:pose) ?? raw
                    if let since = adjustingSince,t-since > 0.65 {adjustPoints.append((projected,pose))}
                    let fixed = CGPoint(x:projected.x+centerOffset.x,y:projected.y+centerOffset.y)
                    p = (0...1).contains(fixed.x) && (0...1).contains(fixed.y) ? fixed:nil
                }
                if adjustingSince != nil {return}
            }
            if mode == .gazeMarker || mode == .voiceClick || mode == .reference {
                if frame.primary.row != nil && !poseValid(frame.primary.pose,at:t) {
                    clearFollow()
                    resetSpeechMarks()
                    rowFixation = SidebarFixation()
                    stale?.cancel()
                    tracker = MarkerTracker()
                    clearControl()
                    display.aim = nil
                    if display.marker == nil && !markerHidden {
                        markerStatus("头位变化",mode == .reference ? "光圈暂隐 · 坐稳后自动重试，偏移可在「注视」里校正" : "请回到校准时的位置 · 已暂停选点")
                    }
                    return
                }
                tracker.append(p,at:t,aspect:screenBounds.width/screenBounds.height,eyesVisible:frame.primary.row != nil)
                if mode == .reference {
                    rowFixation.add(p.map {Aim(point:$0,radius:0).position(in:screenBounds)},at:t)
                    updateReference(at:t)
                }
                else if mode == .voiceClick {updateControls(at:t)}
                else {
                    preview()
                    if actions.system.supportsControls {updateControls(at:t)}
                    else if display.controlBox != nil {clearControl()}
                }
                return
            }
            trace.append(p,at:t)
            if mode == .standard && !display.frozen {
                display.aim = trace.aim(at:now(),aspect:screenBounds.width/screenBounds.height)
                stale?.cancel()
                let clear = DispatchWorkItem { [weak self] in
                    if self?.display.frozen == false {self?.display.aim = nil}
                }
                stale = clear
                DispatchQueue.main.asyncAfter(deadline:.now()+0.18,execute:clear)
            }
            return
        }
        if t-started >= 0.54,let row = frame.primary.row {
            collecting.append(row)
            if let pose = frame.primary.pose {
                poses.append(pose)
                if mode == .reference {calibration.append(.init(row:row,pose:pose,anchor:samples.count))}
            }
        }
        guard t-started >= 1.4,collecting.count >= 6 else {return}
        samples.append(collecting)
        if samples.count < ScreenMap.anchors.count {nextAnchor();return}
        referencePose = HeadPose.baseline(poses)
        poses.removeAll()
        map = ScreenMap(samples)
        if mode == .reference,let map,let referencePose {
            correction = PoseAdjustment(calibration,map:map,baseline:referencePose)
        }
        calibration.removeAll()
        ready = true
        if map == nil {camera.stop()}
        samples = []; collecting = []
        display.cue = nil
        if mode == .reference {
            guard map != nil,referencePose != nil else {stop("校准不稳，已关闭相机。");return}
            if display.speechMode {listenForReferences()}
            else {markerStatus("眼动定位","看稳目标，等紫色标记出现后再对 Skydive 说话")}
            return
        }
        if mode == .voiceClick {
            guard map != nil,referencePose != nil else {stop("校准不稳，已停止语音点选。");return}
            mic.hints = ["点这儿","点这里","点击这里","结束注视"]
            markerStatus("点选","等待目标 · 看见绿框再说「点这儿」")
            listen()
            return
        }
        if mode == .gazeMarker {
            guard map != nil else {stop("九点校准不稳，眼动标记未启动，相机已关。可重新校准或用手动标记。");return}
            enableMarkers()
            return
        }
        display.message = map == nil ? "校准不稳，相机已关。可说「锁定鼠标」或「结束注视」。" : "看向目标说「锁定这里」，或说「锁定鼠标」 · 「结束注视」退出"
        mic.hints = ["锁定鼠标","锁定这里","跟随视线","鼠标过来","切换应用","窗口靠左","窗口靠右","铺满窗口","还原窗口","缩小范围","放大范围","结束注视"]
        listen()
    }

    private func clearFollowSignal() {
        if mcpEnabled {bridge.markUnavailable(at:now())}
        follow = PassiveRing()
        if display.livePoint != nil {display.livePoint = nil}
    }

    private func clearFollow() {
        clearFollowSignal()
#if LIQUID_RING || STEADY_RING
        display.ringMotion.reset()
#endif
    }

    // No app lookup, dwell, word detection or pointer interaction. Expire
    // against camera time, including processing delay, even if frames stop.
    private func updateFollow(_ output:PassiveRing.Output,at t:Double) {
        stale?.cancel()
        let age = now()-t
        guard age >= 0,age < FollowTracker.lifetime else {
            if age >= FollowTracker.lifetime {followPose.timeout()}
            clearFollow();return
        }
        let next = output.point,approximate = output.approximate
        if mcpEnabled {
            if trackingReady, let next {
                bridge.store.update(next, at:t, wide:output.wide, approximate:approximate)
            } else {
                bridge.markUnavailable(at:t)
            }
        }
#if STEADY_RING
        // Expire by capture time, but start animating only after inference.
        display.ringMotion.observe(next,pendingJump:output.pendingJump,at:t,displayTime:now(),
                                   aspect:screenBounds.width/screenBounds.height)
#elseif LIQUID_RING
        display.ringMotion.observe(next,pendingJump:output.pendingJump,at:now(),
                                   aspect:screenBounds.width/screenBounds.height)
#endif
        if display.approximate != approximate {display.approximate = approximate}
        if display.livePoint != next {display.livePoint = next}
#if SOLID_RING
        let status = "注视光圈"
#else
        let status = output.wide ? "虚线圈 · 换姿估算" : (approximate ? "虚线圈 · 可能偏移":"注视光圈")
#endif
        markerStatus(next == nil ? "等待视线" : status,"")
        let id = generation
#if STEADY_RING
        guard display.ringMotion.visible else {return}
        let staleGrace = RingMotion.steadyGrace
        let remaining = max(0, staleGrace - (now()-display.ringMotion.lastValid))
        let expire = DispatchWorkItem { [weak self] in
            guard let self,self.generation == id,self.following else {return}
            self.display.ringMotion.reset()
        }
        // The original signal timeout still runs at 160 ms. A new frame or
        // explicit stop cancels both deadlines through the same work item.
        if next != nil {
            DispatchQueue.main.asyncAfter(deadline:.now()+FollowTracker.lifetime-age) { [weak self] in
                guard !expire.isCancelled,let self,self.generation == id,self.following else {return}
                self.followPose.timeout()
                self.clearFollowSignal()
                self.markerStatus("等待视线","")
            }
        }
#else
        guard next != nil else {return}
        let remaining = FollowTracker.lifetime-age
        let expire = DispatchWorkItem { [weak self] in
            guard let self,self.generation == id,self.following else {return}
            self.followPose.timeout()
            self.clearFollow()
            self.markerStatus("等待视线","")
        }
#endif
        stale = expire
        DispatchQueue.main.asyncAfter(deadline:.now()+remaining,execute:expire)
    }

    private var pinHint:String {
        shortcuts.unavailable.contains(.pin) ? "快捷键被占用，用菜单栏「注视」固定" : "⌃⌥G 固定紫圈"
    }
    private func markerStatus(_ title:String,_ message:String) {
        let receipt = lastPin.isEmpty ? "固定键收到 \(receivedPins) 次" : lastPin
        let text = mode == .gazeMarker && !message.isEmpty ? message + "   ·   " + receipt : message
        if display.message != text {display.message = text}
#if SOLID_RING
        let label = title
#else
        let label = display.speechMode ? "◉ 注视 · " + (display.spokenMark == nil ? "看着说" : "已标出") : "◉ 注视 · " + title
#endif
        if status?.button?.title != label {status?.button?.title = label}
    }
    private func enableMarkers() {
        let id = generation
        shortcuts.start(manual:mode == .manualMarker,action:{ [weak self] key in
            guard let self,self.generation == id else {return}
            self.mark(key)
        })
        let menu = NSMenu()
        menu.addItem(withTitle:mode == .gazeMarker ? "2 秒后固定视线" : "2 秒后标记鼠标",
                     action:#selector(schedulePin),keyEquivalent:"").target = self
        menu.addItem(withTitle:"清除并隐藏",action:#selector(hideMarker),keyEquivalent:"").target = self
        if mode == .gazeMarker {
            menu.addItem(withTitle:"恢复青圈跟随",action:#selector(resumePreview),keyEquivalent:"").target = self
        }
        addMCPItem(to:menu)
        menu.addItem(withTitle:"结束注视，返回 GazeLab",action:#selector(end),keyEquivalent:"").target = self
        if mode == .gazeMarker {
            menu.insertItem(withTitle:"只移鼠标到紫圈，不点击",action:#selector(moveToPin),keyEquivalent:"",at:1).target = self
        }
        markerMenu = menu
        status?.menu = menu
        if mode == .gazeMarker {
            markerStatus("等待视线","校准完成 · 等待稳定视线   " + pinHint)
        } else {
            let hint = shortcuts.unavailable.isEmpty ? "⌃⌥1–4 标记图表 · ⌃⌥G 标记鼠标 · ⌃⌥H 清除 · ⌃⌥Q 退出"
                : "部分快捷键被占用，可用菜单栏「注视」标记鼠标或退出"
            markerStatus("手动",hint)
        }
        notify?(display.message)
    }

    private func preview() {
        guard !markerHidden,display.marker == nil else {return}
        let reading = tracker.read(at:now())
        display.aim = reading.preview
        if pinTimer == nil {
            if reading.pin != nil {markerStatus("跟随","青圈跟随 · 未固定   " + pinHint)}
            else {markerStatus("未固定",reading.state.rawValue + " · 未固定   " + pinHint)}
        }
        stale?.cancel()
        let id = generation
        let clear = DispatchWorkItem { [weak self] in
            guard let self,self.generation == id,!self.markerHidden,self.display.marker == nil else {return}
            self.display.aim = nil
            self.clearControl()
            if self.pinTimer == nil {self.markerStatus("未固定","视线信号中断 · 未固定")}
        }
        stale = clear
        DispatchQueue.main.asyncAfter(deadline:.now()+0.16,execute:clear)
    }

    // Explicit, separate command. Never click, activate a window or type.
    @objc private func moveToPin() {
        guard active,mode == .gazeMarker,ready,!markerHidden,pinTimer == nil else {return}
        guard let marker = display.marker else {
            markerStatus("未固定","请先固定紫圈，鼠标未移动")
            return
        }
        guard now()-pinnedAt <= 15,actions.target != nil else {
            markerStatus("已固定","位置过期或找不到窗口，请重新固定。鼠标未移动")
            return
        }
        actions.perform(.pointer,at:marker.position(in:screenBounds),inside:workArea) { [weak self] message in
            self?.markerStatus("已固定",message)
        }
    }

    @objc private func schedulePin() {
        guard active,ready,mode == .manualMarker || mode == .gazeMarker else {return}
        pinTimer?.cancel()
        markerHidden = false
        clearControl()
        display.marker = nil
        markerStatus("准备固定",mode == .gazeMarker ? "请看向目标，2 秒后固定" : "请指向目标，2 秒后固定")
        panel?.orderFrontRegardless()
        let id = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self,self.generation == id else {return}
            self.mark(.pin,fromMenu:true)
        }
        pinTimer = work
        DispatchQueue.main.asyncAfter(deadline:.now()+2,execute:work)
    }
    @objc private func hideMarker() {mark(.hide)}
    @objc private func resumePreview() {
        guard active,ready,mode == .gazeMarker else {return}
        pinTimer?.cancel();pinTimer = nil
        markerHidden = false;display.marker = nil;actions.target = nil;lastPin = ""
        preview()
        panel?.orderFrontRegardless()
    }

    private var chartWindowInFront:Bool {
#if WINDOWTEST
        return true // The hidden test window must never become key.
#else
        return host?.isKeyWindow == true
#endif
    }
    private func mark(_ key:MarkerKey,fromMenu:Bool = false) {
        guard active,ready,mode == .manualMarker || mode == .gazeMarker else {return}
        if key == .move {moveToPin();return}
        clearControl()
        pinTimer?.cancel();pinTimer = nil
        stale?.cancel();stale = nil
        display.marker = nil;display.aim = nil;actions.target = nil
        markerHidden = key == .hide
        defer {
            if display.marker != nil {
                let hint = shortcuts.unavailable.contains(.hide) ? "菜单栏「注视」可清除" : "⌃⌥H 清除"
                let move = shortcuts.unavailable.contains(.move) ? "菜单栏可移鼠标" : "⌃⌥M 只移鼠标"
                markerStatus("已固定","紫圈已固定 · " + (mode == .gazeMarker ? move + " · " : "") + hint)
            }
            if markerHidden {panel?.orderOut(nil)}
            else if active {panel?.orderFrontRegardless()}
        }
        switch key {
        case .move:return
        case .quit:end();return
        case .hide:markerStatus("已隐藏","");return
        case .pin:
            if mode == .gazeMarker {
                if !fromMenu {receivedPins += 1}
                let source = fromMenu ? "菜单定时" : "收到 G 键第 \(receivedPins) 次"
                let reading = tracker.read(at:now())
                if let look = reading.pin {
                    lastPin = source
                    display.marker = look
                    pinnedAt = now()
                    actions.target = actions.system.target(at:look.position(in:screenBounds))
                } else {
                    lastPin = source + "，未固定（" + reading.state.rawValue + "）"
                    markerStatus("未固定","未固定 · 请看稳再试")
                }
                return
            }
            guard let p = actions.system.pointer,screenBounds.contains(p) else {
                markerStatus("未固定","请把鼠标移到当前屏幕");return
            }
            display.marker = Aim(point:CGPoint(x:(p.x-screenBounds.minX)/screenBounds.width,
                                                y:(p.y-screenBounds.minY)/screenBounds.height),radius:0.04)
        case .a,.b,.c,.d:
            guard mode == .manualMarker,let host,let panel else {return}
            let i = Int(key.rawValue-MarkerKey.a.rawValue)
            let frame = panel.frame
            if chartWindowInFront {
                guard let center = ChartAnchor.point(i,in:host),frame.contains(center) else {
                    markerStatus("未固定","图表不在当前屏幕，已清除标记");return
                }
                display.marker = Aim(point:CGPoint(x:(center.x-frame.minX)/frame.width,
                                                    y:(frame.maxY-center.y)/frame.height),radius:0.04)
            } else {
                display.marker = Aim(point:CGPoint(x:i%2 == 0 ? 0.25:0.75,y:i < 2 ? 0.25:0.75),radius:0.04)
            }
        }
    }

    private func listen() {
        guard (mode == .standard || mode == .voiceClick),active,ready,!inputPaused else {return}
        turn += 1
        let id = turn
        var firstReceipt:Double?
        var anchor:Double?
        var saved:Aim?
        var lastText = ""
        var finishing = false
        mic.end = { [weak self] text in
            guard let self,self.turn == id else {return}
            self.stop(text)
        }
        mic.transcript = { [weak self] text,onset,final in
            guard let self,self.turn == id,!text.isEmpty || final else {return}
            let received = now()
            let first = firstReceipt ?? received
            firstReceipt = first
            if anchor == nil || final {
                let corrected = onset.flatMap { $0.isFinite && $0 > 0 && $0 <= first ? $0:nil }
                if self.mode == .voiceClick {
                    if let corrected {anchor = min(anchor ?? corrected,corrected)}
                } else {
                    let time = corrected ?? anchor ?? first
                    if time != anchor || saved == nil {
                        saved = self.trace.aim(at:time,aspect:self.screenBounds.width/self.screenBounds.height)
                    }
                    anchor = time
                }
            }
            if final {
                self.pending?.cancel()
                self.turn += 1
                self.stopListening()
                if self.mode == .voiceClick {
                    if DesktopCommand.read(text) == .stop {self.end();return}
                    self.handleClick(text,onset:anchor)
                } else if let action = DesktopCommand.read(text) {
                    self.execute(action,look:saved)
                } else {self.display.message = "未执行  ·  说「锁定这里」「跟随视线」或「结束注视」"}
                let session = self.generation
                DispatchQueue.main.asyncAfter(deadline:.now()+0.25) { [weak self] in
                    if self?.generation == session {self?.listen()}
                }
                return
            }
            guard lastText != text,!finishing else {return}
            lastText = text
            self.pending?.cancel()
            let finish = DispatchWorkItem { [weak self] in
                guard let self,self.turn == id else {return}
                finishing = true
                self.finishListening()
                DispatchQueue.main.asyncAfter(deadline:.now()+3) { [weak self] in
                    guard let self,self.turn == id else {return}
                    self.stop("语音未能确认，桌面操作已停止。")
                }
            }
            self.pending = finish
            let complete = self.mode == .voiceClick ? ControlSelection.isClick(text) : DesktopCommand.read(text) != nil
            DispatchQueue.main.asyncAfter(deadline:.now()+(complete ? 0.48:1.1),execute:finish)
        }
#if !WINDOWTEST
        if #available(macOS 26.0,*),let localLocale,mode == .voiceClick {
            let stream = LocalCommandSpeech(localLocale)
            localInput = stream
            let result = mic.transcript,end = mic.end
            preparingAudio = true
            audioTask = Task { [weak self] in
                do {
                    try await stream.startMicrophone(output:{result?($0,$1,$2)},failed:{end?("本机语音中断，未点击")})
                    guard let self,self.turn == id,!Task.isCancelled else {return}
                    self.preparingAudio = false
                } catch {if !Task.isCancelled {end?("本机语音无法启动，未点击")}}
            }
            return
        }
#endif
        mic.begin()
    }
    private func finishListening() {
        if #available(macOS 26.0,*),let input = localInput as? LocalCommandSpeech {
            let end = mic.end
            audioTask = Task {
                do {try await input.finish()} catch {if !Task.isCancelled {end?("本机语音未确认，未点击")}}
            }
        } else {mic.finishAudio()}
    }
    private func stopListening() {
        preparingAudio = false
        audioTask?.cancel();audioTask = nil
        if #available(macOS 26.0,*),let input = localInput as? LocalCommandSpeech {input.cancel()}
        localInput = nil
        mic.stop()
    }

    private func execute(_ action:DesktopCommand,look saved:Aim?) {
        let aspect = screenBounds.width/screenBounds.height
        var look = saved
        if action == .mouseLock {
            look = nil
            if let p = actions.system.pointer,screenBounds.contains(p) {
                let center = CGPoint(x:(p.x-screenBounds.minX)/screenBounds.width,
                                     y:(p.y-screenBounds.minY)/screenBounds.height)
                look = Aim(point:center,radius:0.045)
            }
        }
        let decision = control.apply(action,look:look,aspect:aspect)
        switch decision {
        case .stop:end();return
        case .follow,.missed:
            display.frozen = false; display.aim = nil; actions.target = nil
            if map == nil || action == .mouseLock {display.message = "未锁定，把鼠标移到本屏后说「锁定鼠标」"}
            else {display.message = action == .follow ? "跟随中  ·  说「锁定这里」":"视线未稳定，未锁定"}
            return
        case .needsLock:display.message = map == nil ? "请先说「锁定鼠标」":"请先看着目标说「锁定这里」";return
        case .perform(let command):
            let point = control.locked?.position(in:screenBounds) ?? .zero
            let session = generation, commandTurn = turn
            actions.perform(command,at:point,inside:workArea) { [weak self] message in
                guard let self,self.generation == session,self.turn == commandTurn else {return}
                self.display.message = message
            }
            return
        case .locked:break
        }
        guard let aim = control.locked else {return}
        display.frozen = true
        display.aim = aim
        actions.target = actions.system.target(at:aim.position(in:screenBounds))
        let name = actions.target.flatMap { actions.system.name($0.pid) } ?? "桌面"
        display.message = "已锁定 · \(name)   「向左」「缩小范围」「鼠标过来」「切换应用」「跟随视线」" + (actions.canResize ? "「窗口靠左」":"")
    }
    @objc func end() {stop("桌面注视已结束")}
    func stop(_ message:String,show:Bool = true) {
        bridge.clearGaze()
        guard active else {return}
#if WINDOWTEST
        print("TEST session end",message)
#endif
        generation += 1;turn += 1
        pending?.cancel();pending = nil;stale?.cancel();stale = nil
        pinTimer?.cancel();pinTimer = nil
        markerMenu = nil;markerHidden = false
        inputPaused = false;resumeItem = nil
        tracker = MarkerTracker();receivedPins = 0;lastPin = "";pinnedAt = 0
        shortcuts.stop()
        clearControl();selection = ControlSelection();referenceWindow = nil
        rowFixation = SidebarFixation()
        poses.removeAll();referencePose = nil;resultUntil = 0
        calibration.removeAll();correction = nil;motion = ReferenceMotion()
        adjustPoints.removeAll();adjustingSince = nil;centerOffset = .zero;lastProbe = -.infinity
        if mode == .standard || mode == .voiceClick || display.speechMode {stopListening()}
        cueTimeout?.cancel();cueTimeout = nil
        cancelHold()
        manual = FollowCalibration();poseAdvisor=nil;drift = nil;seats = nil;fixingSeat = false;qualityItem = nil
        intent = nil;wideOnly = false
        followPose.reset()
        clearFollow();following = false;display.approximate = false
        resetSpeechMarks();display.speechMode = false
        localLocale = nil
        if mode != .manualMarker {camera.stop()}
        actions.clear()
        display.marker = nil;display.message = ""
        if let status {NSStatusBar.system.removeStatusItem(status)}
        status = nil
        panel?.orderOut(nil);panel = nil
        trace = ScreenTrace();control = DesktopControl();ready = false;map = nil;samples = [];collecting = []
        display.frozen = false;display.aim = nil;display.cue = nil
#if WINDOWTEST
        if show {host?.orderFrontRegardless()}
#else
        if show, let host {host.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)}
#endif
        host = nil;syncBridgeScreen();notify?(message);notify = nil
    }
}

@MainActor
private extension DesktopSession {
    func poseValid(_ pose:HeadPose?,at t:Double)->Bool {
        guard let baseline = referencePose,let pose else {return false}
        if mode == .reference {return motion.accepts(pose,relativeTo:baseline,at:t)}
        return baseline.accepts(pose)
    }
    func clearControl() {
        probeID += 1;probing = false
        selection.clear()
        areaDwell = AreaDwell();sightline = SidebarSightline()
        if display.reference != nil {
            display.reference = nil
            if display.speechMode {spoken.record(nil,at:now())}
        }
        if display.controlBox != nil {display.controlBox = nil}
        greenSince = .infinity
        if display.confirmed {display.confirmed = false}
    }
    func rowEstimate(at time:Double)->(point:CGPoint,blocks:[CGPoint],window:WindowTarget)? {
        guard let blocks = rowFixation.estimate(at:time) else {return nil}
        let center = CGPoint(x:median(blocks.map{Double($0.x)}),y:median(blocks.map{Double($0.y)}))
        guard let window = actions.system.referenceWindow(at:center),actions.system.isChatSidebar(window),
              center.x-window.frame.minX < min(230,window.frame.width*0.42),
              rowFixation.inside(window.frame) else {return nil}
        return (center,blocks,window)
    }
    // Both reference modes remain visual only. Skydive owns actions.
    func updateReference(at t:Double) {
        let time = now(),id = generation
        stale?.cancel()
        let expire = DispatchWorkItem { [weak self] in
            guard let self,self.generation == id else {return}
            self.resetSpeechMarks();self.clearControl();self.display.aim = nil
            self.markerStatus("等待视线","信号中断，已清除标记")
        }
        stale = expire
        DispatchQueue.main.asyncAfter(deadline:.now()+0.16,execute:expire)
        let reading = tracker.read(at:time)
        if reading.state == .lost || reading.state == .outside || reading.state == .stale {
            resetSpeechMarks()
        }
        display.aim = reading.preview
        let estimate = rowEstimate(at:time)
        guard let point = estimate?.point ?? reading.pin?.position(in:screenBounds) else {
            clearControl()
            markerStatus("等待视线",reading.state.rawValue)
            return
        }
        guard let visible = estimate?.window ?? actions.system.referenceWindow(at:point) else {
            resetSpeechMarks()
            rowFixation = SidebarFixation()
            clearControl();referenceWindow = nil
            markerStatus("等待目标","")
            return
        }
        if referenceWindow != visible {
            if referenceWindow != nil {rowFixation = SidebarFixation();resetSpeechMarks()}
            clearControl()
            referenceWindow = visible
        }
        let cloud = estimate?.blocks ?? tracker.referenceFootprint(at:time,in:screenBounds)
        guard cloud.count >= 3 else {clearControl();return}
        if let previous = selection.target,!ControlSelection.supportsMark(previous,point:point,samples:cloud) {
            clearControl()
        }
        if case .sightline(let rect) = display.reference,
           !rect.insetBy(dx:-15,dy:-6).contains(point) {clearControl()}
        if case .area(let center,let radius) = display.reference,
           !AreaDwell.supports(center,radius:radius,samples:cloud) {clearControl()}
        // A pending lookup has a real-time deadline. For completed lookups
        // compare consecutive frame timestamps, excluding processing delay.
        if (probing ? time : t)-lastProbe >= 0.15 {clearControl()}
        guard !probing,t-lastProbe >= 0.055 else {return}
        probing = true;lastProbe = t
        let ticket = probeID
        let receive:(ControlTarget?)->Void = { [weak self] hit in
            guard let self,self.generation == id,self.probeID == ticket else {return}
            self.probing = false
            let when = now()
            guard when-t < 0.15,self.actions.system.referenceWindow(at:point) == visible else {
                self.clearControl();return
            }
            let fresh = estimate == nil ? nil : self.rowEstimate(at:when)
            if estimate != nil {
                guard fresh?.window == visible else {self.clearControl();return}
                if let hit,!self.rowFixation.supports(hit.rect) {self.clearControl();return}
            }
            guard let current = fresh?.point ?? self.tracker.read(at:when).pin?.position(in:self.screenBounds)
                else {self.clearControl();return}
            let samples = fresh?.blocks ?? self.tracker.referenceFootprint(at:when,in:self.screenBounds)
            let mark:GazeReference?
            if let hit {
                self.areaDwell = AreaDwell();self.sightline = SidebarSightline()
                guard hit.owner == visible.pid,self.screenBounds.contains(hit.rect),
                      ControlSelection.supportsMark(hit,point:point,samples:cloud) else {
                    self.clearControl();self.markerStatus("等待视线","目标边界不明确");return
                }
                self.selection.observe(hit,point:current,samples:samples,at:when,passive:true)
                mark = self.selection.confirmed(at:when).map { .control($0.rect) }
            } else if self.actions.system.isChatSidebar(visible),
                      current.x-visible.frame.minX < min(230,visible.frame.width*0.42) {
                self.selection.clear();self.areaDwell = AreaDwell()
                mark = self.sightline.observe(self.tracker.sidebarSamples(at:when,in:self.screenBounds),in:visible.frame,at:when)
            } else {
                self.sightline = SidebarSightline()
                self.selection.clear()
                mark = self.areaDwell.observe(current,samples:samples,height:self.screenBounds.height,at:when)
            }
            if self.display.reference != mark {self.display.reference = mark}
            if self.display.speechMode {
                self.spoken.record(mark.map { .init(mark:$0,window:visible,point:current,control:hit) },at:when)
            }
            switch mark {
            case .control:self.markerStatus("已框选","")
            case .sightline:self.markerStatus("指向 · 请核对行","")
            case .area:self.markerStatus("大致区域","")
            case nil:self.markerStatus("定位中","")
            }
        }
        if actions.system.supportsControls {actions.system.referenceProbe(point,in:visible,reply:receive)}
        else {receive(nil)}
    }
    func drawControl(_ item:ControlTarget?,at time:Double) {
        let ready = mode == .voiceClick && selection.confirmed(at:time) != nil
        let box = item.map {target in
            let r = target.rect
            return CGRect(x:(r.minX-screenBounds.minX)/screenBounds.width,
                          y:(r.minY-screenBounds.minY)/screenBounds.height,
                          width:r.width/screenBounds.width,height:r.height/screenBounds.height)
        }
        if display.controlBox != box {display.controlBox = box}
        if display.confirmed != ready {
            greenSince = ready ? time : .infinity
            display.confirmed = ready
        }
        guard mode == .voiceClick,time >= resultUntil else {return}
        if let item {
            markerStatus(ready ? "可点选":"核对中",item.kind.rawValue + (ready ? " · 绿框确认后说「点这儿」":" · 正在核对位置"))
        } else {
#if !WINDOWTEST
            if actions.system.blockedControlApp {
                markerStatus("未授权",VoiceAccess.scoped ? "当前 App 未获确认 · 请选择已授权的应用" : "辅助功能不可用 · 未点击")
                return
            }
#endif
            markerStatus("点选",NSApp.isActive ? "请先切到要操作的应用 · 未点击" : "没有明确目标 · 不会点击")
        }
    }
    func updateControls(at t:Double) {
        guard !markerHidden,display.marker == nil,pinTimer == nil else {return}
        let time = now()
        let reading = tracker.read(at:time)
        if mode == .voiceClick {
            display.aim = reading.preview
            stale?.cancel()
            let id = generation
            let clear = DispatchWorkItem { [weak self] in
                guard let self,self.generation == id else {return}
                self.clearControl();self.display.aim = nil
                if now() >= self.resultUntil {self.markerStatus("暂停","没有新视线 · 不会点击")}
            }
            stale = clear
            DispatchQueue.main.asyncAfter(deadline:.now()+0.16,execute:clear)
        }
        if preparingAudio {
            clearControl()
            if time >= resultUntil {markerStatus("准备中","正在启动本机语音 · 请等绿框")}
            return
        }
        guard let aim = reading.pin,time >= resultUntil else {
            clearControl()
            if mode == .voiceClick && time >= resultUntil {markerStatus("点选",reading.state.rawValue + " · 不会点击")}
            return
        }
        let point = aim.position(in:screenBounds)
        let cloud = tracker.footprint(at:time,in:screenBounds)
        if let current = selection.target,!ControlSelection.supports(current.rect,point:point,samples:cloud) {
            clearControl()
            drawControl(nil,at:time)
        }
        guard !probing,t-lastProbe >= 0.055 else {return}
        probing = true;lastProbe = t
        let id = probeID
        actions.system.probe(point) { [weak self] hit in
            guard let self,self.probeID == id else {return}
            self.probing = false
            let received = now()
            guard received-t < 0.15,let latest = self.tracker.read(at:received).pin,
                  let hit,self.screenBounds.contains(hit.rect),
                  ControlSelection.supports(hit.rect,point:point,samples:cloud)
            else {self.clearControl();self.drawControl(nil,at:received);return}
            self.selection.observe(hit,point:latest.position(in:self.screenBounds),
                                   samples:self.tracker.footprint(at:received,in:self.screenBounds),at:received)
            self.drawControl(self.selection.target,at:received)
        }
    }
    func finishClick(_ message:String) {
        clickTicket += 1
        clearControl()
        resultUntil = now()+1.1
        markerStatus("点选",message)
    }
    func handleClick(_ phrase:String,onset:Double?) {
        guard mode == .voiceClick,!inputPaused,ControlSelection.isClick(phrase) else {return}
        let time = now(),id = generation,commandTurn = turn
        let refused = "开口前后没有锁定同一目标，未点击"
        guard let onset,onset >= greenSince,display.confirmed,time >= resultUntil,
              let aim = tracker.read(at:time).pin,let shown = selection.confirmed(at:time) else {
            finishClick(refused);return
        }
        let point = aim.position(in:screenBounds)
        guard ControlSelection.supports(shown.rect,point:point,samples:tracker.footprint(at:time,in:screenBounds))
            else {finishClick(refused);return}
        clickTicket += 1
        let ticket = clickTicket
        DispatchQueue.main.asyncAfter(deadline:.now()+0.15) { [weak self] in
            guard let self,self.generation == id,self.clickTicket == ticket else {return}
            self.finishClick("目标响应超时，未点击")
        }
        actions.system.recheck(point) { [weak self] current in
            guard let self,self.generation == id,self.clickTicket == ticket else {return}
            let t = now()
            guard self.turn == commandTurn,t-time < 0.15,self.display.confirmed,onset >= self.greenSince,
                  current == shown,let pin = self.tracker.read(at:t).pin,
                  ControlSelection.supports(shown.rect,point:pin.position(in:self.screenBounds),
                      samples:self.tracker.footprint(at:t,in:self.screenBounds)),
                  let verified = self.selection.consume(onset:onset,at:t,current:current)
                else {self.finishClick(refused);return}
            let result = self.actions.system.activateControl(verified)
            if result == .focused {self.pauseForInput()}
            else if result == .unverified && verified.kind == .field {
                // Chromium may publish the focused element one run loop later.
                // Invalidate the pre-action timeout. Only re-read, never re-press.
                self.finishClick("正在确认输入光标")
                let receipt = self.clickTicket,deadline = now()+0.21
                DispatchQueue.main.asyncAfter(deadline:.now()+0.21) { [weak self] in
                    guard let self,self.generation == id,self.clickTicket == receipt else {return}
                    self.finishClick(PressResult.unverified.rawValue)
                }
                DispatchQueue.main.asyncAfter(deadline:.now()+0.085) { [weak self] in
                    guard let self,self.generation == id,self.clickTicket == receipt else {return}
                    self.actions.system.recheck(point) { [weak self] observed in
                        guard let self,self.generation == id,self.clickTicket == receipt else {return}
                        guard observed == verified,self.actions.system.hasCaret(verified),now() <= deadline else {
                            self.finishClick(PressResult.unverified.rawValue);return
                        }
                        self.pauseForInput()
                    }
                }
            }
            else {self.finishClick(result.rawValue)}
        }
    }
}

@MainActor
private extension DesktopSession {
    func listenForReferences() {
#if !WINDOWTEST
        guard #available(macOS 26.0,*),let localLocale else {stop("本机识别不可用");return}
        let session = generation
        let input = LocalCommandSpeech(localLocale,onReference:{ [weak self] time in
            guard let self,self.generation == session else {return}
            self.heardReference(time)
        })
        localInput = input
        let failed:()->Void = { [weak self] in
            guard let self,self.generation == session else {return}
            self.stop("本机收音或识别中断，已结束。也可用「开始注视光圈」免收音。")
        }
        audioTask = Task { [weak self] in
            do {
                try await input.startMicrophone(output:{_,_,_ in},failed:failed)
                guard let self,self.generation == session,!Task.isCancelled else {return}
                self.markerStatus("看着说","看稳青色预览，对 Skydive 说「帮我看下这个」或「点这里」")
            } catch {if !Task.isCancelled {failed()}}
        }
#endif
    }
    func resetSpeechMarks() {
        spoken = SpokenReference()
        releaseHold()
    }
    func releaseHold() {
        holdTicket += 1
        holdCheck?.cancel();holdCheck = nil;hold = nil
        if display.spokenMark != nil {display.spokenMark = nil}
    }
    func heardReference(_ word:Double) {
        guard active,ready,display.speechMode,adjustingSince == nil else {return}
        releaseHold()
        guard let resolved = spoken.resolve(word:word,at:now()) else {
            markerStatus("看着说","说到「这」时没有看清目标，请看稳后再说")
            return
        }
        hold = resolved
        verifyHold(holdTicket)
    }
    // Recheck the original location even if the eyes have since moved.
    // No activation, pointer motion, field read or injection of instructions.
    func verifyHold(_ ticket:Int) {
        guard ticket == holdTicket,let hold else {return}
        let target = hold.target
        let start = now()
        guard start < hold.until,actions.system.referenceWindow(at:target.point) == target.window else {
            releaseHold();return
        }
        func schedule(_ delay:Double,_ action:@escaping ()->Void) {
            holdCheck?.cancel()
            let item = DispatchWorkItem(block:action)
            holdCheck = item
            DispatchQueue.main.asyncAfter(deadline:.now()+min(delay,max(0,hold.until-now())),execute:item)
        }
        let show:(ControlTarget?)->Void = { [weak self] hit in
            guard let self,self.holdTicket == ticket else {return}
            guard now()-start < 0.15,now() < hold.until,hit == target.control,
                  self.actions.system.referenceWindow(at:target.point) == target.window else {
                self.releaseHold();return
            }
            if self.display.spokenMark != target.mark {
                self.display.spokenMark = target.mark
                self.markerStatus("已标出","")
            }
            schedule(0.085) { [weak self] in self?.verifyHold(ticket) }
        }
        guard target.control != nil else {show(nil);return}
        schedule(0.15) { [weak self] in
            guard let self,self.holdTicket == ticket else {return}
            self.releaseHold()
        }
        actions.system.referenceProbe(target.point,in:target.window,reply:show)
    }
}
