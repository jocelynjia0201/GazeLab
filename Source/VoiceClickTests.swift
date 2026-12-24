#if WINDOWTEST
import Cocoa

func greenBounds(_ image:CGImage)->CGRect? {
    greenBoundsForColor(image,purple:false)
}
func greenBoundsForColor(_ image:CGImage?,purple:Bool)->CGRect? {
    guard let image else {return nil}
    let w = image.width,h = image.height
    var pixels = [UInt8](repeating:0,count:w*h*4)
    return pixels.withUnsafeMutableBytes { bytes -> CGRect? in
        guard let context = CGContext(data:bytes.baseAddress,width:w,height:h,bitsPerComponent:8,
             bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
             else {return nil}
        context.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        var x0 = w,x1 = 0,y0 = h,y1 = 0
        for i in stride(from:0,to:bytes.count,by:4) where bytes[i+3]>180 {
            let match = purple ? (bytes[i]>85 && bytes[i+1]<100 && bytes[i+2]>180) :
                (bytes[i+1]>130 && Int(bytes[i+1]) > Int(bytes[i])+55 && Int(bytes[i+1]) > Int(bytes[i+2])+45)
            guard match else {continue}
            let x = i/4%w,y = i/4/w
            x0 = min(x,x0);x1 = max(x,x1);y0 = min(y,y0);y1 = max(y,y1)
        }
        guard x1>x0,y1>y0 else {return nil}
        return CGRect(x:Double(x0)/Double(w),y:Double(y0)/Double(h),
                      width:Double(x1+1-x0)/Double(w),height:Double(y1+1-y0)/Double(h))
    }
}

@MainActor
extension Delegate {
    func exerciseVoiceClick() async {
        let system = desktop.testSystem,speech = desktop.testMic
        let rows = system.sessionSelections,writes = system.cursorWrites
        if system.table.superview == nil {system.installAdjacent()}
        system.supportsControls = false
        let starts = speech.starts
        lab.openDesktop?(.voiceClick)
        guard !desktop.active && speech.starts == starts && lab.note.contains("辅助功能") else {exit(54)}
        system.supportsControls = true
        lab.openDesktop?(.voiceClick)
        func check(_ ok:Bool,_ message:String) {
            guard ok else {print("FAIL voice click",message,desktop.testMessage,desktop.testBox as Any);exit(53)}
        }
        func wait(_ ms:Int) async {try? await Task.sleep(for:.milliseconds(ms))}
        func look(_ x:Double,_ y:Double,_ n:Int = 17) async {
            for _ in 0..<n {
                desktop.feed(CGPoint(x:x,y:y),until:now(),frames:1)
                await wait(34)
            }
        }
        func say(_ t:Double?,_ text:String = "点这儿") {
            check(speech.listening,"recognizer available")
            let send = speech.transcript
            send?(text,t,true)
            send?(text,t,true)
        }
        check(desktop.active && speech.listening,"mode ready")
        await look(0.2,0.15)
        check(desktop.testBox == nil && desktop.testPreview != nil,"blank area stays a ring")
        await look(0.16,0.29,24)
        check(desktop.testGreen && system.table.selectedRow == -1,"no selection from gaze")
        let original = desktop.testBox
        for i in 0..<16 {
            await look(0.16+0.008*sin(Double(i)),0.29+0.005*cos(Double(i)),1)
            check(desktop.testGreen && desktop.testBox == original,"stable box through small jitter")
        }
        print("PASS 16 jitter frames retained identical outline, zero selections from gaze")
        guard let box = desktop.testBox,let image = desktop.renderTestOverlay(),
              let painted = greenBounds(image) else {print("FAIL no green pixels");exit(55)}
        check(abs(painted.minX-box.minX)<0.005 && abs(painted.minY-box.minY)<0.005 &&
              abs(painted.maxY-box.maxY)<0.005 && abs(painted.maxX-box.maxX)<0.005,"box matches row")
        print("PASS local rendered green outline matches first table row",painted)
        await look(0.16,0.37,24)
        // Allow the real window loop to catch up under load. Still require
        // a confirmed second row and never change production dwell time.
        for _ in 0..<10 where !desktop.testGreen {await look(0.16,0.37,1)}
        check(desktop.testGreen && desktop.testBox!.minY >= box.maxY-0.002,"second row replaces first")
        say(now()-0.05)
        check(system.table.selectedRow == 1 && system.table.numberOfSelectedRows == 1,"only second row selected")
        await wait(1140)
        await look(0.74,0.75,24)
        check(desktop.testGreen && desktop.testBox != nil,"first row framed")
        let oldStart = now()
        speech.transcript?("点这儿",oldStart,false)
        check(system.sessionSelections == rows,"no partial execution")
        await look(0.74,0.85,24)
        check(desktop.testGreen && desktop.testBox!.midY > 0.8,"neighbor framed")
        say(oldStart)
        check(system.otherClicks == 0 && system.sessionSelections == rows,"switched during speech")
        await wait(1140)
        for i in 0..<20 {await look(0.74,i%2 == 0 ? 0.78:0.835,1)}
        check(!desktop.testGreen,"edge crossing must disarm")
        say(now()-0.1)
        check(system.otherClicks == 0 && system.sessionSelections == rows,"no ambiguous click")
        await wait(1140)
        await look(0.74,0.75)
        check(desktop.testGreen,"stable row")
        system.changedBeforePress = true
        say(now()-0.04)
        system.changedBeforePress = false
        check(system.sessionSelections == rows,"reused cell")
        await wait(1140)
        await look(0.74,0.75)
        system.delayCheck = true
        say(now()-0.04)
        await look(0.74,0.75,9)
        check(system.sessionSelections == rows && desktop.testMessage.contains("超时"),"discard late reply")
        system.delayCheck = false
        print("PASS no click on late target verification")
        await wait(1140)
        await look(0.74,0.75)
        say(now()-0.05)
        check(system.sessionSelections == rows+1 && system.otherClicks == 0,"one row press")
        await wait(1140)
        await look(0.74,0.85)
        say(now()-0.05)
        check(system.sessionSelections == rows+1 && system.otherClicks == 1,"only text button")
        print("PASS voice: blank ring, adjacent frames, look-away, edge rejection, changed identity, second table row only, button once, text button once")
        await wait(1140)
        await look(0.5,0.5)
        check(desktop.testGreen,"field ready")
        desktop.testPose.center.x += 32
        await look(0.5,0.5,2)
        check(!desktop.testGreen && desktop.testBox == nil && desktop.testMessage.contains("校准"),"head moved")
        say(now()-0.12)
        check(!system.hasInsertionFocus,"no focus on head displacement")
        desktop.testPose.center.x -= 32
        await wait(1140)
        await look(0.5,0.5)
        let t = now()
        speech.transcript?("点这",t,false)
        await look(0.5,0.5,9)
        check(!system.hasInsertionFocus,"wait for final")
#if !CONTROLTEST
        system.delayedCaret = true
#endif
        say(t)
#if !CONTROLTEST
        await wait(165)
        check(system.focusRequests == 1,"late focus readback, no second press")
#endif
        check(system.hasInsertionFocus && desktop.testMessage.contains("光标"),"focus verified")
        check(system.editor.string.isEmpty,"GazeLab never types")
        let previous = speech.transcript, startsBeforeHandoff = speech.starts
        await look(0.74,0.85,16)
        previous?("点这儿",now()-0.1,true)
        check(desktop.inputPaused && !speech.listening && speech.starts == startsBeforeHandoff &&
              desktop.testBox == nil && system.otherClicks == 1 && system.hasInsertionFocus,"handoff disarms")
        system.editor.insertText("模拟输入",replacementRange:system.editor.selectedRange())
        check(system.editor.string == "模拟输入" && system.editor.selectedRange().location == 4,"fixture insertion at caret")
        check(system.cursorWrites == writes,"no pointer events")
        desktop.resumeClick()
        desktop.resumeClick()
        check(!desktop.inputPaused && speech.listening && speech.starts == startsBeforeHandoff+1 &&
              !desktop.testGreen,"resume once without old target")
        await look(0.74,0.75,22)
        check(desktop.testGreen && system.sessionSelections == rows+1,"fresh dwell after resume")
        print("PASS input handoff: microphone paused, late speech ignored, focus retained, explicit resume")
        desktop.end()
        system.supportsControls = false
        print("PASS voice: head movement disarms, return and reacquire, native input focus, empty until fixture input, caret 4")
    }
}
#endif
