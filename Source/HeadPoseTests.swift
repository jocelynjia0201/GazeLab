#if SELFTEST
import Cocoa

@MainActor func exercisePose() {
    // Same synthetic eye and pupil rotated together in the image plane.
    let vertices = [CGPoint(x:-16,y:0),CGPoint(x:16,y:0),CGPoint(x:0,y:-5),CGPoint(x:0,y:5)]
    let bytes = (0..<(240*120*4)).map {UInt8(($0/4)%251)}
    func trial(_ angle:Double)->(HeadPose,Vec,Vec) {
        let c = cos(angle),s = sin(angle)
        func rotate(_ p:CGPoint)->CGPoint {
            CGPoint(x:120+c*p.x-s*p.y,y:60-s*p.x-c*p.y)
        }
        let left = vertices.map {rotate(CGPoint(x:$0.x-45,y:$0.y))}
        let right = vertices.map {rotate(CGPoint(x:$0.x+45,y:$0.y))}
        let pose = HeadPose.measure(right,left,yaw:0,pitch:0)!
        let pupil = rotate(CGPoint(x:-41,y:2))
        func features(_ a:Double)->Vec {
            bytes.withUnsafeBufferPointer {
                eyeFeatures(left,pupil:pupil,bytes:$0.baseAddress!,w:240,h:120,stride:960,roll:a)!.0
            }
        }
        return (pose,features(0),features(pose.roll))
    }
    checkPassivePosition()
    let ref = trial(0)
    var worst = 0.0,prior = 0.0
    for degrees in [-8,-4,4,8] {
        let sample = trial(Double(degrees)*Double.pi/180)
        func diff(_ v:Vec)->Double {hypot(ref.1[0]-v[0],ref.1[1]-v[1])}
        prior = max(prior,diff(sample.1))
        worst = max(worst,diff(sample.2))
        precondition(ref.0.accepts(sample.0))
    }
    precondition(worst < 0.000001 && prior > 0.01)
    var moved = ref.0
    moved.center.y += 20
    precondition(!ref.0.accepts(moved))
    moved = ref.0;moved.yaw += 0.15
    precondition(!ref.0.accepts(moved))
    moved = ref.0;moved.pitch -= 0.15
    precondition(!ref.0.accepts(moved))
    print("PASS synthetic roll +/-4,8 degrees: worst pupil offset error (eye widths)",prior,"->",worst,
          "translation, yaw and pitch guard")
}

@MainActor private func checkPassivePosition() {
    let base = HeadPose(center:CGPoint(x:640,y:360),span:120,roll:0,yaw:0,pitch:0)
    var wide=base
    wide.span=100
    for span in [58.0,65,155,180] {
        var p=wide
        p.span=span
        precondition(ReferenceMotion.inWideRange(p,relativeTo:wide))
        precondition(!ReferenceMotion.inRange(p,relativeTo:wide))
    }
    for span in [0.0,-1,50,57.99,180.01,200,.nan] {
        var p=wide
        p.span=span
        precondition(!ReferenceMotion.inWideRange(p,relativeTo:wide))
        if span<=0 {precondition(!ReferenceMotion.inWideRange(wide,relativeTo:p))}
    }
    print("PASS inclusive wide distance limits, invalid spans and unchanged primary range")
    var motion = ReferenceMotion()
    var training = [PoseAdjustment.Sample]()
    var groups = [[Vec]]()
    for (index,p) in ScreenMap.anchors.enumerated() {
        var rows = [Vec]()
        for i in -6...6 {
            let d = Double(i)/100
            let x = Double(p.x)-0.5+0.40*d
            let y = Double(p.y)-0.5
            let pair = [x*0.16,y*0.12]
            let v = pair+pair+Vec(repeating:0,count:80)
            var pose = base;pose.yaw = d
            training.append(.init(row:v,pose:pose,anchor:index));rows.append(v)
        }
        groups.append(rows)
    }
    let mapping = ScreenMap(groups)!
    let adjustment = PoseAdjustment(training,map:mapping,baseline:base)
    var pose = base;pose.yaw = 0.05
    let result = adjustment.correct(CGPoint(x:0.52,y:0.5),pose:pose)
    precondition(abs(result.x-0.5)<0.004 && result.y == 0.5)
    for i in 0...15 {
        pose.center.x = base.center.x+Double(i)*2
        pose.yaw = Double(i)*0.01
        precondition(motion.accepts(pose,relativeTo:base,at:Double(i)/30))
    }
    precondition(!base.accepts(pose))
    pose.center.x += 55
    precondition(!motion.accepts(pose,relativeTo:base,at:0.54))
    precondition(!motion.accepts(base,relativeTo:base,at:0.58))
    precondition(motion.accepts(base,relativeTo:base,at:0.8))
    let stable = Array(repeating:CGPoint(x:0.55,y:0.43),count:15)
    let shift = DesktopSession.centerCorrection(stable)!
    precondition(abs(shift.x+0.05)<0.0001 && abs(shift.y-0.07)<0.0001)
    precondition(DesktopSession.centerCorrection(stable+Array(repeating:.zero,count:15)) == nil)
    print("PASS synthetic head motion 30px + 0.15 rad, stop/recover, learned drift",0.02,"->",abs(result.x-0.5),"and one-point correction")
    let rect = CGRect(x:10,y:310,width:212,height:30)
    let center = CGPoint(x:108,y:325)
    let samples = [320,323,343,321,328,326,329].map{CGPoint(x:110,y:$0)}
    precondition(!ControlSelection.supports(rect,point:center,samples:samples))
    precondition(ControlSelection.supportsReference(rect,point:center,samples:samples))
    let split = [326,355,326,355,326,355,326].map{CGPoint(x:110,y:$0)}
    precondition(!ControlSelection.supportsReference(rect,point:center,samples:split))
    let window = CGRect(x:0,y:0,width:1120,height:790)
    var line = SidebarSightline()
    for i in 0...9 {
        let m = line.observe(split,in:window,at:Double(i)*0.07)
        precondition(m == nil)
    }
    var count = 0
    for i in 0...9 {
        if case .sightline(let box) = line.observe(samples,in:window,at:1+Double(i)*0.07) {
            precondition(rect.contains(CGPoint(x:box.midX,y:box.midY)));count += 1
        }
    }
    precondition(count > 2)
    precondition(line.observe(split,in:window,at:1.7) == nil)
    print("PASS 30pt adjacent rows: single outlier tolerated, split veto; passive only")
}

func exerciseFollowGaps() {
    let origin=HeadPose(center:CGPoint(x:640,y:360),span:120,roll:0,yaw:0,pitch:0)
    var side=origin
    side.yaw=0.16
    let groups=ScreenMap.anchors.map { p -> [Vec] in
        let pair=[Double(p.x-0.5)*0.16,Double(p.y-0.5)*0.12]
        return Array(repeating:pair+pair+Vec(repeating:0,count:80),count:13)
    }
    let drift=FollowDrift(groups:[],map:ScreenMap(groups)!,origin:origin)
    let seats=FollowSeats(origin:origin)
    var tracker=FollowPoseTracker(),ring=FollowTracker()
    let center=CGPoint(x:0.5,y:0.5)
    var visible=0
    for i in 0..<120 {
        let t=Double(i)/30
        let point=tracker.observe(i%10==0 ? nil:center,pose:side,drift:drift,seats:seats,at:t,aspect:1.6)
        let shown=ring.observe(point,at:t,aspect:1.6)
        if i>=30 {
            precondition((point==nil)==(i%10==0))
            precondition((shown==nil)==(i%10<2))
            if shown != nil {precondition(tracker.approximate);visible += 1}
        }
    }
    precondition(visible==72 && tracker.diagnostics.missingEyes==12)
    let settled=tracker
    for yaw in [0.16,0.10,-0.16,0.24] {
        tracker=settled
        var pose=side
        pose.yaw=yaw
        precondition(tracker.observe(center,pose:nil,drift:drift,seats:seats,at:4,aspect:1.6)==nil)
        let q=tracker.observe(center,pose:pose,drift:drift,seats:seats,at:4.25,aspect:1.6)
        if yaw==0.16 {precondition(q==center && tracker.approximate)}
        else if yaw==0.24 {precondition(q==nil && tracker.diagnostics.outOfRange==1)}
        else {precondition(q==nil && tracker.diagnostics.unsettled==settled.diagnostics.unsettled+1)}
    }
    tracker=settled
    _=tracker.observe(nil,pose:nil,drift:drift,seats:seats,at:4,aspect:1.6)
    precondition(tracker.observe(center,pose:side,drift:drift,seats:seats,at:4.5,aspect:1.6)==nil)
    tracker.timeout()
    tracker.reset()
    precondition(tracker.diagnostics.staleTimeout==1 && tracker.diagnostics.missingEyes==13)
    print("PASS periodic loss at 9.2 degrees: 72/90 dashed, long gap, motion and range guards")
}
#endif
