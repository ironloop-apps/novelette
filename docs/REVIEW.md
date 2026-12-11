# Why native: review of the React Native version

The first version of this reader was an Expo/React Native app (about 43k lines of TypeScript across 208 commits). It reached feature completeness, but the review found that most of its later work went into fighting the platform rather than into the product.

## What the history showed

- **About 60 of the 208 commits were fixes**, and most of them clustered in the same places:
  - the paged reader: a 1,100-line JavaScript paginator that measured text from JS, plus a 1,600-line paged view
  - swipe/scroll and tap handoff
  - bottom sheets and modals: presenting a native view controller from an RN modal left iOS holding a dangling presentation that swallowed every touch
  - a crash in the animation worklets
  - React Compiler memoisation traps
- **Measuring and painting were separate systems.** The JS paginator measured text in one pass and React Native painted it in another. Any difference in metrics (fonts loading late, safe-area changes, status bar toggles) produced clipped or skipped lines. Fixes like "refuse a paged model packed under stale text metrics" treated the symptoms.
- **The development loop could not be trusted for some behaviour.** The dev client ignored status-bar hiding and never let the screen sleep, so those had to be verified in release builds.
- **Builds cost money and needed a person.** Native changes needed paid cloud builds. Nothing exercised the UI automatically, so every layout fix waited on someone checking a phone.

## What native changes

| Problem | Native answer |
| --- | --- |
| Paginator drift | TextKit 1: every page is an `NSTextContainer` on one shared layout manager. Pages draw exactly the glyphs that were measured. Contiguity is a unit test. |
| Gesture/modal races | `UIPageViewController`, SwiftUI sheets and menus: platform components with no bridge in between. |
| Chapter boundaries | Neighbouring chapters are preloaded and laid out, so a swipe off the last page lands on the next chapter's first page. |
| Safe-area jitter | The top inset only ever grows for a given size, so hiding the status bar never re-paginates. |
| Testing | Free CI on public runners: unit tests, plus a UI tour against an in-app sample server that asserts page turns and chapter crossings and screenshots every screen. |
| Builds | Unsigned IPA on every push to `main`; signing is done elsewhere. No paid build service. |

## Parity status

Ported from the React Native app:
- Library: categories (with Uncategorized), sort, unread/status/source filters, long-press actions (mark all, categories, notifications, server auto-download, refresh, migrate, device download, delete downloads, remove), and bulk selection with every server bulk action (mark, categories add/remove, notifications, auto-download, cache on server next 10/25/unread/all, refresh, remove)
- Books shelf with a detail page (description, series, Go To contents, mark finished/undo, start from beginning), offline book packages (content, styles, contents and every asset, read through the web view's scheme handler), and a reader with paged (CSS columns, tap and swipe) and scroll modes, a table of contents, internal links, and Define/Highlight on selected text
- Novel detail: chapter multi-select, sort by number/source order/date added, source or numbered titles, unread/downloaded/cached-on-server filters, mark previous, refetch content, cache on server and clear server cache, share and open in browser, source migration, linked/related/you-may-like shelves, cover preview
- Paged and scroll chapter reader with themes, fonts and positions
- Updates; History with per-day chapter lists, single-entry delete and clear (keep Library or all); Browse with sources, For You recommendations, genres (filterable by source), search and per-source listings
- Dictionaries (server catalog, download with progress, update when rebuilt, Morphy lemmatisation, IPA, speech with a chosen voice and rate), Wordbank (words and highlights, jump back to the place in the book, Anki TSV and quote export)
- Downloads screen, persistent download queue, background refresh (Library snapshot, read-mark outbox, queued chapters on Wi-Fi), storage management for chapters, books and covers
- Settings: connection, categories (add, rename, reorder, delete), display and theme (cover blur, grid, light/dark, accent), app lock with a grace period, notifications, background refresh, logs
- Offline cache and read outbox; push registration through an Expo token exchange, so the server needs no change

Carried over automatically at cutover: when the native app takes the old bundle id it inherits the old container, so installed dictionaries (Documents/dictionaries-v1) are found where they are, and the wordbank in Documents/SQLite/webnovel.db is imported once on first launch.

Differences by design: reader colours are the reader's themes, and the app theme is light/dark plus an accent colour rather than five free colour fields.
