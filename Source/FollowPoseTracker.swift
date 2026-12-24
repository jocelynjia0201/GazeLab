import Foundation

struct FollowDiagnostics {
    var missingEyes = 0
    var outOfRange = 0
    var unsettled = 0
    var staleTimeout = 0
    var shiftRevoked = 0
    var missingAuxiliary = 0
}

// Only the passive blue ring uses this transient estimate. Never update the
// calibration, save a seat, snap to a control or authorize a click with it.
struct FollowPoseTracker {
    private(set) var diagnostics = FollowDiagnostics()
    private var previousSeat:Int?
    mutating func reset() {
        var totals = diagnostics
        if adjusted {totals.shiftRevoked += 1}
        self = FollowPoseTracker()
        diagnostics = totals
    }
    mutating func timeout() {
        diagnostics.staleTimeout += 1
    }
    mutating func recordAuxiliary(_ votes:PoseVotes?) {
        if votes == nil {diagnostics.missingAuxiliary += 1}
    }
    private var motion = ReferenceMotion()
    private var transition = PoseTransition()
    private var previousOffset = CGPoint.zero
    private(set) var paused = false
    private(set) var approximate = false
    private(set) var changedSeat = false
    var adjusted:Bool {transition.active}

    private(set) var repairedEye = false
    private(set) var usedPitch = false
    private(set) var vetoed = false
#if SELFTEST
    private(set) var fullPoint:CGPoint?
#endif
    mutating func observeEye(_ eye:EyeSample,map:ScreenMap,drift:FollowDrift,seats:FollowSeats,
                             at time:Double,aspect:Double)->CGPoint? {
        let original = eye.row.flatMap(map.projected)
        let repaired = eye.row.flatMap(drift.height.repair).flatMap(map.projected)
        // A rejected projection is not a missing pair of eyes.
        if eye.row != nil && original == nil && repaired == nil {
            diagnostics.outOfRange += 1
            reset()
            // A large posture change can invalidate the 2D projection itself.
            if let pose=eye.pose {
                let base=seats.nearest(pose).pose
                paused = !ReferenceMotion.inRange(pose,relativeTo:base) ||
                         !drift.supported(pose,near:base,aspect:aspect)
            }
            return nil
        }
        let value = observe(repaired ?? original,pose:eye.pose,drift:drift,seats:seats,
                            at:time,aspect:aspect,useEvidence:true)
        repairedEye = repaired != nil && value != nil
        if repairedEye {approximate = true}
        return value
    }

    private mutating func missing(at time:Double) {
        motion.missingFollowFrame()
        let hadShift = adjusted
        transition.missing(at:time)
        if hadShift && !adjusted {diagnostics.shiftRevoked += 1}
    }

    mutating func observe(_ raw:CGPoint?,pose:HeadPose?,drift:FollowDrift,seats:FollowSeats,
                          at time:Double,aspect:Double,useEvidence:Bool = true)->CGPoint? {
        paused = false;changedSeat = false;usedPitch = false;vetoed = false
#if SELFTEST
        fullPoint = nil
#endif
        guard time.isFinite,aspect.isFinite,aspect > 0 else {
            reset();return nil
        }
        if raw == nil {diagnostics.missingEyes += 1}
        guard let pose else {
            missing(at:time)
            return nil
        }
        guard pose.span > 0 else {
            diagnostics.outOfRange += 1
            reset();paused = true;return nil
        }
        let seat = seats.nearest(pose)
        if hypot(previousOffset.x-seat.offset.x,previousOffset.y-seat.offset.y) > 0.05 {
            reset()
            changedSeat = true
        } else if let previousSeat,previousSeat != seat.index {
            // Blended offsets may barely change when the nearest seat switches.
            if adjusted {
                diagnostics.shiftRevoked += 1
                changedSeat = true
            }
            transition = PoseTransition()
        }
        previousSeat = seat.index
        previousOffset = seat.offset
        let supported = ReferenceMotion.inRange(pose,relativeTo:seat.pose) &&
                        drift.supported(pose,near:seat.pose,aspect:aspect)
        if raw == nil && supported {
            missing(at:time)
            return nil
        }
        let hadShift = adjusted
        defer {if hadShift && !adjusted {diagnostics.shiftRevoked += 1}}
        let settled = motion.accepts(pose,relativeTo:seat.pose,at:time,follow:true)
        guard supported,let raw else {
            diagnostics.outOfRange += 1
            transition = PoseTransition();paused = true;return nil
        }
        approximate = drift.approximate(pose,near:seat.pose)
        let gain = useEvidence ? drift.height.response(at:pose,near:seat.pose) : nil
        var withoutPitch = pose
        withoutPitch.pitch = seat.pose.pitch
        let mapped = drift.correct(raw,pose:pose)
        let p = CGPoint(x:mapped.x+seat.offset.x,y:mapped.y+seat.offset.y)
        // Frames during a continuous movement are evidence for the trajectory,
        // but cannot bypass the settling or display bounds checks.
        var q = transition.correct(p,pose:pose,seat:seat.pose,at:time,aspect:aspect)
        if let gain,!transition.rechecked {
            // Replace only the pitch contribution. Preserve explicit seat
            // offsets and all other corrections. No double subtraction.
            let base = drift.correct(raw,pose:withoutPitch).y+seat.offset.y
            let y = base-gain*(pose.pitch-seat.pose.pitch)
            if (0...1).contains(y),abs(y-base)<0.10 {
#if SELFTEST
                if settled {fullPoint = CGPoint(x:q.x,y:y)}
#endif
                // Outside observed pitch, do not extrapolate the entire
                // learned gain on top of an already calibrated correction.
                // Limit the extra spatial shift to 0.5% of screen height.
                let extra = max(-0.005,min(0.005,y-p.y))
                let candidate = gain == 0 ? y : p.y+extra
                if (0...1).contains(candidate) {
                    vetoed = transition.active && abs(q.y-candidate)>0.015
                    q.y = candidate
                    usedPitch = true
                }
            }
        }
        if transition.active || usedPitch {approximate = true}
        guard settled else {diagnostics.unsettled += 1;paused = true;return nil}
        guard let point=PassiveRing.screenPoint(q) else {diagnostics.outOfRange += 1;return nil}
        return point
    }
}

// A single frame cannot separate a new gaze target from an unseen head bias.
// Estimate only a *change* in bias along a continuously observed movement.
// Coordinates use screen height for both axes. No target information is input.
private struct PoseTransition {
    private struct Frame {
        let t:Double
        let head:Vec
        let point:CGPoint
    }
    private struct Shift {
        let start:Vec
        let direction:Vec
        let offset:CGPoint
        func fraction(_ v:Vec)->(value:Double,offPath:Double) {
            var projection = 0.0,length = 0.0,travel = 0.0
            for k in direction.indices {
                let d = v[k]-start[k]
                projection += direction[k]*d
                length += direction[k]*direction[k]
                travel += d*d
            }
            let u = projection/length
            return (u,sqrt(max(0,travel-u*projection)))
        }
    }
    private var frames = [Frame]()
    private var shift:Shift?
    private var lastTime = -Double.infinity
    private var checkedAt:Vec?
    var rechecked:Bool {checkedAt != nil}
    var active:Bool {shift != nil}

    mutating func missing(at time:Double) {
        expire(at:time)
    }

    private mutating func expire(at time:Double) {
        // Only valid measurements advance lastTime. A confirmed bias can
        // survive a blink, but cannot join two separate motion tracks.
        if !time.isFinite || time <= lastTime || time-lastTime >= 0.65 {
            self = PoseTransition()
        } else if time-lastTime >= FollowTracker.lifetime {
            frames.removeAll(keepingCapacity:true)
        }
    }

    mutating func correct(_ p:CGPoint,pose:HeadPose,seat:HeadPose,at time:Double,aspect:Double)->CGPoint {
        // Subtract the part of the motion already explained by the stored seats.
        let v:Vec = [(pose.center.x-seat.center.x)/seat.span*0.6,
                     (pose.center.y-seat.center.y)/seat.span*0.6,
                     pose.yaw-seat.yaw,pose.pitch-seat.pitch,pose.roll-seat.roll,
                     (pose.span-seat.span)/seat.span]
        expire(at:time)
        lastTime = time
        guard v.allSatisfy(\.isFinite),p.x.isFinite,p.y.isFinite else {self = PoseTransition();return p}
        // Store only the unadjusted residual. Never train on a corrected
        // output, including while checking a previously inferred shift.
        frames.removeAll {time-$0.t > 1.55}
        frames.append(Frame(t:time,head:v,point:CGPoint(x:p.x*aspect,y:p.y)))
        if frames.count > 64 {frames.removeFirst()}
        if let checkedAt,zip(v,checkedAt).reduce(0.0, { $0+pow($1.0-$1.1,2) }) > 0.045*0.045 {
            self.checkedAt = nil
        }
        if shift == nil {shift = estimate(frames) ?? denoisedEstimate()}
        if let local = localMotion() {
            // A change that fails to recur in a later back-and-forth
            // movement can be actual gaze motion. Withdraw that estimate.
            checkedAt = local.direction
            shift = hypot(local.offset.x,local.offset.y) >= 0.023 ? local:nil
            frames.removeAll(keepingCapacity:true)
        }
        guard let shift else {return p}
        let (u,offPath) = shift.fraction(v)
        // Do not apply the correction at unrelated positions or extrapolate
        // beyond the observed end. Keep tracking eye changes at the new seat.
        guard u > 0.12,u < 1.40,offPath < 0.042 else {
            self.shift = nil;return p
        }
        let weight = min(1.08,u)
        return CGPoint(x:p.x-weight*shift.offset.x/aspect,y:p.y-weight*shift.offset.y)
    }

    private func mean(_ samples:ArraySlice<Frame>)->CGPoint {
        CGPoint(x:average(samples.map{Double($0.point.x)}),y:average(samples.map{Double($0.point.y)}))
    }
    private func head(_ samples:ArraySlice<Frame>)->Vec {
        samples.first!.head.indices.map { k in average(samples.map{$0.head[k]}) }
    }
    private func slope(_ samples:ArraySlice<Frame>,along candidate:Shift)->CGPoint? {
        guard samples.count >= 4 else {return nil}
        let u = samples.map {candidate.fraction($0.head).value}
        guard u.max()!-u.min()! > 0.26 else {return nil}
        let center = mean(samples),mid = average(u)
        var xx = 0.0,dx = 0.0,dy = 0.0
        for (value,sample) in zip(u,samples) {
            let h = value-mid
            xx += h*h
            dx += h*(sample.point.x-center.x);dy += h*(sample.point.y-center.y)
        }
        return CGPoint(x:dx/xx,y:dy/xx)
    }

    // No view of the original transition? Use two later sweeps near the
    // new posture. Both must show the same coupling, independently. With
    // no variation, there is no way to infer either the sign or the gain.
    private func localMotion()->Shift? {
        guard let end = frames.last else {return nil}
        let raw = frames.drop(while:{$0.t < end.t-1.32})
        guard raw.count >= 14,end.t-raw.first!.t > 1.02 else {return nil}
        // Estimate slow changes from short local averages. Keep instantaneous
        // gaze for display, and reject a target jump BEFORE any averaging.
        let direction = head(raw)
        let length = sqrt(direction.reduce(0){$0+$1*$1})
        guard (0.065...0.23).contains(length) else {return nil}
        let base = Vec(repeating:0,count:direction.count)
        let path = Shift(start:base,direction:direction,offset:.zero)
        var filtered = [Frame]()
        for i in raw.indices {
            if i > raw.startIndex {
                let a = raw[i-1].point,b = raw[i].point
                guard hypot(a.x-b.x,a.y-b.y)<0.035 else {return nil}
            }
            if raw.count >= 22 {
                guard i > raw.startIndex,i < raw.endIndex-1 else {continue}
                let local = raw[(i-1)...(i+1)]
                filtered.append(Frame(t:raw[i].t,head:head(local),point:mean(local)))
            } else {filtered.append(raw[i])}
        }
        let data = filtered[...]
        let split = data.startIndex+data.count/2
        let left = data[..<split],right = data[split...]
        let travel1 = path.fraction(left.last!.head).value-path.fraction(left.first!.head).value
        let travel2 = path.fraction(right.last!.head).value-path.fraction(right.first!.head).value
        guard travel1*travel2 < 0,min(abs(travel1),abs(travel2)) > 0.23,
              let first = slope(left,along:path),let second = slope(right,along:path),
              let delta = slope(data,along:path) else {return nil}
        let size = hypot(delta.x,delta.y)
        guard size < 0.12,hypot(first.x-second.x,first.y-second.y) < max(0.012,0.40*size) else {return nil}
        let center = mean(data)
        let mid = average(data.map{path.fraction($0.head).value})
        var error = 0.0,signal = 0.0
        for sample in data {
            let (u,offPath) = path.fraction(sample.head)
            guard (0.62...1.38).contains(u),offPath < 0.018 else {return nil}
            let dx = sample.point.x-center.x,dy = sample.point.y-center.y
            let residual = hypot(dx-(u-mid)*delta.x,dy-(u-mid)*delta.y)
            guard residual < 0.012 else {return nil}
            error += residual*residual
            signal += dx*dx+dy*dy
        }
        guard size < 0.010 || (size >= 0.023 && error < signal*0.3) else {return nil}
        return Shift(start:base,direction:direction,offset:delta)
    }

    // A second pass for noisy but uninterrupted approaches. Only adjacent
    // samples from the same fixation may contribute. Never fill a long gap
    // or smooth a sudden target jump into a spurious gradual correction.
    private func denoisedEstimate()->Shift? {
        guard frames.count >= 14,let end = frames.last,
              end.head.reduce(0,{$0+$1*$1}) >= 0.055*0.055 else {return nil}
        var smoothed = [Frame]()
        for i in 1..<frames.count {
            let a = frames[i-1],b = frames[i]
            guard b.t-a.t <= 0.095,hypot(b.point.x-a.point.x,b.point.y-a.point.y)<0.05 else {return nil}
            if i == frames.count-1 {break}
            let region = frames[(i-1)...(i+1)]
            smoothed.append(Frame(t:b.t,head:head(region),point:mean(region)))
        }
        return estimate(smoothed)
    }

    private func estimate(_ frames:[Frame])->Shift? {
        guard let end = frames.last,frames.count >= 10 else {return nil}
        func norm(_ a:Vec)->Double {sqrt(a.reduce(0){$0+$1*$1})}
        func distance(_ p:CGPoint,_ q:CGPoint)->Double {hypot(p.x-q.x,p.y-q.y)}
        guard norm(end.head) >= 0.055,
              let lastNear = frames.lastIndex(where:{norm($0.head)<0.018}) else {return nil}
        let start = frames[...lastNear].drop(while:{$0.t < frames[lastNear].t-0.25})
        let finish = frames.drop(while:{$0.t < end.t-0.17})
        guard start.count >= 3,finish.count >= 3,
              frames[lastNear].t-start.first!.t >= 0.13,end.t-finish.first!.t >= 0.095,
              finish.first!.t-frames[lastNear].t >= 0.14 else {return nil}
        let a = head(start),b = head(finish),direction = zip(b,a).map(-)
        let from = mean(start),to = mean(finish)
        let offset = CGPoint(x:to.x-from.x,y:to.y-from.y)
        let size = hypot(offset.x,offset.y)
        guard norm(direction) >= 0.052,
              start.allSatisfy({norm($0.head)<0.025 && distance($0.point,from)<0.023}),
              finish.allSatisfy({norm(zip($0.head,b).map(-))<0.009 && distance($0.point,to)<0.022}) else {return nil}
        let candidate = Shift(start:a,direction:direction,offset:offset)
        var bins = Set<Int>(),last = 0.0,count = 0
        var residual = 0.0,energy = 0.0,worst = 0.0
        var split:Int?
        // Check head progression independently of gaze. A single abrupt
        // gaze switch is not a head bias. Estimate each side separately.
        for i in (lastNear+1)..<frames.endIndex {
            let sample = frames[i]
            if distance(sample.point,frames[i-1].point)>0.065 {
                guard split == nil else {return nil}
                split = i
            }
            if sample.t >= finish.first!.t {continue}
            let (u,offPath) = candidate.fraction(sample.head)
            guard offPath < 0.022,u >= last-0.13,u-last < 0.42,u < 1.14 else {return nil}
            last = u
            let expected = CGPoint(x:from.x+u*offset.x,y:from.y+u*offset.y)
            let error = distance(sample.point,expected)
            worst = max(worst,error)
            if u > 0.12 && u < 0.90 {
                bins.insert(Int(u*4))
                count += 1;residual += error*error;energy += u*u*size*size
            }
        }
        guard bins.count >= 3,count >= 4 else {return nil}
        if let split {
            // Fit the change per unit of head travel, allowing different
            // gaze origins. A target jump alone must yield zero drift.
            guard let left = slope(frames[start.startIndex..<split],along:candidate),
                  let right = slope(frames[split...],along:candidate) else {return nil}
            let delta = CGPoint(x:(left.x+right.x)/2,y:(left.y+right.y)/2)
            let amount = hypot(delta.x,delta.y)
            guard (0.023...0.135).contains(amount),distance(left,right)<0.65*amount else {return nil}
            return Shift(start:a,direction:direction,offset:delta)
        }
        guard (0.023...0.135).contains(size),worst < 0.022,residual < 0.45*energy else {return nil}
        return candidate
    }
}
