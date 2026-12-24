import Foundation

// A short history of *shown* stable marks, never raw camera coordinates.
// Nil transitions close intervals when the user starts to look elsewhere.
struct SpokenReference {
    struct Target:Equatable {
        let mark:GazeReference
        let window:WindowTarget
        let point:CGPoint
        let control:ControlTarget?
        func matches(_ other:Self)->Bool {
            mark == other.mark && window == other.window && control == other.control
        }
    }
    struct Hold {
        let target:Target
        let word:Double
        var until:Double {word+2.6}
    }
    private var history = [(time:Double,target:Target?)]()
    private var lastWord = -Double.infinity
    mutating func record(_ target:Target?,at time:Double) {
        guard time.isFinite else {return}
        if let last = history.last,time < last.time {history.removeAll()}
        history.removeAll {time-$0.time > 2.0}
        history.append((time,target))
    }
    mutating func resolve(word:Double,at time:Double)->Hold? {
        guard word.isFinite,time >= word,time-word <= 1.6,word > lastWord+0.55 else {return nil}
        lastWord = word
        // Demand two recent confirmations immediately before the spoken 这.
        // Never snap to a different target that first appeared during ASR delay.
        let recent = history.filter {$0.time <= word && word-$0.time <= 0.24}
        guard recent.count >= 2,let last = recent.last,word-last.time <= 0.14,
              let target = last.target,let prior = recent.dropLast().last,
              last.time-prior.time <= 0.15,prior.target?.matches(target) == true,
              target.window.frame.contains(target.point) else {return nil}
        switch target.mark {
        case .control(let rect):
            guard let item = target.control,item.rect == rect,item.owner == target.window.pid,
                  rect.contains(target.point) else {return nil}
        case .area,.sightline:guard target.control == nil else {return nil}
        }
        return Hold(target:target,word:word)
    }
}
