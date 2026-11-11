# The Mac app

`Not AO3.app` is a small native window (`NotAO3.swift`) around the same `notao3.py serve` everyone else runs.
It carries its own Python (python-build-standalone 3.13 for Apple Silicon and Intel, via `uv`) with `markdown` and `pypdf`,
so nobody needs Python installed.

- The app starts `notao3.py serve --no-open --idle-hours 0` on port 8033 (or a free one) with `NOTAO3_HOME=~/not-ao3`,
  waits for `/api/ping`, then shows the archive. Quitting the app stops the server; if the app crashes,
  the server notices within a few seconds and stops too.
- Files dropped on the Dock icon or picked with **File → Add Files to Shelf…** are copied into `~/not-ao3/shelf`.
- Links to other sites open in your browser. Downloads go to `~/Downloads`.
- Logs: `~/not-ao3/logs/app.log` (the window), `server-output.log` and `notao3.log` (the archive).

## Building a release

```
packaging/mac/build_mac_app.sh             # build, sign, notarize, staple; makes the DMG + .sha256
NOTARIZE=0 packaging/mac/build_mac_app.sh  # build and sign only
```

Needs Xcode (stable, not beta), `uv`, the Developer ID certificate and the `AC_NOTARY` notarytool profile.
Output and `build.log` go to `packaging/build/` (gitignored). Upload the DMG and its `.sha256` to a GitHub release.
The icon is `icon.svg` (the site's favicon on an app tile), exported to `icon-1024.png`.
