#if SELFTEST
import Foundation

func exerciseMarkerTracker() {
    let w = 1470.0,h = 956.0,aspect = w/h
    func dist(_ p:CGPoint,_ q:CGPoint)->Double {hypot((p.x-q.x)*w,(p.y-q.y)*h)}
    func features(_ p:CGPoint)->Vec {
        let pair = [Double(p.x-0.5)*0.16,Double(p.y-0.5)*0.12]
        return pair+pair+Array(repeating:0,count:80)
    }
    let map = ScreenMap(ScreenMap.anchors.map {Array(repeating:features($0),count:12)})!
    func oldAim(_ trace:ScreenTrace,_ t:Double)->Aim? {
        guard let aim = trace.aim(at:t,aspect:aspect),aim.radius <= 0.14 else {return nil}
        return aim
    }
    let center = CGPoint(x:0.5,y:0.5)
    do {
        var delayed = MarkerTracker()
        let screen = CGRect(x:0,y:0,width:w,height:h)
        for t in [0.0,0.068,0.136,0.204] {delayed.append(center,at:t,aspect:aspect)}
        precondition(delayed.footprint(at:0.293,in:screen).count == 2)
        precondition(delayed.referenceFootprint(at:0.293,in:screen).count == 4)
        precondition(delayed.referenceFootprint(at:0.355,in:screen).isEmpty)
        delayed.append(nil,at:0.36,aspect:aspect,eyesVisible:false)
        precondition(delayed.referenceFootprint(at:0.37,in:screen).isEmpty)
        var slow = MarkerTracker()
        for i in 0...3 {slow.append(center,at:Double(i)/12,aspect:aspect)}
        precondition(slow.referenceFootprint(at:0.27,in:screen).count == 3)
        precondition(slow.sidebarSamples(at:0.27,in:screen).count == 4)
        precondition(slow.sidebarSamples(at:0.42,in:screen).isEmpty)
        print("PASS passive gaze: delayed steady samples 2 -> 4, stale and lost frames rejected")
    }
    for rate in [15,30] {
        var old = ScreenTrace(),tracker = MarkerTracker()
        var oldMoves = [Double](),newMoves = [Double](),oldErrors = [Double](),newErrors = [Double]()
        var lastOld:CGPoint?,lastNew:CGPoint?
        var oldCount = 0,newCount = 0,pairs = 0,oldSpikes = 0,newSpikes = 0
        for i in 0..<(rate*12) {
            let t = Double(i)/Double(rate)
            // Known center, periodic wobble and one isolated spike per second.
            let p = CGPoint(x:0.5+0.026*sin(14*t)+0.012*cos(42*t)+(i%rate == 4 ? 0.13:0),
                            y:0.5+0.034*cos(19*t)+0.013*sin(47*t))
            let point = map.point(features(p))!
            old.append(point,at:t)
            tracker.append(point,at:t,aspect:aspect)
            let a = oldAim(old,t)?.point,b = tracker.read(at:t)
            if a != nil {oldCount += 1}
            if b.pin != nil {newCount += 1}
            if i%rate == 4 {
                if a != nil {oldSpikes += 1}
                if b.pin != nil {newSpikes += 1}
            }
            if let a,let pin = b.pin {
                oldErrors.append(dist(a,center))
                newErrors.append(dist(pin.point,center))
            }
            // Compare the identical adjacent frames, not a different subset.
            if let a,let preview = b.preview,let x = lastOld,let y = lastNew {
                oldMoves.append(dist(a,x));newMoves.append(dist(preview.point,y))
                pairs += 1
            }
            lastOld = a;lastNew = b.preview?.point
        }
        print("REPLAY",rate,"Hz frames",12*rate,"matched pairs",pairs,"mean step",average(oldMoves),average(newMoves),
              "eligible",oldCount,newCount,"including spikes",oldSpikes,newSpikes,"matched pins",oldErrors.count,"mean target error",average(oldErrors),average(newErrors))
        precondition(pairs > rate*3 && average(newMoves)<average(oldMoves)*0.65)
        // A lock on the spike itself is undesirable even if it makes
        // the percentage of eligible frames appear higher.
        precondition(newSpikes == 0 && average(newErrors)<average(oldErrors))
        precondition(newCount >= oldCount-oldSpikes)
    }

    var tracker = MarkerTracker(),legacy = ScreenTrace()
    for i in 0..<8 {
        let t = Double(i)*0.034
        let p = i == 5 || i == 3 ? CGPoint(x:0.61,y:0.5) : center
        tracker.append(p,at:t,aspect:aspect);legacy.append(p,at:t)
    }
    let sample = 7*0.034
    precondition(oldAim(legacy,sample) == nil && tracker.read(at:sample).pin?.point == center)
    tracker.append(nil,at:0.27,aspect:aspect,eyesVisible:false)
    precondition(tracker.read(at:0.27).pin == nil && tracker.read(at:0.27).state == .lost)
    tracker.append(nil,at:0.31,aspect:aspect)
    precondition(tracker.read(at:0.31).state == .outside && tracker.read(at:0.55).preview == nil)
    var switching = MarkerTracker()
    for i in 0..<20 {switching.append(center,at:Double(i)*0.04,aspect:aspect)}
    let next = CGPoint(x:0.84,y:0.22)
    var delay:Double?
    for i in 0..<18 {
        let t = 0.8+Double(i)*0.04
        switching.append(next,at:t,aspect:aspect)
        let result = switching.read(at:t)
        if let aim = result.pin {
            precondition(dist(aim.point,next)<1 && dist(result.preview!.point,next)<1)
            if delay == nil {delay = t-0.8}
        }
    }
    precondition(delay != nil && delay!<=0.35)
    var rolling = MarkerTracker(),conflict = MarkerTracker(),offset = MarkerTracker()
    var accepted = 0
    for i in 0..<30 {
        let t = Double(i)/30
        rolling.append(CGPoint(x:0.2+0.5*t,y:0.5),at:t,aspect:aspect)
        if i >= 10 && rolling.read(at:t).pin != nil {accepted += 1}
        conflict.append(i%2 == 0 ? center:next,at:t,aspect:aspect)
        precondition(conflict.read(at:t).pin == nil)
        offset.append(CGPoint(x:0.60,y:0.5),at:t,aspect:aspect)
    }
    let bias = dist(offset.read(at:29.0/30).pin!.point,center)
    precondition(accepted == 0 && bias>146)
    print("PASS outliers 6/8, lost/outside/expired, switch ms",delay!*1000,"sweep locks",accepted,
          "alternating rejected, constant offset remains",bias)
}
#endif

#if SELFTEST
func exerciseFollowRing() {
    let p = CGPoint(x:0.25,y:0.30),q = CGPoint(x:0.70,y:0.66)
    for hz in [12.0,15,30] {
        var tracker = FollowTracker()
        let aspect = 1.54
        func next(_ value:CGPoint?,_ index:Int)->CGPoint? {
            tracker.observe(value,at:Double(index)/hz,aspect:aspect)
        }
        precondition(next(p,0) == nil && next(p,1) == p)
        precondition(next(q,2) == nil && next(q,3) == q)
        for i in 4..<24 {precondition(next(i%2 == 0 ? p:q,i) == nil)}
        precondition(next(q,24) == q && next(nil,25) == nil)
        precondition(next(p,26) == nil && next(p,27) == p && next(p,34) == nil)
        precondition(next(p,35) == p && next(CGPoint(x:-0.2,y:0.3),36) == nil)
        var raw = 0.0,filtered = 0.0
        var last:CGPoint?,lastRaw:CGPoint?
        for i in 37..<157 {
            let v = CGPoint(x:p.x+0.012*sin(Double(i)*1.7),y:p.y+0.023*cos(Double(i)*1.3))
            if let x = next(v,i) {
                if let last,let lastRaw {
                    raw += hypot((v.x-lastRaw.x)*aspect,v.y-lastRaw.y)
                    filtered += hypot((x.x-last.x)*aspect,x.y-last.y)
                }
                last = x;lastRaw = v
            }
        }
        precondition(filtered < raw*0.65)
        print("PASS ring",hz,"Hz switch ms",1000/hz,"wobble path ratio",filtered/raw)
    }
    var track = FollowTracker()
    for i in 0...45 {
        let p = CGPoint(x:0.1+Double(i)*0.017,y:0.5)
        let mark = track.observe(p,at:Double(i)/30,aspect:1.5)
        if i>0 {precondition(mark != nil && abs(mark!.x-p.x)<0.04)}
    }
    print("PASS follow through sweep, no dwell")
}
#endif
