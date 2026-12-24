#if SELFTEST
import Foundation

// Replay input timestamps, independent of CPU speed. Test looks are held out:
// the second calibration sweep and the test sweep have different ranges.
func exerciseRegions() {
    func eyes(_ index:Int, _ x:Double, _ y:Double) -> Vec {
        let u = (index%2 == 0 ? -0.04:0.04)+x
        let v = (index<2 ? -0.03:0.03)+y
        return [u,v,u,v]+Array(repeating:0,count:80)
    }
    let model = Classifier(labels.indices.map { i in
        (0..<20).map { k in
            let dx = k < 10 ? 0 : Double(k-15)*0.003
            return eyes(i,dx,0.004*sin(Double(k)))
        }
    })
    for hz in [15,30] {
        var oldTimes = [Double](), newTimes = [Double]()
        var oldHits = 0, oldWrong = 0, newHits = 0, newWrong = 0
        for source in labels.indices {
            for dest in labels.indices where source != dest {
                for scan in [false,true] {
                    var samples = GazeHistory()
                    var a = [Int?](), b = [Int?]()
                    for k in -hz...hz {
                        let time = 10+Double(k)/Double(hz)
                        let phase = Double(k)*6/Double(hz)
                        let x = scan ? 0.020*sin(phase):0.001
                        let y = scan ? 0.010*cos(phase):0.002
                        samples.append((time,eyes(k<0 ? source:dest,x,y)))
                        guard k >= 0 else {continue}
                        a.append(Focus.baseline(at:time,model:model,samples:samples).index)
                        b.append(Focus.read(at:time,model:model,samples:samples).index)
                    }
                    // First frame of an uninterrupted correct run to the end.
                    func delay(_ series:[Int?]) -> Double {
                        precondition(series.last! == dest)
                        return Double((series.lastIndex(where: { $0 != dest }) ?? -1)+1)/Double(hz)
                    }
                    oldTimes.append(delay(a))
                    newTimes.append(delay(b))
                    // A simulated user starts speaking 200 ms into the new look.
                    let old = a[hz/5]
                    let new = b[hz/5]
                    precondition(LockEvidence(time:10.2,timed:true,model:model,samples:samples).picked == new)
                    if old == dest {oldHits += 1} else if old != nil {oldWrong += 1}
                    if new == dest {newHits += 1} else if new != nil {newWrong += 1}
                }
            }
        }
        let old = median(oldTimes), new = median(newTimes)
        print("REPLAY",hz,"Hz",oldTimes.count,"switches ms",old*1000,"->",new*1000,
              "at 200ms old hits/wrong",oldHits,oldWrong,"new hits/wrong",newHits,newWrong)
        precondition(new <= old*0.5+0.00001 && newWrong == 0 && newHits == 24)
    }
    // Fixed seed. A second, harder set: head drift, edge looks, eye jitter
    // and independent gaps. These are stress cases, not a camera error model.
    stress(model:model,eyes:eyes,seedValue:6541,hz:30)
    stress(model:model,eyes:eyes,seedValue:75693241,hz:15)
    stress(model:model,eyes:eyes,seedValue:24873109,hz:30)
    checkConflicts(model:model,eyes:eyes)
}

private func stress(model:Classifier,eyes:(Int,Double,Double)->Vec,seedValue:UInt64,hz:Int) {
    var seed = seedValue
    func noise() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double(seed >> 32)/2147483648 - 1
    }
    for scan in [false,true] {
        var old = [0,0,0], new = [0,0,0]
        for i in labels.indices {
            for n in 0..<50 {
                var samples = GazeHistory()
                let driftX = noise()*0.014, driftY = noise()*0.014
                for k in 0...20 {
                    let phase = Double(n)+Double(k)*0.33
                    let x = driftX + noise()*0.014 + (scan ? sin(phase)*0.024:0)
                    let y = driftY + noise()*0.014 + (scan ? cos(phase)*0.015:0)
                    let row = noise() < -0.92 ? nil:eyes(i,x,y)
                    samples.append((10+Double(k)/Double(hz),row))
                }
                let t = samples.last!.0
                let a = Focus.baseline(at:t,model:model,samples:samples).index
                let b = Focus.read(at:t,model:model,samples:samples).index
                old[a == i ? 0 : (a == nil ? 2:1)] += 1
                new[b == i ? 0 : (b == nil ? 2:1)] += 1
            }
        }
        print("STRESS",seedValue,hz,scan ? "area":"point","hit/wrong/miss",old,"->",new)
        precondition(new[0] >= old[0] && new[1] == 0)
    }
}

private func checkConflicts(model:Classifier,eyes:(Int,Double,Double)->Vec) {
    // One stray reading, a rapid burst, and alternating charts cannot lock.
    for i in labels.indices {
        let other = (i+1)%4
        var mixed = GazeHistory()
        for k in 0...12 {
            let idx = k%2 == 0 ? i:other
            mixed.append((10.0+Double(k)/30.0,eyes(idx,0,0)))
        }
        let burst:GazeHistory = (0...3).map { k in (10+Double(k)*0.005,eyes(i,0,0)) }
        for rows in [mixed,burst,Array(mixed.suffix(1))] {
            precondition(Focus.read(at:rows.last!.0,model:model,samples:rows).index == nil)
        }
        let a = eyes(i,0,0), b = eyes(other,0,0)
        func decide(_ inputs:[Vec?]) -> Int? {
            let samples:GazeHistory = inputs.enumerated().map { (Double($0.offset)/30,$0.element) }
            return Focus.read(at:samples.last!.0,model:model,samples:samples).index
        }
        precondition(decide([a,a,nil,a,a]) == i)
        precondition(decide([a,a,nil,b,b]) == nil)
        precondition(decide([a,a,nil,nil,a,a]) == nil)
        precondition(decide([a,a,a,a,a,eyes(i,0.3,0.2)]) == nil)
    }
    precondition(finishDelay(VoiceCheck.phrase) == 0.5)
    for text in ["把这个柱状图","把这个柱状图变成","别改成折线图","改成折线图还是柱状图","柱状图"] {
        precondition(finishDelay(text) == 1.2)
    }
    print("PASS no selection from stray, rapid or conflicting samples; incomplete phrases keep their pause")
}

// Calibrate through Lab, then send held-out looks. Shift only the sweep
// vertically to isolate contamination of the 1.5 pooled calibration.
@MainActor
func exerciseCalibrationSplit(mic:VoiceInput) {
    func eye(_ i:Int, x:Double, y:Double) -> Vec {
        let u = (i%2 == 0 ? -0.04:0.04)+x
        let v = (i<2 ? -0.018:0.018)+y
        return [u,v,u,v]+Array(repeating:0,count:80)
    }
    for shift in [0.0,-0.014,0.014,-0.020,0.020,-0.028,0.028] {
        let lab = Lab(mic:mic,plan:.modern)
        lab.prepare(false)
        // Reconstruct the historical 1.5 comparison here. The app's live
        // comparison now uses 1.6 and no longer pools calibration sweeps.
        var pooled = [[Vec]](repeating:[],count:4)
        var legacy: Classifier?
        var legacyHits = 0
        func send(_ i:Int, sweep:Bool, offset:Double) {
            let base = now()-2
            lab.started = base
            let expected = lab.cue!
            let validating = lab.mode == .validate
            var samples = GazeHistory()
            for k in 0...29 {
                let phase = Double(k)/29
                let row = eye(i,x:sweep ? (phase-0.5)*0.044:0.001*sin(Double(k)),
                              y:offset+0.001*cos(Double(k)))
                let time = base+0.75+phase*1.12
                if validating {samples.append((time,row))}
                else if lab.step < 8 {pooled[expected].append(row)}
                lab.frame(row,at:time)
                if lab.started != base {break}
            }
            if let t = samples.last?.0, Focus.read(at:t,model:legacy,samples:samples).index == expected {
                legacyHits += 1
            }
        }
        precondition(lab.order.count == 12)
        for _ in 0..<12 {
            let area = lab.areaCue
            send(lab.cue!,sweep:area,offset:area ? shift:0)
        }
        precondition(lab.mode == .live && lab.trials.isEmpty)
        lab.prepare(true)
        precondition(lab.mode == .validate && lab.order.count == 8)
        legacy = Classifier(pooled)
        let centers = lab.model!.centers
        for i in labels.indices {precondition(abs(centers[i][1]-eye(i,x:0,y:0)[1]) < 0.001)}
        for _ in 0..<8 {
            let i = lab.cue!
            send(i,sweep:lab.areaCue,offset:i<2 ? 0.009:-0.009)
        }
        precondition(lab.hits == 8 && lab.model!.centers == centers)
        precondition(lab.resultsText.contains("定点复核 4/4"))
        precondition(lab.resultsText.contains("仅新版选对 0 次"))
        precondition(legacyHits == (abs(shift) >= 0.020 ? 4:8))
        print("CALIBRATION",shift,lab.resultsText.split(separator:"\n").dropFirst(4).prefix(2).joined(separator:" / "))
        // Counterexample: the shifted sweep recurs in everyday viewing.
        // A mixed calibration can then be more helpful than two fixations.
        lab.prepare(true)
        legacyHits = 0
        for _ in 0..<8 {
            let i = lab.cue!
            send(i,sweep:lab.areaCue,offset:lab.areaCue ? shift:0)
        }
        let priorCA = lab.trials.filter { $0.target == 2 && $0.guess == 0 }.count
        let areaHits = lab.trials.suffix(4).filter{$0.guess == $0.target}.count
        if abs(shift) >= 0.020 {
            precondition(legacyHits == 8 && areaHits == 2)
        }
        print("REPEATED SWEEP",shift,"new area",areaHits,
              lab.resultsText.split(separator:"\n").first{$0.contains("仅旧版")} ?? "")

        // Reproduce the reported category sequence, not the user's eye data.
        // Thirteen ambiguous A/C samples and eight A samples must not edit A.
        let speech = now()-1
        lab.stageVoiceCheck()
        lab.started = speech-1
        lab.listening = true
        lab.listen(lab.voiceRun)
        let mid = zip(centers[0],centers[2]).map { ($0+$1)*0.5 }
        for k in -12...8 {lab.frame(k<=0 ? mid:centers[0],at:speech+Double(k)*0.039)}
        mic.transcript?(VoiceCheck.phrase,speech,true)
        let attempt = lab.voiceCheck!.attempts[0]
        precondition(attempt.evidence?.before == .uncertain && attempt.evidence?.after == .locked(0))
        precondition(attempt.evidence?.counts == "13/13 → 8/8")
        precondition(attempt.changed.isEmpty && attempt.picked == nil)
        precondition(attempt.evidence!.report.contains("1.6 对照"))
        lab.exitVoiceCheck()
        lab.prepare(true)
        for _ in 0..<8 {
            let i = lab.cue!
            send(i == 2 ? 0:i,sweep:false,offset:0)
        }
        precondition(lab.hits == 6 && lab.resultsText.contains("C→A ×\(priorCA+2)"))
        lab.prepare(false)
        precondition(!lab.resultsText.contains("C→A") && !lab.resultsText.contains("定点复核 4/4"))
        if shift == 0 {
            for _ in 0..<12 {
                let i = lab.cue!
                send(lab.step >= 8 && i == 2 ? 0:i,sweep:lab.areaCue,offset:0)
            }
            precondition(lab.resultsText.contains("定点复核未通过 C"))
        }
        lab.stop()
    }
    print("PASS independent calibrations, no edit on unclear to A, confusion counts, reset")
}
#endif
