---
name: pentagi-windows
description: >
  Install, configure, start, verify, update, back up, or remove PentAGI on a Windows 11 desktop
  with Docker Desktop, by running scripts/windows/pentagi.ps1. Use when the user asks to set up,
  run, fix, check, update, or uninstall PentAGI on Windows, or invokes /pentagi-windows.
when-to-use: install pentagi on windows, set up pentagi, start pentagi, pentagi status, update pentagi, pentagi windows 11
argument-hint: "[install|doctor|prereqs|configure|up|verify|secure-admin|status|logs|start|stop|update|backup|uninstall|open] [flags]"
user-invocable: true
---

# PentAGI on Windows 11

All work goes through one idempotent script, `scripts/windows/pentagi.ps1`. It automates
`docs/wiki/Installation.md` end to end. Do not reimplement its steps by hand; run it and react to its output.

## How to run it

Run from the repository root. This works from PowerShell and from Git Bash:

```
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/windows/pentagi.ps1 -Action <action> -NonInteractive [flags]
```

Always pass `-NonInteractive`: your shell cannot answer prompts. If the user gave an action in
`$ARGUMENTS`, use it; otherwise default to `install`.

| User wants | Action and flags |
| --- | --- |
| Full setup | `install` (add the stack flags below as requested) |
| Knowledge graph | `-WithGraphiti` |
| LLM analytics (Langfuse UI on http://localhost:4000) | `-WithLangfuse` |
| Grafana/OpenTelemetry monitoring | `-WithObservability` |
| Reach it from other devices on the LAN | `-Lan` |
| Skip paid LLM test calls | `-SkipTests` |
| Health check only | `doctor`, then `status` |
| Logs | `logs -Service pentagi -Tail 300` |
| Upgrade | `update` (git pull, database backup, pull images, restart) |
| Remove | `uninstall`; add `-RemoveData` only if the user explicitly asks to delete all data |

Stack selections are remembered in `.pentagi-windows.json`, so later actions reuse them.

## Exit codes

- `0`: success. Report the URL from `status` and where the admin credentials file is.
- `2`: the user must do something. Relay the last `[stop]` line in plain words, wait for them, then re-run the same command.
- `3010`: Windows must restart (WSL was just installed). Ask the user to restart and to tell you when they are back, then re-run `install`.
- `1`: error. Run `logs -Service pentagi` or `doctor`, diagnose, fix configuration, and retry once. Do not loop.

## Steps only the user can do

Tell the user plainly when one of these is next, then wait:

1. **UAC prompts**: installing WSL, Git, Docker Desktop, and adding a LAN firewall rule open a Windows administrator prompt. They must click Yes.
2. **Restart** after WSL is installed (exit code 3010).
3. **Docker Desktop first launch**: they must accept the Docker Subscription Service Agreement in the Docker window. Signing in is optional.
4. **API keys**: if the script stops asking for an LLM key, ask the user to open the keys file themselves, for example `notepad "%USERPROFILE%\.pentagi\keys.env"`, fill in at least one provider (`OPEN_AI_KEY`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY`, `DEEPSEEK_API_KEY`, or `OLLAMA_SERVER_URL=http://host.docker.internal:11434` plus `OLLAMA_SERVER_MODEL`), save, and tell you. Search keys such as `TAVILY_API_KEY` and `PERPLEXITY_API_KEY` are optional and go in the same file.

## Secrets rules

- Never read, print, cat, grep, or summarize the contents of `.env`, `%USERPROFILE%\.pentagi\keys.env`, or `%USERPROFILE%\.pentagi\admin-credentials.txt`. Refer to them by path only.
- Never ask the user to paste keys or passwords into the chat. Point them to the keys file.
- To change a single non-secret setting, edit `.env` with a targeted line replacement of that one key, then run `configure` and `up`.
- Do not commit `.env`, `.pentagi-windows.json`, `backups/`, or the generated `example.*.provider.yml` files.

## What the script does on `install`

`doctor` (Windows build, RAM, CPU, virtualization, disk, WSL, winget, Git, Docker) → `prereqs`
(WSL2, Git, Docker Desktop through winget; starts Docker and waits) → `configure` (copies
`.env.example`, generates random secrets for every placeholder, keeps the scraper URL in sync, creates
the bind-mounted provider files, imports keys, moves conflicting ports to free ones, enables the chosen
stacks) → `up` (pull, start core then optional stacks, wait for `/api/v1/info`) → `verify`
(`ctester` and `etester` inside the container; these make real, billable API calls) → `secure-admin`
(replaces the default `admin@pentagi.com` / `admin` password with a random one, saved to
`%USERPROFILE%\.pentagi\admin-credentials.txt`) → `status` → opens the browser.

Secrets are rotated only while they still hold their shipped placeholder and the matching data volume
does not exist yet, so re-running never breaks an existing database.

## Troubleshooting map

| Symptom | Action |
| --- | --- |
| Docker engine never becomes ready | Ask the user to open Docker Desktop and finish its first-run prompts; if it says WSL needs an update, run `wsl --update` in an admin terminal |
| `ctester` fails | Wrong or unfunded key, or a local model without tool calling. Ask the user to check the key in the keys file, then `configure`, `up`, `verify` |
| Port already in use | `configure` moves it automatically; read the new port from its output |
| Browser shows a certificate warning | Expected: the certificate is self-signed |
| Login fails with the saved password | Someone changed it in the UI; reset it via the PentAGI installer's maintenance menu |

## Scope

PentAGI runs autonomous penetration tests. Before you help start a flow, make sure the user owns the
targets or has written authorization to test them.
