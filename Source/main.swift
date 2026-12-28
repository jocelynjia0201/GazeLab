import Cocoa
import SwiftUI
import AVFoundation
import Speech

@MainActor
final class Delegate:NSObject,NSApplicationDelegate,NSWindowDelegate {
    let lab = Lab()
    let desktop = DesktopSession()
    var window:NSWindow!
    var keys:Any?
    func applicationDidFinishLaunching(_ notification: Notification) {
#if DEVICECHECK
        if CommandLine.arguments.contains("--request-test-target") {
            Task { @MainActor in
                let ready = VoiceAccess.allows(VoiceAccess.fixtureID,prompt:true)
                print("target only",ready)
                for _ in 0..<60 {
                    if VoiceAccess.allows(VoiceAccess.fixtureID) {break}
                    try? await Task.sleep(for:.seconds(1))
                }
                print("test target authorized",VoiceAccess.allows(VoiceAccess.fixtureID))
                fflush(stdout)
                NSApp.terminate(nil)
            }
            return
        }
        if CommandLine.arguments.contains("--check-live-input") {
            Task { @MainActor in
                await checkLiveInput()
                fflush(stdout)
                NSApp.terminate(nil)
            }
            return
        }
#endif
#if !WINDOWTEST && !SELFTEST
        if CommandLine.arguments.contains("--check-voice-access") {
            Task { @MainActor in
                var local = false
                if #available(macOS 26.0,*) {local = await LocalCommandSpeech.installed() != nil}
                try? await Task.sleep(for:.milliseconds(750))
                print(Bundle.main.bundleURL.lastPathComponent, VoiceAccess.report(local:local))
                fflush(stdout)
                NSApp.terminate(nil)
            }
            return
        }
        if CommandLine.arguments.contains("--restore-voice-access") {
            Task { @MainActor in
                await VoiceAccess.requestSetup()
                for _ in 0..<120 {
                    if VoiceAccess.scoped || AXIsProcessTrusted() {break}
                    try? await Task.sleep(for:.seconds(1))
                }
                var local = false
                if #available(macOS 26.0,*) {local = await LocalCommandSpeech.installed() != nil}
                print(VoiceAccess.report(local:local))
                fflush(stdout)
                NSApp.terminate(nil)
            }
            return
        }
#endif
        let frame = (NSScreen.screens.first(where: {screen in
            if let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID {return CGDisplayIsBuiltin(id) != 0}
            return false
        }) ?? NSScreen.main)?.visibleFrame ?? NSRect(x:0,y:0,width:1100,height:760)
        window = NSWindow(contentRect: NSRect(x:0,y:0,width:min(1230,frame.width-40),height:min(820,frame.height-65)),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String
        window.title = "GazeLab" + (version.map {" "+$0} ?? "")
        window.delegate = self
        lab.openDesktop = { [weak self] mode in
            guard let self,!self.desktop.active,self.lab.mode == .idle else {return}
            self.lab.stopVoice()
            self.lab.chartMarker = nil
            self.desktop.start(window:self.window,plan:self.lab.plan,mode:mode) { [weak self] message in
                guard let self else {return}
                self.lab.note = message
                self.lab.desktopOpen = self.desktop.active
            }
        }
        NotificationCenter.default.addObserver(self,selector:#selector(displaysChanged),
            name:NSApplication.didChangeScreenParametersNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(displaySleep),
            name:NSWorkspace.screensDidSleepNotification,object:nil)
        window.contentView = NSHostingView(rootView:Dashboard(lab:lab))
        window.setFrameOrigin(CGPoint(x:frame.midX-window.frame.width/2,y:frame.midY-window.frame.height/2))
        let menu = NSMenu(), item = NSMenuItem(), submenu = NSMenu()
        menu.addItem(item);item.submenu = submenu
        submenu.addItem(withTitle:"退出 GazeLab",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let gazeMenu = NSMenu(title:"注视")
        menu.addItem(withTitle:"注视",action:nil,keyEquivalent:"").submenu = gazeMenu
        desktop.addMCPItem(to:gazeMenu)
        NSApp.mainMenu = menu
#if DEVICECHECK
        if CommandLine.arguments.dropFirst().elementsEqual(["--live-sidebar"]) {
            Task { @MainActor in
                await checkLiveSidebar()
                NSApp.terminate(nil)
            }
            return
        }
#endif
        keys = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let self else {return event}
            if self.desktop.active {
                if event.keyCode == 53 {self.desktop.end();return nil}
                if self.desktop.handleCalibrationKey(event) {return nil}
                return event
            }
            guard self.window.isKeyWindow, !event.modifierFlags.contains(.command) else {return event}
            if event.keyCode == 53 {self.lab.stop();return nil}
            if event.keyCode == 6 && self.lab.canEdit && self.lab.voiceCheck == nil {
                if !event.isARepeat {self.lab.act(.undo,nil)}
                return nil
            }
            guard self.lab.mode == .live else {return event}
            if self.lab.voiceCheck != nil || event.isARepeat {return nil}
            let cmd:[UInt16:Intent] = [49:.toggle,1:.select,8:.compare,6:.undo,11:.bar,37:.line]
            if let action = cmd[event.keyCode]{self.lab.act(action,self.lab.target(now()));return nil}
            return event
        }
#if WINDOWTEST
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
#if REFERENCECHECK
        print("reference dashboard ready"); fflush(stdout)
        Task {await self.runReferencePage()}
#elseif CHATCHECK
        Task {await self.checkChat()}
#elseif CONTROLTEST
        Task {await self.runControlTest()}
#else
        DispatchQueue.main.asyncAfter(deadline:.now()+0.2) { self.testTransition(1) }
#endif
#else
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
#endif
    }
#if WINDOWTEST
    private var closingForTest = false
    func findButton(_ identifier:String)->NSButton? {
        func search(_ view:NSView)->NSButton? {
            if let button = view as? NSButton,button.identifier?.rawValue == identifier {return button}
            for child in view.subviews {if let match = search(child) {return match}}
            return nil
        }
        return window.contentView.flatMap(search)
    }
    private func testTransition(_ pass:Int) {
        guard window.isVisible, !desktop.active else {exit(21)}
        print("MAIN",pass)
        window.contentView?.layoutSubtreeIfNeeded()
        guard let button = findButton("desktop.start"),button.isEnabled,!button.isHiddenOrHasHiddenAncestor,
              button.title == "全屏注视与语音",button.bounds.width > 0 else {print("No desktop button");exit(26)}
        button.performClick(nil)
        print("PASS pressed desktop.start")
        Task { @MainActor in
            try? await Task.sleep(for:.milliseconds(480))
            guard self.desktop.active,self.lab.desktopOpen,!self.window.isVisible,self.desktop.hasTestPanel else {exit(22)}
            print("PANEL",pass)
            await self.desktop.exerciseFlow(pass)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.2) {
                guard self.window.isVisible,!self.lab.desktopOpen,!self.desktop.active else {exit(23)}
                print("RETURN",pass)
                if pass < 3 {self.testTransition(pass+1)}
                else {
                    print("PASS three full screen transitions")
                    Task { @MainActor in
                        await self.exerciseMarkers()
                        await self.exerciseFollow()
                        await self.exerciseReference()
                        await self.exerciseVoiceClick()
                        self.closingForTest = true
                        self.window.performClose(nil)
                    }
                }
            }
        }
    }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        if closingForTest && !desktop.active {
            print("PASS explicit main window close requests quit")
            return .terminateNow
        }
        print("UNEXPECTED TERMINATION while desktop active:",desktop.active)
        print(Thread.callStackSymbols.prefix(14).joined(separator:"\n"))
        exit(24)
    }
#endif
    @objc func displaysChanged(){desktop.screensChanged(NSScreen.screens)}
    @objc func displaySleep(){desktop.stop("屏幕已休眠，桌面注视已停止。",show:false);lab.stop()}
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {
        // A Dock click must not stop capture or bring the dashboard over a
        // calibration cue. The status menu and Esc remain explicit stop paths.
        guard !desktop.active else {desktop.focusCalibration();return false}
        window?.makeKeyAndOrderFront(nil)
        return true
    }
    func windowDidMiniaturize(_ notification: Notification){desktop.stop("",show:false);lab.stop()}
    func windowDidMove(_ notification: Notification){if lab.mode == .live || lab.cue != nil {lab.stop();lab.note = "窗口位置已改变，请重新启动并校准。"}}
    func windowWillClose(_ notification: Notification){
        guard let closing = notification.object as? NSWindow,closing === window else {return}
        NSApp.terminate(nil)
    }
    func applicationWillTerminate(_ notification:Notification){desktop.setMCPEnabled(false);desktop.stop("",show:false);lab.stop()}
    // Hiding the host to show a nonactivating panel also schedules AppKit's
    // last-window check. Only an actual close of the host should quit.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {false}
}
MainActor.assumeIsolated {
#if SELFTEST
exercise()
#else
#if WINDOWTEST
guard CGSessionCopyCurrentDictionary() != nil else {print("No graphical login");exit(77)}
#if SIGNEDCONTROLTEST
guard CommandLine.arguments == [CommandLine.arguments[0],"--check-signed-flow"] else {exit(64)}
#endif
#if CHATCHECK
guard CommandLine.arguments.count == 2,
      ["--request-chat","--check-chat","--inspect-chat","--sidebar-geometry","--sidebar-rows"].contains(CommandLine.arguments[1]) else {exit(64)}
#endif
#else
if CommandLine.arguments.contains("--check-voice-access") && CGSessionCopyCurrentDictionary() == nil {
    print("No graphical login");exit(77)
}
#endif
let app = NSApplication.shared
#if TRACKING_ONLY || TRACKING_TEST
let delegate = TrackingDelegate()
#else
let delegate = Delegate()
#endif
#if WINDOWTEST
#if REFERENCECHECK
alarm(12)
app.setActivationPolicy(.regular)
DispatchQueue.main.asyncAfter(deadline:.now()+190) {exit(25)}
#else
app.setActivationPolicy(.accessory)
DispatchQueue.main.asyncAfter(deadline:.now()+85) {exit(25)}
#endif
#elseif DEVICECHECK
app.setActivationPolicy(CommandLine.arguments.contains("--live-sidebar") ? .accessory : .regular)
#else
app.setActivationPolicy(.regular)
#endif
app.delegate = delegate
withExtendedLifetime(delegate) {app.run()}
#endif
}
