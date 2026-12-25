---
name: excalidraw-sketch
description: Draw diagrams, pictures and step-by-step whiteboard lessons directly into Excalidraw as real, editable, hand-drawn shapes (not an image). Use when the user asks to draw, sketch, diagram or explain something "in Excalidraw" / "on the whiteboard", has excalidraw.com (or a self-hosted Excalidraw) open, or wants a .excalidraw file. You write simple SVG; a bundled script turns it into Excalidraw elements and pastes them in.
---

# Excalidraw sketch

You draw by writing a small SVG. `scripts/svg_to_excalidraw.py` (Python 3, standard library only) converts it into
Excalidraw's own clipboard format, so a paste creates native rectangles, ellipses, arrows, lines and text: grouped,
editable, in Excalidraw's hand-drawn style. It works the way a person drawing on a whiteboard works: paste one step at a time.

## 1. Write the SVG

Use one `viewBox` for the whole drawing, e.g. `viewBox="0 0 1000 600"` (x right, y down). One SVG unit is one Excalidraw
pixel at 100% zoom (change it with `--scale`).

- Elements: `<rect>` (`rx` = rounded corners), `<circle>`, `<ellipse>`, `<line>`, `<polyline>`, `<polygon>`, `<path>`
  (M L H V C S Q T A Z), `<text>` (one per line), and `<g transform="…">`.
- **Arrows**: add `data-arrow="end"` (or `start` / `both`) to a `<line>`, `<polyline>` or `<path>`. It becomes a native
  Excalidraw arrow.
- Rectangles, circles and ellipses become native Excalidraw shapes. Everything else becomes a line through its points,
  with curves sampled.
- Style: `stroke`, `fill`, `fill-opacity` (≥ 0.6 gives a solid fill, below 0.6 gives Excalidraw's hachure), `stroke-width`,
  `stroke-dasharray` (dashed), `font-size`, `text-anchor`. A missing `fill` means no fill. A missing `stroke` means `#1e1e1e`.
- No `<defs>`, `<style>`, CSS classes, gradients, filters, markers or images. They're ignored.
- The board is white, so use dark ink. Excalidraw's own palette looks right:
  strokes `#1e1e1e #1971c2 #e03131 #2f9e44 #f08c00 #9c36b5`, fills `#a5d8ff #ffc9c9 #b2f2bb #ffec99 #eebefa`.
  Never use white or pale strokes.
- Font sizes: 16–40. Leave about 0.55 × font-size of width per character, so labels don't run into shapes.

### Lessons ("explain X on the whiteboard")

Teach like someone sketching while talking. Use a title, then 3–6 steps in reading order (left to right, top to bottom).
Each step is ONE idea drawn as a small diagram with a short label, joined to the next step by arrows. End with a one-line
takeaway. Plan the whole layout first in a single viewBox, then write **one SVG per step**, all with the same viewBox.
Each step SVG holds only that step's new shapes. Paste them in order. Between pastes, tell the user in a sentence or two
what the step shows.

## 2. Convert and put it in Excalidraw

Pick the first route that fits:

### A. You have a browser tool and Excalidraw is open in it (excalidraw.com or self-hosted)

```bash
python3 scripts/svg_to_excalidraw.py step1.svg --format js --start          # first step of a drawing
python3 scripts/svg_to_excalidraw.py step2.svg --format js                  # middle steps
python3 scripts/svg_to_excalidraw.py step3.svg --format js --fit            # last step: zoom to fit
```

Each command prints a self-contained JavaScript snippet. Run it in the Excalidraw tab with your browser's JavaScript
tool (for example `javascript_tool` / `javascript_exec`). It sends a real `paste` event and returns
`"pasted N elements"`. A one-shot drawing uses `--start --fit` together. Take a screenshot afterwards to check the result.

How placement works: Excalidraw centers every paste at one fixed spot in the window. To make the steps line up, the
snippet pans the canvas by how far each step's center is from the previous step's center. So:
- Don't scroll, zoom or reload the page between the steps of one drawing. If that happens, start again with `--start`.
- To start a new drawing beside an existing one, pan to empty space first (or the user does), then use `--start`.

### B. macOS, Excalidraw in any app (Chrome, Safari, Arc, the desktop app), no browser tool

```bash
python3 scripts/svg_to_excalidraw.py drawing.svg -o /tmp/clip.json
scripts/paste_macos.sh /tmp/clip.json "Google Chrome" 900,500
```

This puts the JSON on the clipboard, brings the app to the front, clicks the canvas at the given screen point (top-left
origin), presses ⌘V, then restores the clipboard's text. The paste lands centered on that point. The app running the
script needs Accessibility permission. Tell the user before you run it, because it takes over their mouse and keyboard
for a moment.

### C. No live Excalidraw: write a file

```bash
python3 scripts/svg_to_excalidraw.py drawing.svg --format file -o drawing.excalidraw
```

The user opens it with Excalidraw's menu › Open, or drags it onto the canvas. Positions are kept exactly as in the SVG.
Opening or dropping a file **replaces everything on the canvas**, so say so, and don't use this route to add to a drawing
the user already has. To add without replacing, use `--format clipboard` (the default): it prints JSON the user can copy
and paste into the canvas themselves.

## Options

`--scale 1.5` (bigger), `--at 200,100` (offset in the scene; matters for files), `--roughness 0|1|2`
(architect / artist / cartoonist), `--stroke '#1971c2'` (default ink), `--group none` (don't group the shapes).

## Check your work

After pasting, take a screenshot. If labels overlap shapes or each other, or an arrow misses its target, fix the SVG and
paste that step again. To remove a bad paste: press ⌘Z / Ctrl+Z in the page, or select it and press Delete.
Never clear the user's existing drawing without asking.
