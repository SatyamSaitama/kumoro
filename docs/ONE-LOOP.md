# Kumoro: one loop for all computer use

Status: proposal, 19 Dec 2026. Nothing here is built yet.

## What Kumoro is

Any model, given this harness, uses the Mac the way a person does: by voice request, with the screen as its eyes and
the mouse and keyboard as its hands.

- **Everyday and complex work:** open Safari and find the cheapest flight, draw in Excalidraw, edit a photo in
  Photoshop, cut a video in Premiere.
- **Games and typing tests:** these show how fast and precise the harness is. They are not features.
  No code may name a game, a site or an app to make one of them pass.

A person doesn't switch into a "typing mode" or "game mode". They use the same hands and eyes at different speeds.
Kumoro should work the same way: one system, no modes.

## What's wrong today

- **Keyword routing before the model looks.** There are 19 regex checks in `KumoroSession.swift` (4,222 lines),
  including `realtimeGame`, `resolvePlay`, `mediaWords`, `asksForTypingRound`, `isTypingSite`, `typingGameTerms` and
  `KumoroMode.resolve`. They decide the path from the request's words. Any wording they don't cover goes down the
  wrong path, and every fix adds another list entry.
- **Modes.** Do, teach and draw are separate code paths with separate planner roles. The fast loops sit behind a
  "game" path. The word "game" appears 418 times in 28 files, including the model's instructions ("Playing a
  game…", `op: play`) and the approval the user sees ("Play game").
- **One object does everything.** `KumoroSession` mixes voice, routing, the planner loop, approvals, the fast
  loops and the UI state.

## The one loop

```mermaid
flowchart LR
    U[Voice / text request] --> L[Look]
    L --> D[Decide: the model]
    D --> A[Act: one tool]
    A --> C[Check: did the screen change as expected?]
    C --> L
    D -->|done or needs the user| R[Reply]
```

1. **Look.** Screenshot of the front window, the accessibility tree (e1, e2…), the text read on screen and recent
   events. The same input every time, for every app.
2. **Decide.** The model is the only router. It picks the next tool call from one list. There's no step before it
   that guesses the kind of task.
3. **Act.** Run that one tool.
4. **Check.** Compare the screen with what the tool expected. Report the outcome in the next look ("clicked e12,
   the dialog closed"; "typed 40 words, the passage ended").

## One tool list (hands, at every speed)

Instant actions, one per decision:

| Tool | What it does |
|---|---|
| `click`, `double_click`, `right_click` | on an element (e12), a point, or text on screen |
| `type`, `key`, `hotkey` | text, single keys and shortcuts |
| `hold`, `release` | keys held across turns |
| `drag`, `draw_path`, `scroll` | pointer movement, including freehand paths in drawing and editing apps |
| `open_app`, `open_url`, `menu` | app and menu control |
| `wait_for` | until some text appears, an element appears or the screen settles |

**Reflexes** are the same hands, run locally at frame rate until a stop condition, then reported back. The model
chooses them like any other tool. They're named for what they do, never for a game:

| Reflex | What it does | Covers, among others |
|---|---|---|
| `type_visible_text` | reads the text in a region and types it as it appears | typing tests, copying text from a picture |
| `react` | when a cue is seen in a zone (colour, text, shape), press or click | rhythm games, "press X" prompts, clicking a button that appears |
| `track` | keep an object aligned with a target colour or band using a key pair or the mouse | steering, paddles, following a cursor |
| `rules` | several conditions → actions, checked every frame (exists today as `KumoroGameRules`) | platformers, driving, anything repeating |
| `sequence` | a timed plan of held keys or pointer moves, watched for failure | jumps, combos, scripted drags |

Every reflex has the same contract: its inputs, a stop condition (text seen, time, a lost life, the screen
unchanged), and a report (what it did, why it stopped, the last screen text).

What the user and the model see follows from this: "Typing the visible text", "Tracking the red car", never "Playing ·
game". The approval asks about the actual action: "Let Kumoro send keys to Chrome for 30 seconds?"

## Teach and draw are outputs, not modes

- **Drawing in an app** (Excalidraw, Photoshop, Keynote) is ordinary computer use: `draw_path`, `drag`, tools and
  menus.
- **Drawing over the screen** to explain something is another tool: `annotate` (marks, arrows, a sketch on the
  overlay). The model uses it when the request is to explain.
- **A lesson** is the same loop, where the model mostly annotates and speaks instead of acting. Waiting for the user
  to click is `wait_for` with the user as the actor.

So `KumoroMode`, the planner roles and their separate loops merge into one loop with more tools.

## Fast without keyword routing

What the routing regexes were buying is speed: skipping a 2–6 s model turn. Get that speed in general ways instead:

1. **A fast first decision.** Send the first decision of a request to the fastest model with only the screen
   summary and the tool list. Escalate to the stronger model when it's unsure or a check fails.
2. **Remembered pairings.** When a reflex worked in an app or page, remember it (window title, URL host, layout
   signature) and offer it first next time. `KumoroGameProfile` already does this; generalize it to every tool.
   This is learned per machine, never written into code.
3. **Streaming decisions.** Start the first tool call as soon as it's parsed (`KumoroLines` already streams).
4. **Muscle memory.** Replay confirmed step sequences (`KumoroMuscle`) for repeated requests, for any app.
5. **Fewer pictures.** Send the accessibility tree and read text first; send a screenshot only when needed.

## Reliable

- Check every action, and say what changed or didn't.
- On a failed check, the next decision sees the failure and the screen. It must try something different, and the
  harness rejects an identical retry.
- Focus problems are handled generally: before sending keys, make sure the target window is key and the field is
  focused; if not, click into it. That's what the Monkeytype "Click anywhere to focus" case needed, and it applies
  to every app.
- Safety stays in the harness (privacy, the gate, never clicking links in reflexes), not in per-app code.

## What gets deleted

- The keyword routers: `realtimeGame`, `resolvePlay`, `mediaWords`, `mediaApps`, `mediaTitles`,
  `asksForTypingRound`, `isTypingSite`, `typingSiteInFront`, `typingGameTerms` and `KumoroMode.resolve` (and its
  callers' branches).
- The game-specific prompt text in `KumoroGamePlan.guidance`, replaced by tool descriptions.
- The "game" naming in tools, captions, approvals and logs.
- Site-name fixes added for single sites (the Monkeytype and TypeRacer transcript fixes).

The skills themselves (passage typing, signals, rules, tracking, maneuvers) stay: they're renamed and exposed as
reflexes.

## How the code splits

| Part | Owns |
|---|---|
| `Voice` | mic, wake word, transcription, spoken commands |
| `Perception` | screenshot, accessibility tree, screen text, change detection |
| `Agent loop` | look → decide → act → check, turn budget, stop and resume |
| `Tools` | instant actions and reflexes, one file each, one contract |
| `Gate` | approvals, privacy, focus and input safety |
| `Memory` | remembered pairings, muscle memory, attempts |
| `UI` | orb, captions, overlay |

## Order of work

1. Write the tool list and reflex contract; expose today's skills under the new names, beside the old path.
2. Route every request through the one loop; delete the keyword routers.
3. Merge teach and draw into the loop as `annotate` and speech.
4. Add the fast first decision and generalized remembered pairings.
5. Split `KumoroSession` along the parts above.
6. Remove the "game" naming everywhere.
