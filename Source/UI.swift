import SwiftUI
import Cocoa
import UniformTypeIdentifiers

#if TRACKING_ONLY || TRACKING_TEST
import AVFoundation

@MainActor final class TrackingDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    let desktop = DesktopSession()
    let tracking = NSSwitch()
    let mcpSwitch = NSSwitch()
    let calibrate = SetupButton(title:"校准",target:nil,action:nil)
    static let windowWidth: CGFloat = 380
    static let windowHeight: CGFloat = 520
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:TrackingDelegate.windowWidth,height:TrackingDelegate.windowHeight),
                          styleMask:[.titled,.closable,.miniaturizable,.fullSizeContentView],backing:.buffered,defer:false)
    private var keys: Any?
    private var permissionTimer: Timer?
#if TRACKING_TEST && WINDOWTEST
    static let testSuite = "GazeLab.window." + UUID().uuidString
    var onboarding = OnboardingModel(store: OnboardingStore(defaults: UserDefaults(suiteName: TrackingDelegate.testSuite)!))
    var testPermissions = OnboardingPermissions()
    private func snapshot() -> OnboardingPermissions { testPermissions }
#else
    var onboarding = OnboardingModel(store: OnboardingStore())
    private func snapshot() -> OnboardingPermissions { .snapshot() }
#endif

    @objc private func clearCalibration() {
        guard !desktop.active else {return}
        desktop.clearSavedCalibration()
        render()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(clearCalibration): return !desktop.active && desktop.hasSavedCalibration
        case #selector(openGuide): return !desktop.active
        default: return true
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String
        window.title = version.flatMap { $0.isEmpty ? nil : "GazeLab \($0)" } ?? "GazeLab"
        window.appearance = NSAppearance(named: .darkAqua)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.delegate = self
        window.isReleasedWhenClosed = false
        tracking.setAccessibilityLabel("眼动追踪")
        tracking.state = .off
        tracking.target = self
        tracking.action = #selector(toggleTracking)
        mcpSwitch.setAccessibilityLabel("MCP 助手接口")
        mcpSwitch.toolTip = "允许当前用户的本机程序只读查询蓝圈位置和最近两秒的停顿点"
        mcpSwitch.state = .off
        mcpSwitch.target = self
        mcpSwitch.action = #selector(toggleMCP)
        desktop.mcpChanged = { [weak self] enabled in
            self?.mcpSwitch.state = enabled ? .on : .off
            if self?.onboarding.mode == .main { self?.render() }
        }
        calibrate.target = self
        calibrate.action = #selector(startCalibration)
        calibrate.controlSize = .large
        calibrate.bezelStyle = .rounded
        render()
        let screen = NSScreen.screens.first { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {return false}
            return CGDisplayIsBuiltin(id.uint32Value) != 0
        } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            window.setFrameOrigin(CGPoint(x:frame.midX-window.frame.width/2,y:frame.midY-window.frame.height/2))
        }
        let menu = NSMenu(), appMenu = NSMenu()
        menu.addItem(withTitle:"GazeLab",action:nil,keyEquivalent:"").submenu = appMenu
        appMenu.addItem(withTitle:"使用与权限引导…",action:#selector(openGuide),keyEquivalent:"").target = self
        appMenu.addItem(withTitle:"清除已保存校准",action:#selector(clearCalibration),keyEquivalent:"").target = self
        appMenu.addItem(withTitle:"退出 GazeLab",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        NSApp.mainMenu = menu
        NotificationCenter.default.addObserver(self,selector:#selector(screensChanged),name:NSApplication.didChangeScreenParametersNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(displaySleep),name:NSWorkspace.screensDidSleepNotification,object:nil)
        keys = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let self,self.desktop.active else {return event}
            if event.keyCode == 53 {self.desktop.end();return nil}
            return self.desktop.handleCalibrationKey(event) ? nil : event
        }
#if TRACKING_TEST && WINDOWTEST
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        DispatchQueue.main.async { self.exerciseTrackingControls() }
#else
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
#endif
        updatePolling()
    }

    private func render() {
        window.contentView = makePage()
        updatePolling()
    }

    private var shouldPoll: Bool {
        guard onboarding.pollsPermissions && window.isVisible && !window.isMiniaturized && !NSApp.isHidden else { return false }
#if WINDOWTEST
        return true // The test window is deliberately transparent.
#else
        return window.occlusionState.contains(.visible)
#endif
    }

    private func updatePolling() {
        guard shouldPoll else {
            permissionTimer?.invalidate()
            permissionTimer = nil
            return
        }
        guard permissionTimer == nil else { return }
        permissionTimer = Timer.scheduledTimer(timeInterval: 1, target: self, selector: #selector(refreshPermissions), userInfo: nil, repeats: true)
        refreshPermissions()
    }

    @objc func refreshPermissions() {
        guard shouldPoll else { updatePolling(); return }
        let latest = snapshot()
        guard latest != onboarding.permissions else { return }
        onboarding.update(latest)
        render()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { updatePolling() }
    func windowDidMiniaturize(_ notification: Notification) { updatePolling() }
    func windowDidDeminiaturize(_ notification: Notification) { updatePolling() }
    func applicationDidHide(_ notification: Notification) { updatePolling() }
    func applicationDidUnhide(_ notification: Notification) { updatePolling() }

    @objc func selectStep(_ sender: NSButton) {
        guard let step = OnboardingModel.Step(rawValue: sender.tag) else { return }
        onboarding.show(step)
        render()
    }

    @objc func openGuide() {
        guard !desktop.active else { return }
        onboarding.reopen()
        render()
        window.makeKeyAndOrderFront(nil)
    }

    @objc func openPermissions() {
        guard !desktop.active || desktop.trackingReady else { return }
        onboarding.jumpToPermissions()
        render()
    }

    @objc func skipGuide() { onboarding.skip(); render() }
    @objc func previousStep() { onboarding.previous(); render() }
    @objc func nextStep() {
        let start = onboarding.next(saved: desktop.hasSavedCalibration)
        if start && snapshot().camera != .authorized { openPermissions(); return }
        render()
        if start { begin(.enable) }
    }

    @objc func permissionClicked(_ sender: NSButton) {
        guard onboarding.mode == .onboarding(.permissions),
              let permission = SetupPermission(rawValue: sender.tag) else { return }
        onboarding.update(snapshot())
        guard !onboarding.permissions.granted(permission) else { render(); return }
        onboarding.expand(permission)
        render()
#if !WINDOWTEST
        if permission == .camera && onboarding.permissions.camera == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                DispatchQueue.main.async { self?.refreshPermissions() }
            }
            return
        }
        if permission == .screen { _ = CGRequestScreenCaptureAccess() }
        NSWorkspace.shared.open(permission.settingsURL(scoped: VoiceAccess.scoped))
#endif
    }

    @objc func revealApp() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    @objc private func toggleMCP() {
        if !desktop.setMCPEnabled(mcpSwitch.state == .on) {
            mcpSwitch.state = .off
            desktop.showMCPError()
        }
    }
    @objc private func toggleTracking() {
        if tracking.state == .on {begin(.enable)} else {desktop.end()}
    }
    @objc private func startCalibration() {
        let resume = desktop.trackingReady
        if desktop.active {desktop.stop("",show:false)}
        begin(resume ? .recalibrate : .calibrateOnly)
    }
    private func begin(_ intent:DesktopSession.FollowIntent) {
        guard snapshot().camera == .authorized else {
            tracking.state = .off
            openPermissions()
            refreshPermissions()
            return
        }
        tracking.state = intent == .calibrateOnly ? .off : .on
        calibrate.isEnabled = false
        tracking.isEnabled = intent != .calibrateOnly
        desktop.start(window:window,plan:.recommended,mode:.followRing,intent:intent) { [weak self] message in
            guard let self else {return}
            self.calibrate.isEnabled = !self.desktop.active || self.desktop.trackingReady
            if !self.desktop.active {
                self.tracking.state = .off
                self.tracking.isEnabled = true
            }
            self.render()
            if !self.desktop.active && !message.isEmpty && message != "桌面注视已结束" {
                let alert = NSAlert()
                alert.messageText = message
                alert.beginSheetModal(for:self.window)
            }
        }
    }
    @objc private func screensChanged() {desktop.screensChanged(NSScreen.screens)}
    @objc func displaySleep() {
        let hidden = desktop.active && !window.isVisible
        desktop.stop("",show:false)
        if hidden {window.orderFront(nil); updatePolling()}
    }
    func applicationShouldHandleReopen(_ app:NSApplication,hasVisibleWindows flag:Bool)->Bool {
        if desktop.active && !desktop.trackingReady {desktop.focusCalibration();return false}
        window.makeKeyAndOrderFront(nil)
        return true
    }
    func windowWillClose(_ notification:Notification) {NSApp.terminate(nil)}
    func applicationWillTerminate(_ notification:Notification) {
        permissionTimer?.invalidate()
#if TRACKING_TEST && WINDOWTEST
        UserDefaults(suiteName: Self.testSuite)?.removePersistentDomain(forName: Self.testSuite)
#endif
        desktop.setMCPEnabled(false)
        desktop.stop("",show:false)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app:NSApplication)->Bool {false}
}
#endif

let dark = Color(red:0.07,green:0.13,blue:0.22)
let muted = Color(red:0.32,green:0.39,blue:0.47)
let blue = Color(red:0.15,green:0.32,blue:0.92)
let paper = Color(red:0.943,green:0.955,blue:0.968)
let colors = [blue,Color(red:0.04,green:0.55,blue:0.48),Color(red:0.82,green:0.39,blue:0.13),Color(red:0.49,green:0.32,blue:0.78)]
struct Action:View {
    var title:String
    var primary:Bool = false
    var perform:()->Void
    var body:some View {
        Button(action:perform){
            Text(title).font(.system(size:14,weight:.semibold)).padding(.horizontal,16).frame(height:36)
                .foregroundStyle(primary ? Color.white:dark)
                .background(primary ? blue:Color.white,in:RoundedRectangle(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).stroke(dark.opacity(0.10)))
        }.buttonStyle(.plain)
    }
}
// A native button gives both keyboard users and the isolated window test
// the identical AppKit target/action entry point.
struct LabButton:NSViewRepresentable {
    var title = "全屏注视与语音"
    var identifier = "desktop.start"
    var primary = true
    let perform:()->Void
    final class Handler:NSObject {
        var action:()->Void
        init(_ action:@escaping ()->Void) {self.action = action}
        @objc func press(){action()}
    }
    func makeCoordinator()->Handler {Handler(perform)}
    func makeNSView(context:Context)->NSButton {
        let button = NSButton(title:title,target:context.coordinator,action:#selector(Handler.press))
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        button.controlSize = primary ? .large : .regular
        button.bezelStyle = .rounded
        if primary {button.bezelColor = NSColor(blue)}
        button.font = .systemFont(ofSize:primary ? 14 : 12,weight:.semibold)
        return button
    }
    func updateNSView(_ button:NSButton,context:Context) {
        context.coordinator.action = perform
        button.title = title
        button.isEnabled = context.environment.isEnabled
    }
}

struct Graph:View {
    let i:Int
    let edits:Edits
    private var color:Color { colors[i] }

    // Both Canvas and the camera-free test use these exact drawing paths.
    enum Plot { case bars(CGPath), line(CGPath,[CGPoint]) }
    func plot(in size:CGSize) -> Plot {
        let data = series[i], h = size.height
        let dx = size.width/CGFloat(data.count)
        let pts = data.enumerated().map { j,v in
            CGPoint(x:(CGFloat(j)+0.5)*dx,y:h*(1-(v-26)/58))
        }
        let path = CGMutablePath()
        if edits.bars[i] {
            for p in pts {
                let rect = CGRect(x:p.x-dx*0.26,y:p.y,width:dx*0.52,height:h-p.y)
                path.addRoundedRect(in:rect,cornerWidth:4,cornerHeight:4)
            }
            return .bars(path)
        }
        path.addLines(between:pts)
        return .line(path,pts)
    }

    var body:some View {
        Canvas { g,s in
            let w = s.width, h = s.height
            for j in 0...3 {
                var p = Path()
                p.move(to:CGPoint(x:0,y:h*CGFloat(j)/3))
                p.addLine(to:CGPoint(x:w,y:h*CGFloat(j)/3))
                g.stroke(p,with:.color(muted.opacity(0.15)),style:StrokeStyle(lineWidth:1,dash:[4,4]))
            }
            switch plot(in:s) {
            case .bars(let path):
                g.fill(Path(path),with:.color(color.opacity(0.84)))
            case .line(let path,let pts):
                let line = Path(path)
                var fill = line
                fill.addLine(to:CGPoint(x:pts.last!.x,y:h))
                fill.addLine(to:CGPoint(x:pts[0].x,y:h));fill.closeSubpath()
                g.fill(fill,with:.linearGradient(Gradient(colors:[color.opacity(0.25),color.opacity(0.015)]),startPoint:.zero,endPoint:CGPoint(x:0,y:h)))
                g.stroke(line,with:.color(color),style:StrokeStyle(lineWidth:3,lineCap:.round,lineJoin:.round))
                for p in pts {
                    let dot = Path(ellipseIn:CGRect(x:p.x-3.5,y:p.y-3.5,width:7,height:7))
                    g.fill(dot,with:.color(.white));g.stroke(dot,with:.color(color),lineWidth:2)
                }
            }
        }
    }
}
struct Card:View {
    @ObservedObject var lab:Lab
    let i:Int
    var color:Color { colors[i] }
    var active:Bool { lab.mode == .live && lab.current == i }
    var selected:Bool { lab.canEdit && lab.edits.selected == i }
    var body:some View {
        ZStack {
            RoundedRectangle(cornerRadius:18).fill(.white)
            if lab.cue != nil || lab.mode == .waiting {
                if lab.cue == i && lab.areaCue {
                    GeometryReader { frame in
                        ZStack {
                            RoundedRectangle(cornerRadius:14).fill(blue.opacity(0.09))
                            Graph(i:i,edits:lab.edits).padding(16)
                            RoundedRectangle(cornerRadius:14).trim(from:0,to:lab.progress)
                                .stroke(blue,lineWidth:3)
                        }.frame(width:frame.size.width*0.68,height:frame.size.height*0.56)
                            .position(x:frame.size.width/2,y:frame.size.height/2)
                    }
                } else if lab.cue == i {
                    Circle().fill(blue.opacity(0.08)).frame(width:92,height:92)
                    Circle().trim(from:0,to:lab.progress).stroke(blue,lineWidth:3)
                        .frame(width:62,height:62).rotationEffect(.degrees(-90))
                    Circle().fill(blue).frame(width:17,height:17)
                    Circle().fill(.white).frame(width:5,height:5)
                } else {Circle().fill(paper).frame(width:12,height:12)}
            } else {
                VStack(spacing:8){
                    HStack(spacing:10) {
                        Text(letters[i]).font(.system(size:15,weight:.bold,design:.rounded))
                            .frame(width:28,height:28).background(color.opacity(0.1),in:Circle()).foregroundStyle(color)
                        Text(labels[i]).font(.system(size:17,weight:.semibold))
                        if let check = lab.voiceCheck, check.graded, check.target == i {
                            Text("目标图").font(.system(size:14,weight:.bold))
                                .padding(.horizontal,10).padding(.vertical,4)
                                .background(Color.orange.opacity(0.2),in:Capsule())
                        }
                        if selected {Image(systemName:"checkmark.circle.fill").foregroundStyle(blue)}
                        Spacer()
                        Text("\(Int(series[i].last!))%").font(.system(size:25,weight:.semibold,design:.rounded))
                            .padding(.trailing,lab.mode == .idle ? 106:0)
                    }
                    Graph(i:i,edits:lab.edits)
                    HStack(spacing:0){
                        ForEach(1...7,id:\.self){ j in Text("D\(j)").frame(maxWidth:.infinity) }
                    }.font(.system(size:11,weight:.medium,design:.monospaced)).foregroundStyle(muted)
                }.padding(.horizontal,23).padding(.vertical,17)
                if let check = lab.voiceCheck, !check.graded, check.target == i {
                    RoundedRectangle(cornerRadius:12).stroke(Color.orange,lineWidth:3).padding(9)
                }
                if active {
                    RoundedRectangle(cornerRadius:18).fill((lab.needsPosition(i) ? Color.orange:blue).opacity(0.045))
                }
            }
            RoundedRectangle(cornerRadius:18).stroke(active ? (lab.needsPosition(i) ? Color.orange:blue):dark.opacity(0.07),lineWidth:active ? 3:1)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .contentShape(Rectangle())
        .background(ChartAnchor(index:i))
        .overlay {if lab.chartMarker == i {PurpleRing().frame(width:80,height:80)}}
        .onTapGesture {lab.chooseChart(i)}
        .help("点一下切换柱状图和折线图")
        .overlay(alignment:.topTrailing) {
            if lab.mode == .idle {
                LabButton(title:lab.awaitingChart != nil ? "确认位置" : (lab.edits.bars[i] ? "改为折线图":"改为柱状图"),
                          identifier:"chart.\(i)",primary:false) {lab.chooseChart(i)}
                    .frame(width:98,height:28).padding(.top,18).padding(.trailing,18)
            }
        }
    }
}
struct ResultRow: View {
    let summary: String
    let trials: [Trial]
    var body: some View {
        HStack(spacing:10) {
            Text(summary).fontWeight(.medium).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            Spacer()
            Text("本轮").foregroundStyle(muted)
            ForEach(trials.indices,id:\.self) { i in
                let t = trials[i]
                Text(letters[t.target]+"→"+(t.guess.map{letters[$0]} ?? "–"))
                    .foregroundStyle(t.guess == t.target ? colors[1]:colors[2])
                    .font(.system(size:13,weight:.semibold,design:.monospaced))
            }
        }.font(.system(size:14))
    }
}

struct Dashboard:View {
    @ObservedObject var lab:Lab
    @State private var preparingAccess = false
    private func copyInstruction(_ text:String) {
        let board = NSPasteboard.general
        board.clearContents()
        lab.note = board.setString(text,forType:.string)
            ? "已复制。可粘贴到 Skydive 设置里的自定义指令。" : "复制失败"
    }
    var title:String {
        switch lab.mode {
        case .idle:return lab.desktopOpen ? "桌面模式已开启" : "用眼睛指位置，让 Skydive 操作"
        case .waiting:return "准备识别双眼"
        case .calibrate:return lab.areaCue ? "校准  ·  自然浏览浅蓝区域里的图" : "校准  ·  头不动，跟随蓝点看"
        case .validate:return lab.areaCue ? "盲测  ·  自然浏览浅蓝区域里的图" : "盲测  ·  继续看蓝点"
        case .live:
            if let check = lab.voiceCheck {return check.title}
            return lab.showScore ? (lab.plan == .paired ? lab.comparison : lab.score) : "看着图说「把这个柱状图变成折线图」"
        }
    }
    var details:String {
        if !lab.note.isEmpty{return lab.note}
        if lab.areaCue {return "沿图形从左看到右，保持头部不动。"}
        if lab.cue != nil {
            if lab.plan == .paired {return "每个位置出现两次，跟随蓝点。"}
            if lab.mode == .validate {return "前四次看蓝点，后四次看浅蓝区域。"}
            return lab.step >= 8 ? "再次跟随蓝点，核对四张图的位置。" : "先看蓝点，再看浅蓝区域，最后再看蓝点。"
        }
        if lab.mode == .live {return lab.readyMessage}
        return "蓝圈跟着视线走。看着目标对 Skydive 说「帮我看下这个」。GazeLab 不收音、不点击。"
    }
    var body:some View {
        VStack(spacing:15){
            HStack(spacing:11){
                Image(systemName:"eye").font(.system(size:22,weight:.medium)).foregroundStyle(.white)
                    .frame(width:42,height:42).background(dark,in:RoundedRectangle(cornerRadius:13))
                Text("GazeLab").font(.system(size:23,weight:.bold,design:.rounded))
                Text(lab.mode == .live && lab.plan == .paired ? " /  " + lab.signal : " /  眼动定位")
                    .foregroundStyle(muted).font(.system(size:15)).lineLimit(1).minimumScaleFactor(0.75)
                Spacer()
                if lab.mode == .live && lab.plan == .paired {
                    Text(lab.focusComparison).font(.system(size:13,weight:.medium)).monospacedDigit()
                        .help("按每次盲测结束时的视线判断，使用实际选图的规则。")
                } else {
                    Circle().fill(lab.mode == .idle ? muted:colors[1]).frame(width:8,height:8)
                    Text(lab.signal).font(.system(size:13)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(muted)
                }
                if lab.mode == .live && lab.showScore && lab.voiceCheck == nil {
                    Action(title:"复制成绩") {
                        let board = NSPasteboard.general
                        board.clearContents()
                        lab.note = board.setString(lab.resultsText,forType:.string) ? "已复制汇总成绩，不含图像和语音。" : "复制失败，请查看上方成绩。"
                    }
                }
                if lab.mode == .idle {
                    Menu("眼动方案 · " + lab.plan.rawValue) {
                        Picker("眼动方案",selection:$lab.plan) {
                            ForEach(TrackingPlan.available,id:\.self){ plan in Text(plan.rawValue).tag(plan) }
                        }
                    }.fixedSize()
                } else {Action(title:"停止",perform:lab.stop)}
            }
            HStack(spacing:12) {
                VStack(alignment:.leading,spacing:7){
                    Text(title).font(.system(size:23,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    Text(details).font(.system(size:14)).foregroundStyle(muted).lineLimit(2).minimumScaleFactor(0.85)
                }
                Spacer()
                if lab.mode == .idle {
                    Menu("Skydive") {
                        Button("看着说 · 使用本机麦克风"){lab.openDesktop?(.spokenReference)}
                        Button("自动框选 · 不收音"){lab.openDesktop?(.reference)}
                        Divider()
                        Button("复制蓝圈说明给 Skydive") {copyInstruction(DesktopMode.instruction)}
                        Button("复制紫框说明给 Skydive") {copyInstruction(DesktopMode.outlineInstruction)}
                    }.fixedSize()
                    Menu("其他模式") {
                        Button("语音点选 · 说「点这儿」"){lab.openDesktop?(.voiceClick)}
                        Button("设置点选权限…") {
                            preparingAccess = true
                            lab.note = "只核对授权，不启动相机或麦克风。"
                            Task { @MainActor in
                                defer {preparingAccess = false}
                                await VoiceAccess.requestSetup()
                                var local = false
                                if #available(macOS 26.0,*) {local = await LocalCommandSpeech.installed() != nil}
                                for _ in 0..<90 {
                                    guard lab.mode == .idle,!lab.desktopOpen else {return}
                                    guard let status = VoiceAccess.missing(local:local) else {
                                        guard VoiceAccess.scoped else {
                                            lab.note = "点选所需授权已就绪。请选择「语音点选」。"
                                            return
                                        }
                                        let picker = NSOpenPanel()
                                        picker.allowedContentTypes = [.application]
                                        picker.canChooseDirectories = false
                                        picker.allowsMultipleSelection = false
                                        picker.message = "请选择一个允许点选的 App。只向系统核对这个 App 的控制权限。"
                                        picker.prompt = "核对权限"
                                        picker.directoryURL = Bundle.main.bundleURL.deletingLastPathComponent()
                                        guard await picker.begin() == .OK,let url = picker.url,
                                              let identifier = Bundle(url:url)?.bundleIdentifier,
                                              identifier != Bundle.main.bundleIdentifier else {
                                            lab.note = "未选择其他应用。";return
                                        }
                                        let name = url.deletingPathExtension().lastPathComponent
                                        if !VoiceAccess.allows(identifier,prompt:true) {
                                            lab.note = "请确认系统弹窗。若目标列表为空，在「系统与 App 保护覆盖」中打开 GazeLab-Local，点窗内＋ → "+name+" → 完成。"
                                            for _ in 0..<45 {
                                                guard lab.mode == .idle,!lab.desktopOpen else {return}
                                                if VoiceAccess.allows(identifier) {break}
                                                try? await Task.sleep(for:.seconds(1))
                                            }
                                        }
                                        if lab.mode == .idle && !lab.desktopOpen && VoiceAccess.allows(identifier) {
                                            lab.note = name+" 已允许。请选择「语音点选」。"
                                        } else if lab.mode == .idle && !lab.desktopOpen {
                                            lab.note = name+" 的控制许可尚未确认。已列出时无需重复添加。确认许可前不会点击。"
                                        }
                                        return
                                    }
                                    lab.note = status + "。请在系统设置中核对 " + Bundle.main.bundleURL.lastPathComponent
                                    if VoiceAccess.scoped || AXIsProcessTrusted() {return}
                                    try? await Task.sleep(for:.seconds(1))
                                }
                            }
                        }.disabled(preparingAccess || lab.desktopOpen)
                        Button("眼动标记 · 不收音"){lab.openDesktop?(.gazeMarker)}
                        Button("手动标记 · 不开相机和麦克风"){lab.openDesktop?(.manualMarker)}
                        Menu("图内标记 · 对照用") {
                            ForEach(labels.indices,id:\.self) { i in
                                Button(letters[i]+"  "+labels[i]) {
                                    lab.stopVoice()
                                    lab.chartMarker = i
                                    lab.note = "紫圈已画在图内。按 Esc 清除。"
                                }
                            }
                            Button("清除标记"){lab.chartMarker = nil;lab.note = ""}
                        }
                    }.fixedSize()
                    LabButton(primary:false){lab.openDesktop?(.standard)}.frame(width:124,height:36)
                    LabButton(title:"开始注视光圈",identifier:"follow.start") {
                        lab.openDesktop?(.followRing)
                    }.frame(width:148,height:40)

                }
                if lab.cue != nil {Text("\(lab.step+1) / \(lab.order.count)").font(.system(size:23,weight:.semibold,design:.monospaced)).foregroundStyle(blue)}
                if let check = lab.voiceCheck {
                    Action(title:"退出测试",perform:lab.exitVoiceCheck)
                    if check.complete {
                        Action(title:"复制测试结果",primary:true) {
                            let board = NSPasteboard.general
                            board.clearContents()
                            lab.note = board.setString(check.report(points:lab.plan.primary),forType:.string)
                                ? "已复制成绩，不含录音和识别原文。" : "复制失败，请查看上方成绩。"
                        }
                    } else if check.graded {
                        Action(title:"下一张",primary:true) { lab.stageVoiceCheck();lab.voice() }
                    } else if !lab.listening {
                        Action(title:"重试语音",primary:true,perform:lab.voice)
                    }
                } else if lab.mode == .live {
                    Action(title:"撤销") {lab.act(.undo,nil)}
                    Action(title:lab.listening ? "关闭语音":"开启语音",primary:true,perform:lab.voice)
                    Menu("更多") {
                        Button("重新校准"){lab.prepare(false)}
                        Button("选图诊断"){lab.prepare(true)}
                        Button("语音诊断"){lab.stageVoiceCheck();lab.voice()}
                    }.fixedSize()
                }
            }.frame(height:67).disabled(lab.desktopOpen)
            if let check = lab.voiceCheck {
                HStack {
                    if check.graded {
                        Text(check.attempts.last?.description ?? "").fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.8)
                    } else {
                        Text("请说「" + VoiceCheck.phrase + "」").fontWeight(.semibold)
                    }
                    Spacer()
                    Text(lab.words.isEmpty ? "" : "听到「" + lab.words + "」")
                        .lineLimit(1).truncationMode(.head).foregroundStyle(muted)
                }.font(.system(size:14)).frame(height:lab.plan == .paired ? 46:20)
            } else if lab.mode == .idle {
                HStack(spacing:10) {
                    Text("图表工作区").font(.system(size:17,weight:.semibold))
                    Text(lab.listening ? "正在听  "+lab.words : "点图切换 · 或说「右下改成折线图」")
                        .lineLimit(1).font(.system(size:14)).foregroundStyle(muted)
                    Spacer()
                    Action(title:"撤销"){lab.act(.undo,nil)}
                    Action(title:lab.listening ? "关闭语音":"仅开语音",perform:lab.voice)
                    Menu("图表眼动") {
                        Button("眼动与语音"){lab.launch(withVoice:true)}
                        Button("仅用眼动"){lab.launch()}
                    }.fixedSize()
                }.frame(height:38).disabled(lab.desktopOpen)
            } else if lab.plan == .paired {
                // Keep the grid in the same place for calibration, trials and live use.
                VStack(spacing:6) {
                    if lab.mode == .live && lab.showScore {
                        ResultRow(summary:lab.summary(76),trials:lab.referenceTrials)
                        ResultRow(summary:lab.summary(98),trials:lab.trials)
                    } else {
                        HStack {
                            Text("76 点与 98 点使用同一画面")
                            Spacer()
                            Text("每轮 8 次，未识别也计入总数")
                        }.font(.system(size:14)).foregroundStyle(muted)
                    }
                }.frame(height:46)
            } else if lab.mode == .live && lab.showScore {
                HStack(spacing:12){
                    Text("目标 → 预测").font(.system(size:13)).foregroundStyle(muted)
                    ForEach(lab.trials.indices,id:\.self){ j in
                        let t = lab.trials[j]
                        Text(letters[t.target]+"→"+(t.guess.map{letters[$0]} ?? "–"))
                            .foregroundStyle(t.guess == t.target ? colors[1]:colors[2])
                            .font(.system(size:14,weight:.semibold,design:.monospaced))
                    }
                    Spacer()
                    Text(lab.listening ? "正在听  "+lab.words:"–  表示未识别").lineLimit(1).foregroundStyle(muted)
                }.frame(height:20)
            } else {
                HStack {
                    Text(lab.cue == nil ? "各入口点击率   /   7 天模拟数据":"请保持屏幕位置和坐姿不变")
                    Spacer()
                    Text(lab.listening ? "正在听  "+lab.words : (lab.cue == nil ? "点图可切换图形":"无需点击")).lineLimit(1)
                }.foregroundStyle(muted).font(.system(size:13)).frame(height:20)
            }
            VStack(spacing:14){
                HStack(spacing:14){Card(lab:lab,i:0);Card(lab:lab,i:1)}
                HStack(spacing:14){Card(lab:lab,i:2);Card(lab:lab,i:3)}
            }
            if let check = lab.voiceCheck {
                HStack {
                    Text(check.graded ? "本次已停止收音。退出测试会恢复原来的图表。" : "看橙框里的图，自然说一句。每次最多听 15 秒。")
                    Spacer()
                    Text(check.attempts.isEmpty ? "四张图各测一次" : (check.complete ? check.phraseScore : check.summary))
                }.font(.system(size:13)).foregroundStyle(muted).frame(height:26)
            } else if lab.mode == .live {
                HStack {
                    Text("空格 切换    B 柱状图    L 折线图    S 选中    C 对比    Z 撤销")
                    Spacer()
                    Text(lab.listening ? (lab.plan == .paired ? "正在听  "+lab.words : "说「柱状图」「折线图」「选中这个」「对比」「撤销」") : "蓝框跟随视线，勾选标记保留上次选择")
                        .lineLimit(1).truncationMode(.head)
                }.font(.system(size:13)).foregroundStyle(muted).frame(height:26)
            } else {
                HStack(spacing:7){
                    Image(systemName:"lock")
                    Text("本机处理，不保存音视频。全屏模式只移动光标，不自动点击。")
                    Spacer();Text("Esc  停止")
                }.font(.system(size:13)).foregroundStyle(muted).frame(height:26)
            }
        }.padding(.horizontal,30).padding(.vertical,22).frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(paper).foregroundStyle(dark).environment(\.colorScheme,.light)
    }
}
