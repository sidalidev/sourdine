# Changelog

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
