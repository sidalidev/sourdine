# Changelog

## 0.2.1

### Changed
- The seal of your choices moves to a new key that only Sourdine can read. The old one could also be read by Xcode's test runner, on a Mac where Sourdine's tests had run. Your choices move with it, then the old key is deleted.

### Fixed
- Only the app itself touches the Keychain and your choices: tests and builds run from a terminal leave them alone, so macOS never asks for your password because of them.

## 0.2.0

### New
- The camera: the moment an app turns it on, Sourdine says which one. Allow it, or Block it: Sourdine quits it now and every time it tries again, and macOS asks you before giving it the camera again.
- The screen: an app taking pictures of your screen (a recording, screen sharing, screenshots) is named the same way, with the same two choices.
- Sourdine comes back by itself. A small keeper starts it with your session and again within seconds if something stops it; Sourdine then tells you who stopped it, or that it was forced.
- History shows the microphone, the camera and the screen together.
- `Sourdine --sightings 60` shows what Sourdine sees of the camera and the screen, live.

### Changed
- Opening at login goes through the keeper. Login Items lists it under Sourdine.
- "Quit Sourdine" in the menu really quits: the keeper waits for your next session.

### Known issues
- An app macOS doesn't check, or whose answer macOS remembers, is named as Sourdine's best guess, or only as "an app".
- Sourdine sees the camera or a picture of the screen a fraction of a second after it starts: a blocked app may get its first frame before it is quit.
- Seeing who uses the camera and the screen needs an administrator account.

## 0.1.0

### New
- An alert the moment a new app reaches for the microphone: its name, its signature, who opened it. It hears nothing until you choose.
- Three choices for each app: Allow (your voice), Mute (silence), Jam (a murmur made from nothing).
- The Sourdine microphone, a small driver that gives each app its own version of the sound, so that cutting one leaves the others alone.
- Apps that go straight to the real microphone are stopped before the first sample.
- Investigate: place, signature, who opened it, whether it starts by itself, current connections, and a report to copy.
- Who listened these last 30 days, on this Mac only.
- Opens at login from the first start, so the guard is there before any app. One switch turns it off.
- Automatic updates from GitHub, signed with Ed25519 and checked before install.

### Known issues
- An app that recorded through AVAudioEngine when it was cut may need its recording started again after you allow it.
- Allowed apps get your voice about 20 ms later than with the real microphone: fine for calls, noticeable if you play an instrument through the Mac. Pause Sourdine for that.
