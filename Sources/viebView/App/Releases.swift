import Foundation

/// Every version with what it brought, newest first. The first entry is the app's version: the build scripts read it from here.
/// The notes of the two newest are translated, they stand in About. Older ones stay in English.
struct Release: Identifiable {
    struct Group: Identifiable { let kind: Kind; let notes: [String]; var id: String { kind.title } }
    enum Kind {
        case new, better, fixed
        var title: String { switch self { case .new: "New"; case .better: "Better"; case .fixed: "Fixed" } }
        var symbol: String { switch self { case .new: "sparkles"; case .better: "wand.and.rays"; case .fixed: "checkmark.circle" } }
    }
    let version: String
    /// Year, month, day.
    let day: (Int, Int, Int)
    /// Hour and minute, where it was installed first.
    let time: (Int, Int)
    let headline: String
    let groups: [Group]
    var id: String { version }

    static var latest: Release { all[0] }

    static let all = [
        Release(version: "1.25.3", day: (2026, 12, 30), time: (1, 56), headline: L("Better on Slow Connections"), groups: [
            .init(kind: .better, notes: [
                L("Pages open smoothly the first time too. On the Mac they and their pictures are ready as soon as the pointer rests on a cover."),
                L("On a slow connection a film starts sooner and stops less. The quality uses more of what the connection carries, and doesn’t drop lower than it has to."),
                L("Choosing a lower quality before the first picture is there works at once."),
                L("Seasons say the year they’re from, and on their own page the day they began."),
                L("The people under Accounts are grouped by the account they come from. Hold somebody, or right-click on the Mac, to watch as them or to remove them."),
                L("On iPhone and iPad the search fields are plain, and the recommendation on Home comes in as one."),
                L("Long lists fade out softly at the end, without a grey haze."),
            ]),
            .init(kind: .fixed, notes: [
                L("Jumping to another place, or choosing another audio track, while the quality was changing could stop the film for good."),
                L("With Jellyfin, a film in a smaller version only played from its beginning. Going on in the middle and jumping failed."),
                L("On a very slow connection the original kept loading and nothing played."),
                L("Libraries that are switched off still showed up in search, Continue Watching, the history and other lists."),
                L("The player’s controls sometimes didn’t come back."),
                L("The list of what’s synced ran over the text below it while it opened."),
            ]),
        ]),
        Release(version: "1.25.0", day: (2026, 12, 29), time: (15, 1), headline: L("Filters for Every List"), groups: [
            .init(kind: .new, notes: [
                L("The watchlist, collections, your ratings, Discover and every shelf you open as a page can be filtered too: only shows, only what you haven’t watched, only one genre."),
                L("Rules for everything else: length, year, dates, ratings, cast and crew, formats, file size, server, downloads and more. All of them have to fit, or one is enough. On Jellyfin there are none yet for cast, crew, formats and file size."),
                L("Save a filter under a name and use it in any list. With “Sync Accounts and Settings” it’s on all your devices."),
            ]),
            .init(kind: .better, notes: [
                L("On iPhone the filters open at the bottom, so you see the list change above them."),
            ]),
        ]),
        Release(version: "1.24.0", day: (2026, 12, 28), time: (21, 30), headline: L("Ready for the App Store"), groups: [
            .init(kind: .new, notes: [
                L("viebView for iPhone and iPad is on its way to the App Store. From there it will keep itself up to date."),
                L("On an iPhone that folds, viebView uses the whole inner display, and a film plays whichever way you hold it."),
            ]),
            .init(kind: .better, notes: [
                L("A film you’ve just closed starts again at once: what was already loaded stays for ten minutes."),
            ]),
            .init(kind: .fixed, notes: [
                L("On iPhone and iPad, a server on the internet without encryption (http) couldn’t be reached."),
            ]),
        ]),
        Release(version: "1.23.0", day: (2026, 12, 28), time: (20, 30), headline: L("Keeps Itself Up to Date"), groups: [
            .init(kind: .new, notes: [
                L("On the Mac viebView looks for new versions by itself, if you let it, and installs them. Never in the middle of a film: it waits until you close the player."),
                L("“Check for Updates…” is in the viebView menu, and the switches for it are in About."),
            ]),
        ]),
        Release(version: "1.22.0", day: (2026, 12, 28), time: (19, 30), headline: L("viebView on iPad"), groups: [
            .init(kind: .new, notes: [
                L("viebView is made for iPad now, not a stretched iPhone app: tabs at the top or a sidebar with your libraries and collections, and pages that use the whole width."),
                L("In a window on iPad it follows the size: made narrow it looks like on iPhone, made wide again the sidebar is back, and the page you’re on stays open."),
                L("The keyboard works on iPad as on the Mac: space, the arrows and all the player’s keys. Hold ⌘ to see them."),
                L("The player on iPad has its big buttons in the middle of the picture, with 15 seconds back and 30 ahead."),
            ]),
        ]),
        Release(version: "1.21.3", day: (2026, 12, 28), time: (16, 1), headline: L("Everything They’re In"), groups: [
            .init(kind: .new, notes: [
                L("Actors and everyone else have a menu: shuffle what you have with them, or request everything that’s missing in one go. You tick what you want first."),
                L("Watching again: when you play a show or season you’ve seen, you can restart it from there or the whole show from the beginning. The same choices are in the menus of shows, seasons and episodes."),
                L("Libraries can be switched off and on again from their menu on the page with all libraries."),
                L("The playback details stay on the picture when the controls go, so you can watch them while the film plays. They have their own button to close them."),
            ]),
            .init(kind: .better, notes: [
                L("The player’s settings on iPhone: held sideways they’re a panel with the list and the options next to each other, upright a sheet that shows all of it at once. Plain dark, with bigger rows."),
                L("The player’s controls stay as long as you’re touching or pointing at them."),
                L("The row of a season’s episodes is calmer: which episode it is stands large below the picture, then its title. The length is small in the corner of the picture."),
                L("The outline around the episode you’re at lies right on its picture and follows its corners."),
                L("Pictures in rows are loaded before you swipe to them."),
                L("What you take off Continue Watching leaves smoothly, and what comes next takes its place."),
                L("On iPhone the buttons of a half opened up on Home come in gently instead of all at once."),
                L("Presses feel the same everywhere on iPhone: every button and card is felt, and choosing something feels different from opening it."),
            ]),
            .init(kind: .fixed, notes: [
                L("With insights open on iPhone, the player’s buttons underneath still moved when you touched them."),
                L("The skip button lay on top of the insights panel."),
                L("“Cancel Download” sometimes did nothing while the download was counting along."),
                L("Cancelling a download no longer makes its button jump."),
                L("On iPhone libraries flickered when you held them down and let go."),
            ]),
        ]),
        Release(version: "1.21.2", day: (2026, 12, 28), time: (14, 37), headline: L("Episodes at a Glance"), groups: [
            .init(kind: .better, notes: [
                L("In the row of a season’s episodes, the number stands big on the picture, with the title and length below. The name of the show is no longer under each of them."),
                L("Theme music can be turned down much further, in finer steps. What you had set sounds the same."),
                L("On iPhone the title stays in sight while a half of the card on Home opens up, and only grows or shrinks."),
            ]),
            .init(kind: .fixed, notes: [
                L("The picture at the top of a page came in bright and then went darker on the left. Now it comes in as it stays."),
            ]),
        ]),
        Release(version: "1.21.1", day: (2026, 12, 28), time: (13, 53), headline: L("The Right Picks"), groups: [
            .init(kind: .better, notes: [
                L("On the card with a film and a show, the show is always the lower of the two, on a wide card the right one."),
                L("Opening one half of that card is one smooth movement: the button is no longer cut off on its way."),
                L("If there are hardly any shows or hardly any films to pick from, the other gets the whole card."),
                L("If you watch several episodes in a row, closing the player brings you to the page of the one you’re at, no longer to the one you began with."),
                L("The pages of cast and crew open with picture and name, and the rest comes in together instead of piece by piece."),
                L("Theme music dies away at its end and comes in again softly, instead of jumping back to the start in the middle of a tune."),
                L("With nothing on your watchlist, a film is picked for you on the left and a show on the right. Cards with nothing to show are left out."),
            ]),
            .init(kind: .fixed, notes: [
                L("Directors and writers have their pictures, and their pages show their films. Before, many said there was nothing in your libraries."),
                L("On the Mac the player sometimes stayed on the screen after it was closed, empty and with controls that did nothing."),
                L("Pressing a cover twice could open someone from the cast on top of the page you wanted."),
                L("What you’re in the middle of is no longer suggested as something new, on Home and in Discover, also when it’s on another server too."),
                L("Held down on iPhone, the halves of that card and the libraries now have round corners."),
            ]),
        ]),
        Release(version: "1.21.0", day: (2026, 12, 28), time: (12, 20), headline: L("Recaps and Covers"), groups: [
            .init(kind: .new, notes: [
                L("Recaps are found by their sound. If you watched the episodes before on this device, viebView recognises their scenes at the start of the next one and offers to skip them. It stops at the last scene it knows, so nothing new is missed."),
                L("What’s picked for you on Home is a film and a show on one card. Tap a half to open it up."),
                L("Subtitles that bring fonts, colours and places of their own, as in much anime, look the way they were made. Languages & Subtitles has a switch for it."),
                L("Films in AV1 play without the server converting them, also on a Mac whose chip has no hardware for it."),
            ]),
            .init(kind: .better, notes: [
                L("Covers come much sooner: those on the screen first, and what was there once stays on the device. If your Plex server lists a cover it hasn’t got, it comes from Plex."),
                L("In All Libraries every server has a heading of its own, and the cards no longer repeat it."),
                L("On iPhone and iPad the cards in the settings are plain, without an outline, as in Apple’s own."),
                L("About shows the big logo again."),
            ]),
            .init(kind: .fixed, notes: [
                L("Subtitles from Blu-rays and those inside MP4 files never showed. Now they do, and so do those in separate .sup and .idx files."),
                L("Covers stayed grey for good if the server took too long over them."),
                L("In files that change their picture size midway, jumping back over that place left a broken picture."),
                L("The icon on the welcome screen of the iPhone was blurry."),
            ]),
        ]),
        Release(version: "1.20.1", day: (2026, 12, 28), time: (8, 27), headline: L("No Gap for Collections"), groups: [
            .init(kind: .fixed, notes: [
                L("All Libraries on iPhone left a gap where the collections belong."),
            ]),
        ]),
        Release(version: "1.20.0", day: (2026, 12, 28), time: (8, 3), headline: L("Two Languages"), groups: [
            .init(kind: .new, notes: [
                L("viebView speaks German as well as English. It follows the language of your system, where you can also pick another one just for viebView."),
                L("On the Mac, Quit viebView is a button at the top of About."),
            ]),
            .init(kind: .better, notes: [
                L("With several servers, All Libraries goes by server. A library that takes in films or shows from several says which ones, also in the iPhone’s Library tab."),
                L("The settings are made of the same cards, rows and pages throughout, on the Mac as on iPhone."),
                L("Dates always read like 28.12.2026 and times like 14:05, or 2:05 PM if your system is set that way."),
                L("Swiping back on the trackpad works over a row that scrolls sideways, too: once the row stands at its start, lift your fingers and swipe again."),
            ]),
        ]),
        Release(version: "1.19.0", day: (2026, 12, 28), time: (5, 55), headline: L("Quiet Nights"), groups: [
            .init(kind: .new, notes: [
                L("The sidebar of the settings on the Mac opens and closes, with the button beside the window’s buttons or ⌃⌘S. Drag its edge for the width you like, double-click it for the usual one. ⌘F takes you to the search from anywhere in there."),
                L("The settings start with General, and About stands apart at the foot. The window can be any size."),
                L("About leads to Privacy, which says what viebView keeps and who it talks to, to Acknowledgements with the licences, and to Help and Feedback. The two newest versions are right there, all others on a page of their own."),
                L("A short welcome for whoever opens viebView for the first time. You can see it again from General."),
            ]),
            .init(kind: .better, notes: [
                L("Volume reaches much further down. The bar gets quieter faster, and its lower part has room for really quiet. On iPhone and iPad this goes for the buttons at the side, too. What you had set on the Mac sounds the same as before."),
                L("The sidebar’s entries fade away over a longer stretch, and just a little way under Settings."),
                L("Pages of the settings scroll away under the window’s top edge the way Apple’s own do, with their name in it."),
                L("Whether viebView may send you notifications is only asked when you turn them on, download something or request something, and it says what for."),
            ]),
            .init(kind: .fixed, notes: [
                L("The arrows to the previous and next episode on iPhone stood right on top of the picture. They’re up in the bar now, level with the back button."),
                L("Opening the sidebar in a small window, the page was cut off on the right and jumped at the end. It follows along now."),
            ]),
        ]),
        Release(version: "1.18.1", day: (2026, 12, 28), time: (3, 20), headline: "Solid posters", groups: [
            .init(kind: .fixed, notes: [
                "Swiping the big posters on Home, the one moving away turned see-through and lost its dark lower half. It stays solid now and slides behind the next one.",
            ]),
        ]),
        Release(version: "1.18.0", day: (2026, 12, 28), time: (2, 51), headline: "Now viebView", groups: [
            .init(kind: .new, notes: [
                "GlassFin is now called viebView, beside viebTune and viebBook. Everything stays as it was: your sign-ins, settings, downloads, and where you are in every film.",
                "Your own ratings. Give films, shows, seasons and episodes up to five stars, halves too, on their page or from their menu. They stand under posters and beside episodes, you can sort and filter by them, and Your Ratings shows everything you rated. One switch under Films & Shows turns all of it off.",
                "Up Next has a menu: right-click or hold the next episode, or press the three dots. From there you can mark it and everything after it as unwatched, rate the one you just saw, or go to its page. The countdown waits while the menu is open.",
                "Set Place in Show has a third choice: Unwatched from Here On.",
                "Seerr behind a sign-in page works: Cloudflare Access, Authelia, Authentik or a password on the web server. viebView opens the page in a small browser of its own, keeps the pass, renews it unseen where it can, and asks again only when it has to. A Cloudflare service token does it too.",
            ]),
            .init(kind: .better, notes: [
                "Something you watched before and are in the middle of again counts as in progress, without the tick, and its menu offers both Mark as Watched and Mark as Unwatched.",
                "Sorting your libraries on iPhone: the arrow on a banner turns into its handle, the banners keep their size, and the one you hold moves up and down under your finger while the page stays put.",
                "Pages on iPhone have the same four buttons in one line from the first moment. Everything else, the trailer too, is in the menu.",
                "In full screen the strip beside the camera is one plain colour, and the page comes out of that same colour below it. No more second shade over the sidebar.",
            ]),
            .init(kind: .fixed, notes: [
                "Some files that a Plex server refuses to hand out loaded forever. They now play as the original.",
                "No film waits without an end any more: if nothing comes in, viebView tries a new connection, a converted version and another server by itself, and then says so.",
                "Jumping or changing the sound while a film was still opening could leave it loading forever.",
                "Space showed its sign, but the film played on while the next episode was being counted down. Playing and pausing now always act on the film itself. Return starts the next episode, and so does Space once this one is over.",
                "Swiping back on the trackpad never happens over a row that scrolls sideways, and always does everywhere else.",
                "The buttons at the top right on iPhone wobbled when you changed tabs.",
            ]),
        ]),
        Release(version: "1.17.3", day: (2026, 12, 22), time: (11, 57), headline: "Soft Landing", groups: [
            .init(kind: .better, notes: [
                "The skip button answers in one smooth movement, with a ring that goes out evenly, and leaves the way it points.",
                "In full screen, posters passing under the top edge dissolve into the strip beside the camera instead of standing there as stripes. The sidebar keeps a clean edge up there.",
                "Esc empties the search field, and pressed again leaves it. In the sidebar and in the settings.",
            ]),
            .init(kind: .fixed, notes: [
                "Shrinking into the mini player, the picture went dark for a moment as it landed. Now it simply stays, and only the edge, the shadow and the buttons come softly.",
                "The preview over the timeline was stuck in one place. It's at the pointer again, and comes up there about its own middle.",
                "Going into full screen, the controls and their shade trailed behind the picture.",
                "The thin dark line under the camera's strip while the picture fills the screen: the strip has no hard edge any more.",
            ]),
        ]),
        Release(version: "1.17.2", day: (2026, 12, 22), time: (11, 22), headline: "The Whole Picture", groups: [
            .init(kind: .better, notes: [
                "Picture in Picture on the Mac now keeps its time bar right after every jump and speed change.",
                "While Picture in Picture is on, the mini player steps out of the way.",
            ]),
            .init(kind: .fixed, notes: [
                "Picture in Picture on the Mac was empty or showed only a corner of the film. It now shows the whole film, at any size of its window, also when it's paused.",
            ]),
        ]),
        Release(version: "1.17.1", day: (2026, 12, 22), time: (0, 30), headline: "Pressed", groups: [
            .init(kind: .better, notes: [
                "The skip button answers however you press it, with a click, Return or a shortcut: it gives a little, a ring goes out from it, and only then does it go.",
                "The mini player's title sits at the top left, with a darker edge behind it so it reads over any picture.",
                "Above the sidebar, the strip beside the camera now keeps the sidebar's sharp edge instead of a smudge.",
            ]),
            .init(kind: .fixed, notes: [
                "The mini player's buttons didn't come up when the pointer was over it.",
                "The preview over the timeline slid in from the left instead of appearing where the pointer is.",
                "The thin dark line where the camera's strip ends in full screen, also while the picture fills the screen.",
            ]),
        ]),
        Release(version: "1.17.0", day: (2026, 12, 22), time: (0, 25), headline: "After the Credits", groups: [
            .init(kind: .new, notes: [
                "Scenes after the credits are found from the episode’s preview pictures. Skipping the credits takes you to the scene instead of past it, and the episode isn’t over until it’s been shown.",
                "The mini player shows the show and episode at the top and the time above its bar, and has a right-click menu: full player, play or pause, jump, next episode, Picture in Picture, go to the show, stop.",
                "In full screen the strip beside the camera continues whatever page is below it, sidebar included, and follows along as you scroll or put the sidebar away.",
                "Shift with the arrow keys jumps twice your usual distance; Option with the arrow keys jumps five seconds either way.",
            ]),
            .init(kind: .better, notes: [
                "Up Next reads calmer, with no capitals shouting, and shows what you just watched under its picture. Pausing the countdown doesn’t move the button any more, and there’s one progress bar instead of two.",
                "Once the credits begin, the Up Next countdown starts by itself if you play on automatically. No more sitting on that screen until you press something.",
                "Making the player big again brings the glow back at once, also up beside the camera.",
                "Films whose pictures change size partway through change shape with them instead of staying boxed in the old one.",
                "Files with a kind of sound viebView can’t play are converted by the server instead of playing silently.",
                "On iPhone, switching the library to sorting moves everything smoothly into place.",
            ]),
            .init(kind: .fixed, notes: [
                "Picture in Picture on the Mac showed only a shifted corner of the film.",
                "A thin dark line along the bottom of the strip beside the camera in full screen.",
                "Less flashing when the player shrinks to the corner in full screen.",
                "Tooltips of the page behind no longer show through the mini player.",
            ]),
        ]),
        Release(version: "1.16.1", day: (2026, 12, 21), time: (22, 40), headline: "Gently Louder", groups: [
            .init(kind: .better, notes: [
                "Changing the volume glides there in a moment instead of jumping, also when you click somewhere along the bar, and muting or unmuting fades rather than cuts.",
            ]),
        ]),
        Release(version: "1.16.0", day: (2026, 12, 21), time: (22, 30), headline: "Ready Before You Are", groups: [
            .init(kind: .new, notes: [
                "While the next episode is announced, viebView already loads its beginning. Pressing Play Next, or letting the countdown run out, it’s there almost at once, without the card in between.",
            ]),
            .init(kind: .better, notes: [
                "Everything starts a little sooner: once enough was loaded, the player could wait up to half a second before noticing.",
                "The glow in the black bars meets the picture in one soft fade, without the two lines along its edge, and follows a cut right away instead of trailing for a few frames.",
            ]),
            .init(kind: .fixed, notes: [
                "Putting the next episode away to watch the credits, then going back a little, the episode stopped at its end and nothing came next. Now the next episode is offered again.",
                "Skipping credits to a scene could land a little into it, or past its start. Now it lands just before it.",
            ]),
        ]),
        Release(version: "1.15.0", day: (2026, 12, 21), time: (21, 52), headline: "Seen Everywhere", groups: [
            .init(kind: .new, notes: [
                "Shuffle comes along to your other devices: go on with a shuffled show on another device, and it picks up at the same episode, with the same ones still to come. Turned off on one, it’s off on all.",
                "Continue Watching shows what you just started on another device within seconds, also when you’d seen it all before. Plex tells viebView the moment something starts, and viebView shares what you began without waiting for the server.",
            ]),
            .init(kind: .better, notes: [
                "The countdown to the next episode runs smoothly, on the button and on its picture, instead of in steps.",
                "Skip buttons are there the moment the intro or credits begin, instead of a little after.",
                "A show you watched to the end before stays in Continue Watching with its next episode as you watch it again, also when you started it on another device.",
            ]),
            .init(kind: .fixed, notes: [
                "Coming back to viebView on iPhone, the last picture could be blocky for a moment. Now it’s the clean picture from before.",
            ]),
        ]),
        Release(version: "1.14.0", day: (2026, 12, 21), time: (19, 16), headline: "Still on Shuffle", groups: [
            .init(kind: .new, notes: [
                "Shuffle stays with a show. Close the player or quit viebView, and it goes on where it was, without repeating what already played, as long as the show is in Continue Watching or until you turn it off. A small “Shuffle Is On” tells you when you resume.",
                "“Continue in Order” while the next episode is announced: turns shuffle off and plays the episode that comes after this one.",
                "Scenes after or between the credits have their own colour in the timeline, and the button skips right to them. Where only Seerr knows of one, viebView tells you during the credits.",
            ]),
            .init(kind: .better, notes: [
                "With a scene still to come, the player stays big. The next episode is announced once that scene is over.",
            ]),
            .init(kind: .fixed, notes: [
                "Servers sometimes take a scene in the middle of a film for its credits. viebView no longer offers to skip it, or skips it by itself.",
            ]),
        ]),
        Release(version: "1.13.3", day: (2026, 12, 21), time: (18, 32), headline: "A Clean Start", groups: [
            .init(kind: .fixed, notes: [
                "The next episode could begin with the end of the last one: its credits stood there until the new picture was ready. Now it stays dark until the new episode really shows.",
                "In TV recordings (.ts), starting or jumping in the middle could show a picture from seconds later, standing still, until the film caught up with it. Now the right picture is there at once.",
            ]),
        ]),
        Release(version: "1.13.2", day: (2026, 12, 21), time: (18, 14), headline: "Nothing New from Seerr", groups: [
            .init(kind: .fixed, notes: [
                "“Seerr came along from your other devices” kept coming back, though nothing had changed. Your devices took the same link for a new one after every start. Now it’s only said when Seerr really is new on a device.",
            ]),
        ]),
        Release(version: "1.13.1", day: (2026, 12, 21), time: (17, 44), headline: "Part One, Part Two", groups: [
            .init(kind: .new, notes: [
                "Films that lie in several files play as one: one timeline over all of them, jumps anywhere, and from one file to the next without a pause. Your sound and subtitles are kept.",
                "What the device’s own video chip turns down is decoded by viebView itself. Only if that doesn’t work either is the server asked to convert it.",
            ]),
            .init(kind: .fixed, notes: [
                "Subtitle files in older character sets (Cyrillic, Greek, Central European, Hebrew, Arabic, Chinese, Japanese, Korean and more) show their letters instead of gibberish.",
                "When the quality changed while playing, a line of subtitles could go missing.",
                "A film in several files can’t be downloaded yet. It says so now, instead of saving only the first.",
            ]),
        ]),
        Release(version: "1.13.0", day: (2026, 12, 21), time: (17, 20), headline: "Plays What You’ve Got", groups: [
            .init(kind: .new, notes: [
                "Many more kinds of files play just as they are, without your server converting them: MPEG-2 from discs and television, VP9, ProRes, VC-1, old AVI, WMV and RealVideo files.",
                "Interlaced recordings are shown at their full smoothness, without comb lines.",
                "After a film, or the last episode there is, the player closes by itself.",
            ]),
            .init(kind: .better, notes: [
                "Less work for the graphics chip in full screen, while the next episode is announced and with the light in the bars.",
                "The preview above the timeline glides down as smoothly as it goes up when you change the speed of the search.",
                "Shrinking to the mini player no longer blinks.",
            ]),
            .init(kind: .fixed, notes: [
                "Discs and recordings with squeezed pixels show in their right shape, and videos filmed on a phone the right way up.",
                "Recordings whose clock starts over in the middle play to the end. Before, they stopped there.",
                "Files whose picture and sound aren’t the same length, or with a long hole in the sound, play on to the end.",
                "The colours of older films that don’t say how they were made.",
            ]),
        ]),
        Release(version: "1.12.2", day: (2026, 12, 21), time: (16, 41), headline: "Paused Means Paused", groups: [
            .init(kind: .fixed, notes: [
                "Paused in the credits, the next episode could begin by itself: viebView took your own watching for another device’s. Now nothing starts while it’s paused.",
                "Between two episodes, pause in the mini player holds the countdown.",
                "Subtitles stored compressed inside MKV files are found and shown.",
            ]),
        ]),
        Release(version: "1.12.1", day: (2026, 12, 21), time: (16, 18), headline: "No More Crackle", groups: [
            .init(kind: .fixed, notes: [
                "A fine crackle behind the sound, in episodes and films whose file rounds its times (often MKV with AAC). The pieces of sound now join without tiny holes between them.",
                "Loud moments in surround sound mixed down to two channels, or turned up by “Normalize Volume”, are held back smoothly instead of being cut off. The volume also evens out without small steps.",
                "At higher speeds, the volume was evened out twice, which made some things too quiet and others too loud.",
                "Pressing something in the player’s settings is felt once, not twice.",
            ]),
        ]),
        Release(version: "1.12.0", day: (2026, 12, 21), time: (15, 55), headline: "Now You See It", groups: [
            .init(kind: .new, notes: [
                "Search in Settings. Type what you’re after in your own words (“dark mode”, “ambilight”, “wifi”), even misspelt. A click leads straight to the setting, also inside a sheet, and it lights up for a moment. ⌘F gets you there, the arrow keys and return do the rest.",
                "Recaps have their own setting beside intros, so they can always be skipped at once. It works where the server or the file marks them.",
                "Theme music for films too, where your server has some.",
            ]),
            .init(kind: .better, notes: [
                "From list to grid and back, everything moves: pictures fly to their new place and take their titles along. In libraries, in the history and in a season’s episodes.",
                "Theme music goes round without a gap, instead of fading out and in again.",
                "Faster playback is no longer quieter. Rain, crowds and music keep their level, and voices get a little louder and clearer with the speed.",
                "Simpler names in Settings, and explanations only where they’re needed.",
                "The text beside an episode has the full width and stays put when the pointer comes near.",
                "In the grid, episodes you haven’t seen show an empty ring instead of a checkmark, and only under the pointer.",
            ]),
            .init(kind: .fixed, notes: [
                "Turning Surround Sound off had no effect.",
                "In the history, switching between a week and the whole show made the lines jump and overlap.",
            ]),
        ]),
        Release(version: "1.11.0", day: (2026, 12, 21), time: (15, 5), headline: "Once More, from the Top", groups: [
            .init(kind: .new, notes: [
                "Shuffle, for a show, a season, a library or a collection. Nothing comes twice until all of it has been, and Next and automatic play go on shuffling. With only some of it seen, it asks whether to stay with what’s new to you. Turn it off or on again in the player’s settings.",
                "Watching something again: starting a show, a season or an episode you’ve already seen, viebView asks whether to mark it as unwatched from there on. If you’d rather not, the next episode still stays in Continue Watching (Settings, Next Up).",
                "Theme music: a show’s title music, softly, while you’re on its pages. It goes on from page to page, fades when you leave, and picks up where it was if you’re back soon. Off to begin with, with its own volume, in Settings under Films & Shows.",
                "Dragging along the timeline shows where the video is, and rests there with a small tap when you come near. Let go, and nothing has changed: a way to cancel on iPhone too.",
                "The arrows on an episode’s page go on into the next season.",
                "Leaving the app or locking the iPhone pauses. Press play on the lock screen or your headphones, and it goes on from there with the sound alone. Leave from the mini player, and it goes on in Picture in Picture. You can turn pausing off in Settings, Player.",
                "Watch upright on iPhone, if you turn it on in Settings, Player: the player goes the way you hold the phone, with everything laid out for it. With the rotation lock on, swipe up on the picture to turn it.",
            ]),
            .init(kind: .better, notes: [
                "The next episode’s announcement on iPhone shows both: the one that’s ending, small, and the next one, big, in the middle of the room there is.",
                "From one episode or season to the next, the page stays where it is. Only what’s different changes: the picture, the numbers, the title, the text and who’s in it.",
                "The history, tidied up: one poster for each show, its episodes beside it with their own pictures, and covers by season with how many episodes and when. A click shows everything you watched of it.",
                "Specials no longer count when it comes to whether you’ve seen a show, and never play by themselves. Pick one, and it plays.",
                "Settings in a new order, on the Mac and on iPhone. Whatever a choice adds or takes away glides there.",
                "When the sleep timer ends, the sound fades out more gently and the picture only darkens. Close the player, keep watching, or just put the card away.",
                "After Skip Intro there’s no button back any more, and it always lands at the intro’s end, wherever you pressed it.",
                "In the player’s settings, the lines beside the row under the pointer step aside.",
                "A short hiccup of the server is tried again quietly before an error is shown.",
            ]),
            .init(kind: .fixed, notes: [
                "Coming back from the mini player on iPhone, the player could stay upright with its buttons pushed off the screen. It now turns in one movement, and everything stays in its place.",
                "Picture in Picture showed the wrong position on its bar.",
                "On iPhone, longer lists in the player’s settings were cut off hard at the top.",
                "Coming back from the mini player in full screen, the strip beside the camera could be darker than the rest.",
            ]),
        ]),
        Release(version: "1.10.1", day: (2026, 12, 21), time: (13, 39), headline: "Full Size", groups: [
            .init(kind: .better, notes: [
                "Dragging along the timeline on the Mac: press Esc, and it all goes back to where the video is. It plays on the whole time, and nothing jumps.",
                "While you hold the mouse down, the time and the subtitles go on too.",
            ]),
            .init(kind: .fixed, notes: [
                "The picture could stay small in a corner of the player after the next episode had been announced, for example when you closed the player there and started something else. It now always returns to full size.",
            ]),
        ]),
        Release(version: "1.10.0", day: (2026, 12, 21), time: (13, 23), headline: "Skip It", groups: [
            .init(kind: .new, notes: [
                "Skip Intro where the server has nothing to offer: viebView compares the sound of two episodes and finds the title music they share. That takes a few seconds, is done once per episode, and is ready before the next one starts. Never on mobile data, and you can turn it off in Settings, Playback.",
            ]),
            .init(kind: .better, notes: [
                "Continue Watching starts with what you watched last, also when its next episode hasn’t begun yet. The big picture on Home follows.",
                "If you close the announcement of the next episode, or have it turned off, the credits show a Next Episode button instead.",
            ]),
            .init(kind: .fixed, notes: [
                "Skip Intro and the credits could be missing altogether, because a Plex server doesn’t give the times to every account. If someone who gets them is signed in on this device too, they now show for everyone here.",
                "In full screen with the sidebar open, a grey bar lay across the top of the page.",
            ]),
        ]),
        Release(version: "1.9.3", day: (2026, 12, 21), time: (12, 5), headline: "In Sight", groups: [
            .init(kind: .better, notes: [
                "Finding an exact spot on the iPhone: the preview no longer leaves the screen when you drag up. At the top it makes way beside your finger, with the picture, the time and the speed in full view.",
                "Dragging up to go finer, the spot stays where it is until you move sideways again: first choose how fine, then where.",
                "The mini player goes to the corner you move it to and stops there, also when you catch it while it’s still moving.",
                "Settings on the iPhone: a closed list shows just the choice, no longer with an icon squeezed against it.",
                "The finer you drag, the finer the preview: from quarter speed on it shows the video’s own frames instead of one picture every few seconds. (Not while the server converts the video.)",
                "Sorting shelves or the sidebar on the Mac: press Esc while dragging, and it glides back to where it was.",
                "Small marks on the line show where each finer step began, and the other buttons step aside until you let go.",
            ]),
        ]),
        Release(version: "1.9.2", day: (2026, 12, 21), time: (11, 24), headline: "One Movement", groups: [
            .init(kind: .better, notes: [
                "When the next episode is announced, the credits glide aside in one movement, and the next one comes in once there’s room. “Watch Credits” brings them back the same way.",
                "Esc on that screen closes the player. The close button, the mini player and Picture in Picture stay at the top there, on the iPhone too.",
                "In the mini player, the next episode starts in the mini player.",
            ]),
            .init(kind: .fixed, notes: [
                "On to the next episode, the picture no longer grows and shrinks on the way: it goes dark for a moment, and the next one is there.",
                "The white frame no longer flashes up before the picture is in it, or around the window’s edge.",
            ]),
        ]),
        Release(version: "1.9.1", day: (2026, 12, 21), time: (11, 7), headline: "Side by Side", groups: [
            .init(kind: .better, notes: [
                "“What’s the Same” under Accounts opens with a click anywhere on its row, and shows what goes along and what stays side by side.",
                "In the player on the Mac, the arrows now fill the window with the picture, and the frame beside them gives the window the picture’s shape.",
                "Point at a button in the player, and it tells the key for it: the one that’s set right now, yours if you changed it.",
            ]),
            .init(kind: .fixed, notes: [
                "On the iPhone, the bar in the player stays where it is when the episodes or chapters open, instead of sliding down to the edge of the screen.",
                "No more blue box behind the AirPlay symbol on the iPhone.",
                "Seerr stays linked to your own server. If the link was lost, it comes back from your other devices by itself; otherwise link it once more under Requests.",
            ]),
        ]),
        Release(version: "1.9.0", day: (2026, 12, 21), time: (10, 28), headline: "Hand in Hand", groups: [
            .init(kind: .new, notes: [
                "The accounts you’ve added, and Seerr, come along to your other devices. They’re locked: a new device shows a code, and opens them once you allow it on one that has them.",
                "Remove an account here only, or on all devices.",
            ]),
            .init(kind: .better, notes: [
                "What you change on one device shows on the others within seconds, no longer after minutes.",
                "One switch for everything: “Same on All Your Devices”. “What’s the Same” below it lists what goes along.",
                "Light or dark, subtitle size, ambient light and loudness now stay as they are on each device. Subtitle delays and keyboard shortcuts go along instead.",
            ]),
            .init(kind: .fixed, notes: [
                "Adding a Plex account on the Mac did nothing with some browsers. The sign-in page now has a window of its own, and your films stay where they are meanwhile.",
            ]),
        ]),
        Release(version: "1.8.1", day: (2026, 12, 21), time: (10, 16), headline: "Doors That Open", groups: [
            .init(kind: .fixed, notes: [
                "On the Mac, “Accounts…” in the switcher, “Download Settings…” and “Link Seerr…” open Settings again.",
            ]),
        ]),
        Release(version: "1.8.0", day: (2026, 12, 21), time: (4, 30), headline: "In Step", groups: [
            .init(kind: .new, notes: [
                "Subtitles too early or too late? “Match to the Voices” in the player’s subtitle settings listens for where people talk and moves the words there. The film remembers it.",
                "The same settings on all your devices: Home, pinned libraries, languages, playback and looks, kept by your own server. Switch it on under Accounts on each device.",
            ]),
            .init(kind: .better, notes: [
                "Subtitles can be moved by up to 30 seconds either way, and each film keeps its own delay.",
                "Playback details on the iPhone are smaller and stay clear of the pause button and the bar.",
            ]),
            .init(kind: .fixed, notes: [
                "On the iPhone, the arrows between seasons and episodes no longer touch the picture below them.",
            ]),
        ]),
        Release(version: "1.7.0", day: (2026, 12, 21), time: (4, 6), headline: "Together", groups: [
            .init(kind: .new, notes: [
                "Several people: everyone with their own account, history, Home, watchlist and languages. Switch at the bottom of the sidebar, or with the picture beside the gear on the iPhone. The members of your Plex Home are there already.",
                "Add someone else's Plex or Jellyfin account under Settings › Accounts, or another account whose films and shows join yours.",
                "Several servers as one: one library for all of them, everything there once, with the seasons and episodes only another server has filled in.",
                "Playing picks the copy with your language and the best picture. “Play From” in the menus, or Quality in the player, picks a server by hand.",
                "The player offers the languages of every copy. One that only another server has goes on there, from the same moment.",
                "A server that goes away in the middle of a film: it plays on from another one that has it.",
                "Where you stopped and what you've seen is told to every server that has it.",
                "What only another server has bears its first letter, and its name on the page. Your default server bears none.",
            ]),
        ]),
        Release(version: "1.6.0", day: (2026, 12, 21), time: (3, 29), headline: "Downloads", groups: [
            .init(kind: .new, notes: [
                "Download films, episodes, seasons and whole shows, from the button beside Play or any menu. For shows: everything, what you haven't seen, or always the next few episodes, which keeps itself filled as you watch.",
                "The server's own file, or a smaller version from High to Tiny, with its size shown before you choose.",
                "Downloads carry on where they stopped when the connection drops, the app closes or the server goes away, and try again by themselves. Original files keep coming with the app closed.",
                "The Downloads page, in the sidebar and in the iPhone's Library: what's on its way, how fast and how long still, and what's here with its size.",
                "Download What's Next to Watch, in Settings: the next episodes from Continue Watching and the films you've begun come by themselves, up to a size you set, and go again some time after you've watched them.",
                "Without a connection the whole app goes on with what's downloaded: Home, libraries, pages, pictures, subtitles, chapters and the next episode. Where you got to is told to your server once it's back.",
                "Offline Mode shows only what's on this device, whether or not there's a connection.",
                "A badge tells whether it's you or your server that's offline. It can be switched off.",
                "Notifications for finished downloads: all, only the ones you picked yourself, or none.",
            ]),
        ]),
        Release(version: "1.5.0", day: (2026, 12, 21), time: (2, 47), headline: "Trailers & Extras", groups: [
            .init(kind: .new, notes: [
                "Trailers and extras on the pages of films and shows: your server's own and Plex's, played in viebView's player. The clapperboard beside Play starts the trailer, the shelf's title opens all of them, sorted into trailers, behind the scenes, interviews and deleted scenes. Trailers from the Internet can be switched off under Pages.",
                "In the player's info for the curious, a graph of the last minute and a half: the connection's speed against what the film needs, how much is in hand, and dropped frames.",
            ]),
            .init(kind: .better, notes: [
                "The light around the picture is made once for every picture of the film instead of sixty times a second, and no longer keeps the app from answering while it does: far less work for the Mac and the iPhone.",
                "Into full screen and out of it, the library behind the player no longer rearranges itself on the way.",
            ]),
            .init(kind: .fixed, notes: [
                "Command-Tab goes to viebView in full screen, also with switching Spaces turned off in System Settings.",
                "With the picture up beside the camera, the menu bar shows as soon as macOS brings it, and stays for as long as it's there, also with another app's menu open.",
            ]),
        ]),
        Release(version: "1.4.4", day: (2026, 12, 21), time: (1, 16), headline: "Fine Scrubbing", groups: [
            .init(kind: .new, notes: [
                "Dragging along the timeline, move up away from it to go slower: Quarter Speed, then Fine, then Very Fine, each one felt as you cross into it and again as you come back. The knob narrows to a line, the time shows tenths, and back down it catches up with your finger as you move.",
                "Previous goes back to the start of the episode first, and to the one before when you're already near the start.",
            ]),
            .init(kind: .better, notes: [
                "Return To appears only after bigger moves, like chapters, the timeline and Previous, not after arrow keys or double taps. Once used it goes away rather than offering to undo itself.",
                "The episode info in the iPhone player uses the full height at the side, over the controls, with its own close button.",
            ]),
        ]),
        Release(version: "1.4.3", day: (2026, 12, 21), time: (1, 6), headline: "History, Tidier", groups: [
            .init(kind: .new, notes: [
                "In History's covers, a cover with several episodes opens to show each of them, with when you watched it.",
                "Films in History's list show their year, length, kind, rating and what they're about.",
                "In the player's info, the show, the episode and the people lead to their pages, with the film going on in the mini player.",
            ]),
            .init(kind: .better, notes: [
                "History on the iPhone: rows are taller and stand apart, and a row held for its menu keeps its background. Films, Episodes and the layout button no longer crowd the title.",
                "Sorting pinned libraries on the iPhone: they move only up and down, by their handles.",
                "The episodes drawer in the player is no taller than its pictures, and pictures at its sides fade out.",
                "In full screen the shade at the top fades exactly with the strip beside the camera, with no edge between them.",
            ]),
        ]),
        Release(version: "1.4.2", day: (2026, 12, 21), time: (0, 41), headline: "Find Subtitles", groups: [
            .init(kind: .new, notes: [
                "Find Subtitles, under Subtitles in the player: the server's subtitle providers searched in your languages, the best fit first, with how well each matches. Picked, it's fetched to the server beside the file and switched on.",
                "Fill the Window: the picture can be cropped to fill a window too, not only the screen.",
            ]),
            .init(kind: .better, notes: [
                "Jumping around in a converted film plays from what's already here, without the server starting again: skips, going back after a break, and playing on after a long pause.",
                "The light in the bars no longer shows the film's grain drawn out, nor a speckle of its own.",
                "Filling the screen, the soft edge between picture and light goes as the picture grows, instead of leaving a hard line.",
                "Resizing the window, the light keeps up with the picture.",
            ]),
            .init(kind: .fixed, notes: [
                "In full screen the player's buttons along the top can be clicked again.",
            ]),
        ]),
        Release(version: "1.4.1", day: (2026, 12, 21), time: (0, 22), headline: "Chapters", groups: [
            .init(kind: .better, notes: [
                "The Chapters button in the player shows a strip of scenes, like the drawer it opens, instead of a list.",
            ]),
        ]),
        Release(version: "1.4.0", day: (2026, 12, 21), time: (0, 16), headline: "Smoother Everywhere", groups: [
            .init(kind: .new, notes: [
                "Even Out Loudness, in Settings › Playback: films and episodes play at about the same volume. Each is learnt as it plays and remembered, and a show's next episode starts at the right level.",
                "The light in the bars is now the picture itself carried on, blurred more the further out, and fades in softly when playback starts.",
                "History can be a grid of covers too, and a show's episodes on the same day are grouped together.",
                "Long descriptions open in a reader of their own: Read More. A film's or episode's All File Details shows every stream, with codec, HDR, channels and more.",
                "Pages for films, shows and people move as you scroll: the picture stretches when pulled, the title fades upwards. A person's page has a backdrop from their best-known work.",
                "In the player, the season, episode and show in the title each open their page, with the film going on in the mini player.",
                "Quality reads in plain words: Low, Good, High, Very High, with how much an hour takes.",
                "Audio is always in the player settings, with which track it is, even when there's only one. Switching eases the sound over instead of cutting.",
                "Controls also hide while paused after a few seconds (Settings › Playback can turn this off).",
                "The sidebar is in parts: Browse, your libraries, and collections. History sits under Watchlist.",
            ]),
            .init(kind: .better, notes: [
                "Menus are in sections with icons: playing, progress, your lists, and where to go.",
                "Pages change in turn instead of showing both at once; stepping between episodes no longer slides things in from above.",
                "Swiping back dims the page instead of showing an empty strip, and no longer moves the cards at the top or a row scrolled sideways.",
                "On the Mac a wide card opens its page; the play button on it plays.",
                "In the episodes drawer a bar shows only for what's part watched, or where you are in what's playing; watched ones have a tick. Specials come last and look a little apart, and many seasons scroll inside the drawer.",
            ]),
            .init(kind: .fixed, notes: [
                "An episode without a picture of its own shows the show's instead of a blank.",
                "The play button no longer sits over the progress bar on cards.",
                "The “Back to” button no longer overlaps the chapters or episodes drawer.",
            ]),
        ]),
        Release(version: "1.3.3", day: (2026, 12, 20), time: (23, 40), headline: "History", groups: [
            .init(kind: .new, notes: [
                "History, in the sidebar and in Library on the iPhone: everything you watched, day by day, with the time. Films and episodes can be shown on their own.",
                "Remove from Continue Watching, in the menu of anything on it. It stays off until you play it again, here or anywhere else.",
                "Settings › Pages: how long Continue Watching keeps things, and how many at most. Whatever your server is set to.",
                "Mark as Watched and Mark as Unwatched are both there for what you've partly seen. For a whole show or season you're asked first, with how many episodes it is.",
            ]),
            .init(kind: .fixed, notes: [
                "The watched tick and episode count on posters no longer start solid and then fade to see-through.",
                "In full screen the bar at the top no longer shows as a grey band: the page runs up under it, as in a window.",
            ]),
        ]),
        Release(version: "1.3.2", day: (2026, 12, 20), time: (23, 24), headline: "Episodes", groups: [
            .init(kind: .new, notes: [
                "An episode's page shows the episode's own picture, with how far you got and how many minutes are left, or that you've watched it. The show's poster sits in its corner and opens the show.",
                "Season and episode have a bigger line of their own above the title; click the season to go to it.",
                "Previous and next buttons at the top of an episode's page, and of a season's, go one along without going back to the list.",
                "Further down, the rest of the season scrolls to this episode and rings it.",
                "Episodes can be shown as a grid of large pictures, with a bit of what happens. The switch is beside the list's heading; the episodes glide from one arrangement to the other.",
                "Cast & Crew opens a page with everyone, cast and crew on their own tabs.",
            ]),
            .init(kind: .better, notes: [
                "Details are split into About and File, side by side where there's room.",
                "On the iPhone, when the buttons don't all fit on one line, the main one goes on top and the others sit together under it.",
            ]),
        ]),
        Release(version: "1.3.1", day: (2026, 12, 20), time: (23, 10), headline: "People", groups: [
            .init(kind: .new, notes: [
                "A person's page tells who they are: what they're known for, when and where they were born, and their story. With Seerr linked, it comes from The Movie Database.",
                "Below it, everything they made, on a tab for each thing they did: acting, appearances, directing, writing and so on, newest first. What you have is in bold; the rest opens in Requests.",
                "Their films and shows in your libraries are in rows of their own, with how many episodes they're in. Shows they only visit have a row of the first episode with them.",
            ]),
            .init(kind: .better, notes: [
                "On the iPhone, the page scrolls from on the big cards at the top of Home too. Only a finger going sideways moves the cards; taps and long presses stay taps and long presses.",
                "On the iPhone, episodes have their picture across the screen and the words under it.",
                "Every episode has a round info button for its page, always there, since the rest of the row plays it.",
                "Episodes you're watching again show how far you got, as the others do.",
            ]),
            .init(kind: .fixed, notes: [
                "On the iPhone, the buttons on a page stood one above the other once Resume showed how far you'd got. They sit side by side again and only go on to a second line when they don't fit.",
                "A person's page ran off the side of the iPhone's screen.",
            ]),
        ]),
        Release(version: "1.3.0", day: (2026, 12, 20), time: (22, 57), headline: "Sleep, HDR and a server that's away", groups: [
            .init(kind: .new, notes: [
                "HDR, with a switch in Settings → Playback. Off, HDR films are shown in standard range, toned down by the system.",
                "When the sleep timer goes off, a card says so, even if you'd already paused. Space or Return keeps watching, Esc closes.",
                "The sleep timer can stop at the end of this chapter, after one more, or after three more.",
                "“Still watching?” after a number of episodes in a row, if you like: Settings → Playback.",
                "Right-click an episode: Watched Up to Here, or Continue from Here. Everything after it becomes unwatched.",
                "A badge says when the server can't be reached, and whether it's your connection or the server. Click it for the details, or turn it off in Settings → Appearance.",
                "Swipe right with two fingers on the trackpad to go back from a page, as in Safari.",
                "Resume shows how far you got and how many minutes are left.",
                "Specials have a row of their own on a show's page instead of sitting in front of season 1.",
                "Click the show's name on the big card at the top of Home or in the player to open the show.",
            ]),
            .init(kind: .better, notes: [
                "Files the server won't send whole are now repackaged by the server at full quality, which starts in about a second, instead of being converted down.",
                "Jumping around in a converted video no longer runs into the server's limit on conversions: it keeps using the same one.",
                "A playback error is tried again up to three times by itself, and Return tries again.",
                "The strip beside the camera in full screen fades in and out instead of popping.",
                "Play and Resume are as white as the tick next to them.",
                "The preview picture above the timeline has corners that run alongside its frame.",
            ]),
            .init(kind: .fixed, notes: [
                "Skipping or pausing in some shows ended with “The server stopped the conversion (400)”.",
                "A conversion that never started kept the player waiting: it's now given up after 12 seconds and started afresh.",
                "Resume on a show you'd watched before played the episode from the start.",
                "Pages could be pushed sideways with the trackpad.",
            ]),
        ]),
        Release(version: "1.2.10", day: (2026, 12, 20), time: (20, 15), headline: "Fill the screen", groups: [
            .init(kind: .new, notes: [
                "Fill the Screen on the Mac: the picture is cropped so there are no bars, up beside the camera too. Press Z, pinch on the trackpad, or use the button at the top in full screen.",
                "The mini player listens to the arrow keys (jump and volume), to , and . for single frames and to M, wherever you are in the app unless you're typing.",
            ]),
            .init(kind: .better, notes: [
                "Play and pause shrink and blur into each other again, without the press getting in the way.",
                "The big sign in the middle comes with a click on the picture or the space bar, no longer with the button in the bar.",
                "Jumping shows a single arrow that glides off with each press.",
                "On the Mac, the player shrinks into the mini player and grows out of it in one move, instead of the two fading through each other.",
            ]),
            .init(kind: .fixed, notes: [
                "In full screen with the notch area on, the menu bar appears at once again.",
                "⌘W closes the settings when they're in front, not the player behind them.",
            ]),
        ]),
        Release(version: "1.2.9", day: (2026, 12, 20), time: (19, 22), headline: "Up beside the camera", groups: [
            .init(kind: .fixed, notes: [
                "In full screen on a Mac with a camera notch, the light beside the camera can be seen at last. macOS had laid a black band over it.",
            ]),
        ]),
        Release(version: "1.2.8", day: (2026, 12, 20), time: (19, 15), headline: "Clear at any speed", groups: [
            .init(kind: .better, notes: [
                "Voices are easier to understand at higher speeds, above all past 2×. viebView now speeds the sound up itself, in a way made for speech.",
                "Changing the speed goes over with a short fade.",
            ]),
        ]),
        Release(version: "1.2.7", day: (2026, 12, 20), time: (19, 4), headline: "Frame by frame", groups: [
            .init(kind: .new, notes: [
                "Go through a film frame by frame on the Mac: , for one back and . for one ahead, with ⇧ for ten. You can change the keys in the settings.",
                "Jump with the arrow keys, and how far and which way shows briefly at that side. Several in a row add up.",
            ]),
            .init(kind: .better, notes: [
                "Play and pause turn into each other as one shape, in step with the press.",
                "Icons of open panels fill in with a soft fade, in place.",
                "On a film's or show's page, the title stands at the foot of the poster, right above the buttons.",
                "Changing the speed has no key any more, unless you give it one in the settings.",
            ]),
            .init(kind: .fixed, notes: [
                "In full screen, the light meant for beside the camera no longer lies over the player's top buttons.",
            ]),
        ]),
        Release(version: "1.2.6", day: (2026, 12, 20), time: (18, 33), headline: "Softer moves", groups: [
            .init(kind: .new, notes: [
                "The space bar pauses and plays in the mini player, too.",
                "A show without intro marks of its own still gets Skip Intro when its chapters name one.",
            ]),
            .init(kind: .better, notes: [
                "Pause and play act at once, with a short, soft fade of the sound.",
                "The speaker stays still while the volume changes: its waves draw in and out one by one, and a slash is drawn across for mute.",
                "The up and down keys make the volume bar glide.",
                "From the mini player to the big one and back, the film stays in the picture. It left a black box behind.",
                "Episodes and insights come in softly, close to where they end up.",
                "Another season fades in already at the right episode.",
                "The icon of an open panel is filled, and the player's buttons have no disc behind them.",
                "The shades behind the controls, on cards and on pages fade out softly, with no edge where they end.",
                "The way back after a jump lines up with the player's bar, and the time it has left runs round its arrow.",
            ]),
            .init(kind: .fixed, notes: [
                "Bright posters no longer show as a thin line around the dark edge of their card.",
                "Labels of the pages behind no longer pop up over the film.",
            ]),
        ]),
        Release(version: "1.2.5", day: (2026, 12, 20), time: (17, 46), headline: "More room", groups: [
            .init(kind: .better, notes: [
                "On the Mac, the volume in the player's bar is only a speaker now. Click it for the slider. The time line gets the room.",
                "The mini player's buttons are bigger.",
                "Play turns into pause much quicker.",
                "Click the time at the end of the bar, and its digits roll over into the other one.",
                "Library names stand on a darker shade, so they read over bright posters.",
            ]),
            .init(kind: .fixed, notes: [
                "Pages in the playback settings fade in place instead of sliding in from the side, and no scroll bar flashes up beside them.",
                "Opening one of the player's bubbles while another was open closed both.",
            ]),
        ]),
        Release(version: "1.2.4", day: (2026, 12, 20), time: (17, 31), headline: "To the very edge", groups: [
            .init(kind: .better, notes: [
                "The light around the picture is there for the thinnest bars, too. They used to stay black until they were wide enough.",
                "A gap of a single point at the edge is covered by the picture.",
            ]),
            .init(kind: .fixed, notes: [
                "Another go at the white fringe along the window's edge on the Mac when the picture fills it exactly: the film is now drawn the same way as with bars, where it never showed.",
            ]),
        ]),
        Release(version: "1.2.3", day: (2026, 12, 20), time: (17, 21), headline: "Finds its way back", groups: [
            .init(kind: .better, notes: [
                "When the server can't be reached, the player looks for it again by itself and goes on where you were. Try Again now works in every case, too.",
                "On another network, what's playing moves over to the server's new address.",
                "The first search no longer holds the page still for a moment.",
                "The sign in the middle after play or pause grows in instead of just appearing.",
                "The time line grows and shrinks smoothly when you point at it.",
                "In the big picture on Home, the line and the time left end where the buttons below them do.",
            ]),
            .init(kind: .fixed, notes: [
                "After a long pause, or with the phone asleep meanwhile, one dropped connection was enough for an error.",
                "Changing headphones could leave a film without sound for a while.",
                "A small gap between where you are and what's loaded on the time line.",
                "On the Mac, Fit Window to Picture resizes in small steps, against the screen going black for a moment.",
                "In the playback settings, two pages showed through each other while they changed.",
            ]),
        ]),
        Release(version: "1.2.2", day: (2026, 12, 20), time: (16, 39), headline: "Stops when your AirPods come out", groups: [
            .init(kind: .new, notes: [
                "What's playing shows on the Lock Screen and in Control Center, and the buttons on headphones and the keyboard's play key pause it and play on.",
            ]),
            .init(kind: .fixed, notes: [
                "Taking out your AirPods, or unplugging or losing any headphones, pauses instead of playing on through the speakers.",
                "On iPhone, a call pauses what you're watching, and it goes on afterwards.",
            ]),
        ]),
        Release(version: "1.2.1", day: (2026, 12, 20), time: (15, 32), headline: "Smooth from one to the next", groups: [
            .init(kind: .better, notes: [
                "Show Another swaps in the new pick with its picture already there, fading over the old one, instead of a blank card in between.",
            ]),
            .init(kind: .fixed, notes: [
                "Letting go of a pick, or clicking one at the side, no longer shows its sign and its title half there at the same time while it slides in.",
                "The colours at the top of Home were missing when the app opened, until you left the page and came back.",
            ]),
        ]),
        Release(version: "1.2.0", day: (2026, 12, 20), time: (15, 17), headline: "Three to choose from", groups: [
            .init(kind: .new, notes: [
                "Big Picture at the top of Home: what you're watching, a pick to discover and one from your watchlist, side by side. Swipe between them, also with two fingers on a Mac's trackpad, and feel each one pass.",
                "Show Another: press and hold one of the picks, or right-click it, for a different one.",
                "Skip back and ahead each have their own length in Settings, 15 and 30 seconds to begin with.",
            ]),
            .init(kind: .better, notes: [
                "The little signs on the picks at the sides are frosted, like the card's buttons.",
                "Picks stay until they've really been watched: starting one for a moment doesn't take it away.",
                "Sorting stays as you set it, for every library and list, also after a restart.",
                "Recently Added in show libraries lists each show once, where its newest episode is.",
                "Sound fades out and in when you jump, skip or change episode, instead of cutting off.",
                "The mini player's buttons are bigger on iPhone and answer at once.",
                "On iPhone, titles, Settings and Requests sit where they do in viebOmatics.",
                "Add Shelf and Back to Standard stay at hand at the bottom of the Home editor, and a new shelf's preview looks like what it'll show.",
                "If an episode doesn't start, it's tried again by itself.",
            ]),
            .init(kind: .fixed, notes: [
                "Swiping fast through the picks could buzz without end, or leave all three out of sight.",
                "On a Mac's trackpad the click of the next pick is felt again: as your fingers go far enough for it, not once they've lifted.",
                "Moving from one pick to the next, the words of the two no longer lie over each other halfway.",
                "The bottom of a pick flickered while swiping.",
                "Shelves being removed left traces behind while they went.",
                "The title while a film loads wasn't centered.",
            ]),
        ]),
        Release(version: "1.1.0", day: (2026, 12, 19), time: (14, 0), headline: "Ask for what's missing", groups: [
            .init(kind: .new, notes: [
                "Seerr: link it in Settings, then request films and whole shows or just the missing seasons, from search, the Requests page or any title's menu.",
                "A new icon: a ticket, in Liquid Glass.",
                "Playback details: the file, its codecs, the connection and dropped frames, behind the i button.",
                "Fit the window to the picture: about the same size, without the black bars.",
                "On iPhone, double tap the left or right side to jump back or ahead; tap once for the controls and a pause button in the middle.",
                "On iPad, a sidebar with your libraries and collections, as on the Mac.",
            ]),
            .init(kind: .better, notes: [
                "Playback settings, now with subtitles and audio, sorted into pages, and up at the top so the bar has room.",
                "A click on the picture pauses and plays; a double click is full screen.",
                "Up Next shows what you watched and what's coming side by side.",
                "Previous and next episode buttons stay in place, dimmed when there's nothing there.",
            ]),
            .init(kind: .fixed, notes: [
                "Home sometimes stayed empty after starting.",
                "A grey band above the picture in full screen.",
                "The jump-back button's text could smear while it counted down.",
                "Cast pictures were cut off at the top when pointed at.",
            ]),
        ]),
        Release(version: "1.0.0", day: (2026, 12, 18), time: (12, 0), headline: "Your films and shows, beautifully", groups: [
            .init(kind: .new, notes: [
                "Plex and Jellyfin libraries side by side, with rich sorting and filters: genre, decade, age rating, resolution, HDR, studio and country.",
                "A player of its own: hardware decoding, every audio and subtitle track, chapters, skip intro and credits, scrub previews and statistics.",
                "Automatic quality that looks ahead: it plays the original whenever the connection allows, and switches seamlessly, without a pause, when it doesn't.",
                "Languages: say which you speak, in order. Audio follows the original or your language; subtitles appear only for what you don't understand.",
                "Jumped by accident? A button to go back stays for a while after every jump.",
            ]),
        ]),
    ]
}
