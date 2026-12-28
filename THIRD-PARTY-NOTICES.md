# Third-party notices

What viebView contains or uses that others made. The app shows the same under Settings, About, Acknowledgements, with the full licences.

| What | Version | Made by | Licence |
| --- | --- | --- | --- |
| [FFmpeg](https://ffmpeg.org) | 9.1, unchanged | the FFmpeg developers | [LGPL 2.1 or later](Resources/Licenses/LGPL-2.1.txt) |
| [dav1d](https://code.videolan.org/videolan/dav1d) | 1.5.5, unchanged | VideoLAN and the dav1d authors | BSD 2-Clause |
| [Sparkle](https://sparkle-project.org) | 2.11.1, only its texts are changed | the Sparkle developers | [MIT, parts under BSD style licences](Resources/Licenses/Sparkle.txt). Mac only |
| Independent JPEG Group's software | part of FFmpeg | Thomas G. Lane | IJG licence |

This software is based in part on the work of the Independent JPEG Group.

## FFmpeg and the LGPL

viebView contains the libraries of FFmpeg, built from the unchanged source without the parts under the GPL and without anything
marked nonfree. They are linked statically: they're inside the program and not separate files.

The LGPL gives you the right to use a changed version of FFmpeg in viebView. For that, every release has with it:

- the exact source of FFmpeg and of dav1d, as `ffmpeg-<version>.tar.xz` and `dav1d-<version>.tar.xz` beside the app on the release page,
- the source of viebView under the tag of the release, with the scripts that build everything.

To put another version in its place, change the source or the options in `scripts/build-ffmpeg.sh` and run `scripts/build.sh`.
Nothing in viebView's licence forbids changing it for your own use or taking it apart to find errors in such a change.

## Films, pictures and names

The films and pictures in the screenshots aren't part of the app. They're listed in [docs/CREDITS.md](docs/CREDITS.md).

Plex, Jellyfin, Seerr and TMDB are trademarks of their owners. viebView isn't made, endorsed or supported by them. This product uses
the TMDB API, by way of your own Seerr, but is not endorsed or certified by TMDB.
