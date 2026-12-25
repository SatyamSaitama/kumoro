#!/usr/bin/env python3
"""Builds Kumoro's notes asset pack (assets/notes) from downloaded open-licensed sources.

    python3 -I scripts/build_notes_assets.py <download-dir> <out-dir>

<download-dir> holds:
    fonts/<family>/*.ttf + OFL.txt            Google Fonts (SIL OFL 1.1)
    npm/lucide-static-*/package               Lucide (ISC)
    npm/icons-*/package                       Tabler Icons (MIT)
    npm/core-*/package                        Phosphor Icons (MIT)
    npm/healthicons-*/package                 Healthicons (CC0 1.0)
    bioicons/files/<category>/<author>/*.svg  Bioicons, the CC0 folder only
    bioicons/LICENSE.txt

Every SVG is reduced to the subset Kumoro draws and converts for Excalidraw: shapes and paths with plain
attributes (CSS classes and style="" resolved, gradients replaced by their first colour, defs, clips, masks,
filters and metadata dropped). Each set is one JSON file: {name: {vb, attrs, body, tags}}. The manifest records
source, version, license and attribution for every set and font, so only assets that are safe to ship are used.
"""
import json
import os
import re
import shutil
import sys
import xml.etree.ElementTree as ET

SVG_NS = "http://www.w3.org/2000/svg"
KEEP = {"g", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon", "text", "tspan"}
ATTRS = {"d", "x", "y", "width", "height", "rx", "ry", "cx", "cy", "r", "x1", "y1", "x2", "y2", "points", "transform",
         "fill", "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin", "stroke-dasharray", "fill-opacity",
         "stroke-opacity", "opacity", "fill-rule", "font-size", "text-anchor"}
STYLE_KEYS = {"fill", "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin", "stroke-dasharray", "fill-opacity",
              "stroke-opacity", "opacity", "fill-rule", "font-size", "text-anchor"}


def local(tag):
    return tag.split("}")[-1]


def first_stop_colors(root):
    """Gradient id → a representative solid colour (its first stop; follows xlink:href chains)."""
    grads, links = {}, {}
    for el in root.iter():
        if local(el.tag) in ("linearGradient", "radialGradient"):
            gid = el.get("id")
            href = el.get("{http://www.w3.org/1999/xlink}href") or el.get("href")
            stops = [s for s in el if local(s.tag) == "stop"]
            if stops:
                s = stops[0]
                style = dict(kv.split(":", 1) for kv in (s.get("style") or "").split(";") if ":" in kv)
                grads[gid] = (style.get("stop-color") or s.get("stop-color") or "#000000").strip()
            elif href:
                links[gid] = href.lstrip("#")
    for gid, target in links.items():
        if target in grads:
            grads[gid] = grads[target]
    return grads


def class_styles(root):
    """CSS from <style> blocks: .name{decls} → {name: {key: value}} (simple class selectors only)."""
    out = {}
    for el in root.iter():
        if local(el.tag) == "style" and el.text:
            for sel, body in re.findall(r"([^{}]+)\{([^}]*)\}", el.text):
                decls = {k.strip(): v.strip() for k, v in (d.split(":", 1) for d in body.split(";") if ":" in d)}
                for name in re.findall(r"\.([\w-]+)", sel):
                    out.setdefault(name, {}).update(decls)
    return out


def clean(el, grads, classes):
    """A copy of el with only drawable children and plain attributes; None when nothing drawable is left."""
    tag = local(el.tag)
    if tag not in KEEP:
        return None
    attrs = {}
    for name in (el.get("class") or "").split():
        attrs.update({k: v for k, v in classes.get(name, {}).items() if k in STYLE_KEYS})
    for k, v in el.attrib.items():
        k = local(k)
        if k in ATTRS:
            attrs[k] = v
    for kv in (el.get("style") or "").split(";"):
        if ":" in kv:
            k, v = (x.strip() for x in kv.split(":", 1))
            if k in STYLE_KEYS:
                attrs[k] = v
    for k in ("fill", "stroke"):
        v = attrs.get(k, "")
        m = re.match(r"url\(#([^)]+)\)", v)
        if m:
            attrs[k] = grads.get(m.group(1), "none" if k == "stroke" else "#888888")
    # Invisible scaffolding (Tabler's 24×24 "stroke none" bounding box).
    if tag == "path" and attrs.get("stroke") == "none" and attrs.get("fill") == "none":
        return None
    out = ET.Element(tag, attrs)
    if tag in ("text", "tspan"):
        out.text = el.text
    for child in el:
        c = clean(child, grads, classes)
        if c is not None:
            out.append(c)
    if tag == "g" and len(out) == 0:
        return None
    return out


def pack_svg(path, tags):
    try:
        root = ET.parse(path).getroot()
    except ET.ParseError:
        return None
    if local(root.tag) != "svg":
        return None
    vb = root.get("viewBox")
    if not vb:
        w, h = root.get("width", "24").rstrip("px"), root.get("height", "24").rstrip("px")
        vb = f"0 0 {w} {h}"
    grads, classes = first_stop_colors(root), class_styles(root)
    root_attrs = {local(k): v for k, v in root.attrib.items() if local(k) in STYLE_KEYS}
    for kv in (root.get("style") or "").split(";"):
        if ":" in kv:
            k, v = (x.strip() for x in kv.split(":", 1))
            if k in STYLE_KEYS:
                root_attrs[k] = v
    parts = []
    for child in root:
        c = clean(child, grads, classes)
        if c is not None:
            parts.append(ET.tostring(c, encoding="unicode").replace(f"ns0:", "").replace(f' xmlns:ns0="{SVG_NS}"', ""))
    body = "".join(parts)
    if not body:
        return None
    body = re.sub(r"\s+", " ", body)
    return {"vb": vb, "attrs": root_attrs, "body": body, "tags": sorted(set(tags))[:16]}


def words(name):
    return [w for w in re.split(r"[-_\s/]+", name.lower()) if w and not w.isdigit()]


def main(src, out):
    ET.register_namespace("", SVG_NS)
    os.makedirs(os.path.join(out, "library"), exist_ok=True)
    os.makedirs(os.path.join(out, "licenses"), exist_ok=True)
    npm = os.path.join(src, "npm")
    def pkg(prefix):
        d = next(x for x in sorted(os.listdir(npm)) if x.startswith(prefix) and os.path.isdir(os.path.join(npm, x)))
        p = os.path.join(npm, d, "package")
        return p, json.load(open(os.path.join(p, "package.json")))["version"]

    manifest = {"note": "Open-licensed assets for Kumoro's drawings, lessons and notes. Built by scripts/build_notes_assets.py.",
                "sets": [], "fonts": []}

    def write_set(key, items, meta):
        json.dump(items, open(os.path.join(out, "library", f"{key}.json"), "w"), separators=(",", ":"))
        meta.update({"id": key, "count": len(items), "file": f"library/{key}.json"})
        manifest["sets"].append(meta)
        print(key, len(items))

    # Lucide: stroke icons, with tags.
    p, v = pkg("lucide-static")
    tags = json.load(open(os.path.join(p, "tags.json")))
    items = {}
    for f in sorted(os.listdir(os.path.join(p, "icons"))):
        if f.endswith(".svg"):
            n = f[:-4]
            a = pack_svg(os.path.join(p, "icons", f), words(n) + tags.get(n, []))
            if a: items[n] = a
    write_set("lucide", items, {"name": "Lucide", "version": v, "license": "ISC", "style": "stroke",
                                "source": "https://lucide.dev", "attribution": "Lucide Contributors"})
    shutil.copy(os.path.join(p, "LICENSE"), os.path.join(out, "licenses", "lucide-ISC.txt"))

    # Tabler (outline): stroke icons, with category and tags.
    p, v = pkg("icons-")
    meta = json.load(open(os.path.join(p, "icons.json")))
    items = {}
    for f in sorted(os.listdir(os.path.join(p, "icons", "outline"))):
        if f.endswith(".svg"):
            n = f[:-4]
            m = meta.get(n, {})
            t = words(n) + [str(x) for x in (m.get("tags") or [])] + words(str(m.get("category") or ""))
            a = pack_svg(os.path.join(p, "icons", "outline", f), t)
            if a: items[n] = a
    write_set("tabler", items, {"name": "Tabler Icons", "version": v, "license": "MIT", "style": "stroke",
                                "source": "https://tabler.io/icons", "attribution": "Paweł Kuna"})
    shutil.copy(os.path.join(p, "LICENSE"), os.path.join(out, "licenses", "tabler-MIT.txt"))

    # Phosphor (regular): filled outlines.
    p, v = pkg("core-")
    items = {}
    for f in sorted(os.listdir(os.path.join(p, "assets", "regular"))):
        if f.endswith(".svg"):
            n = f[:-4]
            a = pack_svg(os.path.join(p, "assets", "regular", f), words(n))
            if a: items[n] = a
    write_set("phosphor", items, {"name": "Phosphor Icons", "version": v, "license": "MIT", "style": "fill",
                                  "source": "https://phosphoricons.com", "attribution": "Phosphor Icons"})
    shutil.copy(os.path.join(p, "LICENSE"), os.path.join(out, "licenses", "phosphor-MIT.txt"))

    # Healthicons (outline): health and science pictograms, by category.
    p, v = pkg("healthicons")
    base = os.path.join(p, "public", "icons", "svg", "outline")
    items = {}
    for cat in sorted(os.listdir(base)):
        d = os.path.join(base, cat)
        if os.path.isdir(d):
            for f in sorted(os.listdir(d)):
                if f.endswith(".svg"):
                    n = f[:-4]
                    a = pack_svg(os.path.join(d, f), words(n) + words(cat))
                    if a: items[n] = a
    write_set("healthicons", items, {"name": "Healthicons", "version": v, "license": "CC0-1.0", "style": "fill",
                                     "source": "https://healthicons.org", "attribution": "Healthicons (Resolve to Save Lives)"})
    shutil.copy(os.path.join(p, "LICENSE"), os.path.join(out, "licenses", "healthicons-CC0.txt"))

    # Bioicons, CC0 folder only: science illustrations by category, each with its author.
    base = os.path.join(src, "bioicons", "files")
    items, authors = {}, {}
    for root, _, files in os.walk(base):
        rel = os.path.relpath(root, base).split(os.sep)
        if len(rel) < 2:
            continue
        cat, author = rel[0], rel[1].replace("--", " ").replace("_", " ")
        for f in sorted(files):
            if f.endswith(".svg"):
                n = re.sub(r"[^a-z0-9]+", "-", f[:-4].lower()).strip("-")
                key = n if n not in items else f"{n}-{len(items)}"
                a = pack_svg(os.path.join(root, f), words(n) + words(cat))
                if a:
                    a["author"] = author
                    items[key] = a
                    authors[author] = authors.get(author, 0) + 1
    write_set("bioicons", items, {"name": "Bioicons (CC0 collection)", "license": "CC0-1.0", "style": "illustration",
                                  "source": "https://bioicons.com", "attribution": "Bioicons contributors (per-item author in the set file)",
                                  "authors": authors})
    lic = os.path.join(src, "bioicons", "LICENSE.txt")
    if os.path.exists(lic):
        shutil.copy(lic, os.path.join(out, "licenses", "bioicons-site-MIT.txt"))

    # Fonts (SIL OFL 1.1).
    fonts = os.path.join(out, "fonts")
    os.makedirs(fonts, exist_ok=True)
    uses = {"caveat": "Notes and labels", "kalam": "Body handwriting", "patrickhand": "Neat notebook writing",
            "architectsdaughter": "Technical drawings", "caveatbrush": "Headings"}
    for fam in sorted(os.listdir(os.path.join(src, "fonts"))):
        d = os.path.join(src, "fonts", fam)
        files = [f for f in sorted(os.listdir(d)) if f.endswith(".ttf")]
        for f in files:
            shutil.copy(os.path.join(d, f), os.path.join(fonts, f.replace("[wght]", "-Variable")))
        shutil.copy(os.path.join(d, "OFL.txt"), os.path.join(out, "licenses", f"font-{fam}-OFL.txt"))
        manifest["fonts"].append({"family": fam, "files": [f.replace("[wght]", "-Variable") for f in files],
                                  "license": "OFL-1.1", "source": f"https://github.com/google/fonts/tree/main/ofl/{fam}",
                                  "use": uses.get(fam, "")})
    json.dump(manifest, open(os.path.join(out, "manifest.json"), "w"), indent=2)


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
