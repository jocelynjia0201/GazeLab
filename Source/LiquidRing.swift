import SwiftUI

// Display only. Coordinates here are in screen heights, including the x axis.
// Neither the tracker nor the reference and action paths consume these values.
private struct RingStability {
    private struct Sample {
        let point: CGPoint
        let time: Double
    }
    private var recent: [Sample] = []
    private var average: CGPoint?
    private var held: CGPoint?
    private(set) var shortMove = false

    // Dampen repeated horizontal reversals in a small area, regardless of
    // intent. Allow a brief pause after a leftward return to a lower row.
    private func scanning(paused: Bool) -> Bool {
        guard let first = recent.first else { return false }
        var low = first.point, high = low
        var extreme = low.x, direction = 0, turns = 0
        var lineReturn = false, start = 0
        for (index,sample) in recent.enumerated() {
            let p = sample.point
            low.x = min(low.x,p.x); high.x = max(high.x,p.x)
            low.y = min(low.y,p.y); high.y = max(high.y,p.y)
            if high.x-low.x > 0.155 || high.y-low.y > 0.095 { return false }
            while start < index && sample.time-recent[start].time > 0.20 { start += 1 }
            let before = recent[start].point
            if before.x-p.x > 0.035 && (0.012...0.05).contains(p.y-before.y) { lineReturn = true }
            let dx = p.x-extreme
            if abs(dx) >= 0.011 {
                let sign = dx > 0 ? 1 : -1
                if direction != 0 && sign != direction { turns += 1 }
                direction = sign
            }
            if (direction > 0 && dx > 0) || (direction < 0 && dx < 0) { extreme = p.x }
        }
        let width = high.x-low.x
        guard ((lineReturn && turns >= 1) || (!paused && turns >= 2)), width >= 0.06 else { return false }
        // Two clusters separated by quick jumps are ambiguous. Require
        // positions spread through the middle before damping a sweep.
        let middle = recent.filter { abs($0.point.x-(high.x+low.x)/2) < width*0.22 }
        return middle.count*5 >= recent.count
    }

    mutating func update(_ p: CGPoint, at time: Double) -> CGPoint {
        shortMove = false
        recent.removeAll { time-$0.time > 1.6 }
        let dt = time - (recent.last?.time ?? time)
        recent.append(Sample(point:p,time:time))
        guard let a = average, let h = held, dt > 0 else {
            average = p; held = p
            return p
        }
        let start = recent.lastIndex { time-$0.time >= 0.12 } ?? 0
        let window = recent[start...]
        // Clear the turn history on a pause, not just the current damping.
        // Two nearby items with separate dwells should remain distinct.
        let paused = time-recent[start].time >= 0.12 &&
            window.allSatisfy { abs($0.point.x-p.x) < 0.0035 }
        let dwell = recent[(recent.lastIndex { time-$0.time >= 0.22 } ?? 0)...]
        let stopped = paused && dwell.allSatisfy { abs($0.point.x-p.x) < 0.004 }
        let scan = !stopped && scanning(paused:paused)
        if paused && !scan { recent = Array(window) }
        if !scan, let first = window.first, window.count >= 2 {
            // Include turns: net displacement alone misses a return trip.
            let excursion = window.reduce(0.0) { max($0,hypot(p.x-$1.point.x,p.y-$1.point.y)) }
            shortMove = (0.007..<0.04).contains(excursion)
            let net = hypot(p.x-first.point.x,p.y-first.point.y)
            let travel = zip(window,window.dropFirst()).reduce(0.0) {
                $0 + hypot($1.1.point.x-$1.0.point.x,$1.1.point.y-$1.0.point.y)
            }
            if net > 0.0035 && net > 0.94*travel {
                average = p; held = p
                return p
            }
        }
        // Only slow x while scanning. Cap displacement even on a line return.
        let x = scan ? p.x - min(0.062,max(-0.062,(p.x-h.x)*exp(-dt/0.24))) : p.x
        let d = hypot(x-h.x,p.y-h.y)
        let gain = 1-exp(-dt/0.065) * (1-min(1,d/0.010))
        let q = CGPoint(x:a.x+(x-a.x)*gain,y:a.y+(p.y-a.y)*gain)
        average = q
        // Compare with the last accepted location, not the last input.
        // Successive small steps can accumulate instead of stalling a pan.
        if hypot(q.x-h.x,q.y-h.y) <= 0.0015 { return h }
        held = q
        return q
    }
}

// One Euro on a radial soft threshold. Filter signed velocity so tiny
// back-and-forth movements cancel instead of raising the cutoff at rest.
private struct SteadyStability {
    private static let deadzone = 0.011
    private static let minCutoff = 1.25, beta = 20.0, dCutoff = 1.2
    private var previous: CGPoint?
    private var velocity = CGPoint.zero
    private var output = CGPoint.zero

    mutating func update(_ point: CGPoint, dt: Double) -> CGPoint {
        defer { previous = point }
        guard let previous, dt > 0, dt < RingMotion.steadyGrace else {
            velocity = .zero
            output = point
            return point
        }
        func alpha(_ cutoff: Double) -> Double {
            1 / (1 + 1 / (2 * .pi * cutoff * dt))
        }
        let derivativeGain = alpha(Self.dCutoff)
        velocity.x += derivativeGain * ((point.x-previous.x)/dt - velocity.x)
        velocity.y += derivativeGain * ((point.y-previous.y)/dt - velocity.y)

        let dx = point.x-output.x, dy = point.y-output.y
        let distance = hypot(dx,dy)
        let speed = hypot(velocity.x,velocity.y)
        let activeDeadzone = Self.deadzone * max(0, 1 - speed / 0.14)
        guard distance > activeDeadzone else { return output }
        let cutoff = Self.minCutoff + Self.beta * speed
        let gain = alpha(cutoff) * (distance-activeDeadzone) / distance
        output.x += gain * dx
        output.y += gain * dy
        return output
    }
}

struct RingMotion {
    static let steadyGrace = 0.28
#if STEADY_RING
    private static let defaultSteady = true
#else
    private static let defaultSteady = false
#endif
    let steady: Bool
    private var steadyStability = SteadyStability()

    init(steady: Bool = RingMotion.defaultSteady) {
        self.steady = steady
    }

    mutating func reset() {
        self = Self(steady:steady)
    }

    private struct Step {
        let from, to: CGPoint
        let time, duration: Double
    }
    private var steps: [Step] = []
    private var target: CGPoint?
    private var stability = RingStability()
    private(set) var lastValid = -Double.infinity
    private(set) var visible = false
    static let settle = 0.175
    var end: Double { steps.last.map { $0.time+$0.duration } ?? -.infinity }

    // Missing frames never advance the last confirmed position or its clock.
    mutating func observe(_ point: CGPoint?, pendingJump: Bool, at time: Double,
                          displayTime: Double? = nil, aspect: Double) {
        let renderTime = displayTime ?? time
        guard time.isFinite, renderTime.isFinite, aspect.isFinite, aspect > 0 else { reset(); return }
        let dt = time-lastValid
        if dt >= (steady ? Self.steadyGrace : FollowTracker.lifetime) || dt < 0 {
            reset()
        }
        guard let point else {
            if steady { return }
            if pendingJump && visible {
                visible = false
            } else { reset() }
            return
        }
        guard (0...1).contains(point.x), (0...1).contains(point.y) else { reset(); return }
        if steady && dt == 0 { reset() }
        lastValid = time
        visible = true
        steps.removeAll { renderTime-$0.time >= $0.duration }
        let p = CGPoint(x:point.x*aspect,y:point.y)
        let next = steady ? steadyStability.update(p,dt:dt) : stability.update(p,at:time)
        if let target, next != target {
            // Nearby directed moves need only a short tween. Keep both
            // ends ordered in time even if an earlier stretch is unfinished.
            let tween: Double
            if steady {
                tween = hypot(next.x-target.x,next.y-target.y) < 0.04 ? 0.095 : 0.145
            } else {
                tween = stability.shortMove ? 0.028 : Self.settle
            }
            let duration = max(end-renderTime,tween)
            steps.append(Step(from:target,to:next,time:renderTime,duration:duration))
        }
        target = next
    }

    // Sum smooth steps instead of restarting a transition each camera frame.
    // Each end is a convex blend of recent points, even through a reversal.
    func ends(at time: Double) -> (front:CGPoint, back:CGPoint)? {
        guard visible, let target else { return nil }
        func position(_ fraction: Double) -> CGPoint {
            var p = target
            for step in steps {
                let u = min(1,max(0,(time-step.time)/(step.duration*fraction)))
                let rest = 1-u*u*(3-2*u)
                p.x += (step.from.x-step.to.x)*rest
                p.y += (step.from.y-step.to.y)*rest
            }
            return p
        }
        return (position(steady ? 0.40 : 0.32),position(1))
    }
}

struct RingContour {
    let path: CGPath
    let radius: CGFloat
    let center: CGPoint
    let length: CGFloat
    let edgePoint: CGPoint?

    init?(motion: RingMotion, at time: Double, size: CGSize, insetEdges: Bool = true) {
        guard let (front,back) = motion.ends(at:time), min(size.width,size.height) >= 16 else { return nil }
        let h = size.height
        let r = min(min(size.width,h)*0.38,min(96,max(56,h*0.081)))
        let margin = insetEdges ? r*1.10 : 0
        func inset(_ p: CGPoint) -> CGPoint {
            CGPoint(x:min(size.width-margin,max(margin,p.x*h)),y:min(h-margin,max(margin,p.y*h)))
        }
        let a = inset(front), b = inset(back)
        let dx = a.x-b.x, dy = a.y-b.y
        let distance = hypot(dx,dy)
        center = CGPoint(x:(a.x+b.x)/2,y:(a.y+b.y)/2)
        length = distance
        // Narrow slightly under tension, then recover a true circle.
        radius = r * (1-0.20*distance/(distance+r*2))
        let rect = CGRect(x:-radius,y:-radius,width:distance+2*radius,height:2*radius)
        var transform = CGAffineTransform(translationX:b.x,y:b.y).rotated(by:atan2(dy,dx))
        path = CGPath(roundedRect:rect,cornerWidth:radius,cornerHeight:radius,transform:&transform)
        let actual = CGPoint(x:front.x*h,y:front.y*h)
        edgePoint = insetEdges && actual != a ? actual : nil
    }

    // Shared by the overlay and the offline renderer. No image textures.
    func paint(in c: CGContext, approximate: Bool) {
        c.saveGState()
        defer { c.restoreGState() }
        let w = radius*0.154
        c.setLineJoin(.round)
        c.setLineCap(.round)
        func stroke(_ width: CGFloat, _ color: CGColor) {
            c.addPath(path)
            c.setStrokeColor(color)
            c.setLineWidth(width)
            c.strokePath()
        }
        for i in (1...10).reversed() {
            let f = CGFloat(i)/10
            stroke(w*(1+3.5*f),CGColor(red:0.01,green:0.60,blue:1,alpha:0.010+0.085*(1-f)*(1-f)))
        }
        if approximate { c.setLineDash(phase:0,lengths:[1.7*w,1.8*w]) }
        stroke(w*1.22,CGColor(red:0.03,green:0.28,blue:0.98,alpha:0.37))
        c.saveGState()
        c.addPath(path)
        c.setLineWidth(w)
        c.replacePathWithStrokedPath()
        c.clip()
        let colors = [CGColor(red:0.05,green:0.89,blue:1,alpha:0.89),
                      CGColor(red:0.01,green:0.58,blue:1,alpha:0.86),
                      CGColor(red:0.12,green:0.35,blue:1,alpha:0.90)]
        let bounds = path.boundingBoxOfPath
        if let gradient = CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(), colors:colors as CFArray,locations:nil) {
            c.drawLinearGradient(gradient,start:bounds.origin,end:CGPoint(x:bounds.maxX,y:bounds.maxY),options:[])
        }
        c.restoreGState()
        stroke(w*0.43,CGColor(red:0.64,green:0.97,blue:1,alpha:0.38))
        // Keep the loop closed at the display edge. Mark the true position
        // separately so the inset loop does not suggest a different target.
        if let edgePoint {
            c.setFillColor(CGColor(red:0.0,green:0.65,blue:1,alpha:0.94))
            c.fillEllipse(in:CGRect(x:edgePoint.x-w/2,y:edgePoint.y-w/2,width:w,height:w))
        }
    }
}

#if LIQUID_RING || STEADY_RING
struct LiquidRing: View {
    let motion: RingMotion
    let approximate: Bool
    @State private var finished = -Double.infinity
#if EDGE_RING
    private let insetEdges = false
#else
    private let insetEdges = true
#endif

    var body: some View {
        TimelineView(.animation(minimumInterval:1/60,paused:finished >= motion.end)) { _ in
            let time = ProcessInfo.processInfo.systemUptime
            Canvas { context, size in
                if let ring = RingContour(motion:motion,at:time,size:size,insetEdges:insetEdges) {
                    context.withCGContext { ring.paint(in:$0,approximate:approximate) }
                }
            }
        }
        .task(id:motion.end) {
            let delay = motion.end - ProcessInfo.processInfo.systemUptime
            if delay > 0 { try? await Task.sleep(for:.seconds(delay+0.02)) }
            if !Task.isCancelled { finished = motion.end }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
#endif
