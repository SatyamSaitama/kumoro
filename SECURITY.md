# Security Policy

Kumoro can observe the screen and operate macOS controls when explicitly enabled. Please report security vulnerabilities privately rather than opening a public issue.

## Reporting a vulnerability

1. Use GitHub's **Report a vulnerability** private advisory flow (or email the repository maintainer directly once published).
2. Include a clear description, reproduction steps, affected version/commit, and macOS version.
3. Do not include secrets, tokens, or personal screen captures in reports.

## Security guarantees we aim to maintain

- Approval gates (`KumoroGate`) must pause before sending, posting, deleting, buying, or submitting actions.
- Excluded apps (`ScreenPrivacy`) must never be captured, OCR'd, or interacted with.
- Local and Apple on-device engines must never silently fall back to cloud providers.
- Local commands (`KumoroCommand`) and Spotlight queries must never interpolate untrusted text into a shell.
