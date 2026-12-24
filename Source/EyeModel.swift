import CoreML
import CoreVideo
import Foundation

// Only instantiated by the separate experimental build for the passive ring.
// CoreML inputs follow the MacGaze conversion of WebEyeTrack's BlazeGaze.
// Keep one frame in flight per instance. Never save a crop or send an image.
private enum ModelFailure:Error {case invalidOutput}

struct PoseReadout {
    let model,fixed:Vec
}

final class EyeModel {
    let model:MLModel
    let pixels:MLMultiArray
    init(_ dir:String) throws {
        let config = MLModelConfiguration()
        let url = URL(fileURLWithPath:dir)
        config.computeUnits = .all
        do {
            model = try MLModel(contentsOf:url,configuration:config)
        } catch {
            config.computeUnits = .cpuOnly
            model = try MLModel(contentsOf:url,configuration:config)
        }
        pixels = try MLMultiArray(shape:[1,128,512,3],dataType:.float32)
    }

    // Approximate the WebEyeTrack crop using the eye line and the 6.3 cm
    // spacing of the canonical eye centers. This is NOT a MediaPipe mesh.
    func fill(_ src:CVPixelBuffer,_ p:HeadPose)->Bool {
        guard CVPixelBufferGetPixelFormatType(src)==kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(src,.readOnly) == kCVReturnSuccess else {return false}
        defer {CVPixelBufferUnlockBaseAddress(src,.readOnly)}
        guard let data = CVPixelBufferGetBaseAddress(src)?.assumingMemoryBound(to:UInt8.self) else {return false}
        let w = CVPixelBufferGetWidth(src), h = CVPixelBufferGetHeight(src)
        let cs = cos(p.roll), sn = sin(p.roll)
        let stride = CVPixelBufferGetBytesPerRow(src)
        let out = pixels.dataPointer.assumingMemoryBound(to:Float.self)
        let cx = p.center.x, cy = Double(h)-p.center.y
        let step = p.span/6.3
        for j in 0..<128 {
            let v = (Double(j)+0.5)/128
            let dy = (v*5.49-3.92)*step
            let half = (6.94-0.44*v)*step
            for i in 0..<512 {
                let dx = ((Double(i)+0.5)/256-1)*half
                let x = cx+dx*cs-dy*sn, y = cy+dy*cs+dx*sn
                let k = (j*512+i)*3
                guard x>=0,y>=0,x<Double(w-1),y<Double(h-1) else {
                    out[k]=0;out[k+1]=0;out[k+2]=0;continue
                }
                let u = Int(x), t = Int(y), a = Float(x-Double(u)), b = Float(y-Double(t))
                for c in 0...2 {
                    let offset = t*stride+u*4+2-c
                    let top = Float(data[offset])*(1-a)+Float(data[offset+4])*a
                    let low = Float(data[offset+stride])*(1-a)+Float(data[offset+stride+4])*a
                    out[k+c] = (top*(1-b)+low*b)/255
                }
            }
        }
        return true
    }
    func predict(_ direction:Vec,_ origin:Vec) throws -> Vec {
        func vector(_ v:Vec)throws->MLFeatureValue {
            let a = try MLMultiArray(shape:[1,3],dataType:.float32)
            for i in 0..<3 {a[i] = NSNumber(value:v[i])}
            return MLFeatureValue(multiArray:a)
        }
        let input = try MLDictionaryFeatureProvider(dictionary:[
            "image":MLFeatureValue(multiArray:pixels),
            "face_origin_3d":try vector(origin),"head_vector":try vector(direction)])
        guard let o = try model.prediction(from:input).featureValue(for:"Identity")?.multiArrayValue,
              o.count == 2 else {throw ModelFailure.invalidOutput}
        let v = [o[0].doubleValue,o[1].doubleValue]
        guard v.allSatisfy(\.isFinite) else {throw ModelFailure.invalidOutput}
        return v
    }
    func read(_ src:CVPixelBuffer,_ p:HeadPose) throws -> PoseReadout? {
        let w=Double(CVPixelBufferGetWidth(src)),h=Double(CVPixelBufferGetHeight(src))
        guard p.span>0,[p.span,p.yaw,p.pitch,p.roll,p.center.x,p.center.y].allSatisfy(\.isFinite),
              fill(src,p) else {return nil}
        // Approximate eye spacing and focal length, not measured intrinsics.
        let unit = 6.3*cos(p.yaw)/p.span
        let origin = [(p.center.x-w/2)*unit,(h/2-p.center.y)*unit,w*unit]
        let x = sin(p.yaw)*cos(p.pitch),y = -sin(p.pitch)
        let direction = [x*cos(p.roll)-y*sin(p.roll),x*sin(p.roll)+y*cos(p.roll),-cos(p.yaw)*cos(p.pitch)]
        return try PoseReadout(model:predict(direction,origin),fixed:predict([0,0,-1],[0,0,60]))
    }
}
