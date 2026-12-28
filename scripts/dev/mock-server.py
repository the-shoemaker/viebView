#!/usr/bin/env python3
"""A small Plex Media Server stand-in for developing viebView.

Serves a made-up library (films and shows) over the test media from make-media.sh, with
range requests, HLS conversions made by ffmpeg, subtitles, scrub pictures, markers and chapters.
The connection can be slowed down: /dev/net?kbps=3000&chaos=0.3 (kbps=0: unlimited).

    python3 scripts/dev/mock-server.py [port]
    VIEBVIEW_SERVER=http://127.0.0.1:32410 .build/debug/viebView
"""
import glob, hashlib, json, os, random, re, shutil, struct, subprocess, sys, tempfile, threading, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
MEDIA = os.environ.get("VIEBVIEW_MEDIA") or os.path.expanduser("~/Library/Caches/viebView-build/mock")
ART = os.path.join(MEDIA, "art")
WORK = os.path.join(tempfile.gettempdir(), "viebview-mock")
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 32410
FFMPEG = shutil.which("ffmpeg") or "/opt/homebrew/bin/ffmpeg"
FFPROBE = shutil.which("ffprobe") or "/opt/homebrew/bin/ffprobe"
NOW = int(time.time())

# ---------------------------------------------------------------- the connection

NET = {"kbps": 0, "chaos": 0.0}
# How the files themselves are handed out: ok, refuse (only as a download), refuseall, hang (secs before each answer).
PARTS_MODE = {"mode": "ok", "secs": 20.0}
ACTIVE = {}
STARTED = time.time()
_bucket = {"tokens": 0.0, "at": time.time()}
_bucket_lock = threading.Lock()

def throttle(n):
    """Waits until n bytes may go out, all connections together. Works on credit: the bytes are booked at once and
    the sender waits until the line has carried them, so any chunk size works at any rate."""
    kbps = NET["kbps"]
    if kbps <= 0:
        return
    rate = kbps * 1000 / 8
    if NET["chaos"] > 0:
        # Slow patches now and then, like a train through tunnels.
        phase = (time.time() / 7.0) % 1
        if phase < NET["chaos"]:
            rate *= 0.15
    with _bucket_lock:
        now = time.time()
        _bucket["tokens"] = min(rate * 0.25, _bucket["tokens"] + (now - _bucket["at"]) * rate)
        _bucket["at"] = now
        _bucket["tokens"] -= n
        wait = -_bucket["tokens"] / rate if _bucket["tokens"] < 0 else 0
    if wait > 0:
        time.sleep(wait)

# ---------------------------------------------------------------- the files

FILES = {
    "film": "film.mkv", "hdr": "hdr.mp4", "episode": "episode.mp4", "anime": "anime.mkv", "old": "old.avi",
}
# VIEBVIEW_CASES: a folder of odd files, which the episodes play instead, one after the other.
CASES = os.environ.get("VIEBVIEW_CASES")
CASE_NAMES = sorted(n for n in os.listdir(CASES) if not n.startswith(".")) if CASES else []
CASE_PARTS = {}
for n in CASE_NAMES:
    # A folder: one film in several files.
    if os.path.isdir(os.path.join(CASES, n)):
        CASE_PARTS[n] = [f"{n}/{f}" for f in sorted(os.listdir(os.path.join(CASES, n))) if not f.startswith(".")]
    for f in CASE_PARTS.get(n, [n]):
        FILES["case " + f] = os.path.join(CASES, f)
PROBES = {}

def probe(name):
    if name in PROBES:
        return PROBES[name]
    path = os.path.join(MEDIA, FILES[name])
    out = subprocess.run([FFPROBE, "-v", "quiet", "-print_format", "json", "-show_format", "-show_streams", "-show_chapters", path], capture_output=True, text=True).stdout
    PROBES[name] = json.loads(out)
    return PROBES[name]

LANG3 = {"eng": "eng", "ger": "ger", "deu": "ger", "fre": "fre", "fra": "fre", "jpn": "jpn", "und": None}
LANGNAME = {"eng": "English", "ger": "Deutsch", "fre": "Français", "jpn": "日本語"}

def media_for(key, name, part_id):
    p = probe(name)
    fmt = p["format"]
    dur = int(float(fmt.get("duration", 60)) * 1000)
    size = int(fmt["size"])
    bitrate = int(int(fmt.get("bit_rate", "0")) / 1000)
    streams = []
    v = next(s for s in p["streams"] if s["codec_type"] == "video")
    audio_n = 0
    sub_n = 0
    for s in p["streams"]:
        t = s["codec_type"]
        lang = LANG3.get(s.get("tags", {}).get("language", "und"), s.get("tags", {}).get("language"))
        sid = int(part_id) * 100 + s["index"]
        base = {"id": sid, "index": s["index"], "codec": s["codec_name"]}
        if lang:
            base["languageCode"] = lang
            base["language"] = LANGNAME.get(lang, lang)
        if t == "video":
            base.update({"streamType": 1, "width": s["width"], "height": s["height"], "bitDepth": int(s.get("bits_per_raw_sample", 8) or 8),
                         "displayTitle": f"{s['height']}p ({s['codec_name'].upper()})"})
            if s.get("color_transfer"):
                base["colorTrc"] = s["color_transfer"]
            streams.append(base)
        elif t == "audio":
            base.update({"streamType": 2, "channels": s.get("channels", 2), "selected": audio_n == 0, "default": audio_n == 0,
                         "displayTitle": f"{LANGNAME.get(lang, 'Unknown')} ({s['codec_name'].upper()})"})
            audio_n += 1
            streams.append(base)
        elif t == "subtitle":
            disp = s.get("disposition", {})
            title = s.get("tags", {}).get("title")
            base.update({"streamType": 3, "forced": bool(disp.get("forced")), "displayTitle": LANGNAME.get(lang, "Unknown")})
            if title:
                base["title"] = title
            # Text subtitles inside the file can also be fetched on their own, as Plex does.
            if s["codec_name"] in ("subrip", "ass", "mov_text", "srt"):
                base["key"] = f"/library/streams/{sid}"
            sub_n += 1
            streams.append(base)
    if name == "episode":
        # A subtitle file beside the video.
        sid = int(part_id) * 100 + 90
        streams.append({"id": sid, "streamType": 3, "codec": "srt", "languageCode": "fre", "language": "Français", "displayTitle": "Français (SRT External)", "key": f"/library/streams/{sid}"})
        EXTERNAL[str(sid)] = os.path.join(MEDIA, "fr.srt")
    # MOCK_SUBS: a folder with subtitle files made of pictures, and with a style of their own, which lie beside everything then.
    subs = os.environ.get("MOCK_SUBS")
    for n, (file, codec, lang) in enumerate([("disc.sup", "pgs", "spa"), ("disc.sub", "vobsub", "ita"), ("signs.ass", "ass", "jpn")] if subs else []):
        sid = int(part_id) * 100 + 91 + n
        streams.append({"id": sid, "streamType": 3, "codec": codec, "languageCode": lang, "language": lang, "displayTitle": lang, "key": f"/library/streams/{sid}"})
        EXTERNAL[str(sid)] = os.path.join(subs, file)
        if codec == "vobsub":
            EXTERNAL[f"{sid}.sub"] = EXTERNAL[str(sid)]; EXTERNAL[f"{sid}.idx"] = os.path.join(subs, "disc.idx")
    container = FILES[name].split(".")[-1]
    vcodec = v["codec_name"]
    height = v["height"]
    resolution = "4k" if height >= 2000 else "1080" if height >= 1000 else "720" if height >= 700 else "sd"
    a = next((s for s in p["streams"] if s["codec_type"] == "audio"), {})
    hdr = "HDR" if v.get("color_transfer") == "smpte2084" else ""
    return {
        "id": int(part_id), "duration": dur, "bitrate": bitrate, "width": v["width"], "height": height, "container": container,
        "videoCodec": vcodec, "audioCodec": a.get("codec_name", "aac"), "audioChannels": a.get("channels", 2), "videoResolution": resolution,
        "videoFrameRate": "24p", "displayTitle": f"{resolution.upper()} {hdr}".strip(),
        "Part": [{"id": int(part_id), "key": f"/library/parts/{part_id}/{NOW}/file.{container}", "size": size, "container": container, "duration": dur,
                  "file": f"/media/{FILES[name]}", "indexes": "sd", "Stream": streams}],
    }

EXTERNAL = {}

# ---------------------------------------------------------------- the library

PEOPLE = ["Mara Lindqvist", "Tomás Okafor", "Ines Barrow", "Kenji Hale", "Odile Ferrand", "Arlo Vance", "Priya Castellan", "Jonah Weil", "Lucía Morrow",
          "Felix Adeyemi", "Hanna Brook", "Silas Marchetti", "Noor Keller", "Ruben Ashby", "Elif Sorensen", "Wes Abernathy", "Clara Novak", "Dmitri Oyelaran"]
GENRES = ["Drama", "Thriller", "Comedy", "Science Fiction", "Mystery", "Romance", "Adventure", "Animation", "Documentary", "Crime", "Fantasy"]
STUDIOS = ["Northlight Pictures", "Harbor & Vine", "Kestrel Films", "Blue Lantern", "Parallax Studio"]
COUNTRIES = ["United States of America", "United Kingdom", "Germany", "France", "Japan"]

MOVIE_TITLES = [
    ("The Glass Harbor", "film"), ("Northern Lights Hotel", "hdr"), ("Paper Satellites", "film"), ("A Quiet Engine", "film"), ("Midnight in Lisbon", "film"),
    ("The Cartographer’s Daughter", "film"), ("Saltwater Saints", "hdr"), ("Little Thunder", "anime"), ("Everything Under the Lamp", "film"),
    ("The Long Weekend", "film"), ("Static Bloom", "hdr"), ("Orchard Street", "film"), ("Wolves of Juniper Pass", "film"), ("The Ninth Lighthouse", "film"),
    ("Kite Season", "anime"), ("Velvet Courtroom", "film"), ("Small Hours", "old"), ("After the Avalanche", "hdr"), ("Copper Moon", "film"),
    ("The Understudy", "film"), ("Ferris & the Sea", "film"), ("Gentle Machines", "anime"), ("The Map Room", "old"), ("Sunday Painters", "film"),
]
SHOWS = [
    ("Salt & Signal", 3, 6, "Drama"), ("The Lantern Office", 2, 8, "Comedy"), ("Tidewater", 1, 6, "Mystery"), ("Night Shift at the Observatory", 2, 5, "Science Fiction"),
    ("Kitchen Republic", 4, 4, "Documentary"),
    # Long-running, with specials: for layouts with many seasons. Last, so nothing above changes.
    ("The Long Run", 14, 3, "Drama"),
]
SUMMARY = ("A harbor town keeps a secret beneath its glass-calm water, and one summer a stranger arrives who knows exactly where to look. "
           "Old friendships strain, the tides turn early, and nobody is quite who they claimed to be.")

# MOCK_FRIEND=1: a friend's server. Half of the films in other files, a few of its own, a show with a season more, and other numbers for all of it.
FRIEND = os.environ.get("MOCK_FRIEND") == "1"
SHIFT = 3000 if FRIEND else 0
SHOW_GUID = {}
_n = 500
for _i, (_t, _s, _e, _g) in enumerate(SHOWS):
    SHOW_GUID[_t] = _n + 1
    _n += 1 + (_s + (1 if _i == 5 else 0)) * (1 + _e)
if FRIEND:
    OTHER = {"The Glass Harbor": "hdr", "Northern Lights Hotel": "old", "Little Thunder": "film", "A Quiet Engine": "anime"}
    MOVIE_TITLES = [(t, OTHER.get(t, f)) if i < 12 else None for i, (t, f) in enumerate(MOVIE_TITLES)] + [("The Salt Road", "film"), ("A Borrowed Coat", "film"), ("Nine Rooms", "film")]
    SHOWS = [("Salt & Signal", 4, 6, "Drama"), ("Tidewater", 1, 6, "Mystery"), ("Ember Coast", 2, 5, "Crime")]

STATE_FILE = os.path.join(WORK, "state-friend.json" if FRIEND else "state.json")

PLAYLISTS = {}   # by person

class PerPerson:
    """What was seen, apart for everyone: the demo's other people come with a token of their own."""
    def __init__(self):
        self.all = {"demo": {"views": {}, "offsets": {}, "lastViewed": {}}}
    def __getitem__(self, name):
        who = getattr(WHO, "token", "demo") or "demo"
        if not who.startswith("demo"): who = "demo"
        return self.all.setdefault(who, {"views": {}, "offsets": {}, "lastViewed": {}}).setdefault(name, {})
    def setdefault(self, name, value):
        return self[name]
WHO = threading.local()
STATE = PerPerson()
ITEMS = {}       # ratingKey → metadata
CHILDREN = {}    # ratingKey → [ratingKeys]
SECTIONS = [{"key": "1", "type": "movie", "title": "Films"}, {"key": "2", "type": "show", "title": "TV Shows"}]
ART_ENTRIES = []

def art(kind, ident, title, subtitle=None):
    file = f"{kind}_{ident}.jpg"
    ART_ENTRIES.append({"file": file, "kind": kind, "title": title, "subtitle": subtitle, "seed": int(hashlib.md5(file.encode()).hexdigest()[:6], 16)})
    return f"/library/metadata/{ident}/{kind}/{NOW}"

def people(rng, n):
    chosen = rng.sample(range(len(PEOPLE)), n)
    roles = ["Captain Ada Merrow", "Felix", "The Inspector", "Dr. Ilse Varga", "June", "Narrator", "Theo", "Mrs. Calloway", "Young Rosa", "The Stranger"]
    out = []
    for i, c in enumerate(chosen):
        out.append({"id": str(1000 + c), "tag": PEOPLE[c], "role": roles[(c + i) % len(roles)], "thumb": art("person", 1000 + c, PEOPLE[c])})
    return out

def build():
    rng = random.Random(7)
    key = 100 + SHIFT
    for i, entry in enumerate(MOVIE_TITLES):
        key += 1
        if entry is None:
            continue
        title, file = entry
        rk = str(key)
        year = 1994 + (i * 7) % 31
        genres = rng.sample(GENRES, 2)
        m = {"ratingKey": rk, "key": f"/library/metadata/{rk}", "type": "movie", "title": title, "year": year, "librarySectionID": "1",
             "originallyAvailableAt": f"{year}-{1 + i % 12:02d}-{1 + i % 27:02d}", "addedAt": NOW - i * 86400 * 3, "updatedAt": NOW,
             "duration": None, "contentRating": rng.choice(["PG", "PG-13", "R", "12", "16", "G"]), "studio": rng.choice(STUDIOS),
             "rating": round(5 + rng.random() * 4.6, 1), "ratingImage": "rottentomatoes://image.rating.ripe", "audienceRating": round(5.5 + rng.random() * 4.2, 1),
             "audienceRatingImage": "rottentomatoes://image.rating.upright", "summary": SUMMARY, "tagline": rng.choice(["Some tides never turn.", "Every map hides a door.", "Listen to the quiet.", ""]),
             "thumb": art("poster", rk, title, str(year)), "art": art("backdrop", rk, title),
             "Genre": [{"tag": g} for g in genres], "Director": [{"tag": rng.choice(PEOPLE)}], "Writer": [{"tag": rng.choice(PEOPLE)}],
             "Country": [{"tag": rng.choice(COUNTRIES)}], "Role": people(rng, 8), "_file": file}
        m["guid"] = f"plex://movie/5d77{int(rk) - SHIFT:08x}"
        if i % 3 == 0:
            m["theme"] = f"/library/metadata/{rk}/theme/1"
        if file == "anime":
            m["Country"] = [{"tag": "Japan"}]
            m["originalTitle"] = {"Little Thunder": "小さな雷", "Kite Season": "凧の季節", "Gentle Machines": "やさしい機械"}.get(title, title)
        ITEMS[rk] = m
    show_key = 500 + SHIFT
    for s, (title, seasons, eps, genre) in enumerate(SHOWS):
        if s == 5:
            saved = rng.getstate()
        show_key += 1
        srk = str(show_key)
        year = 2012 + s * 2
        show = {"ratingKey": srk, "key": f"/library/metadata/{srk}/children", "type": "show", "title": title, "year": year, "librarySectionID": "2",
                "originallyAvailableAt": f"{year}-09-0{s + 1}", "addedAt": NOW - s * 86400 * 5, "updatedAt": NOW, "contentRating": "TV-14",
                "studio": rng.choice(["Channel North", "Lumen TV", "Harbor+"]), "rating": round(6.5 + rng.random() * 3, 1), "ratingImage": "imdb://image.rating",
                "summary": SUMMARY, "thumb": art("poster", srk, title, "Series"), "art": art("backdrop", srk, title),
                "Genre": [{"tag": genre}, {"tag": "Drama" if genre != "Drama" else "Mystery"}], "Country": [{"tag": rng.choice(COUNTRIES)}], "Role": people(rng, 10),
                "childCount": seasons, "leafCount": seasons * eps}
        if s != 2:
            show["theme"] = f"/library/metadata/{srk}/theme/1"
        show["guid"] = f"plex://show/5d9c{SHOW_GUID.get(title, int(srk)):08x}"
        ITEMS[srk] = show
        CHILDREN[srk] = []
        for n in range(0 if s == 5 else 1, seasons + 1):
            show_key += 1
            sk = str(show_key)
            season = {"ratingKey": sk, "key": f"/library/metadata/{sk}/children", "type": "season", "title": f"Season {n}" if n else "Specials", "index": n, "parentRatingKey": srk,
                      "parentTitle": title, "parentThumb": show["thumb"], "parentArt": show["art"], "thumb": show["thumb"], "librarySectionID": "2", "leafCount": eps, "addedAt": show["addedAt"]}
            season["parentGuid"] = show["guid"]
            ITEMS[sk] = season
            CHILDREN[srk].append(sk)
            CHILDREN[sk] = []
            for e in range(1, eps + 1):
                show_key += 1
                ek = str(show_key)
                ep_title = rng.choice(["The Undertow", "Signal Fires", "Low Tide", "A Letter for Ruth", "Inventory", "The Night Ferry", "Parallax", "What the Gulls Saw",
                                       "Second Draft", "Ballast", "Overtime", "The Fog Bell", "Cold Open", "Northbound", "Glass Houses", "Last Orders"])
                ep = {"ratingKey": ek, "key": f"/library/metadata/{ek}", "type": "episode", "title": ep_title, "index": e, "parentIndex": n,
                      "parentRatingKey": sk, "parentTitle": f"Season {n}", "grandparentRatingKey": srk, "grandparentTitle": title,
                      "grandparentThumb": show["thumb"], "grandparentArt": show["art"], "thumb": art("still", ek, ep_title), "librarySectionID": "2",
                      "originallyAvailableAt": f"{year + n - 1}-{(e % 12) + 1:02d}-1{e % 9}", "addedAt": show["addedAt"] - (seasons - n) * 1000 + e,
                      "summary": "Mara finds a second set of books in the harbor office, and the ferry runs late for the first time in eleven years." + (" " + SUMMARY if e % 3 == 0 else ""),
                      "Role": people(random.Random(int(ek)), 2),
                      "contentRating": "TV-14", "_file": "episode",
                      "Marker": [{"type": "intro", "startTimeOffset": 8000, "endTimeOffset": 38000}, {"type": "credits", "startTimeOffset": 160000, "endTimeOffset": 180000, "final": True}]}
                ep["grandparentGuid"] = show["guid"]
                ITEMS[ek] = ep
                CHILDREN[sk].append(ek)
    if len(SHOWS) > 5:
        rng.setstate(saved)
    # Files, durations.
    part = 2000 + SHIFT
    for rk, m in ITEMS.items():
        if "_file" in m:
            part += 1
            media = media_for(rk, m["_file"], part)
            m["Media"] = [media]
            m["duration"] = media["duration"]
            if m["_file"] == "film":
                ch = probe("film").get("chapters", [])
                m["Chapter"] = [{"id": c["id"], "index": i + 1, "tag": c.get("tags", {}).get("title", f"Chapter {i + 1}"),
                                 "startTimeOffset": int(float(c["start_time"]) * 1000), "endTimeOffset": int(float(c["end_time"]) * 1000)} for i, c in enumerate(ch)]
                m["Marker"] = [{"type": "credits", "startTimeOffset": media["duration"] - 25000, "endTimeOffset": media["duration"], "final": True}]
            PARTS[str(part)] = (rk, os.path.join(MEDIA, FILES[m["_file"]]), m["_file"])
    for ek, n in zip([k for k, v in ITEMS.items() if v["type"] == "episode"], CASE_NAMES):
        media = None
        for f in CASE_PARTS.get(n, [n]):
            part += 1
            one = media_for(ek, "case " + f, part)
            PARTS[str(part)] = (ek, FILES["case " + f], "case " + f)
            if media:
                media["Part"] += one["Part"]
                media["duration"] += one["duration"]
            else:
                media = one
        ITEMS[ek].update({"_file": "case " + CASE_PARTS.get(n, [n])[0], "title": n, "Media": [media]})
        ITEMS[ek]["duration"] = media["duration"]
        print("CASE", ek, n, flush=True)
    # Credits with a scene in between, or after them; and a film only known to have one.
    def credits(rk, *spans):
        if "duration" in ITEMS.get(rk, {}):
            length = ITEMS[rk]["duration"]
            ITEMS[rk]["Marker"] = [m for m in ITEMS[rk].get("Marker", []) if m["type"] != "credits"] + [
                {"type": "credits", "startTimeOffset": a * 1000, "endTimeOffset": min(b * 1000, length), **({"final": True} if b * 1000 >= length else {})} for a, b in spans]
    credits("592", (100, 115), (135, 999))
    credits("594", (130, 150))
    credits("101", (270, 290), (320, 999))
    if "104" in ITEMS:
        ITEMS["104"]["Guid"] = [{"id": "tmdb://7001"}]
    if FRIEND:
        return
    # Trailers and extras: on the server for some, and in Plex's own service (VIEBVIEW_TRAILERS=this server) for all.
    for rk, names in {"101": [("Official Trailer", "trailer"), ("Teaser", "trailer"), ("Building the Harbor", "behindTheScenes"), ("The Lost Ending", "deletedScene"), ("Mara Lindqvist on the Sea", "interview")],
                      "102": [("Trailer", "trailer")], "501": [("Season 1 Trailer", "trailer"), ("On the Pier", "behindTheScenes")]}.items():
        for i, (title, sub) in enumerate(names):
            part += 1
            ek = f"{rk}{70 + i}"
            media = media_for(ek, "episode", part)
            ITEMS[ek] = {"ratingKey": ek, "key": f"/library/metadata/{ek}", "type": "clip", "subtype": sub, "title": title, "_file": "episode", "year": 2021, "duration": media["duration"], "Media": [media],
                         "thumb": ITEMS[rk]["art"], "librarySectionID": "0", "addedAt": NOW, "originallyAvailableAt": f"2021-0{i + 1}-10"}
            PARTS[str(part)] = (ek, os.path.join(MEDIA, FILES["episode"]), "episode")
            EXTRAS.setdefault(rk, []).append(ek)
    # A collection.
    COLLECTIONS["900"] = {"ratingKey": "900", "key": "/library/collections/900/children", "type": "collection", "title": "Harbor Stories", "subtype": "movie",
                          "librarySectionID": "1", "thumb": art("poster", "900", "Harbor Stories", "Collection"), "art": art("backdrop", "900", "Harbor Stories"),
                          "summary": "Films about the sea and the people who wait for it.", "childCount": 4, "addedAt": NOW}
    COLLECTION_ITEMS["900"] = ["101", "107", "121", "114"]
    COLLECTIONS["901"] = {"ratingKey": "901", "key": "/library/collections/901/children", "type": "collection", "title": "Animated Evenings", "subtype": "movie",
                          "librarySectionID": "1", "thumb": art("poster", "901", "Animated Evenings", "Collection"), "childCount": 3, "addedAt": NOW}
    COLLECTION_ITEMS["901"] = ["108", "115", "122"]

EXTRAS = {}
PARTS = {}
COLLECTIONS = {}
COLLECTION_ITEMS = {}

# A stand-in Seerr: titles not on the server, to request.
SEERR = {}
# The Plex watchlist (discover.provider.plex.tv): keys, newest first. Two on it aren't on the server.
WATCHLIST = ["5d77%08x" % 103, "5d9c%08x" % 501, "away0001", "5d77%08x" % 108, "away0002"]
AWAY = {"away0001": ("Paper Lanterns", 2024, "movie"), "away0002": ("Lighthouse Keepers", 2019, "show")}
SEERR_REQUESTS = []

def build_seerr():
    films = [("Paper Lanterns", 2024, 1), ("The Long Quiet", 2023, 1), ("Northbound", 2025, 2), ("Saltwater Kings", 2022, 5), ("Glass Orchard", 2026, 1), ("A Coat of Rain", 2021, 1)]
    shows = [("Lighthouse Keepers", 2019, 4, 4, {1: 5, 2: 5}), ("Static Hearts", 2024, 1, 2, {}), ("The Ferry Line", 2020, 3, 1, {}), ("Low Country", 2023, 2, 2, {1: 2})]
    for i, (title, year, status) in enumerate(films):
        tid = 7000 + i
        SEERR[("movie", tid)] = {"id": tid, "mediaType": "movie", "title": title, "releaseDate": f"{year}-05-0{i + 1}", "overview": SUMMARY,
                                 "posterPath": art("poster", tid, title, str(year)), "backdropPath": art("backdrop", tid, title),
                                 "runtime": 96 + i * 7, "voteAverage": 6.4 + i * 0.4, "genres": [{"name": "Drama"}, {"name": "Mystery"}], "_status": status, "_seasons": {}}
    for i, (title, year, seasons, status, had) in enumerate(shows):
        tid = 8000 + i
        SEERR[("tv", tid)] = {"id": tid, "mediaType": "tv", "name": title, "firstAirDate": f"{year}-09-1{i}", "overview": SUMMARY,
                              "posterPath": art("poster", tid, title, "Series"), "backdropPath": art("backdrop", tid, title),
                              "episodeRunTime": [44], "voteAverage": 7.1 + i * 0.3, "genres": [{"name": "Drama"}],
                              "seasons": [{"seasonNumber": n, "name": f"Season {n}", "episodeCount": 8 + n} for n in range(0, seasons + 1)],
                              "_status": status, "_seasons": dict(had)}

def seerr_view(t, base, full=False):
    out = {k: v for k, v in t.items() if not k.startswith("_") and (full or k not in ("seasons", "genres", "runtime", "episodeRunTime"))}
    out["posterPath"] = base + t["posterPath"]; out["backdropPath"] = base + t["backdropPath"]
    if full and t["mediaType"] == "movie":
        out["keywords"] = [{"id": 1, "name": "harbor"}] + ([{"id": 179430, "name": "aftercreditsstinger"}] if t["id"] % 2 else [])
    info = {"status": t["_status"], "seasons": [{"seasonNumber": n, "status": st} for n, st in t["_seasons"].items()]}
    if full:
        info["requests"] = [{"status": 1, "seasons": [{"seasonNumber": n} for n in r["seasons"]]} for r in SEERR_REQUESTS if r["media"]["tmdbId"] == t["id"]]
    out["mediaInfo"] = info
    return out

def load_state():
    try:
        kept = json.load(open(STATE_FILE))
        STATE.all = kept if "demo" in kept else {"demo": kept}
    except Exception:
        if FRIEND:
            return
        # Some things begun and watched, so Home has something to show.
        STATE.all["demo"] = {"views": {"103": 1, "105": 2}, "offsets": {"102": 41000, "101": 132000}, "lastViewed": {"102": NOW - 3600, "101": NOW - 7200, "103": NOW - 86400}}
        eps = CHILDREN[CHILDREN["501"][0]]
        for e in eps[:3]:
            STATE["views"][e] = 1
            STATE["lastViewed"][e] = NOW - 5000
        STATE["offsets"][eps[3]] = 62000
        STATE["lastViewed"][eps[3]] = NOW - 1800

def save_state():
    os.makedirs(WORK, exist_ok=True)
    json.dump(STATE.all, open(STATE_FILE, "w"))

def view(rk, full=False):
    m = dict(ITEMS.get(rk) or COLLECTIONS[rk])
    m.pop("_file", None)
    if STATE.setdefault("ratings", {}).get(rk):
        m["userRating"] = STATE["ratings"][rk]
    if m["type"] in ("movie", "episode"):
        if STATE["views"].get(rk):
            m["viewCount"] = STATE["views"][rk]
        if STATE["offsets"].get(rk):
            m["viewOffset"] = STATE["offsets"][rk]
        if STATE["lastViewed"].get(rk):
            m["lastViewedAt"] = STATE["lastViewed"][rk]
    if m["type"] in ("show", "season"):
        leaves = leaves_of(rk)
        m["leafCount"] = len(leaves)
        m["viewedLeafCount"] = sum(1 for e in leaves if STATE["views"].get(e))
        seen = [STATE["lastViewed"].get(e, 0) for e in leaves]
        if max(seen, default=0):
            m["lastViewedAt"] = max(seen)
    if full:
        # With number and picture, as Plex gives them on the item itself but not in lists.
        for box in ("Director", "Writer"):
            if box in m:
                m[box] = [{"id": "7" + str(PEOPLE.index(d["tag"])), "tag": d["tag"], "thumb": f"/library/metadata/{1000 + PEOPLE.index(d['tag'])}/person/{NOW}"} for d in m[box]]
    if not full:
        for k in ("Role", "Chapter", "Marker"):
            m.pop(k, None)
        if "Role" in ITEMS.get(rk, {}):
            m["Role"] = ITEMS[rk]["Role"][:3]
        if "Media" in m:
            media = json.loads(json.dumps(m["Media"]))
            for md in media:
                for p in md["Part"]:
                    p.pop("Stream", None)
            m["Media"] = media
    return m

def leaves_of(rk):
    item = ITEMS[rk]
    if item["type"] == "show":
        return [e for s in CHILDREN[rk] for e in CHILDREN[s]]
    if item["type"] == "season":
        return CHILDREN[rk]
    return []

# ---------------------------------------------------------------- conversions

SESSIONS = {}
SESSIONS_LOCK = threading.Lock()

def start_conversion(q):
    session = q.get("session", ["x"])[0]
    rk = q["path"][0].rsplit("/", 1)[-1]
    item = ITEMS[rk]
    part = item["Media"][0]["Part"][int(q.get("partIndex", ["0"])[0])]
    path = PARTS[str(part["id"])][1]
    offset = float(q.get("offset", ["0"])[0])
    kbps = int(q.get("videoBitrate", q.get("maxVideoBitrate", ["4000"]))[0])
    w, h = (q.get("videoResolution", ["1280x720"])[0].split("x") + ["720"])[:2]
    stop_conversion(session)
    folder = os.path.join(WORK, "hls", session)
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(folder, exist_ok=True)
    audio = 0
    selected = STATE["audio"].get(part["id"].__str__())
    vf = f"scale=-2:'min({h},ih)'"
    burn = q.get("subtitles", ["none"])[0] == "burn"
    cmd = [FFMPEG, "-hide_banner", "-loglevel", "error", "-ss", f"{offset:.3f}", "-i", path, "-map", "0:v:0", "-map", f"0:a:{audio}?",
           "-vf", vf, "-c:v", "libx264", "-preset", "veryfast", "-profile:v", "high", "-pix_fmt", "yuv420p",
           "-b:v", f"{kbps}k", "-minrate", f"{kbps}k", "-maxrate", f"{kbps}k", "-bufsize", f"{kbps}k", "-x264-params", "nal-hrd=cbr", "-g", "48", "-keyint_min", "48", "-sc_threshold", "0",
           "-c:a", "aac", "-b:a", f"{int(q.get('audioBitrate', ['160'])[0])}k", "-ac", "2", "-f", "hls", "-hls_time", "4", "-hls_list_size", "0", "-hls_playlist_type", "event",
           "-hls_segment_filename", os.path.join(folder, "%05d.ts"), os.path.join(folder, "index.m3u8")]
    proc = subprocess.Popen(cmd)
    with SESSIONS_LOCK:
        SESSIONS[session] = {"proc": proc, "dir": folder}
    return session

def stop_conversion(session):
    with SESSIONS_LOCK:
        s = SESSIONS.pop(session, None)
    if s:
        s["proc"].kill()
        shutil.rmtree(s["dir"], ignore_errors=True)

# ---------------------------------------------------------------- scrub pictures

BIF_LOCK = threading.Lock()

def bif(part_id):
    rk, path, name = PARTS[part_id]
    out = os.path.join(WORK, f"{name}.bif")
    with BIF_LOCK:
        if not os.path.exists(out):
            folder = os.path.join(WORK, "bif-" + name)
            shutil.rmtree(folder, ignore_errors=True)
            os.makedirs(folder)
            subprocess.run([FFMPEG, "-loglevel", "error", "-i", path, "-vf", "fps=1/10,scale=320:-2", "-q:v", "6", os.path.join(folder, "%05d.jpg")])
            frames = sorted(glob.glob(os.path.join(folder, "*.jpg")))
            data = [open(f, "rb").read() for f in frames]
            head = b"\x89BIF\r\n\x1a\n" + struct.pack("<II", 0, len(data)) + struct.pack("<I", 10000) + bytes(44)
            offset = len(head) + 8 * (len(data) + 1)
            table = b""
            for i, d in enumerate(data):
                table += struct.pack("<II", i, offset)
                offset += len(d)
            table += struct.pack("<II", 0xFFFFFFFF, offset)
            open(out, "wb").write(head + table + b"".join(data))
    return open(out, "rb").read()

# ---------------------------------------------------------------- HTTP

def container(items, **extra):
    box = {"size": len(items), "Metadata": items}
    box.update(extra)
    return {"MediaContainer": box}

# The live channel: everyone connected hears what plays.
LISTENERS = []
def frame(op, data):
    n = len(data)
    head = bytes([0x80 | op, n]) if n < 126 else bytes([0x80 | op, 126]) + n.to_bytes(2, "big")
    return head + data
def tell(note):
    data = frame(1, json.dumps({"NotificationContainer": note}).encode())
    for each in list(LISTENERS):
        try: each.sendall(data)
        except OSError:
            if each in LISTENERS: LISTENERS.remove(each)

# A sign-in page in front of Seerr, as Cloudflare Access is: /dev/gate?mode=off|on|basic, &expire=1 (the pass runs out), &forget=1 (the sign-in page no longer knows you either).
GATE = {"mode": "off", "pass": 1, "session": 1}


class Handler(BaseHTTPRequestHandler):
    def live(self):
        if os.environ.get("MOCK_NOT_LIVE"):
            return self.not_found()
        import base64, hashlib
        key = self.headers.get("Sec-WebSocket-Key", "") + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        self.wfile.write(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n"
                          % base64.b64encode(hashlib.sha1(key.encode()).digest()).decode()).encode())
        self.wfile.flush()
        self.close_connection = True
        LISTENERS.append(self.connection)
        try:
            while True:
                head = self.rfile.read(2)
                if len(head) < 2: break
                n = head[1] & 127
                if n == 126: n = int.from_bytes(self.rfile.read(2), "big")
                mask, data = self.rfile.read(4), self.rfile.read(n)
                data = bytes(c ^ mask[i % 4] for i, c in enumerate(data))
                if head[0] & 15 == 8: break
                if head[0] & 15 == 9: self.connection.sendall(frame(10, data))
        except OSError: pass
        if self.connection in LISTENERS: LISTENERS.remove(self.connection)

    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        if os.environ.get("MOCK_LOG"):
            sys.stderr.write("%s\n" % (fmt % args))

    def send_json(self, obj, code=200):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_bytes(self, data, kind="application/octet-stream", throttled=False, status=200):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        for i in range(0, len(data), 64 << 10):
            chunk = data[i:i + (64 << 10)]
            if throttled:
                throttle(len(chunk))
            self.wfile.write(chunk)
            if id(self) in ACTIVE:
                ACTIVE[id(self)]["sent"] += len(chunk)

    def not_found(self):
        self.send_response(404)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_PUT(self):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        WHO.token = self.headers.get("X-Plex-Token") or q.get("X-Plex-Token", ["demo"])[0]
        if u.path in ("/actions/addToWatchlist", "/actions/removeFromWatchlist"):
            k = q.get("ratingKey", [""])[0]
            if k in WATCHLIST: WATCHLIST.remove(k)
            if u.path.endswith("addToWatchlist"): WATCHLIST.insert(0, k)
            return self.send_json({})
        m = re.match(r"/library/metadata/(\d+)/subtitles$", u.path)
        if m and m.group(1) in ITEMS and "key" in q:
            part = ITEMS[m.group(1)]["Media"][0]["Part"][0]
            sid = part["id"] * 100 + 70 + sum(1 for x in part["Stream"] if x.get("streamType") == 3)
            lang = q.get("languageCode", q.get("language", ["en"]))[0]
            part["Stream"].append({"id": sid, "streamType": 3, "codec": "srt", "languageCode": lang, "language": lang, "displayTitle": f"{lang} (SRT External)",
                                   "title": q.get("title", [""])[0], "key": f"/library/streams/{sid}"})
            EXTERNAL[str(sid)] = os.path.join(MEDIA, "fr.srt")
            return self.send_json({})
        m = re.match(r"/playlists/(\d+)$", u.path)
        if m:
            for one in PLAYLISTS.setdefault(WHO.token, []):
                if one["ratingKey"] == m.group(1):
                    one.update({k: q[k][0] for k in ("summary", "title") if k in q})
            return self.send_json({})
        m = re.match(r"/library/parts/(\d+)$", u.path)
        if m and "audioStreamID" in q:
            STATE.setdefault("audio", {})[m.group(1)] = q["audioStreamID"][0]
        self.send_json({})

    def do_DELETE(self):
        self.send_json({})

    def do_POST(self):
        if self.gated(): return
        p = urllib.parse.urlparse(self.path).path
        size = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(size) or b"{}") if size else {}
        if p == "/playlists":
            q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
            who = self.headers.get("X-Plex-Token") or "demo"
            if "uri" not in q: return self.send_json({}, 400)
            PLAYLISTS.setdefault(who, []).append({"ratingKey": str(9000 + sum(map(len, PLAYLISTS.values()))), "type": "playlist", "playlistType": "video", "title": q.get("title", [""])[0], "summary": ""})
            return self.send_json({"MediaContainer": {"Metadata": PLAYLISTS[who][-1:]}})
        if p in ("/api/v1/auth/plex", "/api/v1/auth/jellyfin"):
            data = json.dumps({"id": 1, "displayName": "Alex"}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Set-Cookie", "connect.sid=s%3Ademo.session; Path=/; HttpOnly")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            return self.wfile.write(data)
        if p == "/api/v1/request":
            t = SEERR.get((body.get("mediaType"), body.get("mediaId")))
            if not t:
                return self.send_json({"message": "Not found"}, 404)
            seasons = body.get("seasons", [])
            if seasons == "all":
                seasons = [s["seasonNumber"] for s in t.get("seasons", []) if s["seasonNumber"] > 0]
            for n in seasons:
                t["_seasons"].setdefault(n, 2)
            if t["_status"] < 2: t["_status"] = 2
            r = {"id": len(SEERR_REQUESTS) + 1, "status": 1, "type": t["mediaType"], "createdAt": "2026-12-19T10:00:00.000Z",
                 "media": {"tmdbId": t["id"], "mediaType": t["mediaType"], "status": t["_status"]}, "seasons": seasons}
            SEERR_REQUESTS.insert(0, r)
            return self.send_json(dict(r, seasons=[{"seasonNumber": n} for n in seasons]), 201)
        self.send_json({})

    def page(self, title, body, code=200, headers=()):
        data = f"<html><head><title>{title}</title><meta name='viewport' content='width=device-width'></head><body style='font:17px -apple-system;padding:40px'>{body}</body></html>".encode()
        self.send_response(code)
        for name, value in headers: self.send_header(name, value)
        self.send_header("Content-Type", "text/html; charset=utf-8"); self.send_header("Content-Length", str(len(data)))
        self.end_headers(); self.wfile.write(data)

    def gated(self):
        """True: answered here, by whatever stands in front of Seerr."""
        u = urllib.parse.urlparse(self.path)
        p, cookies = u.path, self.headers.get("Cookie") or ""
        back = f"http://127.0.0.1:{PORT}/cdn-cgi/access/authorized"
        if p == "/dev/gate":
            q = urllib.parse.parse_qs(u.query)
            GATE["mode"] = q.get("mode", [GATE["mode"]])[0]
            GATE["pass"] += "expire" in q; GATE["session"] += "forget" in q
            self.send_json(GATE); return True
        if p == "/cdn-cgi/access/login":
            # On another address, with a session of its own.
            if f"known={GATE['session']}" in cookies:
                self.send_response(302); self.send_header("Location", back); self.send_header("Content-Length", "0"); self.end_headers(); return True
            self.page("Sign in", f"<h2>Pretend Access</h2><p>Sign in to go on to your app.</p><p><a id='go' href='/cdn-cgi/access/known'>Let me in</a></p>"); return True
        if p == "/cdn-cgi/access/known":
            self.send_response(302); self.send_header("Set-Cookie", f"known={GATE['session']}; Path=/; Max-Age=86400"); self.send_header("Location", back); self.send_header("Content-Length", "0"); self.end_headers(); return True
        if p == "/cdn-cgi/access/authorized":
            self.send_response(302); self.send_header("Set-Cookie", f"CF_Authorization=pass{GATE['pass']}; Path=/; HttpOnly"); self.send_header("Location", "/"); self.send_header("Content-Length", "0"); self.end_headers(); return True
        if GATE["mode"] == "off" or not (p == "/" or p.startswith("/api/v1/")): return False
        if self.headers.get("X-Api-Key") or "connect.sid" in cookies: GATE["seen"] = GATE.get("seen", 0) + 1
        if GATE["mode"] == "basic":
            through = self.headers.get("Authorization") == "Basic " + base64.b64encode(b"alex:demo").decode()
            if not through: self.page("Unauthorized", "Unauthorized", 401, [("WWW-Authenticate", 'Basic realm="Home"')]); return True
        else:
            through = f"CF_Authorization=pass{GATE['pass']}" in cookies or self.headers.get("CF-Access-Client-Secret") == "demo-token"
            if not through:
                self.send_response(302); self.send_header("Location", f"http://localhost:{PORT}/cdn-cgi/access/login"); self.send_header("Content-Length", "0"); self.end_headers(); return True
        if p == "/": self.page("Seerr", "Seerr"); return True
        return False

    def do_HEAD(self):
        self.do_GET(head=True)

    def do_GET(self, head=False):
        if self.gated(): return
        u = urllib.parse.urlparse(self.path)
        p, q = u.path, urllib.parse.parse_qs(u.query)
        key = id(self)
        WHO.token = self.headers.get("X-Plex-Token") or q.get("X-Plex-Token", ["demo"])[0]
        # A server far away: every answer takes this long to begin.
        if os.environ.get("MOCK_MS"):
            time.sleep(int(os.environ["MOCK_MS"]) / 1000)
        ACTIVE[key] = {"path": p, "range": self.headers.get("Range"), "sent": 0, "since": round(time.time() - STARTED, 1)}
        try:
            self.route(p, q)
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            ACTIVE.pop(key, None)

    def seerr(self, p, q):
        base = f"http://127.0.0.1:{PORT}"
        if p == "/api/v1/status":
            return self.send_json({"version": "3.1.0", "commitTag": "demo"})
        if p == "/api/v1/auth/me":
            return self.send_json({"id": 1, "displayName": "Alex"})
        if p == "/api/v1/search":
            text = q.get("query", [""])[0].lower()
            hits = [seerr_view(t, base) for t in SEERR.values() if text in (t.get("title") or t.get("name")).lower()]
            # People too: everyone in the cast lists, with what they're known for.
            hits += [{"mediaType": "person", "id": 9000 + i, "name": name, "profilePath": base + art("person", 9000 + i, name),
                      "knownFor": [{"mediaType": "movie", "id": 7000 + i % 6}]} for i, name in enumerate(PEOPLE) if text and text in name.lower()]
            return self.send_json({"page": 1, "results": hits})
        m = re.match(r"/api/v1/person/(\d+)(/combined_credits)?$", p)
        if m:
            i = int(m.group(1)) - 9000
            if not 0 <= i < len(PEOPLE):
                return self.send_json({"message": "Not found"}, 404)
            if not m.group(2):
                return self.send_json({"id": 9000 + i, "name": PEOPLE[i], "birthday": f"19{60 + i}-0{1 + i % 9}-1{i % 9}", "deathday": None,
                                       "placeOfBirth": ["Lisbon, Portugal", "Lagos, Nigeria", "Bristol, England, UK", "Osaka, Japan"][i % 4],
                                       "knownForDepartment": "Directing" if i % 5 == 4 else "Acting", "profilePath": art("person", 9000 + i, PEOPLE[i]),
                                       "biography": " ".join([SUMMARY] * 3)})
            titles = list(SEERR.values())
            cast = []
            for j, t in enumerate(titles):
                if (i + j) % 2 == 0:
                    v = seerr_view(t, base)
                    v["character"] = ["Captain Ada Merrow", "Self", "The Inspector", "June", "Narrator (voice)"][(i + j) % 5]
                    if t["mediaType"] == "tv": v["episodeCount"] = 1 + (i * j) % 9
                    cast.append(v)
            crew = []
            for j, t in enumerate(titles[:4]):
                v = seerr_view(t, base)
                v["department"], v["job"] = [("Directing", "Director"), ("Writing", "Screenplay"), ("Production", "Producer"), ("Writing", "Story")][j]
                crew.append(v)
            return self.send_json({"id": 9000 + i, "cast": cast, "crew": crew})
        m = re.match(r"/api/v1/discover/(trending|movies|tv|movies/upcoming|tv/upcoming)$", p)
        if m:
            which = m.group(1)
            pick = {"trending": lambda t: True, "movies": lambda t: t["mediaType"] == "movie", "tv": lambda t: t["mediaType"] == "tv",
                    "movies/upcoming": lambda t: t["mediaType"] == "movie" and t["releaseDate"] >= "2025", "tv/upcoming": lambda t: t["mediaType"] == "tv" and t["firstAirDate"] >= "2023"}[which]
            return self.send_json({"page": 1, "results": [seerr_view(t, base) for t in SEERR.values() if pick(t)]})
        m = re.match(r"/api/v1/(movie|tv)/(\d+)$", p)
        if m:
            t = SEERR.get((m.group(1), int(m.group(2))))
            return self.send_json(seerr_view(t, base, full=True)) if t else self.send_json({"message": "Not found"}, 404)
        if p == "/api/v1/request":
            return self.send_json({"results": [dict(r, seasons=[{"seasonNumber": n} for n in r["seasons"]]) for r in SEERR_REQUESTS]})
        return self.send_json({"message": "Unknown"}, 404)

    def route(self, p, q):
        if p.startswith("/api/v1/"):
            return self.seerr(p, q)
        if p == "/library/sections/watchlist/all":
            base = f"http://127.0.0.1:{PORT}"
            out = []
            for k in WATCHLIST:
                if k in AWAY:
                    title, year, kind = AWAY[k]
                    out.append({"ratingKey": k, "guid": f"plex://{kind}/{k}", "type": kind, "title": title, "year": year, "thumb": base + art("poster", k, title, str(year))})
                else:
                    m = next((v for v in ITEMS.values() if v.get("guid", "").endswith(k)), None)
                    if m: out.append({"ratingKey": k, "guid": m["guid"], "type": m["type"], "title": m["title"], "year": m.get("year"), "thumb": base + m["thumb"]})
            return self.send_json({"MediaContainer": {"size": len(out), "totalSize": len(out), "Metadata": out}})
        if p == "/identity":
            return self.send_json({"MediaContainer": {"machineIdentifier": "demo", "version": "1.40.0"}})
        if p == "/dev/active":
            # What's being sent right now: for finding out who takes the connection.
            return self.send_json([v for v in list(ACTIVE.values()) if v["path"] != "/dev/active"])
        if p == "/dev/net":
            NET["kbps"] = int(q.get("kbps", ["0"])[0])
            NET["chaos"] = float(q.get("chaos", ["0"])[0])
            return self.send_json(NET)
        if p == "/dev/parts":
            PARTS_MODE["mode"] = q.get("mode", ["ok"])[0]
            PARTS_MODE["rate"] = q.get("rate", ["ok"])[0]
            PARTS_MODE["secs"] = float(q.get("secs", ["20"])[0])
            return self.send_json(PARTS_MODE)
        if p == "/library/sections":
            return self.send_json({"MediaContainer": {"size": 2, "Directory": SECTIONS}})
        m = re.match(r"/library/sections/(\d+)/all$", p)
        if m:
            section = m.group(1)
            kind = {"1": "movie", "2": "show", "3": "season", "4": "episode"}[q.get("type", ["1" if section == "1" else "2"])[0]]
            found = [view(k) for k, v in ITEMS.items() if v["type"] == kind and v["librarySectionID"] == section]
            if "director" in q:
                found = [view(k) for k, v in ITEMS.items() if v["librarySectionID"] == section and v["type"] in ("movie", "show") and any("7" + str(PEOPLE.index(r["tag"])) == q["director"][0] for r in v.get("Director", []))]
            elif "actor" in q:
                found = [view(k) for k, v in ITEMS.items() if v["librarySectionID"] == section and v["type"] in ("movie", "show") and any(r["id"] == q["actor"][0] for r in v.get("Role", []))]
            if "userRating>>" in q:
                found = [x for x in found if x.get("userRating", 0) > float(q["userRating>>"][0])]
            if q.get("sort", [""])[0].startswith("addedAt"):
                found.sort(key=lambda x: -x.get("addedAt", 0))
            start = int(q.get("X-Plex-Container-Start", ["0"])[0])
            size = int(q.get("X-Plex-Container-Size", ["100000"])[0])
            return self.send_json(container(found[start:start + size], totalSize=len(found), librarySectionID=section))
        m = re.match(r"/library/sections/(\d+)/recentlyAdded$", p)
        if m:
            section = m.group(1)
            kind = "movie" if section == "1" else "episode"
            found = sorted([view(k) for k, v in ITEMS.items() if v["type"] == kind and v["librarySectionID"] == section], key=lambda x: -x.get("addedAt", 0))[:30]
            return self.send_json(container(found))
        m = re.match(r"/library/sections/(\d+)/collections$", p)
        if m:
            return self.send_json(container([view(k) for k, v in COLLECTIONS.items() if v["librarySectionID"] == m.group(1)]))
        m = re.match(r"/library/collections/(\d+)/children$", p)
        if m:
            return self.send_json(container([view(k) for k in COLLECTION_ITEMS.get(m.group(1), [])]))
        m = re.match(r"/library/metadata/(\d+)$", p)
        if m:
            rk = m.group(1)
            if rk not in ITEMS and rk not in COLLECTIONS:
                return self.not_found()
            return self.send_json(container([view(rk, full=True)]))
        m = re.match(r"/library/metadata/(\d+)/extras$", p)
        if m:
            return self.send_json(container([view(k, full=True) for k in EXTRAS.get(m.group(1), [])]))
        m = re.match(r"/library/metadata/(5d\w+)/extras$", p)
        if m:
            base = f"http://127.0.0.1:{PORT}"
            it = next((v for v in ITEMS.values() if v.get("guid", "").endswith(m.group(1))), None)
            src = next(k for k, v in PARTS.items() if v[2] == "episode")
            clip = lambda n, t: {"ratingKey": f"iva-{n}{it['ratingKey']}", "type": "clip", "subtype": "trailer", "title": t, "year": 2022, "originallyAvailableAt": "2022-02-09", "duration": 180500, "thumb": base + it["art"],
                                 "Media": [{"bitrate": 3300, "width": 1280, "height": 720, "duration": 180500, "container": "mp4", "videoCodec": "h264", "Part": [{"key": f"/library/parts/{src}/1/file.mp4",
                                 "Stream": [{"streamType": 1, "codec": "h264"}, {"streamType": 2, "codec": "aac", "languageCode": "en", "channels": 2}]}]}]}
            return self.send_json(container([clip(1, "Final Trailer"), clip(2, "Anniversary Trailer")] if it else []))
        m = re.match(r"/library/metadata/(\d+)/children$", p)
        if m:
            return self.send_json(container([view(k, full=True) for k in CHILDREN.get(m.group(1), [])]))
        m = re.match(r"/library/metadata/(\d+)/allLeaves$", p)
        if m:
            return self.send_json(container([view(k, full=True) for k in leaves_of(m.group(1))]))
        m = re.match(r"/library/metadata/(\d+)/theme/\d+$", p)
        if m:
            # Twelve seconds of a soft chord, another one for each show.
            import array, io, math, wave
            base = 180 + int(m.group(1)) % 90
            rate = 22050
            tones = array.array("h", (int(5000 * sum(math.sin(2 * math.pi * base * k * i / rate) for k in (1, 1.25, 1.5))) for i in range(rate * 12)))
            out = io.BytesIO()
            with wave.open(out, "wb") as w:
                w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate); w.writeframes(tones.tobytes())
            return self.send_bytes(out.getvalue(), "audio/wav")
        m = re.match(r"/library/metadata/(\d+)/similar$", p)
        if m:
            rk = m.group(1)
            kind = ITEMS[rk]["type"]
            rng = random.Random(int(rk))
            pool = [k for k, v in ITEMS.items() if v["type"] == kind and k != rk]
            return self.send_json(container([view(k) for k in rng.sample(pool, min(12, len(pool)))]))
        m = re.match(r"/library/metadata/(\d+)/(poster|backdrop|still|person)/\d+$", p)
        if m:
            return self.image(f"{m.group(2)}_{m.group(1)}.jpg")
        if p == "/photo/:/transcode":
            url = q.get("url", [""])[0]
            m = re.match(r"/library/metadata/(\d+)/(poster|backdrop|still|person)/\d+", url)
            return self.image(f"{m.group(2)}_{m.group(1)}.jpg") if m else self.not_found()
        if p == "/status/sessions/history/all":
            # Plays spread over the last two weeks, newest first, some on the same day; a film twice.
            import time as _t
            now = int(_t.time())
            keys = [k for k, v in ITEMS.items() if v["type"] in ("movie", "episode")]
            rng = random.Random(7)
            out, at = [], now - 1800
            # An evening of one show first: three episodes in a row.
            binge = leaves_of("501")[:3][::-1] if "501" in ITEMS else []
            for i in range(26):
                rk = binge[i] if i < len(binge) else rng.choice(keys)
                v = dict(view(rk))
                v["viewedAt"] = at
                v["accountID"] = 1
                out.append(v)
                at -= 2700 if i < len(binge) - 1 else rng.choice([2400, 3600, 5400, 30000, 86400])
            return self.send_json(container(out))
        if p in ("/hubs/continueWatching/items", "/library/onDeck"):
            return self.send_json(container(self.on_deck(p == "/library/onDeck")))
        if p == "/hubs/search":
            text = q.get("query", [""])[0].lower()
            hits = [view(k) for k, v in list(ITEMS.items()) + list(COLLECTIONS.items()) if text in v["title"].lower() and v["type"] in ("movie", "show", "episode", "collection")]
            hubs = {}
            for h in hits:
                hubs.setdefault(h["type"], []).append(h)
            return self.send_json({"MediaContainer": {"Hub": [{"type": t, "Metadata": v[:30]} for t, v in hubs.items()]}})
        m = re.fullmatch(r"/playlists/(\d+)", p)
        if m:
            one = [x for x in PLAYLISTS.get(self.headers.get("X-Plex-Token") or "demo", []) if x["ratingKey"] == m.group(1)]
            return self.send_json({"MediaContainer": {"Metadata": one}}) if one else self.send_error(404)
        if p == "/playlists":
            return self.send_json({"MediaContainer": {"Metadata": PLAYLISTS.get(self.headers.get("X-Plex-Token") or "demo", [])}})
        if p in ("/:/scrobble", "/:/unscrobble"):
            rk = q.get("key", [""])[0]
            targets = leaves_of(rk) if rk in ITEMS and ITEMS[rk]["type"] in ("show", "season") else [rk]
            for t in targets:
                if p == "/:/scrobble":
                    STATE["views"][t] = STATE["views"].get(t, 0) + 1
                    STATE["lastViewed"][t] = int(time.time())
                else:
                    STATE["views"].pop(t, None)
                STATE["offsets"].pop(t, None)
            save_state()
            return self.send_json({})
        if p == "/:/websockets/notifications":
            return self.live()
        if p == "/:/timeline":
            tell({"type": "playing", "size": 1, "PlaySessionStateNotification": [{"sessionKey": "7", "clientIdentifier": self.headers.get("X-Plex-Client-Identifier", ""),
                  "ratingKey": q.get("ratingKey", [""])[0], "viewOffset": int(q.get("time", ["0"])[0]), "state": q.get("state", [""])[0]}]})
            rk = q.get("ratingKey", [""])[0]
            t = int(q.get("time", ["0"])[0])
            d = int(q.get("duration", ["1"])[0])
            state = q.get("state", [""])[0]
            if "duration" in ITEMS.get(rk, {}):
                if t > d * 0.9:
                    if state == "stopped" or t > d - 5000:
                        STATE["views"][rk] = STATE["views"].get(rk, 0) + (1 if STATE["offsets"].get(rk) else 0)
                        STATE["offsets"].pop(rk, None)
                elif t > 20000:
                    STATE["offsets"][rk] = t
                STATE["lastViewed"][rk] = int(time.time())
                save_state()
            return self.send_json({})
        if p == "/:/rate":
            if PARTS_MODE.get("rate") == "refuse":
                return self.send_bytes(b"", "text/plain", status=500)
            stars = float(q.get("rating", ["-1"])[0])
            if stars > 0:
                STATE.setdefault("ratings", {})[q["key"][0]] = stars
            else:
                STATE.setdefault("ratings", {}).pop(q["key"][0], None)
            save_state()
            return self.send_json({})
        m = re.match(r"/library/parts/(\d+)/\d+/file\.\w+$", p)
        if m:
            return self.file(m.group(1))
        m = re.match(r"/library/parts/(\d+)/indexes/sd$", p)
        if m:
            return self.send_bytes(bif(m.group(1)), "image/bif")
        m = re.match(r"/library/streams/(\d+(?:\.\w+)?)$", p)
        if m:
            return self.subtitle(m.group(1))
        # Subtitles the server's providers have (OpenSubtitles), as Plex answers.
        m = re.match(r"/library/metadata/(\d+)/subtitles$", p)
        if m:
            lang = q.get("language", ["en"])[0]
            offers = [{"id": 0, "key": f"/sub/{m.group(1)}/{lang}/{n}", "streamType": 3, "codec": "srt", "languageCode": lang, "providerTitle": "OpenSubtitles",
                       "score": score, "sourceKey": f"src{n}", "title": title, "displayTitle": title, "perfectMatch": n == 0}
                      for n, (title, score) in enumerate([("Exact.Release.1080p.WEB.srt", 98), ("Other.Release.BluRay.srt", 71), ("Fan.Subs.srt", 40)])]
            return self.send_json({"MediaContainer": {"size": len(offers), "Stream": offers}})
        if p == "/video/:/transcode/universal/start.m3u8":
            session = start_conversion(q)
            body = f"#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH={int(q.get('videoBitrate', ['4000'])[0]) * 1000},RESOLUTION={q.get('videoResolution', ['1280x720'])[0]}\nsession/{session}/base/index.m3u8\n"
            return self.send_bytes(body.encode(), "application/vnd.apple.mpegurl")
        m = re.match(r"/video/:/transcode/universal/session/([\w-]+)/base/(index\.m3u8|\d+\.ts)$", p)
        if m:
            return self.hls(m.group(1), m.group(2))
        if p == "/video/:/transcode/universal/stop":
            stop_conversion(q.get("session", [""])[0])
            return self.send_json({})
        return self.not_found()

    def on_deck(self, deck):
        out = []
        for rk, off in STATE["offsets"].items():
            # Plex takes its time with what was seen before.
            if "duration" in ITEMS.get(rk, {}) and not (os.environ.get("MOCK_LATE") and STATE["views"].get(rk) and off < 180000):
                out.append(view(rk))
        # The next episode of shows begun.
        for show in [k for k, v in ITEMS.items() if v["type"] == "show"]:
            leaves = leaves_of(show)
            seen = [i for i, e in enumerate(leaves) if STATE["views"].get(e)]
            if seen and seen[-1] + 1 < len(leaves):
                nxt = leaves[seen[-1] + 1]
                if not STATE["offsets"].get(nxt):
                    out.append(view(nxt))
        # As Plex has it: what was watched last first, an episode not begun with its show.
        def last(x):
            show = x.get("grandparentRatingKey")
            return x.get("lastViewedAt") or max([STATE["lastViewed"].get(e, 0) for e in leaves_of(show)] + [0] if show else [0])
        out.sort(key=lambda x: -last(x))
        return out

    def image(self, name):
        path = os.path.join(ART, name)
        if not os.path.exists(path):
            return self.not_found()
        data = open(path, "rb").read()
        self.send_response(200)
        self.send_header("Content-Type", "image/jpeg")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "max-age=86400")
        self.end_headers()
        self.wfile.write(data)

    def file(self, part_id):
        if part_id not in PARTS:
            return self.not_found()
        rk, path, name = PARTS[part_id]
        size = os.path.getsize(path)
        start, end = 0, size - 1
        # As some servers do: this file isn't handed out as it is, only as a download. Or it takes long to answer, or never does.
        if PARTS_MODE["mode"] == "refuse" and "download=1" not in self.path or PARTS_MODE["mode"] == "refuseall":
            return self.send_bytes(b"<html><head><title>Internal Server Error</title></head></html>", "text/html", status=500)
        if PARTS_MODE["mode"] == "hang":
            time.sleep(PARTS_MODE["secs"])
        rng = self.headers.get("Range")
        if rng:
            m = re.match(r"bytes=(\d*)-(\d*)", rng)
            if m:
                if m.group(1):
                    start = int(m.group(1))
                if m.group(2):
                    end = min(size - 1, int(m.group(2)))
        if start >= size:
            self.send_response(416)
            self.send_header("Content-Range", f"bytes */{size}")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(206 if rng else 200)
        self.send_header("Content-Type", "video/x-matroska" if path.endswith("mkv") else "video/mp4")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        if rng:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        with open(path, "rb") as f:
            f.seek(start)
            left = end - start + 1
            while left > 0:
                n = min(64 << 10, left)
                chunk = f.read(n)
                if not chunk:
                    break
                throttle(len(chunk))
                self.wfile.write(chunk)
                left -= len(chunk)
                if id(self) in ACTIVE:
                    ACTIVE[id(self)]["sent"] += len(chunk)

    def subtitle(self, sid):
        if sid in EXTERNAL:
            return self.send_bytes(open(EXTERNAL[sid], "rb").read(), "text/plain")
        part_id, index = str(int(sid) // 100), int(sid) % 100
        if part_id not in PARTS:
            return self.not_found()
        rk, path, name = PARTS[part_id]
        out = subprocess.run([FFMPEG, "-loglevel", "error", "-i", path, "-map", f"0:{index}", "-c:s", "srt", "-f", "srt", "-"], capture_output=True).stdout
        return self.send_bytes(out, "text/plain")

    def hls(self, session, name):
        with SESSIONS_LOCK:
            s = SESSIONS.get(session)
        if not s:
            return self.not_found()
        path = os.path.join(s["dir"], name)
        # Like Plex: a piece that isn't made yet is waited for, a little.
        for _ in range(60):
            if os.path.exists(path):
                if name.endswith(".ts"):
                    playlist = open(os.path.join(s["dir"], "index.m3u8")).read() if os.path.exists(os.path.join(s["dir"], "index.m3u8")) else ""
                    if name in playlist:
                        break
                else:
                    break
            time.sleep(0.1)
        if not os.path.exists(path):
            return self.not_found()
        data = open(path, "rb").read()
        self.send_bytes(data, "video/mp2t" if name.endswith(".ts") else "application/vnd.apple.mpegurl", throttled=name.endswith(".ts"))

def main():
    os.makedirs(WORK, exist_ok=True)
    build()
    build_seerr()
    load_state()
    missing = [e for e in ART_ENTRIES if not os.path.exists(os.path.join(ART, e["file"]))]
    if missing:
        unique = {e["file"]: e for e in missing}
        manifest = os.path.join(WORK, "art.json")
        json.dump(list(unique.values()), open(manifest, "w"))
        print(f"rendering {len(unique)} pictures…", flush=True)
        subprocess.run(["swift", os.path.join(HERE, "make-art.swift"), manifest, ART], check=True)
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    server.daemon_threads = True
    print(f"mock Plex on http://127.0.0.1:{PORT} · {sum(1 for v in ITEMS.values() if v['type'] == 'movie')} films, {sum(1 for v in ITEMS.values() if v['type'] == 'show')} shows", flush=True)
    server.serve_forever()

if __name__ == "__main__":
    main()
