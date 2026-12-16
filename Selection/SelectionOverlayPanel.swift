import AppKit
import QuartzCore

final class SelectionButton: NSButton {
    var onPress: ((Bool) -> Void)?
    private(set) var trackingPress = false
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        trackingPress = true
        onPress?(true)
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.15).cgColor
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let press = CABasicAnimation(keyPath: "transform.scale")
            press.fromValue = 1.0
            press.toValue = 0.94
            press.duration = 0.08
            press.fillMode = .forwards
            press.isRemovedOnCompletion = false
            layer?.add(press, forKey: "press")
        }
        defer {
            trackingPress = false
            onPress?(false)
            layer?.removeAnimation(forKey: "press")
            layer?.backgroundColor = nil
        }
        super.mouseDown(with: event)
    }
}

final class SelectionPanel: NSPanel {
    var onPress: ((Bool, Int) -> Void)?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private let toolbarWidth: CGFloat
    private var buttons: [SelectionButton] = []
    private var ruleButton: NSButton?
    private var ruleBundle: String?
    private var appName = ""
    private let feedback = NSStackView()
    private let feedbackLabel = NSTextField(labelWithString: "")
    private let feedbackIcon = NSImageView()
    var isTrackingPress: Bool { buttons.contains(where: { $0.trackingPress }) }

    init(target: AnyObject, action: Selector, style: SelectionStyle = SelectionStyle()) {
        let widths: [CGFloat] = style.actions.map { item in
            if style.compact { return 36 }
            return CGFloat((style.verification ? "验证复制" : item.title).count * 14 + 38)
        }
        let offersRules = !style.verification && target is SelectionCopyController
        toolbarWidth = widths.reduce(8, +) + (offersRules ? 28 : 0)
        let size = NSSize(width: toolbarWidth, height: 36)
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let rect = NSRect(origin: .zero, size: size)
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let controls: NSView
        if opaque {
            let box = NSBox(frame: rect)
            box.boxType = .custom
            box.borderWidth = 0
            box.fillColor = .windowBackgroundColor
            box.cornerRadius = 13
            controls = box
        } else {
            let material = NSVisualEffectView(frame: rect)
            material.material = .popover
            material.state = .active
            material.wantsLayer = true
            material.layer?.cornerRadius = 13
            material.layer?.masksToBounds = true
            controls = material
        }
        contentView = controls

        var left: CGFloat = 4
        for (item, width) in zip(style.actions, widths) {
            let title = style.verification ? "验证复制" : item.title
            let button = SelectionButton(title: style.compact ? "" : title, target: target, action: action)
            button.onPress = { [weak self] tracking in self?.onPress?(tracking, item.rawValue) }
            button.wantsLayer = true
            button.layer?.cornerRadius = 7
            button.setButtonType(.momentaryChange)
            XToolsAppKitCompat.applySelectionButtonBezel(to: button, reduceTransparency: opaque)
            button.tag = item.rawValue
            button.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)
            button.imagePosition = style.compact ? .imageOnly : .imageLeading
            button.imageHugsTitle = true
            button.toolTip = style.verification ? "复制到验证专用剪贴板" : item.title
            button.setAccessibilityLabel(button.toolTip)
            button.font = .systemFont(ofSize: 13, weight: .medium)
            button.refusesFirstResponder = true
            button.frame = NSRect(x: left, y: 0, width: width, height: size.height)
            controls.addSubview(button)
            buttons.append(button)
            left += width
        }
        if offersRules {
            let more = NSButton(image: NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "按应用控制")!,
                                target: self, action: #selector(showRules(_:)))
            more.frame = NSRect(x: left, y: 3, width: 28, height: 30)
            more.isBordered = false
            more.refusesFirstResponder = true
            controls.addSubview(more)
            ruleButton = more
        }
        feedback.orientation = .horizontal
        feedback.spacing = 6
        feedback.alignment = .centerY
        feedback.translatesAutoresizingMaskIntoConstraints = false
        feedbackLabel.font = .systemFont(ofSize: 13, weight: .medium)
        feedbackIcon.imageScaling = .scaleProportionallyDown
        feedback.addArrangedSubview(feedbackIcon)
        feedback.addArrangedSubview(feedbackLabel)
        controls.addSubview(feedback)
        NSLayoutConstraint.activate([
            feedback.centerXAnchor.constraint(equalTo: controls.centerXAnchor),
            feedback.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            feedbackIcon.widthAnchor.constraint(equalToConstant: 16),
            feedbackIcon.heightAnchor.constraint(equalToConstant: 16)
        ])
        feedback.isHidden = true
    }

    func configureRules(bundle: String, name: String) {
        ruleBundle = bundle
        appName = name
        ruleButton?.toolTip = "调整 " + name + " 的划词显示"
    }

    @objc private func showRules(_ button: NSButton) {
        guard let ruleBundle else { return }
        let menu = NSMenu()
        let pause = menu.addItem(withTitle: "在 " + appName + " 暂停 1 小时", action: #selector(pauseHere), keyEquivalent: "")
        pause.target = self
        let option = menu.addItem(withTitle: "在此应用仅按住 ⌥ 时显示", action: #selector(toggleOption), keyEquivalent: "")
        option.target = self
        option.state = SelectionRules.shared.optionApps.contains(ruleBundle) ? .on : .off
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: button)
    }

    @objc private func pauseHere() {
        if let ruleBundle { SelectionRules.shared.pause(ruleBundle) }
    }

    @objc private func toggleOption() {
        guard let ruleBundle else { return }
        let rules = SelectionRules.shared
        rules.update(ruleBundle, option: !rules.optionApps.contains(ruleBundle))
    }

    func showFeedback(for result: SelectionResult) {
        showFeedback(result.message, symbol: result.success ? "checkmark" : "exclamationmark.circle",
                     color: result.success ? .systemGreen : .systemOrange)
    }

    func showFeedback(_ message: String, symbol: String, color: NSColor) {
        ruleButton?.isHidden = true
        buttons.forEach { $0.isHidden = true }
        feedbackLabel.stringValue = message
        feedbackIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        feedbackIcon.contentTintColor = color
        feedback.isHidden = false
        let width = max(84, feedbackLabel.intrinsicContentSize.width + 46)
        var origin = CGPoint(x: frame.midX - width / 2, y: frame.minY)
        if let visible = screen?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - width - 4)
        }
        setFrame(NSRect(origin: origin, size: NSSize(width: width, height: frame.height)), display: true)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            feedback.wantsLayer = true
            let appear = CABasicAnimation(keyPath: "opacity")
            appear.fromValue = 0.45
            appear.toValue = 1.0
            appear.duration = 0.12
            feedback.layer?.add(appear, forKey: "receipt")
        }
    }

    func present(near point: NSPoint, within screen: NSRect) {
        feedback.isHidden = true
        ruleButton?.isHidden = ruleBundle == nil
        buttons.forEach { $0.isHidden = false }
        setContentSize(NSSize(width: toolbarWidth, height: 36))
        let size = frame.size
        let x = max(screen.minX + 4, min(point.x - size.width / 2, screen.maxX - size.width - 4))
        let upper = point.y + 12
        let y = upper + size.height < screen.maxY ? upper : point.y - size.height - 12
        setFrameOrigin(CGPoint(x: x, y: max(screen.minY + 4, y)))
        orderFrontRegardless()
    }
}
