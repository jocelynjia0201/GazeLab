#if SELFTEST
import Foundation

private let seated = HeadPose(center:CGPoint(x:640,y:360),span:120,roll:0,yaw:0,pitch:0)

private struct RingCounts {
    var shown = 0,hits = 0,harmed = 0,fixed = 0,errors = [Double]()
    mutating func add(_ p:CGPoint?,target:CGPoint,base:CGPoint?) {
        let before = base.map{abs($0.y-target.y)<0.015}
        let hit = p.map{abs($0.y-target.y)<0.015}
        if before == true && hit == false {harmed += 1}
        if before == false && hit == true {fixed += 1}
        if let p {
            shown += 1
            if hit == true {hits += 1}
            errors.append(hypot((p.x-target.x)*1600,(p.y-target.y)*1000))
        }
    }
    var result:String {"\(shown)/\(hits)/\(harmed)/\(fixed) err=\(String(format:"%.1f",average(errors)))"}
}

// All three policies share the same input, reference seats, display gates,
// frame rate and smoothing. Labels are provided only to score the outputs.
private struct Challenge {
    let fit:FollowCalibration.Fit
    var direct = FollowTracker(),old = PoseReplayHolder(),current = PoseReplayHolder()
    var motion = ReferenceMotion()
    var fullRing = FollowTracker()
    struct PoseReplayHolder {
        var tracker = FollowPoseTracker()
        var ring = FollowTracker()
        var prediction:CGPoint?
        mutating func run(_ input:EyeSample,_ fit:FollowCalibration.Fit,_ time:Double,_ enabled:Bool)->CGPoint? {
            let p:CGPoint?
            if enabled {
                p = tracker.observeEye(input,map:fit.map,drift:fit.drift,seats:fit.seats,at:time,aspect:1.6)
            } else {
                p = tracker.observe(input.row.flatMap(fit.map.projected),pose:input.pose,drift:fit.drift,
                                    seats:fit.seats,at:time,aspect:1.6,useEvidence:false)
            }
            prediction = p
            if tracker.changedSeat {ring = FollowTracker()}
            return ring.observe(p,at:time,aspect:1.6)
        }
    }
    mutating func sample(_ input:EyeSample,_ time:Double)->[CGPoint?] {
        let pose = input.pose!,seat = fit.seats.nearest(pose)
        let ok = motion.accepts(pose,relativeTo:seat.pose,at:time,follow:true)
        let raw = input.row.flatMap(fit.map.projected)!
        let mapped = fit.drift.correct(raw,pose:pose)
        let p = CGPoint(x:mapped.x+seat.offset.x,y:mapped.y+seat.offset.y)
        let base = direct.observe(ok && fit.drift.supported(pose,near:seat.pose,aspect:1.6) ? p:nil,at:time,aspect:1.6)
        let previous = old.run(input,fit,time,false)
        let updated = current.run(input,fit,time,true)
        if current.tracker.changedSeat {fullRing = FollowTracker()}
        let alt = current.tracker.fullPoint ?? current.prediction
        let unbounded = fullRing.observe(alt,at:time,aspect:1.6)
        return [base,previous,updated,unbounded]
    }
}

private func reading(_ p:CGPoint,pitch:Double,texture:Double? = nil,left:Double = 0,right:Double = 0)->EyeSample {
    var pose = seated
    pose.pitch = pitch
    let x = Double(p.x-0.5)*0.16,y = Double(p.y-0.5)*0.12
    var row:Vec = [x,y+left*0.12,x,y+right*0.12]
    // Pixel fixture, no face. Keep the synthetic dark disc separate from
    // the detector's reported pupil so either source can fail independently.
    if let texture {
        let cx = 40.0+x*60,cy = 24.0+(texture-0.5)*7.2
        var bytes = [UInt8](repeating:195,count:80*48*4)
        for j in 12...36 {
            for i in 19...61 {
                let d = pow((Double(i)-cx)/6.0,2)+pow((Double(j)-cy)/4.5,2)
                bytes[(j*80+i)*4+1] = UInt8(195-155*exp(-d/2))
            }
        }
        let outline = [CGPoint(x:10,y:24),CGPoint(x:70,y:24),CGPoint(x:40,y:32),CGPoint(x:40,y:16)]
        func extract(_ delta:Double)->(Vec,Vec) {
            let reported = CGPoint(x:cx,y:24-(y+delta*0.12)*60)
            return bytes.withUnsafeBufferPointer {
                eyeFeatures(outline,pupil:reported,bytes:$0.baseAddress!,w:80,h:48,stride:320)!
            }
        }
        let l = extract(left),r = extract(right)
        row = l.0+r.0+l.1+r.1
    } else {row += Vec(repeating:0,count:80)}
    return EyeSample(row:row,milliseconds:0,pose:pose)
}

private func training(gain:Double?,texture:Bool = false,wrong:Bool = false)->FollowCalibration.Fit {
    var session = FollowCalibration()
    for (k,p) in ScreenMap.full.enumerated() {
        for j in 0...16 {
            let phi = Double(j-8)/8
            let angle = gain == nil ? 0:0.031*phi
            let tilt = (gain ?? 0)*angle*(wrong && k%2 == 0 ? -1:1)
            let q = CGPoint(x:p.x,y:p.y+tilt+0.0012*sin(Double(j*7+k)))
            session.add(reading(q,pitch:angle,texture:texture ? q.y:nil),at:0.28+Double(j)/30,since:0)
        }
        precondition(session.confirm(at:0.84))
    }
    return session.finish(aspect:1.6)!
}

private func checkRecoveryBoundary() {
    // Exact affected cases from PoseTransitionTests:183. Validate the last
    // two consecutive positions, not only the last motion gate.
    let fit = training(gain:nil)
    for i in [4,16,28,40,52] {
        let target = CGPoint(x:0.2+Double(i%5)*0.15,y:0.22+Double(i%7)*0.084)
        var test = Challenge(fit:fit)
        for j in 0...60 {
            let t = Double(j)/12
            let f = max(0.0,min(1.0,(t-0.4)/0.72))
            let angle = j <= 24 ? -0.123*f*f*(3-2*f)+sin(Double(j*13+i*43))*0.0018
                : -0.123*(1+0.24*sin((t-2)*Double.pi*2/1.2))
            let dots = test.sample(reading(target,pitch:angle),t)
            if j >= 59 {precondition(!test.current.tracker.paused)}
            if j == 60 {
                guard let p = dots[2] else {preconditionFailure("boundary ring missing")}
                precondition(abs(p.y-target.y)<0.015)
            }
        }
    }
    print("PASS 183 boundary: all five 12 Hz returns supply two consecutive estimates and the correct row")
}

@MainActor func exerciseHeightEvidence() {
    checkRecoveryBoundary()
    let flat = training(gain:nil),known = training(gain:0.43),zero = training(gain:0)
    let reverse = training(gain:-0.43),weak = training(gain:0.43,wrong:true)
    let texture = training(gain:nil,texture:true)
    for name in ["still","stillClean","fixed","smooth","supportedStill","supportedSmooth","reverse",
                 "jitter","jitterOnly","inconsistent","unilateral","patchOnly","bothPupils","dropout","signFlip","gone","appears","outOfRange"] {
        let setup:FollowCalibration.Fit
        switch name {
        case "supportedStill","signFlip","jitter","gone","outOfRange":setup = known
        case "supportedSmooth","jitterOnly","appears":setup = zero
        case "reverse":setup = reverse
        case "inconsistent":setup = weak
        case "patchOnly","unilateral","bothPupils","dropout":setup = texture
        default:setup = flat
        }
        var stats = Array(repeating:RingCounts(),count:4)
        var againstOld = RingCounts(),first = RingCounts(),later = RingCounts()
        var pitchUsed = 0,eyesUsed = 0,veto = 0,fallback = 0,different = 0
        for i in 0..<100 {
            let x = 0.12+0.19*Double(i%5),y = 0.13+0.18*Double(i/5%5)
            let tilt = (i%2 == 0 ? 1.0:-1.0)*(name == "outOfRange" ? 0.24:(0.079+Double(i%5)*0.005))
            let moving = ["fixed","smooth","supportedSmooth","appears"].contains(name)
            let hz = [12,15,24,30][i%4]
            let n = moving ? hz*2:hz
            var run = Challenge(fit:setup)
            var points = [CGPoint?]()
            var target = CGPoint(x:x,y:y)
            for j in 0...n {
                let f = min(1.0,max(0.0,(Double(j)/Double(hz)-0.4)/0.75))
                let angle = tilt*(moving ? f*f*(3-2*f):1.0)
                let shift = angle*0.43
                let jitter = name.hasPrefix("jitter") ? 0.010:0.001
                let noise = jitter*sin(Double(7*i+11*j))
                let textureCase = ["unilateral","patchOnly","bothPupils","dropout"].contains(name)
                let biased = ["still","fixed","smooth","supportedStill","supportedSmooth","jitter","inconsistent","appears"].contains(name)
                let sign:Double = biased ? 1:(["reverse","signFlip"].contains(name) ? -1:0)
                var q = CGPoint(x:x,y:y+sign*shift+noise)
                if ["smooth","supportedSmooth","stillClean"].contains(name) {
                    // Same observations as a stationary gaze with pose bias.
                    target.y = y+shift
                    q.y = y+shift+noise
                }
                let corruption = angle*1.12
                let unilateral = name == "unilateral" || name == "dropout"
                let a = (unilateral && i%3 == 0) || name == "bothPupils" ? corruption:0
                let b = (unilateral && i%3 != 0) || name == "bothPupils" ? corruption:0
                let patch = textureCase && name != "dropout" ? y+(name == "patchOnly" ? corruption:0):nil
                let input = reading(q,pitch:angle,texture:patch,left:a,right:b)
                points = run.sample(input,Double(j)/Double(hz))
                if j == 0 {first.add(points[2],target:target,base:points[0])}
                if ["still","stillClean","fixed","smooth"].contains(name) {
                    let twin = reading(CGPoint(x:x,y:y+shift+noise),pitch:angle)
                    precondition(input.row == twin.row && input.pose!.pitch == twin.pose!.pitch)
                }
            }
            againstOld.add(points[2],target:target,base:points[1])
            for k in stats.indices {stats[k].add(points[k],target:target,base:points[0])}
            if run.current.tracker.usedPitch {pitchUsed += 1}
            if run.current.tracker.repairedEye {eyesUsed += 1}
            if run.current.tracker.vetoed {veto += 1}
            if !run.current.tracker.usedPitch && !run.current.tracker.repairedEye {fallback += 1}
            if points[2] != points[1] {different += 1}
            if ["appears","supportedSmooth","smooth","fixed"].contains(name) {
                for j in 1...3*hz {
                    let t = Double(j)/Double(hz)
                    let angle = tilt*(1+0.26*sin(2*Double.pi*t/1.2))
                    let bias = ["appears","fixed"].contains(name) ? 0.43*angle:0
                    let measured = CGPoint(x:x,y:target.y+bias+0.001*sin(Double(j)))
                    points = run.sample(reading(measured,pitch:angle),2+t)
                }
                later.add(points[2],target:target,base:points[0])
            }
        }
        precondition(first.shown == 0)
        print("HEIGHT",name,stats.map(\.result),"vs212",againstOld.harmed,againstOld.fixed,"pitch/eye/veto/fallback/diff",pitchUsed,eyesUsed,veto,fallback,different)
        if later.shown > 0 {print("RECHECK",name,later.result)}
        fflush(stdout)
        if name == "unilateral" {precondition(eyesUsed == 100 && stats[2].hits > stats[1].hits && againstOld.harmed == 0)}
        if name == "jitterOnly" {precondition(stats[2].hits == 100 && againstOld.harmed == 0)}
        if name == "outOfRange" {precondition(stats[2].shown == 0)}
        if ["supportedStill","supportedSmooth","reverse","jitter"].contains(name) {
            precondition(stats[2].shown == 100 && stats[2].hits > stats[1].hits && againstOld.harmed == 0)
        }
        if ["still","stillClean","smooth","fixed","patchOnly","bothPupils","dropout","inconsistent"].contains(name) {
            precondition(fallback == 100 && different == 0)
        }
    }
    print("PASS paired static/smooth ambiguity, radial tilt limits, two-eye checks, fallback, jitter")
    variedHeights()
    knownPointControl(flat)
}

// Freshly generated calibration sessions with different gains, mild
// cross-axis interference and variable angles. No scenario ID reaches code.
private func variedHeights() {
    var seed:UInt64 = 246813579
    func draw()->Double {
        seed = seed &* 6364136223846793005 &+ 1
        return Double(seed >> 32)/4294967296.0
    }
    for mode in ["steady","smooth","lost","noBias"] {
        var old = RingCounts(),new = RingCounts(),full = RingCounts(),optedOut = 0
        for i in 0..<12 {
            let slope:Double = (mode == "smooth" || mode == "noBias") ? 0:(i%2 == 0 ? 1.0:-1.0)*(0.22+draw()*0.39)
            let swing = 0.005+draw()*0.033
            let jitter = 0.0005+draw()*0.004
            var session = FollowCalibration()
            for (index,p) in ScreenMap.full.enumerated() {
                for j in 0...16 {
                    let pitch = swing*sin(Double(j-8)*0.25)*(index%2 == 0 ? -1.0:1.0)
                    let q = CGPoint(x:p.x,y:p.y+pitch*slope+(draw()-0.5)*2*jitter)
                    session.add(reading(q,pitch:pitch),at:0.28+Double(j)/30,since:0)
                }
                precondition(session.confirm(at:0.84))
            }
            let fit = session.finish(aspect:1.6)!
            for _ in 0..<10 {
                var trial = Challenge(fit:fit)
                let end = (0.074+draw()*0.056)*(draw()<0.5 ? 1.0:-1.0)
                let y = 0.18+draw()*0.64,x = 0.14+draw()*0.72
                let move = mode == "smooth" ? (0.28+draw()*0.32)*end:0
                let target = CGPoint(x:x,y:y+move)
                let newSlope = mode == "lost" ? 0:slope*(0.85+0.30*draw())
                var points = [CGPoint?]()
                for j in 0...40 {
                    let t = Double(j)/20,f = max(0,min(1,(t-0.4)/0.7))
                    let u = mode == "smooth" ? f*f*(3-2*f):1
                    let pitch = end*u+0.003*(draw()-0.5)
                    let q = CGPoint(x:x,y:y+move*u+pitch*newSlope+(draw()-0.5)*0.012)
                    points = trial.sample(reading(q,pitch:pitch),t)
                }
                old.add(points[1],target:target,base:points[0])
                new.add(points[2],target:target,base:points[1])
                full.add(points[3],target:target,base:points[1])
                if !trial.current.tracker.usedPitch {optedOut += 1}
            }
        }
        print("VARIED",mode,old.result,new.result,full.result,"fallback",optedOut)
    }
}
// Information control only: one EXTRA, synthetic, known centre fixation
// at the destination pose. Does not trigger UI or change the 9+4 flow.
@MainActor private func knownPointControl(_ fit:FollowCalibration.Fit) {
    for name in ["still","stillClean","fixed","smooth","wrongAnchor","nonuniform"] {
        var result = RingCounts(),missingReference = 0
        let moving = name == "smooth" || name == "fixed"
        let shifted = ["still","fixed","nonuniform"].contains(name)
        for i in 0..<100 {
            let x = 0.12+0.19*Double(i%5),y = 0.13+0.18*Double(i/5%5)
            let tilt = (i%2 == 0 ? 1.0:-1.0)*(0.079+Double(i%5)*0.005)
            let hz = [12,15,24,30][i%4]
            let n = moving ? hz*2:hz
            // The reference is a different screen point, never the test target.
            let samples = (0..<12).map { j in
                let error = name == "wrongAnchor" ? 0.05:0
                let height = 0.5+(shifted ? tilt*0.43:0)+error+0.001*cos(Double(j))
                return reading(CGPoint(x:0.5,y:height),pitch:tilt)
            }
            let centres = samples.compactMap { e in
                e.row.flatMap(fit.map.projected).map{fit.drift.correct($0,pose:e.pose!)}
            }
            guard let pose = HeadPose.baseline(samples.compactMap(\.pose)),
                  let anchor = DesktopSession.centerCorrection(centres,minimum:6) else {
                missingReference += 1;continue
            }
            var seats = fit.seats
            seats.save(pose,offset:anchor)
            var tracker = FollowPoseTracker(),ring = FollowTracker()
            var last:CGPoint?
            for j in 0...n {
                let t = Double(j)/Double(hz)
                let f = min(1.0,max(0.0,(t-0.4)/0.75))
                let angle = tilt*(moving ? f*f*(3-2*f):1.0)
                let extra = name == "nonuniform" ? (x-0.5)*0.13:0
                let delta = name == "wrongAnchor" ? 0:angle*0.43
                let sample = reading(CGPoint(x:x,y:y+delta+0.001*sin(Double(7*i+11*j))+extra),pitch:angle)
                let point = tracker.observeEye(sample,map:fit.map,drift:fit.drift,seats:seats,at:t,aspect:1.6)
                if tracker.changedSeat {ring = FollowTracker()}
                last = ring.observe(point,at:t,aspect:1.6)
            }
            let truth = CGPoint(x:x,y:y+(["stillClean","smooth"].contains(name) ? tilt*0.43:0))
            result.add(last,target:truth,base:nil)
        }
        print("KNOWN",name,result.result,"missing reference",missingReference)
        precondition(missingReference == 0 && result.shown == 100)
    }
}
#endif
