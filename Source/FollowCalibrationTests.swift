#if SELFTEST
import Foundation

private let upright = HeadPose(center:CGPoint(x:640,y:360),span:120,roll:0,yaw:0,pitch:0)
private func eyeAt(_ x:Double,_ y:Double,_ pose:HeadPose = upright)->EyeSample {
    let pair = [(x-0.5)*0.16,(y-0.5)*0.12]
    return EyeSample(row:pair+pair+Vec(repeating:0,count:80),milliseconds:0,pose:pose)
}

@MainActor func exerciseFollowCalibration() {
    let stable = eyeAt(0.1,0.1)
    var test = FollowCalibration()
    func fill(_ start:Double,_ row:(Int)->EyeSample) {
        for i in 0..<15 {test.add(row(i),at:start+Double(i)/25,since:0)}
    }
    precondition(!test.confirm(at:0))
    fill(1) {_ in stable}
    precondition(!test.confirm(at:1.9)) // stale
    fill(2) {eyeAt(Double($0)/15,0.1)}
    precondition(!test.confirm(at:2.60)) // looking across
    fill(3) {i in eyeAt(i%2 == 0 ? 0.1:0.6,0.1)}
    precondition(!test.confirm(at:3.6)) // unstable
    fill(4) {_ in stable}
    test.add(EyeSample(row:nil,milliseconds:0),at:4.58,since:0)
    precondition(!test.confirm(at:4.60)) // lost eyes
    fill(5) {_ in stable}
    test.add(eyeAt(.nan,0.1),at:5.58,since:0)
    precondition(!test.confirm(at:5.60))
    fill(65) {i in i == 3 ? eyeAt(0.9,0.7):stable}
    precondition(test.index == 0 && test.confirm(at:65.6) && test.groups[0].count == 14)
    precondition(!test.confirm(at:65.61) && test.index == 1)
    for hz in [12.0,15,30] {
        var slow = FollowCalibration()
        for i in 0...Int(hz*0.72) {slow.add(stable,at:Double(i)/hz,since:0)}
        precondition(slow.confirm(at:0.74))
    }
    print("PASS Space: wait 65s, reject early/stale/sweep/jitter/lost/NaN/reuse, trim one outlier, 12/15/30 Hz")
    checkTimedCalibration()
    checkRefinement()
    checkFollowDrift()
    checkTwoSeats()
    checkNoisyPostures()
    exercisePoseTransitions()
}

private func checkTimedCalibration() {
    let fix = eyeAt(0.1,0.1), away = eyeAt(0.8,0.8)
    for hz in [12,15,30,60] {
        var c = FollowCalibration()
        for i in 0..<15 {c.add(away,at:1+Double(i)/25,since:0)}
        precondition(c.beginHold(at:2) && !c.beginHold(at:2.1))
        c.add(away,at:1.99,since:0)
        for i in 0..<(2*hz) {c.add(fix,at:2+Double(i)/Double(hz),since:0)}
        precondition(!c.finishHold(at:3.99) && c.index == 0)
        precondition(c.finishHold(at:4) && c.groups[0].count == 2*hz)
        precondition(!c.finishHold(at:4.1) && c.index == 1)
    }
    var c = FollowCalibration()
    for trial in 0...6 {
        let start = Double(trial*3+1)
        precondition(c.beginHold(at:start))
        for i in 0..<60 {
            if trial == 0 || (trial == 1 && i < 40) || (trial == 2 && (22...30).contains(i)) || (trial == 3 && i >= 45) {continue}
            let sample = trial == 4 && (23...27).contains(i) ? away : (trial == 5 && (25...34).contains(i) ? EyeSample(row:nil,milliseconds:0) : fix)
            c.add(sample,at:start+Double(i)/30,since:start)
        }
        precondition(c.finishHold(at:start+2) == (trial == 6))
        precondition(c.index == (trial == 6 ? 1:0) && c.holdStart == nil)
    }
    for missing in [2,3,4,5] {
        // At 24 Hz, five missing frames separate good samples by exactly 0.25 s.
        var test = FollowCalibration()
        precondition(test.beginHold(at:0))
        for i in 0..<48 {
            let blink = (20..<(20+missing)).contains(i)
            test.add(blink ? EyeSample(row:nil,milliseconds:0) : fix,at:Double(i)/24,since:0)
        }
        precondition(test.finishHold(at:2.03) == (missing < 5))
    }
    print("PASS timed hold: post-Space only, 2s, repeated keys, 12-60 Hz, lost/late/stale/drifting samples, retry")
}

// Accuracy on 25 other positions. The 4 inner targets never count as
// independent evidence for the model they helped select.
private func checkRefinement() {
    for variant in 0...3 {
        func reading(_ p:CGPoint,_ trainingIndex:Int? = nil)->EyeSample {
            let x = Double(p.x)-0.5,y = Double(p.y)-0.5
            switch variant {
            case 1:return eyeAt(p.x+x*x*0.42,p.y-y*y*0.38)
            case 2:
                if let i = trainingIndex,i >= 9 {return eyeAt(p.x+(i%2 == 0 ? 0.09:-0.09),p.y+0.07)}
            case 3:return eyeAt(p.x+1.25*x*x*x,p.y+1.25*y*y*y)
            default:break
            }
            return eyeAt(p.x,p.y)
        }
        var calibration = FollowCalibration()
        for (i,p) in ScreenMap.full.enumerated() {
            let start = Double(i)
            if i == 9 {
                for k in 0...14 {calibration.add(eyeAt(0.92,0.91),at:start+0.3+Double(k)/30,since:start)}
                precondition(!calibration.confirm(at:start+0.8) && calibration.index == i)
            }
            for k in 0...14 {calibration.add(reading(p,i),at:start+1.3+Double(k)/30,since:start)}
            precondition(calibration.confirm(at:start+1.8),"calibration \(variant) \(i)")
        }
        let model = calibration.finish(aspect:1.6)!
        let all = ScreenMap(calibration.groups.map{$0.map(\.row)},targets:ScreenMap.full)!
        func error(_ map:ScreenMap)->Double {
            var errors = [Double]()
            for x in [0.16,0.35,0.53,0.65,0.84] {
                for y in [0.16,0.35,0.53,0.65,0.84] {
                    let p = CGPoint(x:x,y:y)
                    let result = map.point(reading(p).row!)!
                    errors.append(hypot((result.x-x)*1600,(result.y-y)*1000))
                }
            }
            return average(errors)
        }
        let original = error(calibration.coarse!),chosen = error(model.map)
        print("PASS 25 unseen",variant,"9 / 13 / chosen",original,error(all),chosen,model.refined)
        if variant == 2 {precondition(!model.refined && error(all)>original)}
        if variant == 0 {precondition(chosen <= original && chosen < 25)}
    }
}

@MainActor private func checkFollowDrift() {
    // Pair every test gaze with its own neutral projection. Measure both
    // displacement and true target error; missing predictions must fail.
    func inputs(_ d:Vec,_ point:CGPoint,noise:Double = 0)->EyeSample {
        var pose = upright
        pose.center.x += 120*d[0];pose.center.y += 120*d[1]
        pose.yaw = d[2];pose.pitch = d[3];pose.roll = d[4];pose.span *= 1+d[5]
        let dx = 0.26*d[0]+0.52*d[2]+0.15*d[4]+noise
        let dy = -0.32*d[1]+0.45*d[3]-0.29*d[5]-noise
        return eyeAt(point.x+dx,point.y+dy,pose)
    }
    let zero = Vec(repeating:0,count:6)
    var calibration = FollowCalibration()
    for (i,p) in ScreenMap.full.enumerated() {
        for j in 0...16 {
            let phase = Double(j-8)*Double.pi/8
            var d = zero
            for k in d.indices {
                let f = Double(1+(k+i)%6)
                d[k] = (k<2 ? 0.060:0.043)*sin(phase*f)
            }
            let eye = inputs(d,p,noise:0.001*sin(phase*7))
            calibration.add(eye,at:0.25+Double(j)/30,since:0)
        }
        precondition(calibration.confirm(at:0.81),"motion calibration \(i)")
    }
    let fit = calibration.finish(aspect:1.6)!
    let model = FollowDrift(groups:calibration.groups,map:fit.map,origin:upright)
    precondition(model.learned)
    let old = PoseAdjustment(calibration.groups.flatMap{$0},map:fit.map,baseline:upright)
    func dist(_ a:CGPoint,_ b:CGPoint)->Double {hypot((a.x-b.x)*1600,(a.y-b.y)*1000)}
    let targets = [CGPoint(x:0.19,y:0.22),CGPoint(x:0.48,y:0.47),CGPoint(x:0.76,y:0.83)]
    for k in 0...7 {
        var prior = [Double](),after = [Double](),absolute = [Double]()
        for target in targets {
            let ref = fit.map.point(inputs(zero,target).row!)!
            for sign in [-1.0,1.0] {
                var d = zero
                if k < 6 {d[k] = sign*(k < 2 ? 0.10:0.065)}
                if k == 6 {d = [0.08,-0.06,0.045,0.05,0.035,-0.04].map{$0*sign}}
                if k == 7 {d[0] = 0.48*sign}
                let eye = inputs(d,target)
                let p = fit.map.point(eye.row!)!,pose = eye.pose!
                let corrected = model.correct(p,pose:pose)
                precondition(model.supported(pose,near:upright,aspect:1.6) == (k < 7))
                prior.append(dist(old.correct(p,pose:pose),ref))
                after.append(dist(corrected,ref));absolute.append(dist(corrected,target))
            }
        }
        print("PASS fixed target",k,"old / new mean / max / absolute",average(prior),average(after),after.max()!,average(absolute))
        if k != 7 {precondition(after.max()! < 15 && average(after) < average(prior))}
        else {precondition(average(after) > 100)} // document extrapolation limit
    }
    var seats = FollowSeats(origin:upright)
    let shifted = [0.48,0.0,0.0,0.0,0.0,0.0]
    let center = inputs(shifted,CGPoint(x:0.5,y:0.5))
    let raw = fit.map.point(center.row!)!
    let projected = model.correct(raw,pose:center.pose!)
    let offset = DesktopSession.centerCorrection(Array(repeating:projected,count:12))!
    seats.save(center.pose!,offset:offset)
    var worst = 0.0
    for target in targets {
        for d in [shifted,zero,shifted,zero] {
            let eye = inputs(d,target)
            let pose = eye.pose!,fix = seats.nearest(pose)
            precondition(model.supported(pose,near:fix.pose,aspect:1.6))
            let corrected = model.correct(fit.map.point(eye.row!)!,pose:pose)
            let final = CGPoint(x:corrected.x+fix.offset.x,y:corrected.y+fix.offset.y)
            worst = max(worst,dist(final,target))
        }
    }
    precondition(worst < 14)
    print("PASS returning to two known seats: 12 targets worst absolute",worst)
    var motion = ReferenceMotion(),seat = upright
    seat.center.x += 28
    for i in 0...9 {precondition(!motion.accepts(seat,relativeTo:upright,at:Double(i)/30,follow:true))}
    precondition(motion.accepts(seat,relativeTo:upright,at:0.38,follow:true))
    seat.center.x += 50
    for i in 0...20 {precondition(!motion.accepts(seat,relativeTo:upright,at:0.4+Double(i)/30,follow:true))}
    precondition(motion.accepts(upright,relativeTo:upright,at:1.4,follow:true))
    let stable = ScreenMap.full.enumerated().map {i,p in
        Array(repeating:PoseAdjustment.Sample(row:eyeAt(p.x,p.y).row!,pose:upright,anchor:i),count:12)
    }
    let untrained = FollowDrift(groups:stable,map:fit.map,origin:upright)
    precondition(!untrained.learned)
    let unobserved = inputs([0.1,0,0,0,0,0],targets[1])
    let unknown = untrained.correct(fit.map.point(unobserved.row!)!,pose:unobserved.pose!)
    print("PASS static calibration limit: unknown movement drift",dist(unknown,fit.map.point(inputs(zero,targets[1]).row!)!))
    print("PASS settling, extreme pose pause, recovery and static calibration learns no fictitious compensation")
}

private func checkTwoSeats() {
    func look(_ p:CGPoint,_ fraction:Double,_ variable:Bool = false)->EyeSample {
        var pose = upright
        pose.center.x += 46*fraction
        pose.center.y += 18*fraction
        pose.yaw = 0.10*fraction;pose.pitch = -0.065*fraction
        pose.span += 10*fraction
        let shift = variable ? (p.x-0.5)*0.37:0.095
        return eyeAt(p.x+shift*fraction,p.y-0.058*fraction,pose)
    }
    for variable in [false,true] {
        var session = FollowCalibration()
        for (i,p) in ScreenMap.full.enumerated() {
            let eye = look(p,i < 9 ? 0:1,variable)
            for j in 0...14 {session.add(eye,at:0.30+Double(j)/30,since:0)}
            precondition(session.confirm(at:0.81))
        }
        let fit = session.finish(aspect:1.6)!
        precondition(fit.secondSeat == !variable && !fit.refined)
        if variable {continue}
        var unadjusted = [Double](),drifts = [Double](),errors = [Double]()
        // Deliberately include edge points that would clip before correction.
        for x in [0.05,0.25,0.55,0.75,0.95] {
            for y in [0.05,0.24,0.47,0.76,0.95] {
                let target = CGPoint(x:x,y:y)
                let neutral = fit.map.projected(look(target,0).row!)!
                for fraction in [0.25,0.50,0.75,1.0,0.0] {
                    let eye = look(target,fraction)
                    let pose = eye.pose!,seat = fit.seats.nearest(pose)
                    var motion = ReferenceMotion()
                    precondition(motion.accepts(pose,relativeTo:seat.pose,at:1,follow:true))
                    precondition(fit.drift.supported(pose,near:seat.pose,aspect:1.6))
                    let raw = fit.map.projected(eye.row!)!
                    let p = fit.drift.correct(raw,pose:pose)
                    let fixed = CGPoint(x:p.x+seat.offset.x,y:p.y+seat.offset.y)
                    precondition((0...1).contains(fixed.x) && (0...1).contains(fixed.y))
                    unadjusted.append(hypot((raw.x-neutral.x)*1600,(raw.y-neutral.y)*1000))
                    drifts.append(hypot((fixed.x-neutral.x)*1600,(fixed.y-neutral.y)*1000))
                    errors.append(hypot((fixed.x-x)*1600,(fixed.y-y)*1000))
                }
            }
        }
        print("PASS 125 posture pairs: worst raw drift, fixed drift, mean and max absolute",unadjusted.max()!,drifts.max()!,average(errors),errors.max()!)
        precondition(drifts.max()! < 8 && errors.max()! < 30)
    }
    print("PASS rejected inconsistent second-seat corrections")
}

// A misspecified case: distortion varies by location and bend, including
// a pitch change absent during both calibration stages. Count all misses.
private func checkNoisyPostures() {
    func look(_ p:CGPoint,_ t:Double,_ n:Int,_ tilt:Double)->EyeSample {
        var pose = upright
        pose.center.x += t*32+sin(Double(n))
        pose.yaw = t*0.09;pose.pitch = tilt
        let dx = 0.081*t+0.032*(p.x-0.5)*t+0.006*sin(Double(n)*1.7)
        let dy = -0.047*t+0.026*(p.y-0.5)*t*t+0.007*cos(Double(n)*1.1)+tilt*0.4
        return eyeAt(p.x+dx,p.y+dy,pose)
    }
    for (tilt,seen,fineOnly) in [(0.0,false,false),(0.10,false,false),(0.10,true,false),(0.10,true,true)] {
        var session = FollowCalibration()
        for (i,p) in ScreenMap.full.enumerated() {
            for j in 0...14 {
                // Vary pitch within a fixation in one separate training set.
                let slowTilt = i < 9 ? 0 : 0.06*cos(Double(j)*Double.pi/14)
                let angle = fineOnly ? slowTilt : (seen ? 0.061*sin(Double(j)*Double.pi*2/5) : 0)
                session.add(look(p,i < 9 ? 0:1,j+17*i,angle),at:0.3+Double(j)/30,since:0)
            }
            precondition(session.confirm(at:0.81))
        }
        let fit = session.finish(aspect:1.6)!
        precondition(fit.secondSeat)
        var warnings = 0
        var approaches = NoisyApproach()
        var raw = [Double](),error = [Double](),drift = [Double]()
        var rowHits = 0
        for i in 0..<100 {
            let x = 0.12+0.19*Double(i%5)
            let y = 0.13+0.18*Double(i/5%5)
            let p = CGPoint(x:x,y:y)
            let fraction = [0.2,0.45,0.8,1.0][i/25]
            let eye = look(p,fraction,i+421,tilt)
            let seat = fit.seats.nearest(eye.pose!)
            var motion = ReferenceMotion()
            precondition(motion.accepts(eye.pose!,relativeTo:seat.pose,at:1,follow:true))
            precondition(fit.drift.supported(eye.pose!,near:seat.pose,aspect:1.6))
            if fit.drift.approximate(eye.pose!,near:seat.pose) {warnings += 1}
            let initial = fit.map.projected(eye.row!)!
            let neutral = fit.map.projected(look(p,0,i+421,0).row!)!
            let adjusted = fit.drift.correct(initial,pose:eye.pose!)
            let q = CGPoint(x:adjusted.x+seat.offset.x,y:adjusted.y+seat.offset.y)
            precondition((0...1).contains(q.x) && (0...1).contains(q.y))
            if tilt > 0 && !seen {
                approaches.compare(fit:fit,eye:eye,old:q,neutral:neutral,target:p) {target,j,angle in
                    look(target,fraction,i+176+j,angle)
                }
            }
            raw.append(hypot((initial.x-x)*1600,(initial.y-y)*1000))
            error.append(hypot((q.x-x)*1600,(q.y-y)*1000))
            drift.append(hypot((q.x-neutral.x)*1600,(q.y-neutral.y)*1000))
            if abs(q.y-y)<0.015 {rowHits += 1}
        }
        precondition(average(error)<average(raw) && error.count == 100)
        if tilt > 0 && !seen {precondition(warnings == 100);approaches.report()}
        if seen {precondition(rowHits > 65,"learned pitch row hits \(rowHits), error \(average(error))")}
        print("PASS noisy 100, tilt",tilt,"trained",seen,"fine only",fineOnly,"warnings",warnings,"raw / adjusted / worst / drift / 30pt row hits",average(raw),average(error),error.max()!,average(drift),rowHits)
    }
}
#endif
