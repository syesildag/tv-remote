# Salon Remote: design

A Mac app that controls an Android TV or Google TV with the Mac's keyboard and trackpad.

## Goals

- Native, small, no third-party code. Installed from a DMG. macOS 14 or later, Apple and Intel.
- Nothing to install or to change on the TV: no app, no developer options, no USB debugging.
- Useful at once: find the TV, enter its code, press keys. English and French.
- Never leaves a key pressed on the TV, and never leaves the Mac without its pointer.

Not goals: screen mirroring, sending files, voice, Apple TV, a mouse pointer in every app.

## Approaches

| Way | For | Against |
| --- | --- | --- |
| **Android TV Remote protocol, version 2 (chosen)** | Built into every Android TV; what Google's own phone remote uses; encrypted | Keys, text and links only, no mouse |
| ADB (debugging) | Can move a real pointer | Debugging has to stay on, which opens the TV to the network |
| Our own app on the TV | Anything is possible | One more thing to install, only for some TVs |

As the protocol has no mouse, the trackpad becomes arrow keys. Salon (1.1 or later) gets its own keys for the trackpad: F1 to F4 move the pointer 2 dp up, down, left or right, and F5 to F8 move it 16 dp. No TV remote has these keys, so Salon knows that a finger moves: it goes exactly that far, does not jump to a button nearby, and turns the way into calm single steps in its menus. (Arrow presses made the pointer erratic there: on a page full of buttons, the pointer jumped backward up to 34 times in one swipe; with the new keys, never.)

In TV Bro, whose pointer only knows the arrow keys, the distance of the finger becomes a number of short presses, because each press moves the pointer by the same distance. That is exact, whatever the network does. An arrow is held only at the edge, to scroll. (Measured on a Xiaomi TV: no press was lost at 240 a second, and a movement of 300 ended at 308; the first version, which held the arrow, ended at 100.) Everywhere else, every bit of the way is one step.

## Parts

| Part | Does |
| --- | --- |
| `RemoteCore` | Messages (`Wire`, `Messages`), certificate (`Identity`), encrypted connection (`Link`), pairing (`Pairing`), staying connected (`Session`), finding TVs (`Discovery`), fingers to arrows (`Swipe`) |
| `RemoteUI` | The panel, keys (`Keyboard`, `Presser`), trackpad (`Pad`), screens |
| `SalonRemote` | Starts the app |
| `FakeTV`, `fake-tv` | A simulated TV for the tests and for trying the app |
| `panel-shots` | Draws the screens into pictures |

## Decisions

- **Security.** The Mac makes its own key and certificate at the first start and keeps them in `~/Library/Application Support/Salon Remote`, readable by the user only. The fingerprint of the TV's certificate is saved while pairing, and the app talks to no other. The code on the TV proves that nobody stands in between.
- **Short and long presses.** Arrows and volume act at once and repeat while held. OK, Back, Home and Menu have another meaning when held, so a short press is sent only when the key is let go. The app remembers what each key of the Mac meant when it was pressed, and lets go of exactly that, whatever modifier or text box came in between. When typing starts or ends, or ⌘ goes down (macOS then hides when other keys are let go), everything is let go.
- **The panel** floats, takes the keyboard without bringing the app to the front, and lets go of every key when it loses the keyboard.
- **The whole trackpad.** Two fingers over the touchpad need no mode. A click hides the pointer and gives all movements to the TV, until ⌘ is pressed, another window takes the keyboard, the touchpad is no longer shown, the connection fails, or the panel closes. The model decides this, not the view: without a connection and a visible touchpad the pointer cannot be taken. When the connection fails for less than 5 seconds, the TV gets the trackpad back by itself, unless the user has pressed ⌘, gone elsewhere or chosen "Try again" in the meantime. The app that was open is remembered over the same gap, so that Salon does not get arrows until the TV tells again which app is open.
- **Text.** The protocol inserts text where the cursor is on the TV and does not report what is there, so the app has its own box and sends a whole text with Return. Each field that opens on the TV gives the box the keyboard. After Esc the field is forgotten, and the TV's repeated messages about it are ignored until the next key.
- **Links and apps.** Only `com.`, `org.` and `net.` names with three parts or more count as packages by themselves. Others look like web addresses (`fr.wikipedia.org`, `tv.apple.com`) and need `app:` in front.
- **Reconnecting.** The TV sends a sign of life every 5 seconds, but only while it hears nothing from us. (Measured on a Xiaomi TV: 6 pings in 32 quiet seconds, none in 32 seconds with keys. The app first took that for a TV that is gone, and hung up after 16 seconds of swiping.) So the app connects again 16 seconds after the last message in either direction; while it sends, TCP notices a TV that no longer confirms. (A TV whose remote service hangs, but whose network still confirms, is only noticed 16 seconds after the last key.) The app cannot ask the TV by itself: the TV answers our ping with an error and hangs up. It connects first at the known address, then at the one that the TV's name now has. The error stays on the screen until the TV answers. When the Mac wakes up, the app connects again at once.
