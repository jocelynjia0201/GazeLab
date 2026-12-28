#if SELFTEST
import Foundation
import Vision
import AppKit
import AVFoundation

// Exercise the same callbacks and timers as SpeechInput without opening a device.
private final class ScriptedVoice: VoiceInput {
    var speechEnd: Double?
    var quietDuration:Double?
    var transcript: ((String,Double?,Bool)->Void)?
    var end: ((String)->Void)?
    var starts = 0, finishes = 0
    var finishedAt:Double?
    func begin() { starts += 1 }
    func finishAudio() { finishes += 1; finishedAt = now() }
    func stop() {}
}

// Supply synthetic eye outlines in Vision coordinates and dark disks in BGRA pixels.
// This tests extraction after landmark detection, with no face image or Vision inference.
private func syntheticEye(_ i:Int, brightness:UInt8, closed:Bool = false) -> (Vec,Vec)? {
    let x = i%2 == 0 ? 18:22, y = i<2 ? 9:11
    var pixels = [UInt8](repeating:brightness,count:40*20*4)
    for row in 0..<20 {
        for col in 0..<40 where (row-y)*(row-y)+(col-x)*(col-x) <= 9 {
            pixels[(row*40+col)*4+1] = 20
        }
    }
    let points = [CGPoint(x:5,y:10),CGPoint(x:20,y:closed ? 10:14),
                  CGPoint(x:35,y:10),CGPoint(x:20,y:closed ? 10:6)]
    return pixels.withUnsafeBufferPointer {
        eyeFeatures(points,pupil:CGPoint(x:x,y:20-y),bytes:$0.baseAddress!,w:40,h:20,stride:160)
    }
}

@MainActor
private func compareTrackers(_ sample:(Int,Int)->Vec) {
    let old = FaceTracker.classicRequest()
    precondition(old.revision == 3 && old.constellation == .constellation76Points)
    if let r = FaceTracker.modernRevision {
        precondition(r > .revision3 && DetectFaceLandmarksRequest(r).revision == r)
        precondition(TrackingPlan.recommended == .modern && TrackingPlan.available.contains(.paired) && TrackingPlan.available.contains(.classic))
        print("Modern request initialized:",r,"(no camera)")
    } else {
        precondition(TrackingPlan.available == [.classic])
    }
    for n in [76,98] {
        do { try FaceTracker.checkCount(n,expected:n) } catch {preconditionFailure("Matching count rejected")}
        do {
            try FaceTracker.checkCount(174-n,expected:n)
            preconditionFailure("Wrong landmark count accepted")
        } catch TrackingError.count { } catch {preconditionFailure("Wrong rejection")}
    }

    let mic = ScriptedVoice()
    let lab = Lab(mic:mic,plan:.paired)
    func send(_ time:Double,_ index:Int?,_ reference:Int?,_ k:Int = 0) {
        // Deliberately reverse the labels in one detector's feature space.
        // Sharing calibration between detectors would produce wrong answers.
        let a = EyeSample(row:index.map {sample($0,k)},milliseconds:11)
        let b = EyeSample(row:reference.map {sample(3-$0,k)},milliseconds:7)
        lab.receive(CameraFrame(plan:.paired,time:time,primary:a,reference:b))
    }
    func show(_ modern:Int?,_ classic:Int?) {
        lab.started = now()-2
        let base = lab.started
        send(base+0.5,0,0) // Ignore the first 720 ms.
        for k in 0..<8 {send(base+0.8+Double(k)*0.1,modern,classic,k)}
        let finish = lab.mode == .calibrate ? 1.9 : 1.71
        send(base+finish,modern,classic,8)
    }
    lab.mode = .waiting
    for _ in 0..<10 {send(now(),1,nil)}
    precondition(lab.mode == .waiting)
    for _ in 0..<10 {send(now(),1,1)}
    precondition(lab.mode == .calibrate)
    show(1,nil)
    precondition(lab.step == 0 && lab.buckets.allSatisfy(\.isEmpty))
    for _ in 0..<8 {show(lab.cue!,lab.cue!)}
    precondition(lab.mode == .validate && lab.referenceModel != nil && lab.model != nil)
    let initial = lab.model!.centers, baseline = lab.referenceModel!.centers
    precondition(initial != baseline)
    send(lab.started-1,0,0)
    precondition(lab.buffer.isEmpty)
    for k in 0..<8 {
        let i = lab.cue!
        show(k == 7 ? nil:i, k == 6 ? nil:(k < 2 ? (i+1)%4:i))
    }
    precondition(lab.mode == .live && lab.cameraPlan == .modern)
    precondition(lab.primaryScore.hits == 7 && lab.primaryScore.misses == 1 && lab.primaryScore.wrong == 0)
    precondition(lab.referenceScore.hits == 5 && lab.referenceScore.misses == 1 && lab.referenceScore.wrong == 2)
    precondition(lab.primaryScore.focusHits == 7 && lab.referenceScore.focusHits == 5)
    precondition(lab.primaryScore.frames == 72 && lab.referenceScore.frames == 72)
    precondition(lab.primaryScore.usableFrames == 63 && lab.referenceScore.usableFrames == 63)
    precondition(lab.trials.map(\.target) == lab.referenceTrials.map(\.target))
    precondition(lab.comparison.contains("多命中 2 次") && lab.summary(98).contains("11 毫秒") && lab.summary(76).contains("7 毫秒"))
    precondition(lab.resultsText.contains("看清双眼 63/72"))
    send(now(),0,0) // Late paired result during live tracking.
    precondition(lab.buffer.isEmpty)
    let t = now()
    lab.started = t-1
    for k in 0..<6 {
        lab.receive(CameraFrame(plan:.modern,time:t-Double(5-k)*0.07,
                                primary:EyeSample(row:sample(2,k),milliseconds:11),reference:nil))
    }
    precondition(lab.current == 2)
    lab.act(.bar,lab.target(t))
    lab.listening = true
    lab.listen(lab.voiceRun)
    mic.transcript?("把柱状图变成折线图",t,true)
    precondition(!lab.edits.bars[2] && lab.note.contains("C · 推荐结果 已切换为折线图"))
    lab.prepare(true)
    precondition(lab.cameraPlan == .paired && lab.referenceTrials.isEmpty && lab.trials.isEmpty)
    for k in 0..<8 {
        let i = lab.cue!
        show(k < 2 ? (i+1)%4:i,i)
    }
    precondition(lab.primaryScore.total == 16 && lab.referenceScore.total == 16)
    precondition(lab.comparison.contains("命中相同"))
    lab.prepare(true)
    for _ in 0..<8 {show(nil,lab.cue!)}
    precondition(lab.primaryScore.total == 24 && lab.referenceScore.total == 24)
    precondition(lab.comparison.contains("少命中 8 次"))
    precondition(lab.primaryScore.focusMisses == 9 && lab.referenceScore.focusMisses == 1)
    precondition(lab.model!.centers == initial && lab.referenceModel!.centers == baseline)
    // Enough rows to score the full trial, but a dropout at the instant of selection.
    lab.prepare(true)
    for _ in 0..<8 {
        let i = lab.cue!, base = now()-2
        lab.started = base
        for k in 0..<8 {send(base+0.8+Double(k)*0.1,i,i,k)}
        send(base+1.71,nil,i,8)
    }
    precondition(lab.hits == 8 && lab.primaryScore.focusMisses == 17 && lab.referenceScore.focusMisses == 1)
    lab.prepare(false)
    precondition(lab.primaryScore.total == 0 && lab.referenceScore.total == 0 && lab.referenceModel == nil)
    precondition(!lab.silentSummary.contains("A "))
    for _ in 0..<3 {show(nil,1)}
    precondition(lab.mode == .idle && lab.note.contains("样本不足"))
    for plan in [TrackingPlan.classic,.modern] {
        let single = Lab(mic:ScriptedVoice(),plan:plan)
        single.prepare(false)
        for n in 0..<20 {
            if n == 12 {precondition(single.mode == .live && single.trials.isEmpty); single.prepare(true)}
            precondition(single.areaCue == ((4..<8).contains(single.step)))
            let i = single.cue!, base = now()-2
            single.started = base
            for k in 0..<8 {
                single.receive(CameraFrame(plan:plan,time:base+0.9+Double(k)*0.15,
                    primary:EyeSample(row:sample(i,k),milliseconds:5),reference:nil))
            }
        }
        precondition(single.hits == 8 && single.mode == .live && single.referenceModel == nil)
        precondition(single.resultsText.contains("区域  命中 4/4") && single.resultsText.contains("定点  命中 4/4"))
        precondition(single.resultsText.contains("8 次中位数"))
        single.prepare(true)
        for _ in 0..<8 {
            single.started = now()-2
            single.frame(nil)
        }
        precondition(single.resultsText.contains("区域  命中 4/8  错 0  漏 4"))
        precondition(single.resultsText.contains("8 次中位数"))
        single.stop()
    }
    print("PASS simulated paired 3 x 8 trials + final-frame dropout round: independent calibration, matched targets, misses, win/tie/loss, retest, reset, both single modes and voice edit")
}

// All four directions get the same timing and signal patterns. Neither the
// diagnostic report nor the expected chart participates in selecting a target.
@MainActor
private func exerciseLocks(_ sample:(Int,Int)->Vec) {
    let audio = AudioTimeline()
    precondition(audio.onset(offset:0.2) == nil)
    audio.observe(host:10,received:10.08,duration:0.04)
    audio.observe(host:10.04,received:10.12,duration:0.04)
    precondition(audio.onset(offset:0.5) == 10.5 && audio.onset(offset:0) == nil)
    let fallback = AudioTimeline()
    fallback.observe(host:nil,received:10.04,duration:0.04)
    precondition(abs(fallback.onset(offset:0.5)!-10.5) < 0.0001)

    let mic = ScriptedVoice()
    let lab = Lab(mic:mic)
    let classifier = Classifier(labels.indices.map { i in (0..<12).map {sample(i,$0)} })
    lab.model = classifier
    lab.mode = .live
    enum Pattern: CaseIterable {
        case stable, early, gap, corrected, lost, switchDuringGap, tooLate, ambiguous, prolongedGap
        var shouldEdit: Bool { self == .stable || self == .early || self == .gap || self == .corrected }
    }
    for pattern in Pattern.allCases {
        for i in labels.indices {
            let t = now()-1
            lab.started = t-2
            lab.buffer = []
            lab.edits = VoiceCheck.start
            lab.stopVoice()
            lab.listening = true
            lab.listen(lab.voiceRun)
            for k in -7...7 {
                if (pattern == .early && k < -1) || (pattern == .tooLate && k < 5) {continue}
                var row:Vec? = sample(i,k+7)
                switch pattern {
                case .gap where k == 0, .lost: row = nil
                case .switchDuringGap:
                    if k < 0 { row = sample((i+1)%4,k+7) }
                    if k == 0 { row = nil }
                case .ambiguous:
                    let opposite = (i+2)%4
                    row = zip(classifier.centers[i],classifier.centers[opposite]).map { ($0+$1)/2 }
                case .prolongedGap where abs(k) <= 2: row = nil
                default: break
                }
                lab.frame(row,at:t+Double(k)*0.07)
            }
            if pattern == .gap || pattern == .early {
                precondition(lab.target(t) == nil) // Do not weaken keyboard/blue-frame checks.
                let decision = LockEvidence(time:t,timed:true,model:classifier,samples:lab.buffer)
                precondition(decision.before.index == nil && decision.after.index == i && decision.picked == i)
                precondition(LockEvidence(time:t,timed:false,model:classifier,samples:lab.buffer).picked == nil)
            }
            mic.transcript?("把这个",pattern == .corrected ? t-0.65 : t,false)
            precondition(lab.edits.bars.allSatisfy { $0 })
            mic.transcript?(VoiceCheck.phrase,t,true)
            let changed = labels.indices.filter { !lab.edits.bars[$0] }
            precondition(changed == (pattern.shouldEdit ? [i] : []),"\(pattern) / \(letters[i])")
        }
        print("PASS four regions",pattern,pattern.shouldEdit ? "4 correct" : "4 rejected")
    }
    // A correction must never switch an existing timed lock to another chart.
    let frames:GazeHistory = (0...16).map { k in
        (10.0+Double(k)*0.07,sample(k < 8 ? 0:3,k))
    }
    var lock = SpeechLock()
    lock.update(onset:10.49,received:11.3,final:false,model:classifier,samples:frames)
    precondition(lock.evidence?.picked == 0)
    lock.update(onset:11.12,received:11.8,final:true,model:classifier,samples:frames)
    precondition(lock.evidence?.picked == nil)
    lab.stop()
}

@MainActor
private func exerciseCalibrationStorage() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("GazeLab-cal-" + UUID().uuidString)
    let dir = root.appendingPathComponent("private")
    let file = dir.appendingPathComponent("calibration.json")
    defer {try? fm.removeItem(at: root)}
    let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let changed = frame.offsetBy(dx: 1, dy: 0)
    let base = HeadPose(center: CGPoint(x:640,y:360), span:120, roll:0, yaw:0, pitch:0)
    var moved = base
    moved.center.x += 30
    func sample(_ point: CGPoint, _ pose: HeadPose) -> EyeSample {
        let pair = [Double(point.x-0.5)*0.16, Double(point.y-0.5)*0.12]
        return EyeSample(row: pair + pair + Vec(repeating:0,count:80), milliseconds:0,
                         pose:pose, readout:PoseReadout(model:pair, fixed:pair))
    }
    func roundTrip<T: Codable>(_ value: T) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
    }
    var calibration = FollowCalibration()
    for point in ScreenMap.full {
        for i in 0..<15 {
            var pose = base
            let dx = Double(i-7) * 0.008
            pose.center.x += pose.span * dx
            let shifted = CGPoint(x:point.x + 0.3 * dx,y:point.y)
            calibration.add(sample(shifted,pose), at:1+Double(i)/25, since:0)
        }
        precondition(calibration.confirm(at:1.6))
    }
    let fit = calibration.finish(aspect:1.6)!
    let advisor = PoseAdvisor(groups:calibration.groups)!
    let input = sample(ScreenMap.fine[0],base)
    let map = try roundTrip(fit.map), drift = try roundTrip(fit.drift)
    var seats = fit.seats
    seats.save(moved,offset:CGPoint(x:0.04,y:0.01))
    let nearest = try roundTrip(seats).nearest(moved)
    let votes = try roundTrip(advisor).predict(input)!
    let original = advisor.predict(input)!
    let point = fit.map.point(input.row!)!
    precondition(map.point(input.row!) == point)
    precondition(drift.learned && drift.correct(point,pose:moved) != point)
    precondition(drift.correct(point,pose:moved) == fit.drift.correct(point,pose:moved))
    precondition(nearest.pose == moved && nearest.offset == seats.nearest(moved).offset)
    precondition(votes.eye == original.eye && votes.fixed == original.fixed && votes.model == original.model)
    print("PASS fitted calibration math round trip")

    func session() -> DesktopSession {DesktopSession(calibrationPath:file.path)}
    func complete(_ session: DesktopSession, _ pose: HeadPose) {
        for point in ScreenMap.full {
            precondition(session.calibrationCue == point)
            session.confirmTestCue(sample(point,pose))
        }
        precondition(session.trackingReady && session.calibrationCue == nil)
    }
    let first = session()
    precondition(!first.hasSavedCalibration)
    first.startTestTracking(.enable,frame:frame,bounds:frame)
    complete(first,base)
    first.end()
    let saved = try Data(contentsOf:file)
    let permissions = try fm.attributesOfItem(atPath:file.path)
    let directory = try fm.attributesOfItem(atPath:dir.path)
    precondition(permissions[.posixPermissions] as? Int == 0o600 && directory[.posixPermissions] as? Int == 0o700)
    let next = session()
    next.startTestTracking(.enable,frame:frame,bounds:frame)
    precondition(next.trackingReady && next.calibrationCue == nil && next.calibratedPose == base)
    next.end()
    for intent in [DesktopSession.FollowIntent.calibrateOnly, .recalibrate] {
        next.startTestTracking(intent,frame:frame,bounds:frame)
        precondition(!next.trackingReady && next.calibrationCue == ScreenMap.full.first)
        next.confirmTestCue(sample(ScreenMap.full[0],moved))
        next.end()
        precondition((try? Data(contentsOf:file)) == saved)
        next.startTestTracking(.enable,frame:frame,bounds:frame)
        precondition(next.trackingReady && next.calibratedPose == base)
        next.end()
    }
    next.startTestTracking(.recalibrate,frame:frame,bounds:frame)
    complete(next,moved)
    next.end()
    let replaced = session()
    replaced.startTestTracking(.enable,frame:frame,bounds:frame)
    precondition(replaced.trackingReady && replaced.calibratedPose == moved)
    replaced.recenter()
    replaced.confirmTestCue(sample(CGPoint(x:0.54,y:0.5),base))
    replaced.end()
    let corrected = try JSONSerialization.jsonObject(with:Data(contentsOf:file)) as! [String:Any]
    let seatData = corrected["seats"] as! [String:Any]
    precondition((seatData["seats"] as! [Any]).count == 2 && session().hasSavedCalibration)
    print("PASS restart, manual calibration, cancellation, replacement and seat correction")

    for (f,b,p,id) in [(changed,frame,TrackingPlan.classic,3),(frame,changed,.classic,3),
                       (frame,frame,.modern,3),(frame,frame,.classic,4)] {
        replaced.startTestTracking(.enable,frame:f,bounds:b,plan:p,serial:UInt32(id))
        precondition(!replaced.trackingReady && replaced.calibrationCue == ScreenMap.full.first)
        replaced.end()
    }
    replaced.clearSavedCalibration()
    precondition(!fm.fileExists(atPath:file.path) && !replaced.hasSavedCalibration)
    replaced.startTestTracking(.enable,frame:frame,bounds:frame)
    precondition(replaced.calibrationCue == ScreenMap.full.first)
    replaced.end()

    func reject(_ data: Data) throws {
        try data.write(to:file)
        let invalid = session()
        precondition(!invalid.hasSavedCalibration)
        invalid.startTestTracking(.enable,frame:frame,bounds:frame)
        precondition(!invalid.trackingReady && invalid.calibrationCue == ScreenMap.full.first)
        invalid.end()
    }
    let json = try JSONSerialization.jsonObject(with:saved) as! [String:Any]
    for (key,value) in [("edgeTracking",!ScreenMap.edgeTracking as Any),("schemaVersion",2),
                        ("seats",["seats":[]] as [String:Any])] {
        var bad = json
        bad[key] = value
        try reject(JSONSerialization.data(withJSONObject:bad))
    }
    for (section,key,value) in [("origin","span",0 as Any),("map","center",[] as [Double]),
                                ("map","extent",1e300),("drift","x",["weights":[1],"bounds":[1]])] {
        var bad = json, fields = json[section] as! [String:Any]
        fields[key] = value
        bad[section] = fields
        try reject(JSONSerialization.data(withJSONObject:bad))
    }
    try reject(Data("{".utf8))
    for value in ["NaN","1e999","\"NaN\""] {
        let bad = String(decoding:saved,as:UTF8.self).replacingOccurrences(of:"\"span\":120",with:"\"span\":" + value)
        try reject(Data(bad.utf8))
    }
    try reject(saved + Data(repeating:32,count:262145-saved.count))
    try fm.removeItem(at:file)
    let target = root.appendingPathComponent("target")
    try saved.write(to:target)
    try fm.createSymbolicLink(at:file,withDestinationURL:target)
    let linked = session()
    precondition(!linked.hasSavedCalibration)
    linked.startTestTracking(.enable,frame:frame,bounds:frame)
    complete(linked,moved)
    linked.end()
    linked.clearSavedCalibration()
    precondition((try? fm.destinationOfSymbolicLink(atPath:file.path)) != nil)
    precondition((try? Data(contentsOf:target)) == saved)
    try fm.removeItem(at:file)
    try saved.write(to:file)
    let alias = root.appendingPathComponent("alias")
    try fm.createSymbolicLink(at:alias,withDestinationURL:dir)
    let indirect = DesktopSession(calibrationPath:alias.appendingPathComponent("calibration.json").path)
    precondition(!indirect.hasSavedCalibration)
    indirect.clearSavedCalibration()
    precondition((try? Data(contentsOf:file)) == saved)
    print("PASS display and plan changes, clearing, malformed, oversized and linked calibration files")
}

private func exerciseOnboarding() {
    let suite = "GazeLab.onboarding." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = OnboardingStore(defaults: defaults, key: "first")
    var model = OnboardingModel(store: store)
    precondition(model.mode == .onboarding(.welcome) && !model.pollsPermissions)
    model.previous()
    precondition(model.primaryTitle(saved: false) == "开始设置")
    precondition(!model.next(saved: false) && model.mode == .onboarding(.permissions))
    precondition(model.pollsPermissions && model.primaryTitle(saved: false) == "下一步")
    model.previous()
    precondition(model.mode == .onboarding(.welcome))
    model.jumpToPermissions()
    precondition(!model.next(saved: false) && model.mode == .onboarding(.usage))
    precondition(!model.pollsPermissions && !store.completed)
    precondition(model.primaryTitle(saved: false) == "开始校准" && model.primaryTitle(saved: true) == "进入主界面")
    precondition(model.next(saved: false) && model.mode == .main && model.pollsPermissions)
    model = OnboardingModel(store: store)
    precondition(model.mode == .main)
    model.reopen()
    precondition(model.mode == .onboarding(.welcome) && store.completed)
    model.show(.usage)
    precondition(!model.next(saved: true) && model.mode == .main)
    let other = OnboardingStore(defaults: defaults, key: "skip")
    var skipped = OnboardingModel(store: other)
    precondition(!other.completed)
    skipped.skip()
    precondition(skipped.mode == .main && OnboardingModel(store: other).mode == .main)
    print("PASS onboarding navigation, skip, isolated relaunch and calibration intent")

    let prefix = "x-apple.systempreferences:com.apple.preference.security?"
    let ax = SetupPermission.controls
    precondition(ax.title(scoped: true) == "系统与 App 保护覆盖" && ax.title(scoped: false) == "辅助功能")
    precondition(ax.settingsURL(scoped: true).absoluteString == prefix+"Privacy")
    precondition(ax.settingsURL(scoped: false).absoluteString == prefix+"Privacy_Accessibility")
    precondition(SetupPermission.camera.settingsURL(scoped: true).absoluteString == prefix+"Privacy_Camera")
    precondition(SetupPermission.screen.settingsURL(scoped: false).absoluteString == prefix+"Privacy_ScreenCapture")
    var prompts = 0, targets = [String]()
    func read(_ scoped: Bool, trusted: Bool = false) -> OnboardingPermissions {
        .snapshot(camera: { .notDetermined }, screen: { false }, trusted: { trusted }, scoped: scoped) { id, prompt in
            if prompt { prompts += 1 }
            targets.append(id)
            return id == "com.apple.Terminal"
        }
    }
    precondition(!read(false).controls && read(true, trusted: true).controls && targets.isEmpty)
    precondition(read(true).controls && targets == ["com.apple.finder", "com.apple.Terminal"] && prompts == 0)
    for state: AVAuthorizationStatus in [.denied, .restricted] {
        precondition(OnboardingPermissions(camera: state).buttonTitle(.camera) == "去设置")
    }
    precondition(OnboardingPermissions().buttonTitle(.camera) == "允许")
    precondition(OnboardingPermissions(camera: .authorized).buttonTitle(.camera) == nil)
    model.jumpToPermissions()
    precondition(model.guide == nil)
    model.expand(.screen)
    model.update(read(false))
    precondition(model.guide == .screen)
    model.expand(.controls)
    precondition(model.guide == .controls)
    model.update(read(true))
    precondition(model.guide == nil && prompts == 0)
    model.expand(.screen)
    model.update(OnboardingPermissions(screen: true))
    precondition(model.guide == nil)
    model.expand(.screen)
    precondition(model.guide == nil)
    model.expand(.controls)
    model.previous()
    precondition(model.guide == nil)
    print("PASS passive permission reads, both system settings routes and inline guide collapse")

    let first = MainControlState(ready: false, saved: false)
    let saved = MainControlState(ready: false, saved: true)
    precondition(first.trackingSubtitle == "尚未校准 · 开启时将先进行一次校准")
    precondition(saved.trackingSubtitle == "已记住校准 ✓ · 开启即显示蓝圈")
    precondition(SetupPermission.screen.detail == "供 MCP 客户端截取注视处局部图")
    precondition(SetupPermission.controls.detail == "供 MCP 客户端只读注视的按钮名")
    precondition(first.bannerTitle == "等待首次校准" && saved.bannerTitle == "就绪 · 已记住上次校准")
    precondition(first.bannerSubtitle == "拨开下方「眼动追踪」即可启动屏幕蓝圈。")
    precondition(saved.bannerSubtitle == first.bannerSubtitle)
    for hasCalibration in [false, true] {
        let active = MainControlState(ready: true, saved: hasCalibration)
        precondition(active.trackingSubtitle == "液态蓝圈运行中 · 按 Esc 随时停止")
        precondition(active.bannerTitle == "视线追踪已激活")
        precondition(active.bannerSubtitle == "蓝圈正实时跟随你的视线，配合看屏助手直接说话即可。")
    }
    precondition(first.calibrationTitle == "开始首次校准" && first.primaryCalibration)
    precondition(saved.calibrationTitle == "重新校准" && !saved.primaryCalibration)
    for (screen, controls, text) in [
        (false, false, "屏幕录制 未开 · 控件读取 未开 — 点此补充授权"),
        (true, false, "屏幕录制 ✓ · 控件读取 未开 — 点此补充授权"),
        (false, true, "屏幕录制 未开 · 控件读取 ✓ — 点此补充授权"),
        (true, true, "屏幕录制 ✓ · 控件读取 ✓")
    ] {
        let permissions = OnboardingPermissions(screen: screen, controls: controls)
        precondition(permissions.summary == text && permissions.needsPermissions == !(screen && controls))
    }
    print("PASS tracking subtitles, calibration styles and all four MCP summaries")

    let file = AppDragItem.file
    let value = file.pasteboardPropertyList(forType: .fileURL) as? String
    precondition(file.isFileURL && value == Bundle.main.bundleURL.absoluteString)
    print("PASS app drag file URL without a window or shared pasteboard")
}

@MainActor
func exercise(){
    exerciseOnboarding()
    try! exerciseCalibrationStorage()
    exerciseGazeBridge()
    exerciseCameraStartup()
    let mic = ScriptedVoice()
    let lab = Lab(mic:mic)
    let req = VNDetectFaceLandmarksRequest()
    print("Vision revision",req.revision,"76 points:",req.constellation == .constellation76Points,
          "supported:",Array(VNDetectFaceLandmarksRequest.supportedRevisions))
    func sample(_ i:Int,_ k:Int)-> Vec {
        let x = (i%2 == 0 ? -0.04:0.04)+Double(k%3)*0.001
        let y = (i<2 ? -0.03:0.03)+Double(k%2)*0.001
        return [x,y,x,y]+Array(repeating:0,count:80)
    }
    compareTrackers(sample)
    exerciseRegions()
    exerciseDesktopAndCharts(mic:ScriptedVoice())
    exerciseMarkerTracker()
    exerciseFollowRing()
    exerciseLiquidRing()
    exerciseFollowCalibration()
    exerciseFollowGaps()
    exercisePoseCue()
    exerciseWidePose()
    exerciseHeightEvidence()
    exerciseSpokenReference()
    exerciseSelection()
    exercisePose()
    exerciseRowsAndOnset()
    exerciseCalibrationSplit(mic:ScriptedVoice())
    exerciseLocks(sample)
    precondition(syntheticEye(0,brightness:180,closed:true) == nil)
    precondition(syntheticEye(0,brightness:20) == nil)
    func syntheticPair(_ i:Int, _ brightness:UInt8) -> Vec {
        let (offsets,patch) = syntheticEye(i,brightness:brightness)!
        return offsets + offsets + patch + patch
    }
    let pixelModel = Classifier((0..<4).map { i in (0..<10).map { syntheticPair(i,UInt8(150+$0)) } })
    for i in 0..<4 {
        let row = syntheticPair(i,210)
        let r = pixelModel.read(row)
        precondition(row.count == 84 && r?.usable == true && r?.index == i)
    }
    print("PASS synthetic eye pixels: 4 directions with brightness change, closed and flat rejected")
    lab.prepare(false)
    for n in 0..<20 {
        if n == 12 {lab.prepare(true)}
        let i = lab.cue!
        lab.started = now()-2
        // Model capture order: oldest first, then the current frame.
        let end = now()
        lab.buffer = (0..<9).map{(end-Double(9-$0)*0.08,sample(i,$0))}
        lab.frame(sample(i,9))
    }
    precondition(lab.hits == 8 && lab.mode == .live)
    precondition(lab.target(now()) == nil)
    precondition(parse("请把这个换成柱状图") == .bar && parse("这个折线图") == .line && parse("这些") == nil)
    lab.edits = Edits()
    lab.act(.bar,1);lab.act(.line,1);lab.act(.undo,nil);precondition(lab.edits.bars[1])
    lab.act(.compare,2);precondition(lab.note.contains("30"))
    lab.act(.toggle,nil);precondition(lab.edits.bars[1])
    lab.act(.select,2);lab.act(.compare,2)
    precondition(lab.note.contains("另一张"))
    lab.act(.toggle,2)
    precondition(lab.edits.bars[2])
    lab.act(.toggle,2)
    precondition(!lab.edits.bars[2])
    let commands:[(String,Intent?)] = [
        ("把选中的柱状图改成折线图",.line),("把柱状图变成折线图",.line),("把这个柱状图改成折线图",.line),
        ("把这个柱状图，切换为 折 线 图。",.line),("将折线图转换成柱状图",.bar),
        ("把这个折线图变为柱形图",.bar),("把这个换成条形图",.bar),
        ("折现图",.line),("柱状图",.bar),("切换",.toggle),("请切换一下",.toggle),
        ("选中这个",.select),("比较",.compare),("撤消",.undo),("还原",.undo),
        ("把这个切换成",nil),("把这个柱状图变成",nil),("把这个柱状图",nil),
        ("不要改成柱状图",nil),("柱状图还是折线图",nil),("柱状图和折线图",nil),
        ("改成折线图或柱状图",nil),("柱子",nil),("这根柱",nil),("别撤销",nil)
    ]
    for (text,intent) in commands { precondition(parse(text) == intent,text) }
    print("PASS",commands.count,"command cases including both directions and incomplete requests")

    let center = CGPoint(x:100,y:34)
    precondition(pupilOffsets(nil,center:center,width:20,height:100) == nil)
    precondition(pupilOffsets(CGPoint(x:101,y:64),center:center,width:20,height:100) == [0.05,0.1])
    precondition(pupilOffsets(.zero,center:center,width:20,height:100) == nil)
    precondition(Classifier([[],[],[],[]]).read([1]) == nil)
    lab.started = now()-10
    func look(_ i:Int, until end:Double) {
        for k in 0..<8 { lab.frame(sample(i,k),at:end-Double(7-k)*0.07) }
    }
    for i in 0..<4 {
        let t = now()
        lab.buffer = []
        look(i,until:t)
        precondition(lab.target(t) == i && lab.current == i)
        lab.frame(nil,at:t)
        precondition(lab.current == nil && lab.target(t) == nil)
        lab.frame(sample(i,1),at:t)
        precondition(lab.target(t) == nil)
        lab.buffer = (0..<8).map{(t-Double(7-$0)*0.07,sample($0 < 6 ? i:(i+1)%4,$0))}
        precondition(lab.target(t) == nil)
    }
    let wild:Vec = [0.2,0.15,0.2,0.15]+Array(repeating:0,count:80)
    precondition(lab.model?.read(wild)?.usable == false)
    precondition(lab.model?.read(Array(repeating:.nan,count:84)) == nil)
    lab.buffer = []
    let t = now()
    look(2,until:t-0.32)
    precondition(lab.target(t) == nil)
    print("PASS 4 stable targets, 4 dropouts, 4 shifts, stale and out-of-calibration samples")

    func beginTurn() {
        lab.stopVoice()
        lab.listening = true
        lab.listen(lab.voiceRun)
    }
    lab.edits = Edits()
    lab.history = []
    lab.buffer = []
    let speech = now()-1
    look(1,until:speech)
    look(3,until:now())
    precondition(lab.current == 3)
    lab.act(.bar,1)
    beginTurn()
    let size = CGSize(width:350,height:150)
    func drawn(_ i:Int) -> [UInt8] {
        let ctx = CGContext(data:nil,width:350,height:150,bitsPerComponent:8,bytesPerRow:352,
                            space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray:0,alpha:1)
        ctx.fill(CGRect(origin:.zero,size:size))
        switch Graph(i:i,edits:lab.edits).plot(in:size) {
        case .bars(let path):
            ctx.setFillColor(gray:1,alpha:1)
            ctx.addPath(path)
            ctx.fillPath()
        case .line(let path,_):
            ctx.setStrokeColor(gray:1,alpha:1)
            ctx.setLineWidth(3)
            ctx.addPath(path)
            ctx.strokePath()
        }
        return Array(UnsafeBufferPointer(start:ctx.data!.assumingMemoryBound(to:UInt8.self),count:352*150))
    }
    let before = (0..<4).map(drawn)
    let lateText = mic.transcript!, lateError = mic.end!
    mic.transcript?("把这个柱状图",speech,false)
    let earlyFinish = lab.pending
    mic.transcript?("把这个柱状图变成",speech,false)
    precondition(earlyFinish?.isCancelled == true)
    precondition(lab.edits.bars[1] && lab.history.count == 1)
    // Run the real main-queue timer, without launching NSApplication.
    RunLoop.current.run(until:Date(timeIntervalSinceNow:1.35))
    precondition(mic.finishes == 1 && lab.edits.bars[1] && lab.current == nil)
    lab.buffer = []
    mic.transcript?("把这个柱状图变成折线图",speech,true)
    precondition(lab.edits.bars == [false,false,false,false] && lab.edits.selected == 1)
    precondition(lab.history.count == 2 && lab.note.contains("B · 移动搜索 已切换为折线图"))
    let after = (0..<4).map(drawn)
    precondition((0..<4).filter { before[$0] != after[$0] } == [1])
    let barPixels = before[1].filter { $0 > 0 }.count
    let linePixels = after[1].filter { $0 > 0 }.count
    precondition(barPixels > linePixels && linePixels > 0)
    guard case .line(_,let points) = Graph(i:1,edits:lab.edits).plot(in:size),points.count == 7 else {
        preconditionFailure("Expected a seven-point line")
    }
    print("PASS offscreen paths, only B changed, bar/line pixel counts",barPixels,linePixels)
    lateText("切换",speech,true)
    lateError("语音已结束")
    precondition(lab.note.contains("折线图") && lab.listening && lab.history.count == 2)
    RunLoop.current.run(until:Date(timeIntervalSinceNow:0.45))
    precondition(mic.starts == 2)
    look(2,until:now())
    mic.transcript?("柱状图",nil,false)
    lab.buffer = []
    look(3,until:now())
    mic.transcript?("把折线图改成柱状图",nil,true)
    precondition(lab.edits.bars == [false,false,true,false] && lab.edits.selected == 2)
    beginTurn()
    mic.transcript?("柱状图",nil,true)
    precondition(lab.edits.bars == [false,false,true,true])
    let count = lab.history.count
    beginTurn()
    mic.transcript?("柱状图",nil,true)
    precondition(lab.note.contains("没有改动") && lab.history.count == count)
    // A complete partial requests finalization earlier. It cannot itself edit.
    beginTurn()
    let partialTime = now()
    mic.finishedAt = nil
    mic.transcript?(VoiceCheck.phrase,partialTime,false)
    RunLoop.current.run(until:Date(timeIntervalSinceNow:0.95))
    guard let finished = mic.finishedAt else {preconditionFailure("No audio finish")}
    precondition(finished-partialTime >= 0.49 && lab.history.count == count && lab.edits.bars[3])
    print("PASS complete partial to audio finish ms",(finished-partialTime)*1000,"no early edit")
    let clock = AudioTimeline()
    for k in 0..<25 {
        clock.observe(host:nil,received:10+Double(k)*0.02,duration:0.02,level:k < 7 ? 0.05:0.0001)
    }
    mic.quietDuration = clock.quietDuration(at:10.49)
    precondition((mic.quietDuration ?? 0) > 0.35 && clock.quietDuration(at:11) == nil)
    beginTurn()
    let late = now()
    mic.finishedAt = nil
    mic.transcript?(VoiceCheck.phrase,late,false)
    RunLoop.current.run(until:Date(timeIntervalSinceNow:0.30))
    guard let accelerated = mic.finishedAt else {preconditionFailure("Silence not credited")}
    precondition(accelerated-late >= 0.075 && lab.history.count == count)
    print("PASS 360 ms prior silence, complete partial to audio finish ms",(accelerated-late)*1000)
    beginTurn()
    mic.finishedAt = nil
    mic.transcript?(VoiceCheck.phrase,now(),false)
    clock.observe(host:nil,received:10.50,duration:0.02,level:0.02)
    mic.quietDuration = clock.quietDuration(at:10.51)
    precondition(mic.quietDuration == 0)
    RunLoop.current.run(until:Date(timeIntervalSinceNow:0.17))
    precondition(mic.finishedAt == nil)
    mic.transcript?("把这个柱状图变成折线图还是",now(),false)
    RunLoop.current.run(until:Date(timeIntervalSinceNow:0.40))
    precondition(mic.finishedAt == nil && lab.history.count == count)
    mic.quietDuration = nil
    print("PASS resuming speech cancels early finish, new fragment cancels fallback")
    lab.buffer = []
    beginTurn()
    mic.transcript?("撤销",nil,true)
    precondition(lab.edits.bars == [false,false,true,false])
    print("PASS simulated speech: B bar -> line, shift to D, auto-restart, C line -> bar, no-op and undo")

    beginTurn()
    mic.transcript?("折线图",nil,false)
    look(2,until:now())
    mic.transcript?("折线图",nil,true)
    precondition(lab.note.contains("视线") && lab.edits.bars[2])
    beginTurn()
    mic.transcript?("折线图",now()-10,true)
    precondition(lab.note.contains("视线") && lab.edits.bars[2])
    beginTurn()
    mic.transcript?("这个",nil,true)
    precondition(lab.note.contains("未执行"))
    beginTurn()
    mic.transcript?("折线图",nil,false)
    let stopped = mic.transcript!
    mic.end?("识别中断")
    stopped("折线图",nil,true)
    precondition(!lab.listening && lab.note == "识别中断" && lab.edits.bars[2])
    beginTurn()
    mic.transcript?("折线图",nil,false)
    lab.pending?.perform()
    lab.pending?.perform()
    precondition(!lab.listening && lab.note.contains("未执行") && lab.edits.bars[2])
    beginTurn()
    mic.transcript?("折线图",nil,false)
    lab.stopVoice()
    mic.transcript?("折线图",nil,true)
    precondition(lab.edits.bars[2] && lab.pending == nil)
    print("PASS missing/expired target, unknown command, recognition failure, timeout, cancellation")

    // Exercise the actual default and all four charts. Inputs are fabricated gaze
    // features and recognition callbacks; the chart paths are rendered offscreen.
    precondition(lab.plan == TrackingPlan.recommended)
    let saved = lab.edits, savedHistory = lab.history
    let phrase = "把这个柱状图变成折线图"
    precondition(VoiceCheck.phrase == phrase)
    func nextTest() -> Int {
        lab.stageVoiceCheck()
        precondition(lab.edits.bars == [true,true,true,true] && lab.history.isEmpty)
        precondition(lab.current == nil && lab.target(now()) == nil)
        beginTurn()
        lab.started = now()-3
        return lab.voiceCheck!.target
    }
    func gaze(_ i:Int, at t:Double) {
        for k in 0..<8 {
            lab.receive(CameraFrame(plan:lab.plan,time:t-Double(7-k)*0.07,
                primary:EyeSample(row:sample(i,k),milliseconds:24),reference:nil))
        }
    }
    var seen = Set<Int>()
    for n in 1...4 {
        let expected = nextTest()
        precondition(seen.insert(expected).inserted)
        let before = (0..<4).map(drawn)
        let speech = now()-1
        gaze(expected,at:speech)
        // Simulate reading a different chart while the final text is in flight.
        gaze((expected+1)%4,at:now())
        let callback = mic.transcript!
        callback("把这个柱状图",speech,false)
        callback("把这个柱状图变成",speech,false)
        precondition(lab.edits.bars.allSatisfy { $0 } && lab.voiceCheck!.attempts.count == n-1)
        mic.speechEnd = now()-0.3
        if n == 1 {
            callback(phrase,speech,false)
            lab.pending?.perform()
            precondition(lab.edits.bars.allSatisfy { $0 })
        }
        callback(phrase,speech,true)
        precondition((lab.voiceCheck!.attempts.last?.editDelay ?? 0) >= 300)
        mic.speechEnd = nil
        callback(phrase,speech,true)
        let after = (0..<4).map(drawn)
        let changed = (0..<4).filter { before[$0] != after[$0] }
        precondition(changed == [expected])
        guard case .line(_,let points) = Graph(i:expected,edits:lab.edits).plot(in:size),
              points.count == 7 else {preconditionFailure("Expected a line")}
        precondition(lab.voiceCheck!.attempts.count == n && lab.voiceCheck!.attempts.last!.correct)
        precondition(lab.pending == nil && !lab.listening)
        print("PASS",lab.plan.primary,"target",letters[expected],"changed",changed.map {letters[$0]},"7-point line; other three images unchanged")
    }
    let check = lab.voiceCheck!
    for i in labels.indices {
        precondition(check.silentControl.contains(letters[i]+" 2/2"))
    }
    precondition(check.attempts.allSatisfy { $0.evidence?.before.index == $0.expected })
    precondition(check.report(points:lab.plan.primary).contains("原判"))
    precondition(check.report(points:lab.plan.primary).contains("说完到请求确认"))
    precondition(check.report(points:lab.plan.primary).contains("系统主动确认"))
    precondition(check.report(points:lab.plan.primary).contains("1.6 对照"))
    precondition(check.complete && check.summary.contains("改对 4/4"))
    precondition(!check.report(points:lab.plan.primary).contains(phrase) && check.phraseScore == "整句一致 4/4")
    lab.exitVoiceCheck()
    precondition(lab.edits.bars == saved.bars && lab.edits.selected == saved.selected)
    precondition(lab.history.map(\.bars) == savedHistory.map(\.bars) && lab.words.isEmpty)

    // The prompt must never substitute for the user's gaze.
    let wrong = (nextTest()+1)%4
    gaze(wrong,at:now())
    mic.transcript?(phrase,nil,true)
    precondition(lab.voiceCheck!.attempts.last!.changed == [wrong] && !lab.voiceCheck!.attempts.last!.correct)
    _ = nextTest()
    mic.transcript?(phrase,nil,true)
    precondition(lab.voiceCheck!.attempts.last!.picked == nil && lab.edits.bars.allSatisfy { $0 })
    let valid = nextTest()
    gaze(valid,at:now())
    mic.transcript?("把这个柱状图变成",nil,true)
    precondition(lab.voiceCheck!.attempts.last!.intent == nil && lab.edits.bars.allSatisfy { $0 })
    _ = nextTest()
    mic.transcript?("把这个柱状图",nil,false)
    lab.pending?.perform()
    lab.pending?.perform()
    precondition(lab.voiceCheck!.attempts.last!.failedAudio)
    precondition(lab.voiceCheck!.summary == "改对 0/4   改动不符 1   未改 3")
    lab.exitVoiceCheck()
    _ = nextTest()
    let cancelled = mic.transcript!
    lab.exitVoiceCheck()
    cancelled(phrase,nil,true)
    precondition(lab.voiceCheck == nil && lab.edits.bars == saved.bars && !lab.listening)
    let short = nextTest()
    gaze(short,at:now())
    mic.transcript?("折线图",nil,true)
    precondition(lab.voiceCheck!.attempts.last!.correct && !lab.voiceCheck!.attempts.last!.exactPhrase)
    let spaced = nextTest()
    gaze(spaced,at:now())
    mic.transcript?("把这个柱状图，变成 折线图。",nil,true)
    precondition(lab.voiceCheck!.attempts.last!.correct && lab.voiceCheck!.attempts.last!.exactPhrase)
    precondition(lab.voiceCheck!.phraseScore == "整句一致 1/2")
    lab.exitVoiceCheck()
    print("PASS guided voice check: wrong gaze, missing gaze, incomplete command, timeout, cancellation and restore")
    lab.prepare(true)
    for _ in 0..<8 {
        let i = (lab.cue!+1)%4
        lab.started = now()-2
        lab.buffer = (0..<8).map{(now()-Double(8-$0)*0.08,sample(i,$0))}
        lab.frame(sample(i,9))
    }
    precondition(lab.hits == 0 && lab.missed == 0)
    lab.prepare(true)
    for _ in 0..<8 {lab.started = now()-2;lab.frame(nil)}
    precondition(lab.hits == 0 && lab.missed == 8)
    lab.stop();precondition(lab.model == nil && lab.buffer.count == 0)
    print("PASS classification, incorrect targets, missing signal, intent parsing, comparison, undo")
}
#endif
