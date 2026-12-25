# excalidraw-sketch: an agent skill

Lets Claude (or any agent that loads `SKILL.md`) draw into Excalidraw as **real, editable, hand-drawn shapes**: diagrams,
pictures, and step-by-step whiteboard lessons. Ported from Kumoro's "explain on your whiteboard" feature.

The agent writes plain SVG. `scripts/svg_to_excalidraw.py` converts it to Excalidraw's clipboard format, and the shapes
go in by one of three routes:

| Route | Needs | How |
|---|---|---|
| Browser | a browser tool that can run JS (Claude in Chrome, Playwright, the built-in browser) | `--format js` makes a snippet that fires a real paste event |
| macOS ⌘V | macOS, Accessibility permission | `scripts/paste_macos.sh` clicks the canvas and pastes, then restores your clipboard |
| File | nothing | `--format file` writes a `.excalidraw` file to open |

## Install

Claude Code (personal, all projects):

```bash
cp -R excalidraw-sketch ~/.claude/skills/
```

Claude Code (one project, shared through git): copy the folder to `<repo>/.claude/skills/excalidraw-sketch`.

Claude.ai / Claude desktop: zip the folder (`zip -r excalidraw-sketch.zip excalidraw-sketch`) and upload it under
Settings › Capabilities › Skills.

The scripts need only Python 3. There are no packages to install.

## Try it

Open https://excalidraw.com in a browser the agent can control, then ask: "Explain the TCP handshake on the Excalidraw
whiteboard". The `examples/` folder holds the SVGs used to test it: a 3-step lesson and a one-shot diagram.

```bash
python3 scripts/svg_to_excalidraw.py examples/dns-one-shot.svg --format file -o dns.excalidraw
```
