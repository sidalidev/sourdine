# Threat model

What Sourdine protects you from, and what it doesn't. Last reviewed 2026-12-21, by its author. No third-party audit.

## Protected

- **An app you didn't expect opens the microphone.** You are told at once, and it hears nothing until you choose, whichever way it opens the microphone. The live tests check the four usual ways: not one sample gets through.
- **An allowed app and a spy listen at the same time.** With the Sourdine microphone, each gets its own version of the sound.
- **A fake app uses a known name.** Choices follow the signature (developer team and identifier), not the name. A program without a developer's signature is never remembered: Sourdine asks again each time it starts.
- **A program tries to allow itself.** Choices are sealed with a key macOS only gives back to an app with Sourdine's signature. A changed file is refused, and you are told.
- **A program tries to control the driver, or to speak into it.** The driver checks the signature of whoever talks to it, with the kernel's own record.
- **Sourdine quits or crashes.** The real microphone is freed at once, and the Sourdine microphone disappears within 12 seconds: macOS falls back on the real one. You are not protected any more, but your calls work.

## Not protected

- **A program with administrator rights, or in the kernel.** It can stop Sourdine, replace the driver or read the sound elsewhere.
- **A program running under your account that quits Sourdine.** The ear leaves the menu bar: that is the sign.
- **An allowed app that betrays you.** Sourdine decides who hears you, not what they do with it. A script started from a terminal you allowed listens as that script, and asks; code loaded inside the allowed app itself doesn't.
- **Headsets that are a single device for sound and microphone** (some USB ones). Holding them would silence everyone, so an app that goes straight to such a microphone can only be quit. The panel says so.
- **Your phone, your watch, the room.** Only this Mac.
- **The sound your Mac plays**, including the other side of a call. Sourdine is about the microphone.
