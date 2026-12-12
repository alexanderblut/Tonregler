// Dock-App: Linksklick aufs Symbol klappt das Feld darüber auf und wieder zu.
import AppKit
import SwiftUI

private final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct Root: View {
    @ObservedObject var mixer: Mixer
    let resized: (CGSize) -> Void
    var body: some View {
        let shown = mixer.panelShown
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        PanelView(mixer: mixer)
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { resized(g.size) }
                    .onChange(of: g.size) { _, size in resized(size) }
            })
            .scaleEffect(shown || still ? 1 : 0.95, anchor: .bottom)
            .offset(y: shown || still ? 0 : 14)
            .opacity(shown ? 1 : 0)
            .frame(maxHeight: .infinity, alignment: .bottom)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let mixer = Mixer()
    private var panel: Panel!
    private var anchor = NSPoint.zero
    private var monitors: [Any] = []
    private var levelTimer: Timer?
    private var isOpen = false
    private var animation = 0                 // verwirft überholte Abschlüsse
    private var contentSize = NSSize(width: 400, height: 300)

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: Root(mixer: mixer) { [weak self] size in
            DispatchQueue.main.async { self?.resize(size) }
        })
        host.sizingOptions = []
        panel.contentView = host

        let menu = NSMenu(), item = NSMenuItem(), sub = NSMenu()
        sub.addItem(withTitle: "Tonregler beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = sub
        menu.addItem(item)
        NSApp.mainMenu = menu

        mixer.start()
        levelTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.mixer.logLevels() }
        log("Gestartet, Berechtigung: \(mixer.permission)")
        open()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        isOpen ? close() : open()
        return false
    }

    func applicationDidResignActive(_ notification: Notification) { close() }

    func applicationWillTerminate(_ notification: Notification) { mixer.stopAll() }

    private func open() {
        anchor = NSEvent.mouseLocation
        mixer.outputsExpanded = false
        mixer.refresh()
        NSApp.activate(ignoringOtherApps: true)
        isOpen = true
        animation += 1
        let current = animation
        mixer.panelShown = false
        panel.hasShadow = false               // der Schatten käme sonst vor dem Feld
        place(contentSize)
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async {
            withAnimation(.spring(duration: 0.24, bounce: 0.18)) { self.mixer.panelShown = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
            guard current == self.animation else { return }
            self.panel.hasShadow = true
            self.panel.invalidateShadow()
        }

        // Klick daneben oder Esc schließt. Klicks aufs Dock regelt applicationShouldHandleReopen.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            let p = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(p) }), screen.visibleFrame.contains(p) {
                self?.close()
            }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            if event.keyCode == 53 { self?.close(); return nil }
            return event
        }) { monitors.append(m) }
    }

    private func close() {
        guard isOpen else { return }
        isOpen = false
        animation += 1
        let current = animation
        panel.hasShadow = false
        withAnimation(.easeIn(duration: 0.12)) { mixer.panelShown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) {
            if current == self.animation { self.panel.orderOut(nil) }
        }
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
    }

    /// Beim Zuklappen das Fenster erst nach der Animation verkleinern, sonst wird oben abgeschnitten.
    private func resize(_ size: CGSize) {
        let shrinking = size.height < contentSize.height
        contentSize = size
        if shrinking && isOpen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { self.place(self.contentSize) }
        } else {
            place(size)
        }
    }

    /// Unterkante bleibt über dem Dock, das Feld wächst nach oben.
    private func place(_ size: CGSize) {
        guard size.height > 0, let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        let x = max(area.minX + 8, min(anchor.x - size.width / 2, area.maxX - size.width - 8))
        let y = area.minY + 8
        let height = min(size.height, area.height - 16)
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: height), display: true)
        panel.invalidateShadow()
    }
}

/// `Tonregler --foto datei.png [zu]` zeichnet die Oberfläche mit Beispielwerten.
private func snapshot(to path: String, expanded: Bool) {
    let mixer = Mixer()
    mixer.loadExample()
    mixer.outputsExpanded = expanded
    let host = NSHostingView(rootView: PanelView(mixer: mixer))
    host.appearance = NSAppearance(named: .darkAqua)
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    // doppelte Auflösung
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * 2), pixelsHigh: Int(host.bounds.height * 2),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = host.bounds.size
    host.cacheDisplay(in: host.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

/// `Tonregler --liste` zeigt, was die App gerade sieht.
private func list() {
    print("Berechtigung: \(CapturePermission.current)")
    for d in outputDevices() {
        let volume = hardwareVolume(d.id).map { "\(Int($0 * 100)) %" } ?? "nur per Software"
        print("Ausgabe: \(d.name) – \(volume)\(d.id == defaultOutputID() ? " (aktiv)" : "")")
    }
    for p in audioProcesses() {
        print("Prozess \(p.pid) \(p.bundleID) spielt=\(p.playing) App=\(owningApp(p.pid) ?? "-")")
    }
}

let application = NSApplication.shared
let arguments = CommandLine.arguments
if arguments.count > 2, arguments[1] == "--foto" {
    snapshot(to: arguments[2], expanded: !arguments.contains("zu"))
} else if arguments.count > 1, arguments[1] == "--liste" {
    list()
} else {
    let delegate = AppDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.regular)
    application.run()
}
