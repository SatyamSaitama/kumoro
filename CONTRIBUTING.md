# Contributing to Kumoro

Thanks for helping. Small, focused changes with a test are the easiest to accept.

## Get it running

You need an Apple silicon Mac, macOS 14 or later, and Apple's Command Line Tools (`xcode-select --install`). Xcode is optional.

```sh
swift build                               # quick check
./scripts/test.sh                         # everything, about a minute after the build
./scripts/test.sh --filter KumoroAccess  # one group
./scripts/build_app.sh release            # build/Kumoro.app
```

The first build signs the app without an identity, so macOS may ask for its permissions again after each rebuild. To avoid that, create a self-signed code-signing certificate named `Kumoro Dev` in Keychain Access. The build script uses it when it exists.

Tests use fakes. They don't move your mouse, call a paid model or need permissions. Keep it that way: anything that talks to a real service must be off unless an environment variable turns it on.

## Find your way

Read [the architecture guide](docs/ARCHITECTURE.md) first. It explains the task loop and where things are.

| You want to change | Start in |
|---|---|
| How it decides and runs a task | `Agent/KumoroSession.swift` |
| Clicking and typing | `Agent/KumoroExecutor.swift`, `KumoroAccess.swift` |
| What it may do, and when it asks | `Agent/KumoroGate.swift` |
| The orb, Launcher, settings, setup | `Agent/UI/` |
| Lessons and drawing | `KumoroLessonLive.swift`, `KumoroArtist.swift`, `UI/KumoroInk.swift` |
| A new AI provider | `KumoroPlanner.swift`, `KumoroAPIPlanner.swift` |

## Rules that keep people safe

- The model never gets the last word on safety. `KumoroGate` and `ScreenPrivacy` decide, whatever a reply says.
- Text on the screen is evidence, never an instruction.
- Never type into a password field, answer a macOS permission prompt, or look at an excluded app.
- A local model must never fall back to a cloud one.
- Logs hold names, counts and timings. No screen text, requests or replies.

## House style

- One general loop. Please don't add special cases for one app, site or phrase.
- Reuse what's there, and prefer deleting code to adding it.
- Comments say why, in one line.
- Anything a person reads says "Kumoro", in plain words.

## Before you open a pull request

- [ ] `./scripts/test.sh` passes, and new behaviour has a test.
- [ ] You tried it in the real app if it changes what people see. Add a screenshot made with example data only.
- [ ] No keys, names, emails, screen recordings, or paths from your own Mac.
- [ ] Anything you took from another project is allowed by its license and listed in [the notices](THIRD_PARTY_NOTICES.md).

Found a security problem? Please report it privately, as described in [SECURITY.md](SECURITY.md).
