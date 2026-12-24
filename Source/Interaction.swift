import Cocoa

enum ControlKind:String {
    case field = "输入框",button = "按钮",link = "链接",row = "列表项"
}

struct ControlTarget:Equatable {
    let owner:pid_t
    let object:AnyObject
    let kind:ControlKind
    let rect:CGRect
    // Short-lived discriminator for controls reused in virtualized lists.
    var revision:Int = 0
    var outlineOnly = false
    static func ==(a:Self,b:Self)->Bool {
        a.owner == b.owner && a.kind == b.kind && a.rect == b.rect &&
        a.revision == b.revision && a.outlineOnly == b.outlineOnly && CFEqual(a.object,b.object)
    }
}

enum PressResult:String {
    case refused = "目标变化或不可用，未点击"
    case pressed = "已触发控件"
    case selected = "已选中列表项"
    case focused = "已确认输入光标，可让 Skydive 输入"
    case unverified = "未确认输入光标，请先核对"
    case uncertain = "操作结果未知，未重试"
}

// A single system hit identifies a candidate, never the permission to press.
// The latest raw gaze cloud, a dwell, the speech clock and a new hit must agree.
struct ControlSelection {
    private(set) var target:ControlTarget?
    private var began = 0.0, last = -Double.infinity
    private var count = 0
    private var blockedUntil = 0.0
    mutating func clear() {
        target = nil;count = 0;last = -.infinity
    }
    static func supports(_ rect:CGRect,point:CGPoint,samples:[CGPoint])->Bool {
        guard rect.width >= 12,rect.height >= 12,samples.count >= 3 else {return false}
        let inset = min(10,max(4,min(rect.width,rect.height)*0.16))
        let core = rect.insetBy(dx:inset,dy:inset)
        guard core.contains(point),samples.suffix(2).allSatisfy(core.contains) else {return false}
        // A cloud straddling adjacent controls is unsafe even if its mean is inside.
        return samples.allSatisfy(rect.contains) && samples.filter(core.contains).count*5 >= samples.count*4
    }
    // Passive boxes only. Ignore isolated outliers on a short row, but reject
    // split votes, edge fixations and sustained movement into a neighbour.
    static func supportsReference(_ rect:CGRect,point:CGPoint,samples:[CGPoint])->Bool {
        if supports(rect,point:point,samples:samples) {return true}
        guard (18...52).contains(rect.height),rect.width >= 74,samples.count >= 5 else {return false}
        let core = rect.insetBy(dx:4,dy:3)
        let center = CGPoint(x:median(samples.map{Double($0.x)}),y:median(samples.map{Double($0.y)}))
        return core.contains(center) && rect.contains(point) &&
            samples.filter(rect.contains).count*4 >= samples.count*3 &&
            samples.suffix(3).filter(core.contains).count >= 2
    }
    // For passive sidebar boxes only. Require a majority inside the row,
    // a clear lead over either neighbour and agreement across time.
    static func supportsMark(_ hit:ControlTarget,point:CGPoint,samples:[CGPoint])->Bool {
        let row = hit.rect,n = samples.count
        if supportsReference(row,point:point,samples:samples) {return true}
        guard hit.outlineOnly,n >= 7,(24...42).contains(row.height),row.width >= 100,
              row.insetBy(dx:6,dy:5).contains(point),
              samples.allSatisfy({row.insetBy(dx:0,dy:-row.height).contains($0)}) else {return false}
        let above = samples.filter{$0.y < row.minY}.count
        let below = samples.filter{$0.y >= row.maxY}.count
        guard (n-above-below)*2 > n,max(above,below)*3 < n,
              samples.suffix(2).contains(where:row.contains) else {return false}
        for i in 0..<3 {
            let section = samples[(i*n/3)..<((i+1)*n/3)]
            guard abs(median(section.map{Double($0.y)})-row.midY) < row.height*0.32 else {return false}
        }
        return true
    }
    mutating func observe(_ hit:ControlTarget?,point:CGPoint,samples:[CGPoint],at time:Double,passive:Bool = false) {
        guard time.isFinite,time >= blockedUntil,let hit,passive || !hit.outlineOnly,
              (passive ? Self.supportsMark(hit,point:point,samples:samples)
                       : Self.supports(hit.rect,point:point,samples:samples)) else {clear();return}
        if hit != target || time-last > 0.16 || time <= last {
            target = hit;began = time;count = 0
        }
        last = time;count += 1
    }
    func confirmed(at time:Double)->ControlTarget? {
        guard count >= 3,last-began >= 0.18,time >= last,time-last <= 0.15 else {return nil}
        return target
    }
    mutating func consume(onset:Double?,at time:Double,current:ControlTarget?)->ControlTarget? {
        defer {clear()}
        guard let onset,onset.isFinite,onset <= time,time-onset < 3,
              let stable = confirmed(at:time),!stable.outlineOnly,onset >= began+0.18,
              stable == current else {return nil}
        blockedUntil = time+0.6
        return stable
    }
    static func isClick(_ phrase:String)->Bool {
        let t = phrase.filter { !$0.isWhitespace && !"。！!，,.".contains($0) }
        return ["点这儿","点这里","点击这里","点击这儿"].contains(t)
    }
}
