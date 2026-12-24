import Foundation

typealias GazeHistory = [(Double,Vec?)]

// One strict rule for the live blue frame, keyboard and silent control.
enum Focus: Equatable {
    case locked(Int), missing, stale, short, uncertain, moving

    var index: Int? {
        if case .locked(let i) = self {return i}
        return nil
    }
    var label: String {
        switch self {
        case .locked(let i): return letters[i]
        case .missing: return "双眼信号中断"
        case .stale: return "无近期画面"
        case .short: return "连续样本不足"
        case .uncertain: return "区域不明确"
        case .moving: return "区域不一致"
        }
    }
    static func read(at t:Double, model:Classifier?, samples:GazeHistory) -> Focus {
        guard let model, t.isFinite else {return .stale}
        var previous = t, newest = t
        var rows = [Vec]()
        var votes = [Int](repeating:0,count:labels.count)
        var usable = 0
        var recent: Reading?
        var strong = true
        var gap: Int?
        for (time,row) in samples.reversed() where time <= t {
            guard t-time <= 0.53, previous-time < 0.25 else {break}
            guard let row else {
                if rows.isEmpty {return .missing}
                // Never carry a lock over a missing current frame. Once the
                // signal returns, a single short dropout can be corroborated.
                guard gap == nil, rows.count >= 2, newest-previous < 0.09 else {break}
                gap = rows.count
                strong = false
                continue
            }
            if gap == rows.count && previous-time > 0.16 {break}
            guard let r = model.read(row) else {return .uncertain}
            previous = time
            if rows.isEmpty {
                guard r.inRange else {return .uncertain}
                newest = time
                recent = r
            }
            rows.append(row)
            if r.usable {
                votes[r.index] += 1
                usable += 1
            }
            strong = strong && r.usable && r.margin >= 0.30 && recent?.index == r.index
            if strong, rows.count >= 3, newest-time >= 0.09 {
                return .locked(r.index)
            }
            if let gap, rows.count == gap+2 {
                guard votes[r.index] == rows.count else {return .moving}
                if newest-time >= 0.09 {return .locked(r.index)}
            }
        }
        guard !rows.isEmpty else {return .stale}
        guard gap == nil, rows.count >= 3, newest-previous >= 0.09 else {return .short}
        // A sweep can include weak edge samples. Require support from
        // individual frames, the whole distribution and the recent direction.
        guard let consensus = model.read(robust(rows)), consensus.usable,
              votes[consensus.index] >= 3, 2*usable >= rows.count, 3*votes[consensus.index] >= 2*usable,
              let tail = model.read(robust(Array(rows.prefix(3)))), tail.usable else {return .uncertain}
        if let recent, recent.usable && recent.margin >= 0.30 && recent.index != consensus.index {
            return .moving
        }
        return consensus.index == tail.index ? .locked(consensus.index) : .moving
    }

    // Frozen 1.4 decision rule. Only used to score the same blind trials.
    static func baseline(at t:Double, model:Classifier?, samples:GazeHistory) -> Focus {
        guard let model, t.isFinite else {return .stale}
        var rows = [Vec]()
        var previous = t
        for (time,row) in samples.reversed() where time <= t {
            guard t-time <= 0.53, previous-time < 0.25 else {break}
            guard let row else {if rows.isEmpty {return .missing}; break}
            rows.append(row)
            previous = time
        }
        guard !rows.isEmpty else {return .stale}
        guard rows.count >= 3 else {return .short}
        guard let r = model.read(robust(rows)), r.usable else {return .uncertain}
        if rows.count > 3 {
            guard let recent = model.read(robust(Array(rows.prefix(3)))),recent.usable else {return .uncertain}
            if recent.index != r.index {return .moving}
        }
        return .locked(r.index)
    }
}

// Only categorical results and counts survive grading. No feature vectors,
// absolute timestamps, expected chart or transcript are part of the report.
struct LockEvidence {
    let before: Focus
    let after: Focus
    let counts: String
    var picked: Int?
    var reason: String
    var report: String {
        "原判 " + before.label + " · 随后 " + after.label + " · 可见 " + counts + " · " + reason
    }

    init(time:Double, timed:Bool, model:Classifier?, samples:GazeHistory, allowUncertain:Bool = true) {
        let pre = samples.filter { $0.0 >= time-0.53 && $0.0 <= time }
        let post = samples.filter { $0.0 > time && $0.0 <= time+0.32 }
        before = Focus.read(at:time,model:model,samples:pre)
        after = post.last.map { Focus.read(at:$0.0,model:model,samples:post) } ?? .stale
        let valid = pre.compactMap { $0.1 }
        let next = post.compactMap { $0.1 }
        counts = "\(valid.count)/\(pre.count) → \(next.count)/\(post.count)"
        picked = before.index
        reason = !timed ? "时间缺失，用首段文字到达时" :
            (picked == nil ? "开口时未锁定":"开口时")
        // A strong original lock always wins, even if the user then looks away.
        // Only bridge a brief gap or an early start with evidence on BOTH sides.
        guard timed, before == .missing || before == .short || (allowUncertain && before == .uncertain), let model,
              let candidate = after.index else {return}
        if before == .uncertain {
            // Uncertainty alone is never sufficient. Require a continuous, recent
            // cluster before speech and corroboration after it, without dissent.
            let tail = pre.suffix(3)
            guard let first = tail.first, tail.count == 3, time-first.0 <= 0.20,
                  tail.allSatisfy({ pair in
                      guard let row = pair.1, let r = model.read(row) else {return false}
                      return r.usable && r.index == candidate
                  }) else {
                let seen = tail.map { pair -> String in
                    guard let v = pair.1, let r = model.read(v), r.usable else {return "–"}
                    return letters[r.index]
                }
                reason = "开口前末三帧 " + seen.joined(separator:"、") + "，未补选"
                return
            }
        }
        let nearby = pre.filter { $0.0 >= time-0.24 && $0.1 != nil }
        guard nearby.count >= 2, let last = nearby.last, time-last.0 <= 0.16,
              let first = post.first, let end = post.last,
              first.0-time <= 0.14, first.0-last.0 <= 0.20,
              next.count >= 3, next.count == post.count, end.0-time >= 0.14,
              nearby.filter({ $0.1.flatMap(model.read)?.usable == true }).count >= 2,
              let prior = model.read(robust(nearby.compactMap { $0.1 })),
              prior.usable else {
            reason = "开口附近证据不足，未补选"
            return
        }
        guard prior.index == candidate else {
            reason = "前后冲突，未改"
            return
        }
        for row in valid + next {
            if let r = model.read(row), r.usable && r.index != candidate {
                reason = "前后冲突，未改"
                return
            }
        }
        picked = candidate
        reason = "前后同图，确认 " + letters[candidate]
    }
}

// A recognition task may deliver its first timing late or revise it in the
// final result. Never chase the current gaze when the transcription finishes.
struct SpeechLock {
    private var firstReceipt: Double?
    private var anchor: Double?
    private(set) var evidence: LockEvidence?

    mutating func update(onset:Double?, received:Double, final:Bool, model:Classifier?, samples:GazeHistory, allowUncertain:Bool = true) {
        if firstReceipt == nil {firstReceipt = received}
        guard let firstReceipt else {return}
        let valid = onset.flatMap { $0.isFinite && $0 >= 0 && $0 <= firstReceipt ? $0 : nil }
        if valid == nil && anchor == nil {
            if evidence == nil {
                evidence = LockEvidence(time:firstReceipt,timed:false,model:model,samples:samples)
            }
            return
        }
        if anchor != nil && !final {return}
        guard let time = valid ?? anchor else {return}
        let previous = anchor
        anchor = time
        // A long utterance may have evicted the original samples from memory.
        if previous == time, let evidence, evidence.picked != nil,
           !samples.contains(where: { $0.0 <= time }) {return}
        var current = LockEvidence(time:time,timed:true,model:model,samples:samples,allowUncertain:allowUncertain)
        if let previous, previous != time {
            if abs(time-previous) > 0.75 {
                current.picked = nil
                current.reason = "开口时间变化过大，未改"
            } else if let locked = evidence?.picked, locked != current.picked {
                current.picked = nil
                current.reason = "开口时间修正后目标不一致，未改"
            } else {
                current.reason += "（时间已修正）"
            }
        }
        current.reason += " · 首字返回晚约 \(Int(((firstReceipt-time)*1000).rounded())) 毫秒"
        evidence = current
    }
}
