import Foundation
import AVFoundation
import Speech
import Vision
import CoreVideo

typealias Vec = [Double]
func now() -> Double { ProcessInfo.processInfo.systemUptime }
func average(_ a: Vec) -> Double { a.reduce(0,+)/Double(max(1,a.count)) }
func robust(_ rows: [Vec]) -> Vec {
    guard let first = rows.first else {return []}
    return first.indices.map { k in
        let col = rows.map{$0[k]}.sorted()
        let trim = col.count/5
        return average(Array(col[trim..<(col.count-trim)]))
    }
}
struct Reading {
    var index: Int
    var margin: Double
    var inRange: Bool
    var usable: Bool {inRange && margin > 0.10}
}
struct Classifier {
    // A balanced four-way classifier. The prediction never receives the test cue.
    var centers = [Vec](), weights = Vec()
    private var limits = Vec()
    private var rowChecks = [RowCheck?]()
    mutating func checkRows(first:[[Vec]], scan:[[Vec]], repeatPoints:[[Vec]]) {
        let a = first.map(robust), b = repeatPoints.map(robust), sweep = scan.map(robust)
        let all = zip(first,repeatPoints).map { $0 + $1 }
        rowChecks = (0...1).map { RowCheck(column:$0,first:a,repeatPoints:b,scan:sweep,samples:all) }
    }
    var checkedColumns: String {
        let names = rowChecks.indices.compactMap { rowChecks[$0] == nil ? nil : ["左","右"][$0] }
        return names.isEmpty ? "上下排复核未启用" : "上下排复核 " + names.joined(separator:"、") + "列"
    }
    init(_ buckets: [[Vec]]) {
        guard buckets.count == 4, let width = buckets.first?.first?.count, width > 0,
              buckets.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.count == width && $0.allSatisfy(\.isFinite) } }) else {return}
        centers = buckets.map(robust)
        for k in centers[0].indices {
            let col = centers.map{$0[k]}
            let mu = average(col)
            let signal = average(col.map{pow($0-mu,2)})
            let scatter = buckets.indices.map { i in
                average(buckets[i].map { pow($0[k]-col[i],2) })
            }
            let noise = average(scatter) + (k < 4 ? 0.00006 : 0.012)
            let reliability = signal/(signal+noise)
            weights.append(reliability*reliability/noise * (k < 4 ? 7 : 1))
        }
        // Reject samples far outside calibration even if one region wins by a wide margin.
        // Squared distances: allow 2x typical spread or 1.5x the nearest center spacing.
        for i in centers.indices {
            let spread = buckets[i].map { distance($0, centers[i]) }.sorted()
            let spacing = centers.indices.filter { $0 != i }.map { distance(centers[$0], centers[i]) }.min() ?? 0
            limits.append(max(4 * spread[(spread.count-1)*9/10], 2.25 * spacing))
        }
    }
    private func distance(_ v:Vec, _ c:Vec) -> Double {
        var s = 0.0
        for k in weights.indices {let d = v[k]-c[k]; s += weights[k]*d*d}
        return s
    }
    func read(_ v: Vec) -> Reading? {
        guard v.count == weights.count, !v.isEmpty, v.allSatisfy({ $0.isFinite }) else {return nil}
        let dist = centers.map { distance(v, $0) }
        let ranked = dist.indices.sorted {dist[$0]<dist[$1]}
        let a = dist[ranked[0]], b = dist[ranked[1]]
        let margin = (b-a)/(a+b+0.00001)
        let original = Reading(index:ranked[0],margin:margin,inRange:b > 0.001 && a <= limits[ranked[0]])
        let column = original.index % 2
        guard original.inRange, !rowChecks.isEmpty,
              let row = rowChecks[column]?.row(for:v) else {return original}
        let candidate = row.number*2+column
        let other = min(dist[1-column],dist[3-column])
        let lead = (other-dist[candidate])/(other+dist[candidate]+0.00001)
        guard lead > 0.30, dist[candidate] <= limits[candidate] else {return original}
        // Never change columns or replace a strong opposing lock. An override
        // stays below the fast-path threshold, requiring the longer consensus.
        if candidate != original.index && margin >= 0.30 {
            return Reading(index:original.index,margin:0,inRange:true)
        }
        if margin < 0.30 {return Reading(index:candidate,margin:min(0.29,row.strength/2),inRange:true)}
        return original
    }
}

// Vision uses a bottom-left origin. A missing pupil must not become a centered eye.
func pupilOffsets(_ point:CGPoint?, center:CGPoint, width:Double, height:Int) -> Vec? {
    guard let point, width >= 16 else {return nil}
    let x = (point.x-center.x)/width, y = (Double(height)-point.y-center.y)/width
    guard abs(x) <= 0.5, abs(y) <= 0.5 else {return nil}
    return [x,y]
}

// BGRA input remains valid only while the caller holds the pixel buffer lock.
func eyeFeatures(_ points:[CGPoint], pupil p:CGPoint?, bytes:UnsafePointer<UInt8>,
                 w:Int, h:Int, stride:Int, roll:Double = 0) -> (Vec,Vec)? {
    guard points.count >= 4, points.allSatisfy({ $0.x >= 0 && $0.y >= 0 && $0.x < CGFloat(w) && $0.y < CGFloat(h) }) else {return nil}
    guard let p,roll.isFinite else {return nil}
    let c = cos(roll),s = sin(roll)
    // Express eye width, pupil and contrast patch in one eye-aligned frame.
    func align(_ v:CGPoint)->CGPoint {
        let y = Double(h)-v.y
        return CGPoint(x:c*v.x+s*y,y:c*y-s*v.x)
    }
    let aligned = points.map(align)
    let xs = aligned.map{Double($0.x)},ys = aligned.map{Double($0.y)}
    let width = xs.max()! - xs.min()!
    guard width >= 16,(ys.max()!-ys.min()!)/width > 0.095 else {return nil}
    let cx = (xs.min()!+xs.max()!)/2,cy = average(ys)
    let pupil = align(p)
    guard let offsets = pupilOffsets(CGPoint(x:pupil.x,y:Double(h)-pupil.y),
                                     center:CGPoint(x:cx,y:cy),width:width,height:h) else {return nil}
    // Capture normalized local contrast within the eye, not the whole face.
    var patch = Vec()
    for j in 0..<4 {for i in 0..<10 {
        var sum = 0.0
        for sy in 0..<3 {for sx in 0..<3 {
            let u = cx + (Double(i*3+sx)-14.5)*width/30
            let v = cy + (Double(j*3+sy)-5.5)*width/30
            let x = Int(c*u-s*v), y = Int(s*u+c*v)
            guard x>=0,y>=0,x<w,y<h else {return nil}
            sum += Double(bytes[y*stride+x*4+1])
        }}
        patch.append(sum/9)
    }}
    let mean = average(patch)
    let dev = sqrt(average(patch.map{pow($0-mean,2)}))
    guard dev>3 else {return nil}
    return (offsets,patch.map{($0-mean)/dev})
}

// All mutable state is confined to queue, including task completion.
final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label:"local.eyes.camera",qos:.userInitiated)
    private var session: AVCaptureSession?
    private var generation = 0
    private var output: AVCaptureVideoDataOutput?
    private var report: ((CameraFrame?,String)->Void)?
    private var plan = TrackingPlan.classic
    private var previous = 0.0
    private var classicFirst = false
    private var analysis: Task<Void,Never>?
    private var poseModel:EyeModel?
    func start(_ plan:TrackingPlan, passive:Bool=false, report:@escaping (CameraFrame?,String)->Void) {
        queue.async { [self] in
            self.report = report
            self.plan = plan
#if POSE_TRIAL
            poseModel = passive ? Bundle.main.url(forResource:"blazegaze",withExtension:"mlmodelc")
                .flatMap {try? EyeModel($0.path)} : nil
#endif
            let s = AVCaptureSession()
            let device = AVCaptureDevice.default(.builtInWideAngleCamera,for:.video,position:.unspecified)
            let connection = CameraStartup.input(device:device) { dev -> AVCaptureDeviceInput? in
                guard let input = try? AVCaptureDeviceInput(device:dev),s.canAddInput(input) else {return nil}
                return input
            }
            switch connection {
            case .failure(let error):send(nil,error.message);return
            case .success(let input):s.addInput(input)
            }
            if s.canSetSessionPreset(.hd1280x720){s.sessionPreset = .hd1280x720}
            let out = AVCaptureVideoDataOutput()
            out.alwaysDiscardsLateVideoFrames = true
            out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA]
            out.setSampleBufferDelegate(self,queue:queue)
            guard s.canAddOutput(out) else {send(nil,"无法连接相机，请停止后重试");return}
            s.addOutput(out)
            output = out
            session = s
            s.startRunning()
            if !s.isRunning {send(nil,"相机未启动，请停止后重试")}
        }
    }
    func use(_ plan:TrackingPlan) { queue.async { self.plan = plan } }
    func stop(){
        queue.async { [self] in
            report = nil
            poseModel = nil
            generation += 1
            output = nil
            analysis?.cancel()
            analysis = nil
            session?.stopRunning()
            session = nil
        }
    }
    private func send(_ frame:CameraFrame?,_ status:String) {
        guard let report else {return}
        DispatchQueue.main.async { report(frame,status) }
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let t = now()
        // A single detector can use adjacent 30 Hz frames if it keeps up.
        // Never enqueue a second request while Vision is busy.
        guard self.output === output, analysis == nil, t-previous > (plan == .paired ? 0.055 : 0.028),
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {return}
        previous = t
        classicFirst.toggle()
        // One frame in flight. Keep the original timestamp and alternate evaluation
        // order. Do not let a slow result from an old session reach a new one.
        analysis = Task.detached(priority:.userInitiated) { [weak self, plan, classicFirst, generation, poseModel] in
            let result: Result<CameraFrame,Error>
            do {
                let frame = try await FaceTracker.analyze(buffer,plan:plan,time:t,classicFirst:classicFirst)
                var eye=frame.primary
                if let poseModel,let pose=eye.pose,eye.row != nil,!Task.isCancelled {
                    eye.readout=try? poseModel.read(buffer,pose)
                }
                result = .success(CameraFrame(plan:frame.plan,time:t,primary:eye,reference:frame.reference))
            } catch { result = .failure(error) }
            guard !Task.isCancelled, let self else {return}
            self.queue.async {
                guard self.generation == generation else {return}
                self.analysis = nil
                guard self.plan == plan else {return}
                switch result {
                case .success(let frame): self.send(frame,frame.message)
                case .failure(let error): self.send(nil,error.localizedDescription)
                }
            }
        }
    }
}

enum Intent:String {case bar="柱状图",line="折线图",select="选中",compare="对比",undo="撤销",toggle="切换"}
func parse(_ input:String)->Intent? {
    let t = String(input.filter { !$0.isWhitespace && !$0.isPunctuation })
    guard !["不","别","取消","或者","还是","能否","是否","吗","然后","再把","或是"].contains(where:t.contains) else {return nil}
    if t.contains("撤销") || t.contains("撤消") || t.contains("还原"){return .undo}
    if t.contains("对比") || t.contains("比较"){return .compare}
    // Resolve only the destination. A source noun in an unfinished request is not an action.
    let change = ["改成","换成","变成","转成","改为","换为","变为","转为","换到",
                  "改回","变回","换回","变作","变更为","改做","做成","变换为","变到","转到"]
    let split = change.compactMap { t.range(of:$0)?.upperBound }.min()
    if split == nil && ["选中","选它","选这个"].contains(where:t.contains) {return .select}
    let dest = split.map { String(t[$0...]) } ?? t
    let bar = ["柱状","柱形","条形","竖状","主状","柱图","柱狀","条状"].contains(where:dest.contains)
    let line = ["折线","曲线","直线","折现","折線","曲線"].contains(where:dest.contains)
    if split != nil || bar || line {
        guard bar != line else {return nil}
        if split == nil && ["把","将","改","换","变","转"].contains(where:t.contains) {return nil}
        return bar ? .bar : .line
    }
    if ["切换","换一下","切换图形","切换这个","切换图表","切换一下这个"].contains(where:t.hasSuffix) {return .toggle}
    return nil
}
// The timer only requests a final result. Partial text never edits a chart.
func finishDelay(_ input:String) -> Double {
    let t = String(input.filter { !$0.isWhitespace && !$0.isPunctuation })
    guard let intent = parse(t), intent == .line || intent == .bar,
          t.hasSuffix("图"), ["改成","变成","换成","转成","改为","换为","变为","转为"].contains(where:t.contains)
        else {return 1.2}
    return 0.50
}

protocol VoiceInput: AnyObject {
    var speechEnd: Double? {get}
    var quietDuration: Double? {get}
    var transcript: ((String,Double?,Bool)->Void)? { get set }
    var end: ((String)->Void)? { get set }
    func begin()
    func finishAudio()
    func stop()
}

// The recognizer's word offsets refer to the audio stream. The engine may
// start well before the first sample. Only keep the clock, never its audio.
final class AudioTimeline: @unchecked Sendable {
    private let lock = NSLock()
    private var first: Double?
    private var latest = 0.0, voiced = 0.0, quiet = 0.0, peak = 0.0
    func observe(host:Double?, received:Double, duration:Double, level:Double? = nil) {
        lock.withLock {
            // Keep only running levels and durations, never the samples.
            if let level, level.isFinite, duration > 0, duration < 0.12 {
                if received-latest > 0.15 {voiced = 0; quiet = 0; peak = 0}
                latest = received
                peak = max(level,peak*0.98)
                if level >= min(0.006,max(0.0015,peak*0.06)) {
                    voiced += duration
                    quiet = 0
                } else {
                    quiet += duration
                }
            } else {voiced = 0; quiet = 0}
            guard first == nil else {return}
            if let host, host <= received, received-host < 1 {
                first = host
            } else {
                first = received-duration
            }
        }
    }
    func quietDuration(at t:Double) -> Double? {
        lock.withLock {
            guard voiced >= 0.10, t >= latest, t-latest < 0.12 else {return nil}
            return quiet
        }
    }
    func onset(offset:Double?) -> Double? {
        guard let offset, offset.isFinite, offset > 0 else {return nil}
        return lock.withLock { first.map { $0+offset } }
    }
}

final class SpeechInput: VoiceInput {
    var hints:[String]?
    private(set) var speechEnd: Double?
    private var timeline:AudioTimeline?
    var quietDuration:Double? {timeline?.quietDuration(at:now())}
    let engine = AVAudioEngine()
    var recognizer:SFSpeechRecognizer?
    var task:SFSpeechRecognitionTask?
    var request:SFSpeechAudioBufferRecognitionRequest?
    var installed = false
    var token = 0
    var transcript: ((String,Double?,Bool)->Void)?
    var end: ((String)->Void)?
    func finishAudio() {
        guard installed else {return}
        engine.inputNode.removeTap(onBus:0)
        installed = false
        engine.stop()
        request?.endAudio()
    }
    func stop(){
        token += 1
        timeline = nil
        finishAudio()
        task?.cancel();task = nil; request = nil
    }
    func begin() {
        stop()
        speechEnd = nil
        let id = token
        guard let r = SFSpeechRecognizer(locale:Locale(identifier:"zh-CN")),r.supportsOnDeviceRecognition else {
            end?("本机未配备离线普通话识别");return
        }
        recognizer = r
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = true
        req.contextualStrings = hints ?? ["选中这个","柱状图","折线图","对比","撤销","切换",
                                 "把这个柱状图变成折线图","把这个折线图变成柱状图"]
        request = req
        let input = engine.inputNode, format = input.outputFormat(forBus:0)
        guard format.sampleRate>0,format.channelCount>0 else {end?("没有可用的麦克风");return}
        let clock = AudioTimeline()
        timeline = clock
        input.installTap(onBus:0,bufferSize:1024,format:format){ b,time in
            let host = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime:time.hostTime) : nil
            var level:Double?
            if let data = b.floatChannelData, b.frameLength > 0 {
                var power = 0.0
                for i in 0..<Int(b.frameLength) {
                    let sample = Double(data[0][i*b.stride])
                    power += sample*sample
                }
                level = sqrt(power/Double(b.frameLength))
            }
            clock.observe(host:host,received:now(),duration:Double(b.frameLength)/format.sampleRate,level:level)
            req.append(b)
        }
        installed = true
        do {try engine.start()} catch {stop();end?("麦克风未启动");return}
        task = r.recognitionTask(with:req) { [weak self] result,error in
            DispatchQueue.main.async {
                guard let self, self.token == id else {return}
                if let res = result {
                    let tr = res.bestTranscription
                    let onset = clock.onset(offset:tr.segments.first?.timestamp)
                    if res.isFinal, let last = tr.segments.last, last.duration > 0 {
                        self.speechEnd = clock.onset(offset:last.timestamp + last.duration)
                    }
                    self.transcript?(tr.formattedString,onset,res.isFinal)
                    // A final transcript owns completion. Never overwrite the edit or stop the next turn.
                    if res.isFinal {return}
                }
                guard self.token == id, error != nil else {return}
                self.end?("语音识别中断，未执行。请重新开启语音")
            }
        }
    }
}
