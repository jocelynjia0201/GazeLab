import Foundation
import CoreGraphics

// Eye landmarks are in image coordinates
// with positive Y up. Sampling the camera buffer uses positive Y down.
struct HeadPose: Equatable {
    var center:CGPoint
    var span:Double
    var roll:Double
    var yaw:Double
    var pitch:Double

    static func measure(_ left:[CGPoint],_ right:[CGPoint],yaw:Double,pitch:Double)->Self? {
        func middle(_ points:[CGPoint])->CGPoint {
            CGPoint(x:average(points.map{Double($0.x)}),y:average(points.map{Double($0.y)}))
        }
        guard left.count >= 4,right.count >= 4,yaw.isFinite,pitch.isFinite else {return nil}
        let a = middle(left),b = middle(right)
        let sign:Double = a.x < b.x ? 1 : -1
        let dx = (b.x-a.x)*sign,dy = (a.y-b.y)*sign
        let length = hypot(dx,dy)
        guard length.isFinite,length > 24 else {return nil}
        return Self(center:CGPoint(x:(a.x+b.x)/2,y:(a.y+b.y)/2),span:length,
                    roll:atan2(dy,dx),yaw:yaw,pitch:pitch)
    }
    static func baseline(_ poses:[Self],minimum:Int = 6)->Self? {
        guard poses.count >= minimum else {return nil}
        return Self(center:CGPoint(x:median(poses.map{Double($0.center.x)}),
                                   y:median(poses.map{Double($0.center.y)})),
                    span:median(poses.map(\.span)),roll:median(poses.map(\.roll)),
                    yaw:median(poses.map(\.yaw)),pitch:median(poses.map(\.pitch)))
    }
    func accepts(_ pose:Self)->Bool {
        hypot(pose.center.x-center.x,pose.center.y-center.y) <= span*0.16 &&
        abs(pose.span-span) <= span*0.10 && abs(pose.roll-roll) <= 0.18 &&
        abs(pose.yaw-yaw) <= 0.105 && abs(pose.pitch-pitch) <= 0.105
    }
}

// Only the passive display uses this wider envelope. After a quick motion
// require a short period of stability before accumulating a new target.
struct ReferenceMotion {
    private var previous:HeadPose?
    private var previousTime = -Double.infinity
    private var resume = -Double.infinity
    private var settling:(pose:HeadPose,time:Double,count:Int)?
    private var interrupted = false
    mutating func missingFollowFrame() {interrupted = true}
    private let holdNearLimit:Bool
    init(holdNearLimit:Bool = true) {self.holdNearLimit = holdNearLimit}
    static func inRange(_ pose:HeadPose,relativeTo origin:HeadPose)->Bool {
        hypot(pose.center.x-origin.center.x,pose.center.y-origin.center.y) < origin.span*0.42 &&
        abs(pose.span-origin.span) < origin.span*0.19 && abs(pose.roll-origin.roll) < 0.29 &&
        abs(pose.yaw-origin.yaw) < 0.23 && abs(pose.pitch-origin.pitch) < 0.21
    }
    // Passive display only. Apparent eye spacing varies inversely with distance.
    static func inWideRange(_ pose:HeadPose,relativeTo origin:HeadPose)->Bool {
        guard origin.span>0,pose.span>0 else {return false}
        let ratio = pose.span/origin.span
        return (0.58...1.80).contains(ratio) &&
        hypot(pose.center.x-origin.center.x,pose.center.y-origin.center.y) < origin.span*1.15 &&
        abs(pose.roll-origin.roll) < 0.45 &&
        abs(pose.yaw-origin.yaw) < 0.45 && abs(pose.pitch-origin.pitch) < 0.40
    }
    mutating func accepts(_ pose:HeadPose,relativeTo origin:HeadPose,at t:Double,follow:Bool = false)->Bool {
        guard origin.span > 0, pose.span > 0, t.isFinite else {return false}
        let dt = t-previousTime
        let recovering = follow && interrupted
        defer {previous = pose;previousTime = t;interrupted = false}
        let shift = hypot(pose.center.x-origin.center.x,pose.center.y-origin.center.y)/origin.span
        let depth = abs(pose.span-origin.span)/origin.span
        let roll = abs(pose.roll-origin.roll),yaw = abs(pose.yaw-origin.yaw),pitch = abs(pose.pitch-origin.pitch)
        guard Self.inRange(pose,relativeTo:origin) else {
            settling = nil;resume = t+0.14;return false
        }
        // Retain the stability history across small boundary crossings.
        // Do not impose a new pause on a return to the inner range.
        let outside = shift >= 0.20 || depth >= 0.12 || roll >= 0.18 || yaw >= 0.14 || pitch >= 0.14
        if follow,let first = settling,outside || holdNearLimit,dt > 0,
           (recovering ? dt <= 0.40 : dt < 0.16),
           hypot(pose.center.x-first.pose.center.x,pose.center.y-first.pose.center.y) < origin.span*0.055,
           abs(pose.span-first.pose.span) < origin.span*0.045,
           abs(pose.roll-first.pose.roll) < 0.05,abs(pose.yaw-first.pose.yaw) < 0.05,
           abs(pose.pitch-first.pose.pitch) < 0.05 {
            // Missing time cannot count as observed stability.
            if recovering {settling?.time += dt}
            settling?.count += 1
            if outside && (first.count < 4 || t-first.time-(recovering ? dt : 0) < 0.35) {return false}
        } else if follow && outside {
            settling = (pose,t,1);resume = t+0.14;return false
        } else {
            if recovering && settling != nil {resume = t+0.14}
            settling = nil
        }
        if let old = previous,dt > 0,dt < 0.16,
           hypot(pose.center.x-old.center.x,pose.center.y-old.center.y) > origin.span*(0.055+dt*1.25) ||
           abs(pose.span-old.span) > origin.span*(0.055+dt) || abs(pose.roll-old.roll) > 0.07+dt ||
           abs(pose.yaw-old.yaw) > 0.07+dt || abs(pose.pitch-old.pitch) > 0.07+dt {
            resume = t+0.14
        }
        return t >= resume
    }
}

// Learn nuisance motion only from changes WITHIN one fixed calibration point.
// Require a repeatable improvement on held-out anchors. Never learn from a
// predicted target, otherwise a wrong row could reinforce its own error.
struct PoseAdjustment {
    struct Sample {
        let row:Vec
        let pose:HeadPose
        let anchor:Int
        var readout:PoseReadout? = nil
    }
    private struct Term {
        let index:Int
        let slope:Double
        let limit:Double
    }
    private let base:HeadPose
    private let x,y:Term?
    private static func features(_ pose:HeadPose,_ origin:HeadPose)->[Double] {
        [(pose.center.x-origin.center.x)/origin.span,(pose.center.y-origin.center.y)/origin.span,
         pose.yaw-origin.yaw,pose.pitch-origin.pitch,(pose.span-origin.span)/origin.span]
    }
    init(_ samples:[Sample],map:ScreenMap,baseline:HeadPose) {
        base = baseline
        var records = [(Vec,CGPoint,Int)]()
        for group in 0..<ScreenMap.anchors.count {
            let points = samples.filter{$0.anchor == group}.compactMap { s -> (Vec,CGPoint)? in
                guard let p = map.point(s.row),baseline.accepts(s.pose) else {return nil}
                return (Self.features(s.pose,baseline),p)
            }
            guard points.count >= 6 else {continue}
            let means = (0..<5).map {k in median(points.map{$0.0[k]})}
            let mx = median(points.map{Double($0.1.x)}),my = median(points.map{Double($0.1.y)})
            for (v,p) in points {
                let d = CGPoint(x:p.x-mx,y:p.y-my)
                if hypot(d.x,d.y)<0.10 {records.append((zip(v,means).map(-),d,group))}
            }
        }
        func fit(_ axis:KeyPath<CGPoint,CGFloat>)->Term? {
            var best:Term?,gain = 0.22
            for k in 0..<5 {
                var xx = [0.0,0.0],xy = xx,yy = xx
                var peak = 0.0
                for (v,p,g) in records {
                    let a = v[k],b = Double(p[keyPath:axis]),i = g%2
                    xx[i] += a*a; xy[i] += a*b; yy[i] += b*b; peak = max(peak,abs(a))
                }
                guard xx.min()! > 0.002, yy.min()! > 0.0001, xy[0]*xy[1] > 0 else {continue}
                var score = 1.0
                for j in 0...1 {
                    let slope = xy[1-j]/(xx[1-j]+0.0005)
                    score = min(score,(2*slope*xy[j]-slope*slope*xx[j])/yy[j])
                }
                if score > gain {
                    gain = score
                    best = Term(index:k,slope:(xy[0]+xy[1])/(xx[0]+xx[1]+0.001),limit:peak)
                }
            }
            return best
        }
        x = fit(\.x);y = fit(\.y)
    }
    func correct(_ p:CGPoint,pose:HeadPose)->CGPoint {
        let v = Self.features(pose,base)
        func delta(_ term:Term?)->Double {
            guard let term else {return 0}
            let amount = min(term.limit,max(-term.limit,v[term.index]))*term.slope
            return min(0.045,max(-0.045,amount))
        }
        return CGPoint(x:p.x-delta(x),y:p.y-delta(y))
    }
}

// Blue ring only. Estimate simultaneous translation, rotation and scale
// effects from changes WITHIN fixations. Between-target changes are confounded
// with where the person looks. Never adapt to our own predictions in use.
struct FollowDrift {
    let origin:HeadPose
    let height:HeightEvidence
    private struct Record {
        let pose:Vec
        let delta:CGPoint
        let group:Int
    }
    private struct Axis: Codable {
        let weights:Vec
        let bounds:Vec
        func unbounded(_ features:Vec)->Double {
            weights.indices.reduce(0.0) { $0 + weights[$1]*features[$1] }
        }
        func predict(_ features:Vec)->Double {
            let sum = weights.indices.reduce(0.0) {value,k in
                value + weights[k]*max(-bounds[k],min(bounds[k],features[k]))
            }
            return min(0.085,max(-0.085,sum))
        }
    }
    private let x,y:Axis?
    var learned:Bool {x != nil || y != nil}
    private static func features(_ p:HeadPose,_ b:HeadPose)->Vec {
        [(p.center.x-b.center.x)/b.span,(p.center.y-b.center.y)/b.span,
         p.yaw-b.yaw,p.pitch-b.pitch,p.roll-b.roll,(p.span-b.span)/b.span]
    }
    init(groups:[[PoseAdjustment.Sample]],map:ScreenMap,origin:HeadPose) {
        self.origin = origin
        height = HeightEvidence(groups:groups,map:map)
        var records = [Record]()
        for (index,group) in groups.enumerated() {
            guard let local = HeadPose.baseline(group.map(\.pose)),
                  let ref = map.point(robust(group.map(\.row))) else {continue}
            for s in group {
                guard let p = map.point(s.row),local.accepts(s.pose) else {continue}
                let delta = CGPoint(x:p.x-ref.x,y:p.y-ref.y)
                guard hypot(delta.x,delta.y) < 0.11 else {continue}
                records.append(Record(pose:Self.features(s.pose,local),delta:delta,group:index))
            }
        }
        x = Self.validated(records,axis:\.x)
        y = Self.validated(records,axis:\.y)
    }
    private static func validated(_ data:[Record],axis:KeyPath<CGPoint,CGFloat>)->Axis? {
        // Ridge regression, six small bounded predictors. Each direction
        // needs support at more than one target. Limit extrapolation.
        func fit(_ rows:[Record])->Axis {
            var weights = Vec(repeating:0,count:6),bounds = weights
            let indices = weights.indices
            for k in indices {
                let values = rows.map {abs($0.pose[k])}.sorted()
                let groups = Set(rows.filter {abs($0.pose[k]) >= 0.009}.map(\.group))
                if groups.count >= 2 {bounds[k] = min(0.32,2*values[values.count*9/10])}
            }
            for _ in 0..<12 {
                for k in indices where bounds[k] > 0 {
                    var xy = 0.0,xx = 0.004
                    for r in rows {
                        var residual = Double(r.delta[keyPath:axis])
                        for j in indices where j != k {residual -= r.pose[j]*weights[j]}
                        xx += r.pose[k]*r.pose[k];xy += r.pose[k]*residual
                    }
                    weights[k] = min(1.5,max(-1.5,xy/xx))
                }
            }
            return Axis(weights:weights,bounds:bounds)
        }
        for parity in 0...1 {
            let model = fit(data.filter{$0.group%2 != parity})
            var before = 0.0,after = 0.0
            for r in data where r.group%2 == parity {
                let truth = Double(r.delta[keyPath:axis])
                before += truth*truth
                let error = truth-model.predict(r.pose)
                after += error*error
            }
            guard before > 0.0001,after < before*0.75 else {return nil}
        }
        return fit(data)
    }
    // An unsupported direction may drift even when the eyes are detected.
    // Keep a rough visual hint, but distinguish it from a calibrated look.
    func approximate(_ pose:HeadPose,near seat:HeadPose)->Bool {
        let v = Self.features(pose,seat)
        let limits = [0.15,0.15,0.08,0.08,0.12,0.09]
        return v.indices.contains { k in
            let range = max(x?.bounds[k] ?? 0,y?.bounds[k] ?? 0)
            return abs(v[k]) > max(limits[k],range)
        }
    }
    // Estimate how much inferred drift would remain beyond the fitted
    // limits. This can veto an estimate, never authorize extrapolation.
    func supported(_ pose:HeadPose,near seat:HeadPose,aspect:Double)->Bool {
        let now = Self.features(pose,origin),atSeat = Self.features(seat,origin)
        func remainder(_ axis:Axis?)->Double {
            guard let axis else {return 0}
            return (axis.unbounded(now)-axis.predict(now)) - (axis.unbounded(atSeat)-axis.predict(atSeat))
        }
        return hypot(remainder(x)*aspect,remainder(y)) <= 0.024
    }
    func correct(_ p:CGPoint,pose:HeadPose)->CGPoint {
        let v = Self.features(pose,origin)
        return CGPoint(x:p.x-(x?.predict(v) ?? 0),y:p.y-(y?.predict(v) ?? 0))
    }
}

// Keep the initial pose and up to three explicitly confirmed centre fixes.
// A predicted gaze can never create a fix.
struct FollowSeats {
    struct Seat: Codable {
        let pose:HeadPose
        let offset:CGPoint
        var index = 0
    }
    private var seats:[Seat]
    init(origin:HeadPose) {seats = [Seat(pose:origin,offset:.zero)]}
    private func distance(_ a:HeadPose,_ b:HeadPose)->Double {
        let shift = hypot(a.center.x-b.center.x,a.center.y-b.center.y)/b.span
        let angles = hypot(a.yaw-b.yaw,a.pitch-b.pitch)
        let scale = (a.span-b.span)/b.span
        return hypot(hypot(shift,angles*1.7),hypot(a.roll-b.roll,scale*1.8))
    }
    mutating func save(_ pose:HeadPose,offset:CGPoint) {
        let fix = Seat(pose:pose,offset:offset)
        if let i = seats.firstIndex(where:{distance(pose,$0.pose)<0.07}) {seats[i] = fix}
        else {
            if seats.count == 4 {seats.remove(at:1)}
            seats.append(fix)
        }
    }
    func nearest(_ pose:HeadPose)->Seat {
        let index = seats.indices.min {distance(pose,seats[$0].pose)<distance(pose,seats[$1].pose)}!
        var nearest = seats[index]
        nearest.index = index
        guard seats.count > 1 else {return nearest}
        // Blend only along the measured path between the two closest
        // seats. Do not project a sideways lean onto a change in distance.
        let pair = seats.sorted {distance(pose,$0.pose)<distance(pose,$1.pose)}
        let a = pair[0],b = pair[1],base = a.pose
        func vector(_ p:HeadPose)->Vec {
            [(p.center.x-base.center.x)/base.span,(p.center.y-base.center.y)/base.span,
             (p.yaw-base.yaw)*1.7,(p.pitch-base.pitch)*1.7,p.roll-base.roll,(p.span-base.span)/base.span*1.8]
        }
        let v = vector(b.pose),q = vector(pose)
        let length = v.map{$0*$0}.reduce(0,+)
        guard length > 0.01 else {return nearest}
        let t = zip(v,q).map(*).reduce(0,+)/length
        guard t > 0,t < 1 else {return nearest}
        let residual = zip(v,q).map {a,b in (b-a*t)*(b-a*t)}.reduce(0,+)
        // A simultaneous change on another axis (e.g. nodding while
        // leaning) must not snap the lateral correction to an endpoint.
        // Keep the perpendicular difference for the independent motion,
        // uncertainty and drift checks against the interpolated pose.
        guard residual < 0.25*0.25 else {return nearest}
        func mix(_ x:Double,_ y:Double)->Double {x+(y-x)*t}
        let blended = HeadPose(center:CGPoint(x:mix(base.center.x,b.pose.center.x),y:mix(base.center.y,b.pose.center.y)),
            span:mix(base.span,b.pose.span),roll:mix(base.roll,b.pose.roll),yaw:mix(base.yaw,b.pose.yaw),
            pitch:mix(base.pitch,b.pose.pitch))
        return Seat(pose:blended,offset:CGPoint(x:mix(a.offset.x,b.offset.x),y:mix(a.offset.y,b.offset.y)),index:index)
    }
}

extension HeadPose: Codable {
    init(from decoder:Decoder) throws {
        do {
            let c = try decoder.container(keyedBy:CodingKeys.self)
            center = try c.decode(CGPoint.self,forKey:.center)
            span = try c.decode(Double.self,forKey:.span)
            roll = try c.decode(Double.self,forKey:.roll)
            yaw = try c.decode(Double.self,forKey:.yaw)
            pitch = try c.decode(Double.self,forKey:.pitch)
            guard abs(center.x) <= 65536, abs(center.y) <= 65536,
                  (0.001...65536).contains(span), abs(roll) <= .pi/2,
                  abs(yaw) <= .pi, abs(pitch) <= .pi else {throw invalidCalibration(decoder)}
        } catch {throw invalidCalibration(decoder)}
    }
}

extension FollowDrift: Codable {
    init(from decoder:Decoder) throws {
        do {
            let c = try decoder.container(keyedBy:CodingKeys.self)
            origin = try c.decode(HeadPose.self,forKey:.origin)
            height = try c.decode(HeightEvidence.self,forKey:.height)
            x = try c.decodeIfPresent(Axis.self,forKey:.x)
            y = try c.decodeIfPresent(Axis.self,forKey:.y)
            guard [x,y].compactMap({$0}).allSatisfy({axis in
                axis.weights.count == 6 && axis.bounds.count == 6 &&
                axis.weights.allSatisfy({abs($0) <= 1.5}) &&
                axis.bounds.allSatisfy({(0...0.32).contains($0)})
            }) else {throw invalidCalibration(decoder)}
        } catch {throw invalidCalibration(decoder)}
    }
}

extension FollowSeats: Codable {
    init(from decoder:Decoder) throws {
        do {
            let c = try decoder.container(keyedBy:CodingKeys.self)
            seats = try c.decode([Seat].self,forKey:.seats)
            guard (1...4).contains(seats.count), seats.allSatisfy({
                $0.index == 0 && abs($0.offset.x) <= 1 && abs($0.offset.y) <= 0.22
            }) else {throw invalidCalibration(decoder)}
        } catch {throw invalidCalibration(decoder)}
    }
}
