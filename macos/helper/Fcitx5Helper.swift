import AVFoundation
import AppKit
import ApplicationServices
import Carbon
import CryptoKit
import Foundation
import IOKit
import Speech
import Vision

private let syntheticMarker: Int64 = 0x4635_4150
private let bridgeBaseURL = "http://127.0.0.1:19876"

// 模拟 key 外观但不抢焦点的无边框浮窗（确保 macOS 26 NSGlassEffectView 保持真液态玻璃折射，不退化为实心灰白）
final class GlassHudPanel: NSPanel {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// iOS 风格通透液态玻璃悬浮胶囊：
// - macOS 26+: GlassHudPanel + 原生 NSGlassEffectView 真实光学通透折射 + 胶囊外阴影
// - macOS 15 及以下: 半透明 NSVisualEffectView + 独立全不透明前景字 + 玻璃高光边 + 胶囊外阴影
final class InputHudPanel {
    private var panel: GlassHudPanel?
    private var shadowContainer: NSView?
    private var shadowMaskLayer: CAShapeLayer?
    private var glassBackdropView: NSView?
    private var visualEffectView: NSVisualEffectView?
    private var contentHolder: NSView?
    private var outerBorderLayer: CAShapeLayer?
    private var innerRimMaskLayer: CAShapeLayer?
    private var innerRimGradient: CAGradientLayer?
    private var dotView: NSView?
    private var label: NSTextField?
    private var hideWorkItem: DispatchWorkItem?
    private var lastMaskSize: NSSize = .zero
    private let outerPad: CGFloat = 20.0

    private func makePillMask(size: NSSize) -> NSImage {
        let img = NSImage(size: size, flipped: false) { rect in
            NSColor.clear.set()
            rect.fill()
            NSColor.black.setFill()
            let radius = rect.height / 2.0
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        img.isTemplate = false
        return img
    }

    private func ensurePanel() -> GlassHudPanel {
        if let p = panel { return p }
        let pillW: CGFloat = 152
        let pillH: CGFloat = 36
        let winW = pillW + outerPad * 2
        let winH = pillH + outerPad * 2
        let p = GlassHudPanel(
            contentRect: NSRect(x: 0, y: 0, width: winW, height: winH),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.level = NSWindow.Level(rawValue: max(Int(CGShieldingWindowLevel()), Int(CGWindowLevelForKey(.popUpMenuWindow))) + 1)
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.alphaValue = 0

        let root = NSView(frame: NSRect(x: 0, y: 0, width: winW, height: winH))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.clear.cgColor

        let pillFrame = NSRect(x: outerPad, y: outerPad, width: pillW, height: pillH)

        // Foreground holder sits as sibling ABOVE glass backdrop (matching fcitx5-webview macos.mm)
        let holder = NSView(frame: pillFrame)
        holder.wantsLayer = true
        holder.layer?.backgroundColor = NSColor.clear.cgColor

        let dot = NSView(frame: NSRect(x: 16, y: (pillH - 9) / 2, width: 9, height: 9))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4.5
        dot.layer?.shadowRadius = 4.0
        dot.layer?.shadowOpacity = 0.55
        dot.layer?.shadowOffset = .zero
        holder.addSubview(dot)

        let tf = NSTextField(labelWithString: "")
        tf.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        tf.textColor = .labelColor
        tf.alignment = .left
        tf.lineBreakMode = .byTruncatingHead
        tf.frame = NSRect(x: 33, y: (pillH - 19) / 2, width: pillW - 44, height: 19)
        holder.addSubview(tf)

        #if compiler(>=6.3)
        if #available(macOS 26.0, *) {
            // Exact fcitx5-webview macOS 26 Liquid Glass recipe:
            // NSGlassEffectView + _variant=15 + tintColor=nil + empty contentView + sibling foreground above
            let glass = NSGlassEffectView(frame: pillFrame)
            glass.wantsLayer = true
            glass.cornerRadius = pillH / 2.0
            glass.tintColor = nil
            glass.contentView = NSView()
            if glass.responds(to: NSSelectorFromString("set_variant:")) {
                glass.setValue(15, forKey: "_variant")
            }
            root.addSubview(holder)
            root.addSubview(glass, positioned: .below, relativeTo: holder)
            self.glassBackdropView = glass
        } else {
            setupTranslucentFrostedGlass(root: root, winBounds: NSRect(x: 0, y: 0, width: winW, height: winH), pillFrame: pillFrame, holder: holder)
        }
        #else
        setupTranslucentFrostedGlass(root: root, winBounds: NSRect(x: 0, y: 0, width: winW, height: winH), pillFrame: pillFrame, holder: holder)
        #endif

        p.contentView = root
        self.panel = p
        self.contentHolder = holder
        self.dotView = dot
        self.label = tf
        return p
    }

    private func setupTranslucentFrostedGlass(root: NSView, winBounds: NSRect, pillFrame: NSRect, holder: NSView) {
        let shadowHost = NSView(frame: winBounds)
        shadowHost.wantsLayer = true
        shadowHost.layer?.backgroundColor = NSColor.clear.cgColor
        shadowHost.layer?.shadowColor = NSColor.black.cgColor
        shadowHost.layer?.shadowOpacity = 0.14
        shadowHost.layer?.shadowRadius = 12.0
        shadowHost.layer?.shadowOffset = CGSize(width: 0, height: -4)
        let shadowMask = CAShapeLayer()
        shadowMask.fillRule = .evenOdd
        shadowHost.layer?.mask = shadowMask
        root.addSubview(shadowHost)
        self.shadowContainer = shadowHost
        self.shadowMaskLayer = shadowMask

        let effect = NSVisualEffectView(frame: pillFrame)
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.backgroundColor = NSColor.clear.cgColor
        effect.layer?.cornerRadius = pillFrame.height / 2.0
        effect.layer?.masksToBounds = true
        effect.layer?.opacity = 0.72
        effect.maskImage = makePillMask(size: pillFrame.size)
        lastMaskSize = pillFrame.size
        root.addSubview(effect)
        self.visualEffectView = effect
        self.glassBackdropView = effect

        let innerGrad = CAGradientLayer()
        innerGrad.startPoint = CGPoint(x: 0.5, y: 1.0)
        innerGrad.endPoint = CGPoint(x: 0.5, y: 0.0)
        let innerMask = CAShapeLayer()
        innerMask.fillColor = NSColor.clear.cgColor
        innerMask.strokeColor = NSColor.black.cgColor
        innerMask.lineWidth = 1.15
        innerGrad.mask = innerMask
        holder.layer?.insertSublayer(innerGrad, at: 0)

        let outerBorder = CAShapeLayer()
        outerBorder.fillColor = NSColor.clear.cgColor
        outerBorder.lineWidth = 0.75
        holder.layer?.insertSublayer(outerBorder, at: 1)

        root.addSubview(holder)
        self.innerRimGradient = innerGrad
        self.innerRimMaskLayer = innerMask
        self.outerBorderLayer = outerBorder
    }

    func show(isChinese: Bool) {
        let title = isChinese ? "小鹤双拼" : "EN · ABC"
        let dotColor = isChinese
            ? NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0) // #2F6BFF
            : NSColor(srgbRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0) // #10B981
        showMessage(title, dotColor: dotColor, duration: 0.65)
    }

    func showMessage(_ title: String, dotColor: NSColor, duration: Double = 1.2) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let p = self.ensurePanel()
            self.hideWorkItem?.cancel()

            let displayTitle = title.count > 44 ? "…" + String(title.suffix(42)) : title
            self.label?.stringValue = displayTitle
            self.label?.sizeToFit()
            let textW = min(460, self.label?.frame.width ?? 80)
            let pillW = ceil(max(116, textW + 48))
            let pillH: CGFloat = 36
            let pillSize = NSSize(width: pillW, height: pillH)
            let winW = pillW + self.outerPad * 2
            let winH = pillH + self.outerPad * 2
            let winSize = NSSize(width: winW, height: winH)
            let winBounds = NSRect(origin: .zero, size: winSize)
            let pillFrame = NSRect(x: self.outerPad, y: self.outerPad, width: pillW, height: pillH)
            let pillLocal = NSRect(origin: .zero, size: pillSize)
            let radius = pillH / 2.0

            let mouseLoc = NSEvent.mouseLocation
            let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) ?? NSScreen.main
            if let vf = screen?.visibleFrame {
                let x = round(vf.midX - winW / 2)
                let y = round(vf.minY + max(48, vf.height * 0.12 - self.outerPad))
                p.setFrame(NSRect(x: x, y: y, width: winW, height: winH), display: true)
            }
            p.contentView?.frame = winBounds

            let isDark = p.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

            // Exterior-only pill shadow
            if let sh = self.shadowContainer {
                sh.frame = winBounds
                let pillPath = CGPath(roundedRect: pillFrame, cornerWidth: radius, cornerHeight: radius, transform: nil)
                sh.layer?.shadowPath = pillPath
                sh.layer?.shadowOpacity = isDark ? 0.40 : 0.13
                sh.layer?.shadowRadius = isDark ? 14.0 : 10.0
                if let mask = self.shadowMaskLayer {
                    let cutout = CGMutablePath()
                    cutout.addRect(winBounds)
                    cutout.addPath(pillPath)
                    mask.frame = winBounds
                    mask.path = cutout
                }
            }

            self.glassBackdropView?.frame = pillFrame
            self.contentHolder?.frame = pillFrame

            #if compiler(>=6.3)
            if #available(macOS 26.0, *), let glass = self.glassBackdropView as? NSGlassEffectView {
                glass.cornerRadius = radius
                glass.tintColor = nil
            }
            #endif

            if let ev = self.visualEffectView {
                ev.frame = pillFrame
                ev.material = isDark ? .hudWindow : .popover
                ev.layer?.cornerRadius = radius
                ev.layer?.opacity = isDark ? 0.76 : 0.70
                if self.lastMaskSize != pillSize {
                    ev.maskImage = self.makePillMask(size: pillSize)
                    self.lastMaskSize = pillSize
                }
            }

            if let innerGrad = self.innerRimGradient, let innerMask = self.innerRimMaskLayer {
                innerGrad.frame = pillLocal
                innerGrad.colors = isDark
                    ? [
                        NSColor.white.withAlphaComponent(0.32).cgColor,
                        NSColor.white.withAlphaComponent(0.05).cgColor,
                    ]
                    : [
                        NSColor.white.withAlphaComponent(0.90).cgColor,
                        NSColor.white.withAlphaComponent(0.18).cgColor,
                    ]
                let innerRect = pillLocal.insetBy(dx: 1.0, dy: 1.0)
                let ir = innerRect.height / 2.0
                innerMask.frame = pillLocal
                innerMask.path = CGPath(roundedRect: innerRect, cornerWidth: ir, cornerHeight: ir, transform: nil)
            }

            if let outer = self.outerBorderLayer {
                let outerRect = pillLocal.insetBy(dx: 0.4, dy: 0.4)
                let or = outerRect.height / 2.0
                outer.frame = pillLocal
                outer.path = CGPath(roundedRect: outerRect, cornerWidth: or, cornerHeight: or, transform: nil)
                outer.strokeColor = isDark
                    ? NSColor.white.withAlphaComponent(0.22).cgColor
                    : NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.10).cgColor
            }

            self.dotView?.frame = NSRect(x: 16, y: (pillH - 9) / 2, width: 9, height: 9)
            self.dotView?.layer?.backgroundColor = dotColor.cgColor
            self.dotView?.layer?.shadowColor = dotColor.cgColor
            self.label?.frame = NSRect(x: 32, y: (pillH - 18) / 2, width: textW + 6, height: 18)

            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                p.animator().alphaValue = 1.0
            }

            if duration > 0 {
                let work = DispatchWorkItem { [weak self] in
                    guard let p = self?.panel else { return }
                    NSAnimationContext.runAnimationGroup({ ctx in
                        ctx.duration = 0.24
                        p.animator().alphaValue = 0.0
                    }, completionHandler: {
                        if p.alphaValue <= 0.01 {
                            p.orderOut(nil)
                        }
                    })
                }
                self.hideWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
            }
        }
    }

    func hide() {
        DispatchQueue.main.async { [weak self] in
            self?.hideWorkItem?.cancel()
            guard let p = self?.panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                p.animator().alphaValue = 0.0
            }, completionHandler: {
                if p.alphaValue <= 0.01 { p.orderOut(nil) }
            })
        }
    }
}

// 划词只读文本时弹出的悬浮玻璃译文/润色卡片（自动复制剪贴板 + 支持选词/重复制/手动尝试替换）
final class AiResultPanel: NSObject {
    private var panel: NSPanel?
    private var titleLabel: NSTextField?
    private var textView: NSTextView?
    private var copyButton: NSButton?
    private var replaceButton: NSButton?
    private var outsideMonitor: Any?
    private var keyMonitor: Any?
    private var currentText: String = ""
    private var onReplaceAction: ((String) -> Void)?

    func show(title: String, text: String, onReplace: @escaping (String) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.dismiss()
            self.currentText = text
            self.onReplaceAction = onReplace

            let cardW: CGFloat = 396
            let font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
            let measureAttr: [NSAttributedString.Key: Any] = [.font: font]
            let textRect = (text as NSString).boundingRect(
                with: NSSize(width: cardW - 36, height: 1200),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: measureAttr
            )
            let bodyH = min(230, max(44, ceil(textRect.height) + 14))
            let headerH: CGFloat = 36
            let footerH: CGFloat = 34
            let cardH = headerH + bodyH + footerH + 14

            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: cardW, height: cardH),
                styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            p.level = NSWindow.Level(rawValue: max(Int(CGShieldingWindowLevel()), Int(CGWindowLevelForKey(.popUpMenuWindow))) + 2)
            p.hidesOnDeactivate = false
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

            let bounds = NSRect(x: 0, y: 0, width: cardW, height: cardH)
            let root = NSView(frame: bounds)
            root.wantsLayer = true
            root.layer?.cornerRadius = 14
            root.layer?.masksToBounds = true

            let effect = NSVisualEffectView(frame: bounds)
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = 14
            effect.layer?.masksToBounds = true
            root.addSubview(effect)

            let isDark = p.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let borderLayer = CALayer()
            borderLayer.frame = bounds
            borderLayer.cornerRadius = 14
            borderLayer.borderWidth = 0.8
            borderLayer.borderColor = isDark
                ? NSColor.white.withAlphaComponent(0.20).cgColor
                : NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.12).cgColor
            root.layer?.addSublayer(borderLayer)

            // Header
            let tl = NSTextField(labelWithString: title)
            tl.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
            tl.textColor = .secondaryLabelColor
            tl.frame = NSRect(x: 14, y: cardH - headerH + 8, width: cardW - 56, height: 18)
            root.addSubview(tl)
            self.titleLabel = tl

            let closeBtn = NSButton(title: "✕", target: self, action: #selector(self.onCloseClicked))
            closeBtn.isBordered = false
            closeBtn.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
            closeBtn.contentTintColor = .secondaryLabelColor
            closeBtn.frame = NSRect(x: cardW - 34, y: cardH - headerH + 5, width: 24, height: 24)
            root.addSubview(closeBtn)

            // Divider
            let div = NSView(frame: NSRect(x: 12, y: cardH - headerH, width: cardW - 24, height: 0.5))
            div.wantsLayer = true
            div.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
            root.addSubview(div)

            // Scrollable selectable result body
            let scrollFrame = NSRect(x: 12, y: footerH + 6, width: cardW - 24, height: bodyH)
            let scroll = NSScrollView(frame: scrollFrame)
            scroll.hasVerticalScroller = textRect.height > 210
            scroll.drawsBackground = false
            scroll.borderType = .noBorder
            let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: scrollFrame.width, height: bodyH))
            tv.isEditable = false
            tv.isSelectable = true
            tv.drawsBackground = false
            tv.font = font
            tv.textColor = .labelColor
            tv.textContainerInset = NSSize(width: 4, height: 4)
            tv.string = text
            scroll.documentView = tv
            root.addSubview(scroll)
            self.textView = tv

            // Footer buttons
            let copyBtn = NSButton(title: "📋 重新复制", target: self, action: #selector(self.onCopyClicked))
            copyBtn.bezelStyle = .rounded
            copyBtn.controlSize = .small
            copyBtn.frame = NSRect(x: 12, y: 7, width: 92, height: 22)
            root.addSubview(copyBtn)
            self.copyButton = copyBtn

            let repBtn = NSButton(title: "↵ 尝试粘贴替换", target: self, action: #selector(self.onReplaceClicked))
            repBtn.bezelStyle = .rounded
            repBtn.controlSize = .small
            repBtn.frame = NSRect(x: 110, y: 7, width: 114, height: 22)
            root.addSubview(repBtn)
            self.replaceButton = repBtn

            let hint = NSTextField(labelWithString: "已自动复制 · 点外部关闭")
            hint.font = NSFont.systemFont(ofSize: 11, weight: .regular)
            hint.textColor = .tertiaryLabelColor
            hint.alignment = .right
            hint.frame = NSRect(x: cardW - 154, y: 10, width: 140, height: 16)
            root.addSubview(hint)

            p.contentView = root

            // Position cleanly near cursor without leaving visible screen bounds
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
            if let vf = screen?.visibleFrame {
                var x = round(mouse.x - cardW / 2)
                var y = round(mouse.y - cardH - 18)
                if y < vf.minY + 12 {
                    y = round(mouse.y + 22)
                }
                x = min(max(vf.minX + 12, x), vf.maxX - cardW - 12)
                y = min(max(vf.minY + 12, y), vf.maxY - cardH - 12)
                p.setFrame(NSRect(x: x, y: y, width: cardW, height: cardH), display: true)
            }

            p.alphaValue = 0
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                p.animator().alphaValue = 1.0
            }
            self.panel = p

            outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                guard let self = self, let p = self.panel else { return }
                if !p.frame.contains(NSEvent.mouseLocation) {
                    self.dismiss()
                }
            }
            keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] ev in
                if ev.keyCode == 53 { // Escape
                    self?.dismiss()
                }
            }
        }
    }

    @objc private func onCloseClicked() {
        dismiss()
    }

    @objc private func onCopyClicked() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(currentText, forType: .string)
        copyButton?.title = "✅ 已复制"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.copyButton?.title = "📋 重新复制"
        }
    }

    @objc private func onReplaceClicked() {
        let txt = currentText
        let cb = onReplaceAction
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            cb?(txt)
        }
    }

    func dismiss() {
        if let m = outsideMonitor { NSEvent.removeMonitor(m); outsideMonitor = nil }
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
        if let p = panel {
            p.orderOut(nil)
            panel = nil
        }
    }
}

// 随手查 / 随手记 Spotlight 液态玻璃浮窗（双击 ⌥ 唤起，支持正常 Fcitx5 中文按空格选词，直连知识中枢 + 联网搜索 + 命令生成 + 记待办）
final class AskKeyPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }
}

final class QuickAskPanel: NSObject, NSTextFieldDelegate {
    private var panel: AskKeyPanel?
    private var rootView: NSView?
    private var bgView: NSView?
    private var modeButtons: [(String, NSButton)] = []
    private var domainButton: NSButton?
    private var inputField: NSTextField?
    private var submitButton: NSButton?
    private var resultContainer: NSView?
    private var badgeLabel: NSTextField?
    private var answerScroll: NSScrollView?
    private var answerTextView: NSTextView?
    private var primaryBtn: NSButton?
    private var secondaryBtn: NSButton?
    private var clearBtn: NSButton?
    private var closeBtn: NSButton?
    private var outsideMonitor: Any?

    private var selectedMode: String = "auto"
    private var selectedDomain: String = "personal"
    private var currentAnswer: String = ""
    private var currentHasInternalIp: Bool = false
    private var isBusy: Bool = false
    private var previousApp: NSRunningApplication?
    private var onAsk: ((String, String, String, @escaping ([String: Any]?) -> Void) -> Void)?
    private var onCommitToPrevApp: ((String, NSRunningApplication?) -> Void)?

    private let panelW: CGFloat = 580
    private let compactH: CGFloat = 104
    private let expandedH: CGFloat = 336

    func toggle(
        initialQuery: String?,
        previousApp: NSRunningApplication?,
        onAsk: @escaping (String, String, String, @escaping ([String: Any]?) -> Void) -> Void,
        onCommit: @escaping (String, NSRunningApplication?) -> Void
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if let p = self.panel, p.isVisible {
                self.dismiss(restorePrevApp: true)
                return
            }
            self.previousApp = previousApp
            self.onAsk = onAsk
            self.onCommitToPrevApp = onCommit
            self.selectedMode = "auto"
            self.selectedDomain = "personal"
            self.currentAnswer = ""
            self.currentHasInternalIp = false
            self.isBusy = false
            self.buildAndShow(initialQuery: initialQuery)
        }
    }

    private func buildAndShow(initialQuery: String?) {
        dismiss(restorePrevApp: false)

        let p = AskKeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelW, height: compactH),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.level = NSWindow.Level(rawValue: max(Int(CGShieldingWindowLevel()), Int(CGWindowLevelForKey(.popUpMenuWindow))) + 3)
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.onEscape = { [weak self] in
            self?.dismiss(restorePrevApp: true)
        }

        let bounds = NSRect(x: 0, y: 0, width: panelW, height: compactH)
        let root = NSView(frame: bounds)
        root.wantsLayer = true
        root.layer?.cornerRadius = 16
        root.layer?.masksToBounds = true
        self.rootView = root

        let effect = NSVisualEffectView(frame: bounds)
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.autoresizingMask = [.width, .height]
        root.addSubview(effect)
        self.bgView = effect

        let isDark = p.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        root.layer?.borderWidth = 1.0
        root.layer?.borderColor = isDark
            ? NSColor.white.withAlphaComponent(0.22).cgColor
            : NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.14).cgColor

        let modes: [(String, String)] = [
            ("auto", "⚡ 智能"),
            ("brain", "🧠 大脑"),
            ("web", "🌐 联网"),
            ("cmd", "🤖 命令"),
            ("note", "📌 记待办"),
        ]
        modeButtons.removeAll()
        var mx: CGFloat = 14
        for (mid, label) in modes {
            let btn = NSButton(title: label, target: self, action: #selector(onModeClicked(_:)))
            btn.bezelStyle = .rounded
            btn.controlSize = .small
            btn.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            btn.identifier = NSUserInterfaceItemIdentifier(mid)
            let w: CGFloat = (mid == "note") ? 74 : 66
            btn.frame = NSRect(x: mx, y: compactH - 34, width: w, height: 24)
            btn.autoresizingMask = [.minYMargin]
            root.addSubview(btn)
            modeButtons.append((mid, btn))
            mx += w + 6
        }

        let domBtn = NSButton(title: "🏠 个人域", target: self, action: #selector(onDomainToggle(_:)))
        domBtn.bezelStyle = .rounded
        domBtn.controlSize = .small
        domBtn.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        domBtn.frame = NSRect(x: panelW - 96, y: compactH - 34, width: 82, height: 24)
        domBtn.autoresizingMask = [.minYMargin]
        root.addSubview(domBtn)
        self.domainButton = domBtn

        let tf = NSTextField(frame: NSRect(x: 14, y: compactH - 82, width: panelW - 108, height: 34))
        tf.font = NSFont.systemFont(ofSize: 15.5, weight: .regular)
        tf.placeholderString = "随手查大脑、联网搜、写命令或记待办（正常按空格打字 · 回车发送 · Esc关闭）"
        tf.bezelStyle = .roundedBezel
        tf.focusRingType = .none
        tf.delegate = self
        tf.autoresizingMask = [.minYMargin]
        if let initQ = initialQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !initQ.isEmpty, initQ.count <= 220 {
            tf.stringValue = initQ
        }
        root.addSubview(tf)
        self.inputField = tf

        let goBtn = NSButton(title: "发送 ↵", target: self, action: #selector(onSubmitClicked(_:)))
        goBtn.bezelStyle = .rounded
        goBtn.bezelColor = NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0)
        goBtn.contentTintColor = .white
        goBtn.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        goBtn.frame = NSRect(x: panelW - 86, y: compactH - 81, width: 72, height: 32)
        goBtn.autoresizingMask = [.minYMargin]
        root.addSubview(goBtn)
        self.submitButton = goBtn

        let rcH = expandedH - compactH
        let rc = NSView(frame: NSRect(x: 0, y: 0, width: panelW, height: rcH))
        rc.isHidden = true

        let div = NSView(frame: NSRect(x: 14, y: rcH - 1, width: panelW - 28, height: 0.5))
        div.wantsLayer = true
        div.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        rc.addSubview(div)

        let badge = NSTextField(labelWithString: "")
        badge.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        badge.textColor = .secondaryLabelColor
        badge.frame = NSRect(x: 16, y: rcH - 26, width: panelW - 32, height: 18)
        rc.addSubview(badge)
        self.badgeLabel = badge

        let scrollFrame = NSRect(x: 14, y: 44, width: panelW - 28, height: rcH - 76)
        let scroll = NSScrollView(frame: scrollFrame)
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: scrollFrame.width, height: scrollFrame.height))
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        tv.textColor = .labelColor
        tv.textContainerInset = NSSize(width: 4, height: 4)
        scroll.documentView = tv
        rc.addSubview(scroll)
        self.answerScroll = scroll
        self.answerTextView = tv

        let pBtn = NSButton(title: "↵ 上屏到原窗口", target: self, action: #selector(onPrimaryAction(_:)))
        pBtn.bezelStyle = .rounded
        pBtn.bezelColor = NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0)
        pBtn.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        pBtn.frame = NSRect(x: 14, y: 10, width: 132, height: 26)
        rc.addSubview(pBtn)
        self.primaryBtn = pBtn

        let sBtn = NSButton(title: "📋 复制", target: self, action: #selector(onSecondaryAction(_:)))
        sBtn.bezelStyle = .rounded
        sBtn.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        sBtn.frame = NSRect(x: 154, y: 10, width: 92, height: 26)
        rc.addSubview(sBtn)
        self.secondaryBtn = sBtn

        let cBtn = NSButton(title: "清空再问", target: self, action: #selector(onClearClicked(_:)))
        cBtn.bezelStyle = .rounded
        cBtn.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        cBtn.frame = NSRect(x: 254, y: 10, width: 78, height: 26)
        rc.addSubview(cBtn)
        self.clearBtn = cBtn

        let xBtn = NSButton(title: "关闭 (Esc)", target: self, action: #selector(onCloseClicked(_:)))
        xBtn.bezelStyle = .rounded
        xBtn.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        xBtn.frame = NSRect(x: panelW - 96, y: 10, width: 82, height: 26)
        rc.addSubview(xBtn)
        self.closeBtn = xBtn

        root.addSubview(rc)
        self.resultContainer = rc

        p.contentView = root
        refreshModeAndDomainUI()

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            let x = round(vf.midX - panelW / 2)
            let y = round(vf.maxY - vf.height * 0.24 - compactH)
            p.setFrame(NSRect(x: x, y: y, width: panelW, height: compactH), display: true)
        }

        self.panel = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(tf)

        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self = self, let p = self.panel else { return }
            if !p.frame.contains(NSEvent.mouseLocation) {
                self.dismiss(restorePrevApp: false)
            }
        }
    }

    private func refreshModeAndDomainUI() {
        let accent = NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0)
        for (mid, btn) in modeButtons {
            let active = (mid == selectedMode)
            btn.bezelColor = active ? accent : nil
            btn.contentTintColor = active ? .white : .labelColor
        }
        if let dom = domainButton {
            if selectedDomain == "work" {
                dom.title = "💼 工作域"
                dom.bezelColor = NSColor.systemOrange
                dom.contentTintColor = .white
            } else {
                dom.title = "🏠 个人域"
                dom.bezelColor = nil
                dom.contentTintColor = .labelColor
            }
        }
    }

    private func setExpanded(_ expanded: Bool) {
        guard let p = panel, let rc = resultContainer else { return }
        let targetH = expanded ? expandedH : compactH
        let cur = p.frame
        if abs(cur.height - targetH) < 1 {
            rc.isHidden = !expanded
            return
        }
        let newY = cur.maxY - targetH
        p.setFrame(NSRect(x: cur.origin.x, y: newY, width: panelW, height: targetH), display: true, animate: true)
        rc.isHidden = !expanded
    }

    @objc private func onModeClicked(_ sender: NSButton) {
        if let id = sender.identifier?.rawValue {
            selectedMode = id
            refreshModeAndDomainUI()
            if let tf = inputField { panel?.makeFirstResponder(tf) }
        }
    }

    @objc private func onDomainToggle(_ sender: NSButton) {
        selectedDomain = (selectedDomain == "personal") ? "work" : "personal"
        refreshModeAndDomainUI()
        if let tf = inputField { panel?.makeFirstResponder(tf) }
    }

    @objc private func onSubmitClicked(_ sender: Any?) { submitQuery() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            submitQuery()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            dismiss(restorePrevApp: true)
            return true
        }
        return false
    }

    private func submitQuery() {
        guard !isBusy, let tf = inputField else { return }
        let q = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return }
        isBusy = true
        submitButton?.isEnabled = false
        setExpanded(true)
        let domLabel = (selectedDomain == "work") ? "工作域" : "个人域"
        badgeLabel?.stringValue = "⏳ 正在查询（\(domLabel) · \(selectedMode)）…"
        answerTextView?.string = "正在查询，请稍候…"
        primaryBtn?.isEnabled = false
        secondaryBtn?.isEnabled = false

        onAsk?(q, selectedMode, selectedDomain) { [weak self] res in
            guard let self = self else { return }
            self.isBusy = false
            self.submitButton?.isEnabled = true
            guard let res = res, res["ok"] as? Bool == true,
                  let ans = res["answer"] as? String, !ans.isEmpty else {
                let err = res?["error"] as? String ?? "请求超时或服务不可达"
                self.badgeLabel?.stringValue = "⚠️ 查询失败"
                self.answerTextView?.string = err
                return
            }
            self.currentAnswer = ans
            self.currentHasInternalIp = (res["has_internal_ip"] as? Bool) ?? false
            let badge = res["badge"] as? String ?? "✨ 结果"
            let ms = res["ms"] as? Int ?? 0
            let ipWarn = self.currentHasInternalIp ? "  ·  ⚠️ 含内网地址（防误发）" : ""
            self.badgeLabel?.stringValue = "\(badge)（\(ms)ms）\(ipWarn)"

            let sources = res["sources"] as? [String] ?? []
            var display = ans
            if !sources.isEmpty {
                display += "\n\n来源：\n" + sources.map { "• " + $0 }.joined(separator: "\n")
            }
            self.answerTextView?.string = display
            self.answerTextView?.scrollToBeginningOfDocument(nil)

            self.primaryBtn?.isEnabled = true
            self.secondaryBtn?.isEnabled = true
            if self.currentHasInternalIp {
                self.primaryBtn?.title = "⚠️ 含内网 · 复制"
                self.primaryBtn?.bezelColor = .systemOrange
                self.secondaryBtn?.title = "仍要上屏"
            } else {
                self.primaryBtn?.title = "↵ 上屏到原窗口"
                self.primaryBtn?.bezelColor = NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0)
                self.secondaryBtn?.title = "📋 复制"
            }
        }
    }

    @objc private func onPrimaryAction(_ sender: Any?) {
        guard !currentAnswer.isEmpty else { return }
        if currentHasInternalIp { copyCurrentAnswer() } else { commitCurrentAnswer() }
    }

    @objc private func onSecondaryAction(_ sender: Any?) {
        guard !currentAnswer.isEmpty else { return }
        if currentHasInternalIp { commitCurrentAnswer() } else { copyCurrentAnswer() }
    }

    private func copyCurrentAnswer() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(currentAnswer, forType: .string)
        let targetBtn = currentHasInternalIp ? primaryBtn : secondaryBtn
        let old = targetBtn?.title
        targetBtn?.title = "✅ 已复制"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            if let old = old { targetBtn?.title = old }
            self?.dismiss(restorePrevApp: true)
        }
    }

    private func commitCurrentAnswer() {
        let ans = currentAnswer
        let prev = previousApp
        let cb = onCommitToPrevApp
        dismiss(restorePrevApp: false)
        cb?(ans, prev)
    }

    @objc private func onClearClicked(_ sender: Any?) {
        currentAnswer = ""
        currentHasInternalIp = false
        inputField?.stringValue = ""
        setExpanded(false)
        if let tf = inputField { panel?.makeFirstResponder(tf) }
    }

    @objc private func onCloseClicked(_ sender: Any?) { dismiss(restorePrevApp: true) }

    func dismiss(restorePrevApp: Bool) {
        if let m = outsideMonitor { NSEvent.removeMonitor(m); outsideMonitor = nil }
        if let p = panel { p.orderOut(nil); panel = nil }
        if restorePrevApp, let prev = previousApp { prev.activate(options: []) }
    }

    func runSelfTest() {
        buildAndShow(initialQuery: "selftest")
        setExpanded(true)
        dismiss(restorePrevApp: false)
    }
}

// 原生 macOS Apple Speech 实时语音识别 + 静音自动收尾
final class VoiceDictationController {
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    private var latestTranscript = ""
    private var isListening = false
    private let hud: InputHudPanel
    private let onComplete: (String) -> Void

    init(hud: InputHudPanel, onComplete: @escaping (String) -> Void) {
        self.hud = hud
        self.onComplete = onComplete
    }

    var active: Bool { isListening }
    var stopHint: String = "双击 ⌃"

    func toggle() {
        if isListening {
            finishListening()
        } else {
            startListening()
        }
    }

    private func startListening() {
        let auth = SFSpeechRecognizer.authorizationStatus()
        if auth == .notDetermined {
            SFSpeechRecognizer.requestAuthorization { [weak self] status in
                DispatchQueue.main.async {
                    if status == .authorized {
                        self?.startAudioCapture()
                    } else {
                        self?.hud.showMessage("请在系统设置开启语音识别权限", dotColor: .systemRed, duration: 2.2)
                    }
                }
            }
            return
        }
        guard auth == .authorized else {
            hud.showMessage("语音识别权限未开启", dotColor: .systemRed, duration: 2.2)
            return
        }
        startAudioCapture()
    }

    private func startAudioCapture() {
        guard let recognizer = recognizer, recognizer.isAvailable else {
            hud.showMessage("系统语音识别服务暂不可用", dotColor: .systemRed, duration: 2.0)
            return
        }
        stopEngineOnly()
        latestTranscript = ""
        isListening = true

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if #available(macOS 13.0, *) {
            req.addsPunctuation = true
        }
        self.request = req

        let inputNode = audioEngine.inputNode
        let fmt = inputNode.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0 else {
            isListening = false
            hud.showMessage("未检测到可用麦克风", dotColor: .systemRed, duration: 2.0)
            return
        }
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak req] buffer, _ in
            req?.append(buffer)
        }

        do {
            audioEngine.prepare()
            try audioEngine.start()
        } catch {
            isListening = false
            hud.showMessage("无法启动麦克风录音", dotColor: .systemRed, duration: 2.0)
            return
        }

        hud.showMessage("🎙️ 正在聆听…（再次 \(stopHint) 或停顿结束）", dotColor: .systemRed, duration: 0)
        resetSilenceTimer(seconds: 6.0)

        self.task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self = self else { return }
            if let r = result {
                let txt = r.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                if !txt.isEmpty {
                    self.latestTranscript = txt
                    self.hud.showMessage("🎙️ " + txt, dotColor: .systemRed, duration: 0)
                    self.resetSilenceTimer(seconds: 1.9)
                }
                if r.isFinal {
                    DispatchQueue.main.async { self.finishListening() }
                }
            } else if error != nil && self.isListening {
                DispatchQueue.main.async { self.finishListening() }
            }
        }
    }

    private func resetSilenceTimer(seconds: Double) {
        DispatchQueue.main.async { [weak self] in
            self?.silenceTimer?.invalidate()
            self?.silenceTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
                self?.finishListening()
            }
        }
    }

    private func stopEngineOnly() {
        silenceTimer?.invalidate()
        silenceTimer = nil
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
    }

    private func finishListening() {
        guard isListening else { return }
        isListening = false
        let finalText = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        stopEngineOnly()
        if finalText.isEmpty {
            hud.showMessage("🎙️ 未识别到语音", dotColor: .systemOrange, duration: 1.2)
            return
        }
        onComplete(finalText)
    }
}

enum HotkeyTrigger: Equatable {
    case disabled
    case carbon(keyCode: UInt32, modifiers: UInt32, display: String)
    case doubleOpt
    case doubleCtrl

    var displayLabel: String {
        switch self {
        case .disabled: return ""
        case .carbon(_, _, let d): return d
        case .doubleOpt: return "双击 ⌥"
        case .doubleCtrl: return "双击 ⌃"
        }
    }

    static let keyCodeTable: [String: (UInt32, String)] = [
        "a": (0, "A"), "s": (1, "S"), "d": (2, "D"), "f": (3, "F"), "h": (4, "H"),
        "g": (5, "G"), "z": (6, "Z"), "x": (7, "X"), "c": (8, "C"), "v": (9, "V"),
        "b": (11, "B"), "q": (12, "Q"), "w": (13, "W"), "e": (14, "E"), "r": (15, "R"),
        "y": (16, "Y"), "t": (17, "T"),
        "1": (18, "1"), "2": (19, "2"), "3": (20, "3"), "4": (21, "4"),
        "6": (22, "6"), "5": (23, "5"), "equal": (24, "="), "=": (24, "="),
        "9": (25, "9"), "7": (26, "7"), "minus": (27, "-"), "-": (27, "-"),
        "8": (28, "8"), "0": (29, "0"), "]": (30, "]"), "o": (31, "O"),
        "u": (32, "U"), "[": (33, "["), "i": (34, "I"), "p": (35, "P"),
        "return": (36, "↩"), "enter": (36, "↩"), "l": (37, "L"), "j": (38, "J"),
        "'": (39, "'"), "k": (40, "K"), "semicolon": (41, ";"), ";": (41, ";"),
        "\\": (42, "\\"), "comma": (43, ","), ",": (43, ","), "slash": (44, "/"), "/": (44, "/"),
        "n": (45, "N"), "m": (46, "M"), "period": (47, "."), ".": (47, "."),
        "tab": (48, "⇥"), "space": (49, "Space"), "`": (50, "`"),
        "escape": (53, "Esc"), "esc": (53, "Esc"),
        "f1": (122, "F1"), "f2": (120, "F2"), "f3": (99, "F3"), "f4": (118, "F4"),
        "f5": (96, "F5"), "f6": (97, "F6"), "f7": (98, "F7"), "f8": (100, "F8"),
        "f9": (101, "F9"), "f10": (109, "F10"), "f11": (103, "F11"), "f12": (111, "F12"),
    ]

    static func parse(_ raw: String) -> HotkeyTrigger? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.isEmpty || s == "none" || s == "off" || s == "disabled" { return .disabled }
        if s == "double_opt" || s == "double_option" || s == "doubleopt" { return .doubleOpt }
        if s == "double_ctrl" || s == "double_control" || s == "doublectrl" { return .doubleCtrl }
        let tokens = s.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        var mods: UInt32 = 0
        var hasCtrl = false, hasOpt = false, hasShift = false, hasCmd = false
        var keyEntry: (UInt32, String)? = nil
        for tok in tokens {
            switch tok {
            case "ctrl", "control", "⌃":
                mods |= UInt32(controlKey); hasCtrl = true
            case "opt", "alt", "option", "⌥":
                mods |= UInt32(optionKey); hasOpt = true
            case "shift", "⇧":
                mods |= UInt32(shiftKey); hasShift = true
            case "cmd", "command", "super", "⌘":
                mods |= UInt32(cmdKey); hasCmd = true
            default:
                if keyEntry == nil, let found = keyCodeTable[tok] {
                    keyEntry = found
                } else {
                    return nil
                }
            }
        }
        guard let (kc, keyDisp) = keyEntry else { return nil }
        let isFnKey = kc >= 96 && kc <= 122
        guard mods != 0 || isFnKey else { return nil }
        var disp = ""
        if hasCtrl { disp += "⌃" }
        if hasOpt { disp += "⌥" }
        if hasShift { disp += "⇧" }
        if hasCmd { disp += "⌘" }
        disp += keyDisp
        return .carbon(keyCode: kc, modifiers: mods, display: disp)
    }
}

struct HotkeyBindings: Equatable {
    var actionPalette: HotkeyTrigger = .carbon(keyCode: 49, modifiers: UInt32(optionKey), display: "⌥Space")
    var cloudClipboard: HotkeyTrigger = .carbon(keyCode: 9, modifiers: UInt32(optionKey), display: "⌥V")
    var voice: HotkeyTrigger = .doubleCtrl
    var quickAsk: HotkeyTrigger = .doubleOpt
    var commitLatest: HotkeyTrigger = .disabled
    var translate: HotkeyTrigger = .disabled
    var polish: HotkeyTrigger = .disabled
    var rewriteMenu: HotkeyTrigger = .disabled
    var wrapMenu: HotkeyTrigger = .disabled
    var ocrLatest: HotkeyTrigger = .disabled
    var ocrTranslate: HotkeyTrigger = .disabled

    static let defaultConfigTemplate: String = """
    # Fcitx5Helper 全局热键配置（修改后自动热重载，无需重编译；支持 WebDAV 跨设备同步）
    # 修饰键：cmd / opt(alt) / ctrl / shift，用 + 连接；填 none 表示禁用
    # 双击修饰键支持：double_opt（双击 ⌥）/ double_ctrl（双击 ⌃）
    # ------------------------------------------------------------------
    # 核心 4 入口（极简无痛布局，彻底告别 ⌃⌥ 三键拧麻花）：
    action_palette = opt+space
    cloud_clipboard = opt+v
    voice = double_ctrl
    quick_ask = double_opt

    # 可选独立直达热键（默认收归 ⌥Space 万能指挥栏敲单字母秒选；如需独立热键取消注释保存即生效）：
    # translate = opt+e
    # polish = opt+r
    # rewrite_menu = none
    # wrap_menu = none
    # commit_latest = none
    # ocr_latest = none
    # ocr_translate = none
    """

    static func load(fromFile path: String) -> HotkeyBindings {
        var b = HotkeyBindings()
        guard let txt = try? String(contentsOfFile: path, encoding: .utf8) else { return b }
        for raw in txt.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if line.isEmpty { continue }
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let trig = HotkeyTrigger.parse(parts[1]) else { continue }
            switch parts[0].lowercased() {
            case "action_palette", "palette": b.actionPalette = trig
            case "cloud_clipboard", "clipboard": b.cloudClipboard = trig
            case "voice", "dictation": b.voice = trig
            case "quick_ask", "ask": b.quickAsk = trig
            case "commit_latest", "commit": b.commitLatest = trig
            case "translate": b.translate = trig
            case "polish": b.polish = trig
            case "rewrite_menu", "rewrite": b.rewriteMenu = trig
            case "wrap_menu", "wrap": b.wrapMenu = trig
            case "ocr_latest", "ocr": b.ocrLatest = trig
            case "ocr_translate", "ocr_tr": b.ocrTranslate = trig
            default: break
            }
        }
        return b
    }
}

final class Fcitx5Helper: NSObject {
    private let abcID = "com.apple.keylayout.ABC"
    private let zhID = "org.fcitx.inputmethod.Fcitx5.zhHans"
    private let configPath = NSString(string: "~/.config/fcitx5-app-rules.conf").expandingTildeInPath
    private let enableAutoPair: Bool
    private let enableHud: Bool
    private let enableRemoteToggleHotkey: Bool
    private var rules: [String: String] = [:]
    private var lastMtime: Date?
    private var lastNotifiedInputSource: String?
    private var lastActiveBundleID: String?
    private var cachedIsChinese: Bool = false
    private var preRemoteInputSource: String?
    private let remoteOverlayApps: Set<String> = [
        "com.carriez.rustdesk",
        "com.youqu.todesk.mac",
        "com.todesk.mac",
        "com.oray.sunlogin.macclient",
        "com.netease.uuremote",
        "com.microsoft.rdc.macos",
        "com.utmapp.UTM",
    ]
    private let hud = InputHudPanel()
    private let aiResultPanel = AiResultPanel()
    private let quickAskPanel = QuickAskPanel()
    private lazy var voiceController = VoiceDictationController(hud: hud) { [weak self] rawText in
        self?.polishAndCommitVoice(rawText)
    }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var axPollTimer: Timer?
    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var remoteToggleHotKeyRef: EventHotKeyRef?
    private var hotKeyHandlerRef: EventHandlerRef?
    private var aiBusy = false
    private var pendingMenuText: String = ""
    private var pendingMenuEditable: Bool = false
    private var pendingSavedClipboard: String? = nil
    private var paletteSelectionText: String = ""
    private var paletteSelectionEditable: Bool = false
    private var axSettingsPrompted = false
    private var voiceSelectedContext: String = ""
    private var voiceSelectedEditable: Bool = false
    private var reselectWatchSource: DispatchSourceFileSystemObject?
    private var reselectWatchFd: Int32 = -1
    private let hotkeysPath = NSString(string: "~/.config/fcitx5-hotkeys.conf").expandingTildeInPath
    private var hotkeysMtime: Date = .distantPast
    private var hotkeyBindings = HotkeyBindings()
    private var hotkeyWatchCounter: Int = 0
    private var lastInputSourceChangeTime: Date = .distantPast

    // Cross-device cloud clipboard sync (text + image) via localhost bridge -> clip-hub SSE
    private let deviceId: String = {
        let p = NSString(string: "~/.local/share/fcitx5/rime/installation.yaml").expandingTildeInPath
        if let txt = try? String(contentsOfFile: p, encoding: .utf8) {
            for line in txt.split(separator: "\n") {
                if line.hasPrefix("installation_id:") {
                    let val = line.dropFirst("installation_id:".count)
                        .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                    if !val.isEmpty { return val }
                }
            }
        }
        return ProcessInfo.processInfo.hostName
    }()
    private var cloudClipEnabled = true
    private var lastLocalChangeCount: Int = NSPasteboard.general.changeCount
    private var lastClipSeq: Int = 0
    private var lastAppliedRemoteShas: Set<String> = []
    private var suppressClipPushUntil: Date = .distantPast
    private var clipWatchTimer: Timer?
    private var clipPollTimer: Timer?
    private var clipPollBusy = false
    private var activityToken: NSObjectProtocol?
    private var lastTSMReinforceTime: Date = .distantPast
    private var lastSecureAlertTime: Date = .distantPast
    private let chromiumElectronApps: Set<String> = [
        "com.google.antigravity",
        "com.google.Chrome",
        "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92",
        "com.trae.app",
        "com.electron.lark",
        "org.tabby",
    ]
    private let passwordManagerApps: Set<String> = [
        "com.apple.Passwords",
        "org.keepassxc.keepassxc",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
    ]
    private let concealedPasteboardTypes: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword",
        "de.petermaurer.TransientPasteboardType",
    ]

    private let excludedAutoPairApps: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable",
        "org.tabby",
        "com.termius-dmg.mac",
        "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92",
        "com.trae.app",
        "com.jetbrains.intellij.ce",
        "com.apple.dt.Xcode",
        "com.google.android.studio",
        "com.sublimetext.4",
        "com.carriez.rustdesk",
        "com.netease.uuremote",
        "com.microsoft.rdc.macos",
        "com.utmapp.UTM",
    ]

    // Shift + openKeyCode -> Shift + closeKeyCode (ANSI US virtual key codes)
    private let shiftPairMap: [CGKeyCode: CGKeyCode] = [
        25: 29, // Shift+9 ( -> Shift+0 ) => （|）
        33: 30, // Shift+[ { -> Shift+] } => 「|」
        43: 47, // Shift+, < -> Shift+. > => 《|》
        39: 39, // Shift+quote " -> Shift+quote " => “|”
    ]

    // Double-Tap Modifier detector state (双击 ⌥ 随手查 / 双击 ⌃ 语音指令，对称 Alfred 双击 ⌘，防误触)
    private struct DoubleTapState {
        var isDown: Bool = false
        var downTime: TimeInterval = 0
        var dirtied: Bool = false
        var lastCleanTapTime: TimeInterval = 0
    }
    private var optGlobalFlagsMon: Any?
    private var optGlobalKeyMon: Any?
    private var optLocalFlagsMon: Any?
    private var optLocalKeyMon: Any?
    private var spacerResetMouseMon: Any?
    private var spacerResetSeq: UInt64 = 0
    private var optTapState = DoubleTapState()
    private var ctrlTapState = DoubleTapState()

    init(enableAutoPair: Bool, enableHud: Bool, enableRemoteToggleHotkey: Bool) {
        self.enableAutoPair = enableAutoPair
        self.enableHud = enableHud
        self.enableRemoteToggleHotkey = enableRemoteToggleHotkey
        super.init()
        reloadRulesIfNeeded()
        lastNotifiedInputSource = currentInputSourceID()
        cachedIsChinese = lastNotifiedInputSource?.hasPrefix("org.fcitx.inputmethod.Fcitx5") == true
        lastActiveBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(appActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        if enableHud {
            DistributedNotificationCenter.default().addObserver(
                self,
                selector: #selector(inputSourceChanged(_:)),
                name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                object: nil
            )
        }
        installCarbonHotKeys()
        setupDoubleModifierDetector()
        installDarwinCommitObserver()
        setupReselectWatcher()
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "Fcitx5Helper real-time clipboard & IME companion"
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemDidWake(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        startCloudClipboardSync()

        NSLog(
            "[Fcitx5Helper] v3.3 started (dev=%@, tsm=on, secureWatch=on, aiCard=on, palette=%@, clip=%@, voice=%@, ask=%@, ocr=vision, reselect=on, rules=%d, hud=%@, autopair=%@, eventTap=%@, remoteHotkey=%@, cloudClip=sse)",
            deviceId,
            hotkeyBindings.actionPalette.displayLabel,
            hotkeyBindings.cloudClipboard.displayLabel,
            hotkeyBindings.voice.displayLabel,
            hotkeyBindings.quickAsk.displayLabel,
            rules.count,
            enableHud ? "on" : "off",
            enableAutoPair ? "on" : "off",
            enableAutoPair ? "zero-ipc" : "disabled",
            enableRemoteToggleHotkey ? "dynamic" : "off"
        )
        if enableAutoPair {
            tryInstallEventTapOrPoll()
        } else {
            NSLog("[Fcitx5Helper] CGEventTap disabled (--no-autopair); AXTrusted=%@", AXIsProcessTrusted() ? "true" : "false")
        }
    }

    private func installDarwinCommitObserver() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, obs, _, _, _ in
                guard let obs = obs else { return }
                let helper = Unmanaged<Fcitx5Helper>.fromOpaque(obs).takeUnretainedValue()
                DispatchQueue.main.async {
                    helper.commitLatestAiTranslation()
                }
            },
            "org.fcitx5suite.commitLatest" as CFString,
            nil,
            .deliverImmediately
        )
        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, obs, _, _, _ in
                guard let obs = obs else { return }
                let helper = Unmanaged<Fcitx5Helper>.fromOpaque(obs).takeUnretainedValue()
                DispatchQueue.main.async {
                    helper.pollRemoteClipboard()
                }
            },
            "org.fcitx5suite.clipEvent" as CFString,
            nil,
            .deliverImmediately
        )
    }

    @objc private func systemDidWake(_ note: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.pollRemoteClipboard()
        }
    }

    private func installCarbonHotKeys() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let handler: EventHandlerUPP = { _, event, userData in
            guard let userData = userData, let event = event else { return noErr }
            var hkID = EventHotKeyID()
            GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            let helper = Unmanaged<Fcitx5Helper>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async {
                helper.handleHotKey(id: hkID.id)
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), handler, 1, &eventSpec, refcon, &hotKeyHandlerRef)

        if enableRemoteToggleHotkey {
            updateRemoteToggleRegistration(forBundleID: lastActiveBundleID)
        }
        reloadHotkeysIfNeeded(force: true, notify: false)
    }

    private func reloadHotkeysIfNeeded(force: Bool = false, notify: Bool = false) {
        let fm = FileManager.default
        var curMtime: Date = .distantPast
        if let attrs = try? fm.attributesOfItem(atPath: hotkeysPath),
           let m = attrs[.modificationDate] as? Date {
            curMtime = m
        }
        if !force && curMtime == hotkeysMtime { return }
        hotkeysMtime = curMtime
        let newBindings = HotkeyBindings.load(fromFile: hotkeysPath)
        if !force && newBindings == hotkeyBindings { return }
        hotkeyBindings = newBindings

        for ref in hotKeyRefs {
            if let r = ref { UnregisterEventHotKey(r) }
        }
        hotKeyRefs.removeAll()

        func regTrigger(_ id: UInt32, _ name: String, _ trigger: HotkeyTrigger) {
            guard case let .carbon(kc, mods, disp) = trigger else { return }
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: 0x4635_484B, id: id)
            let st = RegisterEventHotKey(kc, mods, hkID, GetApplicationEventTarget(), 0, &ref)
            hotKeyRefs.append(ref)
            NSLog("[Fcitx5Helper] RegisterEventHotKey(%@=%@) status=%d", name, disp, st)
        }

        regTrigger(2, "commit_latest", hotkeyBindings.commitLatest)
        regTrigger(3, "translate", hotkeyBindings.translate)
        regTrigger(4, "polish", hotkeyBindings.polish)
        regTrigger(5, "voice", hotkeyBindings.voice)
        regTrigger(6, "rewrite_menu", hotkeyBindings.rewriteMenu)
        regTrigger(7, "wrap_menu", hotkeyBindings.wrapMenu)
        regTrigger(8, "cloud_clipboard", hotkeyBindings.cloudClipboard)
        regTrigger(9, "action_palette", hotkeyBindings.actionPalette)
        regTrigger(10, "quick_ask", hotkeyBindings.quickAsk)
        regTrigger(11, "ocr_latest", hotkeyBindings.ocrLatest)
        regTrigger(12, "ocr_translate", hotkeyBindings.ocrTranslate)

        voiceController.stopHint = hotkeyBindings.voice.displayLabel.isEmpty ? "触发热键" : hotkeyBindings.voice.displayLabel
        if notify {
            hud.showMessage("⌨️ 热键配置已热重载", dotColor: NSColor(srgbRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0), duration: 1.6)
        }
    }

    private func setupDoubleModifierDetector() {
        optGlobalFlagsMon = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] ev in
            self?.handleModifierFlagsChanged(ev)
        }
        optGlobalKeyMon = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            self?.resetDoubleTapStates()
            if ev.modifierFlags.contains(.command) {
                self?.writeSpacerResetMarker()
            }
        }
        spacerResetMouseMon = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            self?.writeSpacerResetMarker()
        }
        optLocalFlagsMon = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] ev in
            self?.handleModifierFlagsChanged(ev)
            return ev
        }
        optLocalKeyMon = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            self?.resetDoubleTapStates()
            return ev
        }
        NSLog("[Fcitx5Helper] Double-Tap Modifier detector active (opt=%@, ctrl=%@)",
              hotkeyBindings.quickAsk == .doubleOpt ? "quick_ask" : "off",
              hotkeyBindings.voice == .doubleCtrl ? "voice" : "off")
    }

    private func resetDoubleTapStates() {
        if optTapState.isDown { optTapState.dirtied = true }
        optTapState.lastCleanTapTime = 0
        if ctrlTapState.isDown { ctrlTapState.dirtied = true }
        ctrlTapState.lastCleanTapTime = 0
    }

    private func updateDoubleTap(
        state: inout DoubleTapState,
        targetNow: Bool,
        otherMod: Bool,
        now: TimeInterval
    ) -> Bool {
        if otherMod {
            state.dirtied = true
            state.lastCleanTapTime = 0
        }
        if !state.isDown && targetNow {
            state.isDown = true
            state.downTime = now
            state.dirtied = otherMod
            return false
        } else if state.isDown && !targetNow {
            state.isDown = false
            let held = now - state.downTime
            if !state.dirtied && held <= 0.30 {
                let gap = now - state.lastCleanTapTime
                if state.lastCleanTapTime > 0 && gap >= 0.04 && gap <= 0.36 {
                    state.lastCleanTapTime = 0
                    return true
                } else {
                    state.lastCleanTapTime = now
                }
            } else {
                state.lastCleanTapTime = 0
            }
        }
        return false
    }

    private func fireActionsForTrigger(_ target: HotkeyTrigger) {
        if hotkeyBindings.quickAsk == target { showQuickAskPanel(); return }
        if hotkeyBindings.voice == target { toggleVoiceDictation(); return }
        if hotkeyBindings.actionPalette == target { showActionPaletteMenu(); return }
        if hotkeyBindings.cloudClipboard == target { showCloudClipboardMenu(); return }
    }

    private func handleModifierFlagsChanged(_ ev: NSEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        let mods = ev.modifierFlags.intersection([.option, .command, .control, .shift])

        let optNow = mods.contains(.option)
        let optOther = !mods.subtracting(.option).isEmpty
        if updateDoubleTap(state: &optTapState, targetNow: optNow, otherMod: optOther, now: now) {
            fireActionsForTrigger(.doubleOpt)
        }

        let ctrlNow = mods.contains(.control)
        let ctrlOther = !mods.subtracting(.control).isEmpty
        if updateDoubleTap(state: &ctrlTapState, targetNow: ctrlNow, otherMod: ctrlOther, now: now) {
            if Date().timeIntervalSince(lastInputSourceChangeTime) >= 0.45 {
                fireActionsForTrigger(.doubleCtrl)
            }
        }
    }

    // 当本机前台正在用 RustDesk 等远控另一台设备时，动态注销本机 Ctrl+Opt+Space，确保热键 100% 透传给远端（兼容 map 与 Translate 模式）；切出远控立刻恢复注册以接收另一台设备的远控切换
    private func updateRemoteToggleRegistration(forBundleID bid: String?) {
        guard enableRemoteToggleHotkey else { return }
        let inRemoteClient = bid.map { remoteOverlayApps.contains($0) } ?? false
        if inRemoteClient {
            if let ref = remoteToggleHotKeyRef {
                UnregisterEventHotKey(ref)
                remoteToggleHotKeyRef = nil
                NSLog("[Fcitx5Helper] remote hotkey paused locally (frontmost=%@)", bid ?? "nil")
            }
        } else {
            if remoteToggleHotKeyRef == nil {
                var ref: EventHotKeyRef?
                let hkID = EventHotKeyID(signature: 0x4635_484B, id: 1)
                let ctrlOpt = UInt32(controlKey | optionKey)
                let st = RegisterEventHotKey(49, ctrlOpt, hkID, GetApplicationEventTarget(), 0, &ref)
                remoteToggleHotKeyRef = ref
                NSLog("[Fcitx5Helper] RegisterEventHotKey(Ctrl+Opt+Space) status=%d", st)
            }
        }
    }

    private func toggleVoiceDictation() {
        if !voiceController.active {
            let sel = readAXSelectedText()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            voiceSelectedContext = sel
            voiceSelectedEditable = !sel.isEmpty && isFocusedElementEditable()
            if !sel.isEmpty {
                hud.showMessage("🎙️ 语音改写选区（请说出要求…）", dotColor: NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0), duration: 0)
            }
        }
        voiceController.toggle()
    }

    private func handleHotKey(id: UInt32) {
        resetDoubleTapStates()
        switch id {
        case 1:
            if let bid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
               remoteOverlayApps.contains(bid) {
                return
            }
            toggleChineseEnglish()
        case 2:
            commitLatestAiTranslation()
        case 3:
            runSelectedTextAi(endpoint: "/translate", loadingLabel: "⏳ AI 翻译中…", doneLabel: "🌐 已替换译文")
        case 4:
            runSelectedTextAi(endpoint: "/polish", loadingLabel: "✨ AI 润色中…", doneLabel: "✨ 已替换为润色文本")
        case 5:
            toggleVoiceDictation()
        case 6:
            showRewriteToneMenu()
        case 7:
            showWrapSelectionMenu()
        case 8:
            showCloudClipboardMenu()
        case 9:
            showActionPaletteMenu()
        case 10:
            showQuickAskPanel()
        case 11:
            triggerOcrLatestImage(translateAfter: false)
        case 12:
            triggerOcrLatestImage(translateAfter: true)
        default:
            break
        }
    }

    private func showActionPaletteMenu() {
        let axSel = readAXSelectedText()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        paletteSelectionText = axSel
        paletteSelectionEditable = !axSel.isEmpty && isFocusedElementEditable()

        let menu = NSMenu(title: "⚡ AI & 文本效率指挥栏")
        let headerTitle: String
        if !axSel.isEmpty {
            let oneLine = axSel.replacingOccurrences(of: "\n", with: " ")
            let short = oneLine.count > 18 ? String(oneLine.prefix(18)) + "…" : oneLine
            headerTitle = "📝 已选「\(short)」（\(axSel.count)字）· 敲字母秒选"
        } else {
            headerTitle = "⚡ AI & 文本指挥栏 · 敲右侧字母秒选"
        }
        let header = NSMenuItem(title: headerTitle, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(NSMenuItem.separator())

        func addDirect(_ title: String, key: String, action: Selector, tag: Int = 0, obj: Any? = nil) {
            let mi = NSMenuItem(title: title, action: action, keyEquivalent: key)
            mi.keyEquivalentModifierMask = []
            mi.target = self
            mi.tag = tag
            mi.representedObject = obj
            menu.addItem(mi)
        }

        addDirect("🌐 翻译选中文本（中↔英）", key: "e", action: #selector(onPaletteTranslate(_:)))
        addDirect("✨ 纠错与润色选区", key: "r", action: #selector(onPalettePolish(_:)))
        addDirect("🤖 生成命令（Shell / SQL / 正则）", key: "m", action: #selector(onPaletteRewriteSubItem(_:)), obj: "cmd")

        let rewriteItem = NSMenuItem(title: "✍️ AI 语气改写", action: nil, keyEquivalent: "")
        let rewriteSub = NSMenu(title: "AI 语气改写")
        let rewriteStyles: [(String, String)] = [
            ("💬 改写为高情商委婉回复", "polite"),
            ("📝 改写为精炼工作汇报", "report"),
            ("📧 改写为正式英文邮件", "email_en"),
            ("🔖 生成规范 Git Commit Message", "commit"),
        ]
        for (title, mode) in rewriteStyles {
            let si = NSMenuItem(title: title, action: #selector(onPaletteRewriteSubItem(_:)), keyEquivalent: "")
            si.target = self
            si.representedObject = mode
            rewriteSub.addItem(si)
        }
        rewriteItem.submenu = rewriteSub
        menu.addItem(rewriteItem)

        let wrapItem = NSMenuItem(title: "🧩 成对符号包裹选区", action: nil, keyEquivalent: "")
        let wrapSub = NSMenu(title: "成对符号包裹")
        let pairs: [(String, String)] = [
            ("（ ） 全角括号", "（|）"),
            ("“ ” 中文双引号", "“|”"),
            ("「 」 直角引号", "「|」"),
            ("《 》 书名号", "《|》"),
            ("【 】 方头括号", "【|】"),
            ("` ` 行内代码", "`|`"),
            ("( ) 英文括号", "(|)"),
            ("\" \" 英文双引号", "\"|\""),
        ]
        for (title, spec) in pairs {
            let si = NSMenuItem(title: title, action: #selector(onPaletteWrapSubItem(_:)), keyEquivalent: "")
            si.target = self
            si.representedObject = spec
            wrapSub.addItem(si)
        }
        wrapItem.submenu = wrapSub
        menu.addItem(wrapItem)

        menu.addItem(NSMenuItem.separator())
        addDirect("📝 截图离线提字（Vision OCR）", key: "o", action: #selector(onOcrLatestImage(_:)), tag: 0)
        addDirect("🌐 截图提字并译英（OCR + 译）", key: "t", action: #selector(onOcrLatestImage(_:)), tag: 1)
        let clipHint = hotkeyBindings.cloudClipboard.displayLabel
        addDirect(clipHint.isEmpty ? "☁️ 跨端云剪贴板历史" : "☁️ 跨端云剪贴板历史（\(clipHint)）", key: "v", action: #selector(onPaletteCloudClip(_:)))

        menu.addItem(NSMenuItem.separator())
        let voiceHint = hotkeyBindings.voice.displayLabel
        addDirect(voiceHint.isEmpty ? "🎙️ 语音输入 / 语音指令" : "🎙️ 语音输入 / 语音指令（\(voiceHint)）", key: "s", action: #selector(onPaletteVoice(_:)))
        let askHint = hotkeyBindings.quickAsk.displayLabel
        addDirect(askHint.isEmpty ? "🧠 随手查 / 随手记" : "🧠 随手查 / 随手记（\(askHint)）", key: "q", action: #selector(onPaletteQuickAsk(_:)))
        addDirect("⚡ 上屏候选窗最新结果（ofy / oai）", key: "c", action: #selector(onPaletteCommitLatest(_:)))

        if let statsSummary = readLocalTypingStatsSummary() {
            menu.addItem(NSMenuItem.separator())
            let stItem = NSMenuItem(title: "📊 \(statsSummary)", action: #selector(onCopyTypingStats(_:)), keyEquivalent: "")
            stItem.target = self
            stItem.representedObject = statsSummary
            menu.addItem(stItem)
        }
        menu.addItem(NSMenuItem.separator())
        let cfgItem = NSMenuItem(title: "⚙️ 自定义热键配置（fcitx5-hotkeys.conf）", action: #selector(onOpenHotkeysConfig(_:)), keyEquivalent: "")
        cfgItem.target = self
        menu.addItem(cfgItem)

        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func onPaletteTranslate(_ sender: NSMenuItem) {
        runSelectedTextAi(endpoint: "/translate", loadingLabel: "⏳ AI 翻译中…", doneLabel: "🌐 已替换译文")
    }

    @objc private func onPalettePolish(_ sender: NSMenuItem) {
        runSelectedTextAi(endpoint: "/polish", loadingLabel: "✨ AI 润色中…", doneLabel: "✨ 已替换为润色文本")
    }

    @objc private func onPaletteCloudClip(_ sender: NSMenuItem) {
        showCloudClipboardMenu()
    }

    @objc private func onPaletteVoice(_ sender: NSMenuItem) {
        toggleVoiceDictation()
    }

    @objc private func onPaletteQuickAsk(_ sender: NSMenuItem) {
        showQuickAskPanel()
    }

    @objc private func onPaletteCommitLatest(_ sender: NSMenuItem) {
        commitLatestAiTranslation()
    }

    @objc private func onOpenHotkeysConfig(_ sender: NSMenuItem) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: hotkeysPath) {
            let dir = (hotkeysPath as NSString).deletingLastPathComponent
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? HotkeyBindings.defaultConfigTemplate.write(toFile: hotkeysPath, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: hotkeysPath))
        hud.showMessage("⚙️ 已打开热键配置，保存后自动生效", dotColor: NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0), duration: 2.0)
    }

    @objc private func onPaletteRewriteSubItem(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? String else { return }
        if aiBusy { return }
        guard ensureAccessibilityForSelection() else { return }
        let cached = paletteSelectionText
        let cachedEditable = paletteSelectionEditable
        paletteSelectionText = ""
        if !cached.isEmpty {
            executeRewriteOrCmd(text: cached, mode: mode, isEditable: cachedEditable, savedText: nil)
            return
        }
        let isEditable = isFocusedElementEditable()
        captureSelectedText { [weak self] grabbed, saved in
            guard let self = self else { return }
            if grabbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let hint = self.hotkeyBindings.actionPalette.displayLabel
                self.hud.showMessage("请先选中一段文本再按 \(hint.isEmpty ? "⌥Space" : hint)", dotColor: .systemOrange, duration: 1.5)
                return
            }
            self.executeRewriteOrCmd(text: grabbed, mode: mode, isEditable: isEditable, savedText: saved)
        }
    }

    @objc private func onPaletteWrapSubItem(_ sender: NSMenuItem) {
        guard let spec = sender.representedObject as? String else { return }
        guard ensureAccessibilityForSelection() else { return }
        let cached = paletteSelectionText
        paletteSelectionText = ""
        let applyWrap: (String) -> Void = { [weak self] txt in
            guard let self = self else { return }
            let parts = spec.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return }
            let wrapped = parts[0] + txt + parts[1]
            self.pasteTextRestoringClipboard(wrapped, cancelPreeditFirst: false)
            self.hud.showMessage("已包裹 " + parts[0] + "…" + parts[1], dotColor: NSColor(srgbRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0), duration: 0.9)
        }
        if !cached.isEmpty {
            applyWrap(cached)
            return
        }
        captureSelectedText { [weak self] grabbed, _ in
            guard let self = self else { return }
            if grabbed.isEmpty {
                let hint = self.hotkeyBindings.actionPalette.displayLabel
                self.hud.showMessage("请先选中文本再按 \(hint.isEmpty ? "⌥Space" : hint) 包裹", dotColor: .systemOrange, duration: 1.4)
                return
            }
            applyWrap(grabbed)
        }
    }

    private func showQuickAskPanel() {
        let prevApp = NSWorkspace.shared.frontmostApplication
        let prefill = readAXSelectedText()
        quickAskPanel.toggle(
            initialQuery: prefill,
            previousApp: prevApp,
            onAsk: { [weak self] query, mode, domain, done in
                self?.callBridge(endpoint: "/ask", payload: ["query": query, "mode": mode, "domain": domain], timeout: 22.0, completion: done)
            },
            onCommit: { [weak self] answer, prev in
                guard let self = self else { return }
                prev?.activate(options: [])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                    self.pasteTextRestoringClipboard(answer, cancelPreeditFirst: false)
                    self.hud.showMessage("🧠 已上屏到原窗口", dotColor: NSColor(srgbRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0), duration: 1.2)
                }
            }
        )
    }

    // MARK: - AI Bridge & Clipboard Injection

    private func callBridge(endpoint: String, payload: [String: Any]?, timeout: TimeInterval, completion: @escaping ([String: Any]?) -> Void) {
        guard let url = URL(string: bridgeBaseURL + endpoint) else {
            completion(nil)
            return
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        if let payload = payload {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        } else {
            req.httpMethod = "GET"
        }
        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            DispatchQueue.main.async { completion(obj) }
        }.resume()
    }

    private func pasteTextRestoringClipboard(_ text: String, cancelPreeditFirst: Bool = false) {
        let pb = NSPasteboard.general
        let savedItems: [NSPasteboardItem] = pb.pasteboardItems?.compactMap { item in
            let copy = NSPasteboardItem()
            for t in item.types {
                if let d = item.data(forType: t) { copy.setData(d, forType: t) }
            }
            return copy
        } ?? []

        suppressClipPushUntil = Date().addingTimeInterval(2.0)
        if cancelPreeditFirst {
            postKey(53, flags: []) // Escape clears Rime ofy preedit
        }
        let delayBeforePaste = cancelPreeditFirst ? 0.05 : 0.03
        DispatchQueue.main.asyncAfter(deadline: .now() + delayBeforePaste) { [weak self] in
            guard let self = self else { return }
            self.suppressClipPushUntil = Date().addingTimeInterval(2.0)
            pb.clearContents()
            pb.setString(text, forType: .string)
            self.lastLocalChangeCount = pb.changeCount
            self.postKey(9, flags: .maskCommand) // Cmd+V
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                if !savedItems.isEmpty {
                    self.suppressClipPushUntil = Date().addingTimeInterval(1.5)
                    pb.clearContents()
                    pb.writeObjects(savedItems)
                    self.lastLocalChangeCount = pb.changeCount
                }
            }
        }
    }

    private func commitLatestAiTranslation() {
        callBridge(endpoint: "/last-translation", payload: nil, timeout: 1.5) { [weak self] res in
            guard let self = self else { return }
            guard let text = res?["result"] as? String, !text.isEmpty else {
                self.hud.showMessage("暂无待上屏译文（先敲 ofy/oai + 双拼）", dotColor: .systemOrange, duration: 1.4)
                return
            }
            self.pasteTextRestoringClipboard(text, cancelPreeditFirst: true)
            self.hud.showMessage("🌐 已上屏：" + text, dotColor: NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0), duration: 1.1)
        }
    }

    private func ensureAccessibilityForSelection() -> Bool {
        if AXIsProcessTrusted() { return true }
        hud.showMessage("⚠️ 请在「系统设置 → 辅助功能」勾选 Fcitx5Helper", dotColor: .systemOrange, duration: 3.0)
        if !axSettingsPrompted {
            axSettingsPrompted = true
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
        return false
    }

    private func isFocusedElementEditable() -> Bool {
        let sysWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sysWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focused = focusedRef else { return false }
        let ax = focused as! AXUIElement

        var editableAttr: CFTypeRef?
        if AXUIElementCopyAttributeValue(ax, "AXEditable" as CFString, &editableAttr) == .success,
           let flag = editableAttr as? Bool {
            return flag
        }

        var roleRef: CFTypeRef?
        let role = (AXUIElementCopyAttributeValue(ax, kAXRoleAttribute as CFString, &roleRef) == .success)
            ? (roleRef as? String ?? "")
            : ""
        let editableRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]
        if editableRoles.contains(role) {
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(ax, kAXValueAttribute as CFString, &settable) == .success {
                return settable.boolValue
            }
            return true
        }
        return false
    }

    private func deliverAiResult(_ out: String, cardTitle: String, replacedHudLabel: String, isEditable: Bool) {
        if isEditable {
            pasteTextRestoringClipboard(out, cancelPreeditFirst: false)
            hud.showMessage(replacedHudLabel, dotColor: NSColor(srgbRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0), duration: 1.2)
        } else {
            // Read-only selection (webpage, chat reply, PDF, docs): copy to clipboard AND show floating glass card!
            hud.hide()
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(out, forType: .string)
            lastLocalChangeCount = pb.changeCount
            aiResultPanel.show(title: cardTitle, text: out) { [weak self] txt in
                self?.pasteTextRestoringClipboard(txt, cancelPreeditFirst: false)
            }
        }
    }

    private func runSelectedTextAi(endpoint: String, loadingLabel: String, doneLabel: String) {
        if aiBusy { return }
        guard ensureAccessibilityForSelection() else { return }
        let isEditable = isFocusedElementEditable()
        aiBusy = true
        captureSelectedText { [weak self] grabbed, savedText in
            guard let self = self else { return }
            if grabbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.aiBusy = false
                self.hud.showMessage("请先选中一段文本再触发", dotColor: .systemOrange, duration: 1.5)
                return
            }
            self.hud.showMessage(loadingLabel, dotColor: NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0), duration: 0)
            self.callBridge(endpoint: endpoint, payload: ["text": grabbed], timeout: 9.5) { res in
                self.aiBusy = false
                if let out = res?["result"] as? String, !out.isEmpty {
                    let fixes = res?["fixes"] as? [String] ?? []
                    let tip = (res?["tip"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedIn = grabbed.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedOut = out.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmedOut == trimmedIn {
                        if !tip.isEmpty {
                            self.hud.showMessage("💡 \(tip)", dotColor: NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0), duration: 3.2)
                        } else {
                            self.hud.showMessage("✅ 语句通顺，未发现错别字", dotColor: NSColor(srgbRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0), duration: 1.6)
                        }
                        return
                    }
                    let cardTitle: String
                    let hudLabel: String
                    if endpoint == "/translate" {
                        cardTitle = "🌐 AI 译文"
                        hudLabel = doneLabel
                    } else if !fixes.isEmpty {
                        let fStr = fixes.prefix(2).joined(separator: "、")
                        cardTitle = "✨ 纠错：\(fStr)"
                        hudLabel = tip.isEmpty ? "✨ 已纠错：\(fStr)" : "✨ 纠错：\(fStr) · \(tip)"
                    } else {
                        cardTitle = "✨ AI 纠错润色"
                        hudLabel = tip.isEmpty ? doneLabel : "✨ 已润色 · \(tip)"
                    }
                    let cardBody = (!isEditable && !tip.isEmpty) ? "\(out)\n\n💡 \(tip)" : out
                    self.deliverAiResult(isEditable ? out : cardBody, cardTitle: cardTitle, replacedHudLabel: hudLabel, isEditable: isEditable)
                    if isEditable && (!fixes.isEmpty || !tip.isEmpty) {
                        self.hud.showMessage(hudLabel, dotColor: NSColor(srgbRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0), duration: 2.6)
                    }
                } else {
                    if let s = savedText {
                        self.suppressClipPushUntil = Date().addingTimeInterval(1.5)
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(s, forType: .string)
                        self.lastLocalChangeCount = pb.changeCount
                    }
                    self.hud.showMessage("AI 服务响应超时", dotColor: .systemRed, duration: 1.6)
                }
            }
        }
    }

    private func captureSelectedText(_ completion: @escaping (String, String?) -> Void) {
        let pb = NSPasteboard.general
        let savedText = pb.string(forType: .string)
        // Layer 1: Direct macOS Accessibility read (1ms, zero clipboard conflict, immune to held modifier keys)
        if let axSel = readAXSelectedText(), !axSel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            completion(axSel, savedText)
            return
        }
        // Layer 2: Clean .privateState Cmd+C fallback for Electron/WebView/Word with retry polling (up to 360ms)
        suppressClipPushUntil = Date().addingTimeInterval(2.5)
        let prevCount = pb.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self = self else { return }
            self.postKey(8, flags: .maskCommand) // clean Cmd+C without leaked Ctrl/Opt
            var attempts = 0
            func poll() {
                attempts += 1
                if pb.changeCount != prevCount {
                    self.lastLocalChangeCount = pb.changeCount
                    let grabbed = pb.string(forType: .string) ?? ""
                    completion(grabbed, savedText)
                    return
                }
                if attempts >= 12 {
                    completion("", savedText)
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { poll() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { poll() }
        }
    }

    private func showRewriteToneMenu() {
        if aiBusy { return }
        guard ensureAccessibilityForSelection() else { return }
        let isEditable = isFocusedElementEditable()
        captureSelectedText { [weak self] grabbed, saved in
            guard let self = self else { return }
            if grabbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let hint = self.hotkeyBindings.actionPalette.displayLabel
                self.hud.showMessage("请先选中一段文本再按 \(hint.isEmpty ? "⌥Space" : hint)", dotColor: .systemOrange, duration: 1.4)
                return
            }
            self.pendingMenuText = grabbed
            self.pendingMenuEditable = isEditable
            self.pendingSavedClipboard = saved
            let menu = NSMenu(title: "AI 语气改写与命令生成")
            let styles: [(String, String)] = [
                ("🧠 随手查大脑 / 联网搜 / 记待办 (双击 ⌥)", "quick_ask"),
                ("🤖 生成 Shell / SQL / 正则命令", "cmd"),
                ("💬 高情商委婉沟通", "polite"),
                ("📊 专业简洁工作汇报", "report"),
                ("📧 地道英文邮件", "email_en"),
                ("🏷️ 精炼 Git Commit", "commit"),
            ]
            for (title, mode) in styles {
                let item = NSMenuItem(title: title, action: #selector(self.onRewriteMenuSelected(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = mode
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }

    @objc private func onRewriteMenuSelected(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? String, !pendingMenuText.isEmpty else { return }
        if mode == "quick_ask" {
            let txt = pendingMenuText
            pendingMenuText = ""
            pendingSavedClipboard = nil
            let prevApp = NSWorkspace.shared.frontmostApplication
            quickAskPanel.toggle(
                initialQuery: txt,
                previousApp: prevApp,
                onAsk: { [weak self] query, m, domain, done in
                    self?.callBridge(endpoint: "/ask", payload: ["query": query, "mode": m, "domain": domain], timeout: 22.0, completion: done)
                },
                onCommit: { [weak self] answer, prev in
                    guard let self = self else { return }
                    prev?.activate(options: [])
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                        self.pasteTextRestoringClipboard(answer, cancelPreeditFirst: false)
                    }
                }
            )
            return
        }
        let text = pendingMenuText
        let isEditable = pendingMenuEditable
        let savedText = pendingSavedClipboard
        pendingMenuText = ""
        pendingSavedClipboard = nil
        executeRewriteOrCmd(text: text, mode: mode, isEditable: isEditable, savedText: savedText)
    }

    private func executeRewriteOrCmd(text: String, mode: String, isEditable: Bool, savedText: String?) {
        if aiBusy { return }
        aiBusy = true
        let isCmd = (mode == "cmd")
        hud.showMessage(isCmd ? "🤖 AI 生成命令中…" : "✨ AI 改写中…", dotColor: NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0), duration: 0)
        let ep = isCmd ? "/cmd" : "/rewrite"
        let payload: [String: Any] = isCmd ? ["text": text] : ["text": text, "mode": mode]
        callBridge(endpoint: ep, payload: payload, timeout: 9.5) { [weak self] res in
            guard let self = self else { return }
            self.aiBusy = false
            if let out = res?["result"] as? String, !out.isEmpty {
                self.deliverAiResult(
                    out,
                    cardTitle: isCmd ? "🤖 AI 生成命令" : "✨ AI 改写结果",
                    replacedHudLabel: isCmd ? "🤖 已替换为命令" : "✨ 已替换为改写文本",
                    isEditable: isEditable
                )
            } else {
                if let s = savedText {
                    self.suppressClipPushUntil = Date().addingTimeInterval(2.0)
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(s, forType: .string)
                    self.lastLocalChangeCount = pb.changeCount
                }
                self.hud.showMessage("AI 改写响应超时", dotColor: .systemRed, duration: 1.6)
            }
        }
    }

    private func showWrapSelectionMenu() {
        guard ensureAccessibilityForSelection() else { return }
        captureSelectedText { [weak self] grabbed, saved in
            guard let self = self else { return }
            if grabbed.isEmpty {
                let hint = self.hotkeyBindings.actionPalette.displayLabel
                self.hud.showMessage("请先选中文本再按 \(hint.isEmpty ? "⌥Space" : hint) 包裹", dotColor: .systemOrange, duration: 1.4)
                return
            }
            self.pendingMenuText = grabbed
            self.pendingSavedClipboard = saved
            let menu = NSMenu(title: "成对符号包裹")
            let pairs: [(String, String)] = [
                ("（ ） 全角括号", "（|）"),
                ("“ ” 中文双引号", "“|”"),
                ("「 」 直角引号", "「|」"),
                ("《 》 书名号", "《|》"),
                ("【 】 方头括号", "【|】"),
                ("` ` 行内代码", "`|`"),
                ("( ) 英文括号", "(|)"),
                ("\" \" 英文双引号", "\"|\""),
            ]
            for (title, spec) in pairs {
                let item = NSMenuItem(title: title, action: #selector(self.onWrapMenuSelected(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = spec
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }

    @objc private func onWrapMenuSelected(_ sender: NSMenuItem) {
        guard let spec = sender.representedObject as? String, !pendingMenuText.isEmpty else { return }
        let parts = spec.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let wrapped = parts[0] + pendingMenuText + parts[1]
        pendingMenuText = ""
        pendingSavedClipboard = nil
        pasteTextRestoringClipboard(wrapped, cancelPreeditFirst: false)
        hud.showMessage("已包裹 " + parts[0] + "…" + parts[1], dotColor: NSColor(srgbRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0), duration: 0.9)
    }

    // MARK: - Cross-Device Cloud Clipboard Sync (Text + Image)

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private lazy var customDeviceLabels: [String: String] = {
        var map: [String: String] = [:]
        var raw = ProcessInfo.processInfo.environment["FCITX5_DEVICE_LABELS"] ?? ""
        if raw.isEmpty {
            let envPath = NSString(string: "~/.config/fcitx5-suite/suite.env").expandingTildeInPath
            if let txt = try? String(contentsOfFile: envPath, encoding: .utf8) {
                for line in txt.split(separator: "\n") {
                    let s = line.trimmingCharacters(in: .whitespaces)
                    if s.hasPrefix("FCITX5_DEVICE_LABELS=") {
                        raw = String(s.dropFirst("FCITX5_DEVICE_LABELS=".count))
                            .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                        break
                    }
                }
            }
        }
        for pair in raw.split(separator: ",") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            if parts.count == 2 {
                let k = parts[0].trimmingCharacters(in: .whitespaces)
                let v = parts[1].trimmingCharacters(in: .whitespaces)
                if !k.isEmpty && !v.isEmpty { map[k] = v }
            }
        }
        return map
    }()

    private func deviceLabel(_ id: String) -> String {
        if let mapped = customDeviceLabels[id] { return mapped }
        return id
    }

    private func startCloudClipboardSync() {
        let pb = NSPasteboard.general
        lastLocalChangeCount = pb.changeCount
        // Seed current seq from hub without pushing stale startup pasteboard
        callBridge(endpoint: "/clip/poll?device=\(deviceId)&since=0", payload: nil, timeout: 6.0) { [weak self] res in
            guard let self = self else { return }
            if let seq = res?["seq"] as? Int, seq > self.lastClipSeq {
                self.lastClipSeq = seq
            }
        }
        clipWatchTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.checkLocalPasteboardAndPush()
            self.hotkeyWatchCounter += 1
            if self.hotkeyWatchCounter >= 6 {
                self.hotkeyWatchCounter = 0
                self.reloadHotkeysIfNeeded(force: false, notify: true)
            }
        }
        // SSE wakes pollRemoteClipboard() in <50ms via Darwin notify; 8s timer is belt-and-suspenders catch-up
        clipPollTimer = Timer.scheduledTimer(withTimeInterval: 8.0, repeats: true) { [weak self] _ in
            self?.pollRemoteClipboard()
        }
    }

    private func extractPasteboardPng(_ pb: NSPasteboard, requireExplicitPng: Bool) -> (Data, String)? {
        let types = Set((pb.types ?? []).map { $0.rawValue })
        // Avoid treating Finder file icon thumbnails as pasted images when copying file URLs
        if types.contains(NSPasteboard.PasteboardType.fileURL.rawValue) && !types.contains(NSPasteboard.PasteboardType.png.rawValue) {
            return nil
        }
        var rawPng: Data?
        var dims = ""
        if let d = pb.data(forType: .png), !d.isEmpty {
            rawPng = d
            if let rep = NSBitmapImageRep(data: d) {
                dims = "\(rep.pixelsWide)×\(rep.pixelsHigh)"
            }
        } else if !requireExplicitPng, let d = pb.data(forType: .tiff), !d.isEmpty, let rep = NSBitmapImageRep(data: d) {
            dims = "\(rep.pixelsWide)×\(rep.pixelsHigh)"
            rawPng = rep.representation(using: .png, properties: [:])
        }
        guard var png = rawPng, !png.isEmpty else { return nil }
        if png.count > 5_500_000, let img = NSImage(data: png) {
            let maxSide: CGFloat = 1920
            let scale = min(1.0, maxSide / max(img.size.width, img.size.height))
            let newSize = NSSize(width: max(1, round(img.size.width * scale)), height: max(1, round(img.size.height * scale)))
            let resized = NSImage(size: newSize)
            resized.lockFocus()
            img.draw(in: NSRect(origin: .zero, size: newSize), from: NSRect(origin: .zero, size: img.size), operation: .copy, fraction: 1.0)
            resized.unlockFocus()
            if let tiff = resized.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let smaller = rep.representation(using: .png, properties: [:]) {
                png = smaller
                dims = "\(Int(newSize.width))×\(Int(newSize.height))"
            }
        }
        guard png.count <= 8_000_000 else { return nil }
        let label = dims.isEmpty ? "图片 (\(png.count / 1024) KB)" : "图片 \(dims) (\(png.count / 1024) KB)"
        return (png, label)
    }

    private func sendClipPush(payload: [String: Any], desc: String, changeCountAtCapture: Int, attempt: Int = 1) {
        let timeout: TimeInterval = (payload["type"] as? String == "image") ? 20.0 : 9.0
        callBridge(endpoint: "/clip/push", payload: payload, timeout: timeout) { [weak self] res in
            guard let self = self else { return }
            if res?["ok"] as? Bool == true {
                if let seq = res?["seq"] as? Int, seq > self.lastClipSeq {
                    self.lastClipSeq = seq
                }
                let ms = res?["ms"] as? Int ?? 0
                let dedup = res?["dedup"] as? Bool ?? false
                NSLog("[Fcitx5Helper] cloudClip pushed %@ (%d ms, seq=%d, dedup=%@)", desc, ms, self.lastClipSeq, dedup ? "true" : "false")
            } else {
                let err = res?["error"] as? String ?? "bridge timeout/offline"
                NSLog("[Fcitx5Helper] cloudClip push FAILED (%@, attempt=%d): %@", desc, attempt, err)
                if attempt < 2 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        guard let self = self, NSPasteboard.general.changeCount == changeCountAtCapture else { return }
                        self.sendClipPush(payload: payload, desc: desc, changeCountAtCapture: changeCountAtCapture, attempt: attempt + 1)
                    }
                }
            }
        }
    }

    private func checkLocalPasteboardAndPush() {
        guard cloudClipEnabled else { return }
        let pb = NSPasteboard.general
        let curCount = pb.changeCount
        if curCount == lastLocalChangeCount { return }
        lastLocalChangeCount = curCount
        // Only suppress during our OWN internal AI paste/copy operations
        if Date() < suppressClipPushUntil { return }

        // Skip password managers / concealed clipboard entries
        let typeNames = Set((pb.types ?? []).map { $0.rawValue })
        if !concealedPasteboardTypes.isDisjoint(with: typeNames) { return }

        let plainText = pb.string(forType: .string)
        let hasNonEmptyText = !(plainText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

        // If explicit PNG (screenshot/copied image) OR pure image without plain text -> push as image.
        // If rich text (plain text + .tiff thumbnail from WeChat/Browser/Word) -> prefer text!
        if let (png, label) = extractPasteboardPng(pb, requireExplicitPng: hasNonEmptyText) {
            let sha = sha256Hex(png)
            if lastAppliedRemoteShas.contains(sha) {
                return
            }
            lastAppliedRemoteShas.removeAll()
            let b64 = png.base64EncodedString()
            sendClipPush(
                payload: ["device": deviceId, "type": "image", "image_b64": b64, "preview": label],
                desc: "image \(png.count / 1024) KB",
                changeCountAtCapture: curCount
            )
            return
        }

        if let str = plainText, hasNonEmptyText {
            writeClipboardCacheFile(str)
            let data = Data(str.utf8)
            if data.count > 500_000 { return }
            let sha = sha256Hex(data)
            if lastAppliedRemoteShas.contains(sha) {
                return
            }
            lastAppliedRemoteShas.removeAll()
            sendClipPush(
                payload: ["device": deviceId, "type": "text", "text": str],
                desc: "text \(data.count) bytes",
                changeCountAtCapture: curCount
            )
        }
    }

    private func writeClipboardCacheFile(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4096 else { return }
        let rimeCache = NSString(string: "~/.local/share/fcitx5/rime/clip_latest.txt").expandingTildeInPath
        try? trimmed.write(toFile: rimeCache, atomically: true, encoding: .utf8)
        try? trimmed.write(toFile: "/tmp/fcitx5-clip-latest.txt", atomically: true, encoding: .utf8)
    }

    private func relativeTimeLabel(from item: [String: Any]) -> String {
        let rawTs: Double
        if let n = item["ts"] as? NSNumber {
            rawTs = n.doubleValue
        } else if let d = item["ts"] as? Double {
            rawTs = d
        } else if let i = item["ts"] as? Int {
            rawTs = Double(i)
        } else {
            return ""
        }
        guard rawTs > 0 else { return "" }
        let tsSec = rawTs > 1_000_000_000_000.0 ? (rawTs / 1000.0) : rawTs
        let diff = max(0.0, Date().timeIntervalSince1970 - tsSec)
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(Int(diff / 60))分钟前" }
        if diff < 86400 { return "\(Int(diff / 3600))小时前" }
        if diff < 7 * 86400 { return "\(Int(diff / 86400))天前" }
        let fmt = DateFormatter()
        fmt.dateFormat = "MM-dd"
        return fmt.string(from: Date(timeIntervalSince1970: tsSec))
    }

    private func pollRemoteClipboard(force: Bool = false) {
        if !force {
            guard cloudClipEnabled, !clipPollBusy, !aiBusy else { return }
        } else {
            guard !clipPollBusy else { return }
        }
        clipPollBusy = true
        let qDev = deviceId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let sinceVal = force ? 0 : lastClipSeq
        let ep = "/clip/poll?device=\(qDev)&since=\(sinceVal)"
        callBridge(endpoint: ep, payload: nil, timeout: 14.0) { [weak self] res in
            guard let self = self else { return }
            self.clipPollBusy = false
            guard let res = res, res["ok"] as? Bool == true else {
                if force {
                    self.hud.showMessage("⚠️ 拉取失败，请检查云剪贴板服务", dotColor: .systemOrange, duration: 1.5)
                }
                return
            }
            let newSeq = res["seq"] as? Int ?? 0
            guard res["changed"] as? Bool == true,
                  let item = res["item"] as? [String: Any] else {
                if newSeq > self.lastClipSeq { self.lastClipSeq = newSeq }
                if force {
                    self.hud.showMessage("☁️ 跨端剪贴板已是最新", dotColor: NSColor(srgbRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0), duration: 1.3)
                }
                return
            }
            let itemSeq = item["seq"] as? Int ?? newSeq
            if !force && itemSeq > 0 && itemSeq <= self.lastClipSeq { return }

            let fromDev = self.deviceLabel(item["device"] as? String ?? "其他设备")
            let ctype = item["type"] as? String ?? "text"
            let sha = item["sha256"] as? String ?? ""
            let pb = NSPasteboard.general

            if ctype == "image", let b64 = res["image_b64"] as? String, let data = Data(base64Encoded: b64) {
                if itemSeq > self.lastClipSeq { self.lastClipSeq = itemSeq }
                var appliedShas: Set<String> = [self.sha256Hex(data)]
                if !sha.isEmpty { appliedShas.insert(sha) }
                pb.clearContents()
                pb.setData(data, forType: .png)
                self.lastLocalChangeCount = pb.changeCount
                if let (rePng, _) = self.extractPasteboardPng(pb, requireExplicitPng: false) {
                    appliedShas.insert(self.sha256Hex(rePng))
                }
                self.lastAppliedRemoteShas = appliedShas
                let prev = item["preview"] as? String ?? "图片"
                NSLog("[Fcitx5Helper] cloudClip pulled image from %@ (seq=%d, %d KB)", fromDev, self.lastClipSeq, data.count / 1024)
                self.hud.showMessage("🖼️ 已同步 [\(fromDev)] \(prev)", dotColor: NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0), duration: 1.6)
            } else if let text = res["text"] as? String, !text.isEmpty {
                if itemSeq > self.lastClipSeq { self.lastClipSeq = itemSeq }
                var appliedShas: Set<String> = [self.sha256Hex(Data(text.utf8))]
                if !sha.isEmpty { appliedShas.insert(sha) }
                pb.clearContents()
                pb.setString(text, forType: .string)
                self.lastLocalChangeCount = pb.changeCount
                self.writeClipboardCacheFile(text)
                if let reStr = pb.string(forType: .string) {
                    appliedShas.insert(self.sha256Hex(Data(reStr.utf8)))
                }
                self.lastAppliedRemoteShas = appliedShas
                let oneLine = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
                let short = oneLine.count > 26 ? String(oneLine.prefix(26)) + "…" : oneLine
                NSLog("[Fcitx5Helper] cloudClip pulled text from %@ (seq=%d, %d bytes)", fromDev, self.lastClipSeq, text.utf8.count)
                self.hud.showMessage("📋 已同步 [\(fromDev)] \(short)", dotColor: NSColor(srgbRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0), duration: 1.6)
            }
        }
    }

    private func showCloudClipboardMenu() {
        callBridge(endpoint: "/clip/history", payload: nil, timeout: 6.0) { [weak self] res in
            guard let self = self else { return }
            let menu = NSMenu(title: "☁️ 跨端云剪贴板")
            let toggleTitle = self.cloudClipEnabled ? "✅ 跨端自动同步：已开启（点击暂停）" : "⏸ 跨端自动同步：已暂停（点击开启）"
            let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(self.onToggleCloudClip(_:)), keyEquivalent: "")
            toggleItem.target = self
            menu.addItem(toggleItem)
            let pullItem = NSMenuItem(title: "🔄 立即拉取最新跨端剪贴板", action: #selector(self.onForcePullCloudClip(_:)), keyEquivalent: "")
            pullItem.target = self
            menu.addItem(pullItem)
            let ocrLatestItem = NSMenuItem(title: "📝 提取最新截图文字（离线 Vision OCR）", action: #selector(self.onOcrLatestImage(_:)), keyEquivalent: "")
            ocrLatestItem.target = self
            ocrLatestItem.tag = 0
            menu.addItem(ocrLatestItem)
            let ocrTransItem = NSMenuItem(title: "🌐 提取并翻译最新截图文字（OCR + 译英）", action: #selector(self.onOcrLatestImage(_:)), keyEquivalent: "")
            ocrTransItem.target = self
            ocrTransItem.tag = 1
            menu.addItem(ocrTransItem)
            menu.addItem(NSMenuItem.separator())

            let items = res?["items"] as? [[String: Any]] ?? []
            if items.isEmpty {
                let empty = NSMenuItem(title: "暂无跨端同步记录", action: nil, keyEquivalent: "")
                empty.isEnabled = false
                menu.addItem(empty)
            } else {
                for it in items.prefix(15) {
                    let ctype = it["type"] as? String ?? "text"
                    let dev = self.deviceLabel(it["device"] as? String ?? "")
                    let rel = self.relativeTimeLabel(from: it)
                    let devMeta = rel.isEmpty ? dev : "\(dev) · \(rel)"
                    let prev = it["preview"] as? String ?? ""
                    let icon = (ctype == "image") ? "🖼️" : "📋"
                    let title = "\(icon) [\(devMeta)] \(prev)"
                    let mi = NSMenuItem(title: title, action: #selector(self.onSelectCloudClipItem(_:)), keyEquivalent: "")
                    mi.target = self
                    mi.representedObject = it
                    if ctype == "image" {
                        let sub = NSMenu(title: "图片操作")
                        let copyImg = NSMenuItem(title: "📋 复制图片到剪贴板 (⌘V)", action: #selector(self.onSelectCloudClipItem(_:)), keyEquivalent: "")
                        copyImg.target = self
                        copyImg.representedObject = it
                        sub.addItem(copyImg)
                        let ocrSub = NSMenuItem(title: "📝 离线提取图中文字 (OCR)", action: #selector(self.onOcrCloudClipItem(_:)), keyEquivalent: "")
                        ocrSub.target = self
                        ocrSub.representedObject = it
                        ocrSub.tag = 0
                        sub.addItem(ocrSub)
                        let trSub = NSMenuItem(title: "🌐 提取并翻译图中文字", action: #selector(self.onOcrCloudClipItem(_:)), keyEquivalent: "")
                        trSub.target = self
                        trSub.representedObject = it
                        trSub.tag = 1
                        sub.addItem(trSub)
                        mi.submenu = sub
                    }
                    menu.addItem(mi)
                }
            }
            if let statsSummary = self.readLocalTypingStatsSummary() {
                menu.addItem(NSMenuItem.separator())
                let stItem = NSMenuItem(title: "📊 \(statsSummary)", action: #selector(self.onCopyTypingStats(_:)), keyEquivalent: "")
                stItem.target = self
                stItem.representedObject = statsSummary
                menu.addItem(stItem)
            }
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }

    private func readLocalTypingStatsSummary() -> String? {
        let p = NSString(string: "~/.local/share/fcitx5/rime/typing_stats.dat").expandingTildeInPath
        guard let raw = try? String(contentsOfFile: p, encoding: .utf8) else { return nil }
        var map: [String: String] = [:]
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 {
                map[String(parts[0]).trimmingCharacters(in: .whitespaces)] = String(parts[1]).trimmingCharacters(in: .whitespaces)
            }
        }
        let dfDay = DateFormatter(); dfDay.dateFormat = "yyyy-MM-dd"
        let dfMon = DateFormatter(); dfMon.dateFormat = "yyyy-MM"
        let today = dfDay.string(from: Date())
        let mon = dfMon.string(from: Date())
        let dayChars = (map["day"] == today) ? (Int(map["day_chars"] ?? "0") ?? 0) : 0
        let monChars = (map["month"] == mon) ? (Int(map["month_chars"] ?? "0") ?? 0) : 0
        let totalChars = Int(map["total_chars"] ?? "0") ?? 0
        guard totalChars > 0 || dayChars > 0 else { return nil }
        return "今日 \(dayChars) 字 · 本月 \(monChars) 字 · 累计 \(totalChars) 字"
    }

    @objc private func onCopyTypingStats(_ sender: NSMenuItem) {
        guard let summary = sender.representedObject as? String else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(summary, forType: .string)
        lastLocalChangeCount = pb.changeCount
        hud.showMessage("📊 已复制战报：\(summary)", dotColor: NSColor(srgbRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0), duration: 1.6)
    }

    @objc private func onForcePullCloudClip(_ sender: NSMenuItem) {
        pollRemoteClipboard(force: true)
    }

    @objc private func onToggleCloudClip(_ sender: NSMenuItem) {
        cloudClipEnabled.toggle()
        hud.showMessage(
            cloudClipEnabled ? "☁️ 跨端剪贴板同步已开启" : "⏸ 跨端剪贴板同步已暂停",
            dotColor: cloudClipEnabled ? NSColor(srgbRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0) : .systemOrange,
            duration: 1.3
        )
    }

    @objc private func onSelectCloudClipItem(_ sender: NSMenuItem) {
        guard let it = sender.representedObject as? [String: Any],
              let file = it["file"] as? String,
              let ctype = it["type"] as? String else { return }
        let sha = it["sha256"] as? String ?? ""
        callBridge(endpoint: "/clip/fetch", payload: ["file": file, "type": ctype], timeout: 15.0) { [weak self] res in
            guard let self = self, res?["ok"] as? Bool == true else { return }
            let pb = NSPasteboard.general
            if ctype == "image", let b64 = res?["image_b64"] as? String, let data = Data(base64Encoded: b64) {
                var appliedShas: Set<String> = [self.sha256Hex(data)]
                if !sha.isEmpty { appliedShas.insert(sha) }
                pb.clearContents()
                pb.setData(data, forType: .png)
                self.lastLocalChangeCount = pb.changeCount
                if let (rePng, _) = self.extractPasteboardPng(pb, requireExplicitPng: false) {
                    appliedShas.insert(self.sha256Hex(rePng))
                }
                self.lastAppliedRemoteShas = appliedShas
                self.hud.showMessage("🖼️ 图片已复制到剪贴板，可 ⌘V 粘贴", dotColor: NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0), duration: 1.3)
            } else if let text = res?["text"] as? String {
                var appliedShas: Set<String> = [self.sha256Hex(Data(text.utf8))]
                if !sha.isEmpty { appliedShas.insert(sha) }
                pb.clearContents()
                pb.setString(text, forType: .string)
                self.lastLocalChangeCount = pb.changeCount
                self.writeClipboardCacheFile(text)
                if let reStr = pb.string(forType: .string) {
                    appliedShas.insert(self.sha256Hex(Data(reStr.utf8)))
                }
                self.lastAppliedRemoteShas = appliedShas
                self.hud.showMessage("📋 文本已复制到剪贴板，可 ⌘V 粘贴", dotColor: NSColor(srgbRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0), duration: 1.3)
            }
        }
    }

    private func readAXSelectedText() -> String? {
        let sysWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sysWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focused = focusedRef else { return nil }
        var selRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSelectedTextAttribute as CFString, &selRef) == .success,
              let str = selRef as? String,
              !str.isEmpty,
              str.count <= 2000 else { return nil }
        return str
    }

    @objc private func onOcrLatestImage(_ sender: NSMenuItem) {
        triggerOcrLatestImage(translateAfter: sender.tag == 1)
    }

    private func triggerOcrLatestImage(translateAfter: Bool) {
        let pb = NSPasteboard.general
        if let (png, _) = extractPasteboardPng(pb, requireExplicitPng: false) {
            runOfflineVisionOcr(imageData: png, translateAfter: translateAfter)
            return
        }
        hud.showMessage("⏳ 正在拉取最新云截图…", dotColor: NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0), duration: 0)
        callBridge(endpoint: "/clip/history", payload: nil, timeout: 6.0) { [weak self] res in
            guard let self = self else { return }
            let items = res?["items"] as? [[String: Any]] ?? []
            guard let imgItem = items.first(where: { ($0["type"] as? String) == "image" }),
                  let file = imgItem["file"] as? String else {
                self.hud.showMessage("剪贴板与云端历史均暂无图片", dotColor: .systemOrange, duration: 1.8)
                return
            }
            self.callBridge(endpoint: "/clip/fetch", payload: ["file": file, "type": "image"], timeout: 15.0) { fetched in
                guard fetched?["ok"] as? Bool == true,
                      let b64 = fetched?["image_b64"] as? String,
                      let data = Data(base64Encoded: b64) else {
                    self.hud.showMessage("⚠️ 拉取云截图失败", dotColor: .systemRed, duration: 1.6)
                    return
                }
                self.runOfflineVisionOcr(imageData: data, translateAfter: translateAfter)
            }
        }
    }

    @objc private func onOcrCloudClipItem(_ sender: NSMenuItem) {
        let translateAfter = (sender.tag == 1)
        guard let it = sender.representedObject as? [String: Any],
              let file = it["file"] as? String else { return }
        hud.showMessage("⏳ 正在下载图片并 OCR 识别…", dotColor: NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0), duration: 0)
        callBridge(endpoint: "/clip/fetch", payload: ["file": file, "type": "image"], timeout: 15.0) { [weak self] fetched in
            guard let self = self else { return }
            guard fetched?["ok"] as? Bool == true,
                  let b64 = fetched?["image_b64"] as? String,
                  let data = Data(base64Encoded: b64) else {
                self.hud.showMessage("⚠️ 拉取云图片失败", dotColor: .systemRed, duration: 1.6)
                return
            }
            self.runOfflineVisionOcr(imageData: data, translateAfter: translateAfter)
        }
    }

    private func runOfflineVisionOcr(imageData: Data, translateAfter: Bool) {
        hud.showMessage(translateAfter ? "📝 离线 OCR 识别并译英中…" : "📝 离线 Vision OCR 识别中…", dotColor: NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0), duration: 0)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let recognized = Fcitx5Helper.performVisionOcrSync(imageData: imageData)
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard !recognized.isEmpty else {
                    self.hud.showMessage("未在图片中识别出文字", dotColor: .systemOrange, duration: 1.8)
                    return
                }
                if translateAfter {
                    self.callBridge(endpoint: "/translate", payload: ["text": recognized], timeout: 10.0) { res in
                        let translated = (res?["result"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let body = translated.isEmpty ? recognized : "\(translated)\n\n— 原文 OCR —\n\(recognized)"
                        let copyVal = translated.isEmpty ? recognized : translated
                        self.hud.hide()
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(copyVal, forType: .string)
                        self.lastLocalChangeCount = pb.changeCount
                        self.writeClipboardCacheFile(copyVal)
                        self.aiResultPanel.show(title: "🌐 截图 OCR + 译文（已复制）", text: body) { [weak self] _ in
                            self?.pasteTextRestoringClipboard(copyVal, cancelPreeditFirst: false)
                        }
                    }
                } else {
                    self.hud.hide()
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(recognized, forType: .string)
                    self.lastLocalChangeCount = pb.changeCount
                    self.writeClipboardCacheFile(recognized)
                    self.aiResultPanel.show(title: "📝 离线 OCR 提取结果（已复制）", text: recognized) { [weak self] txt in
                        self?.pasteTextRestoringClipboard(txt, cancelPreeditFirst: false)
                    }
                }
            }
        }
    }

    static func performVisionOcrSync(imageData: Data) -> String {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["zh-Hans", "en-US"]
        req.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(data: imageData, options: [:])
        do {
            try handler.perform([req])
            let obs = req.results ?? []
            let lines = obs.compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            return lines.joined(separator: "\n")
        } catch {
            NSLog("[Fcitx5Helper] Vision OCR error: %@", error.localizedDescription)
            return ""
        }
    }

    // 监听 Rime reselect_last.processor 触发文件，实现「空闲态 Shift+BackSpace / Ctrl+BackSpace 一键撤回重选」
    private func setupReselectWatcher() {
        let rimeDir = NSString(string: "~/.local/share/fcitx5/rime").expandingTildeInPath
        let fd = open(rimeDir, O_EVTONLY)
        guard fd >= 0 else { return }
        reselectWatchFd = fd
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        src.setEventHandler { [weak self] in
            self?.checkAndExecuteReselectTrigger()
        }
        src.setCancelHandler {
            close(fd)
        }
        reselectWatchSource = src
        src.resume()
    }

    private static let asciiKeyCodeMap: [Character: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32,
        "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, "n": 45, "m": 46,
    ]

    private func checkAndExecuteReselectTrigger() {
        let trigPath = NSString(string: "~/.local/share/fcitx5/rime/reselect_trigger.tsv").expandingTildeInPath
        guard FileManager.default.fileExists(atPath: trigPath),
              let content = try? String(contentsOfFile: trigPath, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(atPath: trigPath)

        let parts = content.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\t", omittingEmptySubsequences: false)
        guard parts.count >= 4,
              let ts = Double(parts[0]),
              let delLen = Int(parts[1]),
              delLen >= 1 && delLen <= 20 else { return }
        let code = String(parts[2]).lowercased()
        let oldText = String(parts[3])
        guard abs(Date().timeIntervalSince1970 - ts) <= 6.0, !code.isEmpty else { return }

        hud.showMessage("↩ 重选「\(oldText)」", dotColor: NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0), duration: 1.1)
        // Step 1: Post delLen clean BackSpaces (virtual keyCode 51)
        var delaySec: Double = 0.015
        for _ in 0..<delLen {
            let d = delaySec
            DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in
                self?.postKey(51, flags: [])
            }
            delaySec += 0.008
        }
        // Step 2: Replay raw Xiaohe code so Fcitx5 re-opens candidates directly
        delaySec += 0.025
        for ch in code {
            guard let kc = Fcitx5Helper.asciiKeyCodeMap[ch] else { continue }
            let d = delaySec
            DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in
                self?.postKey(kc, flags: [])
            }
            delaySec += 0.009
        }
    }

    private func polishAndCommitVoice(_ rawText: String) {
        let sel = voiceSelectedContext
        let selEditable = voiceSelectedEditable
        voiceSelectedContext = ""
        voiceSelectedEditable = false

        let loading = sel.isEmpty ? "✨ AI 语义解析与纠错中…" : "✨ AI 按语音指令改写选区…"
        hud.showMessage(loading, dotColor: NSColor(srgbRed: 0.184, green: 0.420, blue: 1.0, alpha: 1.0), duration: 0)
        var payload: [String: Any] = ["transcript": rawText]
        if !sel.isEmpty { payload["selected"] = sel }

        callBridge(endpoint: "/voice-command", payload: payload, timeout: 14.0) { [weak self] res in
            guard let self = self else { return }
            let action = res?["action"] as? String ?? "commit"
            let badge = res?["badge"] as? String ?? "🎙️ 语音输入"
            let out = (res?["result"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? rawText
            let hasInternalIp = res?["has_internal_ip"] as? Bool ?? false

            if action == "replace" {
                self.deliverAiResult(out, cardTitle: badge, replacedHudLabel: "\(badge)完成", isEditable: selEditable)
            } else if action == "card" {
                self.hud.hide()
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(out, forType: .string)
                self.lastLocalChangeCount = pb.changeCount
                self.writeClipboardCacheFile(out)
                let title = hasInternalIp ? "⚠️ 含内网 · \(badge)（仅复制）" : "\(badge)（已复制）"
                self.aiResultPanel.show(title: title, text: out) { [weak self] txt in
                    self?.pasteTextRestoringClipboard(txt, cancelPreeditFirst: false)
                }
            } else {
                self.pasteTextRestoringClipboard(out, cancelPreeditFirst: false)
                self.hud.showMessage("\(badge)：\(out)", dotColor: NSColor(srgbRed: 0.063, green: 0.725, blue: 0.506, alpha: 1.0), duration: 1.6)
            }
        }
    }

    // MARK: - App Auto Switch & Remote Toggle (Native TSM Port-7 for CJK Reliability)

    private typealias KeyFocusFn = @convention(c) (
        UnsafeMutablePointer<ProcessSerialNumber>,
        UnsafeMutablePointer<DarwinBoolean>
    ) -> Int32
    private typealias PSNToPIDFn = @convention(c) (
        UnsafePointer<ProcessSerialNumber>,
        UnsafeMutablePointer<pid_t>
    ) -> OSStatus
    private typealias RemotePortFn = @convention(c) (
        CFAllocator?, CFString, pid_t
    ) -> Unmanaged<CFMessagePort>?
    private typealias FlattenFn = @convention(c) (
        TISInputSource, UnsafeMutablePointer<Unmanaged<AnyObject>?>
    ) -> DarwinBoolean

    private func dlsymTyped<T>(_ name: String, _: T.Type) -> T? {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        return dlsym(rtldDefault, name).map { ptr in unsafeBitCast(ptr, to: T.self) }
    }

    private func keyFocusPID() -> pid_t? {
        guard let keyFocus = dlsymTyped("CPSGetKeyFocusProcess", KeyFocusFn.self),
              let psnToPID = dlsymTyped("GetProcessPID", PSNToPIDFn.self) else { return nil }
        var psn = ProcessSerialNumber()
        var ignored: DarwinBoolean = false
        var pid: pid_t = -1
        guard keyFocus(&psn, &ignored) == 0,
              psnToPID(&psn, &pid) == noErr,
              pid > 0,
              pid != getpid() else { return nil }
        return pid
    }

    // 与 macOS 菜单栏点击输入法相同的底层通路（Text Services Manager port msgID=7）：
    // 彻底避开后台进程调 TISSelectInputSource 切换 CJK 输入法时「菜单栏已变小企鹅、前台 Electron/App 却仍卡英文」的系统 Bug
    private func sendTSMInputSource(_ source: TISInputSource, to pid: pid_t) -> Bool {
        guard pid > 0, pid != getpid(),
              let remotePort = dlsymTyped("CFMessagePortCreatePerProcessRemote", RemotePortFn.self),
              let flatten = dlsymTyped("_CreateFlattenedInputSource", FlattenFn.self) else { return false }
        var flatRef: Unmanaged<AnyObject>?
        guard flatten(source, &flatRef).boolValue,
              let flat = flatRef?.takeRetainedValue() else { return false }
        let request = ["tsmInputSourceSelectedInpSrcKey": flat] as CFDictionary
        guard let data = CFPropertyListCreateData(nil, request, .xmlFormat_v1_0, 0, nil)?.takeRetainedValue(),
              let port = remotePort(nil, "com.apple.tsm.portname" as CFString, pid)?.takeRetainedValue() else {
            return false
        }
        var reply: Unmanaged<CFData>?
        let status = CFMessagePortSendRequest(
            port, 7, data, 0.3, 0.3, CFRunLoopMode.defaultMode.rawValue, &reply
        )
        guard status == kCFMessagePortSuccess else { return false }
        if let replyData = reply?.takeRetainedValue(),
           let dict = CFPropertyListCreateWithData(nil, replyData, 0, nil, nil)?.takeRetainedValue() as? [String: Any],
           let err = dict["tsmInputModeReplyToServerErrorKey"] as? Int,
           err != 0 {
            return false
        }
        return true
    }

    func toggleChineseEnglish() {
        let cur = currentInputSourceID() ?? abcID
        let target = cur.hasPrefix("org.fcitx.inputmethod.Fcitx5") ? abcID : zhID
        let method = selectInputSource(target, forceTSM: true)
        NSLog("[Fcitx5Helper] remote toggle [%@] %@ -> %@", method, cur, target)
    }

    private func reloadRulesIfNeeded() {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: configPath),
              let mtime = attrs[.modificationDate] as? Date else { return }
        if lastMtime == mtime { return }
        lastMtime = mtime
        guard let text = try? String(contentsOfFile: configPath, encoding: .utf8) else { return }
        var next: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            if parts.count == 2 {
                let mode = String(parts[0]).lowercased()
                let bid = String(parts[1])
                if mode == "en" || mode == "zh" {
                    next[bid] = mode
                }
            }
        }
        rules = next
    }

    private func currentInputSourceID() -> String? {
        guard let cur = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(cur, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
    }

    @discardableResult
    private func selectInputSource(_ targetID: String, preferredPID: pid_t? = nil, forceTSM: Bool = false) -> String {
        let isCJK = targetID.hasPrefix("org.fcitx.inputmethod.Fcitx5")
        if !forceTSM && !isCJK && currentInputSourceID() == targetID {
            return "noop"
        }
        let filter = [kTISPropertyInputSourceID as String: targetID] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
              let src = list.first else {
            return "missing"
        }

        var candidatePIDs: [pid_t] = []
        if let p = preferredPID, p > 0, p != getpid() {
            candidatePIDs.append(p)
        }
        if let k = keyFocusPID(), !candidatePIDs.contains(k) {
            candidatePIDs.append(k)
        }
        if let f = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           f > 0, f != getpid(), !candidatePIDs.contains(f) {
            candidatePIDs.append(f)
        }

        for pid in candidatePIDs {
            if sendTSMInputSource(src, to: pid) {
                return "tsm(pid=\(pid))"
            }
        }
        TISSelectInputSource(src)
        return "tis-fallback"
    }

    private func secureInputOwnerDescription() -> String {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != 0 else { return "未知进程" }
        defer { IOObjectRelease(root) }
        guard let prop = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [[String: Any]] else {
            return "未知进程"
        }
        for user in prop {
            if let pidNum = user["kCGSSessionSecureInputPID"] as? NSNumber {
                let pid = pid_t(pidNum.int32Value)
                if pid > 0 {
                    if let app = NSRunningApplication(processIdentifier: pid), let name = app.localizedName {
                        return "\(name)(PID \(pid))"
                    }
                    return "已退进程(PID \(pid))"
                }
            }
        }
        return "未知进程"
    }

    private func warnIfSecureInputLeaked(frontBundleID: String?) {
        if let bid = frontBundleID, passwordManagerApps.contains(bid) { return }
        guard IsSecureEventInputEnabled() else { return }
        let now = Date()
        guard now.timeIntervalSince(lastSecureAlertTime) >= 18.0 else { return }
        lastSecureAlertTime = now
        let owner = secureInputOwnerDescription()
        NSLog("[Fcitx5Helper] WARNING: SecureEventInput leaked by %@ (front=%@)", owner, frontBundleID ?? "nil")
        hud.showMessage("⚠️ 安全输入锁死(\(owner)) · 按 ⌃⌘Q 锁屏秒解", dotColor: .systemRed, duration: 3.2)
    }

    private func writeSpacerResetMarker() {
        spacerResetSeq &+= 1
        let seq = spacerResetSeq
        let ms = Int64(Date().timeIntervalSince1970 * 1000.0)
        let path = NSString(string: "~/.local/share/fcitx5/rime/spacer_reset.ts").expandingTildeInPath
        let token = "\(ms)-\(seq)\n"
        try? token.write(toFile: path, atomically: true, encoding: .utf8)
    }

    @objc private func inputSourceChanged(_ note: Notification) {
        lastInputSourceChangeTime = Date()
        resetDoubleTapStates()
        guard let cur = currentInputSourceID() else { return }
        cachedIsChinese = cur.hasPrefix("org.fcitx.inputmethod.Fcitx5")
        if cur == lastNotifiedInputSource { return }
        lastNotifiedInputSource = cur
        writeSpacerResetMarker()
        if cachedIsChinese {
            hud.show(isChinese: true)
            if let front = NSWorkspace.shared.frontmostApplication,
               let bid = front.bundleIdentifier,
               chromiumElectronApps.contains(bid),
               !IsSecureEventInputEnabled(),
               Date().timeIntervalSince(lastTSMReinforceTime) > 0.6 {
                lastTSMReinforceTime = Date()
                let pid = front.processIdentifier
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                    guard let self = self,
                          NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bid,
                          self.currentInputSourceID()?.hasPrefix("org.fcitx.inputmethod.Fcitx5") == true else { return }
                    self.selectInputSource(self.zhID, preferredPID: pid, forceTSM: true)
                }
            }
            warnIfSecureInputLeaked(frontBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        } else if cur == abcID {
            hud.show(isChinese: false)
        }
    }

    @objc private func appActivated(_ note: Notification) {
        reloadRulesIfNeeded()
        reloadHotkeysIfNeeded(force: false, notify: true)
        writeSpacerResetMarker()
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let bid = app.bundleIdentifier else { return }
        let appPID = app.processIdentifier
        let prevBid = lastActiveBundleID
        lastActiveBundleID = bid
        updateRemoteToggleRegistration(forBundleID: bid)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
            guard let self = self,
                  NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bid else { return }
            self.warnIfSecureInputLeaked(frontBundleID: bid)
        }

        if remoteOverlayApps.contains(bid) {
            if prevBid == nil || !remoteOverlayApps.contains(prevBid!) {
                preRemoteInputSource = currentInputSourceID()
            }
            selectInputSource(abcID, preferredPID: appPID)
            return
        }

        var desiredTarget: String? = nil
        if let mode = rules[bid] {
            preRemoteInputSource = nil
            desiredTarget = (mode == "en") ? abcID : zhID
        } else if let prev = prevBid, remoteOverlayApps.contains(prev), let saved = preRemoteInputSource {
            preRemoteInputSource = nil
            desiredTarget = saved
        } else if chromiumElectronApps.contains(bid),
                  currentInputSourceID()?.hasPrefix("org.fcitx.inputmethod.Fcitx5") == true,
                  !IsSecureEventInputEnabled() {
            // Proactively reinforce TSM Port-7 when returning to Chromium/Electron apps while already in Chinese
            lastTSMReinforceTime = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self = self,
                      NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bid,
                      self.currentInputSourceID()?.hasPrefix("org.fcitx.inputmethod.Fcitx5") == true else { return }
                self.selectInputSource(self.zhID, preferredPID: appPID, forceTSM: true)
            }
            return
        }

        guard let target = desiredTarget else { return }
        let method = selectInputSource(target, preferredPID: appPID)
        // 若刚切入前台 App 时其 TSM 端口尚未就绪且目标是中文，60ms 后补发一次 TSM 确保不假切
        if target == zhID && !method.hasPrefix("tsm(") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                guard let self = self,
                      NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bid else { return }
                self.selectInputSource(target, preferredPID: appPID, forceTSM: true)
            }
        }
    }

    private func tryInstallEventTapOrPoll() {
        if installEventTap() {
            axPollTimer?.invalidate()
            axPollTimer = nil
            return
        }
        NSLog("[Fcitx5Helper] Accessibility permission not yet granted; auto-pair waiting (app-switcher+HUD active)")
        axPollTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if AXIsProcessTrusted(), self.installEventTap() {
                self.axPollTimer?.invalidate()
                self.axPollTimer = nil
            }
        }
    }

    private func installEventTap() -> Bool {
        if eventTap != nil { return true }
        guard AXIsProcessTrusted() else { return false }
        let mask = (1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, userInfo in
                guard let userInfo = userInfo else { return Unmanaged.passUnretained(event) }
                let helper = Unmanaged<Fcitx5Helper>.fromOpaque(userInfo).takeUnretainedValue()
                return helper.handleEvent(type: type, event: event)
            },
            userInfo: refcon
        ) else {
            return false
        }
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.eventTap = tap
        self.runLoopSource = src
        NSLog("[Fcitx5Helper] auto-pair CGEventTap active")
        return true
    }

    private func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        // Use .privateState so physically held Ctrl/Option keys never bleed into synthetic Cmd+C / Cmd+V!
        guard let src = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) else { return }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: syntheticMarker)
        up.setIntegerValueField(.eventSourceUserData, value: syntheticMarker)
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard enableAutoPair, type == .keyDown else { return Unmanaged.passUnretained(event) }
        if event.getIntegerValueField(.eventSourceUserData) == syntheticMarker {
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return Unmanaged.passUnretained(event)
        }
        let flags = event.flags
        // Fast-path exit (zero IPC, zero TIS/AX calls): only touch Shift + the 4 paired punctuation keys
        guard flags.contains(.maskShift),
              !flags.contains(.maskCommand),
              !flags.contains(.maskControl),
              !flags.contains(.maskAlternate) else {
            return Unmanaged.passUnretained(event)
        }
        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        guard let closeCode = shiftPairMap[keyCode], cachedIsChinese else {
            return Unmanaged.passUnretained(event)
        }
        if let bid = lastActiveBundleID, excludedAutoPairApps.contains(bid) {
            return Unmanaged.passUnretained(event)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.018) { [weak self] in
            self?.postKey(closeCode, flags: .maskShift)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.036) { [weak self] in
            self?.postKey(123, flags: [])
        }
        return Unmanaged.passUnretained(event)
    }
}

let noAutoPair = CommandLine.arguments.contains("--no-autopair")
let noHud = CommandLine.arguments.contains("--no-hud")
let remoteToggleHotkey = CommandLine.arguments.contains("--remote-toggle-hotkey")
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if CommandLine.arguments.contains("--selftest-quickask") {
    let q = QuickAskPanel()
    q.runSelfTest()
    print("QUICKASK_SELFTEST=PASS")
    let sz = NSSize(width: 420, height: 96)
    let img = NSImage(size: sz)
    img.lockFocus()
    NSColor.white.setFill()
    NSRect(origin: .zero, size: sz).fill()
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.boldSystemFont(ofSize: 34),
        .foregroundColor: NSColor.black,
    ]
    ("Fcitx5 OCR 2026" as NSString).draw(at: NSPoint(x: 24, y: 26), withAttributes: attrs)
    img.unlockFocus()
    if let tiff = img.tiffRepresentation,
       let rep = NSBitmapImageRep(data: tiff),
       let png = rep.representation(using: .png, properties: [:]) {
        let ocr = Fcitx5Helper.performVisionOcrSync(imageData: png)
        print("OCR_SELFTEST=\(ocr.contains("2026") ? "PASS" : "FAIL") TEXT=\(ocr)")
    }
    let hkOk = (HotkeyTrigger.parse("opt+space") == .carbon(keyCode: 49, modifiers: UInt32(optionKey), display: "⌥Space"))
        && (HotkeyTrigger.parse("opt+v") == .carbon(keyCode: 9, modifiers: UInt32(optionKey), display: "⌥V"))
        && (HotkeyTrigger.parse("double_ctrl") == .doubleCtrl)
        && (HotkeyTrigger.parse("double_opt") == .doubleOpt)
        && (HotkeyTrigger.parse("cmd+shift+v") == .carbon(keyCode: 9, modifiers: UInt32(cmdKey | shiftKey), display: "⇧⌘V"))
        && (HotkeyTrigger.parse("none") == .disabled)
    print("HOTKEY_SELFTEST=\(hkOk ? "PASS" : "FAIL")")
    exit(0)
}
let helper = Fcitx5Helper(
    enableAutoPair: !noAutoPair,
    enableHud: !noHud,
    enableRemoteToggleHotkey: remoteToggleHotkey
)
withExtendedLifetime(helper) {
    app.run()
}
