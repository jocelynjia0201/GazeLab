import Foundation

// Distances use screen heights, so the stability test is circular on any display.
// The display filter never supplies evidence to the pin decision.
struct MarkerTracker {
    enum State:String {
        case waiting = "有效样本不足"
        case lost = "未看清双眼"
        case outside = "超出校准范围"
        case stale = "视线信号中断"
        case scattered = "落点分散"
        case moving = "视线在移动"
        case ready = "可以固定"
    }
    struct Reading {
        let preview:Aim?
        let pin:Aim?
        let state:State
    }
    private var samples = [(time:Double,point:CGPoint)]()
    private var last = -Double.infinity
    private var filtered:CGPoint?
    private var candidate:Aim?
    private var state = State.waiting
    private var lastGood = -Double.infinity
    private var lastDraw = -Double.infinity
    private var consecutive = 0

    // Return raw support, never the smoothed preview, for element checks.
    func footprint(at time:Double,in screen:CGRect)->[CGPoint] {
        samples.filter {time >= $0.time && time-$0.time < 0.21}.map {
            Aim(point:$0.point,radius:0).position(in:screen)
        }
    }
    // For passive marking only. Check freshness against the wall clock,
    // but measure the sample span on the camera timeline. Otherwise Vision
    // processing time can leave fewer than three samples in a steady gaze.
    func referenceFootprint(at time:Double,in screen:CGRect)->[CGPoint] {
        guard time >= last,time-last < 0.15,candidate != nil else {return []}
        return footprint(at:last,in:screen)
    }
    func sidebarSamples(at time:Double,in screen:CGRect)->[CGPoint] {
        let recent = referenceFootprint(at:time,in:screen)
        // 12 Hz gives just three samples in 210 ms. Use one more actual
        // observation from this fixation, never a duplicated or filtered point.
        guard recent.count == 3,samples.count >= 4 else {return recent}
        return samples.suffix(4).map {Aim(point:$0.point,radius:0).position(in:screen)}
    }
    func read(at time:Double)->Reading {
        guard time >= last,time-last < 0.16 else {
            return Reading(preview:nil,pin:nil,state:last.isFinite ? .stale:.waiting)
        }
        // Briefly bridge a blink visually. A missing frame can never grant a pin.
        let preview = time-lastDraw < 0.16 ? filtered.map {Aim(point:$0,radius:0.07)} : nil
        return Reading(preview:preview,pin:candidate,state:state)
    }

    mutating func append(_ point:CGPoint?,at t:Double,aspect:Double,eyesVisible:Bool = true) {
        guard t.isFinite,t > last else {return}
        last = t
        candidate = nil
        if t-lastGood >= 0.16 {
            samples.removeAll(keepingCapacity:true)
            consecutive = 0
            filtered = nil
        }
        guard let point,point.x.isFinite,point.y.isFinite else {
            consecutive = 0
            state = eyesVisible ? .outside:.lost
            return
        }
        lastGood = t
        consecutive += 1
        samples.removeAll {t-$0.time > 0.30}
        samples.append((t,point))
        state = .waiting
        guard samples.count >= 3, t-samples[0].time >= 0.085 else {return}
        func distance(_ a:CGPoint,_ b:CGPoint)->Double {hypot((a.x-b.x)*aspect,a.y-b.y)}
        func middle(_ points:[CGPoint])->CGPoint {
            CGPoint(x:median(points.map{Double($0.x)}),y:median(points.map{Double($0.y)}))
        }
        let points = samples.map(\.point)
        let center = middle(points)
        // Same 7.5% bound as 2.2. Count actual support instead of rounding a
        // percentile index up to the maximum for short sequences.
        let cluster = samples.filter {distance($0.point,center) <= 0.075}
        guard cluster.count >= 3,cluster.count*10 >= samples.count*7,
              cluster.last!.time-cluster.first!.time >= 0.085 else {state = .scattered;return}
        let target = CGPoint(x:average(cluster.map{Double($0.point.x)}),y:average(cluster.map{Double($0.point.y)}))
        // A new distant point must veto the older cluster. Do not treat
        // back-and-forth noise as a deliberate sweep in one direction.
        guard consecutive >= 2,distance(point,target) <= 0.10 else {state = .moving;return}
        let accepted = cluster.map(\.point)
        let path = zip(accepted,accepted.dropFirst()).reduce(0.0) {$0+distance($1.0,$1.1)}
        let travel = distance(accepted.first!,accepted.last!)
        if travel > 0.08 && travel > 0.70*path {state = .moving;return}
        let spread = cluster.map {distance($0.point,target)}.sorted()
        candidate = Aim(point:target,radius:min(0.14,0.065+spread[spread.count*3/4]))
        state = .ready

        // Suppress micro-jitter, but never animate a long jump across unrelated
        // controls. On a new fixation start directly at the new estimate.
        let elapsed = t-lastDraw
        if let old = filtered, elapsed < 0.16, distance(old,target) < 0.08 {
            let delta = distance(old,target)
            if delta > 0.009 {
                let gain = (1-exp(-elapsed/0.09)) * (1-0.009/delta)
                filtered = CGPoint(x:old.x+(target.x-old.x)*gain,y:old.y+(target.y-old.y)*gain)
            }
        } else {filtered = target}
        lastDraw = t
    }
}
