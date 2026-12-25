# Kumoro architecture

Kumoro is a voice-first agent that uses your Mac for you. It hears a request, looks at the screen, decides on actions, carries them out with the mouse and keyboard, and checks the result.

It works at two speeds:

- **Model turns** handle decisions. One turn takes about 2–3 s with Haiku.
- **Local loops** handle anything that needs to react faster than a model turn. They run in milliseconds and call the model only when something gets in the way.

## Where things are

| Folder | What it holds |
|---|---|
| `Sources/Kumoro/Agent` | Kumoro itself: the task loop, voice, planning, acting. `Realtime/` is the live loops, `UI/` is the orb and windows |
| `Sources/Kumoro/Core`, `Services`, `UI` | Shared services, plus an older companion interface that never starts (`Edition.kumoroOnly` is always true) |

Settings keys and launch arguments start with `kumoro.`. The app's data is in `~/Library/Application Support/Kumoro`.

---

All code is under `Sources/Kumoro/Agent/` (Realtime engine in `Realtime/`, UI in `UI/`). Shared screen services are in `Sources/Kumoro/Services/`.

---

## 1. The layers

```mermaid
flowchart TB
    subgraph IN[Input]
        V[KumoroVoice<br/>Transcriber · EchoFilter · SnapDetector]
        K[KumoroSpaceKey<br/>Space to cut in]
        T[Orb text box]
        SC[KumoroSpokenCommand<br/>fixed local commands]
    end

    subgraph S[KumoroSession — the task loop]
        R[Route the request]
        L[Look]
        D[Decide]
        G[Gate]
        A[Act]
        C[Check]
    end

    subgraph LOCAL[Local paths — no model]
        SH[KumoroShortcuts<br/>exact known requests]
        MU[KumoroMuscle<br/>replay confirmed steps]
        CMD[KumoroCommand / Menu<br/>fixed local queries]
        RT[Realtime engine<br/>live loops]
    end

    subgraph SEE[Perception]
        CAP[KumoroCapture<br/>window screenshot when needed]
        AX[ScreenControls · KumoroAccess<br/>Accessibility elements e1, e2…]
        MEM[KumoroMemory<br/>text seen, events]
        PIX[KumoroPixelWatch · Stitch · Feed<br/>did the screen change?]
        PRIV[ScreenPrivacy]
    end

    subgraph MODEL[Planner]
        P[KumoroPlanner / KumoroPrompt<br/>turn → prompt]
        PROV[Providers: Claude CLI · Codex · Local LM Studio · Apple on-device]
        PARSE[KumoroLines streaming lines<br/>KumoroParser JSON]
    end

    subgraph DO[Acting]
        GATE[KumoroGate]
        EX[KumoroExecutor]
        DRV[ScreenDriver · Gestures · KumoroFront]
        IG[KumoroInputGuard · Targeting]
        HK[KumoroHeldKeys]
        EV[KumoroEvidence · Completion]
    end

    IN --> R
    R -->|known| SH & MU & CMD
    R -->|live loop applies| RT
    R -->|otherwise| L
    L --> CAP & AX & MEM
    PRIV -.blanks private apps.-> CAP
    L --> D --> P --> PROV --> PARSE --> G --> GATE --> A --> EX --> DRV
    EX --> IG & HK
    A --> C --> EV
    C -->|not done| L
    C -->|done| OUT[Say result · learn]
    RT -->|blocked| L
    D -->|play / plan| RT
    OUT --> MU
```

| Layer | Job | Main files |
|---|---|---|
| Input | Turn speech or typing into a goal. Stop, pause or steer at any time. | `KumoroVoice`, `KumoroTranscriber`, `KumoroSpaceKey`, `KumoroSpokenCommand`, `UI/KumoroOrb` |
| Session | Run one task from goal to verified result; own all state. | `KumoroSession` (≈7,400 lines: the biggest file, and the best place to split next), `KumoroProtocol` |
| Local paths | Do what's already known without a model. | `KumoroShortcuts`, `KumoroMuscle`, `KumoroCommand`, `KumoroMenu`, `KumoroCalculatorBatch` |
| Perception | Describe the screen cheaply: element ids first, a picture only when needed. | `KumoroCapture`, `Services/ScreenControls`, `KumoroAccess`, `KumoroMemory`, `KumoroScreenUpdate`, `KumoroPixelWatch`, `KumoroStitch`, `KumoroFeed` |
| Planner | Build the turn, call a model, stream and parse the reply. | `KumoroPlanner`, `KumoroLines`, `KumoroLocal`, `KumoroCodex`, `KumoroApple`, `KumoroTurnTiming` |
| Safety | Block or pause actions whatever the model says. | `KumoroGate`, `KumoroInput`, `KumoroTargeting`, `Services/ScreenPrivacy` |
| Acting | Click, type, press, hold, scroll, drag; prove each worked. | `KumoroExecutor`, `Services/ScreenDriver`, `Services/Gestures`, `KumoroFront`, `KumoroHold`, `KumoroEvidence`, `KumoroCompletion` |
| Realtime | Local loops at frame rate: typing tests, games, watched plans. | `Realtime/*` |
| Teach & draw | Explain over the screen; draw diagrams and sketches. | `KumoroArtist`, `KumoroBoard`, `KumoroLessonLive`, `UI/KumoroInk`, `UI/KumoroOverlay`, `KumoroAssets` |
| UI | Start window, floating orb, subtitles, approvals, settings. | `UI/KumoroWindow`, `UI/KumoroOrb`, `UI/KumoroWorkspace` |

---

## 2. One request, end to end

```mermaid
sequenceDiagram
    autonumber
    participant U as You
    participant S as Session
    participant P as Perception
    participant M as Model
    participant G as Gate
    participant X as Executor
    participant E as Evidence

    U->>S: "send the report to Ana" (voice)
    S->>S: route: shortcut? muscle memory? live loop?
    loop each round (until done, ask, stop or a limit)
        S->>P: look (≈0.15 s)
        P-->>S: elements with ids, text, picture if needed, memory
        S->>M: turn: goal + screen + results so far
        M-->>S: reply streams line by line
        loop each complete line, as it arrives
            S->>G: check the step
            G-->>S: allow / pause for approval / block
            S->>X: run it (focus re-checked first)
            X->>E: did it work? (text read back, focus, screen changed)
            E-->>S: result line ("typed · confirmed")
        end
        S->>S: last line: continue / done [check] / ask [question]
    end
    S->>E: completion check on "done"
    S-->>U: says the result; keeps the confirmed steps
```

### 2.1 Routing (before any model call)

`KumoroSession` tries the cheap paths first. Live loops come before shortcuts and muscle memory; spoken commands and rules are matched as speech arrives:

1. **Spoken commands** (`KumoroSpokenCommand`). Fixed phrases such as "scroll down", run locally.
2. **Rules** (`KumoroRule`). Standing "when I X, do Y" triggers, such as a snap of the fingers.
3. **Live loops** (`realtimeGame`). Requests to play, clear, beat, run a typing test or "type out the text on the screen" go to the Realtime engine first (§6).
4. **Shortcuts** (`KumoroShortcuts`). Exact known requests map to keys, such as "close this tab" → cmd+w.
5. **Muscle memory** (`KumoroMuscle`). A goal that finished before, with a confirmed check, replays its steps and checks them locally.
6. **Otherwise**, model turns.

### 2.2 The round

Each round is one *look → decide → act → check* cycle, up to `maxRounds`.

- **Look** (`KumoroCapture.look`):
  - The front app's Accessibility tree gives clickable and typeable elements with short ids (`e1`, `e2`…), their roles, labels and values.
  - A screenshot of the focused window is sent only when it's needed: visual or game words in the goal, too few elements, a struggle (no change seen, a rejected reply), a bare `continue`, or games.
  - Memory adds recent text seen and recent events.
- **Decide.** `KumoroTurn` carries:
  - the goal and the screen text;
  - the picture, if any, and its size;
  - recent results (the last 12 step results) and steering notes;
  - mode notes: game guidance, the attempt log, live-loop notes.

  Window content is marked as untrusted evidence, never instructions.
- **Act.** Steps run one at a time through the gate and the executor (§4, §5).
- **Check.** The last line says what happens next: `continue` (look again), `done [check]` (verify and finish) or `ask [question]` (only when blocked).

### 2.3 Reply formats (`KumoroLines`, `KumoroParser`)

**Action lines** (default, streamed). Each complete line runs as soon as it arrives, so acting starts before the reply ends.

```
c e12            click element 12            c 545,340   click a point (only with a screenshot)
t e7 Ada         type into element 7         t - hello   type at focus
r e7 hello       replace the field's text    k cmd+w     key / shortcut
h right 1.2      hold a key 1.2 s            h w+d 0.5   hold two keys
u w              release (u = all)           o Chrome    switch app
f Label          click a control by its name w 0.5       wait (rarely)
continue | done title SUBMITTED | done text 456 | ask Which account?
```

**JSON** (whole turn, atomic). Used for operations without a line form: drawing, marks, game controllers.

```json
{"steps":[{"op":"play","game":"maneuver","avatar":"red","moves":[["right",0,1.5],["up",1.1,0.3]]}],"next":"continue"}
```

Recovery:
- Narration before the first action line is skipped.
- A rejected reply gets one retry with a short correction and a screenshot.
- Two bad replies in a row end the task with the reason.
- A bare `continue` means "let me look again": it's allowed twice in a row, each time with a screenshot.

### 2.4 The step vocabulary (`KumoroStep`)

| Steps | Purpose |
|---|---|
| `click`, `type`, `key`, `scroll`, `drag`, `draw` | ordinary input |
| `hold`, `release` | keys held down: driving, walking, charging |
| `open`, `openURL` | switch to an app, open a link |
| `wait` | rare; the host settles on its own |
| `mark`, `sketch`, `clearMarks`, `style` | teaching and drawing on the overlay |
| `speed`, `rule` | pointer speed; standing rules |
| `play` | hand control to a Realtime skill (§6) |

---

## 3. Models (`KumoroPlanner`, `KumoroLocal`)

| Engine | How | Notes |
|---|---|---|
| `claude` | `claude` CLI, headless, streaming JSON, no tools; speed = haiku / sonnet / opus | Default. First word ≈ 1.7 s. |
| `codex` | `CodexHeadlessPlanner`, a separate read-only thread per goal | Only Kumoro runs the steps. |
| `local` | LM Studio / local servers (`KumoroLocalServers`), models loaded on use | e.g. gpt-oss 20B, Gemma. |
| `apple` | Foundation Models, the on-device model | No network. |

Roles (`KumoroPlannerRole`):
- `control` (computer use);
- `drawing` (the artist prompt);
- `lesson` (teaching).

`KumoroTurnTiming` records the first word, the end, and the token counts the provider reports; counts are never estimated.

---

## 4. Safety: what the model can't override

- **`KumoroGate`.** The one gate between a reply and the computer.
  - It blocks: typing into secure fields, held keys in a secure field, invalid targets.
  - It pauses for approval: risky actions in terminals or other sensitive apps.
  - It depends on the step and the screen, never on what the model claims.
- **Permissions** (`KumoroPermission`):
  - `pauseOnRisk` (default);
  - `askEveryTime`;
  - `observeOnly` (watch, never act).
- **`KumoroInputGuard`.** Every step locks the app, window and, for typing, the focused control it started in. Typing stops the moment focus moves elsewhere.
  - Typing tests may move focus within their own page.
  - Never into a password field or another window.
- **`KumoroHeldKeys`.** Held keys are released:
  - when focus leaves the window;
  - after 30 s;
  - at the end of every task.

  A 50 ms watchdog checks.
- **`ScreenPrivacy`.** Private apps (for example a remote-desktop client) are never captured or acted on, and Kumoro pauses while one is in front.
- **Games.** Only your request can start the game engine; a web page can't. Game keys go only to the focused window and document that were confirmed at the start.
- **No code from the model.** Controllers, checks and commands are fixed. The model picks from them and fills bounded fields (`KumoroGamePlan`, `KumoroCompletion`, `KumoroCommand`).

---

## 5. Acting and proof (`KumoroExecutor`)

- **The cursor.** `KumoroCursorFeedback` flies Kumoro's own drawn cursor from the orb to each target. It never follows the mouse.
- **Clicks.**
  - Preferred: an Accessibility press on an enabled, visible control in the expected window (`KumoroAccess`).
  - Fallback: a pointer click. The executor borrows the mouse (`borrowMouse`), checks that no new window or system prompt is under it (`KumoroWindowUnder`), and gives it back when the task ends.
- **Typing.**
  - Into a target: focus it first, then type.
  - At focus: keys only after the keyboard is confirmed to be in the right app (`waitForKeyboard`).
  - The text is read back to prove it landed.
- **Keys, holds.**
  - Shortcuts go through `ScreenDriver`.
  - Holds go through `KumoroHeldKeys`, and are timed or open with a watchdog.
- **Proof** (`KumoroEvidence`, `KumoroPixelWatch`):
  - Each step reports `confirmed`, `text read back`, `screen changed` or `no change seen`.
  - These come from Accessibility and a coarse brightness grid of live frames, not fixed sleeps.
  - "No change seen" makes the next turn include a screenshot.
- **Completion** (`KumoroCompletion`). `done title X` / `done text X` is checked against the screen before Kumoro says it's done.

---

## 6. Realtime engine and the live loop (`Realtime/`)

For work that needs a reaction several times a second, a model turn is too slow. The engine runs a **skill** on every frame and calls the model only for exceptions. The standard process is in [LIVE-LOOP.md](LIVE-LOOP.md).

```mermaid
flowchart LR
    F[ScreenCaptureKit<br/>region of the game or page<br/>~55 fps, 1 px per point] --> SK{Skill.process<br/>≈0.1 ms per frame}
    SK -->|press / steer| KS[KumoroKeyScheduler<br/>tagged HID keys]
    SK -->|read region| OCR[Vision OCR<br/>off the frame path ≈45 ms]
    OCR --> SK
    KS --> FC{focus check<br/>before every key}
    FC -->|lost| END
    SK -->|finish 'one-line result'| END[Result to session]
    END -->|blocked| MODEL[Model clears it] -->|retry ≤3| F
```

- **`KumoroRealtimeEngine`.** Captures one region:
  - the focused web frame or game canvas, found by `KumoroGameFinder`;
  - it follows the region if the page moves.

  It hands frames to the skill on its own queue and drops stale frames (over 80 ms old). Text reads go to a separate queue.
- **Skills** (`KumoroRealtimeSkill`):

| Skill | Kind | What it does |
|---|---|---|
| `KumoroTypingPassage` | `passage` | Reads a passage (OCR), keeps its place by words, types continuously. Typing tests and "type out the text on screen". |
| `KumoroGameManeuver` | `maneuver` | A **watched plan**: up to 8 timed moves (8 s), keys can overlap. Watches the player by color: progress, lives, level end. Stops on a lost life. |
| `KumoroTypingRunner` | `typing-runner` | Runner games with "Hit A to jump" prompts. |
| `KumoroGameText` | `cues`, `words`, `falling` | "Press X" prompts, a word slot, falling words. |
| `KumoroGameSignals` | `signals` | A color in a zone → a key (rhythm lanes). |
| `KumoroGameScene` | `navigate`, `align-x/y`, `glide`, `hurdle` | A small color map of the playfield; pathing. |
| `KumoroGameMotion` | `follow`, `dodge`, `jump` | Paddle, dodge and jump controllers. |

- **Shared live-loop parts** (`KumoroLiveLoop`, `KumoroTracking`):
  - `KumoroLive.after`: keep your place against what's done.
  - `KumoroAgreement`: act only when two readings agree.
  - `KumoroKeyQueue`: steady key pacing.
  - `KumoroLiveLog`: timed events, no screen text.
  - `KumoroBlob`: find by color.
  - `KumoroScrollMeter`: how far the view scrolled.
  - `KumoroPlayWatch`: progress, lives, the player.
- **Hand-off:**
  - A blocked start (an ad, a dialog, focus elsewhere) goes to the model with the reason.
  - After the model acts, the session restarts the loop, up to 3 times.
  - The model is told not to do the loop's work itself.
- **In games:** the held keys in a reply (`h …` lines) are merged into one watched plan (`KumoroSession.watchedPlan`), so every plan is measured.

---

## 7. Memory and learning

| Store | What it keeps | Used for |
|---|---|---|
| `KumoroMemory` | Text read on screen, events, recent screens (in memory) | Context in turns; "what was that?" |
| `KumoroMuscle` / `KumoroMuscleStore` | Steps of goals that finished with a confirmed check, each with how it was checked | Replay without a model next time |
| `KumoroShortcuts` | Exact requests → keys for an app | Instant actions |
| `KumoroGameProfiles` | Which controller worked in a game (learned, never a title list) | Start the right loop directly |
| `KumoroAttempts` | This task's watched plans and results; the route of plans that worked | The ATTEMPTS note; a "stuck" warning after 3 plans make no progress |
| `KumoroRouteStore` (`Routes.json`) | Key timings of cleared levels per game and level | `play replay` runs a level locally |

None of these store free-form model text or window titles in logs.

---

## 8. Teaching and drawing

- **Teach.**
  - Quick mode annotates over the current screen with marks, arrows and captions (`UI/KumoroOverlay`, `KumoroInk`).
  - Lesson mode runs a paced board lesson you can pause, go back in or ask about (`KumoroLessonLive`).
- **Draw.**
  - The artist prompt (`KumoroArtist`) writes a sketch in plain lines.
  - `KumoroBoard` turns it into editable Excalidraw shapes (`KumoroExcalidrawSkill`), with handwriting fonts from `KumoroAssets`.

---

## 9. UI

- **Floating orb** (`UI/KumoroOrb`):
  - shows the phase (ready, listening, thinking, working, paused);
  - has a text box, mic level and approvals ("Go ahead" / "Cancel").
- **Subtitles.** One calm line of what Kumoro is saying.
- **Launcher** (`UI/KumoroLauncher`, `UI/KumoroSearch`): search, local commands and requests from one field.
- **Settings** (`UI/KumoroPreferences`) and **setup** (`UI/KumoroOnboarding`, with the demos in `UI/KumoroDemos`).
- **Library** (`UI/KumoroWorkspace`): projects, Code review, tools and activity.

The phases are `off → ready → listening → thinking → working (→ pointing / awaitingApproval) → ready`. Pause and Stop work from every phase. Space cuts in.

---

## 10. Timing budget (measured, Haiku)

| Stage | Time |
|---|---|
| Look (Accessibility + memory, picture when needed) | 0.1–0.25 s |
| Model turn, first word | ≈1.7 s; whole turn 1.3–4 s |
| Click / type / key with proof | 30–200 ms (typing ≈ 1 s per 100 characters through keys) |
| Realtime frame → decision | ≈1–3 ms; OCR ≈45 ms; key focus check per key |
| Typing test, 100 words, live loop | 15 s, 0 model turns, 100% accuracy |

Rule of thumb: anything that must react faster than about 3 s belongs in a local loop. The model is for decisions, recovery and planning ahead.

---

## 11. Extending Kumoro

- **A new live loop.**
  1. Write a `KumoroRealtimeSkill` from the shared parts (`KumoroLiveLoop.swift`).
  2. Add a `KumoroGamePlan.Kind`.
  3. Handle it in `playRealtime`.
  4. Recognize its requests in `KumoroSession.realtimeGame`.
- **A new model provider.** Implement the planning protocol in `KumoroPlanner.swift` and add a `KumoroEngine` case.
- **A new action.** Add a `KumoroStep`, a line form in `KumoroLines` (if it's common), a rule in `KumoroGate`, the executor code, and a proof in `KumoroEvidence`.
