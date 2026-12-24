#if DEVICECHECK
import Cocoa
import AVFoundation

// Only compiled during local hardware checks. Explicit invocation, no audio,
// image or recognized text output and no connection to a desktop command.
@MainActor extension Delegate {
    // One real camera session, started explicitly. Do not open the microphone,
    // operate the sidebar, or start screen sharing from this diagnostic.
    func checkLiveSidebar() async {
        guard AVCaptureDevice.authorizationStatus(for:.video) == .authorized else {
            print("SKIP camera permission");fflush(stdout);return
        }
        for _ in 0..<40 {
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.openai.codex" {break}
            try? await Task.sleep(for:.milliseconds(200))
        }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier == "com.openai.codex",
              app.bundleURL?.path == "/Applications/ChatGPT.app" else {
            print("SKIP foreground");fflush(stdout);return
        }
        print("scoped",VoiceAccess.allows(app.bundleIdentifier));fflush(stdout)
        lab.openDesktop?(.reference)
        defer {desktop.stop("",show:false)}
        let end = now()+90
        var counts = [String:Int]()
        var last = "",since = now(),longest = 0.0
        var next = now()
        while desktop.active && now() < end {
            let state = desktop.sidebarCheckState
            if state != last {since = now();last = state}
            if state == "lower-of-two" {longest = max(longest,now()-since)}
            counts[state,default:0] += 1
            if now() >= next {
                print("state",state,"samples",counts,"longest lower ms",Int(longest*1000));fflush(stdout)
                next = now()+2
            }
            try? await Task.sleep(for:.milliseconds(100))
        }
        print("end",counts,"longest lower ms",Int(longest*1000));fflush(stdout)
    }

    func checkLiveInput() async {
        guard #available(macOS 26.0,*),let locale = await LocalCommandSpeech.installed(),
              AVCaptureDevice.authorizationStatus(for:.video) == .authorized,
              AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else {
            print("SKIP missing permission or model");return
        }
        let mic = LocalCommandSpeech(locale),camera = Camera()
        var audioError = false,frames = 0,eyes = 0
        var cameraError:String?,first:Double?
        let plan = TrackingPlan.recommended
        defer {mic.cancel();camera.stop()}
        do {
            try await mic.startMicrophone(output:{_,_,_ in},failed:{audioError = true})
        } catch {print("FAIL microphone startup");return}
        let began = now()
        camera.start(plan) { frame,message in
            if let frame {
                if first == nil {first = now()}
                frames += 1
                if frame.primary.row != nil && frame.primary.pose != nil {eyes += 1}
            } else {cameraError = message}
        }
        for _ in 0..<80 {
            if cameraError != nil || frames >= 40 {break}
            try? await Task.sleep(for:.milliseconds(100))
        }
        print("camera",cameraError ?? "no error","first ms",first.map{Int(($0-began)*1000)} ?? -1)
        print("device check",plan.rawValue,"processed",frames,"both eyes",eyes,
              "microphone input",mic.receivedAudio,"recognizer error",audioError,"AX",AXIsProcessTrusted())
    }
}
#endif
