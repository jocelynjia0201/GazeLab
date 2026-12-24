// Offline only. No device session, application entry point or user calibration.
// Reference formats: WebEyeTrack and the MacGaze Core ML conversion (see report).
import Foundation
import AVFoundation
import CoreML
import CoreVideo
import ImageIO

enum ReplayError: Error { case badInput, invalidOutput, unreadableVideo }

struct Features: Codable {
    let id:String
    var eye:Vec?
    var pose:Vec?
    var model:Vec?
    var fixed:Vec?
    var texture:Vec?
    var sample:EyeSample {
        guard let p = pose,p.count == 6 else { return EyeSample(row:nil,milliseconds:0) }
        var result = EyeSample(row:eye,milliseconds:0,pose:HeadPose(center:CGPoint(x:p[0],y:p[1]),
            span:p[2],roll:p[3],yaw:p[4],pitch:p[5]))
        if let model,let fixed {result.readout=PoseReadout(model:model,fixed:fixed)}
        return result
    }
}

extension EyeModel {
    func extract(_ src:CVPixelBuffer,_ name:String) async throws -> Features {
        let s = try await FaceTracker.analyze(src,plan:TrackingPlan.recommended,time:0,classicFirst:false).primary
        var f = Features(id:name)
        guard let p = s.pose,let row = s.row else {return f}
        f.eye = row
        f.pose = [p.center.x,p.center.y,p.span,p.roll,p.yaw,p.pitch]
        guard let result = try read(src,p) else {return f}
        f.model=result.model; f.fixed=result.fixed
        // Local contrast sampled at a finer spatial scale than the old 10x4 patch.
        let pixel = pixels.dataPointer.assumingMemoryBound(to:Float.self)
        var texture = Vec()
        for base in [135,377] {
            var band = Vec()
            for j in 0..<12 {for i in 0..<22 {
                var total = 0.0
                for y in 0..<4 {for x in 0..<5 {
                    let offset = (64+j*4+y)*512+base-55+i*5+x
                    total += Double(pixel[offset*3+1])
                }}
                band.append(total/20)
            }}
            let m = average(band), d = max(0.02,sqrt(average(band.map{pow($0-m,2)})))
            texture += band.map{($0-m)/d}
        }
        f.texture = texture
        return f
    }
}

func decodePNG(_ image:Data)throws->CVPixelBuffer {
    guard let data = CGImageSourceCreateWithData(image as CFData,nil),
          let img = CGImageSourceCreateImageAtIndex(data,0,nil) else {throw ReplayError.badInput}
    let w = img.width, h = img.height
    var buffer:CVPixelBuffer?
    guard w<=4096,h<=4096,CVPixelBufferCreate(nil,w,h,kCVPixelFormatType_32BGRA,nil,&buffer)==0,
          let buffer,CVPixelBufferLockBaseAddress(buffer,[])==0 else {throw ReplayError.badInput}
    defer {CVPixelBufferUnlockBaseAddress(buffer,[])}
    guard let ctx = CGContext(data:CVPixelBufferGetBaseAddress(buffer),width:w,height:h,bitsPerComponent:8,
        bytesPerRow:CVPixelBufferGetBytesPerRow(buffer),space:CGColorSpaceCreateDeviceRGB(),
        bitmapInfo:CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else {throw ReplayError.badInput}
    ctx.draw(img,in:CGRect(x:0,y:0,width:w,height:h))
    return buffer
}

@main struct Offline {
    static func main() async {
        do { try await run() }
        catch { FileHandle.standardError.write(Data("Replay stopped: \(error)\n".utf8));exit(1) }
    }
    static func run() async throws {
        let args = CommandLine.arguments
        guard args.count == 4 else {throw ReplayError.badInput}
        if args[1]=="score" {
            let rows = try readFeatures(args[2])
            if args[3]=="routes" {try routes(rows)}
            else if args[3]=="photos" {try comparePhotos(rows)}
            else {try compareVideo(rows,JSONDecoder().decode([Interval].self,from:Data(contentsOf:URL(fileURLWithPath:args[3]))))}
            return
        }
        let engine = try EyeModel(args[1])
        let encoder = JSONEncoder()
        func emit(_ f:Features)throws {
            var line = try encoder.encode(f)
            line.append(10)
            FileHandle.standardOutput.write(line)
        }
        if args[2] == "photos" {
            for path in try String(contentsOfFile:args[3],encoding:.utf8).split(separator:"\n") {
                let file = URL(fileURLWithPath:String(path))
                let image = try autoreleasepool {try decodePNG(Data(contentsOf:file))}
                try await emit(engine.extract(image,file.lastPathComponent))
            }
        } else if args[2] == "video" {
            let movie = AVURLAsset(url:URL(fileURLWithPath:args[3]))
            let reader = try AVAssetReader(asset:movie)
            guard let track = try await movie.loadTracks(withMediaType:.video).first else {throw ReplayError.badInput}
            let output = AVAssetReaderTrackOutput(track:track,outputSettings:[
                kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
            reader.add(output)
            guard reader.startReading() else {throw ReplayError.unreadableVideo}
            var i = 0
            while let frame = output.copyNextSampleBuffer() {
                guard let b = CMSampleBufferGetImageBuffer(frame) else {throw ReplayError.badInput}
                let id = "\(i)@\(CMSampleBufferGetPresentationTimeStamp(frame).seconds)"
                try await emit(engine.extract(b,id))
                i += 1
            }
            guard reader.status == .completed,i>0 else {throw ReplayError.unreadableVideo}
        } else {throw ReplayError.badInput}
    }
}
