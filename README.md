# Sourdine

**My privacy is my privacy.**

See who listens to your Mac's microphone, and decide what each app hears: your voice, silence, or a murmur that isn't you.

![An app without a signature tries to listen](docs/alert.png)

## What it does

- **Tells you at once.** The moment a new app reaches for the microphone, a small window says which one, who signed it and who opened it. Until you choose, it hears nothing.
- **Cuts only that one.** Mute an app and it hears silence, while your call goes on in another.
- **Jams it if you prefer.** The app hears a murmur made from nothing. It thinks the microphone works, and learns nothing.
- **Helps you investigate.** Where the program lives, its signature, who opened it, whether it starts by itself and which servers it is connected to right now. One click copies the report.
- **Remembers.** Your choices, and who listened these last 30 days. Names and times, never sound.

![The panel, with three apps listening](docs/panel.png)

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/sidalidev/sourdine/main/get.sh | sh
```

The installer checks the release signature before installing into /Applications (or ~/Applications). Sourdine then keeps itself up to date: see [SECURITY.md](SECURITY.md).

Sourdine needs macOS 14.4 or later, on Apple silicon or Intel.

## How it works

macOS tells Sourdine when a program opens a microphone, a few milliseconds before the first sound. No polling, no reading of logs.

**The Sourdine microphone.** Add it from the panel (macOS asks for your password once): a small Core Audio driver, without kernel code, that becomes the microphone apps listen to. It gives each app its own version of the sound: your voice if you allowed it, silence or a murmur if not. Your real microphone only opens while an app you allowed is listening. The driver obeys nobody but an app with Sourdine's signature, and if Sourdine quits or crashes, it goes away and your Mac is back on its usual microphone within seconds.

**Around it.** A program can ignore the Sourdine microphone and go straight to the real one. Sourdine then takes that microphone for itself (Core Audio's exclusive mode) before the first sample reaches the program. That works without the driver too, but for everyone at once: the panel tells you which allowed app goes silent along with it.

What it can't do is written down in [THREAT_MODEL.md](THREAT_MODEL.md).

## Try it

`FakeListener` listens like a real program would and prints how many samples it gets. It keeps no sound.

```sh
swift run FakeListener capture 10    # like most recording apps
swift run FakeListener call 10       # like calls and browsers
swift run FakeListener real 10       # straight to the built-in microphone
```

## Build from source

```sh
swift test                                                       # sound, driver, decisions, updates
SOURDINE_LIVE=1 swift test --filter SourdineLiveTests            # against real listeners, on your microphone
SOURDINE_TEAM=<your team> scripts/build.sh                       # build/Sourdine.app, with the driver inside
```

## Privacy

Sourdine hears your voice only to pass it on to the apps you allow, and never records it. No account, no analytics. The only network request is the daily update check on GitHub. See [PRIVACY.md](PRIVACY.md).

## License

MIT. See [LICENSE](LICENSE).
