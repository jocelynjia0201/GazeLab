#if SELFTEST
import Cocoa

func exerciseSelection() {
    let box = CGRect(x:120,y:80,width:132,height:36)
    let a = ControlTarget(owner:1,object:NSObject(),kind:.button,rect:box)
    let b = ControlTarget(owner:1,object:NSObject(),kind:.row,rect:box.offsetBy(dx:0,dy:36))
    var s = ControlSelection()
    let p = CGPoint(x:165,y:97)
    let cluster = [p,CGPoint(x:164,y:100),p,p,p,p]
    var row = a
    row.outlineOnly = true
    let jitter = [98,99,76,102,120,96,97].map{CGPoint(x:165,y:$0)}
    precondition(!ControlSelection.supportsReference(box,point:p,samples:jitter))
    precondition(ControlSelection.supportsMark(row,point:p,samples:jitter))
    precondition(!ControlSelection.supportsMark(a,point:p,samples:jitter))
    for values in [[98,130,98,130,98,130,98],[98,98,98,98,98,130,130]] {
        let split = values.map{CGPoint(x:165,y:$0)}
        precondition(!ControlSelection.supportsMark(row,point:p,samples:split))
    }
    for i in 0...5 {s.observe(row,point:p,samples:cluster,at:Double(i)/10)}
    precondition(s.confirmed(at:0.52) == nil)
    for i in 0...5 {s.observe(row,point:p,samples:cluster,at:1+Double(i)/10,passive:true)}
    precondition(s.confirmed(at:1.52) == row && row != a)
    precondition(s.consume(onset:1.3,at:1.52,current:row) == nil)
    print("PASS outline-only sidebar row visible without granting a click")
    var fixation = SidebarFixation()
    for i in 0..<25 {
        fixation.add(CGPoint(x:165,y:98+[0,-26,0,26,0][i%5]),at:Double(i)/30)
    }
    precondition(fixation.estimate(at:0.85)?.count == 3 && fixation.supports(box))
    precondition(!fixation.supports(b.rect) && fixation.estimate(at:1.1) == nil)
    fixation.add(CGPoint(x:165,y:134),at:0.87)
    fixation.add(CGPoint(x:165,y:134),at:0.9)
    precondition(!fixation.supports(box))
    fixation.add(nil,at:0.92)
    precondition(fixation.estimate(at:0.93) == nil)
    for i in 0..<25 {fixation.add(CGPoint(x:165,y:i%2 == 0 ? 98:134),at:1+Double(i)/30)}
    precondition(!fixation.supports(box) && !fixation.supports(b.rect))
    print("PASS passive row jitter, two-frame departure, blink, split and expiry")
    func observe(_ hit:ControlTarget?,_ time:Double) {
        s.observe(hit,point:p,samples:cluster,at:time)
    }
    for i in 0...20 {
        let t = 5+Double(i)/10
        let y = CGFloat(i%2 == 0 ? 113:119)
        let sample = CGPoint(x:p.x,y:y)
        s.observe(i%2 == 0 ? a:b,point:sample,samples:[p,sample,sample,CGPoint(x:166,y:122)],at:t)
        precondition(s.confirmed(at:t) == nil)
    }
    for i in 0...5 {observe(a,8+Double(i)/10)}
    precondition(s.confirmed(at:8.52) == a)
    precondition(s.consume(onset:8.3,at:8.52,current:b) == nil)
    for i in 0...5 {observe(a,9+Double(i)/10)}
    var recycled = a;recycled.revision = 1
    precondition(s.consume(onset:9.3,at:9.52,current:recycled) == nil)
    for i in 0...5 {observe(a,10+Double(i)/10)}
    precondition(s.consume(onset:10.1,at:10.51,current:a) == nil)
    for i in 0...5 {observe(a,11+Double(i)/10)}
    precondition(s.consume(onset:nil,at:11.51,current:a) == nil)
    for i in 0...5 {observe(a,12+Double(i)/10)}
    precondition(s.consume(onset:12.3,at:12.7,current:a) == nil)
    for i in 0...5 {observe(a,13+Double(i)/10)}
    precondition(s.consume(onset:13.3,at:13.54,current:a) == a)
    precondition(s.consume(onset:13.3,at:13.55,current:a) == nil)
    for text in ["点这儿。","点击这里","点 这 儿"] {precondition(ControlSelection.isClick(text))}
    for text in ["不要点这儿","点这儿？","点这儿然后发送","我说点这儿","点这","点这儿点这儿"] {
        precondition(!ControlSelection.isClick(text))
    }
    print("PASS selection: 21 edge conflicts, replaced/reused item, premature, missing and stale onset, exact command, single consumption")
}
#endif

#if SELFTEST
func exerciseSpokenReference() {
    typealias Part = ReferenceWord.Part
    let start = Part(text:"帮我看下",start:0.2,duration:0.7)
    let word = Part(text:"这",start:1,duration:0.18)
    let suffix = Part(text:"个。",start:1.18,duration:0.12)
    precondition(ReferenceWord.offset(in:[start,word,suffix]) == 1)
    precondition(ReferenceWord.offset(in:[Part(text:"点 这里！",start:1,duration:0.6)]) == 1.2)
    for parts in [[start],[word],[word,suffix,word,suffix],[Part(text:"这里",start:nil,duration:nil)],
                  [Part(text:"这里",start:0,duration:3)]] {
        precondition(ReferenceWord.offset(in:parts) == nil)
    }
    let window = WindowTarget(pid:2,id:7,frame:CGRect(x:0,y:0,width:900,height:700))
    func row(_ y:CGFloat)->SpokenReference.Target {
        let box = CGRect(x:60,y:y,width:120,height:30)
        let control = ControlTarget(owner:2,object:NSObject(),kind:.row,rect:box)
        return .init(mark:.control(box),window:window,point:CGPoint(x:100,y:y+12),control:control)
    }
    let a = row(100),b = row(130)
    var history = SpokenReference()
    history.record(a,at:0.88);history.record(a,at:0.96)
    history.record(nil,at:1.01)
    history.record(b,at:1.38);history.record(b,at:1.46)
    var projected = history
    precondition(projected.resolve(word:1,at:1.85)?.target == a)
    precondition(projected.resolve(word:1,at:1.86) == nil)
    for t in [0.93,1.02,1.4,1.65,2.1,Double.nan] {
        var copy = history
        precondition(copy.resolve(word:t,at:1.95) == nil)
    }
    precondition(history.resolve(word:1,at:2.61) == nil)
    precondition(history.resolve(word:1.5,at:2.62)?.target == b)
    var conflict = SpokenReference()
    conflict.record(a,at:0.9);conflict.record(b,at:0.98)
    precondition(conflict.resolve(word:1,at:1.5) == nil)
    print("PASS speech: word rather than sentence time, delayed result after gaze departure, reset, duplicate, ambiguity and timeout")
    var area = AreaDwell()
    let wobble = [-42,20,42,0,-20,60].map {CGPoint(x:200+$0,y:310)}
    let aim = CGPoint(x:200,y:310)
    var ring:GazeReference?
    for i in 0...8 {ring = area.observe(aim,samples:wobble,height:1000,at:Double(i)/15)}
    precondition(ring == .area(aim,52))
    precondition(area.observe(aim,samples:wobble+[.zero],height:1000,at:0.60) == nil)
    print("PASS reading area: bounded wobble accepted, large jump disarms")
}
#endif
