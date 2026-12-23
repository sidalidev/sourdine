# Threat model

What Sourdine protects you from, and what it doesn't. Last reviewed 2026-12-23, by its author. No third-party audit.

## Protected

- **An app you didn't expect opens the microphone.** You are told at once, and it hears nothing until you choose, whichever way it opens the microphone. The live tests check the four usual ways: not one sample gets through.
- **An allowed app and a spy listen at the same time.** With the Sourdine microphone, each gets its own version of the sound.
- **A fake app uses a known name.** Choices follow the signature (developer team and identifier), not the name. A program without a developer's signature is never remembered: Sourdine asks again each time it starts.
- **A program tries to allow itself.** Choices are sealed with a key macOS only gives back to an app with Sourdine's signature. A changed file is refused, and you are told.
- **A program tries to control the driver, or to speak into it.** The driver checks the signature of whoever talks to it, with the kernel's own record.
- **Sourdine quits or crashes.** The real microphone is freed at once, and the Sourdine microphone disappears within 12 seconds: macOS falls back on the real one. Your calls work.
- **A program stops Sourdine.** The keeper starts it again within a few seconds, and Sourdine tells you: the program that sent the signal, or that it was forced to quit. A blocked app is quit again the next time it tries.
- **An app turns on the camera or takes pictures of the screen.** You see which one, its signature and who opened it, as soon as macOS checks its permission. Blocked, it is quit at once and every time it tries again, and its permission is reset, so macOS asks you before it gets the camera or the screen back.

## Not protected

- **A program with administrator rights, or in the kernel.** It can stop Sourdine, replace the driver or read the sound elsewhere.
- **A program running under your account that knows Sourdine.** It can turn the keeper off (`launchctl`, Login Items), then quit Sourdine, or erase the keeper's notes. The ear leaves the menu bar: that is the sign.
- **The first frames.** Sourdine sees the camera or a picture of the screen a fraction of a second after it starts. A blocked app may get its first frame, or one picture, before it is quit.
- **Apps macOS doesn't check.** Some parts of macOS use the camera without a permission check, and macOS sometimes remembers an answer instead of asking again: the app is then named as Sourdine's best guess, or only as "an app". Sourdine always says which.
- **Without an administrator account**, Sourdine can't read the log: it sees the camera turn on, not who did it, and doesn't see pictures of the screen.
- **An allowed app that betrays you.** Sourdine decides who hears you, not what they do with it. A script started from a terminal you allowed listens as that script, and asks; code loaded inside the allowed app itself doesn't.
- **Headsets that are a single device for sound and microphone** (some USB ones). Holding them would silence everyone, so an app that goes straight to such a microphone can only be quit. The panel says so.
- **Your phone, your watch, the room.** Only this Mac.
- **The sound your Mac plays**, including the other side of a call. Sourdine is about what your Mac hears and sees.
