# Kumoro

<a href="https://kumoro.app"><img src="https://kumoro.app/media/share.jpg" alt="Meet Kumoro. A second cursor for your Mac." width="720"></a>

A Mac assistant that sees your screen, does things for you, and shows you how. Native Swift, macOS 14 or later, Apple silicon.

**Open it. Ask something. Watch it happen. Keep working.**

[Watch the film](https://youtu.be/6vfqwrD1OPA) or see more at [kumoro.app](https://kumoro.app). Something broken, or an idea? [Send feedback](https://kumoro.app/feedback).

## Quick start

```sh
curl -fsSL https://raw.githubusercontent.com/SatyamSaitama/kumoro/main/install.sh | zsh
```

It downloads Kumoro, puts it in Applications and opens it. Run it again to update. GitHub builds that app from this code, in public, in [Actions](https://github.com/SatyamSaitama/kumoro/actions/workflows/release.yml).

To build it yourself, with Apple's Command Line Tools:

```sh
./scripts/build_app.sh release    # builds & ad-hoc signs build/Kumoro.app
open build/Kumoro.app
./scripts/test.sh                 # the test suite
```

To package an installer that installs itself when opened:

```sh
./scripts/build_dmg.sh            # creates build/Kumoro.dmg
```

See [docs/RELEASING.md](docs/RELEASING.md) for Developer ID signing, notarization, and auto-update guidance.

**You need:** an Apple silicon Mac, macOS 14 or later, Apple's free Command Line Tools (about 2 GB, not the full Xcode; the installer asks for them if they're missing), and one AI: your own API key, a signed-in Claude Code or Codex, or a local model.

macOS warns about apps that aren't notarized. An app you build yourself opens normally. There is no notarized download yet.

## How it works

Kumoro stays out of your way until you press **`⌥Space`**.

- **Listening** — `⌥Space` brings up Kumoro and starts listening. Say what you want, or click it to type.
- **Launcher** (Spotlight mode, off by default) — A compact floating panel at the upper center of the active display. Search apps, run local commands, open preferences, check history, or start a live task from one input.
- **Live control** — When acting on your screen, the Launcher disappears and Kumoro stays present over the app you are using, with immediate pause, takeover, and stop controls.
- **Preferences** (`⌘,`) — A dedicated native macOS settings window with search across 11 sections (`General`, `Voice`, `Intelligence`, `Computer control`, `Appearance`, `Privacy`, `Automations`, `Integrations`, `Usage`, `Advanced`, `About`).
- **Library** (`⌘L`) — Project tasks, code review, tools, and session activity.

## Five ways people use Kumoro

1. **Instant local commands & search** — Type `settings`, `voice`, `open Safari`, `battery`, `disk space`, or `17 × 23` with zero model calls.
2. **Everyday Mac control** — Say or type “open Downloads”, “find Order 123 on this page”, or “switch to Terminal” using keyboard shortcuts and Accessibility before touching the mouse.
3. **Guided tutorials & screen ink** — Switch to **Teach me** or **Draw** to highlight controls step by step and sketch temporary explanations over any app.
4. **Voice (beta)** — Talk naturally with Apple Speech, or optional on-device [Parakeet](https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v3) transcription ([setup](docs/VOICE-CONTROL.md)); talk over replies to interrupt or take control with mouse/keyboard anytime.
5. **Project work** — Choose a folder (`⌘O`) to review code or delegate edits to a configured coding agent with explicit read-only vs. edit permissions.

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| `⌥Space` | Start or stop listening (or open the search bar, with Spotlight mode on) |
| Tap `⌃⌥` | Start listening |
| Hold `⌃⌥` | Circle or click on any display, then release for a lookup. Release without selecting to cancel. |
| `⌘,` | Open Preferences |
| `⌘K` | Browse local actions and commands |
| `⌘F` | Search history |
| `⌘L` | Open Library window |
| `⌘O` | Choose a project folder |
| `↑` / `↓` | Navigate Launcher suggestions |
| `Return` | Run selected action or submit |
| `Shift + Return` | Insert a newline |
| `Esc` | Step back or dismiss (preserves draft and restores previous app focus) |

## Supported intelligence providers

Configure your provider once in **Settings → Intelligence** (with simple **Fast**, **Balanced**, and **Deep** presets for cloud engines):

- **Your own API key** — Anthropic, OpenAI or a compatible service.
- **Claude** — Headless via Claude Code (`claude -p`) with its tools, MCP servers, and history disabled.
- **Codex** — Headless via your signed-in Codex CLI (`codex login`) in a temporary read-only session.
- **Local OpenAI-compatible servers** — LM Studio, Ollama, llama.cpp, or Qwen on your Mac. Screenshots stay local.
- **Apple on-device** — Offline and private text-only planning for short tasks when available on macOS.

Kumoro never silently switches a local or on-device model to a cloud provider.

## Privacy, safety & permissions

- **You choose when it asks** — Pause before risky steps, ask every time, or watch only. Money, passwords and account changes always stop for you. For everyday steps you asked for, such as sending a message, it can check itself first; turn that off to be asked every time.
- **Instant takeover** — Moving into another app with a click, drag, scroll, or keypress interrupts Kumoro immediately. Press `Esc` to stop and clear the screen, or twice to close Kumoro.
- **Excluded apps** — Citrix Workspace/Viewer and any apps you exclude are never captured or controlled.
- **Optional permissions** — Explore the Launcher and onboarding without Accessibility, Screen Recording, or Microphone access. Grant each permission only when you use the feature that needs it.
- **In-memory activity** — Session activity logs stay in memory and clear when you quit.

## Documentation

- [User guide](docs/GUIDE.md)
- [Voice control](docs/VOICE-CONTROL.md)
- [Architecture](docs/ARCHITECTURE.md)
- [Contributing](CONTRIBUTING.md)
- [Third-party notices](THIRD_PARTY_NOTICES.md)
- [Releasing, signing & notarization](docs/RELEASING.md)
- [Security reporting](SECURITY.md)

## Roadmap

- Signed, notarized DMG release with Sparkle auto-updates
- Refined light/dark visual QA and full VoiceOver accessibility pass
- More reliable long tasks across several apps

## License

[MIT](LICENSE). Icons and fonts inside the app have their own open licenses, listed in the [third-party notices](THIRD_PARTY_NOTICES.md).
