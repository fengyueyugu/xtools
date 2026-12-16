# Security Policy

## Supported Versions

| Version | Supported | Minimum macOS |
| --- | --- | --- |
| `0.4.x` (current) | Yes | macOS 13.0 (Ventura) |
| `0.3.x` | Security fixes only via upgrade to `0.4.x` | macOS 14.0 |
| `< 0.3.0` | No | — |

## Security Architecture Highlights

XTools is a local-first native macOS utility suite. Its security boundaries are designed around least privilege and deterministic verification:

1. **No Telemetry or Remote Upload**: OCR (`Vision`), screenshots, short recordings, clipboard staging, and configuration exports run entirely on-device.
2. **Attested Source Updates**: In-app updates verify GitHub-hosted Sigstore provenance attestations (`gh attestation verify`) bound to `refs/heads/main`, the exact commit digest, and `.github/workflows/source-release.yml` before unpacking or compiling any code.
3. **Privileged Fan Control Isolation**: SMC fan writes run through a signed helper whose SHA-256 is sealed into `Info.plist` at build time. The optional launchd daemon validates caller code signing identity (CDHash), console user UID, and thermal safety ceilings; it never stores system passwords or biometric secrets.
4. **Sandboxed User Plugins**: Local web plugins run in restricted `WKWebView` instances with per-plugin isolated storage, explicit capability declarations, denied media/geolocation prompts, and host-mediated reminders/audio playback.

## Reporting a Vulnerability

If you discover a security vulnerability (especially involving privilege escalation, XPC/CDHash validation, plugin sandboxing, or source update verification):

- **Please do not open a public GitHub issue.**
- Report it privately via [GitHub Security Advisories](https://github.com/fengyueyugu/xtools/security/advisories/new) with reproduction steps, affected macOS / XTools version, and impact assessment.
- We aim to acknowledge reports within 72 hours and coordinate a fix before public disclosure.
