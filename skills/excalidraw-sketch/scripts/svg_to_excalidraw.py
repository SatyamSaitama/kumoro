#!/usr/bin/env python3
"""Convert a simple SVG drawing into Excalidraw elements, so pasting it into Excalidraw makes real,
editable, hand-drawn shapes (not a picture).

Ported from Kumoro's whiteboard lessons. Standard library only.

    svg_to_excalidraw.py drawing.svg                   # Excalidraw clipboard JSON on stdout
    svg_to_excalidraw.py drawing.svg --format js --start --fit   # JS that pastes it into an open Excalidraw tab
    svg_to_excalidraw.py drawing.svg --format file -o out.excalidraw   # a scene file (File > Open)
    cat drawing.svg | svg_to_excalidraw.py - --scale 1.5 --at 200,100

Supported SVG: <path> (M L H V C S Q T A Z, absolute and relative), <rect> (rx = rounded), <circle>, <ellipse>,
<line>, <polyline>, <polygon>, <text> (+<tspan>), nested <g> with transform (translate/scale/rotate/matrix),
stroke, fill, fill-opacity, stroke-width, stroke-dasharray, text-anchor, font-size. Add data-arrow="end"
(or "start"/"both") to a <line>, <polyline> or <path> to make it a native Excalidraw arrow.
"""
import argparse
import json
import math
import random
import re
import sys
import time
import uuid
import xml.etree.ElementTree as ET

NAMED = {"black": "#000000", "white": "#ffffff", "red": "#e03131", "green": "#2f9e44", "blue": "#1971c2",
         "orange": "#f08c00", "yellow": "#ffd43b", "purple": "#9c36b5", "gray": "#868e96", "grey": "#868e96",
         "pink": "#e64980", "teal": "#0c8599", "brown": "#8b5a2b", "cyan": "#15aabf", "violet": "#7048e8"}

# ---------------------------------------------------------------- geometry


def mat_mul(a, b):
    """Affine matrices as (a, b, c, d, e, f) like SVG: x' = a x + c y + e, y' = b x + d y + f. Returns a·b."""
    return (a[0] * b[0] + a[2] * b[1], a[1] * b[0] + a[3] * b[1],
            a[0] * b[2] + a[2] * b[3], a[1] * b[2] + a[3] * b[3],
            a[0] * b[4] + a[2] * b[5] + a[4], a[1] * b[4] + a[3] * b[5] + a[5])


IDENTITY = (1, 0, 0, 1, 0, 0)


def apply(m, p):
    return (m[0] * p[0] + m[2] * p[1] + m[4], m[1] * p[0] + m[3] * p[1] + m[5])


def nums(s):
    return [float(x) for x in re.findall(r"[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?", s or "")]


def parse_transform(s):
    m = IDENTITY
    for name, args in re.findall(r"(matrix|translate|scale|rotate|skewX|skewY)\s*\(([^)]*)\)", s or ""):
        v = nums(args)
        if name == "matrix" and len(v) == 6:
            t = tuple(v)
        elif name == "translate":
            t = (1, 0, 0, 1, v[0], v[1] if len(v) > 1 else 0)
        elif name == "scale":
            t = (v[0], 0, 0, v[1] if len(v) > 1 else v[0], 0, 0)
        elif name == "rotate":
            r = math.radians(v[0])
            t = (math.cos(r), math.sin(r), -math.sin(r), math.cos(r), 0, 0)
            if len(v) == 3:
                t = mat_mul(mat_mul((1, 0, 0, 1, v[1], v[2]), t), (1, 0, 0, 1, -v[1], -v[2]))
        elif name == "skewX":
            t = (1, 0, math.tan(math.radians(v[0])), 1, 0, 0)
        elif name == "skewY":
            t = (1, math.tan(math.radians(v[0])), 0, 1, 0, 0)
        else:
            continue
        m = mat_mul(m, t)
    return m


def is_plain(m):
    """Only translation and positive scaling (no rotation/skew): native rectangles/ellipses stay exact."""
    return abs(m[1]) < 1e-9 and abs(m[2]) < 1e-9 and m[0] > 0 and m[3] > 0


def arc_points(p0, rx, ry, phi, large, sweep, p1, n=16):
    """SVG elliptical arc (endpoint form) sampled into points, excluding p0."""
    if rx == 0 or ry == 0:
        return [p1]
    rx, ry = abs(rx), abs(ry)
    phi = math.radians(phi)
    cp, sp = math.cos(phi), math.sin(phi)
    dx, dy = (p0[0] - p1[0]) / 2, (p0[1] - p1[1]) / 2
    x1 = cp * dx + sp * dy
    y1 = -sp * dx + cp * dy
    lam = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry)
    if lam > 1:
        rx, ry = rx * math.sqrt(lam), ry * math.sqrt(lam)
    num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
    den = rx * rx * y1 * y1 + ry * ry * x1 * x1
    co = math.sqrt(max(0, num / den)) if den else 0
    if large == sweep:
        co = -co
    cx1, cy1 = co * rx * y1 / ry, -co * ry * x1 / rx
    cx = cp * cx1 - sp * cy1 + (p0[0] + p1[0]) / 2
    cy = sp * cx1 + cp * cy1 + (p0[1] + p1[1]) / 2

    def ang(ux, uy, vx, vy):
        a = math.atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        return a

    t1 = ang(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
    dt = ang((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
    if not sweep and dt > 0:
        dt -= 2 * math.pi
    elif sweep and dt < 0:
        dt += 2 * math.pi
    n = max(4, int(abs(dt) / (math.pi / 12)))
    out = []
    for i in range(1, n + 1):
        t = t1 + dt * i / n
        x, y = rx * math.cos(t), ry * math.sin(t)
        out.append((cp * x - sp * y + cx, sp * x + cp * y + cy))
    return out


def path_polylines(d):
    """An SVG path's subpaths as point lists (curves sampled); returns [(points, closed)]."""
    tokens = re.findall(r"[MmLlHhVvCcSsQqTtAaZz]|[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?", d or "")
    out, cur = [], []
    x = y = sx = sy = 0.0
    last_c = last_q = None
    i, cmd = 0, None

    def take(k):
        nonlocal i
        v = [float(t) for t in tokens[i:i + k]]
        i += k
        return v

    def flush(closed=False):
        nonlocal cur
        if len(cur) > 1:
            out.append((cur, closed))
        cur = []

    while i < len(tokens):
        if re.match(r"[A-Za-z]", tokens[i]):
            cmd = tokens[i]
            i += 1
            if cmd in "Zz":
                if cur:
                    cur.append((sx, sy))
                    flush(True)
                x, y = sx, sy
                cur = []
                last_c = last_q = None
                continue
        if cmd is None:
            break
        rel = cmd.islower()
        c = cmd.upper()
        try:
            if c == "M":
                px, py = take(2)
                if rel:
                    px, py = x + px, y + py
                flush()
                x, y, sx, sy = px, py, px, py
                cur = [(x, y)]
                cmd = "l" if rel else "L"  # following pairs are lines
                last_c = last_q = None
            elif c == "L":
                px, py = take(2)
                x, y = (x + px, y + py) if rel else (px, py)
                cur.append((x, y))
                last_c = last_q = None
            elif c == "H":
                (px,) = take(1)
                x = x + px if rel else px
                cur.append((x, y))
                last_c = last_q = None
            elif c == "V":
                (py,) = take(1)
                y = y + py if rel else py
                cur.append((x, y))
                last_c = last_q = None
            elif c in "CS":
                if c == "C":
                    x1, y1, x2, y2, px, py = take(6)
                    if rel:
                        x1, y1, x2, y2 = x + x1, y + y1, x + x2, y + y2
                else:
                    x2, y2, px, py = take(4)
                    if rel:
                        x2, y2 = x + x2, y + y2
                    x1, y1 = (2 * x - last_c[0], 2 * y - last_c[1]) if last_c else (x, y)
                if rel:
                    px, py = x + px, y + py
                if not cur:
                    cur = [(x, y)]
                for k in range(1, 13):
                    t = k / 12
                    u = 1 - t
                    cur.append((u ** 3 * x + 3 * u * u * t * x1 + 3 * u * t * t * x2 + t ** 3 * px,
                                u ** 3 * y + 3 * u * u * t * y1 + 3 * u * t * t * y2 + t ** 3 * py))
                last_c, last_q = (x2, y2), None
                x, y = px, py
            elif c in "QT":
                if c == "Q":
                    x1, y1, px, py = take(4)
                    if rel:
                        x1, y1 = x + x1, y + y1
                else:
                    px, py = take(2)
                    x1, y1 = (2 * x - last_q[0], 2 * y - last_q[1]) if last_q else (x, y)
                if rel:
                    px, py = x + px, y + py
                if not cur:
                    cur = [(x, y)]
                for k in range(1, 9):
                    t = k / 8
                    u = 1 - t
                    cur.append((u * u * x + 2 * u * t * x1 + t * t * px, u * u * y + 2 * u * t * y1 + t * t * py))
                last_q, last_c = (x1, y1), None
                x, y = px, py
            elif c == "A":
                rx, ry, phi, large, sweep, px, py = take(7)
                if rel:
                    px, py = x + px, y + py
                if not cur:
                    cur = [(x, y)]
                cur.extend(arc_points((x, y), rx, ry, phi, int(large), int(sweep), (px, py)))
                x, y = px, py
                last_c = last_q = None
            else:
                i += 1
        except (ValueError, TypeError):
            break
    flush()
    return out


def ellipse_points(cx, cy, rx, ry, n=36):
    return [(cx + rx * math.cos(2 * math.pi * k / n), cy + ry * math.sin(2 * math.pi * k / n)) for k in range(n + 1)]

# ---------------------------------------------------------------- style


def color(v, default=None):
    if v is None:
        return default
    v = v.strip().lower()
    if v in ("none", "transparent", ""):
        return None
    if v in NAMED:
        return NAMED[v]
    m = re.fullmatch(r"#([0-9a-f]{3})", v)
    if m:
        return "#" + "".join(ch * 2 for ch in m.group(1))
    if re.fullmatch(r"#[0-9a-f]{6}", v):
        return v
    m = re.fullmatch(r"rgba?\(([^)]*)\)", v)
    if m:
        p = nums(m.group(1))
        if len(p) >= 3:
            return "#%02x%02x%02x" % tuple(max(0, min(255, int(c))) for c in p[:3])
    return default


def style_of(el, inherited):
    s = dict(inherited)
    for k in ("stroke", "fill", "stroke-width", "stroke-dasharray", "fill-opacity", "opacity", "font-size",
              "text-anchor", "data-arrow", "font-family"):
        if el.get(k) is not None:
            s[k] = el.get(k)
    for decl in (el.get("style") or "").split(";"):
        if ":" in decl:
            k, v = decl.split(":", 1)
            s[k.strip()] = v.strip()
    return s

# ---------------------------------------------------------------- Excalidraw elements


class Builder:
    def __init__(self, group, scale, offset, default_stroke, roughness):
        self.group = group
        self.k = scale
        self.ox, self.oy = offset
        self.default_stroke = default_stroke
        self.roughness = roughness
        self.elements = []

    def pt(self, p):
        return (p[0] * self.k + self.ox, p[1] * self.k + self.oy)

    def base(self, type_, x, y, w, h, st):
        stroke = color(st.get("stroke"), None) or (color(st.get("fill")) if type_ == "text" else None) or self.default_stroke
        fill = color(st.get("fill"), None)
        fo = float((nums(st.get("fill-opacity")) or [1])[0])
        sw = float((nums(st.get("stroke-width")) or [2])[0]) * self.k
        e = {
            "id": uuid.uuid4().hex[:20], "type": type_, "x": x, "y": y, "width": w, "height": h, "angle": 0,
            "strokeColor": stroke, "backgroundColor": "transparent", "fillStyle": "solid",
            "strokeWidth": 1 if sw <= 1.5 else 2 if sw <= 3.5 else 4,
            "strokeStyle": "dashed" if st.get("stroke-dasharray") not in (None, "none", "") else "solid",
            "roughness": self.roughness, "opacity": int(round(float((nums(st.get("opacity")) or [1])[0]) * 100)),
            "groupIds": [self.group] if self.group else [], "frameId": None, "roundness": None,
            "seed": random.randint(1, 2_000_000_000), "version": 1, "versionNonce": random.randint(1, 2_000_000_000),
            "isDeleted": False, "boundElements": None, "updated": int(time.time() * 1000), "link": None, "locked": False,
        }
        if fill and type_ != "text":
            e["backgroundColor"] = fill
            e["fillStyle"] = "solid" if fo >= 0.6 else "hachure"
        return e, (fill is not None)

    def shape(self, type_, x, y, w, h, st, rounded=False):
        x, y = self.pt((x, y))
        e, _ = self.base(type_, x, y, w * self.k, h * self.k, st)
        if rounded or type_ == "ellipse":
            e["roundness"] = {"type": 3 if type_ == "rectangle" else 2}
        if type_ == "rectangle" and not rounded:
            e["roundness"] = None
        self.elements.append(e)

    def poly(self, pts, closed, st):
        pts = [self.pt(p) for p in pts]
        if len(pts) < 2:
            return
        arrow = (st.get("data-arrow") or "").lower()
        type_ = "arrow" if arrow in ("end", "start", "both", "true", "1") and not closed else "line"
        x0, y0 = pts[0]
        xs, ys = [p[0] for p in pts], [p[1] for p in pts]
        e, filled = self.base(type_, x0, y0, max(xs) - min(xs), max(ys) - min(ys), st)
        if not closed:
            e["backgroundColor"] = "transparent"
        e["points"] = [[px - x0, py - y0] for px, py in pts]
        e.update({"lastCommittedPoint": None, "startBinding": None, "endBinding": None,
                  "startArrowhead": "arrow" if type_ == "arrow" and arrow in ("start", "both") else None,
                  "endArrowhead": "arrow" if type_ == "arrow" and arrow != "start" else None})
        if type_ == "arrow":
            e["roundness"] = {"type": 2} if len(pts) > 2 else None
        self.elements.append(e)

    def text(self, s, x, y, st, m):
        s = s.strip()
        if not s:
            return
        size = float((nums(st.get("font-size")) or [20])[0]) * self.k * math.sqrt(abs(m[0] * m[3] - m[1] * m[2]))
        anchor = (st.get("text-anchor") or "start").lower()
        w = len(s) * size * 0.55
        ax, ay = self.pt(apply(m, (x, y)))
        left = ax - (w / 2 if anchor == "middle" else w if anchor == "end" else 0)
        e, _ = self.base("text", left, ay - size * 0.9, w, size * 1.25, st)
        e.update({"text": s, "originalText": s, "fontSize": size, "fontFamily": 1,
                  "textAlign": "center" if anchor == "middle" else "right" if anchor == "end" else "left",
                  "verticalAlign": "top", "containerId": None, "lineHeight": 1.25, "autoResize": True})
        self.elements.append(e)


def local(tag):
    return tag.rsplit("}", 1)[-1]


def walk(el, b, m, st):
    tag = local(el.tag)
    st = style_of(el, st)
    m = mat_mul(m, parse_transform(el.get("transform")))
    f = lambda k, d=0.0: float((nums(el.get(k)) or [d])[0])
    if tag in ("defs", "style", "script", "title", "desc", "metadata", "clipPath", "mask", "marker"):
        return
    if tag == "rect":
        x, y, w, h, rx = f("x"), f("y"), f("width"), f("height"), f("rx", f("ry"))
        if is_plain(m):
            (px, py) = apply(m, (x, y))
            b.shape("rectangle", px, py, w * m[0], h * m[3], st, rounded=rx > 0)
        else:
            b.poly([apply(m, p) for p in [(x, y), (x + w, y), (x + w, y + h), (x, y + h), (x, y)]], True, st)
    elif tag in ("circle", "ellipse"):
        cx, cy = f("cx"), f("cy")
        rx = f("r") if tag == "circle" else f("rx")
        ry = f("r") if tag == "circle" else f("ry")
        if is_plain(m):
            (px, py) = apply(m, (cx - rx, cy - ry))
            b.shape("ellipse", px, py, 2 * rx * m[0], 2 * ry * m[3], st)
        else:
            b.poly([apply(m, p) for p in ellipse_points(cx, cy, rx, ry)], True, st)
    elif tag == "line":
        b.poly([apply(m, (f("x1"), f("y1"))), apply(m, (f("x2"), f("y2")))], False, st)
    elif tag in ("polyline", "polygon"):
        v = nums(el.get("points"))
        pts = [apply(m, (v[i], v[i + 1])) for i in range(0, len(v) - 1, 2)]
        if tag == "polygon" and pts:
            pts.append(pts[0])
        b.poly(pts, tag == "polygon", st)
    elif tag == "path":
        for pts, closed in path_polylines(el.get("d")):
            closed = closed or (math.dist(pts[0], pts[-1]) < 1 and len(pts) > 2)
            b.poly([apply(m, p) for p in pts], closed, st)
    elif tag == "text":
        x, y = f("x"), f("y")
        if el.text and el.text.strip():
            b.text(el.text, x, y, st, m)
        for span in el:
            if local(span.tag) == "tspan":
                sst = style_of(span, st)
                sx = float((nums(span.get("x")) or [x])[0])
                sy = float((nums(span.get("y")) or [y])[0]) + float((nums(span.get("dy")) or [0])[0])
                b.text(span.text or "", sx, sy, sst, m)
                x, y = sx, sy
    for child in el:
        if tag != "text":
            walk(child, b, m, st)


def rounded(v):
    """Coordinates to 2 decimals: smaller output, same drawing."""
    if isinstance(v, float):
        return round(v, 2)
    if isinstance(v, list):
        return [rounded(x) for x in v]
    if isinstance(v, dict):
        return {k: rounded(x) for k, x in v.items()}
    return v


def extract_svg(text):
    m = re.search(r"<svg\b.*?</svg>", text, re.S | re.I)
    if not m:
        sys.exit("No <svg>…</svg> found in the input.")
    return m.group(0)


def convert(svg_text, scale=1.0, at=(0, 0), group=None, stroke="#1e1e1e", roughness=1):
    root = ET.fromstring(extract_svg(svg_text))
    vb = nums(root.get("viewBox"))
    shift = (-vb[0], -vb[1]) if len(vb) == 4 else (0, 0)
    b = Builder(group, scale, (at[0] + shift[0] * scale, at[1] + shift[1] * scale), stroke, roughness)
    walk(root, b, IDENTITY, {})
    return b.elements


PASTE_JS = """(async () => {
  // Paste into the open Excalidraw tab as a real paste would: editable, grouped shapes.
  // Excalidraw drops a paste at one fixed spot in the window, so before each later step the canvas is
  // panned by how far this step sits from the last one: the steps of one drawing line up as drawn.
  const data = __DATA__, center = __CENTER__, start = __START__, fit = __FIT__;
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const find = () => document.querySelector("canvas.interactive") || document.querySelector(".excalidraw canvas");
  for (let i = 0; i < 50 && !find(); i++) await sleep(100);   // the page may still be loading
  const canvas = find();
  if (!canvas) return "No Excalidraw canvas on this page.";
  const zoomText = [...document.querySelectorAll("button")].map((b) => b.textContent.trim()).find((t) => /^\\d+%$/.test(t));
  const zoom = zoomText ? parseInt(zoomText, 10) / 100 : 1;
  const last = start ? null : window.__sketchLast;
  if (last) {
    const r = canvas.getBoundingClientRect();
    canvas.dispatchEvent(new WheelEvent("wheel", { deltaX: (center[0] - last[0]) * zoom, deltaY: (center[1] - last[1]) * zoom,
      clientX: r.left + r.width / 2, clientY: r.top + r.height / 2, bubbles: true, cancelable: true }));
    await sleep(120);
  }
  const dt = new DataTransfer();
  dt.setData("text/plain", data);
  document.dispatchEvent(new ClipboardEvent("paste", { clipboardData: dt, bubbles: true, cancelable: true }));
  window.__sketchLast = center;
  await sleep(250);
  const key = (k, code, shiftKey = false) => (document.querySelector(".excalidraw") || document)
    .dispatchEvent(new KeyboardEvent("keydown", { key: k, code, shiftKey, bubbles: true, cancelable: true }));
  key("Escape", "Escape");   // nothing left selected
  if (fit) { await sleep(100); key("!", "Digit1", true); delete window.__sketchLast; }
  return "pasted " + JSON.parse(data).elements.length + " elements" + (fit ? ", zoomed to fit" : "");
})()"""


DEFAULTS = {"angle": 0, "fillStyle": "solid", "backgroundColor": "transparent", "strokeWidth": 2, "strokeStyle": "solid",
            "roughness": 1, "opacity": 100, "frameId": None, "roundness": None, "version": 1, "isDeleted": False,
            "boundElements": None, "link": None, "locked": False, "lastCommittedPoint": None, "startBinding": None,
            "endBinding": None, "startArrowhead": None, "containerId": None, "verticalAlign": "top", "lineHeight": 1.25,
            "autoResize": True, "textAlign": "left"}


def slim(e):
    """Drop fields Excalidraw fills in itself when it restores a paste (keeps the JS snippet short)."""
    e = {k: v for k, v in e.items() if k not in ("versionNonce", "updated", "originalText") and DEFAULTS.get(k, "∅") != v}
    if e.get("type") == "arrow" and "endArrowhead" not in e:
        e["endArrowhead"] = None
    return e


def bbox_center(els):
    xs, ys = [], []
    for e in els:
        if "points" in e:
            xs += [e["x"] + p[0] for p in e["points"]]
            ys += [e["y"] + p[1] for p in e["points"]]
        else:
            xs += [e["x"], e["x"] + e["width"]]
            ys += [e["y"], e["y"] + e["height"]]
    return [round((min(xs) + max(xs)) / 2, 2), round((min(ys) + max(ys)) / 2, 2)]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("svg", help="SVG file, or - for stdin (surrounding text is ignored)")
    ap.add_argument("--format", choices=["clipboard", "js", "file", "elements"], default="clipboard")
    ap.add_argument("-o", "--output", help="write here instead of stdout")
    ap.add_argument("--scale", type=float, default=1.0, help="Excalidraw units per SVG unit (default 1)")
    ap.add_argument("--at", default="0,0", help="where the SVG's top-left lands in the scene, x,y")
    ap.add_argument("--group", default="auto", help="group id so the drawing moves as one; 'none' to leave ungrouped")
    ap.add_argument("--stroke", default="#1e1e1e", help="stroke color when the SVG gives none")
    ap.add_argument("--roughness", type=int, choices=[0, 1, 2], default=1, help="0 architect, 1 artist, 2 cartoonist")
    ap.add_argument("--start", action="store_true", help="js: first step of a new drawing (don't line up with earlier pastes)")
    ap.add_argument("--fit", action="store_true", help="js: zoom to fit everything after pasting (use on the last step)")
    a = ap.parse_args()

    src = sys.stdin.read() if a.svg == "-" else open(a.svg, encoding="utf-8").read()
    group = None if a.group == "none" else ("sketch-" + uuid.uuid4().hex[:8] if a.group == "auto" else a.group)
    at = tuple(nums(a.at)[:2]) if len(nums(a.at)) >= 2 else (0, 0)
    els = convert(src, a.scale, at, group, a.stroke, a.roughness)
    if not els:
        sys.exit("The SVG had no drawable elements.")

    els = rounded(els)
    clip = {"type": "excalidraw/clipboard", "elements": els, "files": {}}
    if a.format == "clipboard":
        out = json.dumps(clip, separators=(",", ":"))
    elif a.format == "elements":
        out = json.dumps(els, indent=1)
    elif a.format == "file":
        out = json.dumps({"type": "excalidraw", "version": 2, "source": "excalidraw-sketch-skill", "elements": els,
                          "appState": {"viewBackgroundColor": "#ffffff", "gridSize": None}, "files": {}}, indent=1)
    else:
        small = {"type": "excalidraw/clipboard", "elements": [slim(e) for e in els], "files": {}}
        out = (PASTE_JS.replace("__DATA__", json.dumps(json.dumps(small, separators=(",", ":"))))
               .replace("__CENTER__", json.dumps(bbox_center(els)))
               .replace("__START__", "true" if a.start else "false")
               .replace("__FIT__", "true" if a.fit else "false"))
    if a.output:
        with open(a.output, "w", encoding="utf-8") as fh:
            fh.write(out)
        print(f"wrote {len(els)} elements to {a.output}", file=sys.stderr)
    else:
        sys.stdout.write(out + "\n")


if __name__ == "__main__":
    main()
