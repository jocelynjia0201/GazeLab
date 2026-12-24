#if CONTROLTEST
import Cocoa
import AVFoundation
import ScreenCaptureKit
import CryptoKit
@MainActor extension Delegate {
    func captureGreen() async throws -> CGRect? {
        guard let panel = desktop.testPanel else {return nil}
        let content = try await SCShareableContent.currentProcess
        guard let own = content.windows.first(where: {
            $0.owningApplication?.processID == getpid() && $0.windowID == CGWindowID(panel.windowNumber)
        }) else {return nil}
        let filter = SCContentFilter(desktopIndependentWindow:own)
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.width = Int(own.frame.width)
        config.height = Int(own.frame.height)
        for _ in 0..<3 {
            do {
                if let box = greenBounds(try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)) {return box}
            } catch where (error as NSError).code == -3811 {}
            try await Task.sleep(for:.milliseconds(150))
        }
        return nil
    }
    @available(macOS 26.0,*)
    func replayClick(_ audio:URL,_ zh:Locale) async throws -> Bool {
        func pause(_ n:Int) async {try? await Task.sleep(for:.milliseconds(n))}
        let stream = LocalCommandSpeech(zh)
        desktop.injectLocalAudio(stream)
        let file = try AVAudioFile(forReading:audio)
        var final = false
        let send = desktop.testMic.transcript
        try await stream.start(format:file.processingFormat,output:{ text,t,done in
            if done {print("local click phrase",ControlSelection.isClick(text),t != nil);final = true}
            send?(text,t,done)
        },failed:{print("FAIL local audio");exit(92)})
        let start = now()
        while file.framePosition < file.length && !final && !stream.closed {
            let when = start+Double(file.framePosition)/file.processingFormat.sampleRate
            if when > now() {await pause(Int((when-now())*1000))}
            guard !final && !stream.closed else {break}
            let b = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:1024)!
            try file.read(into:b)
            guard stream.append(b,at:when) else {return false}
        }
        if !final && !stream.closed {try await stream.finish()}
        for _ in 0..<60 where !final {await pause(30)}
        await pause(230)
        stream.cancel()
        return final
    }
#if !CHATCHECK
    func runControlTest() async {
        guard #available(macOS 26.0,*),VoiceAccess.allows(VoiceAccess.fixtureID),let zh = await LocalCommandSpeech.installed() else {
            print("SKIP no existing access or local model");exit(77)
        }
#if SIGNEDCONTROLTEST
        // Launch as a separate Mac app, with its own privacy identity. Only
        // the verified local fixture can be started or receive actions.
        let root = Bundle.main.bundleURL.deletingLastPathComponent()
        let target = root.appendingPathComponent("GazeLab-Target.app")
        let audio = root.appendingPathComponent(".build/integration/phrase.caf")
        let id = VoiceAccess.fixtureID
        guard let bundle = Bundle(url:target),bundle.bundleIdentifier == id,
              let binary = bundle.executableURL,let bytes = try? Data(contentsOf:binary),
              SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined() == expectedFixtureDigest,
              NSRunningApplication.runningApplications(withBundleIdentifier:id).isEmpty,
              FileManager.default.fileExists(atPath:audio.path) else {print("SKIP fixture unavailable");exit(77)}
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let commands = folder.appendingPathComponent("commands")
        let results = folder.appendingPathComponent("results")
        guard (try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,
                attributes:[.posixPermissions:0o700])) != nil,
              mkfifo(commands.path,0o600) == 0,let input = try? FileHandle(forUpdating:commands) else {exit(77)}
        let child = Process()
        child.executableURL = URL(fileURLWithPath:"/usr/bin/open")
        child.arguments = ["-n","-W","--stdin",commands.path,"--stdout",results.path,target.path]
        func command(_ s:String) {try? input.write(contentsOf:Data((s+"\n").utf8))}
        func readback()->String {(try? String(contentsOf:results,encoding:.utf8)) ?? ""}
        func stop(_ n:Int32) -> Never {
            command("stop")
            try? input.close()
            try? FileManager.default.removeItem(at:folder)
            exit(n)
        }
#else
        guard CommandLine.arguments.count == 3 else {exit(64)}
        let audio = URL(fileURLWithPath:CommandLine.arguments[2])
        let child = Process(), pipe = Pipe(),input = Pipe()
        child.executableURL = URL(fileURLWithPath:CommandLine.arguments[1])
        child.standardOutput = pipe;child.standardInput = input
        func command(_ s:String) {
            if child.isRunning {try? input.fileHandleForWriting.write(contentsOf:Data((s+"\n").utf8))}
        }
        func stop(_ n:Int32) -> Never {command("stop");exit(n)}
#endif
        func check(_ ok:Bool,_ reason:String) {
            if !ok {print("FAIL",reason,desktop.testMessage);stop(91)}
        }
        func pause(_ n:Int) async {try? await Task.sleep(for:.milliseconds(n))}
        do {
            try child.run()
#if SIGNEDCONTROLTEST
            for _ in 0..<80 where child.isRunning && !readback().contains("\n") {await pause(50)}
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier:id)
            guard child.isRunning,apps.count == 1,let app = apps.first,app.bundleURL?.standardizedFileURL.path == target.standardizedFileURL.path,
                  app.executableURL?.path == binary.path else {print("SKIP test app unavailable or busy");stop(77)}
            let pid = app.processIdentifier
            print("scoped access",VoiceAccess.allows(pid:pid))
            let coords = readback().split(whereSeparator:{$0.isWhitespace}).compactMap{Double($0)}
#else
            let pid = child.processIdentifier
            let coords = String(decoding:pipe.fileHandleForReading.availableData,as:UTF8.self)
                .split(whereSeparator:{$0.isWhitespace}).compactMap{Double($0)}
#endif
            guard coords.count == 6 else {print("SKIP fixture not ready or user active");stop(77)}
            let io = desktop.testSystem
            io.testOwner = pid
            io.supportsControls = io.live.supportsControls
            for _ in 0..<10 where !io.live.isActive(io.testOwner) {await pause(40)}
            check(io.live.isActive(io.testOwner),"fixture not foreground")
            lab.openDesktop?(.voiceClick)
            let bounds = desktop.testBounds
            desktop.testPanel?.alphaValue = 1
            // Cross two real adjacent button regions. A real, independently
            // transcribed command must not activate either one during the sweep.
            for i in [2,0,4] {
                let p = CGPoint(x:coords[i],y:coords[i+1])
#if SIGNEDCONTROLTEST
                guard child.isRunning, io.live.isActive(pid), !app.isTerminated else {print("SKIP foreground changed");stop(77)}
#endif
                let look = CGPoint(x:(p.x-bounds.minX)/bounds.width,y:(p.y-bounds.minY)/bounds.height)
                io.expectedID = i == 2 ? "" : i == 0 ? "probe-0":"probe-field"
                let feed = Task { @MainActor in
                    var alt = false
                    while !Task.isCancelled {
                        alt.toggle()
                        let p = i == 2 && alt ? CGPoint(x:look.x,y:(coords[1]-bounds.minY)/bounds.height) : look
                        self.desktop.feed(p,until:now(),frames:1)
                        try? await Task.sleep(for:.milliseconds(32))
                    }
                }
                if i != 2 {
                    for _ in 0..<50 where !desktop.testGreen {await pause(35)}
                    await pause(90)
                    guard let box = desktop.testBox,desktop.testGreen,box.contains(look),
                          let actual = try await captureGreen() else {print("FAIL green",desktop.testMessage);stop(93)}
                    check(abs(actual.minY-box.minY)<0.004 && abs(actual.maxY-box.maxY)<0.004 &&
                          abs(actual.minX-box.minX)<0.004 && abs(actual.maxX-box.maxX)<0.004,"captured frame")
                    print("PASS captured green",io.expectedID,actual)
                } else {await pause(480);check(!desktop.testGreen,"adjacent sweep")}
                let final = try await replayClick(audio,zh)
                feed.cancel()
                print("result",desktop.testMessage)
                check(final && io.actionsSent == (i == 2 ? 0 : i == 0 ? 1:2),"one action")
                if i == 4 {check(desktop.testMessage.contains("已确认输入光标"),"OS caret")}
                if i != 4 {await pause(940)}
            }
            command("verify")
            await pause(130)
#if SIGNEDCONTROLTEST
            let answer = readback().split(separator:"\n").dropFirst().joined(separator:"\n")
#else
            let answer = String(decoding:pipe.fileHandleForReading.availableData,as:UTF8.self)
#endif
            print("child readback",answer)
            check(answer.contains("clicks 1 neighbor 0") && answer.contains("verified 1 0 true 0 key true"),"separate child verification")
            print("PASS cross application button and focused caret")
            desktop.end();stop(0)
        } catch {print("FAIL",error);stop(90)}
    }
#endif
}
#endif
