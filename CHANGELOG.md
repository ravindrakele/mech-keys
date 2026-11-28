# Changelog

## v1.1.0

- Every key has its own sound. Six new per-key switches recorded key by key: Cherry MX Blue, Brown, Black and Red, Topre Purple Hybrid and EG Oreo. Each key plays its own press and release recording, 104 keys per switch.
- Cherry MX Blue, Brown, Black and Topre are now per-key only (the old one-sound-per-row versions are gone). If you had picked one, MechKeys switches you to its per-key version.
- The 9 classic switches now give every key its own fixed tone, the way keys at different spots on a real keyboard sound slightly different.
- MechKeys reads the Mechvibes sound pack format (config.json with per-key timings), the base for loading community packs next.
- Mac sounds now decode with the same engine as Windows and Linux, so timing is identical everywhere.
- Mac: fixed the app looking ready but staying silent when Input Monitoring was not allowed. macOS starts the keyboard listener without permission and then sends it nothing, and it may refuse to show its own prompt. MechKeys now checks the real permission, explains how to turn it on, opens the right settings page, and starts within 2 seconds of being allowed.

## v1.0.0

First release.

- Real mechanical keyboard sounds on every key press and release.
- 13 recorded switches: Cherry MX Blue, Brown and Black, NovelKeys Cream, Holy Panda, Gateron Black Ink and Red Ink, Kailh Box Navy, Turquoise Tealios, Alpaca, SKCM Blue Alps, Topre and IBM Buckling Spring.
- Separate sounds per keyboard row, plus Space, Enter and Backspace.
- Natural variation in pitch and volume, and stereo position by key.
- Controls for sound on/off, release sound, volume, switch and start at login on every platform.
- macOS: menu bar app for Apple Silicon and Intel, macOS 13 Ventura or later.
- Windows: single-file system tray app for Windows 10 and 11, x64 and ARM.
- Linux: single-file command-line app for x64 and ARM, works on X11, Wayland and the console.
