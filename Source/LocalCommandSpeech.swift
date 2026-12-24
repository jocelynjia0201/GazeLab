import AVFoundation
import Speech

// Use only a model already present. There is no download or server fallback.
@available(macOS 26.0,*)
final class LocalCommandSpeech {
    static func installed() async -> Locale? {
        guard SpeechTranscriber.isAvailable else {return nil}
        return await SpeechTranscriber.installedLocales.first {
            $0.language.languageCode?.identifier == "zh" && $0.region?.identifier == "CN"
        }
    }
    private let transcriber:SpeechTranscriber
    private let analyzer:SpeechAnalyzer
    private let stream = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy:.bufferingOldest(128))
    private var converter:AVAudioConverter?
    private let lock = NSLock()
    private var clock:Double?
    private let engine = AVAudioEngine()
    private var tapped = false
    // Only the explicit spoken-reference mode stays open between utterances.
    private let onReference:((Double)->Void)?
    private var expectedTime:Double?
    private var lastSound:Double?
    private var noise = 0.002
    // Progressive results can span several requests and include leading silence.
    // Ask for word timings after a pause, keeping the same input clock alive.
    private func checkPause(_ buffer:AVAudioPCMBuffer,at time:Double) {
        guard let samples = buffer.floatChannelData,buffer.frameLength > 0,let clock else {return}
        var power = 0.0
        for i in 0..<Int(buffer.frameLength) {
            let sample = Double(samples[0][i*buffer.stride])
            power += sample*sample
        }
        let rms = sqrt(power/Double(buffer.frameLength))
        noise += (min(rms,noise*2+0.001)-noise)*(rms < noise ? 0.2:0.012)
        if rms > max(0.005,noise*2.8) {lastSound = time;return}
        guard let lastSound,time-lastSound >= 0.32 else {return}
        self.lastSound = nil
        let cutoff = CMTime(seconds:time-clock,preferredTimescale:16000)
        Task { @MainActor [weak self] in
            guard let self,!self.closed else {return}
            do {try await self.analyzer.finalize(through:cutoff)}
            catch {if !self.closed {self.cancel();self.onBreak?()}}
        }
    }
    private var onBreak:(()->Void)?
    @MainActor func startMicrophone(output:@escaping (String,Double?,Bool)->Void,
                                    failed:@escaping ()->Void) async throws {
        guard AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else {throw Failure.format}
        let input = engine.inputNode, format = input.outputFormat(forBus:0)
        guard format.sampleRate > 0,format.channelCount > 0 else {throw Failure.format}
        try await start(format:format,output:output,failed:failed)
        try Task.checkCancellation()
        input.installTap(onBus:0,bufferSize:1024,format:format) { [weak self] buffer, timestamp in
            guard let self else {return}
            let t = timestamp.isHostTimeValid ? AVAudioTime.seconds(forHostTime:timestamp.hostTime) :
                now()-Double(buffer.frameLength)/format.sampleRate
            if !self.append(buffer,at:t) {DispatchQueue.main.async {failed()}}
        }
        tapped = true
        try engine.start()
    }
    @MainActor private func detach() {
        if tapped {engine.inputNode.removeTap(onBus:0);tapped = false;engine.stop()}
    }
    private(set) var closed = false
    private var reader:Task<Void,Never>?
    private var broken = false
#if DEVICECHECK
    var receivedAudio:Bool {lock.withLock {clock != nil && !broken}}
#endif

    init(_ locale:Locale,onReference:((Double)->Void)? = nil) {
        self.onReference = onReference
        transcriber = SpeechTranscriber(locale:locale,preset:.timeIndexedProgressiveTranscription)
        analyzer = SpeechAnalyzer(modules:[transcriber])
    }
    @MainActor func start(format:AVAudioFormat,output:@escaping (String,Double?,Bool)->Void,
                          failed:@escaping ()->Void) async throws {
        guard let target = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[transcriber]),
              let converter = AVAudioConverter(from:format,to:target) else {throw Failure.format}
        try Task.checkCancellation()
        self.converter = converter
        self.onBreak = failed
        try await analyzer.start(inputSequence:stream.stream)
        try Task.checkCancellation()
        reader = Task { [weak self, transcriber] in
            do {
                for try await result in transcriber.results {
                    guard let self,!Task.isCancelled else {return}
                    guard let clock = self.lock.withLock({self.broken ? nil:self.clock}) else {failed();return}
                    if let onReference = self.onReference {
                        // Only finalized text. A revised partial cannot bind a second target.
                        guard result.isFinal else {continue}
                        let parts = result.text.runs.map { run in
                            ReferenceWord.Part(text:String(result.text[run.range].characters),
                                start:run.audioTimeRange?.start.seconds,duration:run.audioTimeRange?.duration.seconds)
                        }
                        if let offset = ReferenceWord.offset(in:parts) {onReference(clock+offset)}
                        continue
                    }
                    let text = String(result.text.characters)
                    let start = result.text.runs.compactMap { $0.audioTimeRange?.start.seconds }.first
                    let offset = start ?? result.range.start.seconds
                    let onset = offset >= 0 && offset.isFinite ? clock+offset : nil
                    // A partial range often starts at the beginning of silence.
                    output(text,result.isFinal ? onset:nil,result.isFinal)
                    if result.isFinal {return}
                }
                if !Task.isCancelled && self?.closed == false {failed()}
            } catch {if !Task.isCancelled {failed()}}
        }
    }
    enum Failure:Error {case format}
    // Serial producer. If any buffer is lost never act on a truncated phrase.
    func append(_ buffer:AVAudioPCMBuffer,at time:Double)->Bool {
        lock.lock();defer {lock.unlock()}
        guard !broken,let converter else {return false}
        if onReference != nil {
            if let expectedTime,abs(time-expectedTime)>0.08 {broken=true;return false}
            expectedTime = time+Double(buffer.frameLength)/buffer.format.sampleRate
        }
        if clock == nil {clock = time}
        let format = converter.outputFormat
        let count = ceil(Double(buffer.frameLength)*format.sampleRate/buffer.format.sampleRate)+32
        guard let pcm = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(count)) else {broken=true;return false}
        var sent = false
        var error:NSError?
        let status = converter.convert(to:pcm,error:&error) { _,state in
            if sent {state.pointee = .noDataNow;return nil}
            sent = true;state.pointee = .haveData;return buffer
        }
        guard status != .error,error == nil else {broken=true;return false}
        if pcm.frameLength == 0 {return true}
        guard case .enqueued = stream.continuation.yield(AnalyzerInput(buffer:pcm)) else {broken=true;return false}
        if onReference != nil {checkPause(buffer,at:time)}
        return true
    }
    @MainActor func finish() async throws {
        if closed {return}
        closed = true
        detach()
        stream.continuation.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
    }
    @MainActor func cancel() {
        closed = true
        detach()
        reader?.cancel()
        stream.continuation.finish()
        Task { [analyzer] in await analyzer.cancelAndFinishNow() }
    }
}

// Only a word time leaves the recognizer. No transcript, action or screenshot.
struct ReferenceWord {
    struct Part {
        let text:String
        let start:Double?
        let duration:Double?
    }
    // Some Mandarin results split 这 and 里 into separate runs. Do not
    // substitute sentence onset when the recognizer has no useful word time.
    static func offset(in parts:[Part])->Double? {
        var previous:Character?
        var time:Double?
        var match:Double?
        for part in parts {
            let letters = part.text.filter { !$0.isWhitespace && !$0.isPunctuation }
            for (index,c) in letters.enumerated() {
                if previous == "这", "个里儿行条张块段幅排项页".contains(c) {
                    // Two referents in one phrase cannot share a single marker.
                    guard match == nil,let time else {return nil}
                    match = time
                }
                previous = c
                time = nil
                if c == "这",let start = part.start,let duration = part.duration,
                   start.isFinite,start >= 0,duration > 0,duration <= 1.2 {
                    // Approximate within short multi-character runs only.
                    time = start + duration * Double(index)/Double(letters.count)
                }
            }
        }
        return match
    }
}
