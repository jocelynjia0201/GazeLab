import Foundation

enum ChartAddress: Equatable {
    case unspecified, one(Int), ambiguous

    static func read(_ input:String, exact:Bool = false) -> Self {
        let t = String(input.filter { !$0.isPunctuation && !$0.isWhitespace }).uppercased()
        let names = ["左上","右上","左下","右下"]
        var indices = Set<Int>()
        for i in labels.indices {
            let words = [names[i],names[i]+"角",labels[i],letters[i]+"图","图"+letters[i]]
            if t == letters[i] || words.contains(where:{ exact ? t == $0:t.contains($0) }) {
                indices.insert(i)
            }
        }
        if indices.count == 1, let i = indices.first {return .one(i)}
        if !indices.isEmpty || ["左","右","上面","下面","第一张","第二张","第三张","第四张"].contains(where:t.contains) {return .ambiguous}
        return .unspecified
    }
}

extension Lab {
    var readyMessage:String {
        if mode == .idle {return "说「右下改成折线图」，也可以直接点图。"}
        return "看蓝框说「把这个柱状图变成折线图」。橙框请直接说位置。"
    }
    func chooseChart(_ index:Int) {
        guard canEdit, voiceCheck == nil else {return}
        act(awaitingChart ?? .toggle,index)
    }
    func handleVoice(_ text:String, command:Intent?, gaze:Int?) {
        if voiceCheck != nil {
            if let command {act(command,gaze)}
            return
        }
        let pending = awaitingChart
        cancelChoice()
        if let pending, case .one(let chart) = ChartAddress.read(text,exact:true) {
            act(pending,chart)
            return
        }
        guard let command else {
            note = text.contains("取消") ? "已取消" : "没有听清指令，未执行。"
            return
        }
        if command == .undo {act(command,nil);return}
        switch ChartAddress.read(text) {
        case .one(let chart): act(command,chart)
        case .ambiguous: note = "位置不明确，未执行。请只说一张图，例如「右下改成折线图」。"
        case .unspecified:
            if let gaze {act(command,gaze)}
            else if command == .bar || command == .line {waitForPosition(command)}
            else {act(command,nil)}
        }
    }
}
