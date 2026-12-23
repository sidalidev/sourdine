# Privacy

My privacy is my privacy. Sourdine is built so that this stays true, for Sourdine too.

- **Your voice.** With the Sourdine microphone, your voice goes from the real microphone to the apps you allowed, inside your Mac. It is never written to disk and never leaves the Mac through Sourdine. When no allowed app is listening, Sourdine doesn't open the real microphone at all.
- **Muted and jammed apps** get silence, or a murmur computed from random numbers. The murmur never looks at your voice, and a test checks it: the same murmur comes out whatever you say.
- **What is kept, on this Mac only**, in `~/Library/Application Support/Sourdine`:
  - your choices (`choices.json`), sealed with a key in your Keychain;
  - who listened in the last 30 days (`history.json`): the app's name and place, start and end times, what it heard. "Clear" in the panel erases it.
- **The camera and the screen.** Sourdine never opens your camera and never looks at your screen. To know who does, it reads one kind of line from macOS's log, as it is written: the permission checks for the camera and the screen (`tccd`, `AUTHREQ_*`), which give the name and number of the app. It reads nothing else from the log and keeps none of it, only what it shows you.
- **Also kept, on this Mac only**, in the same folder:
  - your choices for the camera and the screen (`camera-and-screen.json`), sealed with the same key;
  - who used the camera or took pictures of the screen in the last 30 days (`camera-and-screen-history.json`): the app's name and place, the times, what Sourdine did;
  - small notes for the keeper: when Sourdine last ran (`alive.json`), that you quit it from its menu (`quit.json`), who stopped it (`stopped.json`, `stops.json`, emptied when you dismiss the notice).
- **Investigating an app** reads what your Mac already knows about it. Nothing is looked up online.
- No account, no analytics, no crash reporting, no third-party code.

## The one network request

At launch (after 10 seconds) and then once a day, Sourdine asks GitHub for its latest release:

`GET https://api.github.com/repos/sidalidev/sourdine/releases/latest`

When a newer version exists, it downloads that release's zip and signature from GitHub. The requests carry no identifier: no cookie, no device ID, only a `User-Agent: Sourdine/<version>` header. GitHub sees your IP address, as with any visit to github.com.
