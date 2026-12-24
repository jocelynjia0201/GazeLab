import SwiftUI

// A location cue only. These samples never enter control selection or clicking.
// Normalize distances using display height to treat both axes equally.
struct FollowTracker {
    static let lifetime = 0.16
    private var lastTime = -Double.infinity
    private var previous:CGPoint?
    private var center:CGPoint?

    mutating func observe(_ point:CGPoint?,at time:Double,aspect:Double)->CGPoint? {
        guard time.isFinite,time > lastTime else {return center}
        let dt = time-lastTime
        lastTime = time
        guard let point,(0...1).contains(point.x),(0...1).contains(point.y),
              aspect.isFinite,aspect > 0 else {
            center = nil;previous = nil;return nil
        }
        defer {previous = point}
        func distance(_ p:CGPoint,_ q:CGPoint)->CGFloat {
            hypot((p.x-q.x)*aspect,p.y-q.y)
        }
        // Blank on the first long jump. A second nearby sample establishes
        // the landing, without sweeping a ring across unrelated targets.
        guard dt < Self.lifetime,let previous,distance(previous,point) <= 0.095 else {
            center = nil;return nil
        }
        guard let old = center else {
            center = CGPoint(x:(point.x+previous.x)*0.5,y:(point.y+previous.y)*0.5)
            return center
        }
        let d = distance(old,point)
        if d <= 0.004 {return old}
        let speed = min(1,max(0,(d-0.015)/0.05))
        let gain = (1-exp(-dt/(0.115-0.097*speed)))*(1-0.004/d)
        center = CGPoint(x:old.x+(point.x-old.x)*gain,y:old.y+(point.y-old.y)*gain)
        return center
    }
}

// Concentric borders keep the centre transparent on light and dark pages.
struct FollowRing:View {
    let point:CGPoint
    var approximate = false
    var body:some View {
        GeometryReader { g in
            let size = min(128,max(68,g.size.height*0.092))
            let stroke = max(5,size*0.065)
            Circle().stroke(Color.black.opacity(0.55),lineWidth:stroke+6)
                .overlay(Circle().stroke(.white,lineWidth:stroke+3))
                .overlay(Circle().stroke(Color(red:0.02,green:0.39,blue:1),
                     style:StrokeStyle(lineWidth:stroke,dash:approximate ? [12,9] : [])))
                .frame(width:size,height:size)
                .position(x:point.x*g.size.width,y:point.y*g.size.height)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
