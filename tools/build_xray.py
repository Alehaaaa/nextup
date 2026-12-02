"""Builds per-movie X-Ray JSON files from the Zenodo dataset
"Scene-level movie data from Amazon X-Ray in the US market combined with IMDb"
(doi:10.5281/zenodo.17659734, CC BY 4.0).

Output: <out>/index.json and <out>/movie/<imdb>.json
"""
import csv, json, os, re, sys, html
from ftfy import fix_text

def fix(s):
    # The source CSVs are double-encoded (UTF-8 read as Latin-1), e.g. 'JosÃ©' -> 'José'.
    if not s:
        return s
    r = fix_text(s)
    if any(m in r for m in ("Ã", "Â", "â\u20ac")):  # ftfy is conservative; retry the round-trip ourselves
        try:
            alt = s.encode("latin-1").decode("utf-8")
            if "Ã" not in alt and "\ufffd" not in alt:
                r = fix_text(alt)
        except (UnicodeDecodeError, UnicodeEncodeError):
            pass
    return r
import xml.etree.ElementTree as ET

SRC, OUT = sys.argv[1], sys.argv[2]
os.makedirs(f"{OUT}/movie", exist_ok=True)

def ttml_time(s):
    m = re.match(r"(\d+):(\d+):(\d+(?:\.\d+)?)$", s)
    if m: return int(round((int(m[1])*3600 + int(m[2])*60 + float(m[3]))*1000))
    m = re.match(r"([\d.]+)(ms|s|t)$", s)
    if m:
        v=float(m[1]); return int(round(v if m[2]=="ms" else v*1000 if m[2]=="s" else v/10000))
    raise ValueError(s)

NON_SPEECH = re.compile(r"^\s*(\[[^\]]*\]|\([^)]*\)|♪[^♪]*♪?|[♪♫\s-])+\s*$")
def cues(path):
    ns = {"t": "http://www.w3.org/ns/ttml"}
    root = ET.parse(path).getroot()
    out = []
    for p in root.iter("{http://www.w3.org/ns/ttml}p"):
        b, e = p.get("begin"), p.get("end")
        if not b or not e: continue
        text = " ".join("".join(p.itertext()).split())
        if not text or NON_SPEECH.match(text): continue
        s, t = ttml_time(b), ttml_time(e)
        if t > s: out.append([s, t])
    out.sort()
    return out

meta = list(csv.DictReader(open(f"{SRC}/metadata_with_subtitles_tmdb.csv", encoding="utf-8")))
index, stats = {}, {"movies": 0, "with_cues": 0, "no_people": 0}
for row in meta:
    f = row["file"]; d = f"{SRC}/xrays/{f}"
    if not os.path.isdir(d): continue
    imdb = "tt" + row["imdb_id"].strip().split(".")[0].zfill(7)
    people = list(csv.DictReader(open(f"{d}/people.csv", encoding="utf-8"))) if os.path.getsize(f"{d}/people.csv") > 2 else []
    cast, pos = [], {}
    for p in people:
        nid = p["name_id"].strip()
        if not nid or nid in pos: continue
        pos[nid] = len(cast)
        c = {"id": nid, "name": fix(p["person"].strip())}
        if p.get("character", "").strip(): c["character"] = fix(html.unescape(p["character"].strip()))
        cast.append(c)
    scenes = {}
    for s in csv.DictReader(open(f"{d}/scenes.csv", encoding="utf-8")) if os.path.getsize(f"{d}/scenes.csv") > 2 else []:
        scenes[s["scene"]] = [int(float(s["start"])), int(float(s["end"])), []]
    pis = f"{d}/people_in_scenes.csv"
    if os.path.exists(pis) and os.path.getsize(pis) > 2:
        for r in csv.DictReader(open(pis, encoding="utf-8")):
            sc = scenes.setdefault(r["scene"], [int(float(r["start"])), int(float(r["end"])), []])
            nid = (r["name_id"] or "").strip()
            if not nid: continue
            if nid not in pos:  # in a scene but not in the cast list
                pos[nid] = len(cast); cast.append({"id": nid, "name": ""})
            ts = int(float(r["timestamp"])) if r["timestamp"] else sc[0]
            if not any(x[0] == pos[nid] for x in sc[2]): sc[2].append([pos[nid], ts])
    scene_list = sorted(scenes.values(), key=lambda x: x[0])
    for s in scene_list: s[2].sort(key=lambda x: x[1])
    # drop cast with no name (rare) only if never needed for display: keep id so app can look it up
    if not scene_list: continue
    sub_dir = f"{SRC}/subtitles/{f}"; ref = []
    if os.path.isdir(sub_dir):
        files = sorted(os.listdir(sub_dir))
        cands = [x for x in files if x.endswith("_en.ttml2")] + [x for x in files if not x.endswith("_en.ttml2")]
        for c in cands:
            try: ref = cues(f"{sub_dir}/{c}")
            except Exception as e: print("bad ttml", f, c, e); continue
            if len(ref) >= 50: break
    year = row["year"].split(".")[0] if row["year"] else None
    tmdb = row["tmdb_id"].split(".")[0] if row["tmdb_id"] else None
    doc = {"v": 1, "imdb": imdb, "title": fix(row["title"]), "runtime": max(s[1] for s in scene_list),
           "cast": cast, "scenes": scene_list}
    if year: doc["year"] = int(year)
    if tmdb: doc["tmdb"] = int(tmdb)
    asin = re.search(r"/dp/([A-Z0-9]{10})", row["link"] or "")
    if asin: doc["asin"] = asin[1]
    if ref: doc["cues"] = ref; stats["with_cues"] += 1
    if not cast: stats["no_people"] += 1
    if imdb in index: print("dup", imdb, f); continue
    json.dump(doc, open(f"{OUT}/movie/{imdb}.json", "w"), separators=(",", ":"), ensure_ascii=False)
    index[imdb] = {"t": fix(row["title"]), "y": int(year) if year else None}
    stats["movies"] += 1
json.dump({"v": 1, "source": "doi:10.5281/zenodo.17659734 (CC BY 4.0)", "movies": sorted(index)},
          open(f"{OUT}/index.json", "w"), separators=(",", ":"))
print(stats)
