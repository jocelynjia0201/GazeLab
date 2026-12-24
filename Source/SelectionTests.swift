#if SELFTEST
import Foundation

func exerciseRowsAndOnset() {
    func vector(x:Double,y:Double) -> Vec {
        [x,y,x,y]+Array(repeating:0,count:80)
    }
    // Synthetic calibration: the horizontal offsets also vary a little by
    // row. A subsequent horizontal sweep can overwhelm the vertical evidence.
    var oldHits = 0, newHits = 0, oldWrong = 0
    for target in labels.indices {
        let sign = target < 2 ? -1.0:1.0
        let column = target%2 == 0 ? -1.0:1.0
        var points = [[Vec]]()
        for i in labels.indices {
            let x = (i%2 == 0 ? -1.0:1.0) * (i/2 == target/2 ? 0.032:0.048)
            let row = vector(x:x,y:i<2 ? -0.018:0.018)
            points.append(Array(repeating:row,count:16))
        }
        let old = Classifier(points)
        var model = old
        model.checkRows(first:points,scan:points,repeatPoints:points)
        precondition(model.checkedColumns.contains("左、右"))
        var unstable = points
        unstable.swapAt(0,2)
        var fallback = old
        fallback.checkRows(first:points,scan:points,repeatPoints:unstable)
        precondition(fallback.checkedColumns == "上下排复核 右列")
        for offset in [0.040,0.060,0.069] {
            var samples = GazeHistory()
            for k in 0..<14 {
                let row = vector(x:column*(offset+sin(Double(k))*0.001),y:sign*0.009)
                samples.append((10+Double(k)*0.038,row))
            }
            let time = samples.last!.0
            let a = Focus.read(at:time,model:old,samples:samples).index
            let b = Focus.read(at:time,model:model,samples:samples).index
            if a == target {oldHits += 1} else if a != nil {oldWrong += 1}
            if b == target {newHits += 1}
            precondition(b == nil || b == target)
            if target%2 == 0 {
                precondition(Focus.read(at:time,model:fallback,samples:samples).index == a)
            }
        }
        // 14 frames before speech, 8 after. A stable tail must corroborate
        // the later choice; a pure tie, contradictory glance or switch cannot.
        let neutral = vector(x:column*0.04,y:0)
        let clear = points[target][0], opposite = points[(target+2)%4][0]
        for pattern in 0..<4 {
            var frames = GazeHistory()
            for k in -13...8 {
                var row = k < -2 || pattern == 1 ? neutral:clear
                if k > 0 {row = pattern == 2 ? opposite:clear}
                if k == -5 && pattern == 3 {row = opposite}
                frames.append((10+Double(k)*0.037,row))
            }
            let a = LockEvidence(time:10,timed:true,model:old,samples:frames,allowUncertain:false)
            let b = LockEvidence(time:10,timed:true,model:model,samples:frames)
            precondition(a.picked == nil && b.counts == "14/14 → 8/8")
            precondition(b.before == .uncertain && b.picked == (pattern == 0 ? target:nil))
            precondition(LockEvidence(time:10,timed:false,model:model,samples:frames).picked == nil)
        }
    }
    print("ROW replay 12 looks, 1.6 hits/wrong",oldHits,oldWrong,"1.7 hits",newHits)
    precondition(newHits > oldHits)
    print("PASS unclear onset: 4 corroborated, 12 ambiguous or conflicting rejected")
}
#endif
