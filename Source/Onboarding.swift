#if TRACKING_ONLY || TRACKING_TEST || SELFTEST
import AppKit
import AVFoundation
import ApplicationServices

struct OnboardingStore {
    let defaults: UserDefaults
    let key: String

    init(defaults: UserDefaults = .standard, key: String = "GazeLab.tracking.onboardingCompleted") {
        self.defaults = defaults
        self.key = key
    }

    var completed: Bool { defaults.bool(forKey: key) }
    func complete() { defaults.set(true, forKey: key) }
}

enum SetupPermission: Int, CaseIterable {
    case camera, screen, controls

    func title(scoped: Bool) -> String {
        switch self {
        case .camera: return "摄像头"
        case .screen: return "屏幕录制"
        case .controls: return scoped ? "系统与 App 保护覆盖" : "辅助功能"
        }
    }

    var detail: String {
        switch self {
        case .camera: return "开启眼动追踪蓝圈"
        case .screen: return "供 MCP 客户端截取注视处局部图"
        case .controls: return "供 MCP 客户端只读注视的按钮名"
        }
    }

    func settingsURL(scoped: Bool) -> URL {
        let pane: String
        switch self {
        case .camera: pane = "Privacy_Camera"
        case .screen: pane = "Privacy_ScreenCapture"
        case .controls: pane = scoped ? "Privacy" : "Privacy_Accessibility"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane)!
    }
}

struct OnboardingPermissions: Equatable {
    var camera: AVAuthorizationStatus = .notDetermined
    var screen = false
    var controls = false

    // Polling has no access to the request or open-settings actions.
    static func snapshot(
        camera: () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .video) },
        screen: () -> Bool = { CGPreflightScreenCaptureAccess() },
        trusted: () -> Bool = { AXIsProcessTrusted() },
        scoped: Bool = VoiceAccess.scoped,
        allows: (String, Bool) -> Bool = { VoiceAccess.allows($0, prompt: $1) }
    ) -> Self {
        let controls = trusted() || (scoped && (allows("com.apple.finder", false) || allows("com.apple.Terminal", false)))
        return Self(camera: camera(), screen: screen(), controls: controls)
    }

    func granted(_ permission: SetupPermission) -> Bool {
        switch permission {
        case .camera: return camera == .authorized
        case .screen: return screen
        case .controls: return controls
        }
    }

    func buttonTitle(_ permission: SetupPermission) -> String? {
        if granted(permission) { return nil }
        if permission == .camera { return camera == .notDetermined ? "允许" : "去设置" }
        return "去开启"
    }

    var needsPermissions: Bool { !screen || !controls }
    var summary: String {
        "屏幕录制 \(screen ? "✓" : "未开") · 控件读取 \(controls ? "✓" : "未开")" +
            (needsPermissions ? " — 点此补充授权" : "")
    }
}

struct OnboardingModel {
    enum Step: Int, CaseIterable { case welcome = 1, permissions, usage }
    enum Mode: Equatable { case onboarding(Step), main }
    private let store: OnboardingStore
    private(set) var mode: Mode
    private(set) var permissions = OnboardingPermissions()
    private(set) var guide: SetupPermission?

    init(store: OnboardingStore) {
        self.store = store
        mode = store.completed ? .main : .onboarding(.welcome)
    }

    var pollsPermissions: Bool { mode == .main || mode == .onboarding(.permissions) }

    mutating func show(_ step: Step) {
        mode = .onboarding(step)
        guide = nil
    }

    mutating func reopen() { show(.welcome) }
    mutating func jumpToPermissions() { show(.permissions) }

    mutating func previous() {
        switch mode {
        case .onboarding(.usage): show(.permissions)
        case .onboarding(.permissions): show(.welcome)
        default: break
        }
    }

    mutating func skip() {
        store.complete()
        guide = nil
        mode = .main
    }

    func primaryTitle(saved: Bool) -> String {
        switch mode {
        case .onboarding(.welcome): return "开始设置"
        case .onboarding(.permissions): return "下一步"
        case .onboarding(.usage): return saved ? "进入主界面" : "开始校准"
        case .main: return ""
        }
    }

    // True only for the explicit first calibration action.
    mutating func next(saved: Bool) -> Bool {
        switch mode {
        case .onboarding(.welcome): show(.permissions)
        case .onboarding(.permissions): show(.usage)
        case .onboarding(.usage): skip(); return !saved
        case .main: break
        }
        return false
    }

    mutating func expand(_ permission: SetupPermission) {
        guard mode == .onboarding(.permissions), permission != .camera, !permissions.granted(permission) else { return }
        guide = permission
    }

    mutating func update(_ snapshot: OnboardingPermissions) {
        permissions = snapshot
        if let guide, snapshot.granted(guide) { self.guide = nil }
    }
}

struct MainControlState {
    let ready: Bool
    let saved: Bool

    var bannerTitle: String {
        if ready { return "视线追踪已激活" }
        return saved ? "就绪 · 已记住上次校准" : "等待首次校准"
    }
    var bannerSubtitle: String {
        ready ? "蓝圈正实时跟随你的视线，配合看屏助手直接说话即可。" : "拨开下方「眼动追踪」即可启动屏幕蓝圈。"
    }
    var trackingSubtitle: String {
        if ready { return "液态蓝圈运行中 · 按 Esc 随时停止" }
        return saved ? "已记住校准 ✓ · 开启即显示蓝圈" : "尚未校准 · 开启时将先进行一次校准"
    }
    var calibrationTitle: String { saved ? "重新校准" : "开始首次校准" }
    var primaryCalibration: Bool { !saved }
}

enum AppDragItem {
    static var file: NSURL { Bundle.main.bundleURL as NSURL }
}
#endif

#if TRACKING_ONLY || TRACKING_TEST
private enum Optic {
    static func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16)/255, green: CGFloat((hex >> 8) & 255)/255,
                blue: CGFloat(hex & 255)/255, alpha: alpha)
    }
    static let cyan = rgb(0x38BDF8)
    static let slate = rgb(0x94A3B8)
    static let ice = rgb(0xE0F2FE)

    static func glow(_ color: NSColor, at point: NSPoint, radius: CGFloat) {
        NSGradient(starting: color, ending: color.withAlphaComponent(0))?
            .draw(fromCenter: point, radius: 0, toCenter: point, radius: radius, options: [])
    }

    static func surface(_ bounds: NSRect, radius: CGFloat, fill: NSColor, border: NSColor?,
                        primary: Bool = false, active: Bool = false, flipped: Bool) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        if primary {
            NSGradient(starting: rgb(0x2563EB), ending: rgb(0x06B6D4))?.draw(in: rect, angle: flipped ? 25 : -25)
        } else {
            fill.setFill()
            path.fill()
        }
        let top = flipped ? rect.minY : rect.maxY-1
        NSColor.white.withAlphaComponent(primary ? 0.28 : 0.09).setFill()
        NSRect(x: rect.minX, y: top, width: rect.width, height: 1).fill()
        NSGraphicsContext.restoreGraphicsState()
        if let border {
            if active {
                let shadow = NSShadow()
                shadow.shadowOffset = .zero
                shadow.shadowColor = cyan
                shadow.shadowBlurRadius = 6
                shadow.set()
            }
            border.setStroke()
            path.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

final class AppDragSourceView: NSView, NSDraggingSource {
    private let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path)
    private let caption = "按住拖进系统设置"

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: AppDragItem.file)
        let point = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: point.x-20, y: point.y-20, width: 40, height: 40), contents: icon)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
        Optic.cyan.withAlphaComponent(0.10).setFill()
        path.fill()
        Optic.cyan.withAlphaComponent(0.85).setStroke()
        path.lineWidth = 1.5
        path.setLineDash([4, 3], count: 2, phase: 0)
        path.stroke()
        icon.draw(in: NSRect(x: 9, y: 6, width: 24, height: 24))
        (caption as NSString).draw(at: NSPoint(x: 40, y: 10), withAttributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: Optic.ice
        ])
    }
}

// Keep the primary action distinct even while System Settings is key.
final class SetupButton: NSButton {
    var primary = false { didSet { needsDisplay = true } }

    private var caption: NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byWordWrapping
        let ink = isBordered ? (primary ? NSColor.white : Optic.rgb(0xE2E8F0)) :
            (isHighlighted ? Optic.cyan : Optic.rgb(0x7DD3FC))
        return NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: primary || controlSize == .large ? 13 : 12,
                                     weight: primary ? .semibold : .medium),
            .foregroundColor: ink.withAlphaComponent(isEnabled ? 1 : 0.5), .paragraphStyle: style
        ])
    }

    func captionSize(width: CGFloat) -> NSSize {
        let size = caption.boundingRect(with: NSSize(width: width, height: 1000),
                                        options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        if imagePosition == .imageOnly {
            image?.draw(in: NSRect(x: 4, y: 8, width: bounds.width-8, height: 8))
            return
        }
        if isBordered {
            Optic.surface(bounds, radius: 10, fill: .white.withAlphaComponent(isHighlighted ? 0.14 : 0.07),
                          border: primary ? nil : Optic.slate.withAlphaComponent(0.24),
                          primary: primary, flipped: isFlipped)
        }
        let height = captionSize(width: bounds.width).height
        caption.draw(with: NSRect(x: 0, y: floor((bounds.height-height)/2), width: bounds.width, height: height),
                     options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
}

private final class GazeIcon: NSView {
    private let orbit = CAShapeLayer()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NSWorkspace.shared.notificationCenter
        center.removeObserver(self)
        orbit.removeAllAnimations()
        guard window != nil else { return }
        wantsLayer = true
        orbit.frame = bounds
        orbit.path = CGPath(ellipseIn: bounds.insetBy(dx: bounds.width*0.09, dy: bounds.height*0.09), transform: nil)
        orbit.fillColor = nil
        orbit.strokeColor = Optic.cyan.withAlphaComponent(0.68).cgColor
        orbit.lineWidth = 1
        orbit.strokeEnd = 0.91
        layer?.addSublayer(orbit)
        center.addObserver(self, selector: #selector(updateMotion),
                           name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        updateMotion()
    }

    @objc private func updateMotion() {
        orbit.removeAnimation(forKey: "orbit")
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.toValue = Double.pi * 2
        turn.duration = 14
        turn.repeatCount = .infinity
        orbit.add(turn, forKey: "orbit")
    }

    override func draw(_ dirtyRect: NSRect) {
        let d = bounds.width
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        Optic.glow(Optic.rgb(0x2563EB, 0.65), at: center, radius: d/2)
        Optic.glow(Optic.cyan.withAlphaComponent(0.48), at: center, radius: d*0.34)
        NSGraphicsContext.saveGraphicsState()
        let glow = NSShadow()
        glow.shadowColor = Optic.cyan
        glow.shadowBlurRadius = d*0.09
        glow.shadowOffset = .zero
        glow.set()
        Optic.cyan.setStroke()
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: d*0.22, dy: d*0.22))
        ring.lineWidth = d*0.048
        ring.stroke()
        Optic.ice.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: d*0.42, dy: d*0.42)).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

private class ControlColumn: NSView {
    override var isFlipped: Bool { true }
    var width: CGFloat { frame.width }
    var bottom: CGFloat { frame.height }
    var fillColor: NSColor?
    var borderColor: NSColor?
    var cornerRadius: CGFloat = 0

    convenience init(width: CGFloat) {
        self.init(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        autoresizesSubviews = false
    }

    var highlighted = false

    override func draw(_ dirtyRect: NSRect) {
        guard let fillColor else { return }
        Optic.surface(bounds, radius: cornerRadius, fill: fillColor, border: borderColor,
                      active: highlighted, flipped: isFlipped)
    }

    func pad(_ amount: CGFloat) { frame.size.height += amount }

    func put(_ view: NSView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        view.frame = NSRect(x: x, y: y, width: w, height: h)
        addSubview(view)
        frame.size.height = max(bottom, y+h)
    }

    func append(_ column: ControlColumn, x: CGFloat) {
        put(column, x, bottom, column.width, column.bottom)
    }

    @discardableResult
    func text(_ value: String, size: CGFloat = 12, weight: NSFont.Weight = .regular,
              color: NSColor = Optic.rgb(0xCBD5E1), centered: Bool = false) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: value)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.alignment = centered ? .center : .left
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        let height = label.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000)).height
        put(label, 0, bottom, width, ceil(height)+2)
        return label
    }

    func divider() {
        let line = NSBox()
        line.boxType = .separator
        put(line, 0, bottom, width, 1)
    }

    func card(_ body: ControlColumn, highlighted: Bool = false, padding: CGFloat = 16) {
        let card = ControlColumn(width: width)
        card.cornerRadius = 12
        card.highlighted = highlighted
        card.borderColor = highlighted ? Optic.cyan.withAlphaComponent(0.60) : Optic.slate.withAlphaComponent(0.16)
        card.fillColor = highlighted ? Optic.cyan.withAlphaComponent(0.10) : .white.withAlphaComponent(0.05)
        card.pad(padding)
        card.append(body, x: 14)
        card.pad(padding)
        append(card, x: 0)
    }
}

private final class OpticBackdropView: ControlColumn {
    override func draw(_ dirtyRect: NSRect) {
        NSGradient(starting: Optic.rgb(0x0B1120), ending: Optic.rgb(0x090D18))?
            .draw(from: .zero, to: NSPoint(x: 0, y: bounds.height), options: [])
        Optic.glow(Optic.cyan.withAlphaComponent(0.22), at: NSPoint(x: bounds.midX, y: 0), radius: 300)
        Optic.glow(Optic.rgb(0x6366F1, 0.16), at: NSPoint(x: bounds.maxX, y: bounds.maxY), radius: 260)
    }
}

extension TrackingDelegate {
    private func button(_ title: String, _ action: Selector, primary: Bool = false, link: Bool = false) -> SetupButton {
        let button = SetupButton(title: title, target: self, action: action)
        button.isBordered = !link
        button.bezelStyle = .rounded
        button.font = .systemFont(ofSize: 12, weight: primary ? .semibold : .medium)
        button.primary = primary
        button.alignment = .center
        if link {
            button.cell?.wraps = true
            button.lineBreakMode = .byWordWrapping
        }
        return button
    }

    func makePage() -> NSView {
        let page = OpticBackdropView(width: Self.windowWidth)
        page.pad(47)
        page.divider()
        let body = ControlColumn(width: page.width-40)
        let state = MainControlState(ready: desktop.trackingReady, saved: desktop.hasSavedCalibration)
        switch onboarding.mode {
        case .main:
            let dot = ControlColumn(width: 8)
            dot.cornerRadius = 4
            dot.fillColor = state.ready ? .systemGreen : .tertiaryLabelColor
            page.put(dot, 153, 20, 8, 8)
            let name = NSTextField(labelWithString: "GazeLab")
            name.font = .systemFont(ofSize: 13, weight: .semibold)
            page.put(name, 166, 14, 72, 20)
            let help = button("?", #selector(openGuide))
            help.setAccessibilityLabel("使用与权限引导")
            help.isEnabled = !desktop.active
            help.toolTip = desktop.active ? "请先停止眼动追踪或校准" : "使用与权限引导"
            page.put(help, 332, 10, 28, 28)
            mainControls(body, state)
        case .onboarding(let step):
            var x: CGFloat = 158
            for target in OnboardingModel.Step.allCases {
                let selected = target == step
                let dot = button("", #selector(selectStep(_:)), link: true)
                dot.tag = target.rawValue
                dot.setAccessibilityLabel("第 \(target.rawValue) 步")
                dot.setAccessibilityValue(selected)
                let width: CGFloat = selected ? 24 : 8
                dot.image = NSImage(size: NSSize(width: width, height: 8), flipped: false) { rect in
                    (selected ? Optic.cyan : Optic.slate.withAlphaComponent(0.45)).setFill()
                    NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
                    return true
                }
                dot.imagePosition = .imageOnly
                page.put(dot, x, 12, width+8, 24)
                x += width+8
            }
            page.put(button("跳过", #selector(skipGuide), link: true), 316, 12, 44, 24)
            switch step {
            case .welcome:
                body.put(GazeIcon(), 122, body.bottom, 96, 96)
                body.pad(16)
                body.text("用眼神给 AI 指路", size: 24, weight: .bold, color: .labelColor, centered: true)
                body.pad(7)
                let intro = ControlColumn(width: 292)
                intro.text("在屏幕上绘制一道低延迟液态蓝圈，看着想问的内容，直接说「帮我看这里」。", size: 13, centered: true)
                body.append(intro, x: 24)
                body.pad(20)
                body.text("纯本机运行 · 不存画面 · Esc 随时关", centered: true)
            case .permissions:
                body.text("开启权限", size: 17, weight: .bold, color: .labelColor)
                body.pad(4)
                body.text("配合看屏助手（如 Skydive）只需开「摄像头」；后两项仅在接 MCP 客户端时按需开启。")
                for permission in SetupPermission.allCases { permissionCard(body, permission) }
            case .usage:
                body.text("三步就能用", size: 17, weight: .bold, color: .labelColor)
                body.pad(4)
                body.text("校准一次就会保存在本机，以后打开直接用。")
                let steps = [
                    ("校准一次", "看蓝点轻按一下空格，等 2 秒圆环走完"),
                    ("开启「眼动追踪」", "蓝圈跟随视线移动，按 Esc 随时停止"),
                    ("看着屏幕直接说", "看屏助手（如 Skydive）直接看蓝圈即可；支持 MCP 的工具再按需开启「MCP 接口」")
                ]
                for (index, item) in steps.enumerated() {
                    body.pad(10)
                    let row = ControlColumn(width: body.width-28)
                    let number = NSTextField(labelWithString: String(index+1))
                    number.font = .systemFont(ofSize: 14, weight: .bold)
                    number.alignment = .center
                    number.textColor = .white
                    let circle = ControlColumn(width: 24)
                    circle.cornerRadius = 12
                    circle.fillColor = Optic.rgb(0x2563EB)
                    circle.put(number, 0, 3, 24, 18)
                    row.put(circle, 0, 2, 24, 24)
                    let copy = ControlColumn(width: row.width-36)
                    copy.text(item.0, size: 13, weight: .semibold, color: .labelColor)
                    copy.pad(3)
                    copy.text(item.1)
                    row.put(copy, 36, 0, copy.width, copy.bottom)
                    body.card(row)
                }
            }
        }
        // The header and footer never participate in content measurement.
        let top: CGFloat = onboarding.mode == .onboarding(.permissions) ? 14 : floor((408-body.bottom)/2)
        page.put(body, 20, 48+top, body.width, body.bottom)
        page.pad(456-page.bottom)
        page.divider()
        if case .onboarding(let step) = onboarding.mode {
            if step != .welcome { page.put(button("上一步", #selector(previousStep)), 20, 471, 82, 34) }
            if step == .usage && !state.saved { page.put(button("稍后再校", #selector(skipGuide)), 138, 471, 88, 34) }
            let next = button(onboarding.primaryTitle(saved: state.saved), #selector(nextStep), primary: true)
            page.put(next, 236, 471, 124, 34)
        } else {
            calibrate.title = state.calibrationTitle
            calibrate.primary = state.primaryCalibration
            page.put(calibrate, 20, 469, 340, 38)
        }
        page.pad(Self.windowHeight-page.bottom)
        return page
    }

    private func permissionCard(_ body: ControlColumn, _ permission: SetupPermission) {
        body.pad(8)
        let row = ControlColumn(width: body.width-28)
        let copy = ControlColumn(width: row.width-84)
        let camera = permission == .camera
        let title = copy.text(permission.title(scoped: VoiceAccess.scoped), size: 13, weight: .semibold, color: .labelColor)
        let badgeWidth: CGFloat = camera ? 36 : 64
        let badgeBox = ControlColumn(width: badgeWidth)
        badgeBox.cornerRadius = 8
        badgeBox.fillColor = (camera ? NSColor.systemOrange : .secondaryLabelColor).withAlphaComponent(0.12)
        let badge = NSTextField(labelWithString: camera ? "必需" : "MCP 可选")
        badge.font = .systemFont(ofSize: 11, weight: .medium)
        badge.textColor = camera ? .systemOrange : .secondaryLabelColor
        badge.alignment = .center
        badgeBox.put(badge, 0, 1, badgeWidth, 15)
        title.sizeToFit()
        let x = title.frame.maxX+6
        if x+badgeWidth <= copy.width { copy.put(badgeBox, x, 1, badgeWidth, 17) }
        else { copy.put(badgeBox, 0, copy.bottom+2, badgeWidth, 17) }
        copy.pad(4)
        copy.text(permission.detail)
        row.append(copy, x: 0)
        if let title = onboarding.permissions.buttonTitle(permission) {
            let action = button(title, #selector(permissionClicked(_:)), primary: camera)
            action.tag = permission.rawValue
            row.put(action, row.width-76, floor((copy.bottom-32)/2), 76, 32)
        } else {
            let status = NSTextField(labelWithString: "✓ 已开启")
            status.font = .systemFont(ofSize: 12, weight: .medium)
            status.textColor = .systemGreen
            status.alignment = .center
            row.put(status, row.width-76, floor((copy.bottom-20)/2), 76, 20)
        }
        let expanded = onboarding.guide == permission
        if expanded {
            row.pad(6)
            row.divider()
            row.pad(6)
            let hint = permission == .screen ? "在系统设置里打开 GazeLab。若列表里没有它，" :
                "在系统设置里打开「\(permission.title(scoped: VoiceAccess.scoped))」，"
            row.text(hint + "按住下方图标拖出本窗口，放进弹出的系统设置列表。")
            row.pad(6)
            let y = row.bottom
            let drag = AppDragSourceView()
            drag.setAccessibilityLabel("按住拖进系统设置")
            row.put(drag, 0, y, 196, 36)
            row.put(button("访达定位", #selector(revealApp), link: true), row.width-72, y+3, 72, 30)
        }
        body.card(row, highlighted: expanded, padding: onboarding.guide == nil ? 14 : 8)
    }

    private func mainControls(_ body: ControlColumn, _ state: MainControlState) {
        func switchRow(_ title: String, _ subtitle: String, _ control: NSSwitch, color: NSColor) -> ControlColumn {
            let row = ControlColumn(width: body.width-28)
            let size = control.intrinsicContentSize
            let copy = ControlColumn(width: row.width-size.width-12)
            copy.text(title, size: 14, weight: .semibold, color: .labelColor)
            copy.pad(4)
            copy.text(subtitle, color: color)
            row.append(copy, x: 0)
            row.put(control, row.width-size.width, floor((copy.bottom-size.height)/2), size.width, size.height)
            return row
        }
        let banner = ControlColumn(width: body.width-28)
        let description = ControlColumn(width: banner.width-64)
        description.text(state.bannerTitle, size: 16, weight: .bold, color: Optic.ice)
        description.pad(5)
        description.text(state.bannerSubtitle)
        let height = max(50, description.bottom)
        banner.put(GazeIcon(), 0, floor((height-50)/2), 50, 50)
        banner.put(description, 64, floor((height-description.bottom)/2), description.width, description.bottom)
        body.card(banner)
        body.pad(14)
        let color: NSColor = state.ready ? .systemGreen : (state.saved ? .secondaryLabelColor : .systemOrange)
        body.card(switchRow("眼动追踪", state.trackingSubtitle, tracking, color: color), highlighted: state.ready)
        body.pad(12)
        let mcp = switchRow("MCP 助手接口", "给支持 MCP 的工具读取本机视线；看屏助手无需开启", mcpSwitch, color: .secondaryLabelColor)
        mcp.pad(9)
        mcp.divider()
        mcp.pad(8)
        let permissions = onboarding.permissions
        if permissions.needsPermissions {
            let link = button(permissions.summary, #selector(openPermissions), link: true)
            link.alignment = .left
            mcp.put(link, 0, mcp.bottom, mcp.width, link.captionSize(width: mcp.width).height+6)
        } else {
            mcp.text(permissions.summary, color: .systemGreen)
        }
        body.card(mcp, highlighted: desktop.mcpEnabled)
    }
}
#endif
