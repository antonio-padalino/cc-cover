// CCCover — hides the macOS Control Center menu bar icon by drawing a
// click-through patch of wallpaper (or a solid colour) on top of it.
//
// By default it swallows clicks on that spot; set passClicks to let them
// through to Control Center. Requires Accessibility permission (to find the icon).
//
// Settings (defaults domain: local.cccover):
//   mode      "wallpaper" (default) | "color"
//   color     hex like "#1E1E1E"  (used when mode = color)
//   padding   extra points to cover on each side (default 0)
//   divider   false → no white separator line (default true)
//   extendBelow extra points to cover below the icon (default 2)
//   fillGap   false → cover only the icon itself, not the space to its neighbours (default true)
//   fadeDuration seconds for the fade-in when the patch appears (default 0.4, 0 = instant)
//   passClicks true → clicks reach Control Center (default false: blocked)
//   debug     true → paint the patch red so you can see where it sits

import Cocoa
import ApplicationServices

let defaults = UserDefaults.standard   // bundle ID is local.cccover, so this reads that domain

final class Cover: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    let imageView = NSImageView()
    let divider = NSView()
    var timer: Timer?
    var mcTimer: Timer?
    var inMissionControl = false
    var fadingOut = false
    var fadingIn = false
    var lastFrame: CGRect = .null
    var wallpaperCache: (url: URL, image: NSImage)?

    func applicationDidFinishLaunching(_ note: Notification) {
        // Non-activating panel: it can swallow clicks without stealing focus from the frontmost app.
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        window = panel
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        // Default: block clicks. `defaults write local.cccover passClicks -bool true` lets them through.
        window.ignoresMouseEvents = defaults.bool(forKey: "passClicks")
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
        // All Spaces, but NOT over other apps' full-screen Spaces (menu bar is hidden there).
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.isReleasedWhenClosed = false
        imageView.imageScaling = .scaleAxesIndependently
        imageView.wantsLayer = true
        window.contentView = imageView
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.9).cgColor
        divider.layer?.cornerRadius = 0.75
        imageView.addSubview(divider)

        // Ask for Accessibility once; keep polling until granted.
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)

        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(forceRefresh), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        nc.addObserver(self, selector: #selector(forceRefresh), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(forceRefresh),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)

        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in self?.tick() }
        // Separate, faster check so the patch leaves as soon as Mission Control opens.
        mcTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let active = self.missionControlActive()
            if active != self.inMissionControl { self.inMissionControl = active; self.tick() }
        }
        tick()
    }

    @objc func forceRefresh() { lastFrame = .null; wallpaperCache = nil; tick() }

    // MARK: - Locate the icon via Accessibility

    var cachedIcon: AXUIElement?
    var didDump = false

    func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }
    func str(_ el: AXUIElement, _ name: String) -> String { (attr(el, name) as? String) ?? "" }
    func frameOf(_ el: AXUIElement) -> CGRect? {
        guard let pos = attr(el, kAXPositionAttribute), let size = attr(el, kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pos as! AXValue, .cgPoint, &p)
        AXValueGetValue(size as! AXValue, .cgSize, &s)
        return s.width > 0 ? CGRect(origin: p, size: s) : nil
    }
    func describe(_ el: AXUIElement) -> String {
        var pid: pid_t = 0; AXUIElementGetPid(el, &pid)
        let owner = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "pid \(pid)"
        return "[\(owner)] role=\(str(el, kAXRoleAttribute)) id=\(str(el, "AXIdentifier")) desc=\(str(el, kAXDescriptionAttribute)) title=\(str(el, kAXTitleAttribute)) frame=\(frameOf(el).map { NSStringFromRect($0) } ?? "nil")"
    }
    func isControlCenter(_ el: AXUIElement) -> Bool {
        let id = str(el, "AXIdentifier").lowercased()
        let desc = str(el, kAXDescriptionAttribute).lowercased()
        let title = str(el, kAXTitleAttribute).lowercased()
        return id.contains("controlcenter") || id.contains("control-center")
            || desc == "control center" || title == "control center"
    }

    func findIcon() -> AXUIElement? {
        // 1. Classic location: Control Center's extras menu bar.
        if let cc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first {
            let app = AXUIElementCreateApplication(cc.processIdentifier)
            if let bar = attr(app, "AXExtrasMenuBar"),
               let kids = attr(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] {
                if let hit = kids.first(where: isControlCenter) { return hit }
                if !didDump { kids.forEach { NSLog("CCCover dump extras: \(describe($0))") } }
            } else if !didDump { NSLog("CCCover dump: ControlCenter has no AXExtrasMenuBar") }
        }
        // 2. Hit-test along the right half of the menu bar.
        guard let screen = NSScreen.screens.first else { return nil }
        let sys = AXUIElementCreateSystemWide()
        let y = Float(min(10, NSStatusBar.system.thickness / 2))
        var seen = Set<String>()
        var x = Float(screen.frame.maxX) - 4
        while x > Float(screen.frame.midX) {
            var el: AXUIElement?
            if AXUIElementCopyElementAtPosition(sys, x, y, &el) == .success, let el {
                if isControlCenter(el) { didDump = true; return el }
                if !didDump { let d = describe(el); if seen.insert(d).inserted { NSLog("CCCover dump hit x=\(Int(x)): \(d)") } }
            }
            x -= 6
        }
        didDump = true
        return nil
    }

    func iconFrameAX() -> CGRect? {   // top-left-origin global coordinates
        guard AXIsProcessTrusted() else { return nil }
        if let el = cachedIcon, let f = frameOf(el) { return f }
        cachedIcon = findIcon()
        if let el = cachedIcon { NSLog("CCCover: found icon \(describe(el))") }
        return cachedIcon.flatMap(frameOf)
    }

    /// The free space around the icon: from the left neighbour's right edge to the
    /// right neighbour's left edge. macOS 27.2 draws a highlight capsule wider than the
    /// icon (on volume/brightness changes), and it fills this gap.
    var logged = Set<String>()
    func logOnce(_ m: String) { if logged.insert(m).inserted { NSLog("CCCover \(m)") } }

    func gapAround(_ ax: CGRect) -> (left: CGFloat, right: CGFloat)? {
        // Each item is exposed on its own (no siblings), so hit-test just outside the icon.
        let sys = AXUIElementCreateSystemWide()
        func neighbour(at x: CGFloat) -> CGRect? {
            var el: AXUIElement?
            guard AXUIElementCopyElementAtPosition(sys, Float(x), Float(ax.midY), &el) == .success, let el,
                  str(el, kAXRoleAttribute) == "AXMenuBarItem", let f = frameOf(el), f != ax else { return nil }
            return f
        }
        var left = ax.minX - 20, right = ax.maxX + 20      // max reach if no neighbour is found
        for d in stride(from: CGFloat(1), through: 20, by: 1) {
            if let f = neighbour(at: ax.minX - d) { left = f.maxX; break }
        }
        for d in stride(from: CGFloat(1), through: 20, by: 1) {
            if let f = neighbour(at: ax.maxX + d) { right = f.minX; break }
        }
        logOnce("gap: left \(left) right \(right) icon \(ax.minX)-\(ax.maxX)")
        // Leave 1pt so neighbouring icons are never clipped; never narrower than the icon.
        return (min(left + 1, ax.minX), max(right - 1, ax.maxX))
    }

    // MARK: - Update loop

    /// Mission Control (and App Exposé) hides the menu bar and puts full-screen
    /// WindowManager windows on screen at layers 14/19. Neither exists normally.
    func missionControlActive() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return false }
        return list.contains { w in
            guard (w[kCGWindowOwnerName as String] as? String) == "WindowManager",
                  let layer = w[kCGWindowLayer as String] as? Int else { return false }
            return layer == 19 || layer == 14
        }
    }

    func fadeOut() {
        guard window.isVisible, !fadingOut else { return }
        fadingOut = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.fadingOut = false
            if self.inMissionControl { self.window.orderOut(nil) }
        })
    }

    func tick() {
        if inMissionControl { fadeOut(); return }
        guard let ax = iconFrameAX(),
              let primary = NSScreen.screens.first else {
            if lastFrame != .zero { NSLog("CCCover: icon not found (AX trusted: \(AXIsProcessTrusted()))") }
            lastFrame = .zero
            window.orderOut(nil); return
        }
        // Menu bar auto-hidden → icon sits above the screen; hide the patch too.
        if ax.minY < primary.frame.minY - 1 { window.orderOut(nil); return }

        let pad = CGFloat(defaults.double(forKey: "padding"))
        // Convert top-left global → Cocoa bottom-left global.
        // From the very top of the screen down to the icon's bottom edge: catches clicks
        // above the icon without spilling below the menu bar.
        let below = defaults.object(forKey: "extendBelow") as? Double ?? 2
        let height = ax.maxY + CGFloat(below)
        // Fill the whole gap between neighbouring icons (covers the 27.2 highlight capsule);
        // fall back to the icon's own frame plus padding if the neighbours can't be read.
        let gap = (defaults.object(forKey: "fillGap") as? Bool ?? true) ? gapAround(ax) : nil
        let minX = gap?.left ?? ax.minX - pad
        let maxX = gap?.right ?? ax.maxX + pad
        var frame = CGRect(x: minX,
                           y: primary.frame.maxY - height,
                           width: maxX - minX,
                           height: height)
        frame = frame.integral

        if frame != lastFrame {
            NSLog("CCCover: covering \(NSStringFromRect(frame)) (AX \(ax))")
            lastFrame = frame
            window.setFrame(frame, display: false)
            paint(frame)
            // Divider: 1.5pt line, 14pt tall, centred on where the icon was.
            let showDivider = defaults.object(forKey: "divider") as? Bool ?? true
            divider.isHidden = !showDivider
            let iconMidFromBottom = height - (ax.midY)
            divider.frame = CGRect(x: (ax.midX - frame.minX - 0.75).rounded(), y: (iconMidFromBottom - 7).rounded(),
                                   width: 1.5, height: 14)
        }
        // Fade in, so the icon dissolves into black instead of vanishing abruptly.
        // Also recovers if Mission Control closed while a fade-out was still running.
        let needsFadeIn = !window.isVisible || (fadingOut || window.alphaValue < 1) && !fadingIn
        if needsFadeIn {
            let duration = defaults.object(forKey: "fadeDuration") as? Double ?? 0.4
            if !window.isVisible { window.alphaValue = 0; window.orderFrontRegardless() }
            fadingOut = false
            fadingIn = true
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = duration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().alphaValue = 1
            }, completionHandler: { [weak self] in self?.fadingIn = false })
        }
    }

    func paint(_ frame: CGRect) {
        if defaults.bool(forKey: "debug") {
            imageView.image = nil; imageView.layer?.backgroundColor = NSColor.systemRed.cgColor; return
        }
        if defaults.string(forKey: "mode") == "color" {
            imageView.image = nil
            imageView.layer?.backgroundColor = color(defaults.string(forKey: "color") ?? "#000000").cgColor
            return
        }
        imageView.layer?.backgroundColor = nil
        imageView.image = wallpaperSlice(for: frame)
    }

    // MARK: - Wallpaper slice (menu bar is transparent, so the wallpaper is what shows there)

    func wallpaperSlice(for frame: CGRect) -> NSImage? {
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) ?? NSScreen.main,
              let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
        let img: NSImage
        if let c = wallpaperCache, c.url == url { img = c.image }
        else if let loaded = NSImage(contentsOf: url) { img = loaded; wallpaperCache = (url, loaded) }
        else { return nil }

        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
        let sf = screen.frame
        // Default wallpaper scaling is "Fill Screen" (aspect fill, centred).
        let scale = max(sf.width / iw, sf.height / ih)
        let drawnW = iw * scale, drawnH = ih * scale
        let offX = (drawnW - sf.width) / 2, offY = (drawnH - sf.height) / 2
        // Frame relative to the screen's top-left, in image pixels.
        let localX = frame.minX - sf.minX
        let localTop = sf.maxY - frame.maxY
        let crop = CGRect(x: (localX + offX) / scale,
                          y: (localTop + offY) / scale,
                          width: frame.width / scale,
                          height: frame.height / scale)
        guard let slice = cg.cropping(to: crop) else { return nil }
        return NSImage(cgImage: slice, size: frame.size)
    }

    func color(_ hex: String) -> NSColor {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255,
                       green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

let app = NSApplication.shared
let delegate = Cover()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // no Dock icon, no menu
app.run()
