import Foundation

// Two bounded checks. Neither uses live predicted targets as
// labels. No extra calibration step, access to other apps or saved images.
struct HeightEvidence: Codable {
    typealias Group = [PoseAdjustment.Sample]
    private let pitch:PitchResponse?
    private let eyes:EyeAgreement?

    init(from decoder:Decoder) throws {
        do {
            let c = try decoder.container(keyedBy:CodingKeys.self)
            pitch = try c.decodeIfPresent(PitchResponse.self,forKey:.pitch)
            eyes = try c.decodeIfPresent(EyeAgreement.self,forKey:.eyes)
        } catch {throw invalidCalibration(decoder)}
    }

    init(groups:[Group],map:ScreenMap) {
        pitch = PitchResponse(groups,map)
        eyes = EyeAgreement(groups)
    }

    func repair(_ row:Vec)->Vec? {eyes?.repair(row)}

    func response(at pose:HeadPose,near seat:HeadPose)->Double? {
        guard let pitch else {return nil}
        let d = abs(pose.pitch-seat.pitch)
        guard d >= 0.025,d <= pitch.limit,seat.span > 0,
              hypot(pose.center.x-seat.center.x,pose.center.y-seat.center.y) < seat.span*0.10,
              abs(pose.span-seat.span) < seat.span*0.065,
              abs(pose.yaw-seat.yaw) < 0.065,abs(pose.roll-seat.roll)<0.08 else {return nil}
        return pitch.slope
    }

    // Small, repeated pitch changes at KNOWN targets can identify an
    // individual slope (including zero). Never fit across different targets.
    private struct PitchResponse: Codable {
        let slope,limit:Double
        init?(_ groups:[Group],_ map:ScreenMap) {
            var rates = [Double](),excursions = [Double]()
            for group in groups {
                guard group.count >= 8,let center = HeadPose.baseline(group.map(\.pose)) else {continue}
                let rows = group.compactMap { s -> (Double,Double)? in
                    let p = s.pose
                    guard hypot(p.center.x-center.center.x,p.center.y-center.center.y)<center.span*0.035,
                          abs(p.span-center.span)<center.span*0.03,
                          abs(p.yaw-center.yaw)<0.022,abs(p.roll-center.roll)<0.025,
                          let value = map.projected(s.row) else {return nil}
                    return (p.pitch,Double(value.y))
                }
                guard rows.count >= 8 else {continue}
                let x = average(rows.map{$0.0}),y = average(rows.map{$0.1})
                let low = rows.filter{$0.0 < x-0.009},high = rows.filter{$0.0 > x+0.009}
                guard low.count >= 2,high.count >= 2 else {continue}
                let xx = rows.reduce(0.0){$0+pow($1.0-x,2)}
                let xy = rows.reduce(0.0){$0+($1.0-x)*($1.1-y)}
                let gain = xy/xx
                let rms = sqrt(average(rows.map{pow($0.1-y-gain*($0.0-x),2)}))
                guard rms < 0.006,abs(gain)<0.95 else {continue}
                rates.append(gain)
                excursions.append(min(x-average(low.map{$0.0}),average(high.map{$0.0})-x))
            }
            guard rates.count >= 8 else {return nil}
            let gain = median(rates)
            // Each anchor must agree with an estimate fit on OTHER anchors.
            let errors = rates.indices.map { i -> Double in
                var train = rates
                train.remove(at:i)
                return abs(rates[i]-median(train))
            }
            let disagreement = errors.sorted()[errors.count*3/4]
            guard disagreement < 0.09,errors.max()! < 0.22 else {return nil}
            slope = abs(gain)<0.045 ? 0:gain
            limit = min(0.15,5*median(excursions),0.012/max(0.01,disagreement))
        }
        init(from decoder:Decoder) throws {
            do {
                let c = try decoder.container(keyedBy:CodingKeys.self)
                slope = try c.decode(Double.self,forKey:.slope)
                limit = try c.decode(Double.self,forKey:.limit)
                guard abs(slope) < 0.95, limit > 0, limit <= 0.15 else {throw invalidCalibration(decoder)}
            } catch {throw invalidCalibration(decoder)}
        }
    }

    // Use the existing two 10x4 contrast patches as consistency checks for
    // an isolated pupil error. Two agreeing pupils are NOT enough to infer
    // an unknown common bias. Keep both intact when evidence is ambiguous.
    private struct EyeAgreement: Codable {
        struct Line: Codable {
            let scale,offset:Double
            func height(_ value:Double)->Double {offset+scale*value}
            func feature(_ y:Double)->Double {(y-offset)/scale}
        }
        private let lines:[Line]
        private static func read(_ row:Vec)->Vec? {
            guard row.count == 84 else {return nil}
            var values = [row[1],row[3]]
            for start in [4,44] {
                var mass = 0.0,total = 0.0
                for j in 0..<4 {
                    let base = start+10*j
                    let edge = (row[base]+row[base+1]+row[base+8]+row[base+9])/4
                    for i in 2..<8 {
                        let weight = max(0,edge-row[base+i])
                        mass += weight;total += weight*Double(j)
                    }
                }
                guard mass > 1 else {return nil}
                values.append(total/mass)
            }
            return values
        }
        init?(_ groups:[Group]) {
            guard groups.count == ScreenMap.full.count else {return nil}
            let values = groups.compactMap{Self.read(robust($0.map(\.row)))}
            guard values.count == groups.count else {return nil}
            let n = ScreenMap.anchors.count
            let labels = ScreenMap.full.map{Double($0.y)}
            var fits = [Line]()
            for k in 0..<4 {
                let x = average(values.prefix(n).map{$0[k]}),y = average(Array(labels.prefix(n)))
                let xx = (0..<n).reduce(0.0){$0+pow(values[$1][k]-x,2)}
                let xy = (0..<n).reduce(0.0){$0+(values[$1][k]-x)*(labels[$1]-y)}
                guard xx > 0.0001,abs(xy)>0.0001 else {return nil}
                let fit = Line(scale:xy/xx,offset:y-x*xy/xx)
                // Four inner points were never used to fit these lines.
                let errors = values.indices.map{abs(fit.height(values[$0][k])-labels[$0])}
                guard errors.max()!<0.05,average(Array(errors.dropFirst(n)))<0.025 else {return nil}
                fits.append(fit)
            }
            lines = fits
        }
        func repair(_ row:Vec)->Vec? {
            guard let signals = Self.read(row) else {return nil}
            let heights = lines.indices.map{lines[$0].height(signals[$0])}
            let gap = abs(heights[0]-heights[1])
            guard (0.055...0.22).contains(gap),abs(heights[2]-heights[3])<0.024 else {return nil}
            let check = (heights[2]+heights[3])/2
            let good = abs(heights[0]-check)<abs(heights[1]-check) ? 0:1
            guard abs(heights[good]-check)<0.022,abs(heights[1-good]-check)>0.045,
                  (0...1).contains(check) else {return nil}
            var result = row
            result[good == 0 ? 3:1] = lines[1-good].feature(heights[good])
            return result
        }
        init(from decoder:Decoder) throws {
            do {
                let c = try decoder.container(keyedBy:CodingKeys.self)
                lines = try c.decode([Line].self,forKey:.lines)
                guard lines.count == 4, lines.allSatisfy({
                    (1e-6...1e6).contains(abs($0.scale)) && abs($0.offset) <= 1e6
                }) else {throw invalidCalibration(decoder)}
            } catch {throw invalidCalibration(decoder)}
        }
    }
}
