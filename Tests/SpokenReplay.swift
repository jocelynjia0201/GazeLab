// Run with a generated fixture only. No microphone, camera, app or network.
import AVFoundation

func now()->Double {ProcessInfo.processInfo.systemUptime}

@main struct SpokenReplay {
    @MainActor static func main() async throws {
        guard #available(macOS 26.0,*),let zh = await LocalCommandSpeech.installed() else {
            print("SKIP local recognizer unavailable");exit(77)
        }
        let file = try AVAudioFile(forReading:URL(fileURLWithPath:CommandLine.arguments[1]))
        let rate = file.processingFormat.sampleRate
        var times = [Double]()
        let start = now()
        let stream = LocalCommandSpeech(zh,onReference:{word in
            print("word at",word-start,"delay",now()-word)
            times.append(word-start)
        })
        try await stream.start(format:file.processingFormat,output:{_,_,_ in exit(78)},failed:{exit(79)})
        let length = Double(file.length)/rate
        for i in 0...1 {
            file.framePosition = 0
            while file.framePosition < file.length {
                let time = start+Double(i)*length+Double(file.framePosition)/rate
                if time > now() {try await Task.sleep(for:.seconds(time-now()))}
                let b = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:1024)!
                try file.read(into:b)
                guard stream.append(b,at:time) else {exit(80)}
            }
        }
        try await stream.finish()
        try await Task.sleep(for:.milliseconds(300))
        stream.cancel()
        guard times.count == 2,times[0] >= 0.85,times[0] <= length-1.9,
              abs(times[1]-times[0]-length)<0.25 else {print("FAIL word times",times);exit(81)}
        print("PASS two spoken references in one local stream")
    }
}
