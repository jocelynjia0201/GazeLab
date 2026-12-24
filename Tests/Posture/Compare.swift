// Standalone evaluations. Labels are available at calibration and scoring only.
import Foundation

enum Method:String,CaseIterable {
    case eye, texture, fixed, model
    static let blend = allCases.indices.filter{allCases[$0] != .texture}
    func input(_ f:Features)->Vec? {
        switch self {
        case .eye: return f.eye.map{v in v.indices.map{i in v[i]*(i<4 ? 100:1)}}
        case .texture:return f.texture
        case .fixed:return f.fixed
        case .model:return f.model
        }
    }
}

func readFeatures(_ path:String)throws->[Features] {
    let decoder=JSONDecoder()
    return try Data(contentsOf:URL(fileURLWithPath:path)).split(separator:10).map{try decoder.decode(Features.self,from:Data($0))}
}
struct Interval:Decodable {
    var start,end,x,y:Double
    var target:CGPoint {CGPoint(x:x,y:y)}
}

func compareVideo(_ features:[Features],_ labels:[Interval]) throws {
    let frames = try features.map{f -> (Double,Features) in
        guard let suffix=f.id.split(separator:"@").last,let time=Double(suffix) else {throw ReplayError.badInput}
        return (time,f)
    }
    guard labels.count>=10,zip(labels,labels.dropFirst()).allSatisfy({$0.end<=$1.start}),
          zip(frames,frames.dropFirst()).allSatisfy({$0.0<$1.0}) else {throw ReplayError.badInput}
    let train = Array(labels.prefix(9))
    let groups = train.map{a in frames.filter{$0.0 >= a.start+0.5 && $0.0<a.end-0.1}.map{$0.1}}
    let poses = groups.compactMap{HeadPose.baseline($0.compactMap{$0.sample.pose})}
    let oldGroups = groups.enumerated().map{i,g in g.compactMap{f->PoseAdjustment.Sample? in
        guard let pose=f.sample.pose,let row=f.eye else {return nil}
        return PoseAdjustment.Sample(row:row,pose:pose,anchor:i,readout:f.sample.readout)
    }}
    guard let origin=HeadPose.baseline(poses) else {throw ReplayError.badInput}
    let seats=FollowSeats(origin:origin)
    let old=ScreenMap(oldGroups.map{$0.map(\.row)},targets:train.map(\.target))
    let drift=old.map{FollowDrift(groups:oldGroups,map:$0,origin:origin)}
    let advisor=PoseAdvisor(groups:oldGroups,targets:train.map(\.target))
    var cue=PoseCue()
    var tracker=FollowPoseTracker()
    var rings=Array(repeating:FollowTracker(),count:Method.allCases.count+2)
    var gates=Array(repeating:ReferenceMotion(),count:Method.allCases.count)
    let fits=Method.allCases.map{method -> (VerticalMap?,VerticalMap?) in
        func fit(_ label:KeyPath<Interval,Double>)->VerticalMap? {
            VerticalMap(groups.indices.compactMap{i in
                let rows=groups[i].compactMap(method.input)
                return rows.count<6 ? nil:PoseAnchor(v:robust(rows),y:train[i][keyPath:label])
            })
        }
        return (fit(\.x),fit(\.y))
    }
    print("time,target,method,show,hit,absoluteY,pitchChange,x,y,action")
    for (time,f) in frames where time>=train.last!.end {
        let eye=f.sample
        let a=labels.dropFirst(9).first{time >= $0.start+0.5 && time<$0.end-0.1}
        var points=[CGPoint?]()
        if let old,let drift {
            points.append(tracker.observeEye(eye,map:old,drift:drift,seats:seats,at:time,aspect:1.6))
        } else {points.append(nil)}
        for (i,method) in Method.allCases.enumerated() {
            let input=method.input(f)
            guard let pose=eye.pose else {gates[i]=ReferenceMotion();points.append(nil);continue}
            guard gates[i].accepts(pose,relativeTo:origin,at:time,follow:true),
                  drift?.supported(pose,near:origin,aspect:1.6) ?? true,
                  let x=fits[i].0?.predict(input),let y=fits[i].1?.predict(input) else {points.append(nil);continue}
            points.append(CGPoint(x:x,y:y))
        }
        let blend=Method.blend.compactMap{points[$0+1]}
        points.append(blend.count==3 ? CGPoint(x:average(blend.map{Double($0.x)}),y:average(blend.map{Double($0.y)})):nil)
        for (j,p) in points.enumerated(){
            let ring=rings[j].observe(p,at:time,aspect:1.6)
            let corrected = j==0 ? cue.apply(original:ring,votes:advisor?.predict(eye),pose:eye.pose,
                                              origin:origin,time:time,aspect:1.6):nil
            guard let a else {continue}
            let err=ring.map{abs($0.y-a.y)} ?? -1
            let name = j==0 ? (old == nil ? "noFit":"map213"):(j==points.count-1 ? "blend":Method.allCases[j-1].rawValue)
            let delta = eye.pose.map{($0.pitch-origin.pitch)*180/Double.pi} ?? .nan
            print("\(time),\(a.start),\(name),\(ring == nil ? 0:1),\(err>=0 && err<0.015 ? 1:0),\(err),\(delta),\(ring?.x ?? .nan),\(ring?.y ?? .nan),raw")
            if let c=corrected {
                let e=c.point.map{abs($0.y-a.y)} ?? -1
                print("\(time),\(a.start),guarded,\(c.point == nil ? 0:1),\(e>=0 && e<0.015 ? 1:0),\(e),\(delta),\(c.point?.x ?? .nan),\(c.point?.y ?? .nan),\(c.action.rawValue)")
            }
        }
    }
}

// Coordinates for this photo dataset are target indices, not physical pixels.
// Each test photo is an independent cold start. There is no temporal filter.
func comparePhotos(_ features:[Features])throws {
    var photos=[Int:[Int:[Int:Features]]]()
    for f in features {
        let id=f.id.split(separator:".")[0].split(separator:"_").compactMap{Int($0)}
        guard id.count==3,(0...12).contains(id[1]),(0...20).contains(id[2]),
              photos[id[0]]?[id[1]]?[id[2]]==nil else {throw ReplayError.badInput}
        photos[id[0],default:[:]][id[1],default:[:]][id[2]]=f
    }
    print("person,pose,target,method,prediction,pitchChange")
    let anchors=[0,3,6,7,10,13,14,17,20]
    for id in photos.keys.sorted() {
        let rows=photos[id]!
        guard let center=rows[0],center.count==21,
              let b=HeadPose.baseline(anchors.compactMap{center[$0]?.sample.pose}) else {throw ReplayError.badInput}
        let old = ScreenMap(anchors.map{k in center[k]!.eye.map{[$0]} ?? []},
                            targets:anchors.map{k in CGPoint(x:0.1+Double(k%7)*0.8/6,y:0.1+Double(k/7)*0.4)})
        func fit(_ pairs:[(Int,Int)])->[VerticalMap?] {
            Method.allCases.map {method in
                let training=pairs.compactMap{hp,k->PoseAnchor? in
                    guard let photo=rows[hp]?[k],let v=method.input(photo) else {return nil}
                    return PoseAnchor(v:v,y:Double(k/7))
                }
                return training.count==pairs.count ? VerticalMap(training):nil
            }
        }
        let base=anchors.map{(0,$0)}
        let models=fit(base)
        // Same extra four targets in both plans. Never use them in the
        // matched evaluation, even when the other plan would allow it.
        let extra=[2,18,4,16]
        let still=fit(base+extra.map{(0,$0)})
        let varied=fit(base+Array(zip([1,2,3,4],extra)))
        for hp in rows.keys.sorted() {
            let group=rows[hp]!
            guard group.count==21 else {throw ReplayError.badInput}
            for k in 0..<21 where hp != 0 || !anchors.contains(k) {
                let f=group[k]!
                let pitch=f.sample.pose.map{($0.pitch-b.pitch)*180/Double.pi} ?? .nan
                func report(_ name:String,_ value:Double?) {
                    print("\(id),\(hp),\(k),\(name),\(value ?? .nan),\(pitch)")
                }
                // Report eligibility separately. A single image cannot show a ring.
                let supported=f.sample.pose.map{ReferenceMotion.inRange($0,relativeTo:b)} ?? false
                report("inRange",supported ? 1:0)
                let p=f.eye.flatMap{old?.projected($0)}
                report("map213",p.map{($0.y-0.1)/0.4})
                func estimates(_ methods:[VerticalMap?])->[Double?] {
                    Method.allCases.indices.map{i in methods[i]?.predict(Method.allCases[i].input(f))}
                }
                func blend(_ values:[Double?])->Double? {
                    let inputs=Method.blend.compactMap{values[$0]}
                    return inputs.count==3 ? average(inputs):nil
                }
                let values=estimates(models)
                for i in values.indices {report(Method.allCases[i].rawValue,values[i])}
                report("blend",blend(values))
                // A coarse vertical hint only, never a click. Keep the old
                // range test visible in the results. Agreement cannot prove truth.
                let votes=Method.blend.compactMap{values[$0]}
                if votes.count == 3,let lo=votes.min(),let hi=votes.max(),
                   hi-lo<0.5, let y=blend(values),(-0.25...2.25).contains(y) {
                    report("agree",y)
                } else {report("agree",nil)}
                if hp>=5 {
                    report("still13",blend(estimates(still)))
                    report("varied13",blend(estimates(varied)))
                }
            }
        }
    }
}
