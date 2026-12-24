#if SELFTEST
import Foundation

// Separate deterministic stress sweep, intentionally different from the
// replay fixture. The calibration is static. Neither tracker gets labels.
func exerciseUnseenProfiles(fit:FollowCalibration.Fit,origin:HeadPose) {
    var seed:UInt64 = 23213
    func random()->Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double(seed >> 32)/4294967296.0
    }
    func noise()->Double {2*random()-1}
    for scenario in ["fixed","switch","noBias","poorSignal"] {
        var before = PoseScores(),after = PoseScores()
        var worse = 0,better = 0,boundary = 0
        for i in 0..<250 {
            let rate = Double([12,15,20,24,30][i%5])
            let duration = 0.3+random()*0.75
            let pitch = (random()<0.5 ? -1.0:1.0)*(0.06+0.095*random())
            let horizontal = noise()*0.12,vertical = noise()*0.10
            let factor = (0.18+0.50*random())*(random()<0.5 ? 1.0:-1.0)
            let offX = scenario == "noBias" ? 0:horizontal*(0.14+random()*0.22)
            let offY = scenario == "noBias" ? 0:pitch*factor+vertical*0.12
            let eyeNoise = scenario == "poorSignal" ? 0.014:0.005
            let headNoise = scenario == "poorSignal" ? 0.012:0.003
            let x = 0.18+0.64*random(),y = 0.22+0.56*random()
            let when = 0.2+random()*0.6
            let amount:Double = scenario == "switch" ? (y>0.5 ? -0.16:0.16):0
            let target = CGPoint(x:x,y:y+amount)
            var trial = PoseReplay(fit:fit)
            var oldRing = FollowTracker(),motion = ReferenceMotion(holdNearLimit:false)
            var old:CGPoint?,new:CGPoint?
            for j in 0...Int((duration+1)*rate) {
                let t = Double(j)/rate
                let phase = min(1.0,max(0.0,(t-0.40)/duration))
                let u = i%2 == 0 ? phase : (1-cos(phase*Double.pi))*0.5
                var pose = origin
                pose.pitch += pitch*u+headNoise*noise()
                pose.center.x += origin.span*(horizontal*u+headNoise*noise())
                pose.center.y += origin.span*(vertical*u+headNoise*noise())
                let bend = u*(1-u)*0.025*sin(Double(i))
                let eyeX = x+offX*u+eyeNoise*noise()
                let eyeY = y+(phase>when ? amount:0)+offY*u+bend+eyeNoise*noise()
                let pair = [(eyeX-0.5)*0.16,(eyeY-0.5)*0.12]
                let row = pair+pair+Vec(repeating:0,count:80)
                let ok = motion.accepts(pose,relativeTo:origin,at:t,follow:true)
                old = oldRing.observe(ok ? fit.map.projected(row):nil,at:t,aspect:1.6)
                new = trial.sample(EyeSample(row:row,milliseconds:0,pose:pose),at:t).ring
            }
            if new == nil && trial.pose.paused && abs(abs(pitch)-0.14)<=headNoise {boundary += 1}
            before.record(old,target:target,neutral:target)
            after.record(new,target:target,neutral:target,applied:trial.pose.adjusted)
            if let a = old,let b = new {
                let dx = hypot((a.x-x)*1600,(a.y-target.y)*1000)
                let dy = hypot((b.x-x)*1600,(b.y-target.y)*1000)
                if dy > dx+5 {worse += 1}
                if dx > dy+5 {better += 1}
            }
        }
        print("SWEEP",scenario,"old/new mean",average(before.errors),average(after.errors),
              "hits",before.hits,after.hits,"missing",before.missing,after.missing,
              "corrected",after.adjusted,"better/worse by >5",better,worse,"boundary",boundary)
        fflush(stdout)
        precondition(after.missing <= before.missing)
        precondition(after.errors.count+after.missing == 250)
        if scenario == "noBias" {precondition(worse == 0)}
    }
    print("PASS independent synthetic stress sweep, 1000 cases")
}
#endif
