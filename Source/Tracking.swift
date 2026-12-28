import Foundation
import CoreVideo
import Vision

enum TrackingPlan: String, CaseIterable, Codable {
    case modern = "98 点"
    case classic = "76 点"
    case paired = "对照 76 / 98"

    init(from decoder: Decoder) throws {
        guard let value = try? decoder.singleValueContainer().decode(String.self),
              let plan = Self(rawValue: value) else {throw invalidCalibration(decoder)}
        self = plan
    }

    static var available: [Self] { FaceTracker.modernRevision == nil ? [.classic] : allCases }
    static var recommended: Self { available.contains(.modern) ? .modern : .classic }
    var primary: Int { self == .classic ? 76 : 98 }
    var livePlan: Self { self == .paired ? .modern : self }
}

struct EyeSample {
    let row: Vec?
    let milliseconds: Double
    var pose:HeadPose? = nil
    var readout:PoseReadout? = nil
}

struct CameraFrame {
    let plan: TrackingPlan
    let time: Double
    let primary: EyeSample
    let reference: EyeSample?

    var message: String {
        if primary.row == nil { return "\(plan.primary) 点 · 请正对相机，保持双眼可见" }
        if let reference, reference.row == nil { return "76 点 · 暂未看清双眼" }
        return "\(plan.rawValue) · 双眼可见"
    }
}

enum TrackingError: Error, LocalizedError {
    case unavailable
    case count(expected: Int, actual: Int)
    case processing(Int)
    var errorDescription: String? {
        switch self {
        case .unavailable: return "系统未提供 98 点，请选 76 点重试。"
        case .count(let expected, let actual): return "需要 \(expected) 个面部点，实际返回 \(actual) 个。本次已停止。"
        case .processing(let points):
            return points == 98 ? "98 点处理失败，对照未完成。可选 76 点重试。" : "76 点处理失败，请重新启动相机。"
        }
    }
}

enum FaceTracker {
    // The installed SDK 26.5 only spells out revision3. The runtime exposes
    // newer enum cases. Select the first successor and verify the actual count
    // on every face, including when a later OS changes its default.
    static let modernRevision: DetectFaceLandmarksRequest.Revision? = {
        guard #available(macOS 27, *) else { return nil }
        return DetectFaceLandmarksRequest.supportedRevisions.filter { $0 > .revision3 }.min()
    }()

    static func classicRequest() -> VNDetectFaceLandmarksRequest {
        let request = VNDetectFaceLandmarksRequest()
        request.revision = VNDetectFaceLandmarksRequestRevision3
        request.constellation = .constellation76Points
        return request
    }

    static func checkCount(_ actual: Int, expected: Int) throws {
        guard actual == expected else { throw TrackingError.count(expected: expected, actual: actual) }
    }

    // Both paths use pixel coordinates with a lower-left origin. eyeFeatures
    // alone flips Y for sampling from the top-left BGRA image buffer.
    private static func features(_ buffer: CVPixelBuffer, left: [CGPoint], leftPupil: CGPoint?,
                                 right: [CGPoint], rightPupil: CGPoint?,
                                 yaw:Double,pitch:Double) -> (Vec,HeadPose)? {
        guard let pose = HeadPose.measure(left,right,yaw:yaw,pitch:pitch) else {return nil}
        guard CVPixelBufferLockBaseAddress(buffer,.readOnly) == kCVReturnSuccess else {return nil}
        defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else {return nil}
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard let a = eyeFeatures(left,pupil:leftPupil,bytes:bytes,w:w,h:h,stride:stride,roll:pose.roll),
              let b = eyeFeatures(right,pupil:rightPupil,bytes:bytes,w:w,h:h,stride:stride,roll:pose.roll) else {return nil}
        return (a.0 + b.0 + a.1 + b.1,pose)
    }

    private static func classic(_ buffer: CVPixelBuffer, size: CGSize) throws -> (Vec,HeadPose)? {
        let request = classicRequest()
        do { try VNImageRequestHandler(cvPixelBuffer:buffer,orientation:.up).perform([request]) }
        catch { throw TrackingError.processing(76) }
        guard let faces = request.results, faces.count == 1, let m = faces[0].landmarks else {return nil}
        try checkCount(m.allPoints?.pointCount ?? 0, expected:76)
        return features(buffer, left:m.leftEye?.pointsInImage(imageSize:size) ?? [],
                        leftPupil:m.leftPupil?.pointsInImage(imageSize:size).first,
                        right:m.rightEye?.pointsInImage(imageSize:size) ?? [],
                        rightPupil:m.rightPupil?.pointsInImage(imageSize:size).first,
                        yaw:faces[0].yaw?.doubleValue ?? 0,pitch:faces[0].pitch?.doubleValue ?? 0)
    }

    private static func modern(_ buffer: CVPixelBuffer, size: CGSize) async throws -> (Vec,HeadPose)? {
        guard let revision = modernRevision else { throw TrackingError.unavailable }
        let request = DetectFaceLandmarksRequest(revision)
        let faces: [FaceObservation]
        do { faces = try await request.perform(on:buffer,orientation:.up) }
        catch { throw TrackingError.processing(98) }
        guard faces.count == 1, let m = faces[0].landmarks else {return nil}
        try checkCount(m.allPoints.points.count, expected:98)
        return features(buffer, left:m.leftEye.pointsInImageCoordinates(size,origin:.lowerLeft),
                        leftPupil:m.leftPupil.pointsInImageCoordinates(size,origin:.lowerLeft).first,
                        right:m.rightEye.pointsInImageCoordinates(size,origin:.lowerLeft),
                        rightPupil:m.rightPupil.pointsInImageCoordinates(size,origin:.lowerLeft).first,
                        yaw:faces[0].yaw.converted(to:.radians).value,pitch:faces[0].pitch.converted(to:.radians).value)
    }

    static func analyze(_ buffer: CVPixelBuffer, plan: TrackingPlan, time: Double,
                        classicFirst: Bool) async throws -> CameraFrame {
        let size = CGSize(width:CVPixelBufferGetWidth(buffer),height:CVPixelBufferGetHeight(buffer))
        func baseline() throws -> EyeSample {
            let start = now()
            let row = try classic(buffer,size:size)
            return EyeSample(row:row?.0,milliseconds:(now()-start)*1000,pose:row?.1)
        }
        if plan == .classic {
            return CameraFrame(plan:plan,time:time,primary:try baseline(),reference:nil)
        }
        var reference: EyeSample?
        if plan == .paired && classicFirst { reference = try baseline() }
        try Task.checkCancellation()
        let start = now()
        let row = try await modern(buffer,size:size)
        let primary = EyeSample(row:row?.0,milliseconds:(now()-start)*1000,pose:row?.1)
        try Task.checkCancellation()
        if plan == .paired && !classicFirst { reference = try baseline() }
        return CameraFrame(plan:plan,time:time,primary:primary,reference:reference)
    }
}
