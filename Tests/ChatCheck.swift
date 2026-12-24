#if CHATCHECK
import Cocoa

// Opt-in, local only. No keystrokes, clipboard, message reads or button actions.
@MainActor enum ChatField {
    static let id = "com.openai.codex"
    static func front() -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication,app.bundleIdentifier == id,
              app.bundleURL?.path == "/Applications/ChatGPT.app",VoiceAccess.allows(id) else {return nil}
        return app
    }
    static func empty(_ e:AXUIElement)->Bool {
        let count = MacControl.attribute(e,kAXNumberOfCharactersAttribute) as? Int
        if count == 0 {return true}
        // One explicitly approved local check. Never retrieve the full value.
        guard count == 1,front() != nil else {return false}
        var r = CFRange(location:0,length:1),answer:CFTypeRef?
        guard let arg = AXValueCreate(.cfRange,&r),
              AXUIElementCopyParameterizedAttributeValue(e,kAXStringForRangeParameterizedAttribute as CFString,
                    arg,&answer) == .success else {print("single character unavailable");return false}
        let newline = answer as? String == "\n" || answer as? String == "\r"
        print("only newline",newline)
        return newline && (MacControl.attribute(e,kAXNumberOfCharactersAttribute) as? Int) == 1
    }
    static func safe(_ item:ControlTarget)->Bool {
        guard item.owner == front()?.processIdentifier,item.kind == .field else {return false}
        let field = item.object as! AXUIElement
        let root = AXUIElementCreateApplication(item.owner)
        guard let current = MacControl.element(root,kAXFocusedWindowAttribute),
              let host = MacControl.element(field,kAXWindowAttribute),CFEqual(host,current),
              let frame = MacControl.frame(field),frame == item.rect,empty(field) else {return false}
        return true
    }
}
@MainActor extension Delegate {
    // Probe only visible sidebar geometry. No messages, actions or field values.
    func sidebarRows() async -> Bool {
        guard let app = ChatField.front() else {print("SKIP permission or foreground");return false}
        let pid = app.processIdentifier,io = desktop.testSystem
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root,0.14)
        guard let host = MacControl.element(root,kAXFocusedWindowAttribute),
              let frame = MacControl.frame(host),frame.width > 550,frame.height > 300 else {
            print("SKIP focused window unavailable");return false
        }
        io.sidebarPID = pid;io.checkRows = true;io.supportsControls = true
        lab.openDesktop?(.reference)
        defer {desktop.stop("test",show:false)}
        guard desktop.testPanel?.alphaValue == 0 else {return false}
        var rows = [CGRect](),seen = 0
        var pairs = [CGRect:[CGRect]]()
        for y in stride(from:frame.minY+65,to:frame.maxY-60,by:16) {
            let p = CGPoint(x:frame.minX+105,y:y)
            guard let visible = io.referenceWindow(at:p),visible.pid == pid else {continue}
            seen += 1
            let hit:ControlTarget? = await withCheckedContinuation { c in
                io.referenceProbe(p,in:visible) {c.resume(returning:$0)}
            }
            guard let hit,!rows.contains(hit.rect),hit.rect.width >= 74,hit.rect.width < 290,
                  (18...52).contains(hit.rect.height) else {continue}
            rows.append(hit.rect)
            var node:AXUIElement? = (hit.object as! AXUIElement)
            for _ in 0..<5 {
                guard let e = node else {break}
                if MacControl.attribute(e,kAXRoleAttribute) as? String == "AXList",
                   let list = MacControl.frame(e),list.contains(hit.rect),
                   abs(list.height-2*hit.rect.height) < 4 {
                    pairs[list,default:[]].append(hit.rect);break
                }
                node = MacControl.element(e,kAXParentAttribute)
            }
        }
        print("visible probes",seen,"row-sized controls",rows.count)
        let candidates = pairs.values.filter{$0.count == 2 && $0[0].maxY <= $0[1].minY}
        guard candidates.count == 1,let pair = candidates.first else {
            print("SKIP ambiguous two-row lists",candidates.count);return false
        }
        let bounds = desktop.testBounds
        for row in pair {
            let p = CGPoint(x:(row.midX-bounds.minX)/bounds.width,y:(row.midY-bounds.minY)/bounds.height)
            for _ in 0..<32 {
                desktop.feed(p,until:now(),frames:1)
                try? await Task.sleep(for:.milliseconds(34))
            }
            guard case .control(let box) = desktop.testReference,box == row else {
                print("FAIL missing control",desktop.testMessage);return false
            }
        }
        for i in 0..<24 {
            let r = pair[i%2]
            desktop.feed(CGPoint(x:(r.midX-bounds.minX)/bounds.width,y:(r.midY-bounds.minY)/bounds.height),until:now(),frames:1)
            try? await Task.sleep(for:.milliseconds(34))
            if i >= 4,desktop.testReference != nil {print("FAIL split fixation");return false}
        }
        print("PASS two adjacent controls, simulated gaze and split rejection")
        for row in pair {
            var matches = 0
            for i in 0..<52 {
                let dy = [0.0,-26,0,26,0][i%5]
                let p = CGPoint(x:(row.midX+22*sin(Double(i))-bounds.minX)/bounds.width,
                                y:(row.midY+dy-bounds.minY)/bounds.height)
                desktop.feed(p,until:now(),frames:1)
                try? await Task.sleep(for:.milliseconds(34))
                if i >= 5,case .control(let box) = desktop.testReference {
                    guard box == row else {print("FAIL wrong row under jitter");return false}
                    matches += 1
                }
            }
            print("simulated jitter correct box samples",matches,"of 47")
            guard matches >= 6 else {return false}
        }
        print("PASS both rows with simulated jitter, no wrong row after transition")
        return io.actionsSent == 0 && io.cursorWrites == 0 && desktop.testMic.starts == 0
    }
    // Real window hit testing only. No AX content or actions, no activation.
    func sidebarGeometry() async -> Bool {
        let allowed = VoiceAccess.allows(ChatField.id)
        print("ChatGPT controls allowed",allowed)
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier:ChatField.id)
            .first(where:{$0.bundleURL?.path == "/Applications/ChatGPT.app"}),
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]],
              let geometry = windows.first(where: {
                  $0[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier &&
                  $0[kCGWindowLayer as String] as? Int == 0
              })?[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation:geometry),frame.width > 520,frame.height > 350,
              !allowed,lab.openDesktop != nil else {
            print("SKIP requires visible app without row access");return false
        }
        let io = desktop.testSystem
        io.sidebarPID = app.processIdentifier
        io.supportsControls = true
        lab.openDesktop?(.reference)
        defer {desktop.stop("test",show:false)}
        let bounds = desktop.testBounds
        guard desktop.testOverlay,desktop.testPanel?.alphaValue == 0 else {print("SKIP inactive test panel");return false}
        print("window bounds",frame,"display",bounds)
        var positions = [CGPoint]()
        for y in [0.5,0.35,0.7,0.2,0.8] {
            let point = CGPoint(x:frame.minX+116,y:frame.minY+y*frame.height)
            guard bounds.contains(point) else {continue}
            let id = NSWindow.windowNumber(at:CGPoint(x:point.x,y:NSScreen.screens.first!.frame.maxY-point.y),belowWindowWithWindowNumber:0)
            let list = CGWindowListCopyWindowInfo(.optionIncludingWindow,CGWindowID(max(id,0))) as? [[String:Any]]
            print("hit",id,"layer",list?.first?[kCGWindowLayer as String] as? Int ?? -1,
                  "own panel",id == desktop.testPanel?.windowNumber,
                  "expected owner",list?.first?[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier)
            if io.referenceWindow(at:point)?.pid == app.processIdentifier {positions.append(point)}
        }
        guard let point = positions.first else {print("SKIP covered or unreachable");return false}
        let p = CGPoint(x:(point.x-bounds.minX)/bounds.width,y:(point.y-bounds.minY)/bounds.height)
        for i in 0..<40 {
            desktop.testPose.center.x = 640+Double(min(i,30))
            desktop.testPose.yaw = Double(min(i,30))*0.005
            desktop.feed(p,until:now(),frames:1)
            try? await Task.sleep(for:.milliseconds(33))
        }
        guard case .sightline(let line) = desktop.testReference,abs(line.midY-point.y) < 12,
              desktop.testMic.starts == 0,io.actionsSent == 0,io.cursorWrites == 0 else {
            print("FAIL no stable sidebar mark",desktop.testMessage);return false
        }
        print("PASS live window, simulated gaze, no row permission, hidden marker offset",abs(line.midY-point.y),"zero actions")
        return true
    }
    func checkChat() async {
        let mode = CommandLine.arguments[1]
        func finish(_ message:String,_ code:Int32 = 77) -> Never {print(message);fflush(stdout);exit(code)}
        if mode == "--sidebar-geometry" {let ok = await sidebarGeometry();finish("geometry complete",ok ? 0:77)}
        if mode == "--sidebar-rows" {let ok = await sidebarRows();finish("rows complete",ok ? 0:77)}
        func wait(_ ms:Int) async {try? await Task.sleep(for:.milliseconds(ms))}
        if mode == "--request-chat" {
            guard VoiceAccess.scoped else {finish("SKIP no scoped access")}
            if !VoiceAccess.allows(ChatField.id,prompt:true) {
                for _ in 0..<90 where !VoiceAccess.allows(ChatField.id) {await wait(500)}
            }
            finish("ChatGPT permission "+String(VoiceAccess.allows(ChatField.id)),0)
        }
        guard VoiceAccess.allows(ChatField.id) else {finish("SKIP pending ChatGPT")}
        guard let app = ChatField.front() else {finish("SKIP ChatGPT not foreground")}
        let pid = app.processIdentifier
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root,0.16)
        guard let host = MacControl.element(root,kAXFocusedWindowAttribute),let frame = MacControl.frame(host)
        else {finish("SKIP no focused ChatGPT window")}
        // Only test emptiness on a wide text area in the approved window.
        let fields = [kAXTextFieldRole,kAXTextAreaRole,"AXComboBox"]
        var candidates = [AXUIElement]()
        var queue = [host],visited = 0
        let until = now()+4
        while visited < queue.count && queue.count <= 1200 && now() < until {
            let node = queue[visited];visited += 1
            guard let role = MacControl.attribute(node,kAXRoleAttribute) as? String else {continue}
            if fields.contains(role) {
                guard MacControl.attribute(node,kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
                      role == kAXTextAreaRole,let r = MacControl.frame(node),frame.contains(r),
                      r.width > max(180,frame.width*0.25),r.height >= 14 else {continue}
                let count = MacControl.attribute(node,kAXNumberOfCharactersAttribute) as? Int
                print("size",count == nil ? "unknown":count == 0 ? "zero":count == 1 ? "one":"nonempty")
                let isEditor = (MacControl.attribute(node,"AXDOMClassList") as? [String])?.contains("ProseMirror") == true
                print("field",role,"editor",isEditor,"focusable",MacControl.writable(node,kAXFocusedAttribute),
                      "writable",MacControl.writable(node,kAXValueAttribute))
                if isEditor {candidates.append(node)}
                continue
            }
            if [kAXStaticTextRole,kAXButtonRole,"AXLink",kAXImageRole].contains(role) {continue}
            if let children = MacControl.attribute(node,kAXChildrenAttribute) as? [AXUIElement] {
                queue.append(contentsOf:children)
            }
        }
        print("complete",visited == queue.count,"candidates",candidates.count)
        guard mode == "--check-chat",visited == queue.count,candidates.count == 1,let field = candidates.first,
              let r = MacControl.frame(field),ChatField.front()?.processIdentifier == pid,
              ChatField.empty(field) else {finish("NO ACTION")}
        let p = CGPoint(x:r.midX,y:r.midY)
        let io = desktop.testSystem
        io.testOwner = pid
        io.supportsControls = io.live.supportsControls
        let hit = await withCheckedContinuation { reply in io.live.probe(p) {reply.resume(returning:$0)} }
        guard let hit,hit.owner == pid,hit.kind == .field,CFEqual(hit.object,field),ChatField.safe(hit),
              #available(macOS 26.0,*),let zh = await LocalCommandSpeech.installed() else {finish("SKIP cannot confirm field")}
        io.emptyField = hit
        let wasFocused = MacControl.attribute(field,kAXFocusedAttribute) as? Bool == true
        print("before focused",wasFocused)
        lab.openDesktop?(.voiceClick)
        let bounds = desktop.testBounds
        guard bounds.contains(r) else {finish("SKIP different screen")}
        let look = CGPoint(x:(p.x-bounds.minX)/bounds.width,y:(p.y-bounds.minY)/bounds.height)
        desktop.testPanel?.alphaValue = 1
        let feed = Task { @MainActor in
            while !Task.isCancelled {
                self.desktop.feed(look,until:now(),frames:1)
                try? await Task.sleep(for:.milliseconds(33))
            }
        }
        for _ in 0..<60 where !desktop.testGreen {await wait(35)}
        await wait(100)
        guard desktop.testGreen,let box = desktop.testBox,box.contains(look),
              let outline = try? await captureGreen(),abs(outline.minX-box.minX)<0.004,
              abs(outline.maxX-box.maxX)<0.004,abs(outline.minY-box.minY)<0.004,
              abs(outline.maxY-box.maxY)<0.004 else {finish("SKIP no matching green box")}
        print("PASS own green outline")
        let audio = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(".build/integration/phrase.caf")
        let heard = try? await replayClick(audio,zh)
        feed.cancel()
        await wait(1550)
        guard heard == true,io.actionsSent == 1,desktop.inputPaused,!desktop.testMic.listening,
              ChatField.safe(hit),let focused = MacControl.element(root,kAXFocusedUIElementAttribute),
              CFEqual(focused,field),let selected = MacControl.attribute(field,kAXSelectedTextRangeAttribute),
              CFGetTypeID(selected) == AXValueGetTypeID() else {finish("FAIL "+desktop.testMessage)}
        var caret = CFRange()
        guard AXValueGetValue(selected as! AXValue,.cfRange,&caret),caret.location == 0,caret.length == 0
        else {finish("FAIL insertion point")}
        finish("PASS ChatGPT focus preserved, empty, caret 0, GazeLab paused",0)
    }
}
#endif
