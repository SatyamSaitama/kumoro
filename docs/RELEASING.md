# Releasing Kumoro

This checklist covers packaging, signing, notarizing, and verifying public macOS releases.

## Local DMG packaging

```sh
./scripts/build_dmg.sh
```

By default this builds `build/Kumoro.app` (ad-hoc signed with `dev.kumoro.app` so privacy grants survive rebuilds) and writes an un-notarized local installer image at `build/Kumoro.dmg`.

## Public distribution (Developer ID + Notarization)

1. Store your notarization credentials in the macOS Keychain once:
   ```sh
   xcrun notarytool store-credentials "kumoro-notary" \
     --apple-id "<apple-id>" \
     --team-id "<team-id>" \
     --password "<app-specific-password>"
   ```
2. Build, sign, notarize, and staple:
   ```sh
   CODESIGN_IDENTITY="Developer ID Application: <Your Name> (<TEAMID>)" \
   NOTARY_PROFILE="kumoro-notary" \
   ./scripts/build_dmg.sh
   ```
3. Verify Gatekeeper acceptance:
   ```sh
   spctl -a -vvv -t install build/Kumoro.dmg
   ```

## Auto-updates (recommended follow-up)

- Integrate [Sparkle 2](https://sparkle-project.org/) via Swift Package Manager, generate an EdDSA keypair, host `appcast.xml` on GitHub Releases or HTTPS, and add `Check for Updates…` to the menu bar and `Settings → About`.

## Pre-release checklist

- [ ] `./scripts/test.sh --filter Kumoro` passes cleanly.
- [ ] Version and build numbers updated in `Resources/Info.plist`.
- [ ] Fresh-Mac install test: drag `Kumoro.app` from `Kumoro.dmg` into `/Applications`, complete the welcome guide without Terminal.
- [ ] Permissions sanity check: Accessibility, Screen Recording, and Microphone prompts trigger only on demand and show clear recovery states when denied.
- [ ] Dark and light mode visual check across Launcher, live orb card, approval card, Preferences, and Library.
- [ ] VoiceOver / keyboard-only navigation check across Launcher, Preferences, and onboarding.
- [ ] [Third-party notices](../THIRD_PARTY_NOTICES.md) match what ships.
- [ ] Synthetic-data screenshots and release notes attached to the GitHub release.
