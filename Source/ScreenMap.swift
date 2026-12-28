import Foundation

// Convert missing, mistyped and out-of-range calibration fields to a single
// decoding failure. Never pad a truncated model or silently drop a bad fit.
func invalidCalibration(_ decoder:Decoder) -> DecodingError {
    .dataCorrupted(.init(codingPath:decoder.codingPath,debugDescription:"Invalid calibration parameters"))
}

// Normalized coordinates, top left origin. Targets are training anchors only.
// Fit continuous X/Y with regularized least squares over the displayed anchors.
struct ScreenMap {
    // Keep rebuilt legacy apps and control modes on their original calibration.
#if EDGE_RING || SELFTEST
    static let edgeTracking = true
#else
    static let edgeTracking = false
#endif
    // Leave the top centre clear for a floating launcher and its task bar.
    // Both the displayed cues and the fit use this exact, asymmetric layout.
    static let anchors:[CGPoint] = [0,4,8,2,6,1,7,3,5].map { cell in
        if cell == 1 {return CGPoint(x:0.5,y:0.30)}
        if edgeTracking {
            let axis = [0.07,0.50,0.93]
            return CGPoint(x:axis[cell%3],y:axis[cell/3])
        }
        return CGPoint(x:0.10+Double(cell%3)*0.40,y:0.10+Double(cell/3)*0.40)
    }
    static let fine = [CGPoint(x:0.28,y:0.34),CGPoint(x:0.72,y:0.68),
                       CGPoint(x:0.72,y:0.34),CGPoint(x:0.28,y:0.68)]
    static let full = anchors + fine
    private let targetMean:CGPoint
    private let center, weights, horizontal, vertical:Vec
    private let extent:Double

    // Fit a single gain about the target mean, using unclipped training
    // predictions. Reject weak or inconsistent axes instead of boosting noise.
    static func compensated(_ coefficients:Vec,rows:[Vec],targets:Vec)->Vec {
        guard edgeTracking else {return coefficients}
        var power = 0.0, cross = 0.0, signal = 0.0
        for (row,target) in zip(rows,targets) {
            let prediction = zip(row,coefficients).reduce(0.0) { $0+$1.0*$1.1 }
            power += prediction*prediction
            cross += prediction*target
            signal += target*target
        }
        guard power > 1e-10,signal > 1e-10 else {return coefficients}
        let gain = cross/power
        // The reduction in squared error must exceed the residual error.
        // A high correlation alone can still conceal more noise than shrinkage.
        let residual = signal-gain*cross
        let reduction = (gain-1)*(gain-1)*power
        guard gain > 1,gain <= 1.25,residual <= 0.01*signal,
              reduction > residual else {return coefficients}
        return coefficients.map { $0*gain }
    }

    init?(_ samples:[[Vec]], targets:[CGPoint] = Self.anchors) {
        let n = targets.count
        guard n >= Self.anchors.count else {return nil}
        let mean = CGPoint(x:average(targets.map {Double($0.x)}),y:average(targets.map {Double($0.y)}))
        targetMean = mean
        // A still-photo benchmark has one independent exposure per target.
        // Never duplicate it to simulate a fixation or relax a live check.
#if POSTURE_REPLAY
        let minimum = samples.allSatisfy({$0.count == 1}) ? 1 : 6
#else
        let minimum = 6
#endif
        guard samples.count == n, samples.allSatisfy({ $0.count >= minimum && $0.allSatisfy { $0.count == 84 && $0.allSatisfy(\.isFinite) } }) else {return nil}
        let means = samples.map(robust)
        let origin = means[0].indices.map { k in average(means.map { $0[k] }) }
        var w = Vec()
        for k in origin.indices {
            let signal = average(means.map { pow($0[k]-origin[k],2) })
            let noise = average(samples.indices.map { i in
                average(samples[i].map { pow($0[k]-means[i][k],2) })
            }) + (k < 4 ? 0.00006:0.012)
            w.append(pow(signal/(signal+noise),2)/noise * (k<4 ? 7:1))
        }
        let rows = means.map { row in zip(row,origin).map(-) }
        func dot(_ a:Vec,_ b:Vec)->Double {
            w.indices.reduce(0.0) { $0+w[$1]*a[$1]*b[$1] }
        }
        let scale = average(rows.map { dot($0,$0) })
        guard scale > 0.01,scale.isFinite else {return nil}
        var system = [[Double]]()
        for i in 0..<n {
            var row = rows.map { dot(rows[i],$0)/scale }
            row[i] += 0.12
            row += [Double(targets[i].x-mean.x),Double(targets[i].y-mean.y)]
            system.append(row)
        }
        // The regularized Gram matrix is positive definite.
        for i in 0..<n {
            let pivot = system[i][i]
            guard pivot > 1e-9 else {return nil}
            system[i] = system[i].map { $0/pivot }
            for j in 0..<n where i != j {
                let factor = system[j][i]
                for k in i..<(n+2) {system[j][k] -= factor*system[i][k]}
            }
        }
        func coefficients(_ axis:Int)->Vec {
            w.indices.map { k in
                let sum = rows.indices.reduce(0.0) { $0 + rows[$1][k]*system[$1][n+axis] }
                return w[k]*sum/scale
            }
        }
        center = origin
        weights = w
        horizontal = Self.compensated(coefficients(0),rows:rows,targets:targets.map {Double($0.x-mean.x)})
        vertical = Self.compensated(coefficients(1),rows:rows,targets:targets.map {Double($0.y-mean.y)})
        extent = max(scale*5,2*rows.map {dot($0,$0)}.max()!)
        // Degenerate calibrations must not collapse all looks to one point.
        for i in 0..<n {
            let target = targets[i]
            guard let p = point(means[i]), hypot(p.x-target.x,p.y-target.y) < 0.29 else {return nil}
        }
    }
    func point(_ row:Vec)->CGPoint? {
        guard let p = projected(row) else {return nil}
        return CGPoint(x:max(0,min(1,p.x)),y:max(0,min(1,p.y)))
    }
    // Apply any posture offset before checking the screen edges.
    func projected(_ row:Vec)->CGPoint? {
        guard row.count == center.count else {return nil}
        var x = Double(targetMean.x), y = Double(targetMean.y), norm = 0.0
        for k in center.indices {
            let delta = row[k]-center[k]
            x += horizontal[k]*delta
            y += vertical[k]*delta
            norm += weights[k]*delta*delta
        }
        guard norm <= extent, (-0.22...1.22).contains(x),(-0.22...1.22).contains(y) else {return nil}
        return CGPoint(x:x,y:y)
    }
}

extension ScreenMap: Codable {
    init(from decoder:Decoder) throws {
        do {
            let c = try decoder.container(keyedBy:CodingKeys.self)
            targetMean = try c.decode(CGPoint.self,forKey:.targetMean)
            center = try c.decode(Vec.self,forKey:.center)
            weights = try c.decode(Vec.self,forKey:.weights)
            horizontal = try c.decode(Vec.self,forKey:.horizontal)
            vertical = try c.decode(Vec.self,forKey:.vertical)
            extent = try c.decode(Double.self,forKey:.extent)
            guard (0...1).contains(targetMean.x), (0...1).contains(targetMean.y),
                  [center,weights,horizontal,vertical].allSatisfy({$0.count == 84}),
                  center.allSatisfy({abs($0) <= 1e4}),
                  weights.enumerated().allSatisfy({(0...($0.offset < 4 ? 116667.0 : 84.0)).contains($0.element)}),
                  weights.contains(where:{$0 > 0}), (0.05...1e12).contains(extent),
                  [horizontal,vertical].allSatisfy({axis in
                      axis.contains(where:{$0 != 0}) && axis.allSatisfy({abs($0) <= 1e8})
                  }) else {throw invalidCalibration(decoder)}
        } catch {throw invalidCalibration(decoder)}
    }
}

struct Aim {
    var point:CGPoint
    var radius:Double // fraction of display height
    func position(in rect:CGRect) -> CGPoint {
        CGPoint(x:rect.minX+min(rect.width-1,point.x*rect.width),
                y:rect.minY+min(rect.height-1,point.y*rect.height))
    }
    mutating func shift(_ x:Double,_ y:Double, aspect:Double) {
        point.x = min(1,max(0,point.x+x*radius/aspect))
        point.y = min(1,max(0,point.y+y*radius))
    }
}

struct ScreenTrace {
    private var frames = [(Double,CGPoint?)]()
    mutating func append(_ p:CGPoint?,at t:Double) {
        frames.removeAll { t-$0.0 > 5 }
        frames.append((t,p))
    }
    func aim(at t:Double,aspect:Double = 1.6) -> Aim? {
        var points = [CGPoint]()
        var last = t, newest = t
        for (time,p) in frames.reversed() where time <= t {
            guard let p, t-time < 0.26,last-time < 0.16 else {break}
            if points.isEmpty {newest = time}
            points.append(p)
            last = time
        }
        guard points.count >= 3, newest-last >= 0.085 else {return nil}
        let center = CGPoint(x:median(points.map {Double($0.x)}),y:median(points.map {Double($0.y)}))
        let distances = points.map { hypot(($0.x-center.x)*aspect,$0.y-center.y) }
        let spread = distances.sorted()[points.count*3/4]
        guard spread < 0.20, distances[0] < 0.20 else {return nil}
        return Aim(point:center,radius:min(0.21,0.065+spread))
    }
}

enum DesktopCommand:Equatable {
    case lock, mouseLock, follow, pointer, activate, left, right, up, down, smaller, larger, stop
    case tileLeft, tileRight, fill, restore
    static func read(_ text:String)->Self? {
        let t = String(text.filter { !$0.isWhitespace && !$0.isPunctuation })
        switch t {
        case "锁定","锁定这里","选这里","锁定位置":return .lock
        case "锁定鼠标","锁定鼠标位置":return .mouseLock
        case "跟随","跟随视线","取消锁定","解锁":return .follow
        case "鼠标过来","移动鼠标","鼠标移过来":return .pointer
        case "切换应用","切到这里","切换到这里":return .activate
        case "向左","往左","向左一点":return .left
        case "向右","往右","向右一点":return .right
        case "向上","往上","向上一点":return .up
        case "向下","往下","向下一点":return .down
        case "缩小范围","缩小光圈":return .smaller
        case "放大范围","放大光圈":return .larger
        case "窗口靠左":return .tileLeft
        case "窗口靠右":return .tileRight
        case "铺满窗口","窗口铺满":return .fill
        case "还原窗口":return .restore
        case "停止追踪","结束注视","退出桌面模式":return .stop
        default:return nil
        }
    }
}

// This state machine receives final voice commands only. A moving (cyan)
// highlight can never authorize a desktop operation.
struct DesktopControl {
    private(set) var locked:Aim?
    enum Decision {case locked, follow, missed, needsLock, stop, perform(DesktopCommand)}
    mutating func apply(_ command:DesktopCommand,look:Aim?,aspect:Double) -> Decision {
        switch command {
        case .stop:locked = nil;return .stop
        case .follow:locked = nil;return .follow
        case .restore:return .perform(.restore)
        case .lock,.mouseLock:locked = look;return look == nil ? .missed:.locked
        default:break
        }
        guard var aim = locked else {return .needsLock}
        switch command {
        case .left:aim.shift(-1,0,aspect:aspect)
        case .right:aim.shift(1,0,aspect:aspect)
        case .up:aim.shift(0,-1,aspect:aspect)
        case .down:aim.shift(0,1,aspect:aspect)
        case .smaller:aim.radius = max(0.008,aim.radius/2)
        case .larger:aim.radius = min(0.3,aim.radius*2)
        default:return .perform(command)
        }
        locked = aim
        return .locked
    }
}
