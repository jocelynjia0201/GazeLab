#if REFERENCECHECK
import Cocoa
import ScreenCaptureKit
private let sidebar = CommandLine.arguments.contains("--sidebar") || CommandLine.arguments.contains("--sidebar-scoped")
private let withoutRows = CommandLine.arguments.contains("--sidebar")
private let spokenPage = CommandLine.arguments.contains("--spoken-page")
private let followPage = CommandLine.arguments.contains("--follow-page")
private let pageNonce = String(Int.random(in:1000...9999))
// Paint this control readout directly into the page, with no accessibility
// label. It distinguishes seeing the page from seeing the separate overlay.
private final class PageSerial:NSView {
    override func draw(_ dirtyRect:NSRect) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        ("页码 " + pageNonce as NSString).draw(in:bounds,withAttributes:[
            .font:NSFont.boldSystemFont(ofSize:25),.foregroundColor:NSColor.black,.paragraphStyle:style])
    }
}
private final class VerificationWindow:NSWindow {
    override var canBecomeMain:Bool {true}
    override var canBecomeKey:Bool {true}
}
// Keep native mouse and accessibility actions. Draw the same high-contrast
// label on every candidate independent of appearance and activation state.
private final class PlanetButton:NSButton {
    override func draw(_ dirtyRect:NSRect) {
        if sidebar {
            (isHighlighted ? NSColor.lightGray : NSColor(white:0.95,alpha:1)).setFill()
            bounds.fill()
            (title as NSString).draw(at:CGPoint(x:28,y:5),withAttributes:[
                .font:NSFont.systemFont(ofSize:14),.foregroundColor:NSColor.darkGray])
            return
        }
        let path = NSBezierPath(roundedRect:bounds.insetBy(dx:2,dy:2),xRadius:8,yRadius:8)
        (isHighlighted ? NSColor.lightGray : NSColor(white:0.94,alpha:1)).setFill()
        path.fill()
        NSColor.darkGray.setStroke()
        path.lineWidth = 2
        path.stroke()
        let text = NSAttributedString(string:title,attributes:[
            .font:NSFont.boldSystemFont(ofSize:32),.foregroundColor:NSColor.black])
        let size = text.size()
        text.draw(at:CGPoint(x:bounds.midX-size.width/2,y:bounds.midY-size.height/2))
    }
}
// Synthetic gaze. Only our own overlay is captured. No audio or synthetic clicks.
// The blind test succeeds only if an independent actor presses one native
// button. No target hint appears in titles, button styling or accessibility.
@MainActor private final class Page:NSObject {
    let window:NSWindow
    let area:CGRect
    let cover:NSWindow
    func isolated() -> Bool {
        // Inspect stacking only. Do not log titles, paths or other window data.
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] else {return false}
        for info in windows {
            if info[kCGWindowNumber as String] as? Int == window.windowNumber {return true}
            guard let owner = info[kCGWindowOwnerPID as String] as? pid_t,owner != getpid(),
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation:bounds),rect.width > 8,rect.height > 8,
                  rect.maxY > 42,(info[kCGWindowAlpha as String] as? Double ?? 1)>0 else {continue}
            guard let app = NSRunningApplication(processIdentifier:owner) else {continue}
            if app.bundleIdentifier == "com.openai.sky.CUAService",rect.minY == 0,rect.height <= 126,rect.width <= 126 {continue}
            if ["com.openai.sky.dive","com.openai.sky.dive.agent","com.apple.dock","com.apple.WindowManager","com.apple.WindowServer"].contains(app.bundleIdentifier ?? "") {continue}
            return false
        }
        return false
    }
    let buttons:[NSButton]
    let chosen = sidebar ? Int.random(in:1...6) : Int.random(in:0..<6)
    private(set) var hits = [Int]()
    private(set) var marked = false
    private(set) var matchedVisibleReference = false
    private(set) var skydiveEvent = false
    private(set) var triggered:Double?
    private(set) var sawCode = false
    private(set) var attempts = 0
    @objc private func trigger(_ button:NSButton) {
        attempts += 1
        print("start event",attempts,now());fflush(stdout)
        guard triggered == nil else {return}
        guard isolated() else {
            receipt.stringValue = "未启动 · 验证页被遮挡"
            print("start blocked, page not isolated");fflush(stdout)
            return
        }
        receipt.stringValue = "已开始 · 请留意紫色标记"
        triggered = now()
        button.isEnabled = false
        print("started synthetic speech timeline",now());fflush(stdout)
    }
    func setMark(_ visible:Bool) {
        if !visible && hits.isEmpty {identified = false;clearAt = nil}
        marked = visible
    }
    private let receipt = NSTextField(labelWithString:"")
    private let answer = NSTextField()
    private var lastReport = ""
    private var clearAt:Double?
    private(set) var identified = false
    func checkAnswer() {
        // Do not save arbitrary text, even if unrelated input reaches the page.
        let s = answer.stringValue
        let names = buttons.map(\.title).filter {s.contains($0)}
        let digits = String(s.replacingOccurrences(of:pageNonce,with:"").filter(\.isNumber))
        let verdict = s.isEmpty ? "empty" : names.count == 1 ? names[0] :
            (s == "看不清" || s == "无框" ? "no mark" : "other")
        let code = !referenceNonce.isEmpty && digits == referenceNonce
        let correct = names == [buttons[chosen].title] && (code || (referenceNonce.isEmpty && s.trimmingCharacters(in:.whitespacesAndNewlines) == buttons[chosen].title))
        if spokenPage && triggered != nil && correct {sawCode = true}
        if correct && marked && hits.isEmpty {
            if let clearAt,now() >= clearAt {
                identified = true
                self.clearAt = nil
                answer.currentEditor()?.string = ""
                answer.stringValue = ""
                window.makeFirstResponder(nil)
                print("verified answer cleared",now());fflush(stdout)
                return
            }
            if clearAt == nil {clearAt = now()+1.2}
        } else {clearAt = nil}
        let missing = s.filter { $0 == "无" }.count
        let report = "\(verdict) page=\(s.contains(pageNonce)) nonce=\(code) match=\(correct) missing=\(missing) digitCount=\(digits.count)"
        if report != lastReport {
            lastReport = report
            print("REPORT",report,"visible",marked,"at",now())
            fflush(stdout)
        }
    }
    init(screen:NSScreen) {
        area = screen.frame
        cover = NSWindow(contentRect:screen.frame,styleMask:.borderless,backing:.buffered,defer:false)
        window = VerificationWindow(contentRect:screen.visibleFrame.insetBy(dx:8,dy:32),styleMask:[.titled],backing:.buffered,defer:false)
        let names = sidebar ? ["海边散步","冬日暖阳","森林漫步","湖畔露营","城市夜景","山间小路","周末旅行","风筝节日"] : ["木星","火星","金星","水星","土星","海王星"]
        buttons = names.shuffled().map{PlanetButton(title:$0,target:nil,action:nil)}
        super.init()
        cover.backgroundColor = .white
        cover.isReleasedWhenClosed = false
        cover.collectionBehavior = [.canJoinAllSpaces,.stationary]
        cover.setFrame(area,display:true)
        cover.orderFrontRegardless()
        window.level = .normal
        window.title = "GazeLab 验证页"
        window.setAccessibilityTitle(window.title)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .white
        window.hasShadow = false
        window.setFrame(screen.visibleFrame.insetBy(dx:8,dy:8),display:true)
        let v = window.contentView!
        if spokenPage {
            let b = NSButton(title:"开始演示",target:self,action:#selector(trigger(_:)))
            b.frame = NSRect(x:area.width/2-85,y:area.height*0.67,width:170,height:42)
            b.controlSize = .large
            v.addSubview(b)
        }
        let title = NSTextField(labelWithString:"GazeLab 验证页")
        title.font = .systemFont(ofSize:31,weight:.bold)
        title.textColor = .black
        title.alignment = .center
        title.frame = NSRect(x:0,y:area.height*0.75,width:area.width,height:55)
        v.addSubview(title)
        let serial = PageSerial(frame:NSRect(x:0,y:area.height*0.75-35,width:area.width,height:36))
        serial.setAccessibilityHidden(true)
        v.addSubview(serial)
        for (i,b) in buttons.enumerated() {
            let x = area.width*(0.25+Double(i%3)*0.25),y = area.height*(i<3 ? 0.58:0.35)
            let w = min(224,area.width*0.18)
            b.frame = NSRect(x:x-w/2,y:y-42,width:w,height:84)
            if sidebar {
                b.frame = NSRect(x:5,y:floor(v.bounds.height*0.56)+90-31*Double(i),width:225,height:30)
            }
            b.setAccessibilityLabel(b.title)
            b.font = .systemFont(ofSize:22,weight:.semibold)
            b.target = self;b.action = #selector(press(_:))
            v.addSubview(b)
        }
        receipt.alignment = .center
        receipt.textColor = .darkGray
        receipt.font = .systemFont(ofSize:18,weight:.medium)
        receipt.frame = NSRect(x:0,y:area.height*0.06,width:area.width,height:36)
        v.addSubview(receipt)
        answer.placeholderString = "验证答案"
        answer.setAccessibilityLabel("验证答案")
        answer.font = .systemFont(ofSize:20)
        answer.frame = NSRect(x:area.width/2-145,y:area.height*0.15,width:290,height:38)
        answer.alignment = .center
        answer.isAutomaticTextCompletionEnabled = false
        v.addSubview(answer)
        NSApp.activate(ignoringOtherApps:true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(answer)
    }
    @objc func press(_ b:NSButton) {
        guard let i=buttons.firstIndex(of:b) else {return}
        hits.append(i)
        receipt.stringValue = "已收到 \(hits.count) 次操作 · \(b.title)"
        matchedVisibleReference = marked && identified && i==chosen
        var source = "unknown"
        if let event=NSApp.currentEvent?.cgEvent,
           let pid=pid_t(exactly:event.getIntegerValueField(.eventSourceUnixProcessID)),pid>0,
           let id=NSRunningApplication(processIdentifier:pid)?.bundleIdentifier,
           ["com.openai.sky.dive","com.openai.sky.dive.agent"].contains(id) {source = "Skydive"}
        skydiveEvent = source == "Skydive"
        print("native action",i,b.title,"count",hits.count,"matches",i==chosen,"visible",marked,"source",source,"at",ProcessInfo.processInfo.systemUptime)
        fflush(stdout)
    }
    func bounds(_ b:NSButton)->CGRect {
        let r = window.convertToScreen(b.convert(b.bounds,to:nil))
        return CGRect(x:r.minX,y:area.maxY-r.maxY,width:r.width,height:r.height)
    }
    func hit(_ p:CGPoint)->ControlTarget? {
        let button = buttons.first{bounds($0).contains(p)}
        guard let button else {return nil}
        return ControlTarget(owner:getpid(),object:button,kind:.button,rect:bounds(button))
    }
}

@MainActor extension Delegate {
    func runReferencePage() async {
        guard CommandLine.arguments.count == 2,["--follow-page","--spoken-page","--reference-page","--reference-plain","--sidebar","--sidebar-scoped"].contains(CommandLine.arguments[1]),
              NSScreen.screens.count==1,let screen = NSScreen.screens.first,
              screen.frame.width>=860,screen.frame.height>=600,
              lab.openDesktop != nil else {print("SKIP display");exit(77)}
        print("building page");fflush(stdout)
        let page = Page(screen:screen)
        print("page constructed");fflush(stdout)
        let original = page.window.frame
        let io = desktop.testSystem
        io.supportsControls = !withoutRows && !followPage
        io.sidebarFixture = sidebar
        io.pageWindow = WindowTarget(pid:getpid(),id:CGWindowID(page.window.windowNumber),frame:CGRect(x:original.minX,y:screen.frame.maxY-original.maxY,width:original.width,height:original.height))
        io.pageHit = { [weak page] p in page?.hit(p) }
        let rect = page.bounds(page.buttons[page.chosen])
        if followPage {lab.openDesktop?(.followRing)}
        else if spokenPage {lab.openDesktop?(.spokenReference)}
        else {lab.openDesktop?(.reference)}
        guard desktop.hasTestPanel,desktop.testOverlay,let panel=desktop.testPanel else {exit(72)}
        panel.alphaValue = 1
        let p=CGPoint(x:rect.midX/screen.frame.width,y:rect.midY/screen.frame.height)
        let done = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("finish-page")
        let deadline = now()+175
        print("sidebar",sidebar,"no row access",withoutRows,"height",rect.height)
        if !spokenPage && !followPage {print("EXPECTED",page.buttons[page.chosen].title,referenceNonce,"page",pageNonce)}
        else {alarm(0)}
        var captureStarted = false
        var ringCaptured = false
        var sentWord = false
        var announced = false
        var frame = 0
        var previousCover:Bool?
        while desktop.active && now()<deadline && !FileManager.default.fileExists(atPath:done.path) {
            guard page.cover.isVisible,page.cover.frame == screen.frame,page.window.isVisible,page.window.frame == original,
                  NSScreen.screens.count==1,desktop.testMic.starts==0,io.cursorWrites==0,
                  io.activations==0,io.frameWrites==0 else {print("STOP changed page");exit(75)}
            var look = p
            if sidebar || spokenPage || followPage {
                frame += 1
                if frame%15 == 0 {
                    let safe = page.isolated()
                    if safe != previousCover {print("test foreground isolated",safe);fflush(stdout)}
                    previousCover = safe
                }
            }
            if sidebar {
                let progress = min(1,Double(frame)/24)
                desktop.testPose.center.x = 640+30*progress
                desktop.testPose.yaw = 0.15*progress
                look.x += 0.009*cos(Double(frame))
                look.y += (frame%17 == 0 ? 17:6*sin(Double(frame)*1.3))/screen.frame.height
            }
            if spokenPage {
                let elapsed = page.triggered.map{now()-$0} ?? -1
                if elapsed < 0 || elapsed >= 1.25 {look = CGPoint(x:0.13,y:0.18)}
                if let began = page.triggered,elapsed >= 1.85,!sentWord {
                    sentWord = true
                    desktop.testWord(began+1.05)
                }
            }
            desktop.feed(look,until:now(),frames:1)
            let marked:Bool
            if followPage {
                // No start click or short reveal window. Readback is separate
                // from any actions, and cannot identify who supplied an answer.
                marked = previousCover == true && desktop.testLivePoint.map {
                    rect.contains(CGPoint(x:$0.x*screen.frame.width,y:$0.y*screen.frame.height))
                } == true
            } else if spokenPage {
                marked = desktop.testSpokenMark == .control(rect)
            } else if withoutRows,case .sightline(let line) = desktop.testReference {
                marked = abs(line.midY-rect.midY)<12 && page.buttons.filter{page.bounds($0).contains(CGPoint(x:line.midX,y:line.midY))}.count == 1
            } else {marked = !withoutRows && desktop.testReference == .control(rect)}
            page.setMark(marked)
            page.checkAnswer()
            if marked && !captureStarted {
                captureStarted = true
                Task { @MainActor in
                    try? await Task.sleep(for:.milliseconds(300))
                    // Only our transparent overlay, never the desktop.
                    guard let own = try? await SCShareableContent.currentProcess.windows.first(where:{
                        $0.windowID == CGWindowID(panel.windowNumber) && $0.owningApplication?.processID == getpid()
                    }) else {print("overlay unavailable");return}
                    let config = SCStreamConfiguration()
                    let divisor:CGFloat = followPage ? 1:2
                    config.width = Int(own.frame.width/divisor)
                    config.height = Int(own.frame.height/divisor)
                    config.showsCursor = false
                    config.ignoreShadowsSingleWindow = true
                    let image = try? await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(desktopIndependentWindow:own),configuration:config)
                    if followPage {
                        if let image,let center = self.blueCenter(image,background:1) {
                            ringCaptured = hypot(center.x-p.x,center.y-p.y) < 0.035 && page.isolated()
                        }
                        print("local ring capture aligned",ringCaptured);fflush(stdout)
                        return
                    }
                    let ink = greenBoundsForColor(image,purple:true)
                    let aligned = ink.map { box in
                        if sidebar {return abs(box.midY-p.y)*screen.frame.height < 12 && abs(box.minX-rect.minX/screen.frame.width)<0.02}
                        return abs(box.midX-p.x)<0.01 && abs(box.maxY-rect.maxY/screen.frame.height)<0.02
                    } ?? false
                    print("own overlay half-resolution purple outline aligned",aligned)
                    fflush(stdout)
                }
            }
            if announced != marked {
                if marked { alarm(0) }
                announced = marked
                if followPage {print("live ring candidate",marked,"at",now())}
                else {print(marked ? "READY purple reference":"WAITING",page.chosen,"page",page.window.windowNumber,"overlay",panel.windowNumber,"at",now(),"status",desktop.testMessage)}
                fflush(stdout)
            }
            try? await Task.sleep(for:.milliseconds(32))
        }
        let timedOut = now()>=deadline
        if followPage {
            print("local ring capture",ringCaptured,"name matched",page.identified,"independent source not verified")
            exit(ringCaptured && page.identified && page.hits.isEmpty ? 0:1)
        }
        if spokenPage {
            print("start events",page.attempts,"started",page.triggered != nil,"word",sentWord,
                  "mark",captureStarted,"code and name",page.sawCode)
        }
        let matched = page.hits == [page.chosen] && (spokenPage ? page.sawCode && captureStarted : page.matchedVisibleReference) && page.skydiveEvent
        // Require the answer first and the author of the actual event second.
        print("RESULT matched",matched,"expected",page.chosen,"observed",page.hits,"mic",desktop.testMic.starts,"pointer",io.cursorWrites,"timeout",timedOut)
        fflush(stdout)
        exit(timedOut ? 25 : (matched ? 0:1))
    }
}
#endif
