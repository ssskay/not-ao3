# Browse and search

Find a work by word, fandom or order.

## Sub-features

- header search
- search within results, including no matches
- sort by title and word count
- fandom menu and fandom pages
- footer credit link to sarakay.me

## How to get to it (user POV)

- The search box in the header of every page
- Browse in the header
- Fandoms in the header

## Driving it with check.py

Preconditions: none, the script starts its own app.

`--only browse`. Proof: 'whale' finds Moby-Dick, a nonsense word shows 0 works, sorts come out in order, a fandom page lists its works.

## Gotchas

- The big heading keeps the full count while filtered. The filtered count is the small line under the filters.
