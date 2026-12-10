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

Done in the native app:
- library (categories, sort, filter, context actions) and the Books shelf
- novel detail with chapter list, read/unread marks, and downloads
- paged and scroll reader with themes, fonts and positions
- Updates, History, Browse/search/listings
- connection settings, app lock, storage management
- offline cache and read outbox
- push registration through an Expo token exchange, so the server needs no change

Not yet ported:
- the dictionary lookup and word bank
- source migration
- bulk selection in the library
- the paged Books reader (Books open in a scrolling web view)
- background download refresh
- per-book offline packages

Moving data from the old app (the word bank lives in its on-device SQLite database) is a one-time import to do when the native app takes over the old one's identity.
