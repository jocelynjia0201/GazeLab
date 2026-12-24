import Foundation

// A separate, symmetric top/bottom check within each column. The original
// four-way classifier can give large weights to horizontal eye movements.
// Project only repeatable vertical differences, separately for each eye.
struct RowCheck {
    private struct Component {
        let index:Int
        let midpoint, slope:Double
    }
    private var eyes = [[Component]]()

    init?(column:Int, first:[Vec], repeatPoints:[Vec], scan:[Vec], samples:[[Vec]]) {
        let top = column, bottom = column+2
        guard [first,repeatPoints,scan].allSatisfy({ $0.count == 4 && $0.allSatisfy { $0.count == 84 } }) else {return nil}
        for eye in 0..<2 {
            var parts = [Component]()
            var strength = 0.0
            let start = 4+eye*40
            for k in [1+eye*2]+Array(start..<(start+40)) {
                let d1 = first[bottom][k]-first[top][k]
                let d2 = repeatPoints[bottom][k]-repeatPoints[top][k]
                let ds = scan[bottom][k]-scan[top][k]
                // Browsing can corroborate direction but cannot move either center.
                guard d1*d2 > 0, d1*ds > 0 else {continue}
                let a = (first[top][k]+repeatPoints[top][k])/2
                let b = (first[bottom][k]+repeatPoints[bottom][k])/2
                let noise = (k<4 ? 0.00006 : 0.012)
                    + 0.5*average(samples[top].map { pow($0[k]-a,2) })
                    + 0.5*average(samples[bottom].map { pow($0[k]-b,2) })
                let separation = min(abs(d1),abs(d2))
                guard separation*separation > noise else {continue}
                let weight = (k<4 ? 7.0:1.0) * separation*separation/noise
                parts.append(Component(index:k,midpoint:(a+b)/2,slope:weight*2/(b-a)))
                strength += weight
            }
            guard strength >= 4 else {return nil}
            eyes.append(parts.map { Component(index:$0.index,midpoint:$0.midpoint,slope:$0.slope/strength) })
        }
    }

    // -1 and +1 correspond to the calibrated top and bottom respectively.
    func row(for v:Vec) -> (number:Int, strength:Double)? {
        let scores = eyes.map { parts in
            parts.reduce(0.0) { $0 + (v[$1.index]-$1.midpoint)*$1.slope }
        }
        guard scores.allSatisfy({abs($0) >= 0.35 && abs($0) <= 1.9}),
              scores[0]*scores[1] > 0 else {return nil}
        return (scores[0] < 0 ? 0:1, min(abs(scores[0]),abs(scores[1])))
    }
}
