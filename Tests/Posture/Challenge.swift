import Foundation

// Single-image eligibility, without claiming to have temporal evidence.
// Repeat the protocol with alternate calibration poses to test sensitivity.
func routes(_ samples:[Features]) throws {
    var people=[Int:[Int:[Int:Features]]]()
    for f in samples {
        let ids=f.id.split(separator:".")[0].split(separator:"_").compactMap{Int($0)}
        guard ids.count==3 else {throw ReplayError.badInput}
        people[ids[0],default:[:]][ids[1],default:[:]][ids[2]]=f
    }
    let anchors=[0,3,6,7,10,13,14,17,20]
    func target(_ i:Int)->CGPoint {CGPoint(x:0.1+Double(i%7)*0.8/6,y:0.1+Double(i/7)*0.4)}
    let targets=anchors.map(target)
    print("person,base,pose,k,pitch,shift,range,ox,oy,bx,by,adjust,recover,ex,ey,fx,fy,mx,my,newY")
    for id in people.keys.sorted() {
        let poses=people[id]!
        for base in poses.keys.sorted() {
            let g=anchors.enumerated().map{index,k -> [PoseAdjustment.Sample] in
                guard let f=poses[base]?[k]?.sample,let p=f.pose,let r=f.row else {return []}
                return [.init(row:r,pose:p,anchor:index,readout:f.readout)]
            }
            guard let ref=HeadPose.baseline(g.flatMap{$0.map(\.pose)}) else {continue}
            let advisor=PoseAdvisor(groups:g,targets:targets)
            let old=ScreenMap(g.map{$0.map(\.row)},targets:targets)
            for h in poses.keys.sorted() where h != base {
                for k in 0..<21 {
                    guard let f=poses[h]?[k]?.sample else {throw ReplayError.badInput}
                    let p=f.pose, o=f.row.flatMap{old?.projected($0)}, v=advisor?.predict(f)
                    let ok=p.map{ReferenceMotion.inRange($0,relativeTo:ref)} ?? false
                    let pitch=p.map{($0.pitch-ref.pitch)*180 / Double.pi} ?? .nan
                    let shift=p.map{hypot($0.center.x-ref.center.x,$0.center.y-ref.center.y)/ref.span} ?? .nan
                    var adjust=false, recover=false
                    if let v,let p {
                        recover = !ok && PoseCue.recovery(v,pose:p,base:ref,aspect:1.6)
                        if ok,let o,PoseCue.eligible(p,base:ref) {
                            adjust=PoseCue.separation(o,v.fixed,v.model,v.blend,eye:v.eye,aspect:1.6) != nil
                        }
                    }
                    func xy(_ a:CGPoint?)->String {"\(a?.x ?? .nan),\(a?.y ?? .nan)"}
                    let y=o.map{point in adjust ? (v?.suggestedY(keeping:point) ?? point.y):point.y}
                    print("\(id),\(base),\(h),\(k),\(pitch),\(shift),\(ok ? 1:0),\(xy(o)),\(xy(v?.blend)),\(adjust ? 1:0),\(recover ? 1:0),\(xy(v?.eye)),\(xy(v?.fixed)),\(xy(v?.model)),\(y ?? .nan)")
                }
            }
        }
    }
}
