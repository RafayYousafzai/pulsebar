# PulseBar

An ultra-lightweight, native macOS menu bar per-app audio controller, output router, and Now Playing bar—built in **Swift 6**, **AppKit + SwiftUI**, and Apple's native **CoreAudio Process Tap API (`CATapDescription`)** with **zero virtual audio drivers**.

---

## Why PulseBar?

Most macOS volume mixers install a virtual HAL audio driver that hijacks your system default output device—breaking Mac hardware volume keys, causing crackling or Bluetooth/AirPods profile glitches, and leaving apps stuck muted if the mixer crashes.

**PulseBar takes a different approach:**

- **Zero Virtual Drivers**: Uses macOS's native `AudioHardwareCreateProcessTap` (`CATapDescription`). Your System Default output stays untouched, and Mac hardware volume keys, Touch Bar, and AirPods stem controls work 100% natively.
- **Zero-Overhead Pass-Through**: Apps at `100%` volume on System Default use **0 active taps** and add **0 samples of latency**.
- **Crash-Proof Unmuting**: Active taps use `CATapMutedWhenTapped`, so `coreaudiod` immediately restores direct hardware audio if PulseBar quits—even on force-quit.
- **Real macOS Liquid Glass UI**: Floating borderless `NSPanel` backed by `NSGlassEffectView` (`26pt` continuous corners, concentric frosted cards, 120 Hz zero-lag pill sliders).
- **Per-App Volume, Mute & Output Routing**: Adjust any app from `0–100%`, one-click mute/unmute, or route individual apps to different output devices (e.g., Music on MacBook Speakers while calls stay on AirPods).
- **Smart Helper Grouping**: Automatically merges browser and Electron audio helper processes (`Google Chrome Helper`, `com.apple.WebKit.GPU`, `Spotify Helper`) into clean single app rows with native icons.
- **Now Playing Controls**: Auto-hiding footer bar with Play/Pause/Next/Previous for Apple Music, Spotify, browsers, and media players.
- **Persistent Preferences & Launch at Login**: Remembers per-app volume, mute state, custom output device, and menu bar icon style across restarts.

---

## Requirements

- **macOS 15.0+** (native **Liquid Glass** UI on **macOS 26.0+**)
- **Xcode / Swift 6.0+** (for building from source)

---

## Build & Install

```bash
git clone https://github.com/RafayYousafzai/pulsebar.git
cd pulsebar
chmod +x Scripts/build_app.sh
./Scripts/build_app.sh
```

Copy the signed `.app` bundle into `/Applications` and launch it:

```bash
cp -R build/PulseBar.app /Applications/PulseBar.app
open /Applications/PulseBar.app
```

> **First-Time Permission:** The first time you lower an app's volume or route its output, macOS will show a one-time *"Allow PulseBar to capture system audio?"* prompt (`NSAudioCaptureUsageDescription`). Click **Allow** once—no Microphone or Screen Recording permission is required.

---

## Usage Tips

- **Left-click** the menu bar icon to open/close the Liquid Glass panel.
- **Right-click** the menu bar icon for quick actions (**Mute System Output**, **Reset All App Volumes**, **Menu Bar Icon** style switcher, **Quit**).
- **Double-click** any app volume slider to snap it back to `100%`.
- **Click an app's icon or speaker button** to toggle mute instantly.
- **Click the route pill** on an app row to send that app's audio to a specific output device.
- **Press `Esc`** or click anywhere outside the panel to dismiss it.
- Enable **Launch at Login** from the gear menu at the bottom right of the panel.

---

## Architecture

```text
Sources/
├── PulseBar/
│   └── PulseBarApp.swift               # @main NSApplication entry & lifecycle
└── PulseBarCore/
    ├── App/
    │   └── StatusBarController.swift   # NSStatusItem, Liquid Glass NSPanel, icon styles
    ├── Audio/
    │   ├── AudioDeviceManager.swift    # Hardware output enumeration & 'vmvc' master volume
    │   ├── AudioMixerEngine.swift      # Central @Observable coordinator & tap lifecycle
    │   ├── CoreAudioHelpers.swift      # Typed CoreAudio property & listener wrappers
    │   ├── DSPBufferProcessor.swift    # Lock-free real-time gain ramp, resampling & metering
    │   ├── ProcessResolver.swift       # Helper PID -> parent .app grouping
    │   └── ProcessTapController.swift  # CATapDescription + private clock-locked aggregate device
    ├── Media/
    │   └── NowPlayingController.swift  # DistributedNotificationCenter + active-app media controls
    ├── Storage/
    │   └── PreferencesStore.swift      # UserDefaults persistence & SMAppService Launch at Login
    └── UI/
        ├── AppAudioRowView.swift
        ├── MasterVolumeSection.swift
        ├── NowPlayingBarView.swift
        ├── PopoverRootView.swift
        └── SmoothVolumeSlider.swift
```

---

## Running Tests

```bash
swift test
```

The test suite covers:
- **`DSPBufferProcessorTests`**: Perceptual volume taper, interleaved/planar stereo, mono Bluetooth downmix, multi-channel safety, click-free gain ramping, and mismatched frame-count resampling.
- **`ProcessResolverTests`**: Nested browser/Electron helper `.app` bundle resolution and system daemon filtering.
- **`PreferencesStoreTests`**: Per-app preference serialization, pruning, and reset behavior.

---

## License

MIT
