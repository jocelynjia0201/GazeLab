import Foundation

// Live calibration labels only samples taken during the post-Space hold.
struct FollowCalibration {
    static let holdDuration = 2.0
    private(set) var holdStart:Double?
    mutating func beginHold(at time:Double) -> Bool {
        guard time.isFinite,holdStart == nil,index < ScreenMap.full.count else {return false}
        recent.removeAll()
        message = ""
        holdStart = time
        return true
    }
    mutating func finishHold(at time:Double) -> Bool {
        guard let start = holdStart,time.isFinite,time >= start+Self.holdDuration else {return false}
        defer {holdStart = nil;recent.removeAll()}
        return confirm(at:start+Self.holdDuration)
    }
    typealias Sample = PoseAdjustment.Sample
    private var recent = [(Double,Sample)]()
    private(set) var groups = [[Sample]]()
    private(set) var coarse:ScreenMap?
    private(set) var message = ""
    var index:Int {groups.count}
    var prompt:String {
        let n = ScreenMap.anchors.count
        let phase = index < n ? "初校  \(index+1)/\(n)" : "精校  \(index-n+1)/\(ScreenMap.fine.count)"
        let action = message.isEmpty ? "看稳蓝点，按一次空格后保持注视 2 秒" : message
        return "\(phase)    ·    \(action)    ·    Esc 退出"
    }

    mutating func add(_ eye:EyeSample,at t:Double,since start:Double) {
        guard t.isFinite,t > (recent.last?.0 ?? -.infinity) else {return}
        if let holdStart {
            guard t >= holdStart,t <= holdStart+Self.holdDuration else {return}
        } else {guard t-start >= 0.22 else {return}}
        guard let row = eye.row,row.count == 84,row.allSatisfy(\.isFinite),let p = eye.pose,
              p.span > 0,[Double(p.center.x),Double(p.center.y),p.span,p.roll,p.yaw,p.pitch].allSatisfy(\.isFinite)
        else {
            if holdStart == nil {recent.removeAll()}
            return
        }
        if holdStart == nil {
            if let last = recent.last,t-last.0 >= 0.16 {recent.removeAll()}
            recent.removeAll {t-$0.0 > 0.62}
        }
        recent.append((t,Sample(row:row,pose:p,anchor:index,readout:eye.readout)))
    }

    mutating func confirm(at time:Double)->Bool {
        guard index < ScreenMap.full.count else {return false}
        message = "未能连续看稳，请按空格重试"
        if let holdStart {
            guard time >= holdStart+Self.holdDuration,let first = recent.first,
                  first.0-holdStart < 0.16,recent.count >= 16 else {return false}
        }
        guard let last = recent.last,(0...0.18).contains(time-last.0),
              recent.count >= 6, last.0-recent[0].0 >= 0.28 else {return false}
        let rows = recent.map{$0.1}
        let mid = robust(rows.map(\.row))
        guard let origin = HeadPose.baseline(rows.map(\.pose)) else {return false}
        // Reject a wandering eye even when the other one appears steady.
        let good = recent.filter { _,s in
            origin.accepts(s.pose) && [0,2].allSatisfy {
                hypot(s.row[$0]-mid[$0],s.row[$0+1]-mid[$0+1]) < 0.016
            }
        }
        guard good.count >= 6, good.count*5 >= recent.count*4, good.last?.0 == last.0,
              last.0-good[0].0 >= 0.28 else {return false}
        if let holdStart {
            // Missing samples can be a blink. A sequence of clearly displaced
            // readings in BOTH eyes is evidence of looking away, even if brief.
            var awaySince:Double?
            for (t,s) in recent {
                if [0,2].allSatisfy({hypot(s.row[$0]-mid[$0],s.row[$0+1]-mid[$0+1]) > 0.032}) {
                    if let awaySince,t-awaySince >= 0.10 {return false}
                    if awaySince == nil {awaySince = t}
                } else {awaySince = nil}
            }
            guard good.count >= 16,good[0].0-holdStart < 0.16,good.last!.0-good[0].0 >= Self.holdDuration-0.30,
                  zip(good,good.dropFirst()).allSatisfy({$1.0-$0.0 < 0.25}) else {return false}
        }
        let segment = good.map{$0.1}
        let half = segment.count/2
        let early = robust(segment.prefix(half).map(\.row))
        let late = robust(segment.suffix(half).map(\.row))
        guard [0,2].allSatisfy({hypot(early[$0]-late[$0],early[$0+1]-late[$0+1]) < 0.012}) else {return false}
        if let coarse {
            let target = ScreenMap.full[index]
            guard let point = coarse.point(robust(segment.map(\.row))),
                  hypot(point.x-target.x,point.y-target.y) < 0.22 else {
                message = "偏差较大，看稳这个点再按空格"
                return false
            }
        }
        groups.append(segment)
        if index == ScreenMap.anchors.count {coarse = ScreenMap(groups.map{$0.map(\.row)})}
        recent.removeAll()
        message = ""
        return true
    }

    struct Fit {
        let map:ScreenMap
        let refined:Bool
        let initialError:Double
        let origin:HeadPose
        let drift:FollowDrift
        let seats:FollowSeats
        let secondSeat:Bool
    }

    // A second posture must give a consistent translation at four different
    // locations. Score each using only the other three offsets.
    private func seatOffset(_ offsets:[CGPoint],aspect:Double)->CGPoint? {
        func length(_ p:CGPoint)->Double {hypot(p.x*aspect,p.y)}
        func middle(_ values:[CGPoint])->CGPoint {
            CGPoint(x:median(values.map {Double($0.x)}),y:median(values.map {Double($0.y)}))
        }
        let offset = middle(offsets)
        guard length(offset) < 0.22 else {return nil}
        var old = [Double](),new = [Double]()
        for i in offsets.indices {
            var train = offsets
            let test = train.remove(at:i)
            let estimate = middle(train)
            old.append(length(test))
            new.append(length(CGPoint(x:test.x-estimate.x,y:test.y-estimate.y)))
        }
        guard new.max()! < 0.05,average(new) < 0.65*average(old) else {return nil}
        return offset
    }
    // Score each interior point without ever training on that point.
    // Retain the first pass if extra samples hurt the worst point or barely help.
    func finish(aspect:Double)->Fit? {
        guard let coarse,index == ScreenMap.full.count else {return nil}
        let rows = groups.map{$0.map(\.row)}
        let targets = ScreenMap.full
        var before = [Double](),after = [Double]()
        for i in ScreenMap.anchors.count..<targets.count {
            let row = robust(rows[i])
            func error(_ map:ScreenMap?)->Double {
                guard let p = map?.point(row) else {return .infinity}
                return hypot((p.x-targets[i].x)*aspect,p.y-targets[i].y)
            }
            var train = rows,labels = targets
            train.remove(at:i);labels.remove(at:i)
            before.append(error(coarse))
            after.append(error(ScreenMap(train,targets:labels)))
        }
        let initial = average(before)
        let poses = groups.compactMap {HeadPose.baseline($0.map(\.pose))}
        let n = ScreenMap.anchors.count
        guard poses.count == groups.count,let origin = HeadPose.baseline(Array(poses.prefix(n))),
              let second = HeadPose.baseline(Array(poses.dropFirst(n)),minimum:4) else {return nil}
        var seats = FollowSeats(origin:origin)
        let shift = hypot(second.center.x-origin.center.x,second.center.y-origin.center.y)/origin.span
        let moved = shift >= 0.10 || abs(second.span-origin.span) >= origin.span*0.07 ||
            abs(second.roll-origin.roll) >= 0.08 || abs(second.yaw-origin.yaw) >= 0.065 ||
            abs(second.pitch-origin.pitch) >= 0.065
        // Mixing two poses in one spatial fit can make both worse.
        var map = coarse,refined = false,secondSeat = false
        if !moved,average(after) < initial*0.95,after.max()! <= before.max()!,
           let all = ScreenMap(rows,targets:targets) {
            map = all;refined = true
        }
        let drift = FollowDrift(groups:groups,map:map,origin:origin)
        if moved,poses.dropFirst(n).allSatisfy({second.accepts($0)}) {
            let offsets = (n..<targets.count).compactMap { i -> CGPoint? in
                guard let raw = map.projected(robust(rows[i])) else {return nil}
                let p = drift.correct(raw,pose:poses[i])
                return CGPoint(x:targets[i].x-p.x,y:targets[i].y-p.y)
            }
            if offsets.count == ScreenMap.fine.count,let offset = seatOffset(offsets,aspect:aspect) {
                seats.save(second,offset:offset)
                secondSeat = true
            }
        }
        return Fit(map:map,refined:refined,initialError:initial,origin:origin,drift:drift,seats:seats,secondSeat:secondSeat)
    }
}
