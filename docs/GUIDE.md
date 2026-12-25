# Using Kumoro

Kumoro is a Mac assistant that sees your screen, does things for you, and shows you how. It needs macOS 14 or later.

## Set it up

The first launch walks you through six short steps: your name, the AI it uses, the Mac permissions, how you like it, a few demos, and the shortcuts. You can skip any of them and come back from **Settings → About → Show welcome guide**.

You need one of these:

| Choice | What you need |
|---|---|
| Your own API key | A key from Anthropic, OpenAI or a compatible service. You pay them per request. |
| A plan you already have | Claude Code or the Codex command line tool, installed and signed in. |
| A model on this Mac | LM Studio, Ollama, llama.cpp or another OpenAI-compatible server. Free and private. |
| Apple's on-device model | A Mac with Apple Intelligence. Best for short tasks. |

Kumoro never switches from one to another by itself.

## Everyday use

- **`⌥Space`** starts listening, and stops again. Click Kumoro to type instead.
- **Spotlight mode** (Settings › General, off by default) makes `⌥Space` open the Launcher: type a request, an app name or a sum, and press Return.
- **Tap `⌃⌥`** to talk (beta). **Hold `⌃⌥`** and circle or click something to ask about it, then release.
- **Kumoro** stays near the top of the screen while it works. Click it to type or to use the microphone. The **…** menu has mute, pause, activity, settings and end.
- **Its cursor flies out from the top** to everything it presses. Your own mouse stays where you left it. When a step really needs the mouse, Kumoro borrows it and gives it back when the task ends.
- **You are always in charge.** Click, drag, scroll or type in another app and Kumoro waits, or stops, as you chose in **Settings → Computer control**. Esc ends the session.
- **Risky steps:** the approval level in **Settings → Computer control** decides when it stops to ask you.

## Teach me and Draw

Ask "teach me how this works" or "explain this diagram". Kumoro highlights the controls while you do the steps, or draws the idea on your screen one step at a time. In a drawn lesson, use **Back**, **Repeat**, **Slower**, **Faster** or **Next**, or just ask a question. **Settings → Appearance → Speak lessons aloud** reads them out.

## Showing it to someone on a call

Kumoro is hidden from screen sharing. For a demo, turn on **Settings → Privacy → Show Kumoro in screen sharing** and share your whole screen, not one window. Mute its microphone while you talk, and type your requests.

## Projects

**Choose project** (`⌘O`) hands a folder to a coding agent you already use: Claude Code, Codex or OpenCode. Access is read-only unless you allow edits. When the agent wants to run a command, it asks in **Library → Code review**, where you also find its whole answer, the changed files and undo.

## Voice

New installs use Apple Speech. Parakeet, a free model that runs on your Mac, is more accurate but takes some setup: see [voice control](VOICE-CONTROL.md).

## What Kumoro sees between requests

Start a session and open **Session details › Screen feed**. The desktop feed can process up to 24 changed frames per second. **Live · waiting for changes** is normal when the screen is still. **On demand** means Kumoro takes a fresh picture for each screen read. Games have a separate local control loop.

Kumoro checks the shared window or display for changes, reads text in changed areas and keeps a short history of what appeared or disappeared. It gives small changes priority over large animated panels. Repeated movement adds a rough direction and area for up to two seconds. Short flashes can still be missed. Pause and End clear the local feed memory.

For a model turn, Kumoro can use a matching frame up to 180 ms old and any complete text recognition result for that exact frame. Actions and app switches invalidate the cached picture. If no suitable frame exists, Kumoro captures a new one. Run `KUMORO_BENCHMARK=1 ./scripts/test.sh --filter measurePicturePreparation` to compare screenshot encoding times on synthetic data.

## Faster control and timing

Claude can stream ordinary actions one line at a time. For example, `c e12` clicks a listed element, `t e7 Ada 512` types into a field and `k cmd+w` presses a shortcut. Each complete line goes through the normal permission and focus checks. If the connection breaks, earlier actions may already have happened. JSON replies, games and lessons keep their existing formats.

Increase **Mouse speed** for shorter glides before clicks. With the live feed running, a control wait ends after a new screen change settles for 90 ms or the requested timeout expires. Kumoro starts reading text while the screen settles and only reuses that work for the matching frame.

## One live session across models

Codex, Claude, Apple and local OpenAI-compatible models use the same Kumoro session for actions, voice interruptions, approvals, shortcut selection, tutorial overlays, SVG drawings and narrated whiteboard lessons. Kumoro keeps your model selection for each of those tasks. The provider adapters handle transport, streaming and supported input formats. Text-only models and sessions with screenshots off skip visual drawing review. Cloud call limits also apply to lessons and drawing reviews.

## Playing 2D games in Auto

Open a game and click inside its playfield. Keep it visible in the shared window or display and ask **“Play this game.”** Auto and Do it use the same game engine across model choices. There is no separate game mode. Esc stops play. Space interrupts to listen. Typing, clicking, dragging or scrolling also lets you take over. Moving the pointer alone is fine.

You can also give a short description, such as **“Play this game. Use WASD to move the blue square to the yellow coins and avoid the red walls.”** The game title can be unfamiliar.

Kumoro checks for jump and key prompts locally. When it needs help identifying a game, the selected model can inspect the screen, choose controls and locate the playfield. Screenshot-based calibration needs a vision model and screen sharing with the model enabled. After calibration, the Mac processes frames locally at up to 60 fps and schedules individual keys without waiting for the model.

| Visible game mechanic | What Kumoro can try locally |
| --- | --- |
| Changing key prompts, single words or falling text | Read the target, prioritize lower moving words and suppress repeated prompts |
| Top-down mazes and collecting items | Find a path to a reachable target. Recalculate on each frame as obstacles move, allowing room for the player |
| Horizontal or vertical paddle games with distinct colors | Track a moving object and adjust direction on each usable frame |
| Side-scrolling flight and automatic runners | Tap to climb through openings, or time jumps using the distance to blocks and holes |
| Simple high-contrast paddle games, dodging and jumping | Track the player and moving objects, estimate arrival times and steer or jump |
| Driving, bike games and platformers | Hold up to three movement keys together for a maneuver lasting up to four seconds, then inspect the result |
| Fixed lanes, lights or other color cues | Watch up to eight small areas for a color to appear and tap the matching keys |

For mazes, tracking and scrolling terrain, Kumoro uses a 128 × 80 map of the playfield. The model identifies distinct colors for the player, goals or walls. Continuous steering releases the previous direction on a turn and expires after 100 ms without a fresh decision. Frames more than 80 ms old are skipped. After a round, loss of tracking or 30 seconds of this control, the model can inspect a fresh screenshot and decide how to proceed. The session's usual call limit applies.

For unfamiliar mechanics, board games and mouse interactions, the model can try individual moves and check the result. This is slower. Complex backgrounds, sprites that share colors, moving cameras, hidden rules or unusual input can require additional work. A model-selected controller that finds no targets gets one chance to recalibrate before Kumoro asks for help.

### If input stops

Kumoro gives the game the keyboard while playing. It checks the foreground window, available document and web frame details, and whether a text field has focus before sending keys. If focus changes, click inside the playfield again and repeat the request. Leave the ground and approaching obstacles visible. To check manual input, stop Kumoro with Esc first and press the displayed letter inside the game.

## Shortcuts and local commands

**Settings › Computer control › Prefer keyboard shortcuts and local commands** is on by default. In Auto and Do it modes, explicit single tasks can skip the model and the per-request screenshot. A live session still captures the screen locally. Activity shows the key combination and elapsed time to dispatch it. Kumoro does not verify the resulting screen for these direct key presses. Switch this setting off if you prefer visual verification.

Ask **“What's the keyboard shortcut for a new tab?”** to see the keys without pressing them. **Menu** means the app reported that binding through Accessibility. **Default** means Kumoro used a built-in shortcut. The menu check covers selected English commands and may miss custom bindings. For supported direct menu actions, Kumoro checks the target window again before dispatch and stops if it found a disabled or ambiguous command. Normal approvals still apply.

| Where | Try saying or typing |
| --- | --- |
| Frontmost browser | “Open a new tab”, “copy the current URL”, “switch to the second tab”, “reopen closed tab” |
| Finder | “Open Downloads”, “list view”, “go to parent folder”, “get info” |
| VS Code or Cursor | “Open command palette”, “split editor”, “toggle terminal”, “find in files” |
| Mail, Notes, Preview | “New email”, “new note”, “show thumbnails” in the corresponding app |
| Mac | “Open Safari”, “switch to Terminal”, “show disk space”, “battery status”, “macOS version” |
| Selected project | `pwd`, `ls`, `git status`, “what branch am I on?”, “last five commits”, “staged changes”, `git diff --stat` |

The composer displays **Local** and the command before running a built-in query. Typed queries run without opening a live session. A project query requires a selected folder. Terminal output is displayed locally. Natural-language requests outside this set still use the regular planner or selected coding agent. The planner receives shortcut hints for the current app when available.

For custom workflows, open **Settings › Integrations › Saved commands**. Add a name and a command, then ask Kumoro in a live session to “run saved” followed by that name. Check the command before approving. It runs in your home directory. “Run shortcut” followed by an Apple Shortcuts name runs the entire shortcut after approval. Only use workflows you trust.

Default bindings follow the [Mac keyboard shortcut guide](https://support.apple.com/en-us/102650), [Safari shortcuts](https://support.apple.com/guide/safari/keyboard-and-other-shortcuts-cpsh003/mac), [Chrome shortcuts](https://support.google.com/chrome/answer/157179?hl=en) and [VS Code for macOS](https://code.visualstudio.com/shortcuts/keyboard-shortcuts-macos.pdf). App versions, keyboard layouts and focus can affect results.

## Routines

In **Library → Tools**, name a routine `Focus` and put `mute` and `dark mode` on separate lines. Then ask Kumoro to "run routine Focus". Other steps are `unmute`, `volume 30`, `light mode` and `select tab General in Example`. It checks each step and stops if one didn't work.

## What leaves your Mac

- With a model on this Mac or Apple's model: nothing.
- With a cloud model: your request, text on the shared screen, recent results, and a screenshot if **Settings → Privacy → Include screenshots** is on. Excluded apps are removed first.
- Your name from the setup guide is never part of a request.

Add apps Kumoro must never look at under **Settings → Privacy**. Citrix Workspace and Viewer are always excluded. If you open private things inside a browser, exclude the browser.
