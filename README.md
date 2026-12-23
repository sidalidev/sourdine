# Sourdine

**My privacy is my privacy.**

See who listens to your Mac's microphone, who turns on its camera and who takes pictures of its screen. Then decide: your voice, silence or a murmur for the microphone; allow or block for the camera and the screen.

![An app without a signature tries to listen](docs/alert.png)

## What it does

- **Tells you at once.** The moment a new app reaches for the microphone, a small window says which one, who signed it and who opened it. Until you choose, it hears nothing.
- **Cuts only that one.** Mute an app and it hears silence, while your call goes on in another.
- **Jams it if you prefer.** The app hears a murmur made from nothing. It thinks the microphone works, and learns nothing.
- **Watches the camera and the screen too.** The moment an app turns the camera on or takes pictures of your screen, you see which one. Allow it, or block it: Sourdine quits it now and every time it tries again, and macOS asks you before giving it the camera or the screen again.
- **Comes back if something stops it.** A small keeper starts Sourdine with your session and brings it back within seconds. Sourdine then tells you who stopped it.
- **Helps you investigate.** Where the program lives, its signature, who opened it, whether it starts by itself and which servers it is connected to right now. One click copies the report.
- **Remembers.** Your choices, and who listened or watched these last 30 days. Names and times, never sound or pictures.

![An unsigned program turns the camera on](docs/camera.png)

![The panel, with apps listening, the camera on and a screen recording](docs/panel.png)

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/sidalidev/sourdine/main/get.sh | sh
```

The installer checks the release signature before installing into /Applications (or ~/Applications). Sourdine then keeps itself up to date: see [SECURITY.md](SECURITY.md).

Sourdine needs macOS 14.4 or later, on Apple silicon or Intel.

## How it works

macOS tells Sourdine when a program opens a microphone, a few milliseconds before the first sound. No polling.

**The Sourdine microphone.** Add it from the panel (macOS asks for your password once): a small Core Audio driver, without kernel code, that becomes the microphone apps listen to. It gives each app its own version of the sound: your voice if you allowed it, silence or a murmur if not. Your real microphone only opens while an app you allowed is listening. The driver obeys nobody but an app with Sourdine's signature, and if Sourdine quits or crashes, it goes away and your Mac is back on its usual microphone within seconds.

**Around it.** A program can ignore the Sourdine microphone and go straight to the real one. Sourdine then takes that microphone for itself (Core Audio's exclusive mode) before the first sample reaches the program. That works without the driver too, but for everyone at once: the panel tells you which allowed app goes silent along with it.

**The camera and the screen.** macOS says when a camera turns on, not who uses it. But it checks the permission of every app that wants the camera or a picture of the screen, and writes each check to its log with the app's name and number. Sourdine reads those lines only, as they happen, and puts the two together. It can't hand an app a fake picture the way it hands out silence: it lets the app be, or quits it. Reading the log needs an administrator account; without one, Sourdine still sees the camera turn on, not who did it.

**The keeper.** A small program inside Sourdine.app, listed in Login Items. It starts Sourdine with your session and starts it again when something stops it, unless you quit Sourdine from its menu. Before quitting, Sourdine notes who sent the signal; killed outright, it notes that it was forced. Either way it tells you when it comes back.

What it can't do is written down in [THREAT_MODEL.md](THREAT_MODEL.md).

## Try it

`FakeListener` listens like a real program would and prints how many samples it gets. It keeps no sound.

```sh
swift run FakeListener capture 10    # like most recording apps
swift run FakeListener call 10       # like calls and browsers
swift run FakeListener real 10       # straight to the built-in microphone
```

To see what Sourdine sees of the camera and the screen, live, without changing anything:

```sh
/Applications/Sourdine.app/Contents/MacOS/Sourdine --sightings 60
```

## Build from source

```sh
swift test                                                       # sound, driver, decisions, updates
SOURDINE_LIVE=1 swift test --filter SourdineLiveTests            # against real listeners, on your microphone
SOURDINE_TEAM=<your team> scripts/build.sh                       # build/Sourdine.app, with the driver inside
```

## Privacy

Sourdine hears your voice only to pass it on to the apps you allow, and never records it. It never looks at your camera or your screen: only at macOS's permission checks. No account, no analytics. The only network request is the daily update check on GitHub. See [PRIVACY.md](PRIVACY.md).

## License

MIT. See [LICENSE](LICENSE).
