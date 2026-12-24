import Foundation

// Both rules see the same blind camera samples.
// Only the scorer is told which card was requested.
struct FocusStudy {
    private(set) var previous: Classifier?
    private(set) var repeatCheck = ""
    private(set) var unreliable = Set<Int>()

    mutating func calibrate(first:[[Vec]], scan:[[Vec]], repeatPoints:[[Vec]]) -> Classifier {
        let initial = Classifier(first)
        let unstable = labels.indices.filter { i in
            guard let r = initial.read(robust(repeatPoints[i])) else {return true}
            return !r.usable || r.index != i
        }
        unreliable = Set(unstable)
        repeatCheck = unstable.isEmpty ? "定点复核 4/4" :
            "定点复核未通过 " + unstable.map {letters[$0]}.joined(separator:"、")
        var model = Classifier(zip(first,repeatPoints).map { $0 + $1 })
        previous = model
        model.checkRows(first:first,scan:scan,repeatPoints:repeatPoints)
        repeatCheck += " · " + model.checkedColumns
        return model
    }
    private struct Run {
        var index: Int?
        var start = 0.0
        var last = 0.0
        var stableSince: Double? {index != nil && last-start >= 0.12 ? start:nil}

        mutating func observe(_ prediction:Int?, at t:Double) {
            if prediction != index || t-last >= 0.25 {start = t}
            index = prediction
            last = t
        }
    }
    private struct Score {
        var count = 0, hits = 0, misses = 0
        mutating func add(_ prediction:Int?, expected:Int) {
            count += 1
            if prediction == expected {hits += 1}
            if prediction == nil {misses += 1}
        }
        var summary:String {"命中 \(hits)/\(count)  错 \(count-hits-misses)  漏 \(misses)"}
    }
    private var old = Run(), new = Run()
    private var before = [Score(),Score()], after = [Score(),Score()]
    private var paired = [(Double,Double)]()
    private var mistakes = [String:Int]()
    private var gained = 0, lost = 0

    mutating func observe(at t:Double, model:Classifier?, samples:GazeHistory) {
        old.observe(Focus.read(at:t,model:previous,samples:samples).index,at:t)
        new.observe(Focus.read(at:t,model:model,samples:samples).index,at:t)
    }
    mutating func grade(expected:Int, area:Bool, started:Double) {
        let group = area ? 1:0
        before[group].add(old.index,expected:expected)
        after[group].add(new.index,expected:expected)
        if old.index != expected && new.index == expected {gained += 1}
        if old.index == expected && new.index != expected {lost += 1}
        if let chosen = new.index, chosen != expected {
            mistakes[letters[expected]+"→"+letters[chosen],default:0] += 1
        }
        if old.index == expected, new.index == expected,
           let a = old.stableSince, let b = new.stableSince {
            paired.append((a-started,b-started))
        }
        old = Run()
        new = Run()
    }
    var report:String {
        var lines = [repeatCheck,"同一画面蓝框 · 1.6 → 1.7"]
        for i in 0...1 where before[i].count > 0 {
            lines.append((i == 0 ? "定点  ":"区域  ") + before[i].summary + " → " + after[i].summary)
        }
        lines.append("仅新版选对 \(gained) 次 · 仅旧版选对 \(lost) 次")
        if !mistakes.isEmpty {
            lines.append("新版选错  " + mistakes.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }.joined(separator:"  "))
        }
        if paired.isEmpty {
            lines.append("暂无可比较的用时")
        } else {
            let a = median(paired.map { $0.0 }), b = median(paired.map { $0.1 })
            lines.append("提示到稳定选对（含反应）· \(paired.count) 次中位数 \(Int((a*1000).rounded())) → \(Int((b*1000).rounded())) 毫秒")
        }
        return lines.joined(separator:"\n")
    }
}

func median(_ values:[Double]) -> Double {
    let sorted = values.sorted()
    return (sorted[(sorted.count-1)/2] + sorted[sorted.count/2])/2
}

