import Cocoa
import ApplicationServices

struct WindowTarget:Equatable {
    let pid:pid_t
    let id:CGWindowID
    let frame:CGRect
    static func at(_ point:CGPoint) -> Self? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] else {return nil}
        return find(point,in:list)
    }
    static func find(_ point:CGPoint,in list:[[String:Any]]) -> Self? {
        for w in list {
            guard w[kCGWindowLayer as String] as? Int == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation:bounds),
                  rect.contains(point), (w[kCGWindowAlpha as String] as? Double ?? 1) > 0 else {continue}
            return Self(pid:pid,id:id,frame:rect)
        }
        return nil
    }
    static func layout(_ action:DesktopCommand, inside rect:CGRect) -> CGRect? {
        switch action {
        case .fill:return rect
        case .tileLeft:return rect.divided(atDistance:floor(rect.width/2),from:.minXEdge).slice
        case .tileRight:return rect.divided(atDistance:floor(rect.width/2),from:.minXEdge).remainder
        default:return nil
        }
    }
}

@MainActor
struct WindowHandle {
    let read:()->CGRect?
    let write:(CGRect)->Bool
}

// Only OS calls are substituted by the window test. Target validation,
// requested geometry, readback, recovery and undo are shared.
@MainActor
final class DesktopActions {
    #if WINDOWTEST
    let system = TestDesktopSystem()
    #else
    let system = MacDesktopSystem()
    #endif
    private var undo:(window:WindowHandle,original:CGRect,applied:CGRect)?
    var canResize:Bool {system.canResize}
    var target:WindowTarget?
    func clear() {undo = nil; target = nil}

    func perform(_ command:DesktopCommand,at position:CGPoint,inside workArea:CGRect,
                 completion:@escaping (String)->Void) {
        if command == .restore {
            guard canResize,let undo else {completion("没有可还原的窗口");return}
            guard let now = undo.window.read(),matches(now,undo.applied) else {
                self.undo = nil
                completion("窗口已变化，未覆盖新布局");return
            }
            guard apply(undo.original,to:undo.window) else {
                completion("未能完整还原窗口");return
            }
            self.undo = nil
            refresh(at:position)
            completion("已还原窗口");return
        }
        guard system.target(at:position) == target else {
            completion("窗口已变化，请重新锁定");return
        }
        if command == .pointer {
            guard system.movePointer(position),let actual = system.pointer,
                  hypot(actual.x-position.x,actual.y-position.y) < 3 else {completion("系统未移动鼠标");return}
            completion("鼠标已移到光圈中心，未点击");return
        }
        guard let target else {completion("没有可操作的窗口，请重新锁定");return}
        if command == .activate {
            let pid = target.pid
            guard system.isActive(pid) || system.activate(pid) else {completion("系统未切换应用");return}
            DispatchQueue.main.asyncAfter(deadline:.now()+0.20) { [weak self] in
                guard let self else {return}
                completion(self.system.isActive(pid) ? "已切到 " + (self.system.name(pid) ?? "目标应用") : "未确认应用已切换")
            }
            return
        }
        guard canResize else {completion("没有现成的辅助功能权限，未调整窗口");return}
        guard let frame = WindowTarget.layout(command,inside:workArea),
              let window = system.handle(for:target),let original = window.read(),matches(original,target.frame),
              system.target(at:position) == target else {completion("窗口已变化或不支持调整");return}
        guard apply(frame,to:window) else {
            if !apply(original,to:window) {
                if let current = window.read() {undo = (window,original,current)}
                completion("调整未完成，请检查窗口");return
            }
            completion("窗口尺寸受限，已恢复");return
        }
        undo = (window,original,frame)
        refresh(at:position)
        completion("已调整，可说「还原窗口」")
    }
    private func matches(_ a:CGRect,_ b:CGRect)->Bool {
        abs(a.minX-b.minX)<3 && abs(a.minY-b.minY)<3 && abs(a.width-b.width)<3 && abs(a.height-b.height)<3
    }
    private func apply(_ frame:CGRect,to window:WindowHandle)->Bool {
        guard window.write(frame),let actual = window.read() else {return false}
        return matches(actual,frame)
    }
    private func refresh(at p:CGPoint) {
        guard let old = target,let current = system.target(at:p),
              old.pid == current.pid,old.id == current.id else {return}
        target = current
    }
}

@MainActor
final class MacDesktopSystem {
    var canResize:Bool {AXIsProcessTrusted()}
    var pointer:CGPoint? {CGEvent(source:nil)?.location}
    func movePointer(_ point:CGPoint)->Bool {CGWarpMouseCursorPosition(point) == .success}
    func target(at p:CGPoint)->WindowTarget? {WindowTarget.at(p)}
    func name(_ pid:pid_t)->String? {NSRunningApplication(processIdentifier:pid)?.localizedName}
    func isActive(_ pid:pid_t)->Bool {NSWorkspace.shared.frontmostApplication?.processIdentifier == pid}
    func activate(_ pid:pid_t)->Bool {NSRunningApplication(processIdentifier:pid)?.activate(options:[]) == true}
    func handle(for target:WindowTarget)->WindowHandle? {
        guard canResize else {return nil}
        let element = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(element,0.3)
        var value:CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,kAXWindowsAttribute as CFString,&value) == .success,
              let windows = value as? [AXUIElement] else {return nil}
        let matches = windows.filter { window in
            guard let current = readFrame(window) else {return false}
            return close(current,target.frame)
        }
        guard matches.count == 1,let window = matches.first else {return nil}
        for key in [kAXPositionAttribute,kAXSizeAttribute] {
            var allowed:DarwinBoolean = false
            guard AXUIElementIsAttributeSettable(window,key as CFString,&allowed) == .success,
                  allowed.boolValue else {return nil}
        }
        return WindowHandle(read:{ self.readFrame(window) },write:{ self.setFrame($0,on:window) })
    }
    private func close(_ a:CGRect,_ b:CGRect) -> Bool {
        abs(a.minX-b.minX)<3 && abs(a.minY-b.minY)<3 && abs(a.width-b.width)<3 && abs(a.height-b.height)<3
    }
    private func readFrame(_ window:AXUIElement) -> CGRect? {
        var a:CFTypeRef?, b:CFTypeRef?
        var p = CGPoint.zero, s = CGSize.zero
        guard AXUIElementCopyAttributeValue(window,kAXPositionAttribute as CFString,&a) == .success,
              AXUIElementCopyAttributeValue(window,kAXSizeAttribute as CFString,&b) == .success,
              let a,let b, CFGetTypeID(a) == AXValueGetTypeID(),CFGetTypeID(b) == AXValueGetTypeID(),
              AXValueGetValue(a as! AXValue,.cgPoint,&p),AXValueGetValue(b as! AXValue,.cgSize,&s) else {return nil}
        return CGRect(origin:p,size:s)
    }
    private func setFrame(_ rect:CGRect,on window:AXUIElement) -> Bool {
        var p = rect.origin, s = rect.size
        guard let size = AXValueCreate(.cgSize,&s),let origin = AXValueCreate(.cgPoint,&p),
              AXUIElementSetAttributeValue(window,kAXSizeAttribute as CFString,size) == .success,
              AXUIElementSetAttributeValue(window,kAXPositionAttribute as CFString,origin) == .success,
              let actual = readFrame(window) else {return false}
        return close(actual,rect)
    }
}
