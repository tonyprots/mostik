# Security

[По-русски](SECURITY.ru.md)

## Reporting a vulnerability

Please do not file vulnerabilities as public issues. Contact the maintainers privately:

- **Where to write:** the repository’s Security tab → “Report a vulnerability” (a private message to the maintainers). If that button is missing, open an issue titled “Security: requesting a private channel” with no details, and a maintainer will reach out.

Include the Mostik and macOS versions, steps to reproduce, and what exactly can be obtained or broken. We acknowledge reports within 7 days and agree on a fix timeline before disclosure.

## Scope

- The Mostik app (Swift) and the engine in `engine/` (Python), including the `mostik` CLI and the MCP server.
- Hook and skill installation for agents (Claude Code, Codex): what is written to their settings and where.
- The external calendar command ([docs/external-calendar.md](docs/external-calendar.md), in Russian): the file check, path confirmation, environment, timeout and output limit.
- Automatic updates (Sparkle): the EdDSA signature and the update feed.
- The boundaries inside Mostik: the engine’s network ban (`engine/mostik_engine/network_ban.py`), the courier process, which alone goes online for it (`courier.py`), the “Send nothing” switch and hardened runtime. A connection made by the engine, extra data reaching the courier, or anything sent while the switch is on is a vulnerability.

Of particular interest: text from the clipboard or from fields going somewhere the user did not agree to; typing into a password field; executing commands from a transcript or from project files (protection against injection in polishing and voice intents); recording without an indicator.

## Supported versions

Fixes are released for the latest version. Older versions are brought up to date by automatic updates.
