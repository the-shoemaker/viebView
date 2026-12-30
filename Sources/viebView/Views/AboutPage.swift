import SwiftUI

/// What About says about viebView. The page itself comes from Parts/PartAbout.swift.
@MainActor enum AboutPage {
    static let app = PartApp(
        name: AppInfo.name, icon: Screens.icon, glow: [Color(red: 0.30, green: 0.40, blue: 0.62), Color(red: 0.80, green: 0.48, blue: 0.40)],
        version: AppInfo.version, build: AppInfo.build,
        privacy: privacy, policy: AppInfo.policy, credits: credits,
        releases: Release.all.map { one in
            func notes(_ kind: Release.Kind) -> [String] { one.groups.first { $0.kind == kind }?.notes ?? [] }
            return PartApp.Release(one.version, day: String(format: "%04d-%02d-%02d %02d:%02d", one.day.0, one.day.1, one.day.2, one.time.0, one.time.1), headline: one.headline, new: notes(.new), better: notes(.better), fixed: notes(.fixed))
        },
        support: AppInfo.support, website: AppInfo.website, source: AppInfo.source, logo: { AnyView(BigLogo()) })

    #if os(macOS)
    /// The card with the search for new versions. Not in a build without a feed.
    static var updates: PartUpdates? {
        guard Updater.isPossible else { return nil }
        let updater = Updater.shared
        return PartUpdates(available: updater.available, lastChecked: updater.lastChecked, problem: updater.problem, isChecking: updater.isChecking,
                           automatic: Binding { updater.looks } set: { updater.looks = $0 }, installs: Binding { updater.installs } set: { updater.installs = $0 }) { updater.check() }
    }
    #endif

    /// What the app sends where, in words anybody understands.
    private static let privacy: [PartApp.Text] = [
        .init("On your device", "viebView has no account of its own, no ads and no tracking. Your settings, your downloads and what it remembers of your library stay on this device. Sign-ins are kept in the Keychain. Intros, credits and recaps are looked for on this device too."),
        .init("Your media server", "The app talks to the Plex or Jellyfin server you sign in to. It asks for your films and shows and tells the server what you play, how far you are, and what you mark and rate, the way every player for it does."),
        .init(.ready("Plex"), "If you use Plex, signing in, finding your servers, Plex Home, the watchlist, online trailers and covers your server hasn’t got go through Plex’s own services. Plex’s privacy policy applies there. Many of those covers lie at The Movie Database."),
        .init("Your other devices", "Only if you turn on Sync Accounts and Settings: your settings are then kept on your own media server, under your account. Accounts you’ve added go along encrypted, and only devices you’ve allowed can open them."),
        .init("Requests", "If you connect Seerr, searches and requests go to it. Pictures of what it finds come from The Movie Database. If a sign-in page of yours stands before Seerr, it opens in the app, and what’s needed to get past it again is kept in the Keychain."),
        .init("Connection", "When a server can’t be reached, the app opens a small test page from Apple to find out whether it’s the server or the internet."),
        .init("News about the app", "Once a day at most, the app looks on nsbmedia.ch, the site of its makers, for a word about an important update or a big new feature. It sends nothing about you or your device. As with every website, the server sees your IP address and which file was asked for. In offline mode it doesn’t look."),
    ] + updating + [
        .init("Leaving", "Signing out removes your sign-in and what was remembered of your library from this device. Films and shows you’ve downloaded stay until you delete them."),
    ]

    #if os(macOS)
    private static let updating: [PartApp.Text] = [
        .init("Updates", "If you let it, the app looks on GitHub once a day for a new version, and downloads it from there. GitHub sees your IP address and the version you have. With Check Automatically off, it only looks when you press the button, and it doesn’t look for news on nsbmedia.ch either."),
    ]
    #else
    private static let updating: [PartApp.Text] = []
    #endif

    /// Whose work is in here, and under which terms. THIRD-PARTY-NOTICES.md lists the same.
    private static let credits: [PartApp.Credit] = libraries + [
        .init(AppInfo.name, "The source code of this app is open. Made by the-shoemaker.", terms: .ready("MIT License"), url: AppInfo.source, licence: text("viebView")),
        .init("Plex, Jellyfin, Seerr, TMDB", "viebView is an independent app. It isn’t made, endorsed or supported by Plex, Jellyfin, Seerr or The Movie Database (TMDB). Pictures and details of what you can request come from TMDB, by way of your Seerr.",
              terms: "The names are trademarks of their owners."),
    ]
    private static func text(_ name: String) -> String? { Bundle.main.url(forResource: name, withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } }
    private static var libraries: [PartApp.Credit] {
        var all = decoders
        #if os(macOS)
        all.append(.init("Sparkle", "Made by the Sparkle developers. It finds and installs new versions of viebView. Version 2.11.1, only its texts are changed.",
                         terms: "MIT License, with parts under BSD style licenses", url: URL(string: "https://sparkle-project.org"), licence: text("Sparkle")))
        #endif
        return all
    }
    private static let decoders: [PartApp.Credit] = [
        .init("FFmpeg", "Made by the FFmpeg developers. It opens films, and decodes their sound, subtitles and the video formats this device can’t play by itself. Built from the unchanged source of version 9.1, without its GPL parts. The source, and everything needed to put another version in its place, is with every release of viebView.",
              terms: .ready("GNU Lesser General Public License 2.1 or later"), url: URL(string: "https://ffmpeg.org"),
              licence: text("LGPL-2.1")),
        .init("dav1d", "Made by VideoLAN and the dav1d developers. It decodes AV1 on devices without hardware for it. Built from the unchanged source of version 1.5.5.",
              terms: .ready("BSD 2-Clause License"), url: URL(string: "https://code.videolan.org/videolan/dav1d"), licence: dav1d),
        .init("Independent JPEG Group", "Made by Thomas G. Lane, and part of FFmpeg. This software is based in part on the work of the Independent JPEG Group.",
              terms: .ready("Independent JPEG Group License"), url: URL(string: "https://ijg.org"), licence: ijg),
    ]
    private static let dav1d = """
    Copyright © 2018-2025, VideoLAN and dav1d authors
    All rights reserved.

    Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

    1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.

    2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.

    THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
    """
    /// As it stands at the top of the files in FFmpeg.
    private static let ijg = """
    The authors make NO WARRANTY or representation, either express or implied, with respect to this software, its quality, accuracy, merchantability, or fitness for a particular purpose. This software is provided "AS IS", and you, its user, assume the entire risk as to its quality and accuracy.

    This software is copyright (C) 1991, 1992, Thomas G. Lane.
    All Rights Reserved except as specified below.

    Permission is hereby granted to use, copy, modify, and distribute this software (or portions thereof) for any purpose, without fee, subject to these conditions:

    (1) If any part of the source code for this software is distributed, then this README file must be included, with this copyright and no-warranty notice unaltered; and any additions, deletions, or changes to the original files must be clearly indicated in accompanying documentation.

    (2) If only executable code is distributed, then the accompanying documentation must state that "this software is based in part on the work of the Independent JPEG Group".

    (3) Permission for use of this software is granted only if the user accepts full responsibility for any undesirable consequences; the authors accept NO LIABILITY for damages of any kind.

    These conditions apply to any software derived from or based on the IJG code, not just to the unmodified library. If you use our work, you ought to acknowledge us.

    Permission is NOT granted for the use of any IJG author's name or company name in advertising or publicity relating to this software or products derived from it. This software may be referred to only as "the Independent JPEG Group's software".

    We specifically permit and encourage the use of this software as the basis of commercial products, provided that all warranty or liability claims are assumed by the product vendor.
    """
}
