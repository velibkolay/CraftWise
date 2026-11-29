"""Real item icons for the UI preview (#441), resolved at render time and never committed.

The addon gets an icon as a file ID. The chain, every step from a source Blizzard or the community publishes:

1. item ID -> icon file ID: the client's own `Item` table (IconFileDataID) on wago.tools, the same site and
   build the generators in tools/ use (BUILD below).
2. file ID -> icon name: the community listfile (github.com/wowdev/wow-listfile), streamed once; only the
   few hundred IDs asked for are kept.
3. icon name -> image: Blizzard's render CDN, https://render.worldofwarcraft.com/us/icons/56/<name>.jpg.

Everything downloaded sits in tools/preview/.cache/ (ignored by git). An icon that cannot be resolved stays the
neutral box; `--offline` never touches the network. Nothing from Wowhead or zamimg.
"""
import csv
import io
import json
import re
import urllib.request
from pathlib import Path

CACHE = Path(__file__).resolve().parent / ".cache"
BUILD = "1.60.1.70938"  # tools/gen_thresholds.py
ITEM_URL = f"https://wago.tools/db2/Item/csv?build={BUILD}"
LISTFILE_URL = "https://github.com/wowdev/wow-listfile/releases/latest/download/community-listfile.csv"
CDN = "https://render.worldofwarcraft.com/us/icons/56/{name}.jpg"
AGENT = "craftwise-ui-preview (github.com/velibkolay/CraftWise)"


def _get(url, timeout=120):
    req = urllib.request.Request(url, headers={"User-Agent": AGENT})
    return urllib.request.urlopen(req, timeout=timeout)


def item_icon_ids(item_ids, offline=False):
    """{item ID: icon file ID} for the IDs the client's Item table knows."""
    CACHE.mkdir(parents=True, exist_ok=True)
    path = CACHE / f"Item-{BUILD}.csv"
    if not path.exists():
        if offline:
            return {}
        with _get(ITEM_URL) as r:
            data = r.read()
        if not data.strip() or data.lstrip().startswith(b"<"):
            raise ValueError("wago.tools did not return the Item table")
        path.write_bytes(data)
    want = {int(i) for i in item_ids}
    out = {}
    for row in csv.DictReader(io.StringIO(path.read_text(encoding="utf-8"))):
        try:
            i = int(row["ID"])
        except (KeyError, ValueError):
            continue
        if i in want and row.get("IconFileDataID", "0") not in ("", "0"):
            out[i] = int(row["IconFileDataID"])
    return out


def icon_names(file_ids, offline=False):
    """{file ID: icon name} (lower case, no folder or extension) from the community listfile."""
    CACHE.mkdir(parents=True, exist_ok=True)
    path = CACHE / "icon-names.json"
    known = json.loads(path.read_text()) if path.exists() else {}
    want = {str(int(i)) for i in file_ids}
    missing = {i for i in want if i not in known}
    if missing and not offline:
        found = {}
        with _get(LISTFILE_URL, timeout=300) as r:
            for raw in io.TextIOWrapper(r, encoding="utf-8", errors="replace"):
                sep = raw.find(";")
                if sep < 0:
                    continue
                fid = raw[:sep]
                if fid in missing:
                    m = re.match(r"interface/icons/([^/;]+)\.blp", raw[sep + 1:].strip(), re.I)
                    if m:
                        found[fid] = m.group(1).lower()
        for fid in missing:
            known[fid] = found.get(fid)  # None: checked, the listfile has no icon of that ID
        path.write_text(json.dumps(known, sort_keys=True))
    return {int(k): v for k, v in known.items() if k in want and v}


def icon_image(name, offline=False):
    """The cached or downloaded 56 x 56 JPG of an icon, or None."""
    folder = CACHE / "icons"
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / f"{name}.jpg"
    if path.exists():
        return path
    if offline or not re.fullmatch(r"[a-z0-9_\-]+", name):
        return None
    try:
        with _get(CDN.format(name=name), timeout=30) as r:
            data = r.read()
    except Exception:
        return None
    if not data.startswith(b"\xff\xd8"):
        return None
    path.write_bytes(data)
    return path


def item_qualities(item_ids, offline=False):
    """{item ID: quality 0-5} from the client's ItemSparse (OverallQualityID): tools/.cache, where the generators
    (tools/gen_item_names.py) keep it, or downloaded there from wago.tools the same way."""
    path = Path(__file__).resolve().parents[1] / ".cache" / f"ItemSparse-{BUILD}.csv"
    if not path.exists():
        if offline:
            return {}
        path.parent.mkdir(parents=True, exist_ok=True)
        with _get(f"https://wago.tools/db2/ItemSparse/csv?build={BUILD}", timeout=300) as r:
            data = r.read()
        if not data.strip() or data.lstrip().startswith(b"<"):
            raise ValueError("wago.tools did not return ItemSparse")
        path.write_bytes(data)
    want = {int(i) for i in item_ids}
    out = {}
    for row in csv.DictReader(io.StringIO(path.read_text(encoding="utf-8"))):
        try:
            i = int(row["ID"])
        except (KeyError, ValueError):
            continue
        if i in want:
            out[i] = int(row["OverallQualityID"])
    return out
