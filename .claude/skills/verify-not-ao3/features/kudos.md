# Kudos and Mark for Later

Both are remembered in that browser only.

## Sub-features

- kudos counts once
- mark, list, unmark
- survives a reload

## How to get to it (user POV)

- Buttons at the top of a work, and Kudos again at the bottom
- Marked for Later in the header

## Driving it with check.py

Preconditions: none, the script starts its own app.

`--only kudos`. Proof: count goes 0 to 1 and stays 1, the work appears in both lists, stays after a reload, and leaves the list on Mark as Read.

## Gotchas

- A fresh browser starts empty.
- An empty list has no height, so wait for it to exist, not to be visible.
