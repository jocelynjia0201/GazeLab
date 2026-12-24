import AVFoundation
import Speech
import ApplicationServices
import AppKit

enum VoiceAccess {
    // SDK 26 has no declaration for this public macOS 27.3 constant. Use
    // the runtime symbol when present. Never pass the all-apps wildcard.
    static let targetKey:String? = {
        guard #available(macOS 27.3,*),
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern:-2),"kAXTrustedCheckOptionTargetBundleIdentifier")
        else {return nil}
        return symbol.assumingMemoryBound(to:CFString.self).pointee as String
    }()
    static var scoped:Bool {
        if #available(macOS 27.3,*) {return true}
        return false
    }
    static func allows(_ identifier:String?,prompt:Bool = false)->Bool {
        guard scoped else {return AXIsProcessTrusted()}
        guard let key = targetKey,let identifier,!identifier.isEmpty,!identifier.contains("*"),
              identifier != Bundle.main.bundleIdentifier else {return false}
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key:identifier,promptKey:prompt] as CFDictionary)
    }
    static let fixtureID = "local.gazelab.testcontrols"
    @MainActor static func allows(pid:pid_t)->Bool {
        guard pid > 0,pid != getpid(),let running = NSRunningApplication(processIdentifier:pid),
              !running.isTerminated else {return false}
        return allows(running.bundleIdentifier)
    }

    // Explicit setup only. Never start capture, change settings or prompt for
    // Speech Recognition, Input Monitoring or Screen Recording from here.
    @MainActor static func requestSetup() async {
        for type:AVMediaType in [.video,.audio] {
            if AVCaptureDevice.authorizationStatus(for:type) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for:type)
            }
        }
        if !scoped && !AXIsProcessTrusted() {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key:true] as CFDictionary)
        }
    }

    private static func state(_ status:AVAuthorizationStatus)->String {
        switch status {
        case .authorized:return "已允许"
        case .notDetermined:return "尚未决定"
        case .restricted:return "受限制"
        case .denied:return "已拒绝"
        @unknown default:return "未知"
        }
    }
    private static func items(local:Bool)->[(String,String)] {
        var statuses = [("相机",state(AVCaptureDevice.authorizationStatus(for:.video))),
                        ("麦克风",state(AVCaptureDevice.authorizationStatus(for:.audio)))]
        if !scoped {statuses.append(("辅助功能",AXIsProcessTrusted() ? "已允许":"未获信任"))}
        else if targetKey == nil {statuses.append(("按 App 授权","不可用"))}
        if !local {
            let speech:String
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized:speech = "已允许"
            case .notDetermined:speech = "尚未决定"
            case .restricted:speech = "受限制"
            case .denied:speech = "已拒绝"
            @unknown default:speech = "未知"
            }
            statuses.append(("语音识别",speech))
        }
        return statuses
    }
    static func missing(local:Bool)->String? {
        let missing = items(local:local).filter{$0.1 != "已允许"}.map{$0.0+$0.1}
        return missing.isEmpty ? nil : missing.joined(separator:"、")
    }
    static func issue(local:Bool)->String? {
        missing(local:local).map {"未启动点选，"+$0+"。请从「其他模式」菜单选择「设置点选权限」。"}
    }
    static func report(local:Bool)->String {
        items(local:local).map{$0.0+$0.1}.joined(separator:"、") +
        (scoped ? "。逐个 App 核对，测试窗口" + (allows(fixtureID) ? "已允许":"未确认") + "、ChatGPT " + (allows("com.openai.codex") ? "已允许":"未确认") : "") +
        (local ? "。已装本机普通话，点选无需旧版语音识别授权。" : "。使用原语音识别。")
    }
}
