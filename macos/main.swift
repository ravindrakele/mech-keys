// MechKeys: plays real mechanical keyboard recordings on every key press and release.
// Menu bar app. Needs Input Monitoring permission (System Settings > Privacy & Security).

import AppKit
import AVFoundation
import ServiceManagement

// MARK: - Keyboard layout (ANSI virtual keycodes, left to right per physical row)

enum KeySound { case generic, space, enter, backspace }

struct KeyInfo {
    let row: Int        // 0 = number row ... 4 = bottom row
    let pan: Float      // -1 left ... 1 right
    let kind: KeySound
}

// (sound row used for the recording, keycodes)
let layoutRows: [(Int, [Int])] = [
    (0, [53, 122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]),          // esc, F1-F12
    (0, [50, 18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24, 51]),              // ` 1-0 - = delete
    (1, [48, 12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30, 42]),                   // tab q..p [ ] \
    (2, [57, 0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39, 36]),                             // caps a..l ; ' return
    (3, [56, 6, 7, 8, 9, 11, 45, 46, 43, 47, 44, 60]),                               // shift z../ rshift
    (4, [63, 59, 58, 55, 49, 54, 61, 62, 123, 125, 126, 124]),                       // fn ctrl opt cmd space cmd opt ctrl arrows
]

let keyMap: [Int: KeyInfo] = {
    var map: [Int: KeyInfo] = [:]
    for (row, codes) in layoutRows {
        for (i, code) in codes.enumerated() {
            let x = codes.count > 1 ? Float(i) / Float(codes.count - 1) * 2 - 1 : 0
            let kind: KeySound
            switch code {
            case 49: kind = .space
            case 36: kind = .enter
            case 51: kind = .backspace
            default: kind = .generic
            }
            map[code] = KeyInfo(row: row, pan: x * 0.5, kind: kind)
        }
    }
    map[76] = KeyInfo(row: 4, pan: 0.6, kind: .enter)      // keypad enter
    map[117] = KeyInfo(row: 0, pan: 0.5, kind: .backspace) // forward delete
    return map
}()

func keyInfo(_ code: Int) -> KeyInfo {
    keyMap[code] ?? KeyInfo(row: 2, pan: 0.45, kind: .generic) // keypad, nav cluster, etc.
}

// Device-dependent modifier bits (IOKit NX_DEVICE*KEYMASK), so press/release is read from state, not toggled.
let modifierBits: [Int: UInt64] = [
    56: 0x02, 60: 0x04,           // left / right shift
    59: 0x01, 62: 0x2000,         // left / right control
    58: 0x20, 61: 0x40,           // left / right option
    55: 0x08, 54: 0x10,           // left / right command
    63: 0x800000,                 // fn
]

// MARK: - Sound pack

struct SoundPack {
    let id: String
    let name: String
    var press: [String: AVAudioPCMBuffer] = [:]
    var release: [String: AVAudioPCMBuffer] = [:]

    func pressBuffer(_ info: KeyInfo) -> AVAudioPCMBuffer? {
        let generic = press["GENERIC_R\(info.row)"] ?? press["GENERIC_R2"] ?? press.values.first
        switch info.kind {
        case .space: return press["SPACE"] ?? generic
        case .enter: return press["ENTER"] ?? generic
        case .backspace: return press["BACKSPACE"] ?? generic
        case .generic: return generic
        }
    }

    func releaseBuffer(_ info: KeyInfo) -> AVAudioPCMBuffer? {
        let generic = release["GENERIC"]
        switch info.kind {
        case .space: return release["SPACE"] ?? generic
        case .enter: return release["ENTER"] ?? generic
        case .backspace: return release["BACKSPACE"] ?? generic
        case .generic: return generic
        }
    }
}

let processingFormat = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!

func loadBuffer(_ url: URL) -> AVAudioPCMBuffer? {
    guard let file = try? AVAudioFile(forReading: url),
          let src = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                     frameCapacity: AVAudioFrameCount(file.length)),
          (try? file.read(into: src)) != nil else { return nil }
    if src.format == processingFormat { return src }
    // Normalise every sample to one format so any voice can play any buffer.
    guard let conv = AVAudioConverter(from: src.format, to: processingFormat) else { return nil }
    let ratio = processingFormat.sampleRate / src.format.sampleRate
    let cap = AVAudioFrameCount(Double(src.frameLength) * ratio) + 1024
    guard let dst = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: cap) else { return nil }
    var fed = false
    var err: NSError?
    conv.convert(to: dst, error: &err) { _, status in
        if fed { status.pointee = .endOfStream; return nil }
        fed = true
        status.pointee = .haveData
        return src
    }
    return err == nil ? dst : nil
}

func loadPacks(from root: URL) -> [SoundPack] {
    let fm = FileManager.default
    guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
    var packs: [SoundPack] = []
    for dir in dirs where (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
        let id = dir.lastPathComponent
        let name = (try? String(contentsOf: dir.appendingPathComponent("name.txt"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? id
        var pack = SoundPack(id: id, name: name.isEmpty ? id : name)
        for (sub, keyPath) in [("press", \SoundPack.press), ("release", \SoundPack.release)] {
            let files = (try? fm.contentsOfDirectory(at: dir.appendingPathComponent(sub), includingPropertiesForKeys: nil)) ?? []
            for f in files where ["mp3", "wav", "m4a", "aif", "aiff", "caf"].contains(f.pathExtension.lowercased()) {
                if let b = loadBuffer(f) { pack[keyPath: keyPath][f.deletingPathExtension().lastPathComponent.uppercased()] = b }
            }
        }
        if !pack.press.isEmpty { packs.append(pack) }
    }
    return packs.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
}

// MARK: - Audio engine (voice pool for overlapping, low-latency playback)

final class SoundEngine {
    private let engine = AVAudioEngine()
    private var voices: [(player: AVAudioPlayerNode, speed: AVAudioUnitVarispeed, mix: AVAudioMixerNode)] = []
    private var next = 0
    var volume: Float = 0.7

    init(voiceCount: Int = 24) {
        for _ in 0..<voiceCount {
            let p = AVAudioPlayerNode(), s = AVAudioUnitVarispeed(), m = AVAudioMixerNode()
            engine.attach(p); engine.attach(s); engine.attach(m)
            engine.connect(p, to: s, format: processingFormat)
            engine.connect(s, to: m, format: processingFormat)
            engine.connect(m, to: engine.mainMixerNode, format: processingFormat)
            voices.append((p, s, m))
        }
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                               object: engine, queue: .main) { [weak self] _ in
            self?.start() // output device changed (headphones, Bluetooth, display audio)
        }
        start()
    }

    func start() {
        if !engine.isRunning {
            engine.prepare()
            do { try engine.start() } catch { NSLog("MechKeys: audio engine failed: \(error)"); return }
        }
        for v in voices where !v.player.isPlaying { v.player.play() }
    }

    func play(_ buffer: AVAudioPCMBuffer, pan: Float, gain: Float = 1) {
        if !engine.isRunning { start() }
        let v = voices[next]
        next = (next + 1) % voices.count
        // Small random variation so repeated keys never sound like the same sample twice.
        v.speed.rate = Float.random(in: 0.97...1.03)
        v.mix.outputVolume = volume * gain * Float.random(in: 0.85...1.0)
        v.mix.pan = pan
        v.player.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        if !v.player.isPlaying { v.player.play() }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    let defaults = UserDefaults.standard
    var packs: [SoundPack] = []
    var current: SoundPack?
    var audio: SoundEngine!
    var statusItem: NSStatusItem!
    var tap: CFMachPort?
    var retryTimer: Timer?
    var downKeys = Set<Int>()

    var enabled: Bool { get { defaults.object(forKey: "enabled") as? Bool ?? true } set { defaults.set(newValue, forKey: "enabled"); refreshMenu() } }
    var releaseSounds: Bool { get { defaults.object(forKey: "release") as? Bool ?? true } set { defaults.set(newValue, forKey: "release"); refreshMenu() } }

    func applicationDidFinishLaunching(_ note: Notification) {
        defaults.register(defaults: ["volume": 0.7, "pack": "cream"])
        audio = SoundEngine()
        audio.volume = defaults.float(forKey: "volume")
        if let root = Bundle.main.resourceURL?.appendingPathComponent("Sounds") { packs = loadPacks(from: root) }
        current = packs.first { $0.id == defaults.string(forKey: "pack") } ?? packs.first

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.menu = NSMenu()
        refreshMenu()

        if CommandLine.arguments.contains("--selftest") { selfTest(); return }
        installTap()
    }

    // MARK: Event tap

    func installTap() {
        if tap != nil { return }
        if !CGPreflightListenEventAccess() { CGRequestListenEventAccess() }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                eventsOfInterest: mask, callback: { _, type, event, refcon in
            let app = Unmanaged<AppDelegate>.fromOpaque(refcon!).takeUnretainedValue()
            app.handle(type: type, event: event)
            return Unmanaged.passUnretained(event)
        }, userInfo: refcon)
        if let tap {
            let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            retryTimer?.invalidate(); retryTimer = nil
        } else if retryTimer == nil {
            // Permission not granted yet: keep retrying so it starts working right after the user allows it.
            retryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.installTap() }
        }
        refreshMenu()
    }

    func handle(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard enabled, let pack = current else { return }
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let info = keyInfo(code)
        switch type {
        case .keyDown:
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return } // held key: a real switch clicks once
            downKeys.insert(code)
            if let b = pack.pressBuffer(info) { audio.play(b, pan: info.pan) }
        case .keyUp:
            downKeys.remove(code)
            if releaseSounds, let b = pack.releaseBuffer(info) { audio.play(b, pan: info.pan, gain: 0.8) }
        case .flagsChanged:
            if code == 57 { // caps lock reports one event per physical press
                if let b = pack.pressBuffer(info) { audio.play(b, pan: info.pan) }
                return
            }
            guard let bit = modifierBits[code] else { return }
            let isDown = event.flags.rawValue & bit != 0
            if isDown {
                if let b = pack.pressBuffer(info) { audio.play(b, pan: info.pan) }
            } else if releaseSounds, let b = pack.releaseBuffer(info) {
                audio.play(b, pan: info.pan, gain: 0.8)
            }
        default: break
        }
    }

    // MARK: Menu

    func refreshMenu() {
        guard let menu = statusItem?.menu else { return }
        statusItem.button?.image = NSImage(systemSymbolName: enabled ? "keyboard.fill" : "keyboard",
                                           accessibilityDescription: "MechKeys")
        statusItem.button?.appearsDisabled = !enabled
        menu.removeAllItems()

        if tap == nil && !CommandLine.arguments.contains("--selftest") {
            menu.addItem(item("⚠︎ Allow Input Monitoring…", #selector(openPrivacy)))
            menu.addItem(.separator())
        }
        let toggle = item("Sound On", #selector(toggleEnabled), key: "")
        toggle.state = enabled ? .on : .off
        menu.addItem(toggle)
        let rel = item("Key Release Sound", #selector(toggleRelease))
        rel.state = releaseSounds ? .on : .off
        menu.addItem(rel)

        menu.addItem(.separator())
        let volLabel = NSMenuItem(title: "Volume", action: nil, keyEquivalent: "")
        volLabel.isEnabled = false
        menu.addItem(volLabel)
        let slider = NSSlider(value: Double(audio.volume), minValue: 0, maxValue: 1, target: self, action: #selector(volumeChanged(_:)))
        slider.frame = NSRect(x: 18, y: 4, width: 180, height: 22)
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 216, height: 30))
        holder.addSubview(slider)
        let sliderItem = NSMenuItem()
        sliderItem.view = holder
        menu.addItem(sliderItem)

        menu.addItem(.separator())
        let switchesLabel = NSMenuItem(title: "Switch", action: nil, keyEquivalent: "")
        switchesLabel.isEnabled = false
        menu.addItem(switchesLabel)
        for (i, p) in packs.enumerated() {
            let it = item(p.name, #selector(selectPack(_:)))
            it.tag = i
            it.state = p.id == current?.id ? .on : .off
            menu.addItem(it)
        }

        menu.addItem(.separator())
        let login = item("Launch at Login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(item("About MechKeys", #selector(showAbout)))
        menu.addItem(item("Quit MechKeys", #selector(NSApp.terminate(_:)), key: "q"))
    }

    func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
        it.target = action == #selector(NSApp.terminate(_:)) ? NSApp : self
        return it
    }

    @objc func toggleEnabled() { enabled.toggle() }
    @objc func toggleRelease() { releaseSounds.toggle() }

    @objc func volumeChanged(_ s: NSSlider) {
        audio.volume = Float(s.doubleValue)
        defaults.set(audio.volume, forKey: "volume")
        if NSApp.currentEvent?.type == .leftMouseUp, let p = current, let b = p.pressBuffer(keyInfo(0)) {
            audio.play(b, pan: 0) // preview the new level
        }
    }

    @objc func selectPack(_ sender: NSMenuItem) {
        current = packs[sender.tag]
        defaults.set(current?.id, forKey: "pack")
        refreshMenu()
        if let p = current {
            if let b = p.pressBuffer(keyInfo(0)) { audio.play(b, pan: 0) }
        }
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSLog("MechKeys: login item failed: \(error)") }
        refreshMenu()
    }

    @objc func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(string: "Switch recordings from kbsim by Thomas Lai (MIT).",
                                         attributes: [.font: NSFont.systemFont(ofSize: 11)]),
        ])
    }

    @objc func openPrivacy() {
        CGRequestListenEventAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
    }

    // MARK: Self test (plays a typing sequence without the event tap)

    func selfTest() {
        print("packs loaded: \(packs.count)")
        for p in packs { print("  \(p.id) [\(p.name)] press=\(p.press.count) release=\(p.release.count)") }
        // Every pack must resolve a press and release sound for every row and special key.
        let probe = [53, 12, 0, 6, 59, 49, 36, 51, 76, 115]
        let broken = packs.filter { p in probe.contains { p.pressBuffer(keyInfo($0)) == nil || p.releaseBuffer(keyInfo($0)) == nil } }
        if packs.isEmpty || !broken.isEmpty {
            print("selftest FAILED: \(packs.isEmpty ? "no packs" : broken.map(\.id).joined(separator: ", "))")
            exit(1)
        }
        // "hello world" + Enter, shift, Backspace, through every pack lookup path.
        let seq = [4, 14, 37, 37, 31, 49, 13, 31, 15, 37, 2, 36, 56, 51]
        var t = 0.3
        for code in seq {
            let info = keyInfo(code)
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { [self] in
                if let b = current?.pressBuffer(info) { audio.play(b, pan: info.pan) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + t + 0.07) { [self] in
                if let b = current?.releaseBuffer(info) { audio.play(b, pan: info.pan, gain: 0.8) }
            }
            t += 0.13
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + t + 0.5) { print("selftest done"); NSApp.terminate(nil) }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
