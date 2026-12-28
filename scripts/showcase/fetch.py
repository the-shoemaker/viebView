#!/usr/bin/env python3
"""Fetches the showcase library: real films and series under free licences, for screenshots and demos.

library.json names every picture with its source, credit and licence. Everything lands in a folder outside the
repository, nothing of it is committed. Needs ffmpeg. Runs again without loading anything twice.

    python3 scripts/showcase/fetch.py            pictures, and the films marked "play"
    python3 scripts/showcase/fetch.py --credits  prints the credits as Markdown
"""
import json, os, re, subprocess, sys, time, urllib.error, urllib.parse, urllib.request, zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
HOME = os.environ.get("VIEBVIEW_SHOWCASE") or os.path.expanduser("~/Library/Caches/viebView-showcase")
LIBRARY = json.load(open(os.path.join(HERE, "library.json")))
AGENT = {"User-Agent": "showcase-fetch/1.0 (command line)"}


def get(url, out):
    """One file, whole or not at all. Waits as long as the server asks."""
    if os.path.exists(out):
        return out
    os.makedirs(os.path.dirname(out), exist_ok=True)
    for _ in range(6):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=AGENT), timeout=120) as r, open(out + ".part", "wb") as w:
                while block := r.read(1 << 20):
                    w.write(block)
            os.rename(out + ".part", out)
            print("got", os.path.basename(out), flush=True)
            time.sleep(3)
            return out
        except urllib.error.HTTPError as e:
            if e.code != 429:
                raise
            wait = int(e.headers.get("Retry-After") or 60)
            print(f"  the server asks to wait {wait} s", flush=True)
            time.sleep(wait + 5)
    raise SystemExit(f"couldn't fetch {url}")


def commons(name):
    """A file on Wikimedia Commons by its name."""
    out = os.path.join(HOME, "originals", name.replace(" ", "_").replace("/", "_"))
    return get("https://commons.wikimedia.org/wiki/Special:FilePath/" + urllib.parse.quote(name.replace(" ", "_")), out)


def film(key):
    """The local file of a film, or its address when it's only looked into."""
    f = LIBRARY["films"][key]
    if f.get("stream"):
        return f["url"]
    out = os.path.join(HOME, "films", key + "." + f["kind"])
    if not os.path.exists(out):
        if f["url"].endswith(".zip"):
            packed = get(f["url"], out + ".zip")
            with zipfile.ZipFile(packed) as z:
                inside = max(z.infolist(), key=lambda i: i.file_size)
                with z.open(inside) as r, open(out + ".part", "wb") as w:
                    while block := r.read(1 << 20):
                        w.write(block)
            os.rename(out + ".part", out)
            os.remove(packed)
        else:
            get(f["url"], out)
    return out


def picture(source, out, width):
    """One picture, as a JPEG no wider than asked."""
    if os.path.exists(out):
        return
    os.makedirs(os.path.dirname(out), exist_ok=True)
    crop = source["crop"] + "," if "crop" in source else ""
    scale = f"{crop}scale='min({width},iw)':-2:flags=lanczos"
    if "film" in source:
        cut = LIBRARY["films"][source["film"]].get("crop")
        where = ["-user_agent", AGENT["User-Agent"]] if LIBRARY["films"][source["film"]].get("stream") else []
        head = where + ["-ss", str(source["at"]), "-i", film(source["film"])]
        scale = (cut + "," if cut else "") + scale
    else:
        head = ["-i", commons(source["commons"]) if "commons" in source else get(source["url"], os.path.join(HOME, "originals", source["url"].split("/")[-1]))]
    for wait in (30, 300, 600, 0):
        subprocess.run(["ffmpeg", "-v", "error", *head, "-frames:v", "1", "-vf", scale, "-q:v", "2", "-update", "1", "-y", out], stdin=subprocess.DEVNULL)
        if os.path.exists(out):
            return print("made", os.path.basename(out), flush=True)
        time.sleep(wait)
    print("MISSING", os.path.basename(out), flush=True)


def pictures():
    for item in LIBRARY["shows"] + LIBRARY["movies"]:
        yield item["poster"], os.path.join(HOME, "art", f"poster_{item['id']}.jpg"), 1000
        yield item["backdrop"], os.path.join(HOME, "art", f"backdrop_{item['id']}.jpg"), 2560
        for e in item.get("episodes", []):
            yield e["still"], os.path.join(HOME, "art", f"still_{e['id']}.jpg"), 1280


def credits():
    for item in LIBRARY["movies"] + LIBRARY["shows"]:
        print(f"- *{item['title']}* ({item['year']}): {item['credit']}. {item['licence']}. [Source]({item['source']})")


if __name__ == "__main__":
    if "--credits" in sys.argv:
        credits()
    else:
        for source, out, width in pictures():
            picture(source, out, width)
        for key, f in LIBRARY["films"].items():
            if f.get("play"):
                film(key)
        print(f"ready in {HOME}")
