<p align="center">
  <img src="docs/images/banner.webp" alt="viebView playing a film, with its light carried on into the black bars">
</p>

<p align="center">
  <b>A native Mac player for the films and shows on your own Plex or Jellyfin server.</b><br>
  Free and open source. The iPhone and iPad app follows in the App Store.
</p>

<p align="center">
  <a href="https://github.com/the-shoemaker/viebView/releases/latest/download/viebView.zip"><b>Download</b></a> ·
  <a href="#install">Install</a> ·
  <a href="#what-it-does">What it does</a> ·
  <a href="#build-from-source">Build</a> ·
  <a href="https://nsbmedia.ch/apps/viebview">Website</a>
</p>

viebView connects to the server you already have and shows what's on it. You need your own Plex or Jellyfin server with films
or shows; viebView brings no films itself. It's written in SwiftUI, plays most files as they are, and speaks English and German.

## Install

**Homebrew**

```sh
brew tap the-shoemaker/tap
brew trust --cask the-shoemaker/tap/viebview
brew install --cask the-shoemaker/tap/viebview
```

**Or download** [viebView.zip](https://github.com/the-shoemaker/viebView/releases/latest/download/viebView.zip), unzip it and move
viebView to Applications.

Needs macOS 26 or later on a Mac with Apple silicon. Every release is signed and notarized by Apple. On first launch viebView
asks whether it may look for new versions once a day. You can change that at any time under Settings, About.

## What it does

<img src="docs/screenshots/home.webp" alt="Home with Continue Watching and what was added recently">

### Your library

- Go on where you stopped, on this Mac or any other player of the same server.
- Use several servers as one library. If one goes away in the middle of a film, viebView carries on from another that has it.
- Let everybody in the house have their own account, history and Home.
- Search, sort, and filter every list with rules you can save, rate with up to five stars, and shuffle a show, a season or a collection.
- Look for something new in Discover, and request what's missing if you run Seerr.

<p>
  <img src="docs/screenshots/films-light.webp" width="49%" alt="The film library in light mode">
  <img src="docs/screenshots/show.webp" width="49%" alt="The page of a series with its episodes">
</p>

### The player

- Most files play without your server converting them: MKV, MP4, AVI, TV recordings, H.264, HEVC, AV1, VP9, MPEG-2, ProRes and more.
- The light of the picture carries on into the black bars. You can turn it off, or fill the whole screen.
- Skip intros, recaps and credits. Where the server doesn't know the intro, viebView finds it on your Mac by comparing the sound of two episodes.
- Subtitles from the file, from your server or from its subtitle providers. If they're early or late, viebView can match them to the voices.
- Faster playback that keeps voices clear, a sleep timer, Picture in Picture, and a mini player that keeps going while you browse.

<img src="docs/screenshots/chapters.webp" alt="The player with its chapters open">

### Without a connection

- Download films, episodes or whole shows, as the original or smaller.
- Let the next episodes come by themselves and go again after you've watched them.
- Offline, everything you've downloaded stays usable. Where you got to is told to the server later.

## Known limits

- Macs with Apple silicon and macOS 26 only.
- Films and shows only. Music, photos and live TV aren't in it.
- A film that lies in several files plays as one, but can't be downloaded yet.
- viebView prefers encrypted connections. A server that only answers over plain HTTP, as many at home do, works too. Then your
  sign-in travels unencrypted, so use that only in a network you trust.
- It's a young app. If something doesn't work, please [tell me](https://github.com/the-shoemaker/viebView/issues).

## Privacy

No account with me, no ads, no tracking. viebView talks to your own servers and, if you use Plex, to Plex. Covers can come from
The Movie Database. Only if you allow it, it looks on GitHub once a day for a new version and on nsbmedia.ch for important notices;
both see your IP address. Sign-ins are kept in the Keychain. The
[privacy policy](https://nsbmedia.ch/datenschutz/viebview) has all of it.

## Build from source

Needs Xcode 26 or later. The first build also downloads and compiles FFmpeg and dav1d, which takes a few minutes.

```sh
scripts/build.sh          # builds and installs /Applications/viebView.app
scripts/build.sh --test   # a copy for testing, without installing anything
```

Build files go to `~/Library/Caches/viebView-build`, never into this folder. With a certificate of your own (a free Apple
developer account is enough), macOS doesn't ask for the Keychain again after each build.

To try it without a server, start the showcase library, which is also what the pictures here show:

```sh
python3 scripts/showcase/fetch.py        # downloads the films and pictures, about 4.5 GB
python3 scripts/showcase/serve.py
VIEBVIEW_SERVER=http://127.0.0.1:32410 ~/Library/Caches/viebView-build/test/viebView.app/Contents/MacOS/viebView
```

[AGENTS.md](AGENTS.md) describes how the code is laid out and how a release is made.

## Support

[Open an issue](https://github.com/the-shoemaker/viebView/issues) and say which server you use, what you did and what happened.
Please don't post addresses or tokens of your server.

## Licence and credits

viebView is under the [MIT License](LICENSE). It contains FFmpeg (LGPL 2.1 or later), dav1d and Sparkle, see
[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

The films in the pictures are real and free: open movies by the Blender Foundation and Blender Studio, videos by ESO and ESA/Hubble,
and silent films in the public domain. The banner shows *Sintel*, © Blender Foundation, [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/).
[All credits](docs/CREDITS.md).

viebView is an independent app. It isn't made, endorsed or supported by Plex, Jellyfin, Seerr or The Movie Database.
