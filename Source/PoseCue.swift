import Foundation

struct PoseAnchor {
    let v:Vec
    let y:Double
}
struct VerticalMap {
    var dimension:Int { mean.count }
    private let mean:Vec
    private let y0:Double
    private let w:Vec

    // Ridge regression in sample space so a 528-value crop can use the same
    // regularization policy as the 2-value estimator. No training-set clipping.
    init?(_ train:[PoseAnchor]) {
        guard train.count >= 6, let n=train.first?.v.count,n>0,
              train.allSatisfy({$0.v.count == n && $0.v.allSatisfy(\.isFinite) && $0.y.isFinite}) else {return nil}
        let center = (0..<n).map{i in average(train.map{$0.v[i]})}
        let target = average(train.map(\.y))
        let a = train.map{zip($0.v,center).map(-)}
        func dot(_ x:Vec,_ y:Vec)->Double {zip(x,y).reduce(0){$0+$1.0*$1.1}}
        let scale = average(a.map{dot($0,$0)})
        guard scale>1e-10 else {return nil}
        var m = a.map{v in a.map{dot(v,$0)}}
        var b = train.map{$0.y-target}
        for i in a.indices {m[i][i] += 0.12*scale}
        for i in a.indices {
            let pivot=m[i][i]
            guard pivot>1e-12 else {return nil}
            b[i] /= pivot
            for k in i..<a.count {m[i][k] /= pivot}
            for j in a.indices where j != i {
                let u=m[j][i]
                b[j] -= b[i]*u
                for k in i..<a.count {m[j][k] -= u*m[i][k]}
            }
        }
        let weights=(0..<n).map{i in a.indices.reduce(0.0){$0+a[$1][i]*b[$1]}}
        w=ScreenMap.compensated(weights,rows:a,targets:train.map{$0.y-target})
        mean=center
        y0=target
    }
    func predict(_ x:Vec?)->Double? {
        guard let x, x.count==w.count else {return nil}
        let y=w.indices.reduce(y0){$0+(x[$1]-mean[$1])*w[$1]}
        return y.isFinite ? y:nil
    }
}

extension VerticalMap: Codable {
    init(from decoder:Decoder) throws {
        do {
            let c = try decoder.container(keyedBy:CodingKeys.self)
            mean = try c.decode(Vec.self,forKey:.mean)
            y0 = try c.decode(Double.self,forKey:.y0)
            w = try c.decode(Vec.self,forKey:.w)
            guard (1...528).contains(mean.count), w.count == mean.count,
                  (0...1).contains(y0), mean.allSatisfy({abs($0) <= 1e4}),
                  w.allSatisfy({abs($0) <= 1e6}) else {throw invalidCalibration(decoder)}
        } catch {throw invalidCalibration(decoder)}
    }
}

// Two variants of ONE model (with/without estimated head pose), plus
// a different projection of the original eye features. These are correlated.
struct PoseVotes {
    let eye,fixed,model:CGPoint
    func suggestedY(keeping old:CGPoint,smoothed:CGPoint?=nil)->Double {
        // The original and alternate eye mappings share the same features.
        // Give this family a single vote, split equally between both fits.
        let candidate=(smoothed ?? blend).y+(old.y-eye.y)/6
        // Retain a quarter of the old location even when all checks pass.
        return old.y+0.75*(candidate-old.y)
    }
    var blend:CGPoint {
        CGPoint(x:(eye.x+fixed.x+model.x)/3,y:(eye.y+fixed.y+model.y)/3)
    }
}

struct PoseAdvisor {
    private struct Mapping: Codable {
        let x,y:VerticalMap
        init?(_ input:[Vec],targets:[CGPoint]) {
            guard input.count==targets.count,
                  let x=VerticalMap(zip(input,targets).map{PoseAnchor(v:$0.0,y:$0.1.x)}),
                  let y=VerticalMap(zip(input,targets).map{PoseAnchor(v:$0.0,y:$0.1.y)}) else {return nil}
            self.x=x;self.y=y
        }
        func at(_ v:Vec)->CGPoint? {
            guard let a=x.predict(v),let b=y.predict(v) else {return nil}
            return CGPoint(x:a,y:b)
        }
    }
    private let eye,fixed,model:Mapping
    private static func scaled(_ row:Vec)->Vec {
        row.indices.map{row[$0]*($0<4 ? 100:1)}
    }
    init?(groups:[[PoseAdjustment.Sample]],targets:[CGPoint] = ScreenMap.anchors) {
        let n=targets.count
        guard n==9,groups.count>=n else {return nil}
        var a=[Vec](), b=[Vec](), c=[Vec]()
        for group in groups.prefix(n) {
            let valid=group.filter{sample in
                guard let r=sample.readout else {return false}
                return r.model.count==2 && r.fixed.count==2 && sample.row.count==84
            }
#if POSTURE_REPLAY
            let required=group.count==1 ? 1:6
#else
            let required=6
#endif
            guard valid.count>=required,valid.count*5>=group.count*4 else {return nil}
            a.append(robust(valid.map{Self.scaled($0.row)}))
            b.append(robust(valid.compactMap{$0.readout?.fixed}))
            c.append(robust(valid.compactMap{$0.readout?.model}))
        }
        guard let eye=Mapping(a,targets:targets),let fixed=Mapping(b,targets:targets),
              let model=Mapping(c,targets:targets) else {return nil}
        self.eye=eye;self.fixed=fixed;self.model=model
    }
    func predict(_ frame:EyeSample)->PoseVotes? {
        guard let row=frame.row,let signal=frame.readout,let e=eye.at(Self.scaled(row)),
              let f=fixed.at(signal.fixed),let m=model.at(signal.model) else {return nil}
        return PoseVotes(eye:e,fixed:f,model:m)
    }
}

extension PoseAdvisor: Codable {
    init(from decoder:Decoder) throws {
        do {
            let c = try decoder.container(keyedBy:CodingKeys.self)
            eye = try c.decode(Mapping.self,forKey:.eye)
            fixed = try c.decode(Mapping.self,forKey:.fixed)
            model = try c.decode(Mapping.self,forKey:.model)
            guard eye.x.dimension == 84, eye.y.dimension == 84,
                  fixed.x.dimension == 2, fixed.y.dimension == 2,
                  model.x.dimension == 2, model.y.dimension == 2 else {throw invalidCalibration(decoder)}
        } catch {throw invalidCalibration(decoder)}
    }
}

// This runs AFTER the ordinary ring. Neither the original tracker nor its
// smoothing history ever sees a suggested correction.
struct PoseCue {
    enum Action:String {case original, vertical, hidden}
    struct Decision {
        var point:CGPoint?
        var action:Action
    }
    private var shadow=FollowTracker()
    private var window=[PoseVotes]()
    private var evidence=[(Double,HeadPose,CGPoint,Double)]()
    private var last = -Double.infinity
    private var active=false
    private var displayed:CGPoint?
    private var lastOriginal:CGPoint?
    private var misses = 0
    // A vertical fix cannot explain a large lateral translation. Leave the
    // old point alone at the edges or when no vertical motion is measurable.
    static func eligible(_ p:HeadPose,base:HeadPose,continuing:Bool=false)->Bool {
        guard base.span>0,ReferenceMotion.inRange(p,relativeTo:base),
              abs(p.center.x-base.center.x)<0.20*base.span else {return false}
        let pitch=abs(p.pitch-base.pitch)
        return (continuing && (pitch>0.01 || abs(p.center.y-base.center.y)>0.02*base.span)) || pitch>=0.025 || (abs(p.center.y-base.center.y)>0.04*base.span &&
                               abs(p.center.y-base.center.y)<0.20*base.span)
    }
    static func separation(_ old:CGPoint,_ fixed:CGPoint,_ model:CGPoint,_ mix:CGPoint,
                           eye:CGPoint,aspect:Double,continuing:Bool=false)->Double? {
        // Use only vertical disagreement. Never move the horizontal coordinate.
        let a=fixed.y-old.y,b=model.y-old.y,d=mix.y-old.y
        guard [old,fixed,model,mix,eye].allSatisfy({(0...1).contains($0.x) && (0...1).contains($0.y)}),
              (0.05...0.95).contains(old.y),a*b>0,a*d>0,min(abs(a),abs(b))>(continuing ? 0.12:0.15),abs(a-b)<0.10,
              abs(d)>(continuing ? 0.08:0.10),abs(d)<0.26,abs(mix.x-old.x)*aspect<0.12 else {return nil}
        // A second fit of the old eye signal must also disagree substantially
        // with both readings from the new model. Hysteresis only for the same fixation.
        let e=fixed.y-eye.y, f=model.y-eye.y
        guard a*e>0,b*f>0,min(abs(e),abs(f)) > (continuing ? 0.14:0.20) else {return nil}
        return d
    }
#if POSTURE_REPLAY
    // Failed negative controls. Research comparator only, never restore a missing ring.
    static func recovery(_ v:PoseVotes,pose p:HeadPose,base b:HeadPose,aspect:Double)->Bool {
        let q=v.blend
        guard b.span>0,p.span>0,abs(p.pitch-b.pitch)<0.29,abs(p.yaw-b.yaw)<0.26,
              abs(p.roll-b.roll)<0.26,abs(p.span/b.span-1)<0.28,
              hypot(p.center.x-b.center.x,p.center.y-b.center.y)<b.span*1.2,
              (0...1).contains(q.x),(0...1).contains(q.y) else {return false}
        return [v.eye,v.fixed,v.model].allSatisfy {
            abs($0.x-q.x)*aspect<0.16 && abs($0.y-q.y)<0.12
        }
    }

#endif
    mutating func apply(original:CGPoint?,votes:PoseVotes?,pose:HeadPose?,origin:HeadPose,
                        time:Double,aspect:Double)->Decision {
        let previous=displayed
        let dt=time-last
        var result=propose(original:original,votes:votes,pose:pose,origin:origin,time:time,aspect:aspect)
        defer {displayed=result.point}
        // Ease into a correction without carrying any previous adjustment
        // past a lost target, an unsupported fix or a blink. The displayed
        // point must lie between the two estimates for this exact frame.
        if result.action == .vertical,let old=original,let q=result.point,let previous,
           dt>0,dt<FollowTracker.lifetime {
            let step=min(0.055,dt*1.55)
            let limited=max(previous.y-step,min(previous.y+step,q.y))
            let y=max(min(old.y,q.y),min(max(old.y,q.y),limited))
            result=Decision(point:CGPoint(x:old.x,y:y),action:y==old.y ? .original:.vertical)
        }
        return result
    }

    private mutating func propose(original:CGPoint?,votes:PoseVotes?,pose:HeadPose?,origin:HeadPose,
                                  time:Double,aspect:Double)->Decision {
        let pass=Decision(point:original,action:original==nil ? .hidden:.original)
        guard let p=pose,p.span>0,time.isFinite,aspect.isFinite,aspect>0,origin.span>0 else {
            self=PoseCue();return pass
        }
        guard let original,ReferenceMotion.inRange(p,relativeTo:origin) else {
            self=PoseCue();return pass
        }
        if time<=last || time-last>=FollowTracker.lifetime {self=PoseCue()}
        last=time
        if votes == nil || misses > 0 {
            // Always compare to the last supported frame, never to another
            // held sample. Do not feed held positions into either estimator.
            guard active,let (stamp,head,_,_) = evidence.last,let old=lastOriginal,
                  let prior=displayed,time-stamp <= 0.12,
                  Self.eligible(p,base:origin,continuing:true),
                  hypot(head.center.x-p.center.x,head.center.y-p.center.y)<origin.span*0.035,
                  abs(head.span-p.span)<origin.span*0.03,abs(head.roll-p.roll)<0.035,
                  abs(head.pitch-p.pitch)<0.035,abs(head.yaw-p.yaw)<0.035,
                  (0...1).contains(original.x),(0.05...0.95).contains(original.y),
                  hypot((original.x-old.x)*aspect,original.y-old.y)<0.02,
                  abs(prior.y-original.y)<0.26 else {self=PoseCue();return pass}
            if votes == nil {
                guard misses < 2 else {self=PoseCue();return pass}
                misses += 1
                return Decision(point:CGPoint(x:original.x,y:prior.y),action:.vertical)
            }
        }
        guard let v=votes else {self=PoseCue();return pass}
        misses=0
        lastOriginal=original
        let mix=shadow.observe(v.blend,at:time,aspect:aspect)
        guard let mix,Self.eligible(p,base:origin,continuing:active),
              (v.fixed.y-original.y)*(v.model.y-original.y)>0,
              abs(v.blend.y-original.y)>0.06,abs(v.blend.x-original.x)*aspect<0.16,
              abs(v.fixed.y-v.model.y)<0.14 else {
            window=[];evidence=[];active=false;return pass
        }
        // One jump check on the composite. Independent filters for each signal
        // used to drop the correction even when only a single channel twitched.
        window.append(v)
        if window.count>3 {window.removeFirst()}
        func middle(_ key:KeyPath<PoseVotes,CGPoint>)->CGPoint {
            let q=window.map{$0[keyPath:key]}
            return CGPoint(x:median(q.map{Double($0.x)}),y:median(q.map{Double($0.y)}))
        }
        let eye=middle(\.eye),fixed=middle(\.fixed),model=middle(\.model)
        guard let delta=Self.separation(original,fixed,model,mix,eye:eye,aspect:aspect,continuing:active),
              delta*(v.blend.y-original.y)>0 else {
            evidence=[];active=false;return pass
        }
        let hold=0.20
        evidence.removeAll{time-$0.0>hold+FollowTracker.lifetime}
        if evidence.contains(where:{_,prev,point,d in
            hypot(prev.center.x-p.center.x,prev.center.y-p.center.y)>origin.span*0.065 ||
            abs(prev.pitch-p.pitch)>0.065 || abs(prev.yaw-p.yaw)>0.065 ||
            abs(prev.span-p.span)>origin.span*0.06 || d*delta<0 ||
            hypot((point.x-mix.x)*aspect,point.y-mix.y)>0.10 || abs(d-delta)>0.10
        }) {window=[];evidence=[];active=false;return pass}
        evidence.append((time,p,mix,delta))
        if evidence.count>32 {evidence.removeFirst()}
        guard evidence.count >= 3,time-evidence[0].0>=hold else {return pass}
        active=true
        let y=PoseVotes(eye:eye,fixed:fixed,model:model).suggestedY(keeping:original,smoothed:mix)
        guard (0...1).contains(y),abs(y-original.y)<0.26,(y-original.y)*delta>0 else {
            self=PoseCue();return pass
        }
        return Decision(point:CGPoint(x:original.x,y:y),action:.vertical)
    }
}

// Track motion even while the ordinary estimate wins, so the first frame
// crossing the boundary is checked against the preceding camera frame.
struct WidePoseFallback {
    private var previous:(pose:HeadPose,time:Double)?
    private var window = [CGPoint]()
    private var center:CGPoint?

    mutating func estimate(eye:EyeSample,votes:PoseVotes?,seats:FollowSeats,
                           paused:Bool,wideOnly:Bool,time:Double,aspect:Double)->(point:CGPoint,jumped:Bool)? {
        let dt = time - (previous?.time ?? -.infinity)
        guard let (raw,ratio,outside) = validated(eye:eye,votes:votes,seats:seats,paused:paused,
                                                 wideOnly:wideOnly,time:time,aspect:aspect) else {
            window.removeAll(keepingCapacity:true)
            center=nil
            return nil
        }
        // Start extra damping only outside the ordinary range. Keep it through
        // a continuous boundary crossing until the primary takes over.
        if dt>=FollowTracker.lifetime {window.removeAll(keepingCapacity:true);center=nil}
        if !outside && window.isEmpty {return (raw,false)}
        func distance(_ p:CGPoint,_ q:CGPoint)->Double {
            hypot((p.x-q.x)*aspect,p.y-q.y)
        }
        // Keep raw jumps intact so FollowTracker always requires two-frame confirmation.
        guard let last=window.last,let old=center else {
            window=[raw];center=raw
            return (raw,false)
        }
        if distance(raw,last)>0.095 || distance(raw,old)>0.095 {
            window=[raw];center=raw
            return (raw,true)
        }
        window.append(raw)
        if window.count>3 {window.removeFirst()}
        let target=CGPoint(x:median(window.map{Double($0.x)}),y:median(window.map{Double($0.y)}))
        let d=distance(old,target)
        let far=max(0,min(1,(1-ratio)/0.35))
        let dead=0.003+0.003*far
        guard d>dead else {return (old,false)}
        let speed=min(1,d/0.045)
        let gain=1-exp(-dt/(0.018+(0.045+0.035*far)*(1-speed)))
        let next=CGPoint(x:old.x+(target.x-old.x)*gain,y:old.y+(target.y-old.y)*gain)
        center=next
        return (next,false)
    }

    // Reject unsafe samples before smoothing, even if a prior center exists.
    private mutating func validated(eye:EyeSample,votes:PoseVotes?,seats:FollowSeats,
                                    paused:Bool,wideOnly:Bool,time:Double,aspect:Double)->(CGPoint,Double,Bool)? {
        guard eye.row != nil,let pose=eye.pose,time.isFinite,aspect.isFinite,aspect>0 else {
            previous=nil
            return nil
        }
        let last=previous
        previous=(pose,time)
        guard paused,let votes else {return nil}
        let base=seats.nearest(pose).pose
        let outside = !ReferenceMotion.inRange(pose,relativeTo:base)
        guard ReferenceMotion.inWideRange(pose,relativeTo:base),
              !wideOnly || outside else {return nil}
        if let last {
            let dt=time-last.time
            guard dt>0 else {return nil}
            if dt<FollowTracker.lifetime {
                // Allow landmark jitter, then limit travel per second. No cooldown.
                let old=last.pose
                let scale=max(old.span,pose.span)
                let shift=hypot(pose.center.x-old.center.x,pose.center.y-old.center.y)
                let angle=max(abs(pose.roll-old.roll),abs(pose.yaw-old.yaw),abs(pose.pitch-old.pitch))
                guard shift/scale < 0.055+2*dt,abs(pose.span-old.span)/scale < 0.04+dt,
                      angle < 0.035+1.8*dt else {return nil}
            }
        }
        let a=votes.model,b=votes.fixed
        let x=(a.x+b.x)/2,y=(a.y+b.y)/2
        guard [a.x,a.y,b.x,b.y].allSatisfy({(-0.15...1.15).contains($0)}),
              let point=PassiveRing.screenPoint(CGPoint(x:x,y:y)),
              hypot((a.x-b.x)*aspect,a.y-b.y)<0.30 else {return nil}
        return (point,pose.span/base.span,outside)
    }
}

// Keep the display filter separate from calibration and control selection.
struct PassiveRing {
    // Apply only to the final passive estimate, before any display smoothing.
    static func screenPoint(_ p:CGPoint)->CGPoint? {
        let bounds:ClosedRange<CGFloat> = ScreenMap.edgeTracking ? -0.06...1.06 : 0...1
        guard bounds.contains(p.x),bounds.contains(p.y) else {return nil}
        return CGPoint(x:min(1,max(0,p.x)),y:min(1,max(0,p.y)))
    }

    struct Output {
        let point:CGPoint?
        let pendingJump:Bool
        let approximate:Bool
        let wide:Bool
    }
    private var fallback = WidePoseFallback()
    private var filter = FollowTracker()
    private var cue = PoseCue()
    private var wasWide = false
    private var lastWidePoint:CGPoint?
    private var primaryFrames = 0
    private var lastTime = -Double.infinity

    mutating func observe(_ primary:CGPoint?,tracker:inout FollowPoseTracker,eye:EyeSample,
                          votes:PoseVotes?,seats:FollowSeats,correctionOrigin:HeadPose?,
                          wideOnly:Bool,time:Double,aspect:Double)->Output {
        let dt=time-lastTime
        lastTime=time
        let continuous=dt>0 && dt<FollowTracker.lifetime
        if !continuous {primaryFrames=0}
        if wasWide,let primary,!tracker.paused,(0...1).contains(primary.x),(0...1).contains(primary.y) {
            primaryFrames += 1
        } else {primaryFrames=0}
        // During confirmation only a fresh, validated fallback may remain visible.
        let waiting = primaryFrames>0 && primaryFrames<3
        let extra = fallback.estimate(eye:eye,votes:votes,seats:seats,
            paused:waiting || (primary == nil && tracker.paused),wideOnly:wideOnly,time:time,aspect:aspect)
        let stillWaiting = waiting && extra != nil
        let wide = extra != nil
        let input = stillWaiting ? extra?.point : (primary ?? extra?.point)
        let exitedWide = wasWide && !wide && !stillWaiting
        // Never carry an unconfirmed jump or a distant estimate into a precise landing.
        let nearby:Bool
        if exitedWide,continuous,let old=lastWidePoint,let primary {
            nearby=hypot((primary.x-old.x)*aspect,primary.y-old.y)<0.06
        } else {nearby=false}
        if input == nil || (wide && extra!.jumped) || (exitedWide && !nearby) {filter = FollowTracker()}
        wasWide = wide || stillWaiting
        var point = filter.observe(input,at:time,aspect:aspect)
        lastWidePoint = wide ? point:nil
        var approximate = wide || tracker.approximate
        if wide {
            cue = PoseCue()
        } else if !wideOnly,let origin=correctionOrigin {
            if point != nil {tracker.recordAuxiliary(votes)}
            let result=cue.apply(original:point,votes:votes,pose:eye.pose,
                                 origin:origin,time:time,aspect:aspect)
            point=result.point
            approximate = approximate || result.action == .vertical
        }
        return Output(point:point,pendingJump:input != nil && (!exitedWide || point != nil),
                      approximate:approximate,wide:wide)
    }
}
