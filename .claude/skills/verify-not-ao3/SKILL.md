---
name: verify-not-ao3
description: Opens not-ao3 (the AO3-style reader for your own files) in a real browser, clicks through it like a reader, and saves screenshots as proof. Use after any change to notao3.py, assets/ or the demo shelf, before saying a change works, or when asked to check or test not-ao3.
---

# Verify not-ao3

`check.py` does the whole run. It needs Python 3 with `markdown`, `pypdf` and `playwright`, and uses installed Chrome (hidden, separate temporary profile) if Playwright has no browser of its own. On Sara's Mac use `/usr/local/bin/python3`.

- **Launch and drive:** `python3 .claude/skills/verify-not-ao3/check.py` from the project folder. Under a minute.
- **One area:** add `--only browse`, `read`, `kudos`, `copy`, `phone` or `post`.
- **Doctor:** `--doctor` starts the app, confirms the port belongs to this copy, and stops.
- **Evidence:** `audits/<stamp>-app-check/`: `index.html` (results with pictures, failures first), `REPORT.md`, `app.log`. `audits/` is ignored by git.
- **Cleanup:** automatic. It ends only the app it started and deletes only its own temporary data folder. Evidence stays.

## Rules
- Never point it at the real shelf. It sets `NOTAO3_HOME` to a temporary folder, so `~/not-ao3` (the Mac app's data) and `shelf/` are not read or changed.
- Look at the pictures too. A pass only covers what the script asks about.
- A failed check is reported as failed. Do not loosen a check to get a pass.
- Show Sara the report: open `index.html` for her and put the failing pictures in the chat.
- When a screen or button changes, update its file in `features/` and its function in `check.py` in the same change.

## Not covered
The Mac app window (`packaging/mac`), posting from a web link, EPUB and PDF uploads through the form, Safari. `python3 notao3.py selftest` covers file reading for EPUB and PDF, and links.

Read [features/README.md](features/README.md) for what each area should do.
