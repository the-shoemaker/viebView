#!/usr/bin/env python3
"""The development server (scripts/dev/mock-server.py) with the showcase library in it: real films and series under free
licences instead of made-up ones. Run fetch.py first.

    python3 scripts/showcase/serve.py [port]          VIEBVIEW_LANGUAGE=de: the libraries have German names
    VIEBVIEW_SERVER=http://127.0.0.1:32410 VIEBVIEW_NAMES="Home" <a test build of viebView>
"""
import importlib.util, json, os, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
HOME = os.environ.get("VIEBVIEW_SHOWCASE") or os.path.expanduser("~/Library/Caches/viebView-showcase")
os.environ["VIEBVIEW_MEDIA"] = HOME
spec = importlib.util.spec_from_file_location("mock", os.path.join(HERE, "..", "dev", "mock-server.py"))
mock = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mock)

LIBRARY = json.load(open(os.path.join(HERE, "library.json")))
German = os.environ.get("VIEBVIEW_LANGUAGE") == "de"
if German:
    # The texts a German server would have. Titles stay as they are.
    texts = json.load(open(os.path.join(HERE, "library.de.json")))
    for one in LIBRARY["movies"] + LIBRARY["shows"]:
        one["genres"] = [texts["genres"].get(g, g) for g in one["genres"]]
        if "season" in one: one["season"] = texts["season"]
        for x in [one] + one.get("episodes", []): x["summary"] = texts["summaries"].get(str(x["id"]), x["summary"])
DAY = 86400
people = {}


def person(name):
    if name not in people:
        people[name] = 1000 + len(people)
        mock.PEOPLE.append(name)
    return people[name]


def image(kind, ident):
    # The date of the file, so that a new picture shows at once.
    path = os.path.join(mock.ART, f"{kind}_{ident}.jpg")
    return f"/library/metadata/{ident}/{kind}/{int(os.path.getmtime(path))}" if os.path.exists(path) else None


def media(item, size, part):
    """How the file is described: from the file itself, or for films only shown, from the list."""
    key = item.get("film")
    path = key and os.path.join(HOME, "films", key + "." + LIBRARY["films"][key]["kind"])
    if path and os.path.exists(path):
        mock.FILES[key] = "films/" + os.path.basename(path)
        mock.PARTS[str(part)] = (str(item["id"]), path, key)
        return mock.media_for(str(item["id"]), key, part)
    width, height = size
    names = "4k" if width >= 2800 else "1080" if height >= 1000 or width >= 1900 else "720"
    streams = [{"id": part * 100, "index": 0, "streamType": 1, "codec": "h264", "width": width, "height": height, "displayTitle": f"{names} (H.264)"},
               {"id": part * 100 + 1, "index": 1, "streamType": 2, "codec": "aac", "channels": 2, "selected": True, "displayTitle": "Stereo (AAC)"}]
    long = item["seconds"] * 1000
    return {"id": part, "duration": long, "bitrate": 6200, "width": width, "height": height, "container": "mkv", "videoCodec": "h264", "audioCodec": "aac", "audioChannels": 2,
            "videoResolution": names, "videoFrameRate": "24p", "Part": [{"id": part, "key": f"/library/parts/{part}/{mock.NOW}/file.mkv", "size": item["seconds"] * 775000, "container": "mkv",
                                                                       "duration": long, "file": f"/media/{item['title']}.mkv", "Stream": streams}]}


def common(item, kind):
    out = {"ratingKey": str(item["id"]), "type": kind, "title": item["title"], "year": item["year"], "originallyAvailableAt": item["date"], "updatedAt": mock.NOW,
           "summary": item["summary"], "studio": item["studio"], "thumb": image("poster", item["id"]), "art": image("backdrop", item["id"]),
           "Genre": [{"tag": g} for g in item["genres"]], "Country": [{"tag": item["country"]}],
           "Role": [{"id": str(person(name)), "tag": name, "role": role} for name, role in item["cast"]]}
    if item["title"].startswith("The "): out["titleSort"] = item["title"][4:]
    if "original" in item: out["originalTitle"] = item["original"]
    return {k: v for k, v in out.items() if v not in (None, [], "")}


def build():
    mock.PEOPLE.clear()
    part = 2000
    for n, film in enumerate(LIBRARY["movies"]):
        part += 1
        m = common(film, "movie")
        m.update({"key": f"/library/metadata/{film['id']}", "librarySectionID": "1", "addedAt": mock.NOW - n * 2 * DAY - 3600, "guid": f"plex://movie/5d77{film['id']:08x}",
                  "tagline": film.get("tagline", ""), "Director": [{"tag": d} for d in film["director"]], "Writer": [{"tag": w} for w in film["writer"]]})
        for name in film["director"] + film["writer"]: person(name)
        m["Media"] = [media(film, film["size"], part)]
        m["duration"] = m["Media"][0]["duration"]
        mock.ITEMS[m["ratingKey"]] = m
    for n, show in enumerate(LIBRARY["shows"]):
        rk, sk = str(show["id"]), str(show["id"] + 1)
        added = mock.NOW - n * 3 * DAY - 7200
        s = common(show, "show")
        s.update({"key": f"/library/metadata/{rk}/children", "librarySectionID": "2", "addedAt": added, "childCount": 1, "leafCount": len(show["episodes"]), "guid": f"plex://show/5d9c{show['id']:08x}"})
        mock.ITEMS[rk] = s
        mock.ITEMS[sk] = {"ratingKey": sk, "key": f"/library/metadata/{sk}/children", "type": "season", "title": show["season"], "index": 1, "parentRatingKey": rk, "parentTitle": show["title"],
                          "parentThumb": s["thumb"], "parentArt": s["art"], "thumb": s["thumb"], "librarySectionID": "2", "leafCount": len(show["episodes"]), "addedAt": added, "parentGuid": s["guid"]}
        mock.CHILDREN[rk], mock.CHILDREN[sk] = [sk], []
        for e in show["episodes"]:
            part += 1
            ek = str(e["id"])
            one = {"ratingKey": ek, "key": f"/library/metadata/{ek}", "type": "episode", "title": e["title"], "index": e["number"], "parentIndex": 1, "parentRatingKey": sk, "parentTitle": show["season"],
                   "grandparentRatingKey": rk, "grandparentTitle": show["title"], "grandparentThumb": s["thumb"], "grandparentArt": s["art"], "grandparentGuid": s["guid"], "thumb": image("still", ek),
                   "librarySectionID": "2", "originallyAvailableAt": e["date"], "addedAt": added + e["number"], "summary": e["summary"], "Role": [], "Media": [media(e, show["size"], part)]}
            one["duration"] = one["Media"][0]["duration"]
            mock.ITEMS[ek] = {k: v for k, v in one.items() if v is not None}
            mock.CHILDREN[sk].append(ek)
    for c in LIBRARY["collections"]:
        first, k = c["movies"][0], str(c["id"])
        mock.COLLECTIONS[k] = {"ratingKey": k, "key": f"/library/collections/{k}/children", "type": "collection", "title": c["title"], "subtype": "movie", "librarySectionID": "1",
                               "thumb": image("poster", first), "art": image("backdrop", first), "summary": c["summary"], "childCount": len(c["movies"]), "addedAt": mock.NOW}
        mock.COLLECTION_ITEMS[k] = [str(m) for m in c["movies"]]


def load_state():
    """The same evening every time: a few things begun, some seen."""
    now = mock.NOW
    mock.STATE.all["demo"] = {"views": {k: 1 for k in ("108", "110", "111", "113", "210", "310", "311", "410", "411", "412", "510", "511", "512", "513", "514")}, "offsets": {"105": 311000, "102": 144000, "312": 96000, "112": 3400000},
                              "lastViewed": {"105": now - 3600, "102": now - 2 * DAY, "312": now - 7200, "112": now - DAY, "210": now - 5 * 3600, "412": now - 3 * DAY, "108": now - 9 * DAY, "111": now - 12 * DAY},
                              "ratings": {"101": 10.0, "111": 9.0}}


mock.SECTIONS[:] = [{"key": "1", "type": "movie", "title": "Filme" if German else "Films"}, {"key": "2", "type": "show", "title": "Serien" if German else "TV Shows"}]
mock.WATCHLIST[:] = ["5d77%08x" % 103, "5d9c%08x" % 300]
mock.AWAY.clear()
mock.build, mock.build_seerr, mock.load_state, mock.save_state = build, lambda: None, load_state, lambda: None

if __name__ == "__main__":
    mock.main()
