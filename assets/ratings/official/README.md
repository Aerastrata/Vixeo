# Official ratings logos (drop-in)

Drop an official brand logo here and it replaces the built-in stylized mark for
that source automatically — no code change, just re-run the app.

Name each file by its stem (any of `.svg`, `.png`, `.webp` — first match wins):

| Source                | Filename stem   |
|-----------------------|-----------------|
| IMDb                  | `imdb`          |
| Rotten Tomatoes       | `rt_fresh`      |
| Rotten Tomatoes (aud) | `rt_audience`   |
| Letterboxd            | `letterboxd`    |
| Trakt                 | `trakt`         |

e.g. `assets/ratings/official/imdb.svg`.

Metacritic has no drop-in slot: its mark is a score-banded colour swatch
(green / yellow / red), not a single logo.

These are third-party trademarks — use them per each brand's logo/press-kit
terms. Anything you don't supply keeps the built-in stylized fallback.
