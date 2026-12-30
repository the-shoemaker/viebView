# Working on viebView

For coding agents and people. viebView is a native SwiftUI player for Plex and Jellyfin, for the Mac (Swift package, no Xcode
project) and for iPhone and iPad (project made by xcodegen). Read this before changing anything.

## Build and test

```sh
scripts/build.sh --quick     # a test copy in seconds, not optimised
scripts/build.sh --test      # an optimised test copy, for measuring and for pictures
scripts/build.sh             # builds and installs /Applications/viebView.app, waits while a film is playing
scripts/build.sh --release   # what gets published: no test controls, nothing installed
scripts/try.sh               # the newest state onto the owner's Mac (signed by the release Mac) and iPhone, nothing public
scripts/build-ios.sh         # iPhone simulator; --install <device> for a connected one
scripts/release-ios.sh       # the App Store build on the release Mac: looks whether it builds; --upload sends it to TestFlight
python3 scripts/dev/words.py # missing or odd German texts
```

- Needs the full Xcode 26 or later. Build files go to `~/Library/Caches/viebView-build` (`VIEBVIEW_BUILD_CACHE`), never into the project folder.
- Test copies are compiled with `DEV`. Only they have `DevTools.swift` and read `VIEBVIEW_…` from the environment: a released app that
  other programs can steer would give away the user's sign-in.
- `python3 scripts/dev/mock-server.py` is a made-up library with awkward cases for testing. `scripts/showcase/serve.py` is one with real, free
  films for pictures. Point a test copy at either with `VIEBVIEW_SERVER`, and drive it with steps in `VIEBVIEW_SHOW` (listed in `Mac/DevTools.swift`).
  An unknown step waits forever.
- Test with `-volume 0`, and with a copy that has an identifier of its own (`viebView Demo.app` from `--quick`, or as in `scripts/showcase/shots.sh`).
  A test must never touch the settings or the Keychain of the installed app, or real servers and accounts.
- Look at the result, in light and dark, in English and German, before calling it done.

## Layout

| Folder | What's in it |
| --- | --- |
| `Sources/viebView/App` | the library, accounts, sync, settings, release notes |
| `Sources/viebView/Server` | Plex, Jellyfin and Seerr |
| `Sources/viebView/Playback` | opening files, decoding, sound, subtitles, ambient light |
| `Sources/viebView/Player`, `Views` | the player, the pages, settings, About |
| `Sources/viebView/Downloads` | downloads and offline use |
| `Sources/viebView/Mac` | Mac only: menus, window, updates, test controls |
| `Sources/viebView/Parts` | copied from the library AppParts, which several apps share. **Never change it here** |
| `Sources/iOS`, `ios` | iPhone and iPad |
| `Sources/CVideo` | the bridge to FFmpeg |

## Texts

- English in the code, German in `Resources/Words/de.lproj/Localizable.strings`: "du", Swiss spelling (ss, never ß), «quotes», natural and short.
- No em or en dashes, no advertising phrases, plain words. Title Case for buttons and menu items.
- Dates and times only through `PartDate`.

## Things that must stay

- The identifier `ch.nsbmedia.viebview` (Mac, iPhone and iPad), the update feed's address and the public key in `Resources/Info.plist`. With another one,
  installed copies get no more updates.
- The marks in what's synced between devices and the text the sync keys are derived from (`AccountSync.swift`, `SettingsSync.swift`), though they
  carry the app's former name. Changing them locks devices out.
- Nothing may interrupt a film: no update window, no news, no restart.
- Items that are sorted by dragging move only along the list, never freely.

## Versions

The newest entry in `Sources/viebView/App/Releases.swift` is the version. Add one with everything you ship: third digit for fixes and polish, second
for a new feature, first for a big redesign. Notes say in plain words what changes for the user, grouped into new, better and fixed, and the two newest
entries have German texts. The build number is the date and time and rises by itself.

## Privacy (this repo is public)

- No secrets: certificates, keys, passwords, tokens, notary credentials. The Sparkle key in `Info.plist` is the public half.
- No personal information: real names, private emails, Team IDs, home folders, addresses or names of servers, titles somebody has in their library.
- Pictures show only the showcase library: real films under a free licence or in the public domain, credited in `docs/CREDITS.md`. No commercial artwork,
  nothing made by an image generator. Check a film's licence at its source before adding it to `scripts/showcase/library.json`.
- If the app starts to contact another host or to keep something new, change the texts in `Views/AboutPage.swift`, the README and the privacy policy with it.
- A new library or a new version of one goes into `THIRD-PARTY-NOTICES.md` and the acknowledgements in `Views/AboutPage.swift`.

## Releases

After finishing work, compare with the last release tag. If a release is worthwhile, recommend it with version and reason, then wait. **Never publish
without the owner's OK.** The full process is in the `apple-release` skill.

1. Version entry in `Releases.swift`, and `release-notes/<version>.md` for GitHub and the update window. Commit and push to `main`.
2. `scripts/release.sh` builds the pushed commit on the release Mac, notarizes it, signs the update feed and collects everything in `dist/<version>`.
   Nothing is public after it. Try the app in there, and an update to it from an older version.
3. With the OK: `scripts/release.sh --publish` makes the GitHub release, with the sources of FFmpeg and dav1d the LGPL asks for, updates Homebrew and checks
   the downloads.
4. Update an installed older version from the live feed. It has to find, install and restart, with settings and sign-ins still there.

iPhone and iPad: `scripts/release-ios.sh --upload` puts a build into TestFlight. The store page's texts and pictures are in `design/store`. Submitting to
App Review and releasing an approved version each need the owner's OK. Tag `ios-v<version>`, on GitHub always with `--latest=false`: the Mac's feed is
the latest release.

New pictures: `scripts/build.sh --test`, `scripts/showcase/fetch.py`, `scripts/showcase/shots.sh <folder> [en|de]`; the banner is `design/banner.html`.
