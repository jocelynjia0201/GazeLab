import SwiftUI

#if REFERENCECHECK
// Drawn only by the test overlay. The page and its buttons do not contain
// this nonce, so a correct report is stronger evidence than a 1-in-6 guess.
let referenceNonce = CommandLine.arguments.contains(where:{["--reference-page","--spoken-page"].contains($0)}) ? String(Int.random(in:100...999)) : ""
#endif

// A cyan preview is never a reference. A box requires a stable, unambiguous
// control. A ring estimates an area only, without claiming to identify a control.
enum GazeReference:Equatable {
    case control(CGRect)
    case area(CGPoint,CGFloat)
    case sightline(CGRect)
}

// Passive sidebar only. Short fixations still use the normal raw-sample
// checks. For longer fixations, compare three independent time segments.
struct SidebarFixation {
    private var points = [(time:Double,p:CGPoint)]()
    func inside(_ window:CGRect)->Bool {points.allSatisfy {window.contains($0.p)}}
    func supports(_ rect:CGRect)->Bool {
        let raw = points.map(\.p)
        return (18...52).contains(rect.height) && rect.width >= 74 &&
            raw.filter(rect.contains).count*2 > raw.count &&
            raw.suffix(2).contains(where:rect.contains) &&
            raw.filter{$0.y < rect.minY}.count*3 < raw.count &&
            raw.filter{$0.y >= rect.maxY}.count*3 < raw.count
    }
    mutating func add(_ point:CGPoint?,at time:Double) {
        guard let point else {points.removeAll();return}
        if let last = points.last,time <= last.time || time-last.time >= 0.15 {
            points.removeAll()
        }
        points.removeAll {time-$0.time > 0.88}
        points.append((time,point))
    }
    func estimate(at time:Double)->[CGPoint]? {
        guard let first = points.first,let last = points.last,time >= last.time,
              time-last.time < 0.15,last.time-first.time >= 0.65,points.count >= 12 else {return nil}
        let raw = points.map(\.p)
        let x = median(raw.map{Double($0.x)}),y = median(raw.map{Double($0.y)})
        guard raw.allSatisfy({abs($0.x-x) < 100 && abs($0.y-y) < 55}),
              raw.suffix(2).contains(where:{abs($0.y-y) < 16}),
              raw.filter({abs($0.y-y) < 15}).count*2 > raw.count else {return nil}
        var blocks = [CGPoint]()
        for i in 0..<3 {
            let part = raw[(i*raw.count/3)..<((i+1)*raw.count/3)]
            let mx = average(part.map{Double($0.x)}),my = average(part.map{Double($0.y)})
            guard abs(mx-x) <= 38,abs(my-y) <= 8 else {return nil}
            blocks.append(CGPoint(x:mx,y:my))
        }
        return blocks
    }
}

struct AreaDwell {
    private var anchor:CGPoint?
    private var since = 0.0
    private var last = -Double.infinity
    // Only for reading an area. Tolerate an isolated wobble, never promote
    // these looser bounds to a button or a permitted action.
    static func supports(_ center:CGPoint,radius:CGFloat,samples:[CGPoint])->Bool {
        let distances = samples.map {hypot($0.x-center.x,$0.y-center.y)}
        return distances.count >= 3 && distances.allSatisfy{$0 <= radius*1.5}
            && distances.filter{$0 <= radius}.count*4 >= distances.count*3
            && distances.suffix(2).contains{$0 <= radius}
    }
    mutating func observe(_ point:CGPoint,samples:[CGPoint],height:CGFloat,at time:Double) -> GazeReference? {
        let radius = max(24,height*0.052)
        guard Self.supports(point,radius:radius,samples:samples) else {self = AreaDwell();return nil}
        if time-last > 0.15 || time <= last || anchor.map({hypot($0.x-point.x,$0.y-point.y) > radius*0.60}) != false {
            anchor = point;since = time
        }
        last = time
        guard let anchor,time-since >= 0.28,Self.supports(anchor,radius:radius,samples:samples) else {return nil}
        return .area(anchor,radius)
    }
}

struct ReferenceOutline:View {
    let reference:GazeReference
    let screen:CGRect
    var waiting = false
    var spoken = false
    private var ink:Color {waiting ? Color(red:0,green:0.48,blue:0.58) : Color(red:0.56,green:0.08,blue:0.94)}
    var body:some View {
        let rect:CGRect
        let label:String
        let corner:CGFloat
        switch reference {
        case .control(let r):
            rect = r.insetBy(dx:-3,dy:-3)
#if REFERENCECHECK
            label = (spoken ? "这里" : "注视") + (referenceNonce.isEmpty ? "" : " " + referenceNonce)
#else
            label = spoken ? "这里" : "注视"
#endif
            corner = 8
        case .sightline(let r):
            rect = r
            label = "指向"
            corner = 5
        case .area(let p,let radius):
            rect = CGRect(x:p.x-radius,y:p.y-radius,width:2*radius,height:2*radius)
            label = "区域"
            corner = radius
        }
        let x = rect.midX-screen.minX,y = rect.midY-screen.minY
        let above = rect.minY-screen.minY
        // Keep the label readable when the shared display is scaled down,
        // without covering the control's text or expanding its hit area.
        let scale = min(1.4,max(1,screen.height/1000))
        let offset = 19*scale
        let margin = 61*scale
        let badgeY = above > 32+2*offset ? above-offset : min(screen.height-offset,rect.maxY-screen.minY+offset)
        let line = label == "指向"
        let beside = (line || rect.height <= 48) && rect.maxX+140*scale < screen.maxX
        return ZStack {
            RoundedRectangle(cornerRadius:corner)
                .stroke(.white,lineWidth:line ? 5:9)
                .overlay(RoundedRectangle(cornerRadius:corner).stroke(ink,style:StrokeStyle(lineWidth:line ? 3:6,dash:line ? [7,3]:[])))
                .frame(width:rect.width,height:rect.height)
                .position(x:x,y:y)
            Text((beside ? "◀ " : "") + (waiting ? "预览" : label)).font(.system(size:20*scale,weight:.bold)).foregroundStyle(.white)
                .padding(.horizontal,12).frame(height:34*scale)
                .background(ink,in:Capsule()).overlay(Capsule().stroke(.white,lineWidth:1))
                .position(x:beside ? rect.maxX-screen.minX+margin : min(screen.width-margin,max(margin,x)),y:beside ? y : badgeY)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

// A sightline reports an estimated height. It never creates an AX object or
// grants a press. Keep it distinct from a real, verified control rectangle.
struct SidebarSightline {
    private var y:CGFloat?
    private var began = 0.0
    private var last = -Double.infinity
    private var locked = false
    mutating func observe(_ samples:[CGPoint],in window:CGRect,at t:Double)->GazeReference? {
        let band = min(226,window.width*0.42)
        guard band >= 140,samples.count >= 4,window.height >= 200 else {self = Self();return nil}
        let ys = samples.map {Double($0.y)}.sorted()
        let center = median(ys)
        let count = ys.count
        let half = count/2
        let diff = abs(median(samples.prefix(half).map{Double($0.y)})-median(samples.suffix(half).map{Double($0.y)}))
        let left = window.minX+5
        guard samples.suffix(2).allSatisfy({$0.x >= window.minX && $0.x <= left+band}),
              samples.filter({$0.x >= window.minX && $0.x <= left+band && abs($0.y-center)<=15}).count*4 >= count*3,
              ys[count*3/4]-ys[count/4] <= 17,diff < 13,
              abs(samples.last!.y-center)<23,
              center > window.minY+42,center < window.maxY-18 else {self = Self();return nil}
        if t-last > 0.15 || t <= last || y.map({abs($0-center)>10}) != false {
            y = center;began = t;locked = false
        }
        last = t
        if !locked {y = (y ?? center)*0.65+center*0.35}
        guard let y,t-began >= 0.28 else {return nil}
        locked = true
        return .sightline(CGRect(x:left,y:y-12,width:band-5,height:24))
    }
}
