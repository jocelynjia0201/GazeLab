#if SELFTEST
import Foundation

@MainActor
func exerciseDesktopAndCharts(mic:VoiceInput) {
    func eye(_ p:CGPoint,_ k:Int) -> Vec {
        let x = (p.x-0.5)*0.16+0.0003*sin(Double(k))
        let y = (p.y-0.5)*0.12+0.0003*cos(Double(k))
        return [x,y,x,y]+Array(repeating:0,count:80)
    }
    let samples = ScreenMap.anchors.map { p in (0..<18).map { eye(p,$0) } }
    let map = ScreenMap(samples)!
    precondition(ScreenMap.anchors[0] == CGPoint(x:0.07,y:0.07))
    precondition(ScreenMap.anchors[2] == CGPoint(x:0.93,y:0.93))
    var anchorError = 0.0
    for (group,target) in zip(samples,ScreenMap.anchors) {
        let q = map.projected(robust(group))!
        anchorError = max(anchorError,hypot(q.x-target.x,q.y-target.y))
    }
    precondition(anchorError < 0.001)
    let training = ScreenMap.anchors.map { PoseAnchor(v:[$0.x,$0.y],y:$0.y) }
    let height = VerticalMap(training)!
    for item in training {precondition(abs(height.predict(item.v)!-item.y)<0.001)}
    // Weak, contradictory or collapsed measurements must not gain amplitude.
    for row in [[-0.5,0,0.5],[-1.0,0.2,0.8],[-0.96,-0.04,1.0],[0.0,0,0]] {
        precondition(ScreenMap.compensated([1],rows:row.map{[$0]},targets:[-1,0,1]) == [1])
    }
    print("PASS calibration: worst anchor error",anchorError,"both fits, no gain on unreliable axes")
    // Synthetic occlusion envelopes, not measurements of another app.
    let panels:[(CGFloat,CGFloat,CGFloat)] = [(1024,600,140),(1280,720,180),(1470,956,240),(1920,1080,260)]
    for (w,h,barHeight) in panels {
        let overlay = CGRect(x:w*0.2,y:0,width:w*0.6,height:barHeight)
        let old = CGPoint(x:w/2,y:h*0.10)
        precondition(overlay.contains(old))
        for cue in ScreenMap.full {
            let fullCue = CGRect(x:cue.x*w-29,y:cue.y*h-29,width:58,height:58)
            precondition(!fullCue.intersects(overlay))
            precondition(CGRect(x:0,y:0,width:w,height:h).contains(fullCue))
        }
    }
    precondition(ScreenMap.anchors[5] == CGPoint(x:0.5,y:0.30))
    for y in [0.1,0.3,0.5,0.9] {
        let point = CGPoint(x:0.5,y:y)
        let prediction = map.point(eye(point,21))!
        precondition(hypot(prediction.x-point.x,prediction.y-y)<0.025)
    }
    print("PASS calibration: old #6 covered, all 13 new cues clear four simulated bars, centre column fit")
    precondition(ScreenMap(Array(repeating:samples[0],count:9)) == nil)
    precondition(map.point(Array(repeating:Double.nan,count:84)) == nil)
    var worst = 0.0
    for x in 0...10 {
        for y in 0...10 {
            let point = CGPoint(x:Double(x)/10,y:Double(y)/10)
            let predicted = map.point(eye(point,21))!
            worst = max(worst,hypot(predicted.x-point.x,predicted.y-point.y))
        }
    }
    precondition(worst < 0.005)
    let rect = CGRect(x:-1680,y:-170,width:1680,height:1050)
    var trace = ScreenTrace(),control = DesktopControl()
    for k in 0...25 {
        let p = k < 13 ? CGPoint(x:0.83,y:0.71) : CGPoint(x:0.08,y:0.06)
        trace.append(map.point(eye(p,k)),at:20+Double(k)*0.04)
    }
    let spoken = trace.aim(at:20.48)!
    precondition(trace.aim(at:20.55) == nil && trace.aim(at:22) == nil)
    precondition(spoken.point.x > 0.8 && trace.aim(at:21)!.point.x < 0.12)
    func apply(_ text:String,_ aim:Aim? = nil)->DesktopControl.Decision {
        control.apply(DesktopCommand.read(text)!,look:aim,aspect:1.6)
    }
    guard case .needsLock = apply("鼠标过来",spoken),case .locked = apply("锁定这里。",spoken),
          case .perform(.pointer) = apply("移动鼠标",trace.aim(at:21)) else {preconditionFailure()}
    let first = control.locked!.position(in:rect)
    precondition(first.x > rect.midX && first.y > rect.midY)
    _ = apply("向左");_ = apply("缩小范围")
    precondition(control.locked!.position(in:rect).x < first.x && control.locked!.radius < spoken.radius)
    for _ in 0..<70 {_ = apply("向右");_ = apply("向下")}
    precondition(rect.contains(control.locked!.position(in:rect)))
    guard case .missed = apply("锁定这里"),case .needsLock = apply("窗口靠右") else {preconditionFailure()}
    guard case .locked = apply("锁定鼠标",spoken),
          case .perform(.activate) = apply("切换应用"),
          case .follow = apply("跟随视线"),
          case .needsLock = apply("切换应用"),case .stop = apply("结束注视") else {preconditionFailure()}
    for invalid in ["不要切换应用","向左然后向右","窗口靠","删除","点击这里"] {precondition(DesktopCommand.read(invalid) == nil)}
    let left = WindowTarget.layout(.tileLeft,inside:rect)!, right = WindowTarget.layout(.tileRight,inside:rect)!
    precondition(left.maxX == right.minX && left.union(right) == rect)
    print("PASS screen: 121 synthetic coordinates, worst normalized error",worst,"lock, shift, negative origin, layout, reject stale/ambiguous")

    let lab = Lab(mic:mic)
    func say(_ phrase:String) {
        if !lab.listening {lab.listening = true}
        lab.listen(lab.voiceRun)
        mic.transcript?(phrase,nil,true)
    }
    precondition(lab.edits.bars == [true,true,true,true])
    for (i,name) in ["左上","右上","左下","右下"].enumerated() {
        say("把"+name+"的柱状图变成折线图")
        precondition(lab.edits.bars.indices.filter{!lab.edits.bars[$0]} == [i])
        say("撤销")
    }
    say("把左上和右下改成折线图")
    precondition(lab.edits.bars.allSatisfy{$0})
    say(VoiceCheck.phrase)
    precondition(lab.awaitingChart == .line)
    say("右下")
    precondition(lab.edits.bars == [true,true,true,false])
    lab.stop()
    precondition(lab.edits.bars == [true,true,true,false] && lab.awaitingChart == nil)
    lab.chooseChart(3)
    precondition(lab.edits.bars.allSatisfy{$0})
    lab.prepare(false)
    for _ in 0..<12 {
        let i = lab.cue!
        let p = CGPoint(x:i%2 == 0 ? 0.2:0.8,y:i<2 ? 0.2:0.8)
        let base = now()-2
        lab.started = base
        for k in 0...10 {
            let wrong = lab.step >= 8 && i == 0
            lab.frame(eye(wrong ? CGPoint(x:0.8,y:0.2):p,k),at:base+0.8+Double(k)*0.11)
        }
    }
    precondition(lab.mode == .live && lab.trials.isEmpty && lab.needsPosition(0))
    lab.started = now()-1
    let t = now()
    for k in 0...10 {lab.frame(lab.model!.centers[0],at:t-Double(10-k)*0.04)}
    precondition(lab.target(t) == 0)
    say(VoiceCheck.phrase)
    precondition(lab.edits.bars.allSatisfy{$0} && lab.awaitingChart == .line)
    say("右下")
    precondition(lab.edits.bars == [true,true,true,false])
    lab.stop()
    print("PASS four spoken locations, no camera, undo, ambiguous command, unreliable A blocked, follow-up D only")
}
#endif
