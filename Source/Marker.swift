import Cocoa
import Carbon.HIToolbox
import SwiftUI

enum DesktopMode {
    case followRing, reference, spokenReference, standard, gazeMarker, manualMarker, voiceClick
    static let instruction = "使用 GazeLab 时，「这个」「这里」「这儿」指我说话时蓝色空心光圈中心附近的内容。说「看」只解释，不操作。明确说「点这里」时先对照画面，只有圈心稳定指向唯一可点击目标才点一次。圈是虚线、在移动、消失、压到多个可能目标或页面已变时先问我，不要猜。不要点击光圈本身。输入前核对焦点，不自动发送或提交。"
    static let outlineInstruction = "使用 GazeLab 框选时，我说「这个」「这里」「这儿」指屏幕上带标签的紫色标记内的内容。青色只是预览，请等紫色出现。说「看」只解释，不操作。紫圈「区域」只供看图、读内容，虚线「指向」只表示高度。我明确说「点这里」时，仅当紫色实框「这里」或「注视」仍清晰框住唯一可点目标，才点该目标一次。不要点标记本身。没有紫色、标记移动、页面变化、跨行或有歧义时先问我，不要猜。输入前核对焦点，不自动发送或提交。"
}

struct PurpleRing:View {
    var body:some View {
        Circle().stroke(.black.opacity(0.7),lineWidth:11)
            .overlay(Circle().stroke(.white,lineWidth:9))
            .overlay(Circle().stroke(Color(red:0.59,green:0.1,blue:0.97),lineWidth:6))
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

// Resolve the real chart centres after layout, even when the window moves.
struct ChartAnchor:NSViewRepresentable {
    let index:Int
    final class Anchor:NSView {
        var index = 0
        override var tag:Int {9000+index}
        override func hitTest(_ point:NSPoint)->NSView? {nil}
    }
    func makeNSView(context:Context)->Anchor {Anchor()}
    func updateNSView(_ view:Anchor,context:Context) {view.index = index}
    static func point(_ index:Int,in window:NSWindow)->CGPoint? {
        guard let v = window.contentView?.viewWithTag(9000+index) as? Anchor,!v.bounds.isEmpty else {return nil}
        return window.convertPoint(toScreen:v.convert(NSPoint(x:v.bounds.midX,y:v.bounds.midY),to:nil))
    }
}

enum MarkerKey:UInt32,CaseIterable {
    case pin = 1, hide, quit, move, a, b, c, d
    var code:Int {
        switch self {
        case .pin:return kVK_ANSI_G
        case .move:return kVK_ANSI_M
        case .hide:return kVK_ANSI_H
        case .quit:return kVK_ANSI_Q
        case .a:return kVK_ANSI_1
        case .b:return kVK_ANSI_2
        case .c:return kVK_ANSI_3
        case .d:return kVK_ANSI_4
        }
    }
}

// Only reserve named shortcuts during a marker session. No keyboard monitor.
@MainActor
final class MarkerShortcuts {
    private(set) var unavailable = Set<MarkerKey>()
#if WINDOWTEST
    var conflicts = Set<MarkerKey>()
#endif
    private var refs = [EventHotKeyRef]()
    private var handler:EventHandlerRef?
    private var callback:((MarkerKey)->Void)?
    func start(manual:Bool,action:@escaping (MarkerKey)->Void) {
        stop()
        callback = action
        var spec = EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(),{ _,event,context in
            var key = EventHotKeyID()
            guard let context, GetEventParameter(event,EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),nil,MemoryLayout<EventHotKeyID>.size,nil,&key) == noErr,
                key.signature == 0x475A4D4B,let command = MarkerKey(rawValue:key.id) else {
                return OSStatus(eventNotHandledErr)
            }
            let owner = Unmanaged<MarkerShortcuts>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {owner.send(command)}
            return noErr
        },1,&spec,Unmanaged.passUnretained(self).toOpaque(),&handler)
        guard status == noErr else {
            stop()
            unavailable = Set(MarkerKey.allCases)
            return
        }
#if WINDOWTEST
        unavailable = conflicts
#else
        for key in MarkerKey.allCases where manual ? key != .move : key.rawValue < MarkerKey.a.rawValue {
            var ref:EventHotKeyRef?
            let id = EventHotKeyID(signature:0x475A4D4B,id:key.rawValue)
            guard RegisterEventHotKey(UInt32(key.code),UInt32(controlKey | optionKey),id,
                                      GetApplicationEventTarget(),0,&ref) == noErr,let ref else {
                unavailable.insert(key)
                continue
            }
            refs.append(ref)
        }
#endif
    }
    private func send(_ command:MarkerKey){if !unavailable.contains(command) {callback?(command)}}
#if WINDOWTEST
    // Deliver a hot-key message only to this process. No system key registration.
    func simulate(_ key:MarkerKey) {
        var event:EventRef?
        guard CreateEvent(nil,OSType(kEventClassKeyboard),UInt32(kEventHotKeyPressed),
                          GetCurrentEventTime(),0,&event) == noErr,let event else {exit(38)}
        defer {ReleaseEvent(event)}
        var id = EventHotKeyID(signature:0x475A4D4B,id:key.rawValue)
        guard SetEventParameter(event,EventParamName(kEventParamDirectObject),
              EventParamType(typeEventHotKeyID),MemoryLayout<EventHotKeyID>.size,&id) == noErr else {exit(39)}
        SendEventToEventTarget(event,GetApplicationEventTarget())
    }
#endif
    func stop(){
        callback = nil
        unavailable.removeAll()
        for ref in refs {UnregisterEventHotKey(ref)}
        refs.removeAll()
        if let handler {RemoveEventHandler(handler)}
        handler = nil
    }
}
