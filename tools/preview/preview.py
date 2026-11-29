#!/usr/bin/env python3
"""UI preview (#441): renders CraftWise's own frames to a PNG, outside the game.

    python tools/preview/preview.py <screen> [--data SavedVariables.lua] [--out file.png] [--scale 2]

See docs/preview.md. Needs: Python 3.10+, lupa (real Lua 5.1), Pillow, and Chrome or Edge for the screenshot.
"""
import argparse
import html
import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MEDIA = ROOT / "CraftWise" / "Media"
FONTS = MEDIA / "Fonts"
PREVIEW = ROOT / "tools" / "preview"

FONT_STAND_IN = "AtkinsonHyperlegibleNext-Regular"


def die(msg):
    print("preview: " + msg, file=sys.stderr)
    sys.exit(2)


try:
    from lupa.lua51 import LuaRuntime
except ImportError:
    die("lupa is missing (pip install lupa): it is the Lua 5.1 the addon runs in")
try:
    from PIL import Image, ImageFont
except ImportError:
    die("Pillow is missing (pip install pillow)")


sys.path.insert(0, str(Path(__file__).resolve().parent))
import icons  # noqa: E402  (tools/preview/icons.py)

# ---------------------------------------------------------------------------------------------------
# Text measuring with the bundled fonts (the client measures its own way; docs/preview.md says where)
# ---------------------------------------------------------------------------------------------------

_fonts = {}


def font_stem(path: str) -> str:
    stem = re.split(r"[\\/]", path)[-1]
    stem = re.sub(r"\.ttf$", "", stem, flags=re.I)
    return stem if (FONTS / (stem + ".ttf")).exists() else FONT_STAND_IN


def pil_font(path: str, size: float):
    stem = font_stem(path)
    key = (stem, round(float(size), 2))
    f = _fonts.get(key)
    if f is None:
        f = ImageFont.truetype(str(FONTS / (stem + ".ttf")), max(1, round(float(size))))
        _fonts[key] = f
    return f


def measure(path, size, text):
    return pil_font(path, size).getlength(text)


def metrics(path, size):
    a, d = pil_font(path, size).getmetrics()
    return a, d


# ---------------------------------------------------------------------------------------------------
# Lua side
# ---------------------------------------------------------------------------------------------------

def run_lua(args):
    os.chdir(ROOT)
    lua = LuaRuntime(unpack_returned_tuples=True, encoding="utf-8")
    g = lua.globals()
    names = {}
    nf = ROOT / "web" / "public" / "data" / "itemnames.json"
    if nf.exists():
        names = json.loads(nf.read_text(encoding="utf-8")).get("names", {})
    icon_ids = {}
    if not args.no_icons:
        try:
            icon_ids = icons.item_icon_ids(names.keys(), offline=args.offline)
        except Exception as e:  # no network, a changed table: the boxes stay
            print(f"preview: item icons unavailable ({e}); drawing plain boxes", file=sys.stderr)
    quality = {}
    try:
        quality = icons.item_qualities(names.keys(), offline=args.offline)
    except Exception as e:
        print(f"preview: item qualities unavailable ({e}); every item is common", file=sys.stderr)
    saved = [str(Path(p).resolve()).replace("\\", "/") for p in (args.data or [])]
    cfg = lua.table_from({
        "root": str(ROOT).replace("\\", "/"),
        "width": args.canvas[0], "height": args.canvas[1],
        "measure": measure, "metrics": metrics,
        "saved": lua.table_from(saved),
        "screen": args.screen,
        "windowWidth": args.width, "windowHeight": args.height, "wholeRows": args.whole_rows,
        "iconIDs": lua.table_from(icon_ids), "itemQuality": lua.table_from(quality),
        "itemNames": lua.table_from(names),
        "useFixture": (not saved) or args.fixture,
        "fixture": str(PREVIEW / "fixtures" / "sample.lua").replace("\\", "/"),
    })
    g.PREVIEW_CONFIG = cfg
    scene_json = lua.execute(
        'return dofile(PREVIEW_CONFIG.root .. "/tools/preview/render.lua")(PREVIEW_CONFIG)'
    )
    return json.loads(scene_json)


# ---------------------------------------------------------------------------------------------------
# Page
# ---------------------------------------------------------------------------------------------------

WHITE = "interface\\buttons\\white8x8"
OWN = "interface\\addons\\craftwise\\media\\"


def norm(path):
    return str(path or "").lower().replace("/", "\\")


def css_rgba(c, a=1.0):
    r, g, b = (max(0, min(255, round(float(v) * 255))) for v in c[:3])
    alpha = (c[3] if len(c) > 3 and c[3] is not None else 1.0) * a
    return f"rgba({r},{g},{b},{alpha:.3f})"


def css_hex(c):
    r, g, b = (max(0, min(255, round(float(v) * 255))) for v in c[:3])
    return f"#{r:02x}{g:02x}{b:02x}"


class Page:
    def __init__(self, scene, outdir: Path, offline=False, no_icons=False):
        self.scene = scene
        self.icon_src = {}  # file ID -> cached JPG
        if not no_icons:
            fids = set()
            for it in scene["items"]:
                f = it.get("file")
                if f and str(f).isdigit() and int(f) != 134400:
                    fids.add(int(f))
                for ln in it.get("lines", []):
                    for sg in ln["segs"]:
                        if str(sg.get("tex", "")).isdigit() and int(sg["tex"]) != 134400:
                            fids.add(int(sg["tex"]))
            try:
                for fid, name in icons.icon_names(fids, offline=offline).items():
                    path = icons.icon_image(name, offline=offline)
                    if path:
                        self.icon_src[fid] = path
            except Exception as e:
                print(f"preview: icons not resolved ({e}); drawing plain boxes", file=sys.stderr)
        self.out = outdir
        self.assets = outdir / "assets"
        self.assets.mkdir(parents=True, exist_ok=True)
        self.fonts_used = set()
        self.standins = set()
        self.images = {}
        self.parts = []

    # -- images --------------------------------------------------------------------------------
    def own_png(self, path, tint=None, texcoord=None, desat=False):
        """A CraftWise texture as PNG: cropped by texcoord, desaturated and tinted as the client does."""
        name = norm(path)[len(OWN):]
        src = None
        for cand in (MEDIA / (name + ".tga"), MEDIA / name):
            if cand.is_file():
                src = cand
                break
        if src is None:
            for cand in MEDIA.iterdir():
                if cand.stem.lower() == name:
                    src = cand
        if src is None:
            return None
        return self.image_png(src, name, tint, texcoord, desat)

    def image_png(self, src, name, tint=None, texcoord=None, desat=False):
        key = (name, tuple(tint or ()), tuple(texcoord or ()), bool(desat))
        if key in self.images:
            return self.images[key]
        im = Image.open(src).convert("RGBA")
        if texcoord and len(texcoord) == 8:
            xs = [texcoord[i] for i in (0, 2, 4, 6)]
            ys = [texcoord[i] for i in (1, 3, 5, 7)]
            l, r, t, b = min(xs), max(xs), min(ys), max(ys)
            W, H = im.size
            box = (round(l * W), round(t * H), max(round(l * W) + 1, round(r * W)), max(round(t * H) + 1, round(b * H)))
            im = im.crop(box)
            if texcoord[0] > texcoord[4]:
                im = im.transpose(Image.FLIP_LEFT_RIGHT)
            if texcoord[1] > texcoord[3]:
                im = im.transpose(Image.FLIP_TOP_BOTTOM)
        px = im.load()
        w, h = im.size
        t4 = (list(tint) + [1, 1, 1, 1])[:4] if tint else [1, 1, 1, 1]
        tr, tg, tb, ta = t4
        for y in range(h):
            for x in range(w):
                r, g, b, a = px[x, y]
                if desat:
                    v = round(0.299 * r + 0.587 * g + 0.114 * b)
                    r = g = b = v
                px[x, y] = (round(r * tr), round(g * tg), round(b * tb), round(a * ta))
        fname = f"t{len(self.images)}_{re.sub(r'[^a-z0-9]+', '', name)}.png"
        im.save(self.assets / fname)
        self.images[key] = "assets/" + fname
        return self.images[key]

    # -- items ---------------------------------------------------------------------------------
    @staticmethod
    def clip_style(c, ox, oy, x, y, w, h):
        if not c:
            return ""
        top, left = (c["t"] - oy) - y, (c["l"] - ox) - x
        right, bottom = (x + w) - (c["l"] - ox + c["w"]), (y + h) - (c["t"] - oy + c["h"])
        return f"clip-path:inset({top:.2f}px {right:.2f}px {bottom:.2f}px {left:.2f}px);"

    def add_tex(self, it, ox, oy):
        x, y, w, h = it["x"] - ox, it["y"] - oy, it["w"], it["h"]
        base = f"left:{x:.2f}px;top:{y:.2f}px;width:{w:.2f}px;height:{h:.2f}px;opacity:{it.get('alpha', 1):.3f};"
        clip = self.clip_style(it.get("clip"), ox, oy, x, y, w, h)
        if "fill" in it:
            self.parts.append(f'<div class="r" style="{base}{clip}background:{css_rgba(it["fill"])}"></div>')
            return
        if "gradient" in it:
            g = it["gradient"]
            a, b = g[0], g[1]
            horiz = str(g.get("orientation", "")).upper() == "HORIZONTAL"
            direction = "to right" if horiz else "to top"
            self.parts.append(
                f'<div class="r" style="{base}{clip}background:linear-gradient({direction},{css_rgba(a)},{css_rgba(b)})"></div>')
            return
        if "file" in it:
            f = norm(it["file"])
            tint = it.get("tint")
            if f == WHITE or f.endswith("\\white8x8"):
                self.parts.append(f'<div class="r" style="{base}{clip}background:{css_rgba(tint or [1, 1, 1, 1])}"></div>')
                return
            if f.isdigit() and int(f) in self.icon_src:
                png = self.image_png(self.icon_src[int(f)], "icon" + f, tint, it.get("texCoord"), it.get("desaturated"))
                self.parts.append(f'<div class="r" style="{base}{clip}background:url({png}) 0 0/100% 100% no-repeat"></div>')
                return
            if f.startswith(OWN):
                png = self.own_png(f, tint, it.get("texCoord"), it.get("desaturated"))
                if png:
                    self.parts.append(
                        f'<div class="r" style="{base}{clip}background:url({png}) 0 0/100% 100% no-repeat"></div>')
                    return
        # Blizzard art we do not ship, atlases and icons: a plain neutral stand-in
        label = it.get("file") or it.get("atlas") or "?"
        self.standins.add(str(label))
        self.parts.append(f'<div class="r standin" title="{html.escape(str(label))}" style="{base}{clip}"></div>')

    def seg_html(self, sg, size, scale):
        if "tex" in sg:
            f = norm(sg["tex"])
            w, h = sg["w"] * scale, sg["h"] * scale
            if f.startswith(OWN):
                png = self.own_png(f, sg.get("tint"))
                if png:
                    return f'<img src="{png}" style="width:{w:.1f}px;height:{h:.1f}px;vertical-align:{-0.15 * h:.1f}px">'
            coin = re.search(r"ui-(gold|silver|copper)icon", f)
            if coin:
                col = {"gold": "#f2c14e", "silver": "#c3c9d2", "copper": "#db8a5c"}[coin.group(1)]
                d = min(w, h) * 0.78
                return (f'<span style="display:inline-block;width:{d:.1f}px;height:{d:.1f}px;border-radius:50%;'
                        f'background:{col};vertical-align:{-0.05 * h:.1f}px;margin-left:1px"></span>')
            self.standins.add(str(sg["tex"]))
            return (f'<span class="standin" style="display:inline-block;width:{w:.1f}px;height:{h:.1f}px;'
                    f'vertical-align:{-0.15 * h:.1f}px"></span>')
        return f'<span style="color:{css_hex(sg["c"])}">{html.escape(sg["t"])}</span>'

    def add_text(self, it, ox, oy):
        x, y, w, h = it["x"] - ox, it["y"] - oy, it["w"], it["h"]
        scale = it.get("scale", 1) or 1
        size = it["size"] * scale
        lh = it["lh"] * scale
        stem = font_stem(it["font"])
        self.fonts_used.add(stem)
        n = len(it["lines"])
        block = n * lh
        jv = it.get("justifyV", "MIDDLE")
        top = 0 if jv == "TOP" else (h - block) if jv == "BOTTOM" else (h - block) / 2
        jh = {"LEFT": "left", "RIGHT": "right", "CENTER": "center"}.get(it.get("justifyH", "CENTER"), "center")
        clip = self.clip_style(it.get("clip"), ox, oy, x, y, w, h)
        shadow = "text-shadow:1px -1px 0 #000;" if "OUTLINE" in (it.get("flags") or "").upper() else ""
        lines = []
        for i, ln in enumerate(it["lines"]):
            inner = "".join(self.seg_html(s, size, scale) for s in ln["segs"])
            lines.append(
                f'<div class="l" style="top:{top + i * lh:.2f}px;height:{lh:.2f}px;line-height:{lh:.2f}px;'
                f'text-align:{jh}">{inner}</div>')
        self.parts.append(
            f'<div class="t" style="left:{x:.2f}px;top:{y:.2f}px;width:{w:.2f}px;height:{h:.2f}px;{clip}'
            f'opacity:{it.get("alpha", 1):.3f};font-family:\'{stem}\';font-size:{size:.2f}px;{shadow}">{"".join(lines)}</div>')

    def add_line(self, it, ox, oy):
        x1, y1, x2, y2 = it["x1"] - ox, it["y1"] - oy, it["x2"] - ox, it["y2"] - oy
        length = math.hypot(x2 - x1, y2 - y1)
        ang = math.degrees(math.atan2(y2 - y1, x2 - x1))
        th = it.get("thickness", 1)
        self.parts.append(
            f'<div class="r" style="left:{x1:.2f}px;top:{y1 - th / 2:.2f}px;width:{length:.2f}px;height:{th:.2f}px;'
            f'transform-origin:0 50%;transform:rotate({ang:.3f}deg);background:{css_rgba(it["color"], it.get("alpha", 1))}"></div>')

    def build(self, crop, margin, bg):
        sc = self.scene
        cw, ch = sc["canvas"]["w"], sc["canvas"]["h"]
        if crop and sc.get("bounds"):
            b = sc["bounds"]
            ox, oy = max(0, math.floor(b["l"] - margin)), max(0, math.floor(b["t"] - margin))
            w = min(cw, math.ceil(b["l"] + b["w"] + margin)) - ox
            h = min(ch, math.ceil(b["t"] + b["h"] + margin)) - oy
        else:
            ox, oy, w, h = 0, 0, cw, ch
        for it in sc["items"]:
            k = it["kind"]
            if k == "tex":
                self.add_tex(it, ox, oy)
            elif k == "text":
                self.add_text(it, ox, oy)
            elif k == "line":
                self.add_line(it, ox, oy)
        faces = []
        for stem in sorted(self.fonts_used | {FONT_STAND_IN}):
            shutil.copyfile(FONTS / (stem + ".ttf"), self.assets / (stem + ".ttf"))
            faces.append(f'@font-face{{font-family:"{stem}";src:url(assets/{stem}.ttf)}}')
        body = "\n".join(self.parts)
        css_bg = "transparent" if bg == "transparent" else bg
        doc = f"""<!doctype html><html><head><meta charset="utf-8"><title>CraftWise preview</title><style>
{chr(10).join(faces)}
html,body{{margin:0;padding:0;background:{css_bg};}}
#c{{position:relative;width:{w}px;height:{h}px;overflow:hidden;background:{css_bg};}}
.r,.t{{position:absolute;box-sizing:border-box}}
.t{{font-synthesis:none;white-space:pre;overflow:visible}}
.l{{position:absolute;left:0;width:100%;white-space:pre}}
.standin{{background:#43464c;box-shadow:inset 0 0 0 1px #5d6168}}
img{{image-rendering:auto}}
</style></head><body><div id="c">
{body}
</div></body></html>"""
        (self.out / "index.html").write_text(doc, encoding="utf-8")
        return w, h


# ---------------------------------------------------------------------------------------------------
# Browser
# ---------------------------------------------------------------------------------------------------

BROWSERS = [
    os.environ.get("CRAFTWISE_PREVIEW_BROWSER", ""),
    r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    r"C:\Program Files (x86)\Google\Chrome\Application\chrome.exe",
    r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
]


def find_browser():
    for p in BROWSERS:
        if p and Path(p).exists():
            return p
    for n in ("google-chrome", "chromium", "chromium-browser", "chrome", "msedge"):
        p = shutil.which(n)
        if p:
            return p
    die("no Chrome or Edge found (set CRAFTWISE_PREVIEW_BROWSER to its path)")


def screenshot(index: Path, out: Path, w, h, scale, transparent):
    browser = find_browser()
    prof = tempfile.mkdtemp(prefix="craftwise-preview-")
    shot = Path(prof) / "shot.png"
    win_w, win_h = max(w, 600), max(h, 200)  # headless Chrome will not go much below 500 wide
    cmd = [browser, "--headless=new", "--disable-gpu", "--hide-scrollbars", "--no-first-run",
           "--no-default-browser-check", f"--user-data-dir={prof}", f"--force-device-scale-factor={scale}",
           f"--window-size={win_w},{win_h + 120}", "--virtual-time-budget=4000", "--allow-file-access-from-files",
           f"--screenshot={shot}"]
    if transparent:
        cmd.append("--default-background-color=00000000")
    cmd.append(index.resolve().as_uri())
    try:
        subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
        if not shot.exists():
            die("the browser did not write a screenshot")
        im = Image.open(shot)
        im = im.convert("RGBA" if transparent else "RGB")
        im = im.crop((0, 0, round(w * scale), round(h * scale)))
        out.parent.mkdir(parents=True, exist_ok=True)
        im.save(out)
    finally:
        shutil.rmtree(prof, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser(description="Render a CraftWise screen to a PNG (docs/preview.md)")
    ap.add_argument("screen", help="make, level, auctions, bags, settings, tooltip, sale")
    ap.add_argument("--data", action="append",
                    help="a SavedVariables file to load instead of the sample fixture (repeat for a CraftWiseCharDB file)")
    ap.add_argument("--fixture", action="store_true", help="also run the sample fixture's client setup on top of --data")
    ap.add_argument("--out", help="PNG to write (default: tools/preview/out/<screen>.png)")
    ap.add_argument("--scale", type=float, default=1.0, help="device scale of the PNG (2 = twice the pixels)")
    ap.add_argument("--width", type=int, help="main window width in UI units")
    ap.add_argument("--height", type=int, help="main window height in UI units")
    ap.add_argument("--canvas", default="1920x1080", help="UIParent size, WxH (default 1920x1080)")
    ap.add_argument("--full", action="store_true", help="the whole canvas, not cropped to what is drawn")
    ap.add_argument("--margin", type=int, default=24, help="pixels around the drawn frames when cropping")
    ap.add_argument("--bg", default="#303338", help="backdrop colour (CSS), or 'transparent'")
    ap.add_argument("--whole-rows", action="store_true",
                    help="grow the main window until its list ends on a whole row (for README renders)")
    ap.add_argument("--no-icons", action="store_true", help="plain boxes for item icons; never touches the network")
    ap.add_argument("--offline", action="store_true", help="item icons only from tools/preview/.cache, no downloads")
    ap.add_argument("--keep", action="store_true", help="keep the page and the scene beside the PNG")
    args = ap.parse_args()
    m = re.fullmatch(r"(\d+)x(\d+)", args.canvas)
    if not m:
        die("--canvas wants WxH")
    args.canvas = (int(m.group(1)), int(m.group(2)))

    scene = run_lua(args)
    out = Path(args.out) if args.out else PREVIEW / "out" / f"{args.screen}.png"
    if args.keep:
        work = out.parent / (out.stem + "_page")
    else:
        work = Path(tempfile.mkdtemp(prefix="craftwise-page-"))
    work.mkdir(parents=True, exist_ok=True)
    page = Page(scene, work, args.offline or args.no_icons, args.no_icons)
    w, h = page.build(not args.full, args.margin, args.bg)
    if args.keep:
        (work / "scene.json").write_text(json.dumps(scene, indent=1), encoding="utf-8")
    screenshot(work / "index.html", out, w, h, args.scale, args.bg == "transparent")
    if not args.keep:
        shutil.rmtree(work, ignore_errors=True)
    print(f"{out}  ({round(w * args.scale)}x{round(h * args.scale)})")
    for n in scene.get("notes") or []:
        print("  note: " + n)
    if page.standins:
        print(f"  stand-ins for Blizzard art: {len(page.standins)} texture(s), drawn as plain grey boxes")


if __name__ == "__main__":
    main()
