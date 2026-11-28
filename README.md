<p align="center">
  <img src="Assets/icon.png" width="128" alt="MechKeys icon">
</p>

<h1 align="center">MechKeys</h1>

<p align="center"><b>Real mechanical keyboard sounds for macOS, Windows and Linux.<br>One small file, about 2 MB, with every sound built in.</b></p>

MechKeys plays recordings of real mechanical switches when you press and release keys. Your laptop keyboard starts sounding like a Cherry MX Blue, a Holy Panda or an IBM Model M.

|               | Download size | What you get                          |
|---------------|---------------|---------------------------------------|
| macOS         | ~2 MB         | Menu bar app, Apple Silicon + Intel   |
| Windows       | ~1.5 MB       | Single `.exe`, system tray app        |
| Linux         | ~1.4 MB       | Single binary, runs on X11 and Wayland |

## Features

- **Real recordings, not synthesized clicks.** 15 switches recorded on real keyboards.
- **Every key sounds like itself.** Six switches are recorded key by key: all 104 keys have their own press and release. The other 9 have a sound per keyboard row plus Space, Enter and Backspace, and each key gets its own fixed tone.
- **Never the same click twice.** Small random changes in pitch and volume, and keys on the left sound slightly left.
- **Feels right.** Holding a key clicks once, like a real switch. Modifier keys click too.
- **Tiny and native.** No Electron, no installer, no runtime to install. All sounds are preloaded, so there is no delay.

### Switches included

**Every key recorded:** Cherry MX Blue · Cherry MX Brown · Cherry MX Black · Cherry MX Red · Topre Purple Hybrid · EG Oreo

**Classic:** NovelKeys Cream · Holy Panda · Gateron Black Ink · Gateron Red Ink · Kailh Box Navy · Turquoise Tealios · Alpaca · SKCM Blue Alps · IBM Buckling Spring

## Install

Download from the [latest release](../../releases/latest).

### macOS (13 Ventura or later)

1. Download `MechKeys-x.y.z-macos.dmg`, open it and drag **MechKeys** into **Applications**.
2. The app is not notarized by Apple, so macOS will say it cannot verify the developer. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. Or run once in Terminal:
   ```sh
   xattr -dr com.apple.quarantine /Applications/MechKeys.app
   ```
3. Allow **Input Monitoring** when asked (System Settings → Privacy & Security → Input Monitoring). The menu bar icon has a shortcut to this page. Sounds start a couple of seconds after you allow it.

Use the keyboard icon in the menu bar to pick a switch, change volume, or turn on Launch at Login.

### Windows (10 and 11, x64 or ARM)

1. Download `MechKeys-x.y.z-windows-x64.exe` (or `-arm64.exe` for Windows on ARM) and run it. There is nothing to install.
2. Windows SmartScreen may warn that the app is unrecognized, because it is not code-signed. Click **More info → Run anyway**.
3. MechKeys lives in the system tray (click the `^` arrow near the clock if you don't see it). Click the icon to pick a switch, change volume, or turn on **Start with Windows**.

Keys typed into a window running as administrator are silent unless MechKeys also runs as administrator. This is a Windows security rule.

### Linux (x64 or ARM, glibc 2.28+)

```sh
chmod +x MechKeys-x.y.z-linux-x64
sudo usermod -aG input $USER     # once, so MechKeys can read the keyboard; then log out and back in
./MechKeys-x.y.z-linux-x64 --switch mxblue --volume 60
```

```
mechkeys --list              list switches
mechkeys --no-release        only play the key-down sound
mechkeys --autostart         start at login with the current options (XDG autostart)
mechkeys --no-autostart      stop starting at login
```

MechKeys reads keyboards from `/dev/input`, so it works the same on X11, Wayland and the console, and picks up keyboards you plug in later. Sound goes through PulseAudio or PipeWire, with ALSA as a fallback.

## Privacy

MechKeys needs keyboard access only to know *that* a key went down or up. It never records what you type:

- It reads only the key position code (to pick the right sound). It never turns keys into text, logs them or keeps a history.
- It has no network code at all. Nothing leaves your computer.
- The only thing saved is your settings (switch, volume, on/off).
- On macOS, password fields are hidden from all apps, so they stay silent.

The code is small enough to check yourself: [`macos/main.swift`](macos/main.swift), [`windows/main.c`](windows/main.c), [`linux/main.c`](linux/main.c) and the shared [`core/mechkeys.c`](core/mechkeys.c).

## Build from source

```
macos/      Swift menu bar app (AVAudioEngine)
windows/    Win32 tray app
linux/      evdev command-line app
core/       shared C engine for Windows and Linux (miniaudio)
Sounds/     switch recordings, one folder per switch
```

**macOS** (needs Xcode Command Line Tools: `xcode-select --install`):

```sh
macos/build.sh --install                              # builds and copies to ~/Applications
build/MechKeys.app/Contents/MacOS/MechKeys --selftest
```

Each local rebuild changes the app's signature, so macOS asks for Input Monitoring again. Remove the old MechKeys entry from the list and allow the new one.

**Windows and Linux** are cross-compiled from macOS or Linux with [Zig](https://ziglang.org/download/):

```sh
scripts/build-native.sh            # all four binaries into build/native/
scripts/build-native.sh linux      # or just one OS
```

## Add your own switch sounds

**Per-key packs** use the [Mechvibes](https://mechvibes.com) V2 format: a folder with `config.json` and one audio file, where `definitions` maps each key (`KeyA`, `Space`, `ShiftLeft`, ...) to `{"timing": [[press_start_ms, press_end_ms], [release_start_ms, release_end_ms]]}`. To shrink a Mechvibes pack to just the sounds it uses:

```sh
python3 -I scripts/import_mechvibes.py path/to/mechvibes-pack Sounds/my-pack "My Pack" "Author"
```

**Classic packs** are a folder in `Sounds/` like this:

```
myswitch/
  name.txt              display name
  press/GENERIC_R0.mp3  number row ... GENERIC_R4.mp3 bottom row
  press/SPACE.mp3       optional, also ENTER.mp3 and BACKSPACE.mp3
  release/GENERIC.mp3   optional, also SPACE.mp3, ENTER.mp3, BACKSPACE.mp3
```

Missing special keys fall back to the generic sound for that row.

## Releasing

1. Add the new version at the top of `CHANGELOG.md`.
2. Tag and push: `git tag v1.1.0 && git push origin v1.1.0`.
3. GitHub Actions builds all platforms, runs the self-test on real macOS, Windows (x64 and ARM) and Linux (x64 and ARM) machines, and publishes the release with `SHA256SUMS.txt`.

## Credits

- Classic switch recordings from [kbsim](https://github.com/tplai/kbsim) by Thomas Lai, MIT ([`Sounds/LICENSE-kbsim.txt`](Sounds/LICENSE-kbsim.txt)).
- Per-key switch recordings converted from the built-in packs of [Mechvibes](https://github.com/hainguyents13/mechvibes) by Hai Nguyen, MIT ([`Sounds/LICENSE-mechvibes.txt`](Sounds/LICENSE-mechvibes.txt)).
- Audio on Windows and Linux by [miniaudio](https://github.com/mackron/miniaudio) by David Reid, public domain or MIT-0 ([`third_party/miniaudio/LICENSE`](third_party/miniaudio/LICENSE)).

## License

[MIT](LICENSE)
