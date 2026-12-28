#if WINDOWTEST
import Cocoa
import CoreVideo
import ScreenCaptureKit
import AVFoundation

#if TRACKING_TEST
extension TrackingDelegate {
    func exerciseTrackingControls() {
        let shell = window
        let initialSize = window.frame.size
        func descendants(_ view: NSView) -> [NSView] {
            if view is NSControl || view is AppDragSourceView || view is NSBox { return [view] }
            return view.subviews.flatMap { descendants($0) }
        }
        func views() -> [NSView] { descendants(window.contentView!) }
        func checkLayout() {
            let page = window.contentView!
            page.layoutSubtreeIfNeeded()
            precondition(window === shell && window.frame.size == initialSize)
            precondition(page.bounds == NSRect(x: 0, y: 0, width: 380, height: 520))
            precondition(page.isFlipped && window.appearance?.name == .darkAqua)
            func expect(_ view: NSView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
                precondition(view.convert(view.bounds, to: page) == NSRect(x: x, y: y, width: w, height: h))
            }
            let dividers = page.subviews.compactMap { $0 as? NSBox }
            precondition(dividers.count == 2)
            expect(dividers[0], 0, 47, 380, 1)
            expect(dividers[1], 0, 456, 380, 1)
            let state = MainControlState(ready: desktop.trackingReady, saved: desktop.hasSavedCalibration)
            switch onboarding.mode {
            case .onboarding(let step):
                expect(button(onboarding.primaryTitle(saved: state.saved)), 236, 471, 124, 34)
                if step != .welcome { expect(button("上一步"), 20, 471, 82, 34) }
                if step == .usage && !state.saved { expect(button("稍后再校"), 138, 471, 88, 34) }
            case .main:
                expect(calibrate, 20, 469, 340, 38)
                precondition(calibrate.primary == !state.saved)
                precondition(label(state.bannerTitle) && label(state.bannerSubtitle))
                precondition(label("给支持 MCP 的工具读取本机视线；看屏助手无需开启"))
            }

            // Include containers, icons and badges, stopping at native control internals.
            func checkChildren(_ parent: NSView) {
                for (index, view) in parent.subviews.enumerated() {
                    let rect = view.frame
                    guard !rect.isEmpty, parent.bounds.contains(rect) else {
                        print("FAIL outside", onboarding.mode, view, rect, parent.bounds)
                        exit(1)
                    }
                    if parent === page {
                        precondition(rect.maxY <= 48 || (rect.minY >= 48 && rect.maxY <= 456) || rect.minY >= 456)
                    }
                    for other in parent.subviews.dropFirst(index+1) where rect.intersects(other.frame) {
                        print("FAIL overlap", onboarding.mode, view, rect, other, other.frame)
                        exit(1)
                    }
                    if let button = view as? SetupButton, !button.title.isEmpty {
                        let needed = button.captionSize(width: rect.width)
                        precondition(needed.width <= rect.width && needed.height <= rect.height, button.title)
                    } else if let field = view as? NSTextField, let cell = field.cell {
                        let needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: rect.width, height: 1000))
                        precondition(ceil(needed.height) <= rect.height && ceil(needed.width) <= rect.width, field.stringValue)
                    }
                    if !(view is NSControl || view is NSBox) { checkChildren(view) }
                }
            }
            checkChildren(page)
        }
        func label(_ text: String) -> Bool {
            views().compactMap { $0 as? NSTextField }.contains { $0.stringValue == text }
        }
        func button(_ title: String, tag: Int? = nil) -> NSButton {
            guard let button = views().compactMap({ $0 as? NSButton }).first(where: {
                $0.title == title && (tag == nil || tag == $0.tag)
            }) else { print("FAIL missing button", title, onboarding.mode); exit(1) }
            return button
        }
        func click(_ title: String, tag: Int? = nil) {
            let item = button(title, tag: tag)
            precondition(item.isEnabled && item.sendAction(item.action, to: item.target))
            checkLayout()
        }
        func dragCount() -> Int { views().filter { $0 is AppDragSourceView }.count }

        precondition(onboarding.mode == .onboarding(.welcome) && label("用眼神给 AI 指路"))
        precondition(label("在屏幕上绘制一道低延迟液态蓝圈，看着想问的内容，直接说「帮我看这里」。"))
        checkLayout()
        click("开始设置")
        precondition(label("配合看屏助手（如 Skydive）只需开「摄像头」；后两项仅在接 MCP 客户端时按需开启。"))
        precondition(label(SetupPermission.screen.detail) && label(SetupPermission.controls.detail))
        precondition(onboarding.mode == .onboarding(.permissions) && dragCount() == 0)
        click("去开启", tag: SetupPermission.screen.rawValue)
        precondition(onboarding.guide == .screen && dragCount() == 1)
        click("去开启", tag: SetupPermission.controls.rawValue)
        precondition(onboarding.guide == .controls && dragCount() == 1)
        testPermissions.controls = true
        refreshPermissions()
        precondition(dragCount() == 0 && label("✓ 已开启"))
        checkLayout()
        testPermissions = OnboardingPermissions(camera: .denied)
        refreshPermissions()
        precondition(button("去设置").isEnabled)
        checkLayout()
        click("下一步")
        precondition(onboarding.mode == .onboarding(.usage))
        precondition(label("看屏助手（如 Skydive）直接看蓝圈即可；支持 MCP 的工具再按需开启「MCP 接口」"))
        click("稍后再校")
        precondition(onboarding.mode == .main && calibrate.title == "开始首次校准")
        precondition(label("尚未校准 · 开启时将先进行一次校准"))
        precondition(tracking.state == .off && mcpSwitch.state == .off && calibrate.isEnabled && !desktop.active)
        precondition([tracking, mcpSwitch, calibrate].allSatisfy { $0.window === shell })
        let appMenu = NSApp.mainMenu!.items[0].submenu!
        let guide = appMenu.items.first { $0.title == "使用与权限引导…" }!
        precondition(validateMenuItem(guide) && button("?").accessibilityLabel() == "使用与权限引导")
        click("?")
        precondition(onboarding.mode == .onboarding(.welcome))
        click("", tag: 3)
        click("上一步")
        precondition(onboarding.mode == .onboarding(.permissions))
        click("跳过")
        precondition(NSApp.sendAction(guide.action!, to: guide.target, from: guide))
        precondition(onboarding.mode == .onboarding(.welcome))
        click("跳过")
        click(testPermissions.summary)
        precondition(onboarding.mode == .onboarding(.permissions) && dragCount() == 0)
        click("跳过")
        click("开始首次校准")
        precondition(!desktop.active && onboarding.mode == .onboarding(.permissions))
        testPermissions = OnboardingPermissions(camera: .authorized, screen: true, controls: true)
        refreshPermissions()
        checkLayout()
        click("跳过")
        precondition(label("屏幕录制 ✓ · 控件读取 ✓"))
        testPermissions.screen = false
        refreshPermissions()
        checkLayout()
        testPermissions.controls = false
        refreshPermissions()
        checkLayout()
        print("PASS unified window: steps, drag guides, help, menu, permission link and camera gate")
        func toggleMCPControl(_ value: NSControl.StateValue) {
            mcpSwitch.state = value
            precondition(mcpSwitch.sendAction(mcpSwitch.action,to:mcpSwitch.target))
            precondition(desktop.mcpEnabled == (value == .on) && mcpSwitch.state == value)
            checkLayout()
        }
        let menu = NSMenu()
        desktop.addMCPItem(to:menu)
        precondition(!desktop.mcpEnabled && menu.items.first?.state == .off)
        toggleMCPControl(.on)
        precondition(menu.items.first?.state == .on)
        menu.performActionForItem(at:0)
        checkLayout()
        precondition(!desktop.mcpEnabled && mcpSwitch.state == .off)
        precondition(!desktop.active && tracking.state == .off && calibrate.isEnabled)
        func toggle(_ state:NSControl.StateValue) {
            tracking.state = state
            precondition(tracking.sendAction(tracking.action,to:tracking.target))
        }
        func confirm(_ point:CGPoint) {
            let end = now()+0.9
            precondition(desktop.handleSpace(repeatKey:true,at:end))
            precondition(desktop.testCue == point)
            precondition(desktop.handleSpace(repeatKey:false,at:end+0.02))
            desktop.testFinishHold(point)
        }
        func complete() {
            precondition(!window.isVisible)
            for point in ScreenMap.full {
                precondition(desktop.testCue == point)
                confirm(point)
            }
            precondition(window.isVisible)
        }
        toggle(.on)
        precondition(desktop.testCue == ScreenMap.full.first && !desktop.trackingReady)
        precondition(desktop.handleSpace(repeatKey:false,at:now()))
        desktop.testFinishHold(nil)
        precondition(desktop.testCue == ScreenMap.full.first && desktop.testMessage.contains("重试"))
        complete()
        precondition(desktop.trackingReady && tracking.state == .on && calibrate.isEnabled)
        precondition(!button("?").isEnabled && !validateMenuItem(guide))
        precondition(label("液态蓝圈运行中 · 按 Esc 随时停止"))
        checkLayout()
        click(testPermissions.summary)
        precondition(desktop.trackingReady && onboarding.mode == .onboarding(.permissions))
        click("跳过")
        toggleMCPControl(.on)
        toggleMCPControl(.off)
        precondition(desktop.trackingReady && tracking.state == .on && calibrate.isEnabled)
        desktop.recenter()
        precondition(!window.isVisible && !desktop.trackingReady)
        confirm(CGPoint(x:0.5,y:0.5))
        precondition(window.isVisible && desktop.trackingReady)
        print("PASS tracking UI: three controls, MCP on/off, failed hold retry, 9+4 confirmations, recenter")
        calibrate.performClick(nil)
        complete()
        precondition(desktop.trackingReady && tracking.state == .on)
        toggle(.off)
        precondition(!desktop.active && desktop.testPanel == nil && tracking.state == .off)
        calibrate.performClick(nil)
        complete()
        precondition(!desktop.active && window.isVisible && tracking.state == .off)
        toggle(.on)
        precondition(desktop.trackingReady && desktop.testCue == nil && window.isVisible)
        calibrate.performClick(nil)
        precondition(desktop.handleSpace(repeatKey:false,at:now()))
        precondition(desktop.testHolding)
        desktop.end()
        precondition(!desktop.testHolding && window.isVisible)
        precondition(!desktop.active && tracking.state == .off && calibrate.isEnabled && desktop.testMic.starts == 0)
        toggle(.on)
        precondition(desktop.trackingReady && desktop.testCue == nil && window.isVisible)
        calibrate.performClick(nil)
        precondition(!window.isVisible && desktop.active)
        precondition(desktop.handleSpace(repeatKey:false,at:now()))
        precondition(desktop.testHolding)
        displaySleep()
        precondition(!desktop.testHolding)
        precondition(!desktop.active && window.isVisible && tracking.state == .off && calibrate.isEnabled)
        toggle(.on)
        precondition(desktop.trackingReady && desktop.testCue == nil && window.isVisible)
        toggle(.off)
        let restarted = DesktopSession(calibrationPath:desktop.testCalibrationPath)
        restarted.start(window:window,plan:.recommended,mode:.followRing,intent:.enable) { _ in }
        precondition(restarted.trackingReady && restarted.testCue == nil)
        restarted.end()
        let clear = NSApp.mainMenu!.items[0].submenu!.items.first { $0.title == "清除已保存校准" }!
        precondition(validateMenuItem(clear))
        precondition(calibrate.title == "重新校准" && label("已记住校准 ✓ · 开启即显示蓝圈"))
        checkLayout()
        click("?")
        click("", tag: 3)
        click("进入主界面")
        precondition(!desktop.active && onboarding.mode == .main)
        toggle(.on)
        precondition(!validateMenuItem(clear))
        toggle(.off)
        precondition(NSApp.sendAction(clear.action!, to:clear.target, from:clear))
        precondition(!validateMenuItem(clear))
        precondition(calibrate.title == "开始首次校准" && label("尚未校准 · 开启时将先进行一次校准"))
        checkLayout()
        toggle(.on)
        precondition(desktop.testCue == ScreenMap.full.first)
        desktop.end()
        click("?")
        click("", tag: 3)
        click("开始校准")
        precondition(onboarding.mode == .main && !validateMenuItem(guide))
        complete()
        precondition(desktop.trackingReady && tracking.state == .on)
        checkLayout()
        toggle(.off)
        desktop.cleanTestCalibration()
        print("PASS tracking UI: recalibrate while on/off, stop, sleep during calibration, memory reuse, reuse after cancellation, no speech")
        NSApp.terminate(nil)
    }
}
#endif

final class WindowTestSpeech {
    var hints:[String]?
    var transcript:((String,Double?,Bool)->Void)?
    var end:((String)->Void)?
    var listening = false, finishes = 0
    var starts = 0
    func begin(){starts += 1;listening = true}
    func stop(){listening = false}
    func finishAudio(){finishes += 1}
}

// Isolate OS side effects. The fixture owns the only window it can modify.
// It never posts an event, activates an application or uses the real pointer.
@MainActor
final class TestDesktopSystem:NSObject,NSTableViewDataSource {
    var canResize = true
    var pointer:CGPoint? = nil
    var cursorWrites = 0, frameWrites = 0, activations = 0
    var replaced = false, denySize = false, ignoredActivation = false
    private var active = false
    private let window:NSWindow
    private let top:CGFloat
    override init(){
        top = NSScreen.screens.first!.frame.maxY
        window = NSWindow(contentRect:CGRect(x:0,y:0,width:240,height:220),styleMask:.borderless,backing:.buffered,defer:false)
        super.init()
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
    }
    let editor = NSTextView(frame:.zero)
    let sessionButton = NSButton()
    private(set) var sessionSelections = 0
    @objc private func selectFixture(){sessionSelections += 1}
    func installControls(in rect:CGRect) {
        place(rect)
        let root = window.contentView!
        editor.isVerticallyResizable = false
        editor.minSize = NSSize(width:0,height:rect.height*0.1)
        editor.frame = CGRect(x:rect.width*0.25,y:rect.height*0.45,width:rect.width*0.5,height:rect.height*0.1)
        root.addSubview(editor)
        sessionButton.title = "模拟会话"
        sessionButton.frame = CGRect(x:rect.width*0.65,y:rect.height*0.20,width:rect.width*0.20,height:rect.height*0.1)
        sessionButton.target = self
        sessionButton.action = #selector(selectFixture)
        root.addSubview(sessionButton)
        window.makeFirstResponder(nil)
    }
    var hasInsertionFocus:Bool {window.firstResponder === editor}
    // Simulate the user's final click only on these two known test controls.
    // Never send any mouse event or activate the app.
    func confirmInFixture() -> Bool {
        guard let pointer,let root = window.contentView else {return false}
        let local = window.convertPoint(fromScreen:CGPoint(x:pointer.x,y:top-pointer.y))
        let hit = root.hitTest(local)
        if hit === editor {return window.makeFirstResponder(editor)}
        if hit === sessionButton {sessionButton.performClick(nil);return true}
        return false
    }
    var supportsControls = false
    private(set) var windowQueries = 0
    var covered = false
    var sidebarFixture = false
#if CHATCHECK
    var sidebarPID:pid_t?
    var checkRows = false
#endif
    func isChatSidebar(_ window:WindowTarget)->Bool {
#if CHATCHECK
        if let sidebarPID {return window.pid == sidebarPID && live.isChatSidebar(window)}
#endif
        return sidebarFixture
    }
    func referenceWindow(at point:CGPoint)->WindowTarget? {
        windowQueries += 1
        if covered {return nil}
#if CHATCHECK
        if let sidebarPID {
            guard let window = live.referenceWindow(at:point),window.pid == sidebarPID else {return nil}
            return window
        }
#endif
#if REFERENCECHECK
        if let pageWindow {return pageWindow}
#endif
        return target(at:point)
    }
    func referenceProbe(_ point:CGPoint,in window:WindowTarget,reply:@escaping (ControlTarget?)->Void) {
#if CHATCHECK
        if let sidebarPID {
            guard window.pid == sidebarPID,checkRows == VoiceAccess.allows(ChatField.id) else {reply(nil);return}
            live.referenceProbe(point,in:window,reply:reply)
            return
        }
#endif
        probe(point,reply:reply)
    }
#if REFERENCECHECK
    var pageHit:((CGPoint)->ControlTarget?)?
    var pageWindow:WindowTarget?
#endif
    var changedBeforePress = false
    let neighbor = NSButton()
    var otherClicks = 0
    @objc private func otherAction(){otherClicks += 1}
    let table = NSTableView()
    func numberOfRows(in tableView:NSTableView)->Int {2}
    func tableView(_ tableView:NSTableView,objectValueFor column:NSTableColumn?,row:Int)->Any? {"模拟条目 \(row+1)"}
    func installAdjacent() {
        let bounds = window.contentView!.bounds
        let column = NSTableColumn(identifier:NSUserInterfaceItemIdentifier("fixture"))
        column.width = 0.23*bounds.width
        table.addTableColumn(column)
        table.frame = CGRect(x:bounds.width*0.05,y:bounds.height*0.59,width:column.width,height:0.16*bounds.height)
        table.headerView = nil
        table.intercellSpacing = .zero
        table.rowHeight = bounds.height*0.08
        table.dataSource = self
        window.contentView!.addSubview(table)
        table.reloadData()
        neighbor.title = "文字按钮"
        neighbor.isBordered = false
        neighbor.frame = sessionButton.frame.offsetBy(dx:0,dy:-sessionButton.frame.height)
        neighbor.target = self
        neighbor.action = #selector(otherAction)
        window.contentView!.addSubview(neighbor)
        editor.string = ""
        window.makeFirstResponder(nil)
    }
    private func fixtureHit(_ point:CGPoint)->ControlTarget? {
        guard supportsControls else {return nil}
#if REFERENCECHECK
        if let pageHit {return pageHit(point)}
#endif
        if table.superview != nil {
            let local = table.convert(window.convertPoint(fromScreen:CGPoint(x:point.x,y:top-point.y)),from:nil)
            let index = table.row(at:local)
            if index >= 0 {
                let frame = convert(window.convertToScreen(table.convert(table.rect(ofRow:index),to:nil)))
                return ControlTarget(owner:4321,object:table,kind:.row,rect:frame,revision:index)
            }
        }
        for (view,kind) in [(editor as NSView,ControlKind.field),(sessionButton,.button),(neighbor,.button)] {
            let frame = convert(window.convertToScreen(view.convert(view.bounds,to:nil)))
            if frame.contains(point) && (view as? NSButton)?.isEnabled != false {
                return ControlTarget(owner:4321,object:view,kind:kind,rect:frame)
            }
        }
        return nil
    }
#if CONTROLTEST
    let live = MacDesktopSystem()
    var testOwner:pid_t = -1
    var expectedID = ""
    var actionsSent = 0
#if CHATCHECK
    var emptyField:ControlTarget?
#endif
    func probe(_ point:CGPoint,reply:@escaping (ControlTarget?)->Void) {
        guard live.isActive(testOwner) else {reply(nil);return}
        live.probe(point) { hit in reply(hit?.owner == self.testOwner ? hit:nil) }
    }
    func recheck(_ point:CGPoint,reply:@escaping (ControlTarget?)->Void) {probe(point,reply:reply)}
    func activateControl(_ item:ControlTarget)->PressResult {
#if CHATCHECK
        guard item.owner == testOwner,live.isActive(testOwner),item.kind == .field,
              actionsSent == 0,item == emptyField,ChatField.safe(item) else {return .refused}
#else
        guard item.owner == testOwner,live.isActive(testOwner),
              MacControl.attribute(item.object as! AXUIElement,kAXIdentifierAttribute) as? String == expectedID,
              expectedID == "probe-0" || expectedID == "probe-field" else {print("FAIL unexpected control");exit(93)}
#endif
        actionsSent += 1
        return live.activateControl(item)
    }
    var delayCheck = false
    func hasCaret(_ item:ControlTarget)->Bool {item.owner == testOwner && live.hasCaret(item)}
#else
    var delayedCaret = false,focusRequests = 0
    func hasCaret(_ item:ControlTarget)->Bool {
        item.object === editor && hasInsertionFocus && editor.selectedRange().length == 0
    }
    func probe(_ point:CGPoint,reply:@escaping (ControlTarget?)->Void) {reply(fixtureHit(point))}
    var delayCheck = false
    func recheck(_ point:CGPoint,reply:@escaping (ControlTarget?)->Void) {
        var hit = fixtureHit(point)
        if changedBeforePress {hit?.revision = 1}
        if delayCheck {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.21) { [hit] in reply(hit) }
        } else {reply(hit)}
    }
    func activateControl(_ item:ControlTarget)->PressResult {
        guard supportsControls else {return .refused}
        if item.object === table && item.kind == .row {
            table.selectRowIndexes(IndexSet(integer:item.revision),byExtendingSelection:false)
            return table.selectedRow == item.revision ? .selected:.uncertain
        }
        if item.object === editor {
            focusRequests += 1
            guard window.makeFirstResponder(editor),hasInsertionFocus,editor.selectedRange().length == 0 else {return .unverified}
            return delayedCaret ? .unverified:.focused
        }
        if item.object === sessionButton {sessionButton.performClick(nil);return .pressed}
        if item.object === neighbor {neighbor.performClick(nil);return .pressed}
        return .refused
    }
#endif
    private func convert(_ r:CGRect)->CGRect {
        CGRect(x:r.minX,y:top-r.maxY,width:r.width,height:r.height)
    }
    var actual:CGRect {convert(window.frame)}
    func place(_ r:CGRect){window.setFrame(convert(r),display:false)}
    func target(at p:CGPoint)->WindowTarget? {
        let description:[String:Any] = [
            kCGWindowLayer as String:NSNumber(value:0),kCGWindowOwnerPID as String:NSNumber(value:replaced ? 4322:4321),
            kCGWindowNumber as String:NSNumber(value:window.windowNumber),
            kCGWindowBounds as String:actual.dictionaryRepresentation,kCGWindowAlpha as String:NSNumber(value:1.0)]
        return WindowTarget.find(p,in:[description])
    }
    func movePointer(_ p:CGPoint)->Bool {cursorWrites += 1;pointer = p;return true}
    func name(_ pid:pid_t)->String? {"测试窗口"}
    func isActive(_ pid:pid_t)->Bool {active}
    func activate(_ pid:pid_t)->Bool {activations += 1;active = !ignoredActivation;return true}
    func handle(for target:WindowTarget)->WindowHandle? {
        WindowHandle(read:{self.actual},write:{ frame in
            self.frameWrites += 1
            self.place(self.denySize ? frame.insetBy(dx:30,dy:30):frame)
            self.denySize = false
            return true
        })
    }
}

@MainActor
extension DesktopSession {
    func exerciseFlow(_ pass:Int) async {
        let io = testSystem, speech = testMic, area = testArea
        let original = area.insetBy(dx:40,dy:40)
        io.place(original)
        io.replaced = false
        io.canResize = true
        func check(_ ok:Bool,_ context:String) {
            if !ok {print("FAIL",pass,context,testMessage);exit(31)}
        }
        func wait(_ ms:Int) async {try? await Task.sleep(for:.milliseconds(ms))}
        func ready() async {
            for _ in 0..<100 where !speech.listening {await wait(10)}
            check(speech.listening,"restart")
        }
        func say(_ text:String,_ time:Double? = nil) async {
            await ready()
            let callback = speech.transcript
            callback?(text,time,true)
            callback?(text,time,true) // duplicate final must be ignored
            if active {await ready()}
        }
        let start = now()
        let cursor = io.cursorWrites
        check(speech.listening,"voice started after calibration")
        if pass == 1 {
            // Look away before the delayed speech callback arrives.
            feed(CGPoint(x:0.28,y:0.45),until:start-0.36)
            feed(CGPoint(x:0.82,y:0.76),until:start)
            speech.transcript?("锁定这里",start-0.36,false)
            await wait(620)
            check(testAim == nil && speech.finishes == 1,"partial must not lock")
            await say("锁定这里",start-0.36)
            guard let aim = testAim else {print("FAIL timed lock",testMessage);exit(32)}
            check(aim.point.x < 0.33 && testMessage.contains("测试窗口"),"onset position and target")
            await say("鼠标过来")
            check(io.cursorWrites == cursor+1 && io.pointer == aim.position(in:testBounds),"cursor readback")
            await say("窗口靠左")
            check(io.actual == WindowTarget.layout(.tileLeft,inside:area),"actual NSWindow tiled")
            await say("铺满窗口")
            check(io.actual == area,"second resize of same target")
            await say("还原窗口")
            check(io.actual == WindowTarget.layout(.tileLeft,inside:area),"real window restored")
            io.ignoredActivation = true
            await say("切换应用")
            check(testMessage.contains("未确认"),"activation ignored")
            io.ignoredActivation = false
            await say("切换应用")
            check(testMessage.contains("已切到") && io.activations == 2,"activation verified")
            print("PASS button -> panel -> nine anchors -> delayed voice lock -> pointer fixture -> native window tile/fill/undo -> activation checks")
        } else if pass == 2 {
            await say("移动鼠标")
            check(io.cursorWrites == cursor && testAim == nil,"no stale lock")
            io.pointer = CGPoint(x:area.midX,y:area.midY)
            await say("锁定鼠标")
            await say("缩小范围")
            await say("向右")
            check(testAim != nil && testAim!.point.x > 0.50,"mouse lock and nudge")
            let writes = io.frameWrites
            io.replaced = true
            await say("鼠标过来")
            await say("窗口靠右")
            await say("切换应用")
            check(io.cursorWrites == cursor && io.frameWrites == writes && io.activations == 2,"replaced target refused")
            io.replaced = false
            io.canResize = false
            await say("窗口靠右")
            check(io.frameWrites == writes && testMessage.contains("权限"),"denied")
            io.canResize = true
            io.denySize = true
            await say("窗口靠右")
            check(io.actual == original && testMessage.contains("已恢复"),"wrong frame rolled back")
            await say("窗口靠右")
            io.place(original)
            await say("还原窗口")
            check(io.actual == original && testMessage.contains("未覆盖"),"manual layout preserved")
            print("PASS relock, move, replaced window, no permission, failed resize rollback, external change preserved")
        } else {
            await say("锁定这里",start-10)
            check(testAim == nil,"stale input")
            await say("不要移动鼠标")
            check(io.cursorWrites == cursor,"negative command")
            speech.transcript?("移动鼠标",nil,false)
            speech.end?("模拟识别中断")
            check(!active && !speech.listening,"voice failure stops capture")
            print("PASS expired look, negation, audio failure, shutdown")
            return
        }
        let late = speech.transcript
        await say("结束注视")
        late?("鼠标过来",nil,true)
        await wait(320)
        check(!active && !speech.listening && testAim == nil && io.cursorWrites == cursor+(pass == 1 ? 1:0),"late callbacks")
    }
}
// Find the hollow ring using only the locally drawn pixels, without
// consulting the target index or the stored marker position.
private func ringCenter(_ image:CGImage?,cyan:Bool = false)->CGPoint? {
    guard let image else {return nil}
    let w = image.width,h = image.height
    var pixels = [UInt8](repeating:0,count:w*h*4)
    return pixels.withUnsafeMutableBytes { bytes -> CGPoint? in
        guard let context = CGContext(data:bytes.baseAddress,width:w,height:h,bitsPerComponent:8,
            bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),
            bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {return nil}
        context.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        var left = w,right = 0,top = h,bottom = 0,count = 0
        for i in stride(from:0,to:bytes.count,by:4) where bytes[i+3] > 200 && bytes[i+2] > 180 {
            let matches = cyan ? (bytes[i] < 85 && bytes[i+1] > 150) : (bytes[i] > 85 && bytes[i+1] < 100)
            guard matches else {continue}
            let x = (i/4)%w,y = (i/4)/w
            left = min(left,x);right = max(right,x);top = min(top,y);bottom = max(bottom,y)
            count += 1
        }
        let x = (left+right)/2,y = (top+bottom)/2
        guard count > 60,right-left > 10,abs((right-left)-(bottom-top)) < 4,
              cyan || bytes[(y*w+x)*4+3] == 0 else {return nil}
        return CGPoint(x:(Double(x)+0.5)/Double(w),y:(Double(y)+0.5)/Double(h))
    }
}

@MainActor
extension Delegate {
    // Only the test process's own transparent overlay. Never request screen
    // access, enumerate other apps' content, or fall back to a display image.
    // Opt in only for an isolated run on a locked desktop. The default
    // suite must still fail if macOS cannot capture the actual window.
    private var renderOnly:Bool {ProcessInfo.processInfo.environment["GAZELAB_RENDER_ONLY"] == "1"}
    private func captureOverlay() async -> CGImage? {
        if renderOnly {return desktop.renderTestOverlay()}
        guard let panel = desktop.testPanel, panel.isVisible, panel.windowNumber > 0 else {return nil}
        // Alpha 0 omits the pixels, and fully off-screen capture fails with
        // -3811. Keep only a single clear edge column on the outermost screen.
        guard panel.alphaValue == 0,let edge = NSScreen.screens.map({$0.frame.maxX}).max() else {return nil}
        let original = panel.frame
        panel.setFrameOrigin(CGPoint(x:edge-1,y:original.minY))
        defer {
            panel.alphaValue = 0
            panel.setFrame(original,display:false)
        }
        guard panel.frame.minX >= edge-1 else {print("SKIP could not isolate overlay");return nil}
        panel.alphaValue = 1
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        // WindowServer can briefly report the previous visibility after
        // orderOut/orderFront. Re-query the very same window on each attempt.
        for delay in [100,200,350] {
            try? await Task.sleep(for:.milliseconds(delay))
            guard panel.isVisible,panel.frame.minX >= edge-1,desktop.testPanel === panel else {return nil}
            do {
                let content = try await SCShareableContent.currentProcess
                guard let own = content.windows.first(where: {
                    $0.owningApplication?.processID == getpid() && $0.windowID == CGWindowID(panel.windowNumber)
                }),own.isOnScreen else {print("RETRY own window not on screen");continue}
                let filter = SCContentFilter(desktopIndependentWindow:own)
                let config = SCStreamConfiguration()
                config.showsCursor = false
                config.ignoreShadowsSingleWindow = true
                config.width = Int(own.frame.width)
                config.height = Int(own.frame.height)
                return try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
            } catch {
                guard (error as NSError).code == -3811 else {print("FAIL own overlay capture",error);return nil}
                print("Window capture not ready",delay)
            }
        }
        return nil
    }
    // Use only pixels from the isolated test overlay. This is a local geometry
    // check, not an answer from Skydive. Composite over light/dark backgrounds
    // at reduced resolution and recover the ring without using tracker state.
    func blueCenter(_ image:CGImage,background:CGFloat,dashed:Bool = false)->CGPoint? {
        let w = image.width/2,h = image.height/2
        var rgba = [UInt8](repeating:0,count:w*h*4)
        return rgba.withUnsafeMutableBytes { bytes -> CGPoint? in
            guard let context = CGContext(data:bytes.baseAddress,width:w,height:h,bitsPerComponent:8,
                bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),
                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {return nil}
            let rect = CGRect(x:0,y:0,width:w,height:h)
            context.setFillColor(gray:background,alpha:1)
            context.fill(rect)
            context.interpolationQuality = .high
            context.draw(image,in:rect)
            var xs = [Int](),ys = [Int]()
            for i in stride(from:0,to:bytes.count,by:4) where bytes[i] < 90 && bytes[i+2] > 180 && bytes[i+1] < 160 {
                xs.append(i/4%w);ys.append(i/4/w)
            }
            guard xs.count > (dashed ? 35:90),let l = xs.min(),let r = xs.max(),let t = ys.min(),let b = ys.max(),
                  abs((r-l)-(b-t)) <= 3 else {return nil}
            let x = (l+r)/2,y = (t+b)/2
            let offset = (y*w+x)*4
            guard abs(Int(bytes[offset])-Int(background*255)) <= 4 else {return nil}
            return CGPoint(x:Double(x)/Double(w),y:Double(y)/Double(h))
        }
    }
    func exerciseFollow() async {
        func check(_ ok:Bool,_ reason:String) {
            if !ok {print("FAIL live cue",reason);exit(60)}
        }
        let io = desktop.testSystem
        let baseline = [io.windowQueries,io.activations,io.cursorWrites,io.frameWrites,desktop.testMic.starts]
        io.covered = true
        io.supportsControls = false
        window.contentView?.layoutSubtreeIfNeeded()
        guard let start = findButton("follow.start"),start.isEnabled,start.title == "开始注视光圈" else {exit(60)}
        var cues = [CGPoint]()
        desktop.testCalibrationStep = { [unowned self] i,p in
            let panel = self.desktop.testPanel
            check(panel?.canBecomeKey == true,"can receive local Space")
            check(self.desktop.testMessage.contains(i < 9 ? "初校":"精校"),"phase label")
            check(self.desktop.handleSpace(repeatKey:true,at:now()),"ignore held key")
            if i == 5 {
                check(!self.applicationShouldHandleReopen(NSApp,hasVisibleWindows:false),"Dock during calibration")
                check(self.desktop.active && self.desktop.testPanel === panel,"same calibration")
            }
            cues.append(p)
            return p
        }
        start.performClick(nil)
        desktop.testCalibrationStep = nil
        check(cues == ScreenMap.full && desktop.testPanel?.canBecomeKey == false,"13 local Space confirmations")
        check(!desktop.handleSpace(repeatKey:false,at:now()),"release Space after calibration")
        print("PASS live cue 9+4 countdowns, held Space blocked, focus eligibility released, Dock at #6")
        check(desktop.testOverlay && desktop.hasTestPanel && !desktop.testMic.listening,"primary entry")
        // Three mock heading positions. Revisit the middle heading after switching.
        let titles = [CGPoint(x:0.30,y:0.22),CGPoint(x:0.30,y:0.50),CGPoint(x:0.30,y:0.78)]
        for chosen in [1,0,2,1] {
            let p = titles[chosen]
            let live = Task { @MainActor in
                while !Task.isCancelled {
                    desktop.feed(p,until:now(),frames:1)
                    try? await Task.sleep(for:.milliseconds(33))
                }
            }
            try? await Task.sleep(for:.milliseconds(170))
            let captured = await captureOverlay()
            live.cancel()
            guard let captured else {print("FAIL live cue capture");exit(60)}
            for background in [CGFloat(0),1] {
                guard let c = blueCenter(captured,background:background) else {print("FAIL blue ring missing");exit(60)}
                let hits = titles.indices.filter {hypot(titles[$0].x-c.x,titles[$0].y-c.y)<0.035}
                check(hits == [chosen],"wrong simulated heading")
            }
            check(desktop.testReference == nil && desktop.testSpokenMark == nil,"no switch to box")
        }
        try? await Task.sleep(for:.milliseconds(210))
        check(desktop.testLivePoint == nil,"stale")
        desktop.feed(titles[1],until:now())
        check(desktop.testLivePoint != nil,"resume")
        let preserved = desktop.testLivePoint,panel = desktop.testPanel
        for visible in [true,false] {
            check(!applicationShouldHandleReopen(NSApp,hasVisibleWindows:visible),"Dock tracking")
            check(desktop.active && desktop.testPanel === panel && desktop.testLivePoint == preserved,"Dock preserved cue")
        }
        // All calibration cues were shown at zero pitch. Inject a gradual
        // pitch change and eye bias; check the rendered pixels, not just state.
        for j in 0...49 {
            try? await Task.sleep(for:.milliseconds(33))
            let u = min(1.0,max(0.0,Double(j-12)/20))
            desktop.testPose.pitch = u*0.12
            desktop.feed(CGPoint(x:0.30,y:0.50+u*0.057),until:now(),frames:1)
        }
        guard let frame = await captureOverlay(),let estimated = blueCenter(frame,background:1,dashed:true) else {
            print("FAIL tilted ring missing");exit(60)
        }
        check(abs(estimated.y-0.50)<0.015,"unseen tilt shifted to another row")
        print("PASS rendered middle heading after unseen tilt, synthetic centre y",estimated.y)
        desktop.testPose.pitch = 0
        try? await Task.sleep(for:.milliseconds(220))
        desktop.feed(titles[1],until:now(),frames:3)
        desktop.testPose.center.x += 28
        desktop.feed(titles[1],until:now(),frames:1)
        check(desktop.testLivePoint == nil,"head motion")
        for _ in 0..<16 {
            try? await Task.sleep(for:.milliseconds(33))
            desktop.feed(titles[1],until:now(),frames:1)
        }
        guard let moved = desktop.testLivePoint,let preserved else {exit(60)}
        check(hypot(moved.x-preserved.x,moved.y-preserved.y)<0.005,"recovery at stable seat, constant eye input")
        desktop.testPose.center.x += 40
        let shifted = CGPoint(x:0.40,y:0.50)
        desktop.feed(shifted,until:now())
        check(desktop.testLivePoint == nil,"unverified large move hidden")
        desktop.recenter()
        let base = now()
        desktop.feed(CGPoint(x:0.6,y:0.5),until:base+0.9,frames:16)
        check(desktop.testLivePoint == nil && desktop.testPanel?.canBecomeKey == true,"no automatic centre fix")
        check(desktop.handleSpace(repeatKey:false,at:base+0.92),"centre Space")
        desktop.testFinishHold(CGPoint(x:0.6,y:0.5))
        for i in 0..<4 {
            try? await Task.sleep(for:.milliseconds(90))
            let shiftedSeat = i%2 == 0
            desktop.testPose.center.x = shiftedSeat ? 708:640
            desktop.feed(shiftedSeat ? shifted:titles[1],until:now())
            guard let centre = desktop.testLivePoint else {print("FAIL seat missing",i);exit(60)}
            check(hypot(centre.x-preserved.x,centre.y-preserved.y)<0.005,"same heading after posture change")
        }
        desktop.end()
        print("PASS Dock, stable seat recovery, large jump hidden, centre Space and same heading across seated offsets")
        desktop.testCalibrationStep = { [unowned self] i,p in
            guard i >= 9 else {return p}
            self.desktop.testPose.center.x = 682
            return CGPoint(x:p.x+0.09,y:p.y-0.06)
        }
        lab.openDesktop?(.followRing)
        desktop.testCalibrationStep = nil
        check(desktop.hasTestPanel,"second posture fit")
        let title = titles[1]
        for f in [1.0,0.5,0.0,1.0] {
            desktop.testPose.center.x = 640+42*f
            let biased = CGPoint(x:title.x+0.09*f,y:title.y-0.06*f)
            for _ in 0..<9 {
                try? await Task.sleep(for:.milliseconds(33))
                desktop.feed(biased,until:now(),frames:1)
            }
            guard let image = await captureOverlay(),let centre = blueCenter(image,background:1) else {
                print("FAIL second seat render",f);exit(60)
            }
            check(abs(centre.y-title.y)<0.015 && abs(centre.x-title.x)<0.015,"middle heading after biased input")
        }
        desktop.testPose.center.x = 640
        desktop.end()
        print("PASS rendered same middle heading after biased second posture, halfway, original and back")
        io.covered = false
        check(baseline == [io.windowQueries,io.activations,io.cursorWrites,io.frameWrites,desktop.testMic.starts],"side effects")
        print("PASS live cue: 4 mock heading positions x 2 backgrounds, half-size hollow blue ring, stale/head clear, no mic or app lookups",renderOnly ? "render only":"macOS own window")
    }
    func exerciseReference() async {
        let io = desktop.testSystem
        let before = [io.activations,io.cursorWrites,io.frameWrites,desktop.testMic.starts,io.sessionSelections,io.otherClicks]
        func check(_ ok:Bool,_ reason:String) {
            if !ok {print("FAIL reference",reason,desktop.testMessage);exit(59)}
        }
        func feed(_ x:Double,_ y:Double,_ count:Int) async {
            for _ in 0..<count {
                desktop.feed(CGPoint(x:x,y:y),until:now(),frames:1)
                try? await Task.sleep(for:.milliseconds(33))
            }
        }
        io.installAdjacent()
        io.supportsControls = true
        window.contentView?.layoutSubtreeIfNeeded()
        lab.openDesktop?(.reference)
        check(desktop.hasTestPanel && desktop.testOverlay && !desktop.testMic.listening,"primary action")
        await feed(0.74,0.75,26)
        guard case .control(let rect) = desktop.testReference else {print("FAIL no control");exit(59)}
        let bounds = desktop.testBounds
        check(rect.contains(CGPoint(x:bounds.midX+0.24*bounds.width,y:bounds.minY+0.75*bounds.height)),"button bounds")
        let live = Task { @MainActor in
            while !Task.isCancelled {
                desktop.feed(CGPoint(x:0.74,y:0.75),until:now(),frames:1)
                try? await Task.sleep(for:.milliseconds(32))
            }
        }
        let captured = await captureOverlay()
        live.cancel()
        guard let pixels = greenBoundsForColor(captured,purple:true) else {print("FAIL no purple pixels");exit(59)}
        check(abs(pixels.midX-(rect.midX-bounds.minX)/bounds.width)<0.008 &&
              abs(pixels.maxY-(rect.maxY-bounds.minY)/bounds.height)<0.012,"purple outline")
        io.covered = true
        await feed(0.74,0.75,1)
        check(desktop.testReference == nil,"covered target invalidated")
        io.covered = false
        await feed(0.74,0.75,15)
        check(desktop.testReference == .control(rect),"same visible window reacquired")
        io.replaced = true
        await feed(0.74,0.75,1)
        check(desktop.testReference == nil,"window replacement invalidated")
        io.replaced = false
        await feed(0.74,0.75,15)
        await feed(0.74,0.85,2)
        check(desktop.testReference == nil,"old box cleared")
        for i in 0..<24 {await feed(0.74,i%2==0 ? 0.75:0.85,1)}
        check(desktop.testReference == nil,"do not mark a moving boundary")
        await feed(0.5,0.5,30)
        guard case .control(let field) = desktop.testReference else {print("FAIL reference field");exit(59)}
        check(field != rect && !io.hasInsertionFocus,"point to field without focusing")
        // Samples are still arriving regularly. The original capture timestamp
        // includes camera analysis time. Do not count that time twice.
        try? await Task.sleep(for:.milliseconds(210))
        for _ in 0..<14 {
            desktop.feed(CGPoint(x:0.5,y:0.5),until:now()-0.089,frames:1)
            try? await Task.sleep(for:.milliseconds(68))
        }
        check(desktop.testReference == .control(field),"steady field with delayed frames")
        print("PASS reference: fixed field through simulated 89ms processing delay")
        desktop.testPose.center.x += 32
        await feed(0.5,0.5,1)
        check(desktop.testReference == nil,"head shift clears")
        await feed(0.5,0.5,23)
        check(desktop.testReference == .control(field),"recover at changed head position")
        desktop.testPose.center.x -= 32
        io.supportsControls = false
        await feed(0.31,0.34,32)
        guard case .area = desktop.testReference else {print("FAIL reference area");exit(59)}
        try? await Task.sleep(for:.milliseconds(250))
        check(desktop.testReference == nil && desktop.testPreview == nil,"signal lost")
        desktop.testPose.center.x += 68
        await feed(0.5,0.5,10)
        check(desktop.testReference == nil && desktop.testPreview == nil,"large movement disarms")
        desktop.recenter()
        await feed(0.54,0.47,71)
        io.supportsControls = true
        await feed(0.54,0.47,21)
        check(desktop.testReference == .control(field),"center update after seat change")
        desktop.testPose.center.x -= 68
        print("PASS moved head: pause, automatic recovery, one-point recenter after large shift")
        check(before == [io.activations,io.cursorWrites,io.frameWrites,desktop.testMic.starts,io.sessionSelections,io.otherClicks] &&
              !desktop.testMic.listening && !io.hasInsertionFocus,"passive only")
        desktop.end()
        print("PASS reference: purple box pixels, adjacent veto, field without focus, area, head and stale clear, no mic or actions")
        lab.openDesktop?(.spokenReference)
        await feed(0.74,0.75,22)
        check(desktop.testReference == .control(rect) && desktop.testSpokenMark == nil,"spoken preview only")
        check(greenBoundsForColor(desktop.renderTestOverlay(),purple:true) == nil,"preview has no purple")
        let word = now()
        await feed(0.5,0.5,21)
        check(desktop.testReference == .control(field),"gaze already moved")
        desktop.testWord(word)
        check(desktop.testSpokenMark == .control(rect),"retain original spoken button after delay")
        let box = greenBoundsForColor(desktop.renderTestOverlay(),purple:true)
        check(abs((box?.midX ?? 0)-(rect.midX-bounds.minX)/bounds.width)<0.008,"render original, not new target")
        let shifted = Task { @MainActor in
            while !Task.isCancelled {
                desktop.feed(CGPoint(x:0.5,y:0.5),until:now(),frames:1)
                try? await Task.sleep(for:.milliseconds(32))
            }
        }
        let delayedInk = greenBoundsForColor(await captureOverlay(),purple:true)
        shifted.cancel()
        check(abs((delayedInk?.midX ?? 0)-(rect.midX-bounds.minX)/bounds.width)<0.008 &&
              abs((delayedInk?.maxY ?? 0)-(rect.maxY-bounds.minY)/bounds.height)<0.012,
              "capture spoken mark at prior button")
        print("PASS spoken purple pixels after gaze shift",renderOnly ? "render only" : "macOS own window")
        io.sessionButton.isEnabled = false
        await feed(0.5,0.5,5)
        check(desktop.testSpokenMark == nil,"old button no longer available")
        io.sessionButton.isEnabled = true
        await feed(0.5,0.5,18)
        desktop.testWord(now())
        check(desktop.testSpokenMark == .control(field) && !io.hasInsertionFocus,"no focus request")
        io.covered = true
        await feed(0.5,0.5,2)
        check(desktop.testSpokenMark == nil,"occlusion cancels a held mark")
        io.covered = false
        io.supportsControls = false
        await feed(0.31,0.34,32)
        desktop.testWord(now())
        guard case .area = desktop.testSpokenMark else {print("FAIL no spoken area");exit(59)}
        await feed(0.62,0.35,8)
        guard case .area = desktop.testSpokenMark else {print("FAIL area moved");exit(59)}
        await feed(0.62,0.35,72)
        check(desktop.testSpokenMark == nil,"expiry on fresh camera frames")
        io.supportsControls = true
        for i in 0..<30 {await feed(0.74,i%2==0 ? 0.75:0.85,1)}
        desktop.testWord(now())
        check(desktop.testSpokenMark == nil,"ambiguous adjacent controls")
        print("PASS spoken delay, rendered old target, disabled control, field, cover, area without control permission, expiry, adjacent veto")
        if let path = ProcessInfo.processInfo.environment["GAZELAB_SYNTHETIC_COMMAND"] {
            await exerciseSpokenAudio(path,rect)
        }
        desktop.end()
        desktop.testWord(now())
        check(desktop.testSpokenMark == nil && before == [io.activations,io.cursorWrites,io.frameWrites,desktop.testMic.starts,io.sessionSelections,io.otherClicks] && !io.hasInsertionFocus,"shutdown and no actions")
    }
    // Optional generated phrase from Tests/spoken-replay.command. No mic or camera.
    private func exerciseSpokenAudio(_ path:String,_ rect:CGRect) async {
        guard #available(macOS 26.0,*),let locale = await LocalCommandSpeech.installed() else {exit(77)}
        var correct = false
        let input = LocalCommandSpeech(locale,onReference:{ word in
            self.desktop.testWord(word)
            correct = self.desktop.testSpokenMark == .control(rect) && self.desktop.testReference != .control(rect)
        })
        defer {input.cancel()}
        do {
            let file = try AVAudioFile(forReading:URL(fileURLWithPath:path))
            try await input.start(format:file.processingFormat,output:{_,_,_ in exit(83)},failed:{exit(84)})
            let start = now()
            while file.framePosition < file.length {
                let dt = Double(file.framePosition)/file.processingFormat.sampleRate
                if start+dt > now() {try await Task.sleep(for:.seconds(start+dt-now()))}
                desktop.feed(dt < 1.65 ? CGPoint(x:0.74,y:0.75) : CGPoint(x:0.5,y:0.5),until:now(),frames:1)
                let b = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:1024)!
                try file.read(into:b)
                guard input.append(b,at:start+dt) else {exit(85)}
            }
        } catch {print("FAIL synthetic input");exit(86)}
        guard correct else {print("FAIL spoken audio to mark");exit(87)}
        print("PASS synthetic Chinese audio -> installed recognizer -> prior button after eye shift -> passive mark")
    }
    func exerciseMarkers() async {
        if renderOnly {print("SKIP macOS capture, testing local overlay rendering only")}
        let io = desktop.testSystem
        let before = [io.activations,io.cursorWrites,io.frameWrites,desktop.testMic.starts]
        func check(_ value:Bool,_ what:String) {
            if !value {print("FAIL marker",what,desktop.testMessage);exit(33)}
        }
        lab.chartMarker = 1
        lab.openDesktop?(.manualMarker)
        try? await Task.sleep(for:.milliseconds(160))
        check(window.isVisible && desktop.testOverlay && lab.chartMarker == nil,"manual overlay")
        let rect = desktop.testBounds
        for (i,key) in [MarkerKey.a,.b,.c,.d].enumerated() {
            desktop.testKey(key)
            guard let point = desktop.testMarker?.point else {print("FAIL missing chart",i);exit(34)}
            check((point.x < 0.5) == (i%2 == 0) && (point.y < 0.5) == (i < 2),"chart position")
            guard let center = ringCenter(desktop.renderTestOverlay()),let selected = desktop.testChart(at:center),
                  selected == i,let button = findButton("chart.\(selected)"),button.isEnabled,button.title == "改为折线图"
                else {print("FAIL chart control",i);exit(40)}
            button.performClick(nil)
            check(lab.edits.bars.indices.filter{!lab.edits.bars[$0]} == [i],"only marked chart changed")
            try? await Task.sleep(for:.milliseconds(60))
            check(button.title == "改为柱状图","control updated")
            button.performClick(nil)
            check(lab.edits.bars.allSatisfy{$0},"all bars restored")
        }
        print("PASS synthetic hotkeys -> rendered purple ring pixels -> chart hit -> native buttons changed and restored only A/B/C/D")
        io.pointer = CGPoint(x:rect.midX,y:rect.midY)
        desktop.testKey(.pin)
        check(desktop.testMarker?.point == CGPoint(x:0.5,y:0.5),"manual pin")
        io.pointer = CGPoint(x:rect.maxX+30,y:rect.midY)
        desktop.testKey(.pin)
        check(desktop.testMarker == nil,"other screen refused")
        desktop.testKey(.quit)
        check(!desktop.active && !desktop.testOverlay,"quit")
        lab.openDesktop?(.gazeMarker)
        check(!window.isVisible && desktop.testOverlay && desktop.hasTestPanel,"gaze panel")
        try? await Task.sleep(for:.milliseconds(300))
        desktop.feed(CGPoint(x:0.36,y:0.73),until:now())
        check(desktop.testMessage.contains("未固定") && desktop.testMarker == nil,"preview status")
        let live = Task { @MainActor in
            while !Task.isCancelled {
                desktop.feed(CGPoint(x:0.36,y:0.73),until:now(),frames:1)
                try? await Task.sleep(for:.milliseconds(30))
            }
        }
        let preview = await captureOverlay()
        live.cancel()
        guard let cyan = ringCenter(preview,cyan:true),let expected = desktop.testPreview?.point else {
            print("FAIL captured cyan preview");exit(44)
        }
        check(hypot(cyan.x-expected.x,cyan.y-expected.y)<0.004 && ringCenter(preview) == nil,"cyan only")
        desktop.feed(CGPoint(x:0.36,y:0.73),until:now(),frames:1)
        desktop.testKey(.pin)
        check(desktop.testReceivedPins == 1 && desktop.testMessage.contains("第 1 次"),"key receipt")
        guard let pin = desktop.testMarker?.point else {print("FAIL gaze pin");exit(35)}
        check(desktop.testMessage.contains("已固定") && desktop.testPreview == nil,"confirmed pin")
        let captured = await captureOverlay()
        guard let purple = ringCenter(captured) else {print("FAIL captured purple pin");exit(45)}
        check(hypot(purple.x-pin.x,purple.y-pin.y)<0.004 && ringCenter(captured,cyan:true) == nil,"purple only")
        print(renderOnly ? "PASS local overlay rendering":"PASS own window capture",captured!.width,captured!.height,"cyan",cyan,"purple",purple)
        check(pin.x < 0.4 && pin.y > 0.69,"continuous position")
        try? await Task.sleep(for:.milliseconds(300))
        desktop.feed(CGPoint(x:0.82,y:0.61),until:now())
        check(desktop.testMarker?.point == pin,"frozen after gaze moves")
        let moved = await captureOverlay()
        check(ringCenter(moved) == purple,"captured pin remains fixed after gaze moves")
        // Capturing & scanning an image is not a continuous camera feed.
        // Start a new fixation after the previous synthetic samples expire.
        try? await Task.sleep(for:.milliseconds(270))
        desktop.feed(CGPoint(x:0.82,y:0.61),until:now())
        desktop.testKey(.pin)
        check((desktop.testMarker?.point.x ?? 0) > 0.75,"new position")
        try? await Task.sleep(for:.milliseconds(300))
        desktop.testKey(.pin)
        check(desktop.testMarker == nil && desktop.testReceivedPins == 3 &&
              desktop.testMessage.contains("第 3 次") && desktop.testMessage.contains("中断"),"stale pin receipt")
        let rejected = await captureOverlay()
        check(rejected != nil && ringCenter(rejected) == nil && ringCenter(rejected,cyan:true) == nil,"no ghost on rejection")
        desktop.feed(CGPoint(x:0.24,y:0.58),until:now())
        desktop.testKey(.pin)
        check(desktop.testMarker != nil,"fresh input")
        guard let painted = ringCenter(desktop.renderTestOverlay()) else {print("FAIL gaze pixels");exit(41)}
        check(painted.x < 0.3 && painted.y > 0.5,"gaze ring location")
        desktop.testKey(.hide)
        check(desktop.testMarker == nil && !desktop.testOverlay,"hide state")
        try? await Task.sleep(for:.milliseconds(60))
        check(desktop.testMarker == nil && !desktop.testOverlay,"hide still active")
        guard let cleared = desktop.renderTestOverlay() else {print("FAIL no cleared image");exit(42)}
        if let center = ringCenter(cleared) {print("FAIL residual ring",center);exit(43)}
        desktop.feed(CGPoint(x:0.24,y:0.58),until:now())
        check(!desktop.testOverlay && desktop.testPreview == nil,"hidden preview must not reappear")
        desktop.testKey(.pin)
        check(desktop.testOverlay && desktop.testMarker != nil,"redisplay after hide")
        let repinned = await captureOverlay()
        check((ringCenter(repinned)?.x ?? 1) < 0.3,"captured new ring after hide")
        print("PASS frozen position, no stale ring, hide and re-pin")
        displaysChanged()
        check(desktop.active && desktop.testMarker != nil,"unchanged display retains pin")
        desktop.screensChanged([])
        desktop.testKey(.pin)
        check(!desktop.active && !desktop.testOverlay && desktop.testMarker == nil,"display change tears down")
        desktop.testConflicts([.pin,.quit])
        lab.openDesktop?(.gazeMarker)
        guard let menu = desktop.testMenu else {exit(46)}
        check(desktop.active && desktop.testMessage.contains("被占用"),"conflict keeps preview alive")
        try? await Task.sleep(for:.milliseconds(320))
        desktop.feed(CGPoint(x:0.64,y:0.33),until:now())
        desktop.testKey(.pin)
        check(desktop.testPreview != nil && desktop.testMarker == nil && desktop.testReceivedPins == 0,"unavailable key")
        try? await Task.sleep(for:.milliseconds(270))
        check(desktop.testPreview == nil && desktop.testMessage.contains("中断"),"stale preview")
        menu.performActionForItem(at:0)
        check(desktop.testMessage.contains("2 秒"),"menu delay")
        for _ in 0..<70 {
            desktop.feed(CGPoint(x:0.64,y:0.33),until:now(),frames:1)
            try? await Task.sleep(for:.milliseconds(32))
        }
        check((desktop.testMarker?.point.x ?? 0)>0.6 && desktop.testMessage.contains("已固定"),"menu pin")
        menu.performActionForItem(at:2)
        check(!desktop.testOverlay,"menu hide")
        menu.performActionForItem(at:3)
        check(desktop.testOverlay && desktop.testPreview != nil && desktop.testMarker == nil,"menu resume")
        let exitIndex = menu.indexOfItem(withTitle:"结束注视，返回 GazeLab")
        precondition(exitIndex >= 0)
        menu.performActionForItem(at:exitIndex)
        check(!desktop.active && desktop.testMenu == nil,"menu exit")
        desktop.testConflicts([])
        print("PASS simulated shortcut conflicts, preview timeout, menu pin after 2s, hide, resume and stop")
        desktop.testBadCalibration = true
        lab.openDesktop?(.gazeMarker)
        check(!desktop.active && !desktop.testOverlay && lab.note.contains("校准不稳"),"gaze calibration failure")
        check(before == [io.activations,io.cursorWrites,io.frameWrites,desktop.testMic.starts] &&
              !lab.listening && !desktop.testMic.listening,"no voice or desktop actions")
        print("PASS manual A-D, pointer, wrong screen, gaze pin/freeze/relock/expiry/hide, display change, zero action or mic starts")
        desktop.testBadCalibration = false
        lab.openDesktop?(.gazeMarker)
        let writes = io.cursorWrites
        io.installControls(in:rect)
        desktop.testKey(.move)
        check(io.cursorWrites == writes && !io.hasInsertionFocus,"move blocked before pin")
        try? await Task.sleep(for:.milliseconds(330))
        desktop.feed(CGPoint(x:0.5,y:0.5),until:now())
        desktop.testKey(.pin)
        check(desktop.testMarker != nil && io.cursorWrites == writes && !io.hasInsertionFocus,"pin does not move/focus")
        io.replaced = true
        desktop.testKey(.move)
        check(io.cursorWrites == writes && desktop.testMessage.contains("窗口已变化"),"replaced window")
        io.replaced = false
        desktop.testKey(.pin)
        desktop.testKey(.move)
        check(io.cursorWrites == writes+1 && !io.hasInsertionFocus && io.editor.string.isEmpty,"move alone")
        check(io.confirmInFixture() && io.hasInsertionFocus,"fixture text focus")
        io.editor.insertText("测试",replacementRange:NSRange(location:0,length:0))
        check(io.editor.string == "测试" && io.editor.selectedRange().location == 2,"test insertion point")
        try? await Task.sleep(for:.milliseconds(330))
        desktop.feed(CGPoint(x:0.75,y:0.75),until:now())
        desktop.testKey(.pin)
        desktop.testMenu?.performActionForItem(at:1)
        check(io.cursorWrites == writes+2 && io.sessionSelections == 0,"button not pressed by move")
        check(io.confirmInFixture() && io.sessionSelections == 1 && io.editor.string == "测试","fixture button only")
        desktop.testKey(.hide)
        desktop.testKey(.move)
        check(io.cursorWrites == writes+2 && io.activations == before[0],"hide revokes move")
        desktop.end()
        print("PASS pin -> explicit pointer fixture -> manual confirmation fixture -> native text focus, insertion + caret 2, native session button once")
        desktop.testBadCalibration = true
        lab.openDesktop?(.standard)
        check(desktop.active && desktop.testMic.listening && !desktop.hasTestPanel,"voice fallback")
        io.pointer = CGPoint(x:rect.midX,y:rect.midY)
        desktop.testMic.transcript?("锁定鼠标",nil,true)
        check(desktop.testAim?.point == CGPoint(x:0.5,y:0.5),"fallback mouse lock")
        desktop.end()
        desktop.testBadCalibration = false
        print("PASS bad calibration: gaze marker stops, standard voice mouse-lock available")
        var buffer:CVPixelBuffer?
        guard CVPixelBufferCreate(nil,1280,720,kCVPixelFormatType_32BGRA,nil,&buffer) == kCVReturnSuccess,
              let buffer,CVPixelBufferLockBaseAddress(buffer,[]) == kCVReturnSuccess else {exit(36)}
        memset(CVPixelBufferGetBaseAddress(buffer),0,CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer,[])
        let plan:TrackingPlan = TrackingPlan.recommended == .modern ? .paired : .classic
        do {
            let frame = try await FaceTracker.analyze(buffer,plan:plan,time:now(),classicFirst:false)
            check(frame.primary.row == nil && frame.reference?.row == nil,"blank frame")
            print("PASS real Vision on blank pixels",plan.rawValue,"no gaze")
        } catch {print("FAIL blank Vision",error);exit(37)}
    }
}
#endif
