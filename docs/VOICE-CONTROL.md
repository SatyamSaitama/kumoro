# Hands-free Kumoro

## Setup on Apple silicon

1. Open Kumoro Settings and select the planner and action permission. Allow Microphone, Accessibility and Screen Recording when prompted. macOS may require the owner to approve changes or relaunch the app.
2. Voice starts with Apple’s built-in one, which needs no download. Setup offers the **natural voice** (ticked): [Parakeet](https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v3) to hear with and [Kokoro](https://huggingface.co/mlx-community/Kokoro-82M-bf16) to speak with, about 3.3 GB once, in the background. Apple’s keeps working until it’s ready and whenever Parakeet can’t. Quitting pauses the download and the next launch carries on. Both run on this Mac, and only installation needs a network connection. Replies are silent until you turn on **Speak replies aloud (beta)**.
3. Enable wake listening, numbered targets, voice dictation and native controls individually. They start off. Open at login is optional. **Switch to the Mac’s default microphone if the chosen one disconnects** is also off by default. The selected transcription engine applies to standby, live sessions and the draft microphone. Apple Speech remains selectable and needs Speech Recognition permission. The planner is a separate choice. A cloud planner may receive request text and screen context.
4. Bring a non-private window to the front and say “Hey Kumo, open Finder.” “Kumoro” also works. A microphone symbol indicates listening. Wake sessions start with the front window. A direct command to open another app can switch the shared window. For an existing manually shared window, start a new session to change scope.

Parakeet runs in its own Python environment, `~/Library/Application Support/Kumoro/parakeet-env`, which Kumoro makes itself: a pinned [uv](https://github.com/astral-sh/uv) release is downloaded and checked by SHA-256, then it installs a private Python 3.12 and the exact packages in [parakeet-requirements.txt](../Resources/parakeet-requirements.txt). Nothing else on the Mac is changed. A `voice-env` folder made by hand for an earlier version is still used.

## Voice controls

| Say | Expected behavior |
|---|---|
| Stop, cancel, stop scrolling | Interrupt work, dismiss approval and release held input. |
| Quiet, speak again | Silence narration or restore spoken replies for this session. |
| Concise, detailed | Speak only the first sentence of each reply, or the whole reply. The caption follows. Saved between sessions. |
| Wait for me, resume | Hold the goal and ignore unrelated speech. Resume accepts the next instruction without replaying earlier input. |
| Stop listening | Mute active and wake listening. Use the microphone control to reconnect. |
| End session | Stop active capture and recognition and clear task context. Separately enabled, unmuted wake standby can resume. |
| What did you hear, what are you doing, repeat, help | Inspect the current session. |
| Show numbers, show links, click 12, right-click 4, open number three, drag 3 to 8, hide labels | Use a fresh reading of the window. A changed layout requires new labels. |
| Show grid, zoom five, preview two, nudge right, click two | Refine a point inside an inaccessible canvas. Confirm the grid action before dispatch. |
| Start dictation, comma, new paragraph, spell A B C | Write in a readable, editable Accessibility text field. |
| Kumo select Paris, Kumo replace Paris with Rome, Kumo delete the last sentence, Kumo undo that, Kumo read it back | Edit in dictation mode. Use a unique phrase. Undo is limited to the last verified edit in the same unchanged field. |
| Finish dictation | Leave dictation without sending a Return key. Plain “stop” and “wait” are literal while dictating. Use “Kumo stop” to cancel. A sentence that only uses sky as a word (“the sky is blue”, “sky news”) is written literally. |
| Set volume to 30, brightness up, battery level, list audio outputs, switch audio output to [exact device name], move Notes to the left half | Use bounded native actions. An output change needs confirmation. |
| Do this step for me | During a guided tutorial, explicitly hand off one demonstrated click. The normal action gate applies and teaching continues after a fresh observation. |

For a private app or locked screen, leave the context and explicitly resume. If the microphone changes mid-session, Kumoro restarts capture on the new device, drops the half-heard utterance, holds the task and says which microphone is listening. Say “resume” to continue. Without the fallback switch, losing a chosen microphone, or having no working microphone at all, turns listening off and shows the microphone button to reconnect. A confirmation expires after 30 seconds. Standing rules and snaps cannot approve it. Use “yes” or “no” after the spoken prompt finishes.

## Capturing and attaching a screenshot

Use an action session with pictures enabled and a vision-capable planner. Choose **This Mac** for cross-display tasks. A manually selected window stays scoped to that window. Taking a screenshot from an already shared frame needs no extra Kumoro approval. Watch-only mode and macOS privacy permissions still apply.

- “Switch to the other screen.” With two displays Kumoro can focus the frontmost eligible window on the other display. You can also name the left or right display.
- “Take a screenshot of just the Level Devil game area and paste it into a note.” Kumoro matches visible window titles locally, brings a unique match forward and checks the window identity before capture. It can return to Notes on a different monitor. In Ask on risk mode, a requested paste into a verified Apple Notes text area needs no extra approval. Other apps can upload draft attachments and still require approval.
- “Just the game area.” A short crop correction can reuse the previous screenshot source. It does not automatically send the new image anywhere.

- “Take a screenshot of the error part of the build 50 log.” Kumoro can expand the entry, inspect the new view and capture a region from the clean frame without the numbered labels.
- “Attach it to Antigravity.” Kumoro can open the destination, focus the draft and request voice approval for the image paste. It checks the destination again before pasting and looks for the attachment afterward. It leaves the draft unsent.
- “Copy that screenshot.” This replaces the clipboard with the captured PNG. A normal attachment paste instead temporarily stages the image and restores the previous clipboard if it is still unchanged.
- “Take a new screenshot.” This replaces the previous capture. Repeat the region name if the source has changed.

Kumoro keeps one image in memory for the session. Pausing or ending the session clears it. No screenshot file is created by these actions. An explicitly copied image can remain on the system clipboard. As with other screen tasks, a cloud planner can receive screen context. A destination app may upload attachments while composing a draft.

## Validation

Run `zsh scripts/test.sh` for injected tests and `zsh scripts/build_app.sh release --candidate` for a separate ad-hoc signed app under build. The candidate option leaves the previous app intact. Run only one copy at a time. Switch off an individual feature to isolate a regression.

To test Parakeet without operating the desktop, run the following from the project root after installation. The test streams synthetic speech through the Swift audio converter, endpoint detector, MLX worker and wake parser. It checks the final command without executing it.

```sh
sample=$(mktemp -d)
say -o "$sample/command.aiff" "Kumoro, open Finder. Show numbers. Click number three."
afconvert -f WAVE -d LEI16@16000 -c 1 "$sample/command.aiff" "$sample/command.wav"
KUMORO_PARAKEET_SAMPLE="$sample/command.wav" zsh scripts/test.sh --filter parakeetRecordedCommand
```
