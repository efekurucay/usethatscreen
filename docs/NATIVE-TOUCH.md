# Experimental native touch on macOS

An opt-in build of the Mac app that gives apps real multi-touch from the tablet instead of simulated
mouse events. The default build does not contain it, needs none of this and still runs on macOS 14.

It needs macOS 27.3 or later on Apple silicon, and Xcode 26 to build.

## How it works

macOS 27.3 keeps a virtual touch screen for every display and lets a Screen Sharing viewer send touches
to it. The app connects to this Mac's own Screen Sharing at `127.0.0.1:5900` and sends the tablet's
fingers there. It disables continuous screen updates after the initial picture; video still goes through the normal path. There is no
driver, no HID entitlement and no password.

The protocol comes from [Marionette](https://github.com/TuringSoftware/Marionette) (Apache-2.0). This is
not an Apple API for apps, so a macOS update can break it.

## Build

```sh
cd macos
NATIVE_TOUCH=1 ./scripts/bundle.sh   # build/Use That Screen Native Touch.app
```

`NativeTouch/fetch.sh` downloads the libraries into `NativeTouch/deps`, which git ignores:

| Library | Pinned to | License |
| --- | --- | --- |
| Marionette, 4 packages | commit `46c05fa` | Apache-2.0 |
| libsrtp | commit `448c27f` | BSD 3-Clause |
| BigInt, fetched by SwiftPM | commit `e07e00f` (5.7.0) | MIT |

[`marionette.patch`](../macos/NativeTouch/marionette.patch) holds our changes: no tests or SSH transport,
an option to receive no pictures, and touches on two displays at once. The app bundle carries the licenses.

Tests: `NATIVE_TOUCH=1 swift test --scratch-path .build-native-touch`, after running `fetch.sh`.

## Turn it on

Use only on a trusted network. Screen Sharing accepts connections from other computers
and stays on after you quit. Read the network risks and shutdown steps below first.

1. In **System Settings → General → Sharing**, turn on **Screen Sharing**. Open its **ⓘ** and turn on
   **Anyone may request permission to control screen**.
2. Quit the normal app, because a tablet takes one connection at a time. Open **Use That Screen Native
   Touch** and allow Screen Recording and Accessibility.
3. Turn on **Native Touch (Experimental)** in the menu. Confirm the network warning. The option starts off at each launch.
4. Start a stream. macOS asks whether to let **Use That Screen Touch** control the screen. Allow it.

The permission lasts while the app stays connected, through rotations and short reconnects. The app
disconnects one minute after the last stream, when native touch is turned off, and when it quits. macOS
then asks again next time. A declined request is not repeated until you choose **Ask Again for Native Touch**.

Without a connection, touch works as in the default build.

## What becomes reachable on the network

The app itself opens no port, and connects only to `127.0.0.1`. **Screen Sharing does open one, and it is
not limited to this Mac:**

- It listens on TCP port 5900 on every network interface, and announces itself on the local network
  (`_rfb._tcp`). Apple also [lists UDP 5900–5902](https://support.apple.com/103229) for it.
- With "Anyone may request permission", anybody who can reach the port can make the request dialog appear.
  They see and control the Mac only if someone at the Mac allows it.
- Accounts allowed under **Allow access for** can sign in with their password, without that dialog.
- It stays on after the app quits. The app never turns it on or off.

To reduce the risk:

- Allow only the request you caused by starting a stream. Decline any that comes at another time.
- Limit **Allow access for** to the users who need it, or to none.
- Do not use this on a public or shared network, and do not forward port 5900 on a router.

While connected, the app has the control over the Mac that any allowed Screen Sharing viewer has. The
connection also keeps the Mac awake.

## Turn it off

1. Turn off **Native Touch (Experimental)**, or quit the app. This ends the connection.
2. In **System Settings → General → Sharing**, turn off **Screen Sharing**, if you do not use it otherwise.
   Quitting the app does not do this.

To check, run `nc -z 127.0.0.1 5900 && echo "still on"`. It prints nothing when Screen Sharing is off.

## Known limits

- macOS ignores touches for about 2 s after the Mac's own mouse or trackpad moves. A gesture started then
  uses simulated input. Only one simulated gesture can control the pointer at a time.
  If another display starts a simulated gesture during a drag, lift its fingers and try again.
- Five fingers per display.
- The pointer is hidden on the tablet from a touch until the mouse, trackpad or pen moves it.
- With two devices, scrolling works on both at once. Gestures that macOS turns into mouse events, such as
  moving a window, follow the display touched first. Starting a window drag can block
  scrolling on another display. Simultaneous pinch-to-zoom worked on only one display
  in [two-device testing](https://github.com/efekurucay/usethatscreen/pull/36).
- Calculator window drags can jitter with native touch. Turn off native touch to use
  simulated input if this occurs. The cause is unconfirmed.
