// Render only synthetic inputs to memory. No NSApplication, device or screen.
import Foundation
import CoreGraphics
import CoreText

@main struct Preview {
    typealias R = RingTrial
    static let size = R.size
    static let blue = CGColor(red:0.19,green:0.82,blue:1,alpha:1)
    static let white = CGColor(gray:0.97,alpha:1)
    static let dim = CGColor(red:0.60,green:0.70,blue:0.81,alpha:1)
    static let ink = CGColor(red:0.10,green:0.16,blue:0.24,alpha:1)
    static let orange = CGColor(red:1,green:0.55,blue:0.15,alpha:1)

    static func text(_ c:CGContext,_ s:String,_ x:Double,_ y:Double,_ pts:Double,_ color:CGColor,
                     bold:Bool = false,center:Bool = false) {
        let font = CTFontCreateWithName((bold ? "PingFangSC-Semibold":"PingFangSC-Regular") as CFString,pts,nil)
        let attrs: [NSAttributedString.Key:Any] = [
            .init(kCTFontAttributeName as String):font,.init(kCTForegroundColorAttributeName as String):color]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string:s,attributes:attrs))
        let width = CTLineGetTypographicBounds(line,nil,nil,nil)
        c.saveGState()
        c.translateBy(x:x-(center ? width/2:0),y:y)
        c.scaleBy(x:1,y:-1)
        c.textMatrix = .identity
        c.textPosition = .zero
        CTLineDraw(line,c)
        c.restoreGState()
    }
    static func oldRing(_ c:CGContext,_ p:CGPoint) {
        // Reproduce FollowRing's concentric borders without starting SwiftUI.
        let d = size.height*0.092, w = d*0.065
        for (width,color) in [(w+6,CGColor(gray:0,alpha:0.55)),(w+3,white),
                              (w,CGColor(red:0.02,green:0.39,blue:1,alpha:1))] {
            c.setStrokeColor(color); c.setLineWidth(width)
            c.strokeEllipse(in:CGRect(x:p.x-d/2,y:p.y-d/2,width:d,height:d))
        }
    }

    static func main() {
        let w = Int(size.width), h = Int(size.height)
        let c = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                          space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.translateBy(x:0,y:size.height); c.scaleBy(x:1,y:-1)
        let bounds = CGRect(origin:.zero,size:size)
        func dot(_ p:CGPoint) {
            c.setFillColor(orange); c.fillEllipse(in:CGRect(x:p.x-5,y:p.y-5,width:10,height:10))
        }
        func chapter(_ number:Int,_ title:String,_ hint:String,_ ticks:Int, compare:Bool = false,
                     speed:Int = 1,_ source:(Int)->CGPoint) {
            let frames = Dictionary(uniqueKeysWithValues:R.run(ticks,source).map { ($0.tick,$0) })
            let light = number == 4 || number == 5 || number == 8
            let fg = light ? ink:white
            let secondary = light ? CGColor(gray:0.35,alpha:1):dim
            let accent = light ? CGColor(red:0.02,green:0.33,blue:0.70,alpha:1):blue
            c.setFillColor(light ? CGColor(gray:0.98,alpha:1):CGColor(red:0.035,green:0.076,blue:0.14,alpha:1))
            c.fill(bounds)
            text(c,"GAZELAB     /     2.15                                   合成轨迹    ·    离线演示",74,80,23,accent,bold:true)
            text(c,"0\(number)     \(title)",72,161,46,fg,bold:true)
            text(c,hint,74,801,25,secondary)
            if compare {
                c.setFillColor(secondary.copy(alpha:0.32)!)
                c.fill(CGRect(x:720,y:225,width:1,height:460))
                for offset in [0.0,680] {
                    text(c,offset == 0 ? "旧版":"2.15",380+offset,667,24,secondary,bold:true,center:true)
                    if number == 4 || number == 5 {
                        for (j,s) in ["远山映着晨光","林间起了薄雾","溪流绕过石桥","岸边停着小船","微风吹动树叶","鸟鸣逐渐清晰","天光落进山谷"].enumerated() {
                            text(c,s,380+offset,386+Double(j)*22,18,fg)
                        }
                    } else if number == 3 {
                        text(c,"读一段文字，视线也会来回移动。",380+offset,389,26,fg,center:true)
                    } else if number == 6 {
                        text(c,"甲   乙",396+offset,386,16,fg,center:true)
                    } else {
                        text(c,"注视",380+offset,388,22,fg,center:true)
                    }
                }
            } else if number <= 2 {
                for (x,y,s) in [(380.0,380.0,"出发"),(1030,500,"落点")] {
                    text(c,s,x,y+11,30,fg,bold:true,center:true)
                }
            }
            let bg = c.makeImage()!
            for i in 0..<(ticks*speed) {
                autoreleasepool {
                    c.saveGState()
                    c.translateBy(x:0,y:size.height); c.scaleBy(x:1,y:-1)
                    c.draw(bg,in:bounds)
                    c.restoreGState()
                    if let f = frames[i/speed] {
                        c.saveGState()
                        if compare {
                            oldRing(c,f.old); dot(f.input)
                            c.translateBy(x:680,y:0)
                        }
                        let time = Double(i)/Double(speed*60)
                        let shape = RingContour(motion:f.motion,at:time,size:size)!
                        shape.paint(in:c,approximate:number == 8 && i >= 144)
                        if compare { dot(f.input) }
                        c.restoreGState()
                    }
                    c.setFillColor(accent)
                    c.fill(CGRect(x:74,y:841,width:1292*Double(i+1)/Double(ticks*speed),height:3))
                    FileHandle.standardOutput.write(Data(bytesNoCopy:c.data!,count:h*w*4,deallocator:.none))
                }
            }
        }
        let jump: (Int)->CGPoint = { $0 < 60 ? R.base:CGPoint(x:1030,y:500) }
        chapter(1,"远距离切换","正常速度    ·    第一次跳变暂隐，确认后拉伸，停稳后收成圆环。",132,jump)
        chapter(2,"拉伸与回收","六倍慢放    ·    与上一段为同一次移动。",31,speed:6) { jump($0+53) }
        chapter(3,"同一行反复扫读","橙点是模拟输入。左右使用同一条轨迹，留意第二次折返后的变化。",204,compare:true,R.scan)
        chapter(4,"换行回跳","每行向右扫过 120 点，再返回下一行。横向折返减缓，纵向仍跟随。",240,compare:true,R.lines)
        chapter(5,"读几个字，停一下","每行停五次，每次 0.2 秒。跳回行首时，两个版本都要等下一次读数确认。",360,compare:true) {
            R.stepped($0,dwell:12)
        }
        chapter(6,"相邻目标","两个位置相距 32 点，每处停 0.4 秒。橙点只在演示中显示。",192,compare:true) {
            CGPoint(x:380+($0/24%2 == 1 ? 32:0),y:380)
        }
        chapter(7,"小幅波动与慢移","先模拟原地波动，再以每秒 45 点缓慢右移，最后停住。",336,compare:true) {
            if $0 < 120 { return R.wobble($0) }
            return CGPoint(x:380+Double(min($0-120,160))*0.75,y:380)
        }
        chapter(8,"近距离移动与边界","贴边时小蓝点指示位置。最后的虚线代表位置可能偏移。",204) {
            switch $0 {
            case 0..<42: return R.base
            case 42..<82: return CGPoint(x:444,y:380)
            case 82..<144: return CGPoint(x:1428,y:20)
            default: return CGPoint(x:780,y:440)
            }
        }
    }
}
