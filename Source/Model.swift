import Cocoa
import SwiftUI
import AVFoundation
import Speech

let labels = ["网页搜索","移动搜索","推荐结果","历史记录"]
let letters = ["A","B","C","D"]
let series: [Vec] = [[42,53,48,60,57,62,68],[50,46,59,65,61,72,76],[56,61,50,52,49,54,46],[37,43,41,49,47,53,58]]
enum Mode { case idle,waiting,calibrate,validate,live }
struct Trial { let target:Int; let guess:Int? }
struct BlindScore {
    var total = 0, hits = 0, misses = 0
    var focusHits = 0, focusMisses = 0
    var frames = 0, usableFrames = 0
    var elapsed = 0.0
    var wrong: Int { total - hits - misses }
    var focusSummary: String {
        "蓝框命中 \(focusHits)/\(total)   选错 \(total-focusHits-focusMisses)   未识别 \(focusMisses)"
    }
    var summary: String {
        var text = "命中 \(hits)/\(total)   选错 \(wrong)   未识别 \(misses)"
        if frames > 0 { text += "   平均 \(Int((elapsed/Double(frames)).rounded())) 毫秒/帧" }
        return text
    }
    mutating func record(_ sample: EyeSample) {
        frames += 1
        if sample.row != nil { usableFrames += 1 }
        elapsed += sample.milliseconds
    }
    mutating func add(_ trial:Trial, focus:Int?) {
        total += 1
        if focus == trial.target { focusHits += 1 }
        if focus == nil { focusMisses += 1 }
        if trial.guess == trial.target { hits += 1 }
        if trial.guess == nil { misses += 1 }
    }
}

struct Edits {var bars = [false,false,false,false]; var selected:Int?}
final class Lab:ObservableObject {
    @Published var mode = Mode.idle
    @Published var signal = "相机已关闭"
    @Published var note = ""
    @Published var step = 0
    @Published var progress = 0.0
    @Published var current:Int?
    @Published var edits = Edits(bars:Array(repeating:true,count:labels.count))
    @Published private(set) var awaitingChart: Intent?
    private var choiceDeadline: DispatchWorkItem?
    private var startWithVoice = false
    @Published var desktopOpen = false
    @Published var chartMarker:Int?
    var openDesktop:((DesktopMode)->Void)?
    func cancelChoice() {
        choiceDeadline?.cancel()
        choiceDeadline = nil
        awaitingChart = nil
    }
    func waitForPosition(_ action:Intent) {
        cancelChoice()
        awaitingChart = action
        note = "视线未锁定。说「左上、右上、左下、右下」之一，或点图改成" + action.rawValue
        let expire = DispatchWorkItem { [weak self] in
            self?.cancelChoice()
            self?.note = "未指定位置，已取消。"
        }
        choiceDeadline = expire
        DispatchQueue.main.asyncAfter(deadline:.now()+8,execute:expire)
    }
    var canEdit:Bool {mode == .live || mode == .idle}
    var hasUndo:Bool {!history.isEmpty}
    func needsPosition(_ i:Int) -> Bool {study.unreliable.contains(i)}
    @Published var trials = [Trial]()
    @Published var voiceCheck: VoiceCheck?
    @Published var listening = false
    @Published var words = ""
    @Published var showScore = false
    let cam = Camera()
    let mic: VoiceInput
    @Published var plan: TrackingPlan
    @Published private(set) var referenceTrials = [Trial]()
    private(set) var primaryScore = BlindScore(), referenceScore = BlindScore()
    // Silent validation is independent of voice attempts. Group by requested
    // chart only after prediction. Never feed these results into speech locking.
    private var silent = Array(repeating:BlindScore(),count:labels.count)
    private var study = FocusStudy()
    var areaCue:Bool {cue != nil && plan != .paired && (4..<8).contains(step)}
    var silentSummary: String {
        let rows = silent.enumerated().compactMap { i, score -> String? in
            guard score.total > 0 else {return nil}
            return "\(letters[i]) \(score.focusHits)/\(score.total)（可见 \(score.usableFrames)/\(score.frames)）"
        }
        var text = "无声盲测蓝框 · " + rows.joined(separator:"  ")
        if plan != .paired {
            text += "\n" + study.report
            if primaryScore.frames > 0 {
                let mean = primaryScore.elapsed/Double(primaryScore.frames)
                text += "\n眼动分析平均每帧 \(Int(mean.rounded())) 毫秒"
            }
        }
        return text
    }
    private var referenceBuckets = [[Vec]](repeating:[],count:4)
    private var referenceBuffer = [(Double,Vec?)]()
    private(set) var referenceModel: Classifier?
    private var calibrationRetries = 0
    init(mic:VoiceInput = SpeechInput(), plan:TrackingPlan = .recommended) {
        self.mic = mic
        self.plan = plan
    }
    var cameraPlan: TrackingPlan { mode == .live ? plan.livePlan : plan }
    var comparison: String {
        let delta = primaryScore.hits - referenceScore.hits
        let difference = delta == 0 ? "两版命中相同" : "98 点比 76 点" + (delta > 0 ? "多" : "少") + "命中 \(abs(delta)) 次"
        return "累计 \(primaryScore.total) 次 · " + difference
    }
    func summary(_ points:Int) -> String {
        let result = points == plan.primary ? primaryScore : referenceScore
        return "\(points) 点   " + result.summary
    }
    var focusComparison: String {
        "蓝框命中   76 点 \(referenceScore.focusHits)/\(referenceScore.total)   ·   98 点 \(primaryScore.focusHits)/\(primaryScore.total)"
    }
    var resultsText: String {
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "测试"
        if plan != .paired {return "GazeLab \(version) · \(plan.primary) 点\n" + silentSummary}
        var lines = ["GazeLab " + version + " · 同一画面盲测",comparison]
        for (points,score) in [(76,referenceScore),(98,primaryScore)] {
            lines.append(summary(points) + "   看清双眼 \(score.usableFrames)/\(score.frames) 帧")
            lines.append("  " + score.focusSummary)
        }
        return lines.joined(separator:"\n")
    }
    private func resetStudy() {
        study = FocusStudy()
        referenceTrials = []
        referenceModel = nil
        clearCalibrationRows()
        primaryScore = BlindScore()
        silent = Array(repeating:BlindScore(),count:labels.count)
        referenceScore = BlindScore()
        referenceBuffer = []
        calibrationRetries = 0
    }
    var history = [Edits]()
    var buckets = [[Vec]](repeating:[],count:4)
    private var scanBuckets = [[Vec]](repeating:[],count:4)
    private var repeatBuckets = [[Vec]](repeating:[],count:4)
    private func clearCalibrationRows() {
        buckets = [[Vec]](repeating:[],count:4)
        scanBuckets = buckets
        repeatBuckets = buckets
        referenceBuckets = buckets
    }
    var order = [Int]()
    var model:Classifier?
    var started = 0.0
    var buffer = [(Double,Vec?)]()
    var run = 0, voiceRun = 0
    var pending:DispatchWorkItem?
    private var voiceDeadline:DispatchWorkItem?
    private var clearFocus:DispatchWorkItem?
    var cue:Int? { (mode == .calibrate || mode == .validate) && order.indices.contains(step) ? order[step]:nil }
    var hits:Int { trials.filter{$0.target == $0.guess}.count }
    var missed:Int { trials.filter{$0.guess == nil}.count }
    var score:String {"命中 \(hits)/\(trials.count)   ·   选错 \(trials.count-hits-missed)   ·   未识别 \(missed)"}
    func launch(withVoice:Bool = false) {
        if mode != .idle {return}
        guard TrackingPlan.available.contains(plan) else {note = "系统未提供 98 点，请选 76 点重试。";return}
        chartMarker = nil
        startWithVoice = withVoice || listening
        stopVoice()
        run += 1;let id = run
        resetClock()
        signal = "等待授权";mode = .waiting;note = "请允许使用内置摄像头"
        AVCaptureDevice.requestAccess(for:.video){[weak self] ok in
            DispatchQueue.main.async {
                guard let self,self.run == id else{return}
                guard ok else {
                    self.stop();self.note = "请在「系统设置 → 隐私与安全性 → 摄像头」允许 GazeLab 后重试";return
                }
                self.note = "坐稳，保持头部不动，双眼跟随蓝点"
                self.signal = "正在连接相机"
                self.cam.start(self.plan) { [weak self] frame,msg in
                    guard let self,self.run == id else{return}
                    guard let frame else {self.stop(); self.note = msg; return}
                    self.receive(frame)
                }
            }
        }
    }
    func stop(){
        startWithVoice = false
        chartMarker = nil
        exitVoiceCheck()
        clearFocus?.cancel();clearFocus = nil
        run += 1;stopVoice();voiceCheck = nil;cam.stop();mode = .idle;resetStudy()
        model = nil;current = nil;signal = "相机已关闭";buffer = []
        note = "";showScore = false
        trials = [];words = ""
    }
    func prepare(_ test:Bool) {
        if mode == .live {startWithVoice = !test && listening && voiceCheck == nil}
        exitVoiceCheck()
        clearFocus?.cancel();clearFocus = nil
        stopVoice();showScore = false;trials = [];referenceTrials = [];step = 0;current = nil;note = ""
        cam.use(plan)
        if test {
            var a = Array(0...3).shuffled(), b = Array(0...3).shuffled()
            if b.first == a.last {b.swapAt(0,1)}
            a += b;order = a
        } else {
            order = [0,3,1,2,1,0,2,3];model = nil;resetStudy()
            if plan != .paired {order += [1,0,2,3]}
        }
        mode = test ? .validate : .calibrate;resetClock()
    }
    func resetClock(){started = now();progress = 0;buffer = [];referenceBuffer = []}
    func receive(_ frame:CameraFrame) {
        guard mode != .idle, frame.plan == cameraPlan, frame.time >= started else {return}
        if signal != frame.message {signal = frame.message}
        let primary = frame.primary
        if frame.plan == .paired && frame.reference == nil {return}
        if mode == .validate && frame.time-started > 0.72 {primaryScore.record(primary)}
        if let reference = frame.reference, frame.plan == .paired {
            if mode == .waiting || mode == .calibrate {
                // Train only on frames both requests could see. Never discard
                // one-sided misses in validation, where each gets its own score.
                guard primary.row != nil, reference.row != nil else {
                    self.frame(nil,at:frame.time)
                    return
                }
            }
            if mode == .validate || mode == .calibrate, frame.time-started > 0.72 {
                referenceBuffer.append((frame.time,reference.row))
                if mode == .validate {referenceScore.record(reference)}
            }
        }
        self.frame(primary.row,at:frame.time)
    }
    private func trial(_ target:Int, _ rows:[Vec], _ classifier:Classifier?) -> Trial {
        let reading = rows.count >= 4 ? classifier?.read(robust(rows)) : nil
        return Trial(target:target,guess:reading?.usable == true ? reading?.index:nil)
    }
    func frame(_ row:Vec?, at t:Double = now()) {
        guard mode != .idle, t >= started else {return}
        if mode == .waiting {
            guard let row else {
                buffer = []
                if t-started > 12 {note = "还没看稳双眼。请补光、靠近相机，或停止后换一种方案。"}
                return
            }
            buffer.append((t,row))
            if buffer.count >= 10 {prepare(false)}
            return
        }
        buffer.removeAll{t-$0.0>5}
        buffer.append((t,row))
        if mode == .live {
            let id = target(now())
            if id != current {current = id}
            // No callbacks arrive when the camera stalls. Expire the blue frame too.
            clearFocus?.cancel()
            if id != nil {
                let expire = DispatchWorkItem { [weak self] in self?.current = nil }
                clearFocus = expire
                DispatchQueue.main.asyncAfter(deadline:.now()+max(0,t+0.25-now()),execute:expire)
            }
            return
        }
        guard let c = cue else {return}
        if mode == .validate && plan != .paired {
            study.observe(at:t,model:model,samples:buffer)
        }
        let elapsed = t-started
        let duration = mode == .calibrate ? 1.85 : 1.7
        progress = min(elapsed/duration,1)
        guard elapsed >= duration else {return}
        let rows = buffer.filter{$0.0-started>0.72}.compactMap{$0.1}
        let referenceRows = referenceBuffer.compactMap{$0.1}
        if mode == .calibrate {
            guard rows.count >= 5, plan != .paired || referenceRows.count == rows.count else {
                calibrationRetries += 1
                if calibrationRetries >= 3 {
                    stop()
                    note = "连续三次样本不足，已停止。请正面补光，保持双眼可见后再试。"
                } else {
                    note = areaCue ? "样本不足，请继续看浅蓝区域。" : "样本不足，请继续看这个蓝点。"
                    resetClock()
                }
                return
            }
            calibrationRetries = 0
            note = ""
            if areaCue {scanBuckets[c] = rows}
            else if step >= 8 {repeatBuckets[c] = rows}
            else {buckets[c].append(contentsOf:rows)}
            if plan == .paired {referenceBuckets[c].append(contentsOf:referenceRows)}
        } else {
            // Replay the actual blue-frame rule at the same capture time for
            // both detectors, before clearing the trial or exposing its score.
            let lock = target(t)
            let result = plan == .paired ? trial(c,rows,model) : Trial(target:c,guess:lock)
            if plan != .paired {study.grade(expected:c,area:areaCue,started:started)}
            primaryScore.add(result,focus:lock)
            silent[c].add(result,focus:lock)
            silent[c].frames += buffer.filter { $0.0-started > 0.72 }.count
            silent[c].usableFrames += rows.count
            trials.append(result)
            if plan == .paired {
                let reference = trial(c,referenceRows,referenceModel)
                referenceScore.add(reference,focus:Focus.read(at:t,model:referenceModel,samples:referenceBuffer).index)
                referenceTrials.append(reference)
            }
        }
        step += 1;resetClock()
        if step == order.count {
            if mode == .calibrate {
                if plan == .paired {
                    model = Classifier(buckets)
                    referenceModel = Classifier(referenceBuckets)
                } else {
                    model = study.calibrate(first:buckets,scan:scanBuckets,repeatPoints:repeatBuckets)
                }
                clearCalibrationRows()
                if plan == .paired {
                    prepare(true)
                } else {
                    mode = .live
                    note = readyMessage
                    if startWithVoice {startWithVoice = false; voice()}
                }
            } else {
                mode = .live;showScore = true
                cam.use(plan.livePlan)
                if plan == .paired {
                    note = "现在由 98 点控制图表。「再测一次」累计成绩，停止前可复制。"
                } else {
                    note = study.repeatCheck + (hits >= 6 ? "。看图按空格切换，或开启语音。" : "。这轮选图不稳，请核对蓝框或重新校准。")
                }
            }
        }
    }
    func target(_ t:Double)->Int? {
        Focus.read(at:t,model:model,samples:buffer).index
    }
    func act(_ intent:Intent,_ index:Int?) {
        guard canEdit else {return}
        cancelChoice()
        if intent == .undo {
            if let old = history.popLast(){edits = old;note = "已撤销上一次操作"} else {note = "没有可撤销的操作"}
            return
        }
        guard let i = index, edits.bars.indices.contains(i) else {note = "视线未锁定。请看向图内，等蓝框出现再试。";return}
        let tag = letters[i]+" · "+labels[i]
        if intent == .compare {
            guard let j = edits.selected, i != j else {note = "请先选中一张图，再看向另一张并说「对比」";return}
            let diff = Int(series[i].last! - series[j].last!)
            note = "\(labels[i]) 比\(labels[j])\(diff<0 ? "低":"高") \(abs(diff)) 个百分点（第 7 天）"
            return
        }
        if (intent == .bar && edits.bars[i]) || (intent == .line && !edits.bars[i]) {
            note = tag + " 已经是" + intent.rawValue + "，没有改动"
            return
        }
        history.append(edits)
        if history.count>40{history.removeFirst()}
        edits.selected = i
        if intent == .select {note = "已选中 \(tag)，看另一张图后按 C 对比";return}
        edits.bars[i] = intent == .toggle ? !edits.bars[i] : intent == .bar
        note = tag + (edits.bars[i] ? " 已切换为柱状图":" 已切换为折线图")
    }
    func stopVoice(){
        cancelChoice()
        voiceRun += 1
        pending?.cancel();pending = nil
        voiceDeadline?.cancel();voiceDeadline = nil
        mic.stop();listening = false;words = ""
    }
    private func recognitionFailed(_ message:String) {
        if voiceCheck != nil {finishAttempt(picked:nil,intent:nil,failedAudio:true)}
        else {stopVoice()}
        note = message
    }
    func voice() {
        if listening {stopVoice();note = "麦克风已关闭";return}
        guard canEdit, voiceCheck?.graded != true else {return}
        voiceRun += 1;let id = voiceRun
        listening = true;words = "";note = "等待本机语音和麦克风授权"
        SFSpeechRecognizer.requestAuthorization { auth in
            DispatchQueue.main.async { [weak self] in
                guard let self,self.voiceRun == id else{return}
                guard auth == .authorized else {self.stopVoice();self.note = "语音识别未授权，无法接收口令。";return}
                AVCaptureDevice.requestAccess(for:.audio){ ok in
                    DispatchQueue.main.async {
                        guard self.voiceRun == id else{return}
                        guard ok else {self.stopVoice();self.note = "麦克风未授权，无法接收口令。";return}
                        self.note = self.voiceCheck == nil ? self.readyMessage : "正在听，请看住标记的图再说话。"
                        self.listen(id)
                    }
                }
            }
        }
    }
    func listen(_ id:Int) {
        guard voiceRun == id, listening, canEdit else {return}
        var lock = SpeechLock()
        var previousLock = SpeechLock()
        var requestedAt:Double?
        var usedSilence = false
        mic.end = { [weak self] msg in
            guard let self, self.voiceRun == id else {return}
            self.recognitionFailed(msg)
        }
        mic.transcript = { [weak self] text,onset,final in
            guard let self, self.voiceRun == id, self.listening, self.canEdit else {return}
            let changed = lock.evidence == nil || self.words != text
            self.words = text
            if !text.isEmpty {
                let received = now()
                lock.update(onset:onset,received:received,final:final,model:self.model,samples:self.buffer)
                if let previous = self.study.previous {
                    previousLock.update(onset:onset,received:received,final:final,model:previous,samples:self.buffer,allowUncertain:false)
                }
            }
            let pinned = lock.evidence?.picked
            if !final {
                guard requestedAt == nil, changed, lock.evidence != nil else {return}
                self.pending?.cancel()
                let finish = DispatchWorkItem { [weak self] in
                    guard let self, self.voiceRun == id else {return}
                    requestedAt = now()
                    let timeout = DispatchWorkItem { [weak self] in
                        guard let self, self.voiceRun == id else {return}
                        self.recognitionFailed("语音没有确认完整指令，未执行。")
                    }
                    self.pending = timeout
                    DispatchQueue.main.asyncAfter(deadline:.now()+3,execute:timeout)
                    self.mic.finishAudio()
                }
                let delay = finishDelay(text)
                let fallback = DispatchTime.now()+delay
                if delay == 0.50, let quiet = self.mic.quietDuration {
                    // Recognition text can arrive long after the last syllable.
                    // Recheck silence before ending audio in case speech resumed.
                    let check = DispatchWorkItem { [weak self] in
                        guard let self,self.voiceRun == id, self.words == text else {return}
                        if let pause = self.mic.quietDuration, pause >= 0.30 {
                            usedSilence = true
                            finish.perform()
                        } else {
                            self.pending = finish
                            DispatchQueue.main.asyncAfter(deadline:fallback,execute:finish)
                        }
                    }
                    self.pending = check
                    DispatchQueue.main.asyncAfter(deadline:.now()+max(0.08,0.33-quiet),execute:check)
                } else {
                    self.pending = finish
                    DispatchQueue.main.asyncAfter(deadline:fallback,execute:finish)
                }
                return
            }
            self.pending?.cancel()
            let command = parse(text)
            let conflict = previousLock.evidence?.picked.map { pinned != nil && $0 != pinned } ?? false
            let blocked = pinned.map { self.needsPosition($0) || conflict } ?? false
            self.handleVoice(text,command:command,gaze:blocked ? nil:pinned)
            if self.voiceCheck != nil {
                // The comparison never feeds act(). Record it only after the edit.
                var evidence = lock.evidence
                if blocked {evidence?.reason += " · 位置不可靠，未自动执行"}
                if requestedAt != nil {
                    evidence?.reason += usedSilence ? " · 已检测到停顿" : " · 常规等待"
                }
                if let previous = previousLock.evidence {
                    evidence?.reason += " · 1.6 对照 " + (previous.picked.map {letters[$0]} ?? "未锁定")
                }
                self.finishAttempt(picked:blocked ? nil:pinned,intent:command,evidence:evidence,requestedAt:requestedAt)
                return
            }
            self.voiceRun += 1
            let next = self.voiceRun
            self.mic.stop()
            let restart = DispatchWorkItem { [weak self] in self?.listen(next) }
            self.pending = restart
            DispatchQueue.main.asyncAfter(deadline:.now()+0.3,execute:restart)
        }
        if voiceCheck != nil {
            let deadline = DispatchWorkItem { [weak self] in
                guard let self,self.voiceRun == id else {return}
                self.recognitionFailed("15 秒内没收到完整指令，未改图。")
            }
            voiceDeadline = deadline
            DispatchQueue.main.asyncAfter(deadline:.now()+15,execute:deadline)
        }
        mic.begin()
    }
}
