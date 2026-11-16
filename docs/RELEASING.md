# Releasing Agent Tiles

`scripts/install.sh` is still how you update your own copy. This page is for shipping builds to other people:
a signed, notarized download that updates itself through [Sparkle](https://sparkle-project.org).

Nothing here is set up yet. The app ships with Sparkle linked, but it stays switched off (no menu item, no
checks) until a build has a feed URL and a public key.

## One-Time Setup

1. **Developer ID certificate.** In the Apple Developer account, create a *Developer ID Application*
   certificate and install it in your login keychain. Its full name is what `DEVELOPER_ID` takes, e.g.
   `Developer ID Application: Your Name (MT8UXYG3FR)`. Check with `security find-identity -v -p codesigning`.
2. **Notary credentials.** Make an app-specific password at appleid.apple.com, then store it once:
   `xcrun notarytool store-credentials agent-tiles --apple-id <you> --team-id MT8UXYG3FR`.
   `NOTARY_PROFILE=agent-tiles` then refers to it.
3. **Sparkle keys.** Build once (`scripts/dev.sh`), then run Sparkle's `generate_keys` from
   `.derived/SourcePackages/artifacts/sparkle/Sparkle/bin/`. It keeps the private key in your keychain and
   prints the public key, which is `UPDATE_PUBLIC_KEY`. Back the private key up (`generate_keys -x <file>`):
   without it, installed copies can't verify future updates.
4. **Where updates live.** Pick a host that serves static files over HTTPS, for example GitHub Releases or a
   Cloudflare R2 bucket. `UPDATE_FEED_URL` is the full URL of `appcast.xml` there, and `DOWNLOAD_URL_PREFIX`
   is the folder the zips go in.

## Each Release

```sh
export DEVELOPER_ID="Developer ID Application: …" NOTARY_PROFILE=agent-tiles
export UPDATE_FEED_URL=https://…/appcast.xml UPDATE_PUBLIC_KEY=… DOWNLOAD_URL_PREFIX=https://…/
scripts/release.sh 0.2.0
```

The script builds Release with the hardened runtime, signs it with your Developer ID, notarizes and staples
it, zips it, and adds the zip to `build/release/<version>/appcast.xml`. It doesn't upload anything: upload the
zip and `appcast.xml` yourself. Copies built with the feed URL check for updates on their own and show
**Check for Updates…** in the app menu.

To keep earlier versions in the appcast, copy the previous `appcast.xml` and zips into the new
`build/release/<version>/` folder before running the script.

## Open Questions

- The hardened runtime is only turned on by the release script. If a release build misbehaves (a terminal
  that won't start, keychain prompts), it may need entitlements; try `scripts/release.sh` on a test version
  before the first real release.
- Builds made by `scripts/install.sh` have no feed URL, so your own copy never updates itself unless you
  install a release build.
