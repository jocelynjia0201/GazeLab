import Cocoa

// Separate application. Ordinary AppKit controls, no custom accessibility
// methods. Nothing is written outside the temporary test directory.
final class Fixture:NSObject, NSApplicationDelegate {
    let button = NSButton(title:"实验按钮",target:nil,action:nil)
    let neighbor = NSButton(title:"相邻按钮",target:nil,action:nil)
    let field = NSTextField()
    var window:NSWindow!
    var hits = 0, wrong = 0
    func signal(_ message:String) {print(message);fflush(stdout)}
    @objc func clicked(_ b:NSButton) {
        if b === button {hits += 1} else {wrong += 1}
        signal("clicks \(hits) neighbor \(wrong)")
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let screen = NSScreen.screens.first,
              CGEventSource.secondsSinceLastEventType(.combinedSessionState,eventType:.keyDown) > 8,
              CGEventSource.secondsSinceLastEventType(.combinedSessionState,eventType:.leftMouseDown) > 8 else {exit(77)}
        let x = screen.frame.minX + 80, y = screen.frame.minY + 80
        window = NSWindow(contentRect:NSRect(x:x,y:y,width:370,height:220),styleMask:[.titled],backing:.buffered,defer:false)
        window.hasShadow = false
        window.ignoresMouseEvents = false
        let content = window.contentView!
        for (i,b) in [button,neighbor].enumerated() {
            b.frame = CGRect(x:42,y:134-i*46,width:230,height:42)
            b.bezelStyle = .regularSquare
            b.target = self;b.action = #selector(clicked(_:))
            b.setAccessibilityIdentifier("probe-\(i)")
            content.addSubview(b)
        }
        field.frame = CGRect(x:42,y:26,width:230,height:40)
        field.setAccessibilityIdentifier("probe-field")
        content.addSubview(field)
        window.initialFirstResponder = button
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        window.titlebarAppearsTransparent = false
        window.title = "GazeLab · 本机点选检查 · 自动关闭"
        NSApp.activate(ignoringOtherApps:true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(button)
        DispatchQueue.main.asyncAfter(deadline:.now()+0.6) {
            let points = [self.button as NSView,self.neighbor,self.field].flatMap { v -> [Int] in
                let p = self.window.convertToScreen(v.convert(v.bounds,to:nil))
                return [Int(p.midX),Int(screen.frame.maxY-p.midY)]
            }
            self.signal(points.map(String.init).joined(separator:" "))
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+24) {exit(0)}
        _ = NotificationCenter.default.addObserver(forName:NSApplication.didResignActiveNotification,object:nil,queue:.main) { _ in exit(78) }
        DispatchQueue.global().async {
            while let command = readLine() {
                DispatchQueue.main.async {
                    if command == "verify" {
                        let editor = self.field.currentEditor()
                        let focused = editor != nil && self.window.firstResponder === editor
                        self.signal("verified \(self.hits) \(self.wrong) \(focused) \(editor?.selectedRange.length ?? -1) key \(self.window.isKeyWindow)")
                    }
                    if command == "stop" {exit(0)}
                }
            }
        }
    }
}
#if !DEVICECHECK
@main enum FixtureMain {
    @MainActor static func main() {
        guard CGSessionCopyCurrentDictionary() != nil else {exit(77)}
        let app = NSApplication.shared, delegate = Fixture()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate){app.run()}
    }
}
#endif
