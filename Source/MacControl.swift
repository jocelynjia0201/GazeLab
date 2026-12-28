import Cocoa
import ApplicationServices

// Accessibility is only used with existing permission. Never post mouse or
// keyboard events at an estimated coordinate. Never read field contents.
enum MacControl {
    static func attribute(_ element:AXUIElement,_ key:String)->CFTypeRef? {
        var value:CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,key as CFString,&value) == .success else {return nil}
        return value
    }
    static func element(_ parent:AXUIElement,_ key:String)->AXUIElement? {
        guard let value = attribute(parent,key),CFGetTypeID(value) == AXUIElementGetTypeID() else {return nil}
        return (value as! AXUIElement)
    }
    static func frame(_ e:AXUIElement)->CGRect? {
        var p = CGPoint.zero,s = CGSize.zero
        guard let position = attribute(e,kAXPositionAttribute),let size = attribute(e,kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(),CFGetTypeID(size) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue,.cgPoint,&p),AXValueGetValue(size as! AXValue,.cgSize,&s),
              p.x.isFinite,p.y.isFinite,s.width.isFinite,s.height.isFinite,s.width>0,s.height>0 else {return nil}
        return CGRect(origin:p,size:s)
    }
    static func writable(_ e:AXUIElement,_ key:String)->Bool {
        var flag:DarwinBoolean = false
        return AXUIElementIsAttributeSettable(e,key as CFString,&flag) == .success && flag.boolValue
    }
    static func pressable(_ e:AXUIElement)->Bool {
        var names:CFArray?
        return AXUIElementCopyActionNames(e,&names) == .success &&
               (names as? [String])?.contains(kAXPressAction) == true
    }
    // Do not search behind another app, popover, menu, or floating panel.
    // Require a single ordinary front window with matching AX geometry.
    @MainActor static func visibleWindow(_ point:CGPoint,owner:pid_t? = nil)->WindowTarget? {
        guard let top = NSScreen.screens.first?.frame.maxY else {return nil}
        // AppKit applies mouse-down rules, including click-through overlays.
        let pos = CGPoint(x:point.x,y:top-point.y)
        let number = NSWindow.windowNumber(at:pos,belowWindowWithWindowNumber:0)
        guard let id = CGWindowID(exactly:number),id != 0,
              let list = CGWindowListCopyWindowInfo(.optionIncludingWindow,id) as? [[String:Any]],
              let window = WindowTarget.find(point,in:list),owner == nil || window.pid == owner,window.id == id else {return nil}
        return window
    }
    // Some apps return only AXApplication or notImplemented for hit testing.
    // Never choose "nearest". Unknown geometry or two overlapping children veto.
    private static func child(at point:CGPoint,owner:pid_t,visible:CGRect)->AXUIElement? {
        let app = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(app,0.06)
        guard let windows = attribute(app,kAXWindowsAttribute) as? [AXUIElement] else {return nil}
        let matches = windows.filter {frame($0) == visible}
        guard matches.count == 1,let window = matches.first,
              attribute(window,kAXMinimizedAttribute) as? Bool != true else {return nil}
        var node = window, budget = 100
        let until = ProcessInfo.processInfo.systemUptime + 0.11
        for _ in 0..<10 {
            guard let role = attribute(node,kAXRoleAttribute) as? String,
                  attribute(node,kAXEnabledAttribute) as? Bool != false,
                  attribute(node,kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else {return nil}
            if [kAXButtonRole,kAXRadioButtonRole,kAXCheckBoxRole,kAXPopUpButtonRole,
                kAXTextFieldRole,kAXTextAreaRole,kAXComboBoxRole,"AXLink",kAXStaticTextRole].contains(role) {return node}
            var count:CFIndex = 0
            guard AXUIElementGetAttributeValueCount(node,kAXChildrenAttribute as CFString,&count) == .success,
                  count <= budget else {return nil}
            if count == 0 {return node}
            budget -= count
            guard let children = attribute(node,kAXChildrenAttribute) as? [AXUIElement],
                  children.count == count else {return nil}
            var next:AXUIElement?
            for child in children {
                guard ProcessInfo.processInfo.systemUptime < until,let rect = frame(child) else {return nil}
                if rect.contains(point) {
                    guard next == nil else {return nil}
                    next = child
                }
            }
            guard let next else {return node}
            node = next
        }
        return nil
    }
    fileprivate static func at(_ point:CGPoint,owner:pid_t,visible:CGRect,sidebarOutline:Bool = false)->ControlTarget? {
        guard owner > 0,owner != getpid() else {return nil}
        var current:AXUIElement?
        let application = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(application,0.07)
        let result = AXUIElementCopyElementAtPosition(application,Float(point.x),Float(point.y),&current)
        if result == .success,let hit = current {
            var pid:pid_t = 0
            guard AXUIElementGetPid(hit,&pid) == .success,pid == owner,
                  let role = attribute(hit,kAXRoleAttribute) as? String else {return nil}
            if role == kAXWindowRole || role == kAXApplicationRole {current = child(at:point,owner:owner,visible:visible)}
        } else if result == .notImplemented {
            current = child(at:point,owner:owner,visible:visible)
        } else {return nil}
        for _ in 0..<6 {
            var pid:pid_t = 0
            guard let e = current,AXUIElementGetPid(e,&pid) == .success,pid == owner else {return nil}
            AXUIElementSetMessagingTimeout(e,0.06)
            guard let role = attribute(e,kAXRoleAttribute) as? String,
                  role != kAXWindowRole,role != kAXApplicationRole,
                  attribute(e,kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
                  attribute(e,kAXEnabledAttribute) as? Bool != false else {return nil}
            var kind:ControlKind?
            var outlineOnly = false
            switch role {
            case kAXTextFieldRole,kAXTextAreaRole,kAXComboBoxRole:
                guard writable(e,kAXFocusedAttribute),writable(e,kAXValueAttribute) else {return nil}
                kind = .field
            case kAXButtonRole,kAXRadioButtonRole,kAXCheckBoxRole,kAXPopUpButtonRole:
                if !pressable(e) {
                    // Some Codex rows expose AXButton geometry but no AXPress.
                    // Use their bounds exclusively for the passive overlay.
                    guard sidebarOutline,role == kAXButtonRole,let r = frame(e),
                          (74...280).contains(r.width),(18...52).contains(r.height),
                          r.maxX-visible.minX <= min(300,visible.width*0.48) else {return nil}
                    outlineOnly = true
                }
                kind = .button
            case "AXLink":
                guard pressable(e) else {return nil}
                kind = .link
            case kAXRowRole,kAXCellRole,"AXListItem":
                if pressable(e) || (role != kAXCellRole && writable(e,kAXSelectedAttribute)) {kind = .row}
            case kAXStaticTextRole,kAXGroupRole:
                if pressable(e) {kind = .button}
            default:break
            }
            if let kind {
                guard let rect = frame(e),rect.contains(point),
                      let window = element(e,kAXWindowAttribute),
                      let bounds = frame(window),bounds == visible,bounds.contains(rect) else {return nil}
                // Keep only a session-local fingerprint of identity attributes.
                var signature = Hasher()
                signature.combine(CFHash(window));signature.combine(role)
                signature.combine(attribute(e,kAXIdentifierAttribute) as? String)
                if kind != .field {signature.combine(attribute(e,kAXTitleAttribute) as? String)}
                return ControlTarget(owner:owner,object:e,kind:kind,rect:rect,revision:signature.finalize(),outlineOnly:outlineOnly)
            }
            current = element(e,kAXParentAttribute)
        }
        return nil
    }
    fileprivate static func hasCaret(_ item:ControlTarget)->Bool {
        guard item.kind == .field,CFGetTypeID(item.object) == AXUIElementGetTypeID() else {return false}
        let e = item.object as! AXUIElement
        let app = AXUIElementCreateApplication(item.owner)
        AXUIElementSetMessagingTimeout(app,0.08)
        guard let focused = element(app,kAXFocusedUIElementAttribute),CFEqual(focused,e),
              let selected = attribute(e,kAXSelectedTextRangeAttribute),
              CFGetTypeID(selected) == AXValueGetTypeID() else {return false}
        var range = CFRange()
        return AXValueGetValue(selected as! AXValue,.cfRange,&range) && range.location >= 0 && range.length == 0
    }
    fileprivate static func activate(_ item:ControlTarget)->PressResult {
        guard !item.outlineOnly,CFGetTypeID(item.object) == AXUIElementGetTypeID() else {return .refused}
        let e = item.object as! AXUIElement
        AXUIElementSetMessagingTimeout(e,0.25)
        if item.kind == .field {
            guard AXUIElementSetAttributeValue(e,kAXFocusedAttribute as CFString,kCFBooleanTrue) == .success
                else {return .unverified}
            return hasCaret(item) ? .focused:.unverified
        }
        if item.kind == .row && !pressable(e) {
            guard AXUIElementSetAttributeValue(e,kAXSelectedAttribute as CFString,kCFBooleanTrue) == .success,
                  attribute(e,kAXSelectedAttribute) as? Bool == true else {return .uncertain}
            return .selected
        }
        // A timeout may mean the action already fired. Never retry it.
        return AXUIElementPerformAction(e,kAXPressAction as CFString) == .success ? .pressed:.uncertain
    }
}

extension MacDesktopSystem {
    private static let lookupQueue = DispatchQueue(label:"local.gaze.controls",qos:.userInitiated)
    var supportsControls:Bool {
        if VoiceAccess.scoped {return VoiceAccess.targetKey != nil}
        return AXIsProcessTrusted()
    }
    var blockedControlApp:Bool {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,pid != getpid() else {return false}
        return !VoiceAccess.allows(pid:pid)
    }
    // A floating voice composer can hold keyboard focus while the gaze
    // remains on another visible window. Never grant action rights here.
    func referenceWindow(at point:CGPoint)->WindowTarget? {
        guard let visible = MacControl.visibleWindow(point),
              let app = NSRunningApplication(processIdentifier:visible.pid),
              app.bundleIdentifier != "com.openai.sky.dive",
              app.bundleIdentifier != "com.openai.sky.dive.agent" else {return nil}
        return visible
    }
    func isChatSidebar(_ window:WindowTarget)->Bool {
        NSRunningApplication(processIdentifier:window.pid)?.bundleIdentifier == "com.openai.codex"
    }
    func referenceProbe(_ point:CGPoint,in window:WindowTarget,reply:@escaping (ControlTarget?)->Void) {
        guard VoiceAccess.allows(pid:window.pid) else {reply(nil);return}
        let sidebar = isChatSidebar(window)
        Self.lookupQueue.async {
            let hit = MacControl.at(point,owner:window.pid,visible:window.frame,sidebarOutline:sidebar)
            DispatchQueue.main.async {
                reply(VoiceAccess.allows(pid:window.pid) ? hit:nil)
            }
        }
    }
    func probe(_ point:CGPoint,reply:@escaping (ControlTarget?)->Void) {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              VoiceAccess.allows(pid:pid),let window = MacControl.visibleWindow(point,owner:pid) else {reply(nil);return}
        Self.lookupQueue.async {
            let candidate = MacControl.at(point,owner:pid,visible:window.frame)
            DispatchQueue.main.async {
                reply(self.isActive(pid) && MacControl.visibleWindow(point,owner:pid) == window ? candidate:nil)
            }
        }
    }
    func recheck(_ point:CGPoint,reply:@escaping (ControlTarget?)->Void) {
        probe(point,reply:reply)
    }
    func activateControl(_ item:ControlTarget)->PressResult {
        guard isActive(item.owner),VoiceAccess.allows(pid:item.owner) else {return .refused}
        return MacControl.activate(item)
    }
    func hasCaret(_ item:ControlTarget)->Bool {
        isActive(item.owner) && VoiceAccess.allows(pid:item.owner) && MacControl.hasCaret(item) && isActive(item.owner)
    }
}

#if !SELFTEST && !WINDOWTEST
extension MacControl {
    // Called only by the serial bridge worker. Keep potentially slow AX calls off the UI thread.
    static func gazeElement(at point: CGPoint) -> GazeElementGuard.Lookup {
        let target = DispatchQueue.main.sync { () -> (WindowTarget, String, String, Bool)? in
            guard let window = visibleWindow(point), window.pid != getpid(),
                  let app = NSRunningApplication(processIdentifier: window.pid), !app.isTerminated else { return nil }
            return (window, app.localizedName ?? "未知应用", app.bundleIdentifier ?? "", VoiceAccess.allows(pid: window.pid))
        }
        guard let (window, name, bundle, allowed) = target else { return .noElement }
        guard allowed else { return .permissionRequired(name) }
        let result = readGazeElement(point, in: window, appName: name, bundleID: bundle)
        return DispatchQueue.main.sync {
            guard visibleWindow(point) == window else { return .noElement }
            return VoiceAccess.allows(pid: window.pid) ? result : .permissionRequired(name)
        }
    }

    private static func readGazeElement(_ point: CGPoint, in visible: WindowTarget,
                                        appName: String, bundleID: String) -> GazeElementGuard.Lookup {
        let app = AXUIElementCreateApplication(visible.pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        var hit: AXUIElement?
        let status = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
        guard status == .success, let hit else { return .noElement }

        // Do not read a single label until the complete chain through the owning window to the application
        // has been verified. Missing parents, timeouts and cycles fail closed.
        var node = hit
        var roles = [GazeElementGuard.Role]()
        var owningWindow: AXUIElement?
        let deadline = now() + 0.6
        for _ in 0..<64 {
            var pid: pid_t = 0
            guard now() < deadline, AXUIElementGetPid(node, &pid) == .success, pid == visible.pid else { return .noElement }
            AXUIElementSetMessagingTimeout(node, 0.06)
            guard let role = attribute(node, kAXRoleAttribute) as? String else { return .noElement }
            if GazeElementGuard.Role(role: role, subrole: nil).sensitive { return .blockedSensitive }
            var sub: CFTypeRef?
            let code = AXUIElementCopyAttributeValue(node, kAXSubroleAttribute as CFString, &sub)
            guard code == .attributeUnsupported || code == .noValue || (code == .success && sub is String)
                else { return .noElement }
            let kind = GazeElementGuard.Role(role: role, subrole: sub as? String)
            if kind.sensitive { return .blockedSensitive }
            roles.append(kind)
            if role == kAXWindowRole && owningWindow == nil {
                guard roles.count > 1 else { return .noElement }
                owningWindow = node
            }
            if role == kAXApplicationRole {
                guard let target = roles.first, let window = owningWindow,
                      let owner = element(hit, kAXWindowAttribute), CFEqual(owner, window),
                      frame(window) == visible.frame, let rect = frame(hit),
                      rect.contains(point), visible.frame.contains(rect) else { return .noElement }
                return .found(.init(appName: appName, bundleID: bundleID,
                                    windowTitle: attribute(window, kAXTitleAttribute) as? String,
                                    target: target, ancestors: Array(roles.dropFirst()),
                                    title: attribute(hit, kAXTitleAttribute) as? String,
                                    description: attribute(hit, kAXDescriptionAttribute) as? String, frame: rect))
            }
            guard let parent = element(node, kAXParentAttribute)
                else { return .noElement }
            node = parent
        }
        return .noElement
    }
}
#endif
