import AppKit
import CoreAudio
import CoreMediaIO
import ServiceManagement
import SwiftUI

UserDefaults.standard.register(defaults: ["interval": 20 * 60, "duration": 20])
let interval = max(1, UserDefaults.standard.double(forKey: "interval"))
let duration = max(1, UserDefaults.standard.double(forKey: "duration"))
let slideTime = 0.55
let nudgeTime = 0.35

enum Capture {
    static var inUse: Bool { micInUse || cameraInUse }

    // Checked per process because a headset's device also reports as running during plain playback.
    private static var micInUse: Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return false }

        address.mSelector = kAudioProcessPropertyIsRunningInput
        return processes.contains { process in
            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(process, &address, 0, nil, &runningSize, &running) == noErr && running != 0
        }
    }

    private static var cameraInUse: Bool {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var cameras = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &cameras) == noErr else { return false }

        address.mSelector = CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere)
        return cameras.contains { camera in
            var running: UInt32 = 0
            let runningSize = UInt32(MemoryLayout<UInt32>.size)
            return CMIOObjectGetPropertyData(camera, &address, 0, nil, runningSize, &used, &running) == noErr && running != 0
        }
    }
}

enum Welcome {
    // Settings outlive a deleted app, so remember which copy was welcomed: a fresh download has a new file number.
    private static var installedCopy: Int? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: Bundle.main.bundlePath)
        return attributes?[.systemFileNumber] as? Int
    }

    static var isNeeded: Bool {
        installedCopy != UserDefaults.standard.object(forKey: "welcomedCopy") as? Int
    }

    static func markShown() {
        UserDefaults.standard.set(installedCopy, forKey: "welcomedCopy")
    }
}

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum Installation {
    static var needsMove: Bool {
        let path = Bundle.main.bundlePath
        // macOS runs a downloaded app from a temporary read-only copy until it has been moved out of Downloads.
        return path.contains("/AppTranslocation/") || path.hasPrefix(URL.downloadsDirectory.path + "/")
            || isOnReadOnlyVolume(Bundle.main.bundleURL)
    }

    private static func isOnReadOnlyVolume(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
    }

    // Bundle.main points at the temporary copy, and only this undocumented call says where the real download is.
    private static var original: URL? {
        let bundle = Bundle.main.bundleURL
        guard bundle.path.contains("/AppTranslocation/") else { return bundle }
        typealias Lookup = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
        guard let security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY),
              let symbol = dlsym(security, "SecTranslocateCreateOriginalPathForURL") else { return nil }
        return unsafeBitCast(symbol, to: Lookup.self)(bundle as CFURL, nil)?.takeRetainedValue() as URL?
    }

    static func trashOriginal(movedTo app: URL) throws {
        guard let original, Bundle(url: original)?.bundleIdentifier == Bundle.main.bundleIdentifier else {
            throw Failure("The downloaded copy couldn't be found.")
        }
        guard original.resolvingSymlinksInPath().path != app.resolvingSymlinksInPath().path,
              !isOnReadOnlyVolume(original) else { return }
        try FileManager.default.trashItem(at: original, resultingItemURL: nil)
    }

    static func moveToApplications() throws -> URL {
        let files = FileManager.default
        var folder = URL(fileURLWithPath: "/Applications")
        if !files.isWritableFile(atPath: folder.path) {
            folder = URL.homeDirectory.appending(path: "Applications")
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let app = folder.appending(path: "Glance.app")
        if files.fileExists(atPath: app.path), Bundle(url: app)?.bundleIdentifier != Bundle.main.bundleIdentifier {
            throw Failure("There's already a different app called Glance in Applications.")
        }

        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        defer { try? files.removeItem(at: staging) }
        let copy = staging.appending(path: "Glance.app")
        try files.copyItem(at: Bundle.main.bundleURL, to: copy)
        // Already approved to get this far; keeping the flag would have macOS ask again.
        try run("/usr/bin/xattr", "-dr", "com.apple.quarantine", copy.path)
        for other in NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        where other != .current {
            other.terminate()
        }
        try replace(app, with: copy, staging: staging)
        return app
    }

    static func replace(_ app: URL, with new: URL, staging: URL) throws {
        let files = FileManager.default
        let old = staging.appending(path: "Old.app")
        let exists = files.fileExists(atPath: app.path)
        if exists { try files.moveItem(at: app, to: old) }
        do {
            try files.moveItem(at: new, to: app)
        } catch {
            if exists { try files.moveItem(at: old, to: app) }
            throw error
        }
    }

    static func relaunch(_ app: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$1\"",
            String(ProcessInfo.processInfo.processIdentifier), app.path,
        ]
        try process.run()
        exit(0)
    }

    static func run(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure("The copy of Glance was damaged. Please download it again.") }
    }
}

enum Updates {
    static let releases = URL(string: "https://github.com/JoesHage/20-20-20-vision/releases")!
    static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    static func isNewer(_ version: String, than other: String) -> Bool {
        version.compare(other, options: .numeric) == .orderedDescending
    }

    static func latestVersion() async throws -> String {
        var request = URLRequest(url: releases.appending(path: "latest"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "HEAD"
        // GitHub redirects this page to the newest release, so the final URL ends in its tag.
        let (_, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let tag = response.url?.lastPathComponent, tag.hasPrefix("v") else { throw Failure("GitHub didn't respond as expected. Please try again later.") }
        return String(tag.dropFirst())
    }

    static func install(_ version: String) async throws {
        let files = FileManager.default
        let app = Bundle.main.bundleURL
        guard files.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            throw Failure("Glance can't replace itself where it is now. Move it to your Applications folder, reopen it and try again.")
        }

        let (zip, response) = try await URLSession.shared.download(from: releases.appending(path: "download/v\(version)/Glance.zip"))
        defer { try? files.removeItem(at: zip) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure("GitHub didn't respond as expected. Please try again later.") }

        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? files.removeItem(at: folder) }
        let new = folder.appending(path: "Glance.app")
        try Installation.run("/usr/bin/ditto", "-x", "-k", zip.path, folder.path)
        try Installation.run("/usr/bin/codesign", "--verify", "--strict", new.path)
        let info = NSDictionary(contentsOf: new.appending(path: "Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              info?["CFBundleShortVersionString"] as? String == version else {
            throw Failure("The download wasn't the expected version of Glance.")
        }

        try Installation.replace(app, with: new, staging: folder)
        Welcome.markShown()
    }
}

enum Chime {
    static let start = NSSound(data: wav([523.25, 392.0]))
    static let end = NSSound(data: wav([392.0, 523.25]))

    static func play(_ sound: NSSound?) {
        guard UserDefaults.standard.bool(forKey: "sound") else { return }
        sound?.stop()
        sound?.play()
    }

    static func wav(_ notes: [Double]) -> Data {
        let rate = 44100.0, spacing = 0.16, length = 0.9, level = 0.06
        let total = spacing * Double(notes.count - 1) + length
        let samples = (0..<Int(total * rate)).map { i -> Int16 in
            let value = notes.enumerated().reduce(0.0) { sum, note in
                let t = Double(i) / rate - Double(note.offset) * spacing
                guard t >= 0, t < length else { return sum }
                let envelope = min(t / 0.02, 1) * exp(-t * 6) * min((length - t) / 0.05, 1)
                let phase = 2 * Double.pi * note.element * t
                return sum + envelope * (sin(phase) + 0.15 * exp(-t * 12) * sin(2 * phase))
            }
            return Int16(max(-1, min(1, value * level)) * 32767)
        }

        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let byteCount = UInt32(samples.count * 2)
        data.append(contentsOf: "RIFF".utf8); append(36 + byteCount)
        data.append(contentsOf: "WAVEfmt ".utf8); append(UInt32(16))
        append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate) * 2)
        append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: "data".utf8); append(byteCount)
        samples.forEach { append($0) }
        return data
    }
}

struct DrawerLayout {
    let hasNotch: Bool
    let frame: CGRect
    let overlap: CGFloat
    let nudge: CGFloat

    init(screen: CGRect, menuBar: CGFloat, notchLeft: CGFloat?) {
        hasNotch = notchLeft != nil
        // Reaches under the notch so its rounded bottom corner leaves no gap at the seam.
        overlap = hasNotch ? 14 : 0
        nudge = hasNotch ? 10 : 0
        let width = 78 + overlap + nudge
        let right = notchLeft ?? screen.midX + width / 2
        frame = CGRect(x: right + overlap - width, y: screen.maxY - menuBar, width: width, height: menuBar)
    }

    init(_ screen: NSScreen) {
        let inset = screen.safeAreaInsets.top
        // visibleFrame leaves 1 pt of clearance below the menu bar, and all of it is gone when the bar auto-hides.
        let measured = screen.frame.maxY - screen.visibleFrame.maxY - 1
        self.init(
            screen: screen.frame,
            menuBar: inset > 0 ? inset : (measured >= 20 ? measured : 24),
            notchLeft: inset > 0 ? screen.auxiliaryTopLeftArea?.maxX : nil
        )
    }
}

struct DrawerShape: Shape {
    let roundsRight: Bool
    let flare: CGFloat = 6
    let radius: CGFloat = 10

    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addQuadCurve(to: CGPoint(x: flare, y: flare), control: CGPoint(x: flare, y: 0))
        p.addArc(tangent1End: CGPoint(x: flare, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: radius)
        if roundsRight {
            let edge = r.maxX - flare
            p.addArc(tangent1End: CGPoint(x: edge, y: r.maxY), tangent2End: CGPoint(x: edge, y: 0), radius: radius)
            p.addLine(to: CGPoint(x: edge, y: flare))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: 0), control: CGPoint(x: edge, y: 0))
        } else {
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.maxX, y: 0))
        }
        p.closeSubpath()
        return p
    }
}

final class DrawerState: ObservableObject {
    @Published var open = false
    @Published var nudged = false
    @Published var remaining = 1.0
}

struct DrawerView: View {
    @ObservedObject var state: DrawerState
    let layout: DrawerLayout
    let dismiss: () -> Void

    private var size: CGSize { layout.frame.size }

    var body: some View {
        content
            .padding(.leading, layout.hasNotch ? 6 : 0)
            .padding(.trailing, layout.overlap + layout.nudge)
            .frame(width: size.width, height: size.height)
            .background(DrawerShape(roundsRight: !layout.hasNotch).fill(.black))
            .contentShape(Rectangle())
            .onTapGesture(perform: dismiss)
            .offset(
                x: layout.hasNotch ? (state.open ? (state.nudged ? 0 : layout.nudge) : size.width) : 0,
                y: !layout.hasNotch && !state.open ? -size.height : 0
            )
            .ignoresSafeArea()
    }

    private var content: some View {
        HStack(spacing: 9) {
            Text("👀").font(.system(size: min(17, size.height * 0.6))).scaleEffect(state.nudged ? 1.2 : 1)
            Circle()
                .trim(from: 0, to: state.remaining)
                .stroke(.white.opacity(0.55), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 12, height: 12)
        }
    }
}

final class Drawer {
    private var panel: NSPanel?
    private var state = DrawerState()
    private var closeTimer: Timer?

    func show() {
        closeTimer?.invalidate()
        panel?.orderOut(nil)
        panel = nil

        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let layout = DrawerLayout(screen)
        let state = DrawerState()
        let panel = NSPanel(
            contentRect: layout.frame,
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        let host = NSHostingView(rootView: DrawerView(
            state: state, layout: layout,
            dismiss: { [weak self] in self?.close() }
        ))
        host.safeAreaRegions = []
        panel.contentView = host
        panel.orderFrontRegardless()
        self.panel = panel
        self.state = state

        // Deferred so SwiftUI renders the closed position first and has something to animate from.
        DispatchQueue.main.async {
            withAnimation(.spring(duration: slideTime, bounce: 0)) { state.open = true }
            withAnimation(.linear(duration: duration).delay(slideTime)) { state.remaining = 0 }
        }
        for step in 0..<4 {
            DispatchQueue.main.asyncAfter(deadline: .now() + slideTime + Double(step) * nudgeTime) {
                withAnimation(.easeInOut(duration: nudgeTime)) { state.nudged = step.isMultiple(of: 2) }
            }
        }
        Chime.play(Chime.start)
        closeTimer = .scheduledTimer(withTimeInterval: duration + slideTime, repeats: false) { [weak self] _ in
            Chime.play(Chime.end)
            self?.close()
        }
    }

    func close() {
        closeTimer?.invalidate()
        guard let closing = panel else { return }
        withAnimation(.easeInOut(duration: slideTime)) { state.open = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + slideTime + 0.1) { [weak self] in
            closing.orderOut(nil)
            if self?.panel === closing { self?.panel = nil }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let drawer = Drawer()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var timer: Timer?
    private var paused = false
    private var welcoming = false
    private var updateStatus: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateIcon()

        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        workspace.addObserver(self, selector: #selector(away), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(restart), name: NSWorkspace.screensDidWakeNotification, object: nil)
        distributed.addObserver(self, selector: #selector(away), name: .init("com.apple.screenIsLocked"), object: nil)
        distributed.addObserver(self, selector: #selector(restart), name: .init("com.apple.screenIsUnlocked"), object: nil)
        restart()

        if Welcome.isNeeded {
            Welcome.markShown()
            DispatchQueue.main.async {
                if Installation.needsMove { self.offerMove() }
                self.welcome()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        DispatchQueue.main.async { self.welcome() }
        return false
    }

    static func welcomeAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Glance is running"
        alert.informativeText = "Look for the two closed eyes in the menu bar at the top right of your screen. "
            + "Every \(Int((interval / 60).rounded(.up))) minutes, a pair of eyes will slide out at the top as a reminder to look away."
        alert.addButton(withTitle: "Show Me")
        alert.addButton(withTitle: "Got It")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Open Glance when I log in"
        alert.suppressionButton?.state = SMAppService.mainApp.status == .enabled ? .on : .off
        return alert
    }

    private func welcome() {
        guard !welcoming else { return }
        welcoming = true
        defer { welcoming = false }

        let alert = Self.welcomeAlert()
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        let openAtLogin = alert.suppressionButton?.state == .on
        if openAtLogin != (SMAppService.mainApp.status == .enabled) {
            toggleLogin()
        }
        if response == .alertFirstButtonReturn {
            breakNow()
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let minutes = Int(((timer?.fireDate.timeIntervalSinceNow ?? 0) / 60).rounded(.up))
        menu.addItem(withTitle: paused ? "Paused" : "Next break in \(minutes) min", action: nil, keyEquivalent: "")
            .image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
        menu.addItem(.separator())
        add("Take a Break Now", "eyes", #selector(breakNow), to: menu)
        add(paused ? "Resume" : "Pause", paused ? "play" : "pause", #selector(togglePause), to: menu)
        add("Soft Sound", "speaker.wave.2", #selector(toggleSound), to: menu).state =
            UserDefaults.standard.bool(forKey: "sound") ? .on : .off
        add("Launch at Login", "power", #selector(toggleLogin), to: menu).state =
            SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        let updates = add("Check for Updates…", "arrow.down.circle", #selector(checkForUpdates), to: menu)
        if let updateStatus {
            updates.title = updateStatus
            updates.action = nil
        }
        menu.addItem(withTitle: "Quit Glance", action: #selector(NSApplication.terminate), keyEquivalent: "q")
            .image = NSImage(systemSymbolName: "xmark.rectangle", accessibilityDescription: nil)
    }

    @discardableResult
    private func add(_ title: String, _ symbol: String, _ action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }

    static func closedEyes() -> NSImage {
        let image = NSImage(size: NSSize(width: 21, height: 16), flipped: true) { _ in
            let eyes = NSBezierPath()
            for x in [1.5, 12.0] {
                eyes.move(to: NSPoint(x: x, y: 6))
                eyes.curve(to: NSPoint(x: x + 7.5, y: 6), controlPoint1: NSPoint(x: x + 1.65, y: 10.4), controlPoint2: NSPoint(x: x + 5.85, y: 10.4))
            }
            eyes.lineWidth = 1.7
            eyes.lineCapStyle = .round
            eyes.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Glance"
        return image
    }

    private func updateIcon() {
        statusItem.button?.image = Self.closedEyes()
        statusItem.button?.appearsDisabled = paused
    }

    @objc private func away() {
        timer?.invalidate()
        timer = nil
        drawer.close()
    }

    @objc private func restart() {
        timer?.invalidate()
        timer = nil
        guard !paused else { return }
        timer = .scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in self?.scheduledBreak() }
    }

    private func scheduledBreak() {
        if Capture.inUse {
            restart()
        } else {
            breakNow()
        }
    }

    @objc private func breakNow() {
        drawer.show()
        restart()
    }

    @objc private func togglePause() {
        paused.toggle()
        paused ? away() : restart()
        updateIcon()
    }

    @objc private func checkForUpdates() {
        updateStatus = "Checking for Updates…"
        Task { @MainActor in
            defer { updateStatus = nil }
            do {
                let latest = try await Updates.latestVersion()
                guard Updates.isNewer(latest, than: Updates.current) else {
                    showAlert("Glance is up to date", "You have the latest version, \(Updates.current).")
                    return
                }
                let choice = showAlert(
                    "Glance \(latest) is available",
                    "You have \(Updates.current). Glance will download the update and reopen by itself.",
                    buttons: ["Update", "Later"]
                )
                guard choice == .alertFirstButtonReturn else { return }
                if Installation.needsMove {
                    offerMove()
                    return
                }
                updateStatus = "Updating…"
                try await Updates.install(latest)
                try Installation.relaunch(Bundle.main.bundleURL)
            } catch {
                let choice = showAlert("Couldn't update Glance", error.localizedDescription, buttons: ["OK", "Open Download Page"])
                if choice == .alertSecondButtonReturn {
                    NSWorkspace.shared.open(Updates.releases.appending(path: "latest"))
                }
            }
        }
    }

    private func offerMove() {
        let choice = showAlert(
            "Move Glance to Applications?",
            "Glance can only update itself from there. It will reopen by itself, and any copy left in Downloads will go to the Trash.",
            buttons: ["Move to Applications", "Not Now"]
        )
        guard choice == .alertFirstButtonReturn else { return }
        do {
            let app = try Installation.moveToApplications()
            do {
                try Installation.trashOriginal(movedTo: app)
            } catch {
                showAlert("Glance is in Applications", "The downloaded copy couldn't be put in the Trash, so you can delete it yourself.")
            }
            try Installation.relaunch(app)
        } catch {
            showAlert("Couldn't move Glance", error.localizedDescription)
        }
    }

    @discardableResult
    private func showAlert(_ title: String, _ text: String, buttons: [String] = ["OK"]) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        buttons.forEach { alert.addButton(withTitle: $0) }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }

    @objc private func toggleSound() {
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "sound"), forKey: "sound")
        Chime.play(Chime.start)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            NSAlert(error: error).runModal()
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
