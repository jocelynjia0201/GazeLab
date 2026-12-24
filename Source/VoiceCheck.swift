import Foundation

// The prompt is used only for display and grading. Selection still goes through
// the normal gaze history, speech parser and chart edit, without a target hint.
struct VoiceCheck {
    static let phrase = "把这个柱状图变成折线图"
    static let start = Edits(bars:Array(repeating:true,count:labels.count))

    struct Attempt {
        let expected: Int
        let picked: Int?
        let intent: Intent?
        let changed: [Int]
        let failedAudio: Bool
        let exactPhrase: Bool
        let evidence: LockEvidence?
        let editDelay: Int?
        var correct: Bool { intent == .line && picked == expected && changed == [expected] }
        var result: String {
            if correct {return "改对了，只有 " + letters[expected] + " 变成折线图"}
            if !changed.isEmpty {return "改动不符，实际改了 " + changed.map {letters[$0]}.joined(separator:"、")}
            if failedAudio {return "语音未完成，未改图"}
            if intent != .line {return "没听到改成折线图的指令，未改图"}
            if picked == nil {return "没锁定视线，未改图"}
            return "已识别指令，图形未变"
        }
        var description: String {
            let gaze = picked.map {letters[$0]} ?? "–"
            let operation = intent?.rawValue ?? "–"
            let heard = failedAudio ? "未完成" : (exactPhrase ? "整句一致" : "整句有差异")
            return "目标 \(letters[expected]) · 视线 \(gaze) · \(heard) · 指令 \(operation) · \(result)"
        }
    }

    let silentControl: String
    let original: Edits
    let originalHistory: [Edits]
    let order = Array(labels.indices).shuffled()
    private(set) var attempts = [Attempt]()
    private(set) var graded = false
    var complete: Bool { attempts.count == order.count }
    var index: Int { attempts.count - (graded ? 1 : 0) }
    var target: Int { order[index] }
    var title: String {
        if complete {return summary}
        return "第 \(index+1)/\(order.count) 次 · 请看 \(letters[target]) · \(labels[target])"
    }
    var summary: String {
        let correct = attempts.filter(\.correct).count
        let missed = attempts.filter { $0.changed.isEmpty }.count
        return "改对 \(correct)/\(attempts.count)   改动不符 \(attempts.count-correct-missed)   未改 \(missed)"
    }
    var phraseScore: String { "整句一致 \(attempts.filter(\.exactPhrase).count)/\(attempts.count)" }
    func report(points:Int) -> String {
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "测试"
        var lines = ["GazeLab \(version) · \(points) 点 · 语音改图",summary,phraseScore,silentControl]
        for attempt in attempts {
            lines.append(attempt.description)
            if !attempt.changed.isEmpty {
                lines.append("  说完到改图约 " + (attempt.editDelay.map { "\($0) 毫秒" } ?? "无法计时"))
            }
            if let evidence = attempt.evidence {lines.append("  " + evidence.report)}
        }
        return lines.joined(separator:"\n")
    }
    init(original:Edits, originalHistory:[Edits], silentControl:String) {
        self.silentControl = silentControl
        self.original = original
        self.originalHistory = originalHistory
    }
    mutating func grade(picked:Int?, intent:Intent?, after:Edits, failedAudio:Bool, heard:String, evidence:LockEvidence?, editDelay:Int?) {
        guard !graded else {return}
        let changed = after.bars.indices.filter { after.bars[$0] != Self.start.bars[$0] }
        let exact = !failedAudio && heard.filter { !$0.isWhitespace && !$0.isPunctuation } == Self.phrase
        attempts.append(Attempt(expected:target,picked:picked,intent:intent,changed:changed,
                                failedAudio:failedAudio,exactPhrase:exact,evidence:evidence,editDelay:editDelay))
        graded = true
    }
    mutating func advance() {
        guard graded && !complete else {return}
        graded = false
    }
}

extension Lab {
    // Start the microphone only via the user's voice button, after staging the charts.
    func stageVoiceCheck() {
        guard mode == .live else {return}
        if let check = voiceCheck {
            guard check.graded && !check.complete else {return}
            voiceCheck?.advance()
        } else {
            voiceCheck = VoiceCheck(original:edits,originalHistory:history,silentControl:silentSummary)
        }
        stopVoice()
        resetClock()
        current = nil
        edits = VoiceCheck.start
        history = []
        note = ""
    }
    func finishAttempt(picked:Int?,intent:Intent?,failedAudio:Bool = false,evidence:LockEvidence? = nil,requestedAt:Double? = nil) {
        guard var check = voiceCheck, !check.graded else {return}
        let edited = now()
        let delay = mic.speechEnd.flatMap { end -> Int? in
            guard end >= started, end <= edited, edited-end <= 15 else {return nil}
            return Int(((edited-end)*1000).rounded())
        }
        var details = evidence
        if let delay, let end = mic.speechEnd {
            if let requestedAt, requestedAt >= end && requestedAt <= edited {
                let waiting = Int(((requestedAt-end)*1000).rounded())
                details?.reason += " · 说完到请求确认 \(waiting) 毫秒，之后 \(delay-waiting) 毫秒"
            } else if requestedAt == nil {
                details?.reason += " · 系统主动确认"
            }
        }
        check.grade(picked:picked,intent:intent,after:edits,failedAudio:failedAudio,heard:words,evidence:details,editDelay:delay)
        let heard = words
        stopVoice()
        words = heard
        voiceCheck = check
        note = check.attempts.last!.result
        if let evidence, picked == nil, intent == .line {
            note += " · " + (evidence.before.index == nil ? evidence.before.label : evidence.reason)
        }
    }
    func exitVoiceCheck() {
        guard let check = voiceCheck else {return}
        stopVoice()
        edits = check.original
        history = check.originalHistory
        voiceCheck = nil
        note = "已恢复测试前的图表，语音已关闭。"
    }
}
