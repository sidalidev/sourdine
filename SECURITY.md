# Security

What Sourdine protects you from, and what it can't, is in [THREAT_MODEL.md](THREAT_MODEL.md).

## How updates are verified

Every release zip is signed with an Ed25519 key held offline by the maintainer. The public key is built into Sourdine and into `get.sh`:

```
dksGem8L/KZ0GCFfbO4WivGG0jDbd/7t42aCfULRqgk=
```

(32 raw bytes, base64.)

When Sourdine finds a newer release on GitHub, it:

1. Downloads `Sourdine-<version>.zip` and `Sourdine-<version>.zip.sig` over HTTPS, only from `github.com`, `objects.githubusercontent.com` or `release-assets.githubusercontent.com`. Any redirect elsewhere is refused.
2. Checks the base64 Ed25519 signature of the zip bytes against the built-in key (CryptoKit). A wrong signature stops everything; nothing is unpacked.
3. Unpacks with `/usr/bin/ditto` into a new empty folder, and requires a single `Sourdine.app` inside.
4. Checks that the app's bundle identifier is `dev.sidali.sourdine`, that its version is the one announced, and that no symbolic link points outside the app.
5. Swaps it in place of the running copy and offers a restart. Sourdine never restarts on its own.

You can check a release by hand:

```sh
Sourdine.app/Contents/MacOS/Sourdine --check-update Sourdine-0.1.0.zip Sourdine-0.1.0.zip.sig 0.1.0
```

The app and its driver are signed with a Developer ID, team `AFZ3KWB56Q`.

## The driver

`Sourdine.driver` is a Core Audio server plug-in: it runs in the sandboxed process macOS gives to such plug-ins, not in the kernel. Installing it takes your password once. The copy is made by the administrator into a folder only the administrator can write to, its signature is checked there, and only then is it put in `/Library/Audio/Plug-Ins/HAL`. "Remove the Sourdine microphone" in the panel deletes it.

It listens to one property, and only from a process whose signature is valid, from team `AFZ3KWB56Q`, with the identifier `dev.sidali.sourdine`.

## Reporting a vulnerability

Please open a private security advisory on GitHub: https://github.com/sidalidev/sourdine/security/advisories/new
