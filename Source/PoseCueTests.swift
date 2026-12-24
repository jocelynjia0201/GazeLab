#if SELFTEST
import Foundation

@MainActor func exercisePoseCue() {
    let base=HeadPose(center:CGPoint(x:500,y:400),span:100,roll:0,yaw:0,pitch:0)
    var down=base
    down.pitch = -0.08
    down.center.y -= 28
    let old=CGPoint(x:0.52,y:0.64)
    let votes=PoseVotes(eye:old,fixed:CGPoint(x:0.5,y:0.36),model:CGPoint(x:0.5,y:0.38))
    var cue=PoseCue()
    func observe(_ i:Int,_ pose:HeadPose,_ v:PoseVotes?,_ point:CGPoint?)->PoseCue.Decision {
        cue.apply(original:point,votes:v,pose:pose,origin:base,time:Double(i)/30,aspect:1.6)
    }
    // Already leaning down, no transition history. One stale estimate cannot move the ring.
    for i in 0...6 {precondition(observe(i,down,votes,old).point==old)}
    let q=observe(8,down,votes,old)
    precondition(q.action == .vertical && q.point?.x==old.x)
    precondition(q.point!.y < old.y && old.y-q.point!.y <= 0.055001)
    var steady=q
    for i in 9...12 {steady=observe(i,down,votes,old)}
    precondition(abs(steady.point!.y-votes.suggestedY(keeping:old))<1e-8)
    let ready=cue
    var tracker=FollowPoseTracker()
    for i in 13...15 {
        tracker.recordAuxiliary(nil)
        let q=observe(i,down,nil,old)
        precondition(q.point == (i<15 ? steady.point : old))
        precondition(q.action == (i<15 ? .vertical : .original))
    }
    tracker.recordAuxiliary(votes)
    precondition(tracker.diagnostics.missingAuxiliary==3)
    precondition(observe(16,down,votes,old).point==old)
    var turned=down
    turned.yaw=0.09
    var outside=down
    outside.pitch=0.22
    let other=CGPoint(x:old.x,y:0.42)
    let cases:[(Int,HeadPose?,CGPoint?)]=[(13,nil,old),(13,down,nil),(13,turned,old),
                                         (13,outside,old),(13,down,other),(16,down,old)]
    for (i,head,target) in cases {
        cue=ready
        let q=cue.apply(original:target,votes:nil,pose:head,origin:base,time:Double(i)/30,aspect:1.6)
        precondition(q.point==target && q.action != .vertical)
        precondition(observe(i+1,down,votes,old).point==old)
    }
    cue=ready
    precondition(observe(13,down,nil,old).point==steady.point)
    precondition(observe(14,down,votes,old).point==steady.point)
    precondition(observe(15,down,votes,nil).point==nil)
    for i in 16...24 {precondition(observe(i,base,votes,old).point==old)}
    for i in 25...50 {_=observe(i,down,votes,old)}
    precondition(observe(60,down,votes,old).point==old)
    precondition(observe(59,down,votes,old).point==old)
    var far=down
    far.center.y-=60
    for i in 61...90 {precondition(observe(i,far,votes,nil).point==nil)}
    print("PASS passive correction, cold start, horizontal coordinate, blink, lost frame, stale time and large motion")
    let conflict=PoseVotes(eye:old,fixed:CGPoint(x:0.5,y:0.36),model:CGPoint(x:0.5,y:0.80))
    let sideways=PoseVotes(eye:old,fixed:CGPoint(x:0.8,y:0.36),model:CGPoint(x:0.8,y:0.38))
    let small=PoseVotes(eye:old,fixed:CGPoint(x:0.5,y:0.70),model:CGPoint(x:0.5,y:0.69))
    for v in [conflict,sideways,small] {
        cue=PoseCue()
        for i in 0...30 {precondition(observe(i,down,v,old).point==old)}
    }
    cue=PoseCue()
    for i in 0...60 {
        var p=base
        p.pitch=Double(i)*0.0015
        let y=0.2+Double(i)*0.01+0.002*sin(Double(i))
        let target=CGPoint(x:0.45,y:y)
        let current=PoseVotes(eye:target,fixed:CGPoint(x:0.46,y:y+0.025),model:CGPoint(x:0.44,y:y-0.02))
        precondition(observe(i,p,current,target).point==target)
    }
    print("PASS contradictory models, lateral mismatch, small bias, jitter and simultaneous head-eye movement")
    var trial=FollowCalibration()
    for (i,t) in ScreenMap.full.enumerated() {
        let x=(t.x-0.5)*0.16,y=(t.y-0.5)*0.12
        let eye=EyeSample(row:[x,y,x,y]+Vec(repeating:0,count:80),milliseconds:0,pose:base,
                          readout:PoseReadout(model:[x,y],fixed:[x,y]))
        for j in 0..<15 {trial.add(eye,at:Double(i)+0.3+Double(j)/30,since:Double(i))}
        precondition(trial.index==i && trial.confirm(at:Double(i)+0.79))
    }
    precondition(trial.finish(aspect:1.6) != nil && trial.groups.count==13)
    precondition(PoseAdvisor(groups:trial.groups) != nil)
    var invalid=trial.groups
    invalid[0]=[]
    precondition(PoseAdvisor(groups:invalid)==nil)
    print("PASS two stages and Space retain matching model readings, missing group disables optional advice")
}

func exerciseWidePose() {
    let base=HeadPose(center:CGPoint(x:500,y:400),span:100,roll:0,yaw:0,pitch:0)
    let seats=FollowSeats(origin:base)
    let groups=ScreenMap.anchors.enumerated().map { i,p -> [PoseAdjustment.Sample] in
        let pair=[Double(p.x-0.5)*0.16,Double(p.y-0.5)*0.12]
        let row=pair+pair+Vec(repeating:0,count:80)
        return Array(repeating:.init(row:row,pose:base,anchor:i),count:8)
    }
    let map=ScreenMap(groups.map{$0.map(\.row)})!
    let drift=FollowDrift(groups:groups,map:map,origin:base)
    let a=CGPoint(x:0.42,y:0.3),b=CGPoint(x:0.44,y:0.32)
    let votes=PoseVotes(eye:.zero,fixed:a,model:b)
    var tracker=FollowPoseTracker(),display=PassiveRing()
    var time=0.0
    func frame(_ pose:HeadPose?,_ v:PoseVotes?,eyes:Bool=true,corrected:Bool=false)->PassiveRing.Output {
        time += 1.0/30
        let eye=EyeSample(row:eyes ? groups[1][0].row:nil,milliseconds:0,pose:pose)
        let p=tracker.observeEye(eye,map:map,drift:drift,seats:seats,at:time,aspect:1.6)
        return display.observe(p,tracker:&tracker,eye:eye,votes:v,seats:seats,correctionOrigin:base,
                               wideOnly:corrected,time:time,aspect:1.6)
    }
    var down=base,side=base,far=base
    down.pitch = -Double.pi/10
    side.center.x += 80
    far.pitch = 0.40
    checkBorderTracking(base:base,side:side,seats:seats,drift:drift,row:groups[1][0].row)
    for pose in [down,side] {
        precondition(!ReferenceMotion.inRange(pose,relativeTo:base))
        precondition(frame(pose,votes).point == nil)
        _=frame(pose,votes)
        for _ in 0..<20 {
            let result=frame(pose,votes)
            precondition(result.wide && result.approximate && result.point == CGPoint(x:(a.x+b.x)/2,y:(a.y+b.y)/2))
        }
        precondition(frame(pose,votes,eyes:false).point == nil)
    }
    precondition(frame(side,nil).point == nil && frame(nil,votes).point == nil)
    for bad in [CGPoint(x:0.9,y:0.8),CGPoint(x:Double.nan,y:0.3)] {
        precondition(!frame(side,PoseVotes(eye:a,fixed:a,model:bad)).wide)
    }
    let offscreen = CGPoint(x:-0.08,y:0.3)
    precondition(!frame(side,PoseVotes(eye:offscreen,fixed:offscreen,model:offscreen)).wide)
    precondition(!frame(far,votes).wide && !frame(far,votes).wide)
    precondition(!frame(down,votes).wide) // abrupt reversal
    precondition(frame(down,votes,corrected:true).wide)
    precondition(frame(down,votes,corrected:true).point != nil)
    time += FollowTracker.lifetime
    precondition(frame(down,votes).point == nil)
    for _ in 0..<12 {_=frame(base,votes)}
    let normal=frame(base,votes)
    precondition(!normal.wide && !normal.approximate && normal.point == map.projected(groups[1][0].row))
    var lean=base
    for i in 1...10 {
        lean.center.x = base.center.x+Double(i)*3
        let result=frame(lean,votes)
        if i>=8 {precondition(result.wide && result.point != nil)}
    }
    precondition(!frame(lean,votes,corrected:true).wide)
    // Returning from wide fallback to normal tracking must drop any pending jump anchor.
    var motion = RingMotion()
    for _ in 0..<4 {
        let wideOut = frame(down,votes)
        motion.observe(wideOut.point,pendingJump:wideOut.pendingJump,at:time,aspect:1.6)
    }
    precondition(motion.visible)
    var sawReset = false
    for _ in 0..<12 {
        let out = frame(base,votes)
        if !out.wide && out.point == nil && !out.pendingJump {sawReset = true}
        motion.observe(out.point,pendingJump:out.pendingJump,at:time,aspect:1.6)
    }
    precondition(sawReset && motion.visible)
    print("PASS dashed wide pose, blink, conflicting votes, sudden turn, limits, timeout, handoff and seat priority")

    var close=base,distant=base
    close.span=155
    distant.span=65
    for pose in [close,distant] {
        time += FollowTracker.lifetime
        precondition(frame(pose,votes).point == nil)
        for _ in 0..<10 {
            let out=frame(pose,votes)
            precondition(out.wide && out.approximate && out.point != nil)
        }
        var moving=pose
        moving.center.x += 15
        moving.span += 10
        // The same image displacement is much faster at the far distance.
        precondition((frame(moving,votes).point != nil) == (pose.span==155))
        var limit=pose
        limit.span=pose.span==155 ? 200:50
        precondition(frame(limit,votes).point == nil && !frame(limit,votes).wide)
    }
    print("PASS near and far wide tracking, scale-aware speed and out-of-range rejection")

    // Supply an intermittent but valid primary explicitly. The real settling
    // delay can otherwise mask a regression in the display handoff.
    let center=CGPoint(x:0.5,y:0.5)
    func same(_ p:CGPoint)->PoseVotes {PoseVotes(eye:p,fixed:p,model:p)}
    var inner=base,outer=base
    inner.center.x+=41
    outer.center.x+=43
    func primaryFrame(_ p:CGPoint,estimate:CGPoint,corrected:Bool=false)->PassiveRing.Output {
        time += 1.0/30
        var ready=FollowPoseTracker()
        let eye=EyeSample(row:groups[1][0].row,milliseconds:0,pose:inner)
        return display.observe(p,tracker:&ready,eye:eye,votes:same(estimate),seats:seats,
                               correctionOrigin:base,wideOnly:corrected,time:time,aspect:1.6)
    }
    let nearTarget=CGPoint(x:0.52,y:0.5)
    for target in [nearTarget,CGPoint(x:0.54,y:0.5)] {
        time += FollowTracker.lifetime
        _=frame(outer,same(center))
        precondition(frame(outer,same(center)).point==center)
        for i in 0..<10 {
            let out=i.isMultiple(of:2) ? primaryFrame(target,estimate:center):frame(outer,same(center))
            precondition(out.wide && out.point==center)
        }
        for _ in 0..<2 {
            let out=primaryFrame(target,estimate:center)
            precondition(out.wide && out.point==center)
        }
        let handoff=primaryFrame(target,estimate:center)
        precondition(!handoff.wide && !handoff.approximate)
        if target==nearTarget {
            precondition(handoff.point!.x>center.x && handoff.point!.x<target.x)
        } else {
            precondition(handoff.point==nil && !handoff.pendingJump)
            precondition(primaryFrame(target,estimate:center).point==target)
        }
    }
    // A pending jump has no visible anchor, even if the new target is nearby.
    time += FollowTracker.lifetime
    _=frame(outer,same(center))
    _=frame(outer,same(center))
    _=primaryFrame(center,estimate:center)
    let jump=CGPoint(x:0.8,y:0.7)
    let pending=primaryFrame(center,estimate:jump)
    precondition(pending.wide && pending.point==nil && pending.pendingJump)
    let cleared=primaryFrame(center,estimate:center)
    precondition(!cleared.wide && cleared.point==nil && !cleared.pendingJump)
    print("PASS ten alternating boundary frames, third-frame handoff, distant and pending jump reset")

    time += FollowTracker.lifetime
    var original=FollowTracker()
    var lastOld:CGPoint?,lastNew:CGPoint?
    var travelOld=0.0,travelNew=0.0
    func step(_ p:CGPoint,_ q:CGPoint)->Double {hypot((p.x-q.x)*1.6,p.y-q.y)}
    for i in 0..<90 {
        let t=Double(i)
        let raw=CGPoint(x:0.5+0.014*sin(1.7*t),y:0.5+0.017*sin(2.4*t))
        let current=frame(distant,same(raw))
        let prior=original.observe(raw,at:time,aspect:1.6)
        precondition(current.wide && (current.point != nil)==(i>0))
        if let lastOld,let lastNew {
            travelOld += step(prior!,lastOld)
            travelNew += step(current.point!,lastNew)
        }
        lastOld=prior;lastNew=current.point
    }
    precondition(travelOld>0.1 && travelNew<travelOld*0.5)
    let first=frame(distant,same(jump))
    precondition(first.point==nil && first.pendingJump && frame(distant,same(jump)).point==jump)
    for _ in 0..<2 {_=frame(distant,same(jump))}
    precondition(frame(distant,same(CGPoint(x:0.8,y:0.76))).point==jump)
    // Raw 11% jump after a smoothed 6% raw step must still blank for two-frame confirmation.
    time += FollowTracker.lifetime
    _=frame(distant,same(CGPoint(x:0.5,y:0.50)))
    precondition(frame(distant,same(CGPoint(x:0.5,y:0.50))).point==CGPoint(x:0.5,y:0.50))
    precondition(frame(distant,same(CGPoint(x:0.5,y:0.56))).point==CGPoint(x:0.5,y:0.50))
    let rawJump = frame(distant,same(CGPoint(x:0.5,y:0.45)))
    precondition(rawJump.wide && rawJump.point==nil && rawJump.pendingJump)
    let rawLand = frame(distant,same(CGPoint(x:0.5,y:0.45)))
    precondition(rawLand.wide && rawLand.point==CGPoint(x:0.5,y:0.45))
    // Returning to primary with wideOnly=true (fallback unavailable inside inRange) must not blank nearby primary.
    time += FollowTracker.lifetime
    _=frame(distant,same(center),corrected:true)
    precondition(frame(distant,same(center),corrected:true).point==center)
    let wideOnlyReturn = primaryFrame(center,estimate:center,corrected:true)
    precondition(!wideOnlyReturn.wide && wideOnlyReturn.point != nil)
    precondition(frame(distant,same(offscreen)).point==nil)
    for failure in 0..<3 {
        time += FollowTracker.lifetime
        _=frame(distant,same(jump))
        precondition(frame(distant,same(jump)).point==jump)
        var turn=distant
        turn.yaw=0.2
        let out=frame(failure==0 ? nil:(failure==1 ? turn:distant),same(jump),eyes:failure != 2)
        precondition(out.point==nil && !out.pendingJump)
    }
    print("PASS far jitter travel",travelOld,"->",travelNew,"spike, target change and immediate loss")
}

private func checkBorderTracking(base:HeadPose,side:HeadPose,seats:FollowSeats,drift:FollowDrift,row:Vec) {
    for wide in [false,true] {
        let pose = wide ? side : base
        let eye = EyeSample(row:row,milliseconds:0,pose:pose)
        for x in [0.0,0.5,1.0] {
            for y in [0.0,0.5,1.0] where x != 0.5 || y != 0.5 {
                let edge = CGPoint(x:x,y:y)
                var tracker = FollowPoseTracker(), ring = PassiveRing()
                var time = 0.0
                func frame(_ offset:Double)->PassiveRing.Output {
                    time += 1.0/30
                    let raw = CGPoint(x:x+(2*x-1)*offset,y:y+(2*y-1)*offset)
                    let primary = tracker.observe(raw,pose:pose,drift:drift,seats:seats,at:time,aspect:1.6)
                    if !wide && offset >= 0 && offset <= 0.06 {precondition(primary == edge)}
                    let votes = PoseVotes(eye:raw,fixed:raw,model:raw)
                    return ring.observe(primary,tracker:&tracker,eye:eye,votes:votes,seats:seats,
                                        correctionOrigin:base,wideOnly:false,time:time,aspect:1.6)
                }
                for miss in [0.06001,0.08,0.12] {
                    precondition(frame(0.05).point == nil)
                    precondition(frame(0.06).point == edge)
                    for offset in [-0.02,0.03,-0.01,0.05,0.0,0.06] {
                        let out = frame(offset)
                        precondition(out.wide == wide && out.point != nil)
                        precondition(hypot(out.point!.x-x,out.point!.y-y) <= 0.03)
                    }
                    let before = tracker.diagnostics.outOfRange
                    let lost = frame(miss)
                    precondition(lost.point == nil && !lost.pendingJump && !lost.wide)
                    precondition(tracker.diagnostics.outOfRange == before+1)
                }
            }
        }
    }
    precondition(PassiveRing.screenPoint(CGPoint(x:Double.nan,y:0)) == nil)
    precondition(PassiveRing.screenPoint(CGPoint(x:1,y:Double.infinity)) == nil)
    print("PASS primary and wide ring: four edges, four corners, jitter through 6%, immediate loss beyond")
}
#endif
