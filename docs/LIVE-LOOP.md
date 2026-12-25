# Kumoro live loop

How Kumoro does a fast, repetitive task without waiting for a model turn at every step. Code: `Sources/Kumoro/Agent/Realtime/KumoroLiveLoop.swift`.

The model is slow, about 2–3 s per turn. A task that needs a decision several times a second therefore runs as a local loop, and the model handles only the exceptions.

## The six steps

1. **Perceive locally.**
   - Read the screen on the Mac itself: frames at display rate, and Apple Vision text recognition when asked (about 45 ms).
   - Once the target is found, read only the area around it (`KumoroLive.around`).
2. **Act only when two readings agree** (`KumoroAgreement`). A frame caught mid-scroll or mid-animation never becomes a wrong action.
3. **Keep your place.**
   - Line each reading up against what's already done (`KumoroLive.after`), never against a caret or a pixel position.
   - This survives scrolling, reflow and one-letter recognition slips.
4. **Act continuously.**
   - Queued keys go out at a steady pace while the next readings happen (`KumoroKeyQueue`).
   - The engine checks focus before every key.
5. **Finish locally.** The loop decides it's done (the target is gone, or nothing new is coming) and reports it in one line.
6. **Use the model only for exceptions.**
   - If the loop can't start or gets blocked (an ad, a dialog, focus elsewhere), the session gives the reason to the model.
   - The model clears the problem, then the session starts the loop again, up to 3 times.
   - The model is told not to do the loop's work itself.

Timed events (`KumoroLiveLog`, shown in the log as "kumoro realtime event") show where the time went. They never include screen text.

## Using it

A loop is a `KumoroRealtimeSkill` built from these parts. `KumoroTypingPassage` is the reference. It types a passage shown on screen into whatever has focus. It handles typing tests and requests such as "type out the text on the screen".

A new loop needs:

- **A way to find its target in a reading:** for example, the tallest block of running words.
- **The items to keep its place by:** for example, words.
- **How items become keys:** for example, the word plus a space.
- **When it's done.**

Then it gets a `KumoroGamePlan.Kind` and a request phrase in `KumoroSession.realtimeGame`.

## Measured (Monkeytype, 100 words, Haiku)

| | Model typing turn by turn | Live loop |
|---|---|---|
| Model turns while typing | 4–5 | 0 |
| Pauses | about 2 s between bursts | none |
| Accuracy | 75–87% | 100% |
| Speed | 452–480 WPM in bursts | 401 WPM steady, 99% consistency |
| First key after the loop starts | — | 0.2 s |
