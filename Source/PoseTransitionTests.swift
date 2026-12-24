#if SELFTEST
import Foundation

// Compare the unchanged, instantaneous 2.11 sample with that *same* sample
// after an independently generated approach. No labels go to the estimator.
struct PoseScores {
    var errors = [Double](),movement = [Double]()
    var hits = 0,missing = 0,adjusted = 0
    mutating func record(_ estimate:CGPoint?,target:CGPoint,neutral:CGPoint,applied:Bool = false) {
        guard let p = estimate else {missing += 1;return}
        errors.append(hypot((p.x-target.x)*1600,(p.y-target.y)*1000))
        movement.append(hypot((p.x-neutral.x)*1600,(p.y-neutral.y)*1000))
        if abs(p.y-target.y)<0.015 {hits += 1}
        if applied {adjusted += 1}
    }
    func report(_ name:String) {
        print("POSTURE",name,"n",errors.count+missing,"adjust",adjusted,"abs",average(errors),
              "max",errors.max() ?? 0,"drift",average(movement),"hits",hits,"missing",missing)
    }
}

struct PoseReplay {
    let fit:FollowCalibration.Fit
    var pose = FollowPoseTracker()
    var ring = FollowTracker()
    mutating func sample(_ eye:EyeSample,at t:Double)->(point:CGPoint?,ring:CGPoint?) {
        let p = pose.observe(eye.row.flatMap(fit.map.projected),pose:eye.pose,drift:fit.drift,
                             seats:fit.seats,at:t,aspect:1.6)
        if pose.changedSeat {ring = FollowTracker()}
        return (p,ring.observe(p,at:t,aspect:1.6))
    }
}

struct NoisyApproach {
    var instant = PoseScores(),withMotion = PoseScores(),rendered = PoseScores(),changed = PoseScores()
    var beforeRing = PoseScores(),resumed = PoseScores(),noVariation = PoseScores()
    mutating func compare(fit:FollowCalibration.Fit,eye:EyeSample,old:CGPoint,
                          neutral:CGPoint,target:CGPoint,look:(CGPoint,Int,Double)->EyeSample) {
        var trial = PoseReplay(fit:fit)
        let single = trial.sample(eye,at:0)
        precondition(single.point == old)
        instant.record(single.point,target:target,neutral:neutral)
        trial = PoseReplay(fit:fit)
        var baseline = FollowTracker()
        func oldRing(_ input:EyeSample,at t:Double)->CGPoint? {
            let head = input.pose!
            let seat = fit.seats.nearest(head)
            let corrected = fit.drift.correct(fit.map.projected(input.row!)!,pose:head)
            let q = CGPoint(x:corrected.x+seat.offset.x,y:corrected.y+seat.offset.y)
            return baseline.observe(q,at:t,aspect:1.6)
        }
        for i in 0..<42 {
            let progress = min(1.0,max(0.0,Double(i-11)/18))
            let angle = 0.05*(1-cos(.pi*progress))
            let input = look(target,i,angle)
            _ = trial.sample(input,at:Double(i)/30)
            _ = oldRing(input,at:Double(i)/30)
        }
        let final = trial.sample(eye,at:42.0/30)
        beforeRing.record(oldRing(eye,at:42.0/30),target:target,neutral:neutral)
        withMotion.record(final.point,target:target,neutral:neutral,applied:trial.pose.adjusted)
        rendered.record(final.ring,target:target,neutral:neutral,applied:trial.pose.adjusted)
        let next = CGPoint(x:1-target.x,y:target.y > 0.5 ? 0.28:0.74)
        var last:CGPoint?
        for i in 43...56 {last = trial.sample(look(next,i,0.1),at:Double(i)/30).ring}
        changed.record(last,target:next,neutral:next,applied:trial.pose.adjusted)
        for varied in [false,true] {
            var cold = PoseReplay(fit:fit)
            for j in 0...78 {
                let a = varied ? 0.10+0.028*sin(Double(j)*Double.pi/18) : 0.10
                _ = cold.sample(look(target,j+400,a),at:Double(j)/30)
            }
            let result = cold.sample(eye,at:79.0/30)
            if varied {resumed.record(result.point,target:target,neutral:neutral,applied:cold.pose.adjusted)}
            else {noVariation.record(result.point,target:target,neutral:neutral,applied:cold.pose.adjusted)}
        }
    }
    func report() {
        noVariation.report("already tilted still")
        resumed.report("already tilted variation")
        beforeRing.report("previous ring")
        instant.report("unchanged single")
        withMotion.report("same last frame")
        rendered.report("ring after tilt")
        changed.report("next target")
        precondition(instant.hits == 0 && instant.missing == 0)
        precondition(noVariation.adjusted == 0 && noVariation.hits == 0 && noVariation.missing == 0)
        precondition(resumed.hits >= 75 && resumed.missing == 0 && beforeRing.missing == 0)
        precondition(withMotion.missing == 0 && rendered.missing == 0 && changed.missing == 0)
        precondition(withMotion.hits >= 75 && average(withMotion.errors)<average(instant.errors)/2)
        precondition(rendered.hits >= 80 && changed.hits >= 90)
        print("PASS replayed original unseen tilt: single frame unchanged, approach, displayed ring and target switch")
    }
}

// Separate synthetic profiles. Test the opposite sign, no bias, off-axis
// movement, target switches and a case where smooth eye movement is
// observationally indistinguishable from drift. No Fovea data.
func exercisePoseTransitions() {
    let origin = HeadPose(center:CGPoint(x:640,y:360),span:120,roll:0,yaw:0,pitch:0)
    func eye(_ p:CGPoint,_ pose:HeadPose)->EyeSample {
        let pair = [Double(p.x-0.5)*0.16,Double(p.y-0.5)*0.12]
        return EyeSample(row:pair+pair+Vec(repeating:0,count:80),milliseconds:0,pose:pose)
    }
    var calibration = FollowCalibration()
    for p in ScreenMap.full {
        for i in 0..<13 {calibration.add(eye(p,origin),at:0.3+Double(i)/25,since:0)}
        precondition(calibration.confirm(at:0.82))
    }
    let fit = calibration.finish(aspect:1.6)!
    precondition(!fit.drift.learned && !fit.secondSeat)
    exerciseBlinkTransitions(fit:fit,origin:origin,eye:eye)
    exerciseRecheckedBlink(origin:origin,eye:eye)
    for scenario in ["pitch","reverse","lean","mixed","none","jump","jumpOnly","gap","smooth","blink","rapid"] {
        var previous = PoseScores(),new = PoseScores(),fixedSlope = PoseScores(),later = PoseScores()
        for i in 0..<60 {
            let hz = [12,15,24,30][i%4]
            let sign:Double = i%3 == 1 ? -1:1
            let pitch = sign * (0.075+Double(i%6)*0.012)
            let p = CGPoint(x:0.2+Double(i%5)*0.15,y:0.22+Double(i%7)*0.084)
            let neutral = fit.map.projected(eye(p,origin).row!)!
            var replay = PoseReplay(fit:fit)
            var referenceRing = FollowTracker(),fixedRing = FollowTracker(),oldMotion = ReferenceMotion(holdNearLimit:false)
            var oldRing:CGPoint?,guessedRing:CGPoint?
            var last:CGPoint?,truth = p,old = p,angle = 0.0
            for j in 0...2*hz {
                let t = Double(j)/Double(hz)
                let f = max(0.0,min(1.0,(t-0.4)/0.72))
                let u = scenario == "rapid" ? (f < 0.5 ? 0.0:1.0) : f*f*(3-2*f)
                if scenario == "gap" && t > 0.49 && t < 1.08 {continue}
                if scenario == "blink" && abs(t-0.75)<0.045 {
                    let lost = replay.sample(EyeSample(row:nil,milliseconds:0),at:t)
                    precondition(lost.ring == nil && lost.point == nil)
                    oldMotion = ReferenceMotion(holdNearLimit:false);referenceRing = FollowTracker();fixedRing = FollowTracker();continue
                }
                var pose = origin
                let lean = scenario == "lean" || scenario == "mixed"
                let noise = sin(Double(j*13+i*43))*0.0018
                angle = scenario == "lean" ? 0:pitch*u
                pose.pitch = angle+noise
                if lean {pose.center.x += 21*u*sign;pose.center.y -= 10*u}
                let bias = (0.29+0.055*Double(i%5))*(scenario == "reverse" ? -1:1)
                var dy = bias*angle
                if ["none","smooth","jumpOnly"].contains(scenario) {dy = 0}
                if scenario == "lean" {dy = 0.032*u}
                truth = p
                if ["jump","jumpOnly"].contains(scenario) && f > 0.45 {truth.y += p.y>0.5 ? -0.19:0.19}
                if scenario == "smooth" {truth.y += bias*angle}
                let dx = lean ? 0.047*u*sign:0
                let measured = CGPoint(x:truth.x+dx+noise,y:truth.y+dy+0.0035*sin(Double(j+i)))
                let frame = eye(measured,pose)
                old = fit.map.projected(frame.row!)!
                let ok = oldMotion.accepts(pose,relativeTo:origin,at:t,follow:true)
                oldRing = referenceRing.observe(ok ? old:nil,at:t,aspect:1.6)
                let guessed = CGPoint(x:old.x,y:old.y-pose.pitch*0.35)
                guessedRing = fixedRing.observe(ok ? guessed:nil,at:t,aspect:1.6)
                last = replay.sample(frame,at:t).ring
            }
            let anchor = truth == p ? neutral:fit.map.projected(eye(truth,origin).row!)!
            previous.record(oldRing,target:truth,neutral:anchor)
            // Counterexample only. A common hard-coded gain can have the wrong sign.
            fixedSlope.record(guessedRing,target:truth,neutral:anchor)
            new.record(last,target:truth,neutral:anchor,applied:replay.pose.adjusted)
            if ["gap","rapid","smooth","blink","pitch","none"].contains(scenario) {
                for j in 1...3*hz {
                    let t = Double(j)/Double(hz)
                    let delta = pitch*0.24*sin(t*Double.pi*2/1.2)
                    var pose = origin;pose.pitch = pitch+delta
                    let bias = (scenario == "smooth" || scenario == "none") ? 0:(0.29+0.055*Double(i%5))*pose.pitch
                    let input = eye(CGPoint(x:truth.x,y:truth.y+bias+0.001*sin(Double(j+i))),pose)
                    last = replay.sample(input,at:2+t).ring
                }
                later.record(last,target:truth,neutral:anchor,applied:replay.pose.adjusted)
            }
        }
        print("POSTURE compare",scenario,"old/fixed",average(previous.errors),average(fixedSlope.errors))
        new.report(scenario)
        if !later.errors.isEmpty {later.report(scenario+" after variation")}
        precondition(new.missing == 0 && previous.missing == 0 && fixedSlope.missing == 0)
        if ["pitch","reverse","lean","mixed"].contains(scenario) {
            precondition(average(new.errors) < average(previous.errors)/2 && new.hits >= 50)
        }
        if ["none","jumpOnly","gap","rapid"].contains(scenario) {precondition(new.adjusted == 0)}
        if scenario == "jump" {precondition(new.hits >= 45)}
        if !later.errors.isEmpty {precondition(later.missing == 0 && later.hits >= 50)}
    }
    print("PASS unseen posture, reverse sign, no bias, jumps, recovery and control cases")
    exerciseUnseenProfiles(fit:fit,origin:origin)
}

private func exerciseBlinkTransitions(fit:FollowCalibration.Fit,origin:HeadPose,
                                      eye:(CGPoint,HeadPose)->EyeSample) {
    var down=origin
    down.pitch=0.10
    let lost=EyeSample(row:nil,milliseconds:0)
    var steady=PoseReplay(fit:fit)
    var interrupted=steady
    var before:CGPoint?
    for i in 0...60 {
        let t=Double(i)/30
        let f=min(1,max(0,(t-0.4)/0.72))
        var pose=origin
        pose.pitch=0.10*f*f*(3-2*f)
        let input=eye(CGPoint(x:0.5,y:0.5+pose.pitch/2),pose)
        before=steady.sample(input,at:t).ring
        if i==23 {precondition(!interrupted.pose.adjusted)}
        let result=interrupted.sample(i==23 ? lost:input,at:t)
        if i==60 {precondition(interrupted.pose.adjusted && abs(result.ring!.y-0.5)<0.015)}
    }
    precondition(steady.pose.adjusted && abs(before!.y-0.5)<0.015)
    for count in [4,6] {
        var trial=steady
        for i in 1...count {
            let gap=trial.sample(lost,at:2+Double(i)/30)
            precondition(gap.point==nil && gap.ring==nil)
        }
        let t=2+Double(count+1)/30
        for y in [0.5,0.74] {
            var recovered=trial
            let input=eye(CGPoint(x:0.5,y:y+0.05),down)
            let first=recovered.sample(input,at:t)
            precondition(first.ring==nil && abs(first.point!.y-y)<0.015)
            let second=recovered.sample(input,at:t+1.0/30)
            precondition(abs(second.ring!.y-y)<0.015 && recovered.pose.adjusted)
            if y==0.5 {precondition(abs(second.ring!.y-before!.y)<0.01)}
            precondition(recovered.pose.diagnostics.missingEyes==count &&
                         recovered.pose.diagnostics.shiftRevoked==0)
        }
    }
    var rejected=steady.pose
    let invalid=eye(CGPoint(x:50,y:50),down)
    precondition(rejected.observeEye(invalid,map:fit.map,drift:fit.drift,seats:fit.seats,
                                     at:2.03,aspect:1.6)==nil)
    precondition(rejected.diagnostics.outOfRange==1 && rejected.diagnostics.missingEyes==0)
    var absent=steady.pose
    var far=down
    far.yaw=0.24
    precondition(absent.observe(nil,pose:far,drift:fit.drift,seats:fit.seats,at:2.03,aspect:1.6)==nil)
    precondition(absent.diagnostics.missingEyes==1 && absent.diagnostics.outOfRange==1 &&
                 absent.diagnostics.shiftRevoked==1 && !absent.adjusted)
    for reason in ["long","silent","offPath","range","seat","calibration","reversal"] {
        var trial=steady
        var pose=down
        let point=CGPoint(x:0.5,y:0.55)
        switch reason {
        case "long":
            for i in 1...21 {_=trial.sample(lost,at:2+Double(i)/30)}
            precondition(!trial.pose.adjusted)
            precondition(trial.sample(eye(point,pose),at:2.75).point!.y>0.53)
        case "silent":
            _=trial.sample(eye(point,pose),at:2.71)
        case "seat":
            var seats=fit.seats
            seats.save(down,offset:.zero)
            _=trial.pose.observe(point,pose:down,drift:fit.drift,seats:seats,at:2.03,aspect:1.6)
        case "calibration":
            trial.pose.reset()
            trial.pose.reset()
        case "reversal":
            for i in 1...90 {
                pose.pitch=0.10+0.028*sin(Double(i)*Double.pi/18)
                _=trial.sample(eye(point,pose),at:2+Double(i)/30)
            }
        default:
            _=trial.sample(lost,at:2.03)
            pose.yaw=reason=="range" ? 0.24:0.06
            let result=trial.sample(eye(point,pose),at:2.2)
            if reason=="range" {precondition(result.point==nil && trial.pose.diagnostics.outOfRange==1)}
        }
        precondition(!trial.pose.adjusted && trial.pose.diagnostics.shiftRevoked==1,reason)
    }
    print("PASS 4/6 missing frames, two-frame target change and single revocation per invalidation")
}

private func exerciseRecheckedBlink(origin:HeadPose,eye:(CGPoint,HeadPose)->EyeSample) {
    // Calibration and later repeated motion imply opposite corrections.
    var calibration=FollowCalibration()
    for p in ScreenMap.full {
        for j in -8...8 {
            var pose=origin
            pose.pitch=0.031*Double(j)/8
            let point=CGPoint(x:p.x,y:p.y-0.43*pose.pitch)
            calibration.add(eye(point,pose),at:0.28+Double(j+8)/30,since:0)
        }
        precondition(calibration.confirm(at:0.84))
    }
    let fit=calibration.finish(aspect:1.6)!
    var trial=PoseReplay(fit:fit)
    var down=origin
    down.pitch=0.09
    func input(_ pose:HeadPose)->EyeSample {
        eye(CGPoint(x:0.5,y:0.5+0.5*pose.pitch),pose)
    }
    var before:CGPoint?
    for i in 0...90 {
        var pose=down
        if i<72 {pose.pitch += 0.024*cos(Double(i)*Double.pi/18)}
        before=trial.sample(input(pose),at:Double(i)/30).ring
    }
    // With a valid pitch response, usedPitch directly tests the rechecked gate.
    precondition(fit.drift.height.response(at:down,near:fit.seats.nearest(down).pose) != nil)
    precondition(trial.pose.adjusted && !trial.pose.usedPitch)
    _=trial.sample(EyeSample(row:nil,milliseconds:0),at:3.2)
    var expired=trial
    _=trial.sample(input(down),at:3.23)
    let after=trial.sample(input(down),at:3.26)
    precondition(trial.pose.adjusted && !trial.pose.usedPitch && abs(after.ring!.y-before!.y)<0.01)
    var away=down
    away.yaw=0.055
    _=trial.sample(input(away),at:3.30)
    precondition(trial.pose.usedPitch)
    _=expired.sample(input(down),at:3.7)
    precondition(expired.pose.usedPitch && !expired.pose.adjusted)

    // Switching seats with close offsets (< 0.05) while a transient shift is
    // active must revoke the shift and signal changedSeat so the old ring is cleared.
    var seats = FollowSeats(origin:origin)
    var alt = origin
    alt.yaw = 0.09
    seats.save(alt,offset:CGPoint(x:0,y:-0.01))
    var seatTrial = FollowPoseTracker()
    var ring = FollowTracker()
    var lastRing:CGPoint?
    for i in 0...40 {
        let u = min(1.0,Double(i)/24.0)
        var p = origin
        p.pitch = 0.10*u
        let raw = CGPoint(x:0.5,y:0.5+0.05*u)
        let q = seatTrial.observe(raw,pose:p,drift:fit.drift,seats:seats,at:Double(i)/30,aspect:1.6,useEvidence:false)
        lastRing = ring.observe(q,at:Double(i)/30,aspect:1.6)
    }
    precondition(seatTrial.adjusted && lastRing != nil)
    let beforeRevoke = seatTrial.diagnostics.shiftRevoked
    let switchPoint = CGPoint(x:0.5,y:0.55)
    let firstAlt = seatTrial.observe(switchPoint,pose:alt,drift:fit.drift,seats:seats,at:41.0/30,aspect:1.6,useEvidence:false)
    precondition(seatTrial.changedSeat && !seatTrial.adjusted && seatTrial.diagnostics.shiftRevoked == beforeRevoke+1)
    if seatTrial.changedSeat {ring = FollowTracker()}
    precondition(ring.observe(firstAlt,at:41.0/30,aspect:1.6) == nil)
    let secondAlt = seatTrial.observe(switchPoint,pose:alt,drift:fit.drift,seats:seats,at:42.0/30,aspect:1.6,useEvidence:false)
    let landed = ring.observe(secondAlt,at:42.0/30,aspect:1.6)
    precondition(landed != nil && abs(landed!.y-0.54) < 0.01)
}
#endif
