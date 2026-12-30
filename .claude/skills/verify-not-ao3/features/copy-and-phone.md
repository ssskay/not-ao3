# Online copy and phones

The GitHub Pages demo cannot save files, and every page should fit a phone.

## Sub-features

- the online copy hides the Post form and says why
- home, browse, post, marked and work pages at 390px wide

## How to get to it (user POV)

- Open the demo site, or any page on a phone

## Driving it with check.py

Preconditions: none, the script starts its own app.

`--only copy` and `--only phone`. Proof: the notice shows with no form, nothing scrolls sideways, and the filter menus stay inside their box.

## Gotchas

- 'copy' serves the built pages from a plain local host. It does not visit the live demo.
