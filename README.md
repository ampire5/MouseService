# MouseService

One owner of the mouse for the Mac. Apps connect to it instead of each driving the mouse themselves. The Logitech MX
Master 4 is handled over HID++ through [LogiHIDPP](https://github.com/ampire5/LogiHIDPP).

## Set up a trackball

Connect a Kensington Expert Mouse Pro TB900 EQ via its 2.4 GHz receiver. In **Settings → Kensington TB900**, enable controls, adjust ball travel and set the number of pulses per ring step. Save a preset before tuning a different app. [Device setup](#kensington-expert-mouse-pro-tb900-eq)

![A TB900 profile translates ring pulses into discrete viewer steps](docs/images/guide.svg)

[Roadmap](ROADMAP.md)

## What it does

- **The Logitech mouse for apps.** A menu-bar launchd agent owns the mouse. Apps are clients over a versioned XPC
  contract (`MouseClient`, `MouseContract`).
  - The app in front gets the buttons it diverts or watches, the thumb wheel and the haptics.
  - The wheel ratchets everywhere by default. The window under the pointer can ask for another mode (free spin or
    ratchet) and Precision Scroll, in the areas its app declares; outside them the wheel goes back to the global
    mode. The global mode is a setting, and the SmartShift button changes it where no app does.
  - A client that crashes releases everything at once. A service that crashes is restarted by launchd, and the
    clients come back.
  - The mouse's own settings (haptic strength, panel force) live in the service's Settings.
  - Open the MouseService menu to see the MX Master 4's battery percentage and charging status over Logi Bolt.
  - Design: `docs/superpowers/specs/2026-10-27-core-service-design.md`.
- **The side buttons as a trackpad.**
  - A click of back or forward is a page swipe. Apps connected to MouseService receive the side-button click so they
    can use their own button bindings.
  - Hold the gesture button (Back by default) and drag sideways between Spaces, up to Mission Control, or down to
    App Exposé.
- **Pointer and wheel per device**, in `~/.config/mouseservice/config.yaml` (a device named once, its app rules nested;
  an old `devices.json` or LinearMouse's file is migrated into it at the first start): pointer speed and acceleration,
  a reversed wheel, scrolls dropped under a modifier. Design: `docs/superpowers/specs/2026-10-27-pointer-wheel-design.md`
  and `2026-10-28-yaml-config-design.md`.

## Application input contract

Applications link `MouseContract` for logical control roles, semantic haptics, and input policy types;
`MouseClient` supplies the live connection and device adapters. Existing named pointing commands use the
process-specific local command port. Applications execute those commands against their own window and document state.

Contract 1.4 also sends a calibration snapshot on connection and when profiles change. The direct Game Controller
capture remains in the client process, so high-rate motion does not go through XPC. The client matches sources,
applies the calibrated transfer curve and provides relative travel. The application owns timeline rounding, focus,
and presentation. Old clients and settings continue to work.

Native scrolls keep their original deltas, timestamp, phases and flags. Opt-in step metadata specifies the
number of reports for discrete navigation; the receiving surface decides whether to use that policy or
ordinary AppKit scrolling. `ViewingControlClient` and `EditingControllerInput` adapt legacy external controller
inputs to semantic actions, including hold cancellation, without exposing physical button codes to applications.

Needs macOS 26 and the Accessibility permission (for the gestures and the scroll rules).

## Install with Homebrew

```sh
brew install --cask ampire5/tap/mouseservice
open /Applications/MouseService.app
```

The first launch registers the service for your login account; it starts automatically at login and restarts after a
crash. Allow **MouseService** in **System Settings → Privacy & Security → Accessibility** for gestures and scroll
rules. Do not run it with `sudo`. If you previously installed a build in `~/Applications`, quit it and remove that
old app first; opening the Homebrew copy registers the new location.

The app is signed ad hoc, without an Apple Developer ID. The cask removes its quarantine flag. After an upgrade,
macOS may require you to remove and re-add MouseService in Accessibility.

```sh
brew update
brew upgrade --cask mouseservice
open /Applications/MouseService.app  # restart the agent with the upgraded app
```

### Device layouts

Select a control on the Kensington TB900 outline to edit its press and hold actions or wheel mode
in the current profile. Hover to see its assignment. In Combinations, select both a button and a wheel.
On the MX Master 4 page, the outline edits the existing side-button gestures, SmartShift mode and
haptic settings. The Ulanzi D100H page identifies the controls owned by a connected app.
For any selected mouse, expand Pointer and wheel layout in Pointer & Scrolling to open its tracking
or scrolling settings for the selected application.

### Kensington Expert Mouse Pro TB900 EQ

Connect a single 2.4 GHz receiver (047d:823c) with the factory button assignments. In **Settings → Kensington
TB900**, turn on **Enable TB900 controls**. The feature starts off so existing mappings stay in effect during
an upgrade. Allow Accessibility and, if requested by macOS, Input Monitoring. Bluetooth and wired identities
have not been verified. No hardware DPI, polling rate or firmware commands are sent.

- **Ball** keeps the standard pointer rules until Trackball Adaptive is enabled. The sensitivity control expands
  travel near 1× and adjusts the software resolution around 400 at 1×. Fine control and maximum gain set the ends of the
  acceleration curve. Precision start uses a cubic curve to flatten slow movement while
  retaining the same high-speed tangent. Each stepper adjusts the shown value by 0.01.
  Hold the upper right button and roll the ball for Spaces, Mission Control or App Exposé.
  A short press goes back. Upper left remains middle click.
- **Gesture sensitivity** starts at 1× and ramps to the selected gain (4× by default) over the next
  two threshold lengths. The threshold sets the distance to start a swipe. The axis stays locked until
  release, including across a change of active application. **Presets** stores named copies of ball, gesture, button and wheel controls.
  The initial base profile is saved as Starting settings. Built-in defaults use Smooth glide. System acceleration uses Pointer & Scrolling. Loading a preset affects only the selected application or base profile.
- **Buttons** assigns presses and holds to eight controls. Keep a primary click available. A long-press binding
  delays an ordinary press until release and replaces native dragging. Record two shortcuts per profile in
  the shortcut fields. Escape cancels recording and Delete clears it.
- **Wheels** edits the ring, modified ring (zoom by default), left roller and right roller separately.
  Positive and negative follow the delivered scroll direction after the Pointer & Scrolling rules.
  Higher pulses per step values slow the control. Native keeps system acceleration. Discrete and Precision
  count delivered events by direction, one per measured HID unit on this receiver. Precision outputs one line.
  Pixel and Smooth generate pixel scrolls. Actions assigns a separate action to each direction.
- **Profile → Add App** starts with live inheritance from All applications. Each press, hold,
  wheel, wheel combination, ball curve and gesture group can be pinned or relinked separately.
  Older standalone app profiles start pinned. Record a key or chord directly next to any action.
  **Combinations** pairs a held button with the ring or either roller. Once the wheel is used,
  releasing the button suppresses both click and hold actions. Adding a combination to a native
  mouse button replaces dragging with a click on release.
- Application profiles in settings can supply named commands alongside keystrokes. The service
  sends discrete commands to the foreground process through its pointing port. Motion commands
  identify the device so the app can capture movement directly. The service stores no list of
  applications or application commands. Include the TB900 settings when backing up profiles.
- Move the ball steadily for a second to check the last measured report rate. A low reading can also indicate
  intermittent movement. Use the physical Hz selector to change it.

See [TB900 measurements and probe](docs/tb900.md). The app filters shortcut events by the receiver's
auxiliary sender. Custom media bindings use temporary F15–F17 mappings on that service, preserving unrelated
mappings. A conflict leaves the media keys in their native mode. Quit normally to restore those settings.
If the service exits unexpectedly, reconnect the receiver to clear temporary HID mappings.

### Settings

While Settings is open, find it in the Dock, the Window menu or **Show Settings Here** in the status menu.
Closing the window returns MouseService to menu-bar-only operation.

Open **Settings… → Pointer & Scrolling** from the MouseService menu. Choose a mouse to adjust its pointer profile,
speed, scroll reversal and the modifier keys that suppress scrolling. Settings are saved automatically. Trackpad rules
can be edited in `config.yaml`. A disconnected mouse appears in the picker when its saved entry has `category: mouse`.
Settings adds this field when you edit a connected mouse.

| Profile | Pointer response |
| --- | --- |
| **macOS** | Native curve with the existing acceleration slider and optional disable switch. |
| **Linear** | Constant gain at any movement speed. |
| **Windows EPP–style** | An approximation of Enhance Pointer Precision with lower gain for small movements and an earlier rise for fast movements. |
| **libinput Adaptive–style** | An approximation of the Linux adaptive profile with more deceleration at low speeds and a gradual rise in gain. |

Speed adjusts sensitivity in all four profiles. The Windows and libinput profiles use the macOS HID velocity
estimator, so their feel depends on mouse DPI and report rate.

**MX Master 4** lets you control page swipes on click and system gestures on drag separately. Choose Back or
Forward as the gesture button and adjust the travel threshold. **Gesture Test** shows captured button events and
whether MouseService posted a gesture. Accessibility permission is required for gestures and scroll rules.

Under **Pointer & Scrolling → Application Rules**, choose an app for the selected mouse to edit its overrides. The
pointer and scrolling controls show inherited settings and let you remove individual overrides.

**Import & Export** transfers device rules and service preferences in one JSON file. Each import validates the
whole file before making changes and saves the previous configuration and preferences beside `config.yaml` as
`config.yaml.before-import-<unique-id>.json`. The first UI edit also saves the original YAML as `config.yaml.before-ui`.
YAML formatting and comments may be normalized; device values, application rules and unknown fields are preserved.

### Default sensitivity

All mice start with pointer **speed 0.125** (0–1 scale) and **acceleration 0.225** (0–40 scale). Trackpads retain their
system settings. Device and app entries in `~/.config/mouseservice/config.yaml` override these values; existing
explicit settings are preserved. Scroll direction and modifier rules remain configurable separately.

For example, use **Advanced → Edit Device Rules…** in the menu and add your device ID. Hover over the selected
mouse in **Pointer & Scrolling** to see its ID:

```yaml
devices:
  Example mouse:
    id: 1234:5678
    category: mouse
    speed: 0.2
    pointer-profile: windows-epp
    apps:
      com.example.Editor:
        pointer-profile: linear
```

Use `macos`, `linear`, `windows-epp` or `libinput-adaptive` for `pointer-profile`. The numeric
`acceleration` and `disable-acceleration` settings apply to the macOS profile.

### Uninstall

```sh
brew uninstall --cask mouseservice
# To also remove saved preferences and device rules:
# brew uninstall --cask --zap mouseservice
```

Homebrew stops and unregisters the agent when removing the app. Normal uninstall keeps your settings.

## Build from source

```sh
swift test
scripts/make-app.sh --install    # ~/Applications/MouseService.app, then ~/Library/LaunchAgents/local.mouseservice.plist
```

Opening the app by hand writes and loads the LaunchAgent, then quits. From then on launchd runs it.

## A client

```swift
import MouseClient
import MouseContract

let mouse = MouseClient()                       // bundle ID from the app
mouse.onButton = { cid, pressed, time in … }    // HID++ control IDs, ProcessInfo.systemUptime
mouse.onSwipe = { phase, time in … }             // .began, .ended, or .cancelled
mouse.want(Want(divert: [0xC3]))                // the whole wish, sent again after every reconnect
mouse.start()
```

`swift run mouse-client-probe divert 0xC3` is a test client that prints every event with its latency.
Set `onSwipe` before connecting. `receivesSwipeLifecycle` indicates that the service agreed to deliver swipe phases
over XPC, so a client can ignore the legacy `local.mouseservice.swipeBegan` notification while it is connected.

### Ulanzi D100H

See the [D100H integration and troubleshooting guide](docs/ulanzi-d100h.md) for the FrameScrub controls,
the sleep and reconnect checks, and the boundary between HID capture and Bluetooth setup.

`MouseClient.setD100HDetentsMuted(true)` temporarily disables the dial's physical detents while the client
is in front. Pass `false` when the player window loses focus within the app or when mute is no longer wanted.
MouseService also releases the override when the client leaves the foreground or disconnects. It records the
exact previous setting before writing, checks the device's reply, and retries recovery on reconnect if the
process or device disappeared during the override. This request acts independently of Logitech ownership.

To exercise the request with an updated MouseService agent, run `swift run mouse-client-probe --mute-d100h-detents`.
The probe window requests quiet while focused. Switch to another app or close the window to restore the dial's
setting. macOS may ask for Bluetooth permission for MouseService.

In a build signed with a certificate, choose **Enable D100H Auto-Start…** from the MouseService
menu and approve the background item in System Settings. If the manual reader is already running,
leave the player and stop that reader in its Terminal window. The per-user agent starts the
system daemon on demand. The daemon accepts requests only from MouseService signed by the
same certificate and running as the active console user. It releases the dial when that agent
goes away.

Give the installed reader Input Monitoring permission in **System Settings → Privacy & Security →
Input Monitoring**. Add `~/Applications/MouseService.app/Contents/Helpers/d100h-hid` to the list.
If the daemon was already running when you granted access, restart it once with
`sudo launchctl kickstart -k system/local.mouseservice.d100h`. The reader never opens other devices.

For an ad hoc build or while system approval is pending, start the bundled reader in the same
login session as MouseService:

```sh
sudo ~/Applications/MouseService.app/Contents/Helpers/d100h-hid --service
```

The reader captures just the D100H when a foreground client requests input. After exclusive capture,
MouseService saves both pressed-turn assignments and verifies the two replacements before forwarding input.
Leaving the profile cancels held gestures immediately. MouseService then restores and verifies the saved
assignments before telling the reader to release the device. If verification times out, MouseService
releases the capture and retains the original values in its recovery file for the next connection.
The reader needs administrator privileges because macOS requires them to seize this HID device.
Bluetooth permission belongs to MouseService. The manual reader has to be restarted if the agent exits.

To see the delivered events with a local build, keep the managed reader running and focus
`swift run mouse-client-probe --d100h-input` in a separate terminal.

## Private interfaces

Dock swipes use CoreGraphics event fields on macOS 26. On macOS 27, they use IOKit's `IOHIDEventCreate` and
SkyLight's `SLEventSetIOHIDEvent`. The device rules use
`IOHIDEventSystemClientCreate`, `CGEventCopyIOHIDEvent` and `IOHIDEventGetSenderID`. All are checked on macOS 27.0.1;
without them that part is off and the menu says so.

## License

GPL-3.0 (LICENSE).
