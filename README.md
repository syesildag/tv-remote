# Salon Remote

Control an Android TV or Google TV from your Mac, with the keyboard and the trackpad.

![The touchpad, the arrow keys and the keyboard help](docs/screens.png)

- Uses the remote control service that is already in the TV. No app on the TV, no developer options.
- A small panel that stays on top. Open it from the menu bar or with ⌃⌥R.
- Native Swift, a download of about 1 MB, no third-party code, no accounts, no tracking. It talks only to your TV.
- English and French, with a user guide in the **…** menu.

## Install

1. Download `salon-remote-1.2.1.dmg` from the [releases](../../releases), open it, and drag **Salon Remote** to **Applications**.
2. Open it. macOS will refuse the first time, because the app is not registered with Apple (that needs a paid account).
   Go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.
3. Allow access to the **local network** when macOS asks. Without it the app cannot reach the TV.
4. Choose your TV and enter the code that it shows.

It needs macOS 14 or later, on an Apple or Intel Mac.

## Keys

| Key | On the TV |
| --- | --- |
| Arrows | Move. Hold to go on moving |
| Return | OK. Hold for a long press |
| Esc or ⌫ | Back |
| Space | Play or pause |
| J, L | Rewind, forward |
| +, −, M | Louder, quieter, sound off |
| H, O, S | Start screen, menu, settings |
| T | Type a text. Return sends it, once more starts the search on the TV. Esc leaves the box |
| ⌘V | Opens the copied link on the TV |
| P | Gives the trackpad to the TV, or takes it back |
| ⌘P | Turns the TV on or off |

When you select a text field on the TV, the box in the panel is ready for typing by itself.

The shortcuts in the panel open web pages or apps. For an app, write `app:` and the name of its package, such as `app:fr.salon.tv`.

## Trackpad

- **Two fingers** over the touchpad move the selection on the TV.
- **A click** on the touchpad gives the whole trackpad to the TV: slide to move, click for OK, right-click for Back. Press **⌘** to get the pointer back.
- Up and down feel the wrong way round with two fingers? Choose **Reverse up and down with two fingers** in the **…** menu.

The remote control service of Android TV knows keys, not a mouse, so movements become arrow keys. In browsers with their own pointer, such as [Salon](https://github.com/syesildag/tv-browser) and TV Bro, you steer that pointer: it goes as far as your finger does. Keep pushing at the edge to scroll.

**Salon has to be version 1.1 or later.** With Salon 1.0 the trackpad does nothing; the arrow keys still work.

## Limits

- Some apps have a keyboard of their own on the TV and do not accept text from a remote. Use the arrows there.
- Turning the TV *on* works only if it stays connected to the network while asleep.
- If the app cannot find the TV, enter its IP address (IPv4 or IPv6). You find it in the network settings of the TV.

## Build

Needs only Apple's command line tools (`xcode-select --install`), not Xcode.

```sh
tools/build.sh         # the app and the DMG, in dist/
tools/test.sh          # all tests, against a simulated TV
swift run fake-tv      # a simulated TV to try the app with
```

With a Developer ID certificate, `SIGN_AS="Developer ID Application: …" tools/build.sh` signs the app with it.

How it works and why: [docs/design.md](docs/design.md).

## Licence

[MIT](LICENSE). Android TV and Google TV are trademarks of Google. This project has nothing to do with Google.
