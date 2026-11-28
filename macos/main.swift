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

// Mechvibes key names (web KeyboardEvent.code) to Mac virtual keycodes (ANSI).
let mechvibesKeys: [String: Int] = [
    "KeyA": 0, "KeyS": 1, "KeyD": 2, "KeyF": 3, "KeyH": 4, "KeyG": 5, "KeyZ": 6, "KeyX": 7, "KeyC": 8, "KeyV": 9,
    "KeyB": 11, "KeyQ": 12, "KeyW": 13, "KeyE": 14, "KeyR": 15, "KeyY": 16, "KeyT": 17, "Digit1": 18, "Digit2": 19,
    "Digit3": 20, "Digit4": 21, "Digit6": 22, "Digit5": 23, "Equal": 24, "Digit9": 25, "Digit7": 26, "Minus": 27,
    "Digit8": 28, "Digit0": 29, "BracketRight": 30, "KeyO": 31, "KeyU": 32, "BracketLeft": 33, "KeyI": 34, "KeyP": 35,
    "Enter": 36, "KeyL": 37, "KeyJ": 38, "Quote": 39, "KeyK": 40, "Semicolon": 41, "Backslash": 42, "Comma": 43,
    "Slash": 44, "KeyN": 45, "KeyM": 46, "Period": 47, "Tab": 48, "Space": 49, "Backquote": 50, "Backspace": 51,
    "Escape": 53, "MetaRight": 54, "MetaLeft": 55, "ShiftLeft": 56, "CapsLock": 57, "AltLeft": 58, "ControlLeft": 59,
    "ShiftRight": 60, "AltRight": 61, "ControlRight": 62, "NumpadDecimal": 65, "NumpadMultiply": 67, "NumpadAdd": 69,
    "NumLock": 71, "NumpadDivide": 75, "NumpadEnter": 76, "NumpadSubtract": 78, "NumpadEqual": 81, "Numpad0": 82,
    "Numpad1": 83, "Numpad2": 84, "Numpad3": 85, "Numpad4": 86, "Numpad5": 87, "Numpad6": 88, "Numpad7": 89,
    "Numpad8": 91, "Numpad9": 92, "F5": 96, "F6": 97, "F7": 98, "F3": 99, "F8": 100, "F9": 101, "F11": 103,
    "PrintScreen": 105, "ScrollLock": 107, "F10": 109, "ContextMenu": 110, "F12": 111, "Pause": 113, "Insert": 114,
    "Home": 115, "PageUp": 116, "Delete": 117, "F4": 118, "End": 119, "F2": 120, "PageDown": 121, "F1": 122,
    "ArrowLeft": 123, "ArrowRight": 124, "ArrowDown": 125, "ArrowUp": 126,
]

struct KeySounds { var press: AVAudioPCMBuffer?; var release: AVAudioPCMBuffer? }

struct SoundPack {
    let id: String
    let name: String
    var press: [String: AVAudioPCMBuffer] = [:]   // classic packs: one sound per row plus special keys
    var release: [String: AVAudioPCMBuffer] = [:]
    var keyed: [Int: KeySounds] = [:]             // per-key packs: every key's own recording, by Mac keycode
    var isPerKey: Bool { !keyed.isEmpty }

    /// Keys (or halves) a per-key pack has no recording for (fn, F13+) borrow a similar key's sound,
    /// separately for press and release.
    private func keyedSound(_ code: Int, _ part: KeyPath<KeySounds, AVAudioPCMBuffer?>) -> AVAudioPCMBuffer? {
        let standIn = [63: 59, 64: 122, 79: 122, 80: 122, 106: 122][code] ?? 38
        return keyed[code]?[keyPath: part] ?? keyed[standIn]?[keyPath: part] ?? keyed.values.lazy.compactMap { $0[keyPath: part] }.first
    }

    func pressBuffer(_ code: Int) -> AVAudioPCMBuffer? {
        if isPerKey { return keyedSound(code, \.press) }
        let info = keyInfo(code)
        let generic = press["GENERIC_R\(info.row)"] ?? press["GENERIC_R2"] ?? press.values.first
        switch info.kind {
        case .space: return press["SPACE"] ?? generic
        case .enter: return press["ENTER"] ?? generic
        case .backspace: return press["BACKSPACE"] ?? generic
        case .generic: return generic
        }
    }

    func releaseBuffer(_ code: Int) -> AVAudioPCMBuffer? {
        if isPerKey { return keyedSound(code, \.release) }
        let info = keyInfo(code)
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

/// Decodes any supported file to mono 44.1 kHz samples with miniaudio (exact timing, no MP3 encoder delay).
func decodeSamples(_ url: URL) -> [Float]? {
    var frames: UInt64 = 0
    guard let pcm = mk_decode_file(url.path, &frames) else { return nil }
    defer { mk_decode_free(pcm) }
    return Array(UnsafeBufferPointer(start: pcm, count: Int(frames)))
}

func makeBuffer(_ samples: ArraySlice<Float>) -> AVAudioPCMBuffer? {
    guard !samples.isEmpty, let b = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
    b.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
    return b
}

func loadBuffer(_ url: URL) -> AVAudioPCMBuffer? {
    decodeSamples(url).flatMap { makeBuffer($0[...]) }
}

/// Loads a Mechvibes-format pack (config.json + one audio file with a [start, end] ms slice per key).
func loadPerKeyPack(_ dir: URL, id: String) -> SoundPack? {
    guard let data = try? Data(contentsOf: dir.appendingPathComponent("config.json")),
          let cfg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let defs = (cfg["definitions"] ?? cfg["defs"]) as? [String: Any],
          let audioName = (cfg["audio_file"] ?? cfg["sound"]) as? String,
          let samples = decodeSamples(dir.appendingPathComponent(audioName)) else { return nil }
    var pack = SoundPack(id: id, name: (cfg["name"] as? String) ?? id)
    var slices: [String: AVAudioPCMBuffer] = [:] // keys that share a slice share one buffer
    func slice(_ t: Any) -> AVAudioPCMBuffer? {
        guard let r = t as? [Double], r.count == 2 else { return nil }
        let key = "\(r[0])-\(r[1])"
        if let b = slices[key] { return b }
        let a = max(0, min(samples.count, Int(r[0] * 44.1))), b = max(a, min(samples.count, Int(r[1] * 44.1)))
        let buf = makeBuffer(samples[a..<b])
        slices[key] = buf
        return buf
    }
    for (name, value) in defs {
        guard let code = mechvibesKeys[name], let timing = (value as? [String: Any])?["timing"] as? [Any], !timing.isEmpty else { continue }
        pack.keyed[code] = KeySounds(press: slice(timing[0]), release: timing.count > 1 ? slice(timing[1]) : nil)
    }
    return pack.keyed.isEmpty ? nil : pack
}

func loadPacks(from root: URL) -> [SoundPack] {
    let fm = FileManager.default
    guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
    var packs: [SoundPack] = []
    for dir in dirs where (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
        let id = dir.lastPathComponent
        if fm.fileExists(atPath: dir.appendingPathComponent("config.json").path) {
            if let p = loadPerKeyPack(dir, id: id) { packs.append(p) }
            continue
        }
        let name = (try? String(contentsOf: dir.appendingPathComponent("name.txt"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? id
        var pack = SoundPack(id: id, name: name.isEmpty ? id : name)
        for (sub, keyPath) in [("press", \SoundPack.press), ("release", \SoundPack.release)] {
            let files = (try? fm.contentsOfDirectory(at: dir.appendingPathComponent(sub), includingPropertiesForKeys: nil)) ?? []
            for f in files where ["mp3", "wav", "flac"].contains(f.pathExtension.lowercased()) {
                if let b = loadBuffer(f) { pack[keyPath: keyPath][f.deletingPathExtension().lastPathComponent.uppercased()] = b }
            }
        }
        if !pack.press.isEmpty { packs.append(pack) }
    }
    // Per-key recordings first, then the classic packs, each alphabetical.
    return packs.sorted { ($0.isPerKey ? 0 : 1, $0.name.lowercased()) < ($1.isPerKey ? 0 : 1, $1.name.lowercased()) }
}

/// Pitch for one press. Classic packs reuse one recording per row, so each key gets its own fixed tone
/// (as keys at different spots on a plate do) plus a little variation; per-key packs only get the variation.
func keyPitch(_ code: Int, perKey: Bool) -> Float {
    let jitter = Float.random(in: -0.006...0.006)
    if perKey { return 1 + jitter }
    var h = UInt32(truncatingIfNeeded: code &+ 1) &* 2654435761
    h ^= h >> 15
    let fixed = (Float(h % 1000) / 1000 - 0.5) * 0.07 // about plus or minus 3.5%
    return 1 + fixed + jitter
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

    func play(_ buffer: AVAudioPCMBuffer, pan: Float, gain: Float = 1, pitch: Float = 1) {
        if !engine.isRunning { start() }
        let v = voices[next]
        next = (next + 1) % voices.count
        v.speed.rate = pitch
        v.mix.outputVolume = volume * gain * Float.random(in: 0.88...1.0)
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
    var requestedAccess = false
    var lastAllowed: Bool?
    var downKeys = Set<Int>()

    var enabled: Bool { get { defaults.object(forKey: "enabled") as? Bool ?? true } set { defaults.set(newValue, forKey: "enabled"); refreshMenu() } }
    var releaseSounds: Bool { get { defaults.object(forKey: "release") as? Bool ?? true } set { defaults.set(newValue, forKey: "release"); refreshMenu() } }

    func applicationDidFinishLaunching(_ note: Notification) {
        defaults.register(defaults: ["volume": 0.7, "pack": "cream"])
        audio = SoundEngine()
        audio.volume = defaults.float(forKey: "volume")
        if let root = Bundle.main.resourceURL?.appendingPathComponent("Sounds") { packs = loadPacks(from: root) }
        // Switches from 1.0 that were replaced by per-key recordings keep the user's choice.
        let legacy = ["mxblue": "mxblue-pbt", "mxbrown": "mxbrown-pbt", "mxblack": "mxblack-pbt", "topre": "topre-purple"]
        let saved = defaults.string(forKey: "pack").map { legacy[$0] ?? $0 }
        current = packs.first { $0.id == saved } ?? packs.first { $0.id == "cream" } ?? packs.first

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.menu = NSMenu()
        refreshMenu()

        if CommandLine.arguments.contains("--selftest") { selfTest(); return }
        installTap()
    }

    // MARK: Event tap

    func installTap() {
        if tap != nil { return }
        let allowed = CGPreflightListenEventAccess()
        if allowed != lastAllowed { NSLog("MechKeys: Input Monitoring allowed=\(allowed)"); lastAllowed = allowed }
        if !allowed {
            // macOS hands out a listener even without permission and then never delivers a key to it, so wait
            // for the real permission. It may also refuse to show its own prompt (seen: denied with reason 5,
            // no dialog), so explain how to turn it on.
            if !requestedAccess {
                requestedAccess = true
                CGRequestListenEventAccess()
                showPermissionHelp()
            }
            scheduleRetry()
            refreshMenu()
            return
        }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                eventsOfInterest: mask, callback: { _, type, event, refcon in
            let app = Unmanaged<AppDelegate>.fromOpaque(refcon!).takeUnretainedValue()
            app.handle(type: type, event: event)
            return Unmanaged.passUnretained(event)
        }, userInfo: refcon)
        NSLog("MechKeys: keyboard listener \(tap != nil ? "started" : "could not start")")
        if let tap {
            let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            retryTimer?.invalidate(); retryTimer = nil
        } else {
            scheduleRetry()
        }
        refreshMenu()
    }

    /// Checks again every 2 seconds, so sounds start right after the user allows MechKeys.
    func scheduleRetry() {
        if retryTimer == nil {
            retryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.installTap() }
        }
    }

    func showPermissionHelp() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Allow MechKeys to hear your typing"
        alert.informativeText = "MechKeys needs Input Monitoring to know when a key goes down. It only reads which key moved, never what you type.\n\nClick Open Settings, then turn on MechKeys. If it is not in the list, drag MechKeys from the Finder window into it. Sounds start a few seconds later."
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Later")
        if alert.runModal() == .alertFirstButtonReturn { openPrivacy() }
    }

    func handle(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard enabled, current != nil else { return }
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        switch type {
        case .keyDown:
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return } // held key: a real switch clicks once
            downKeys.insert(code)
            playKey(code, down: true)
        case .keyUp:
            downKeys.remove(code)
            if releaseSounds { playKey(code, down: false) }
        case .flagsChanged:
            if code == 57 { playKey(code, down: true); return } // caps lock reports one event per physical press
            guard let bit = modifierBits[code] else { return }
            let isDown = event.flags.rawValue & bit != 0
            if isDown { playKey(code, down: true) } else if releaseSounds { playKey(code, down: false) }
        default: break
        }
    }

    /// Plays one key's press or release from the current pack, panned by its position on the keyboard.
    func playKey(_ code: Int, down: Bool) {
        guard let pack = current, let b = down ? pack.pressBuffer(code) : pack.releaseBuffer(code) else { return }
        audio.play(b, pan: keyInfo(code).pan, gain: down ? 1 : 0.8, pitch: keyPitch(code, perKey: pack.isPerKey))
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
        for (i, p) in packs.enumerated() {
            if i == 0 || p.isPerKey != packs[i - 1].isPerKey {
                if i > 0 { menu.addItem(.separator()) }
                let header = NSMenuItem(title: p.isPerKey ? "Every key recorded" : "Classic switches", action: nil, keyEquivalent: "")
                header.isEnabled = false
                menu.addItem(header)
            }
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
        if NSApp.currentEvent?.type == .leftMouseUp { playKey(38, down: true) } // preview the new level
    }

    @objc func selectPack(_ sender: NSMenuItem) {
        current = packs[sender.tag]
        defaults.set(current?.id, forKey: "pack")
        refreshMenu()
        playKey(38, down: true)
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
            .credits: NSAttributedString(string: "Switch recordings from kbsim by Thomas Lai (MIT) and Mechvibes by Hai Nguyen (MIT).",
                                         attributes: [.font: NSFont.systemFont(ofSize: 11)]),
        ])
    }

    @objc func openPrivacy() {
        CGRequestListenEventAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) // ready to drag into the list
    }

    // MARK: Self test (plays a typing sequence without the event tap)

    /// Per-key packs: A, S, Space and Left Shift must play exactly the samples their config points at.
    func checkPerKeyMapping(_ p: SoundPack) -> [String] {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Sounds/\(p.id)"),
              let data = try? Data(contentsOf: dir.appendingPathComponent("config.json")),
              let cfg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let defs = cfg["definitions"] as? [String: Any], let audio = cfg["audio_file"] as? String,
              let samples = decodeSamples(dir.appendingPathComponent(audio)) else { return ["\(p.id): cannot reread pack"] }
        var errors: [String] = []
        for (name, code) in [("KeyA", 0), ("KeyS", 1), ("Space", 49), ("ShiftLeft", 56)] {
            guard let t = ((defs[name] as? [String: Any])?["timing"] as? [[Double]])?.first,
                  let b = p.pressBuffer(code) else { errors.append("\(p.id): \(name) missing"); continue }
            let a = Int(t[0] * 44.1), e = min(samples.count, Int(t[1] * 44.1))
            let got = Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
            if got != Array(samples[a..<e]) { errors.append("\(p.id): \(name) plays the wrong recording") }
        }
        return errors
    }

    func selfTest() {
        print("packs loaded: \(packs.count), current: \(current?.id ?? "none")")
        for p in packs {
            let distinct = Set(p.keyed.values.compactMap { $0.press.map(ObjectIdentifier.init) }).count
            print("  \(p.id) [\(p.name)] " + (p.isPerKey ? "per-key: \(p.keyed.count) keys, \(distinct) distinct press sounds"
                                                         : "press=\(p.press.count) release=\(p.release.count)"))
        }
        // Every pack must resolve a press and release for every key on the layout (fn included), plus keypad Enter, Home, Forward Delete.
        let probe = layoutRows.flatMap { $0.1 } + [76, 115, 117]
        var failed = packs.isEmpty ? ["no packs"] : []
        for p in packs {
            let missing = probe.filter { p.pressBuffer($0) == nil || p.releaseBuffer($0) == nil }
            if !missing.isEmpty { failed.append("\(p.id) has no sound for keys \(missing)") }
            // Per-key packs must really differ per key: A and L must not share one recording.
            if p.isPerKey, let a = p.pressBuffer(0), let l = p.pressBuffer(37), a === l { failed.append("\(p.id): A and L share a sound") }
            if p.isPerKey { failed += checkPerKeyMapping(p) }
        }
        // Classic packs: the fixed per-key tone must be stable for a key and differ between keys.
        let tones = [0, 37, 49].map { c in (0..<20).map { _ in keyPitch(c, perKey: false) } }
        if tones.contains(where: { ($0.max()! - $0.min()!) > 0.013 }) { failed.append("per-key tone is not stable") }
        if Set(tones.map { Int(($0.reduce(0, +) / 20) * 1000) }).count < 3 { failed.append("keys do not get different tones") }
        if !failed.isEmpty { print("selftest FAILED: " + failed.joined(separator: "; ")); exit(1) }

        // "hello world" + Enter, shift, Backspace, played through every pack.
        let seq = [4, 14, 37, 37, 31, 49, 13, 31, 15, 37, 2, 36, 56, 51]
        var t = 0.3
        for p in packs {
            for code in seq {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) { [self] in current = p; playKey(code, down: true) }
                DispatchQueue.main.asyncAfter(deadline: .now() + t + 0.05) { [self] in current = p; playKey(code, down: false) }
                t += 0.03
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + t + 0.5) { print("selftest done"); NSApp.terminate(nil) }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
