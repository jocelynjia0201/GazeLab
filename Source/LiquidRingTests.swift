#if SELFTEST || RING_PREVIEW
import Foundation
import CoreGraphics

// No camera, app session or inference. Feed identical synthetic positions to
// the existing FollowTracker, then sample both presentations at 60 Hz.
enum RingTrial {
    static let size = CGSize(width:1440,height:900)
    static let base = CGPoint(x:380,y:380)
    struct Frame {
        let tick: Int
        let input, old: CGPoint
        let motion: RingMotion
        var time: Double { Double(tick)/60 }
        var shape: RingContour { RingContour(motion:motion,at:time,size:size)! }
        var new: CGPoint {
            let p = motion.ends(at:time)!
            return CGPoint(x:(p.front.x+p.back.x)*450,y:(p.front.y+p.back.y)*450)
        }
    }
    static func run(_ ticks: Int, hz: Int = 30, _ source: (Int)->CGPoint) -> [Frame] {
        var tracker = FollowTracker(), motion = RingMotion()
        var old: CGPoint?
        var frames: [Frame] = []
        for i in -60..<ticks {
            let t = Double(i)/60
            let v = source(max(0,i))
            if i % (60/hz) == 0 {
                let p = CGPoint(x:v.x/size.width,y:v.y/size.height)
                old = tracker.observe(p,at:t,aspect:1.6)
                motion.observe(old,pendingJump:true,at:t,aspect:1.6)
                precondition(motion.visible == (old != nil))
            }
            if let old, i >= 0 {
                frames.append(Frame(tick:i,input:v,old:CGPoint(x:old.x*1440,y:old.y*900),motion:motion))
            }
        }
        return frames
    }
    static func wobble(_ i: Int) -> CGPoint {
        let u = Double(i)/60
        return CGPoint(x:base.x+10*sin(22*u)+5*sin(39*u), y:base.y+8*sin(17*u))
    }
    static func scan(_ i: Int) -> CGPoint {
        CGPoint(x:base.x+55*sin(Double(i)*2*Double.pi/36),y:base.y+2*sin(Double(i)*0.5))
    }
    static func stepped(_ i: Int, dwell: Int) -> CGPoint {
        CGPoint(x:base.x+Double(i/dwell%5)*30+2*sin(Double(i)*0.5),y:base.y+Double(i/(dwell*5))*22)
    }
    static func lines(_ i: Int) -> CGPoint {
        let f = Double(i%36)/36
        return CGPoint(x:base.x+120*min(f*1.2,(1-f)*6),y:base.y+Double(i/36)*22)
    }
}

func exerciseLiquidRing() {
    typealias R = RingTrial
    typealias Frame = RingTrial.Frame
    let base = R.base
    func dist(_ a:CGPoint,_ b:CGPoint)->Double { hypot(a.x-b.x,a.y-b.y) }
    func path(_ f:[Frame],_ k:KeyPath<Frame,CGPoint>) -> Double {
        zip(f,f.dropFirst()).reduce(0.0) { $0 + dist($1.0[keyPath:k],$1.1[keyPath:k]) }
    }
    func latency(_ frames:[Frame],_ key:KeyPath<Frame,CGPoint>,_ goal:CGPoint,_ tolerance:Double) -> Int {
        let last = frames.last { dist($0[keyPath:key],goal) > tolerance }
        let tick = max((last?.tick ?? -1)+1,frames.first!.tick)
        return tick > frames.last!.tick ? -1 : Int((Double(tick)*1000/60).rounded())
    }
    for hz in [15,30,60] {
        let still = R.run(120,hz:hz){ _ in base }
        precondition(still.allSatisfy { dist($0.new,base)<0.001 && $0.shape.length == 0 })
        print("PASS ring still",hz)
        for (name,source) in [("wobble",R.wobble),("scan",R.scan),("lines",R.lines)] {
            let frames = R.run(240,hz:hz,source)
            let a = path(frames,\.old), b = path(frames,\.new)
            let dy = frames.map { abs($0.input.y-$0.new.y) }.max()!
            let dx = frames.map { abs($0.input.x-$0.new.x) }.max()!
            precondition(b < a * (name == "wobble" ? 0.85:0.65) && frames.count == 240 && dy < 25)
            print("PASS ring",name,hz,"travel",Int(a),Int(b),"max gap XY",Int(dx),Int(dy))
            if name == "lines" {
                let delays = (1...6).map { line -> Int in
                    let first = frames.first { $0.tick >= line*36 && abs($0.new.y-(base.y+Double(line)*22)) < 11 }
                    return (first?.tick ?? 240)-line*36
                }
                precondition(delays.max()! < 18)
                print("PASS ring 6 line returns",hz,"half ms",delays.map {Int((Double($0)*1000/60).rounded())})
            }
        }
        let ramp = R.run(300,hz:hz) { i in CGPoint(x:base.x+Double(min(i,240))*0.75,y:base.y) }
        let cruising = ramp.filter { (60..<240).contains($0.tick) }
        func lag(_ key:KeyPath<Frame,CGPoint>)->Int {
            Int((cruising.map { ($0.input.x-$0[keyPath:key].x)/45 }.reduce(0,+)*1000/Double(cruising.count)).rounded())
        }
        precondition(lag(\.new)<400 && ramp.last!.new.x > base.x+174)
        print("PASS ring slow 45pt/s",hz,"lag ms",lag(\.old),lag(\.new))
        for step in [6,12,24,64,650] {
            let goal = CGPoint(x:base.x+Double(step),y:base.y)
            let f = R.run(120,hz:hz) { i in i < 12 ? base:goal }.filter { $0.tick >= 12 }
            func ms(_ key:KeyPath<Frame,CGPoint>,_ distance:Double)->Int {
                let value = latency(f,key,goal,distance)
                return value < 0 ? -1:value-200
            }
            let half = Double(step)/2
            let maxStretch = f.map { $0.shape.length }.max()!
            if step >= 12 {
                precondition(ms(\.new,half) >= 0 && ms(\.new,half) < 400)
                precondition(ms(\.new,5.5) >= 0 && ms(\.new,5.5)<600)
                precondition(maxStretch > 1 && f.last!.shape.length < 0.001)
            }
            if step == 650 { precondition(f.first!.tick == 12+60/hz && maxStretch > 300) }
            print("PASS ring step",step,hz,"half ms",ms(\.old,half),ms(\.new,half),
                  "within 5.5",ms(\.old,5.5),ms(\.new,5.5),"stretch",Int(maxStretch))
        }
        let paired = R.run(288,hz:hz) { i in
            CGPoint(x:base.x+(i/24%2==1 ? 32:0),y:base.y)
        }
        let lastTicks = paired.filter { $0.tick%24 == 23 }
        let hits = lastTicks.filter { dist($0.input,$0.new) < 8 }.count
        precondition(hits == 12)
        print("PASS ring alternating 32pt 400ms",hz,"within 8pt",hits)
        // Negative control: quick repeated switches can resemble a scan.
        let quick = R.run(144,hz:hz) { i in
            CGPoint(x:base.x+(i/12%2==1 ? 32:0),y:base.y)
        }.filter { $0.tick%12 == 11 && $0.tick >= 12 }
        precondition(quick.allSatisfy { dist($0.input,$0.new) < 16 })
        print("PASS ring 32pt 200ms closer to next,",hz,"within 8pt old/new of 11",
              quick.filter { dist($0.input,$0.old)<8 }.count,quick.filter { dist($0.input,$0.new)<8 }.count)
        let goal = CGPoint(x:base.x+38,y:base.y)
        let after = R.run(228,hz:hz) { i in i<144 ? R.scan(i):goal }.filter { $0.tick >= 144 }
        let settle = latency(after,\.new,goal,5.5)-2400
        precondition(settle >= 0 && settle < 650)
        print("PASS ring after scan",hz,"within 5.5",latency(after,\.old,goal,5.5)-2400,settle)
    }
    // Six short lines, five stops per line. A full return triggers
    // the existing tracker's blank frame. Compare only visible positions.
    for dwell in [6,12,18] {
        let frames = R.run(dwell*30) { R.stepped($0,dwell:dwell) }
        func horizontal(_ key:KeyPath<Frame,CGPoint>) -> Double {
            zip(frames,frames.dropFirst()).reduce(0.0) { $0+abs($1.0[keyPath:key].x-$1.1[keyPath:key].x) }
        }
        let a = horizontal(\.old), b = horizontal(\.new)
        precondition(frames.count == dwell*30-10 && (dwell > 12 || b < a*0.65))
        print("PASS ring stepped reading",dwell*100/6,"ms, horizontal",Int(a),Int(b),"blank ticks",dwell*30-frames.count)
    }
    for width in [12,24,32,48,64,96,150] {
        for dwell in [12,18,24] {
            let frames = R.run(dwell*12) { i in
                CGPoint(x:base.x+Double(i/dwell%2*width),y:base.y)
            }.filter { $0.tick%dwell == dwell-1 && $0.tick >= dwell }
            let closer = frames.filter { abs($0.input.x-$0.new.x) < Double(width)/2 }.count
            precondition(frames.count == 11 && closer >= (width == 12 && dwell == 12 ? 10:11))
            print("PASS ring pair",width,dwell*100/6,"ms closer of 11",closer)
        }
    }
    let p = CGPoint(x:0.2,y:0.5), q = CGPoint(x:0.8,y:0.5)
    var motion = RingMotion()
    motion.observe(p,pendingJump:false,at:0,aspect:1.6)
    motion.observe(nil,pendingJump:false,at:0.04,aspect:1.6)
    precondition(motion.ends(at:0.05) == nil)
    motion.observe(q,pendingJump:false,at:0.08,aspect:1.6)
    precondition(motion.ends(at:0.08)!.front == motion.ends(at:0.08)!.back)
    motion.observe(nil,pendingJump:true,at:0.11,aspect:1.6)
    precondition(!motion.visible)
    motion.observe(p,pendingJump:false,at:0.4,aspect:1.6)
    precondition(motion.ends(at:0.4)!.front == motion.ends(at:0.4)!.back)
    print("PASS ring signal loss, pending blank and expiry")
    for size in [CGSize(width:320,height:480), R.size, CGSize(width:3440,height:1440)] {
        for x in [0.0,0.5,1.0] {
            for y in [0.0,0.5,1.0] where x != 0.5 || y != 0.5 {
                var still = RingMotion()
                still.observe(CGPoint(x:x,y:y),pendingJump:false,at:0,aspect:size.width/size.height)
                let edge = RingContour(motion:still,at:0,size:size,insetEdges:false)!
                let expected = CGPoint(x:x*size.width,y:y*size.height)
                precondition(dist(edge.center,expected)<1e-9 && edge.edgePoint == nil && edge.length == 0)
                precondition(!CGRect(origin:.zero,size:size).contains(edge.path.boundingBoxOfPath))
                let old = RingContour(motion:still,at:0,size:size)!
                precondition(old.center != edge.center && dist(old.edgePoint!,expected)<1e-9)
            }
        }
        var m = RingMotion()
        for (i,point) in [CGPoint.zero,CGPoint(x:1,y:1),CGPoint(x:0,y:1),CGPoint(x:1,y:0),
                          CGPoint(x:0.5,y:0.5)].enumerated() {
            let t = Double(i)/10
            let previous = m.ends(at:t)
            m.observe(point,pendingJump:false,at:t,aspect:size.width/size.height)
            if let previous {
                let current = m.ends(at:t)!
                precondition(dist(previous.front,current.front)<1e-8 && dist(previous.back,current.back)<1e-8)
            }
            for j in 0...24 {
                let shape = RingContour(motion:m,at:t+Double(j)/100,size:size)!
                let rect = CGRect(origin:.zero,size:size)
                let pad = shape.radius*0.095
                precondition(rect.contains(shape.path.boundingBoxOfPath.insetBy(dx:-pad,dy:-pad)))
                var closes = 0
                shape.path.applyWithBlock { if $0.pointee.type == .closeSubpath { closes += 1 } }
                precondition(closes == 1 && shape.path.contains(shape.center))
                if j >= 22 { precondition(shape.length<0.001 && (shape.edgePoint != nil) == (i<4)) }
            }
        }
    }
    print("PASS ring centers at four edges and four corners on three displays, legacy inset preserved")
    print("PASS ring continuous closed contour, reversal, settle and four corners")
    exerciseSteadyRing()
}

func exerciseSteadyRing() {
    let center = CGPoint(x:0.25,y:0.5)
    var ring = RingMotion(steady:true)
    ring.observe(center,pendingJump:false,at:0,aspect:1)
    for i in 1...9 {
        let t = Double(i)/50
        ring.observe(nil,pendingJump:false,at:t,aspect:1)
        precondition(ring.visible && ring.ends(at:t)?.front == center)
    }
    for i in 0..<20 {
        let t = 0.20 + Double(i)/20
        let pending = i % 2 == 1
        ring.observe(pending ? nil : center,pendingJump:pending,at:t,aspect:1)
        precondition(ring.visible && ring.ends(at:t)?.front == center)
    }
    print("PASS steady ring 180 ms blink and repeated pending jumps, zero dropouts")

    ring.reset()
    ring.observe(center,pendingJump:false,at:0,aspect:1)
    for t in [0.17,0.26,0.279] {
        ring.observe(nil,pendingJump:true,at:t,aspect:1)
        precondition(ring.visible && ring.ends(at:t) != nil && ring.lastValid == 0)
    }
    ring.observe(nil,pendingJump:false,at:0.28,aspect:1)
    precondition(!ring.visible && ring.ends(at:0.28) == nil)
    print("PASS steady ring expires at 280 ms from last valid frame")

    // Compare the drawn centers at 60 Hz, holding each camera sample for 3 ticks.
    struct Trace {
        var last: CGPoint
        var travel = 0.0, squared = 0.0
        mutating func add(_ p: CGPoint, relativeTo origin: CGPoint) {
            travel += hypot(p.x-last.x,p.y-last.y)
            squared += pow(p.x-origin.x,2) + pow(p.y-origin.y,2)
            last = p
        }
        var rms: Double { sqrt(squared/120) }
    }
    var legacy = RingMotion(steady:false)
    var raw = Trace(last:center), old = raw, filtered = raw
    func drawn(_ motion: RingMotion, _ t: Double) -> CGPoint {
        let (a,b) = motion.ends(at:t)!
        return CGPoint(x:(a.x+b.x)/2,y:(a.y+b.y)/2)
    }
    for i in 0..<40 {
        let phase = Double(i) * .pi / 4
        let p = CGPoint(x:center.x+0.022*sin(phase),y:center.y+0.022*sin(3*phase))
        let t = Double(i)/20
        legacy.observe(p,pendingJump:false,at:t,aspect:1)
        ring.observe(p,pendingJump:false,at:t,aspect:1)
        for j in 0..<3 {
            let sample = t + Double(j)/60
            raw.add(p,relativeTo:center)
            old.add(drawn(legacy,sample),relativeTo:center)
            filtered.add(drawn(ring,sample),relativeTo:center)
        }
    }
    precondition(filtered.travel <= 0.35*raw.travel)
    precondition(filtered.rms < old.rms && filtered.rms < raw.rms)
    print("PASS steady ring travel reduction",1-filtered.travel/raw.travel,
          "RMS raw/legacy/steady",raw.rms,old.rms,filtered.rms)

    ring.reset()
    precondition(!ring.visible && ring.ends(at:2) == nil && ring.steady)
    print("PASS steady ring immediate reset")
    ring.observe(center,pendingJump:false,at:0,aspect:1)
    ring.observe(nil,pendingJump:true,at:0.05,aspect:1)
    let goal = CGPoint(x:center.x+0.45,y:center.y)
    var lastOutside = -1
    for tick in 0...30 {
        let t = 0.10 + Double(tick)/60
        if tick % 3 == 0 { ring.observe(goal,pendingJump:false,at:t,aspect:1) }
        let p = drawn(ring,t)
        if hypot(p.x-goal.x,p.y-goal.y) > 0.04 { lastOutside = tick }
    }
    let latency = Double(lastOutside+1)/60
    precondition(latency <= 0.18)
    print("PASS steady ring confirmed saccade latency",latency)

    // Four display ticks per camera frame, starting when inference finishes.
    for step in [0.01, 0.02, 0.05] {
        ring.reset()
        var previous = center
        var peak = 0.0
        for i in 0...12 {
            let cameraTime = Double(i)/15
            let displayTime = cameraTime + 0.045
            let point = CGPoint(x:center.x + Double(i)*step,y:center.y)
            ring.observe(point,pendingJump:false,at:cameraTime,displayTime:displayTime,aspect:1)
            precondition(ring.lastValid == cameraTime)
            if i > 0 { precondition(ring.end > displayTime) }
            for tick in 0..<4 {
                let p = drawn(ring,displayTime + Double(tick)/60)
                if i > 1 { precondition(p.x > previous.x) }
                peak = max(peak,hypot(p.x-previous.x,p.y-previous.y))
                previous = p
            }
        }
        precondition(peak < 0.45*step)
        print("PASS steady ring 45 ms delay, 60 Hz peak / camera step",peak/step)
    }
}
#endif
