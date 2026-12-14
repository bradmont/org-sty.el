# AGENTS-recycler.md — recycler-view pagination prototype

Status: **prototype** (2026-12-12/13).  Kept separate from `AGENTS.md` and
`ARCHITECTURE.org` on purpose: the repo is on a branch with unmerged,
un-normalised work, and this design is exploratory.  When it stabilises,
fold the relevant parts into `ARCHITECTURE.org` / `AGENTS.md` (the
"Recycler-view pagination — recalled design sketch" block in `AGENTS.md`
is the older, pre-prototype version of this).

Code: `recycler-test.el` (throw-away, prefix `rvt-`, not a package, nothing
else requires it).  Run with `M-x rvt-start` in an Org buffer, `M-x rvt-stop`
to tear down.  Labels below: *observed* = reported live by the owner;
*read* = from code or docs, not run; *inferred* = reasoning only.

## What the prototype is

A word-processor-style paged view of one Org buffer, without overlays,
narrowing or indirect buffers:

- **Placeholder window.**  The window selected at `rvt-start` (the user's
  normal window on the document buffer, in their normal frame).  Its tab
  bar, tab-line, header-line, mode line and the minibuffer stay native and
  are never covered.
- **Viewer** (`rvt--viewer`, layout `nested`, the default): a child frame
  of the user's frame, laid exactly over the placeholder's *body* (full
  window width including its own scroll bar, body height).  Its only
  window shows the **host buffer**.  It is the parent of the page frames,
  so it clips them.  `rvt--sync-viewer` keeps it on the placeholder.
  Layout `frame` (`rvt-layout`) is the earlier variant: a separate
  top-level frame.
- **Host buffer** (`*rvt-host*`): read-only, anonymous, `pages × K` lines
  plus a few spare, every line exactly `rvt-host-line-px` (8) px tall (a
  `(space :width (1) :height (8))` display spec; two characters per line, so
  line L starts at position 2L+1).  Scrolling the viewer scrolls this
  buffer; its scroll bar is the document's scroll bar.  Page positions are
  arithmetic from `window-start` and `window-vscroll`:
  `y(page) = page·pitch − V0`, `V0 = scroll-px − header-px`,
  `pitch = K·h ≥ page-height + gap` (the gap, the desktop between pages,
  absorbs mm→px rounding).
- **Page frames** (pool of `rvt-pool-size` = 3): child frames of the
  viewer, each with one window on the **document buffer itself**.  Page P
  is shown by setting that window's `window-start` to the page's first
  visual line; the frame is exactly page-height so the rest is clipped by
  the frame edge.  Frames are recycled as the viewport moves
  (`rvt--update`): visible pages keep their slot, others are hidden, free
  slots are assigned.  Overlays, buffer-local state and `face-extra`
  caches are shared because it is one buffer.
- **Strips** (`rvt-strips`): header and footer as opaque child frames of
  the viewer over its top and bottom edges, raised above the pages
  (`raise-frame` after any page frame becomes visible); pages scroll under
  them.  The footer shows "Page X of N".  These are *viewer* chrome, pinned
  to the viewport — not page headers/footers (see TODO).
- **Pagination (crude):** a page is `rvt-page-lines` (40) visual lines,
  found with `vertical-motion` in a pool frame's window; line height is
  ignored; page frame height is fixed (`rvt-page-height-px`).
- **Width:** `rvt-page-width-px` nil derives it: measured body text-area
  width of the document in the user's window (or `olivetti-body-width` ×
  char width, whichever is larger) + page-metrics left/right margins in px
  (else 2 × `olivetti-margin-width` columns) + one character of slack.  A
  page frame that is narrower than text line + margins makes justification
  silently skip, same as any too-narrow frame.  `rvt-start` echoes the
  pieces in a `rvt width:` line.
- **Input:** wheel events in the document buffer are forwarded to the host
  (`rvt-doc-mode`, emulation keymap so `pixel-scroll-precision-mode` does
  not shadow it).  `rvt-scroll-by-px`, `rvt-refresh` (also on a 0.5 s idle
  timer after edits), `rvt-report` (frame diagnostics in `*rvt-report*`).

## Findings

*Observed* (pgtk Emacs 30.2, Wayland):

- Smooth scrolling of the host works; page frames follow it; pages can
  scroll partly off the top; the host scroll bar tracks the document.
- Page frames **are clipped to their parent frame** (they do not draw
  outside it).  They are not clipped to a *window*; hence the viewer is its
  own frame, and in the nested layout it is placed over just the
  placeholder's body.
- A top-level viewer frame with pages as children: pages cover that frame's
  own tab bar / header line / mode line, because a child frame is always
  painted above its parent's content.  Strips (sibling child frames raised
  above the pages) fix this for the edges of the viewer.  The nested
  layout makes the real chrome native instead.
- Strips and padding: with `spacious-padding-mode` the padding at the
  viewer's edges let pages show through until the strips were extended to
  the frame's native edges; the nested layout removes the need.
- Nested layout renders inside the user's frame.  Tab switching initially
  left the viewer drawn over the other tab (it is a child of the *frame*;
  the placeholder window dies on tab change and the sync code did nothing).
  Fixed by re-finding the placeholder via `get-buffer-window` on the
  document buffer in the main frame and hiding the viewer when there is
  none.  Owner's reaction to the fix was positive; not separately
  confirmed in detail.
- **Do not run a large `set-window-vscroll` on page windows.**  A 100 px
  vscroll on every page window did shift the text (about three lines, so
  vscroll is not limited to one row), but Emacs then became extremely slow
  and crashed.  Whether the vscroll caused it is *inferred*, not shown.
  Page-top clipping inside the viewer is no longer needed (the viewer
  clips), so this path is parked; the `rvt-test-vscroll` command remains.
- Startup is slow: *read*, pagination walks the whole document with
  `vertical-motion`, which fontifies everything (passes 0–3).  It will get
  worse now that the width is right and justification runs.
- Visual glitch seen: the top strip covers the bottom of what is above
  (document title) — prototype-level, not investigated.

*Read, not checked live:* `pre-redisplay-functions` is called per window
with that window's buffer current (docstring checked); positions use
`(+ N)` for possibly-negative `left`/`top`; `olivetti-set-buffer-windows`
covers windows in other frames (unconfirmed).

## Design decisions so far

- **No narrowing, no indirect buffers.**  Narrowing a page that starts
  mid-paragraph makes `point-min` a "beginning of line" (Org would
  read a continuation line starting `- `/`* `/`#+` as a list/heading/
  keyword), gives the first visual line `line-prefix` instead of
  `wrap-prefix`, and breaks pass 3's logical-line assumptions (*read*,
  *inferred*).  Indirect buffers also split per-buffer state (overlays,
  `face-extra` caches, justify ring).  Window-start on the shared buffer
  avoids both.
- **Host = uniform floor-height lines, not one tall line per page.**  The
  position of any page is arithmetic; fine scroll granularity; honest
  scroll bar; no big atomic display element (the overlay approach's
  problem).
- **Footnotes stay inline in the body text** (`org-footnote-extra`); no
  footnote window or zone.  Page height accounting counts them as ordinary
  lines.  Footnote editing helpers: see `AGENTS.md`, "Footnote editing and
  consistency helpers".
- **Window chrome stays native** (the nested layout); page-level headers
  and footers are a separate matter (below).

## TODO (roughly in order of value)

1. **Page headers and footers.**  Real, per-page content (document title,
   page number, running heads, date, etc.), which scroll *with* their page,
   as in a word processor.  Distinct from the current pinned strips, which
   are viewer chrome.  Ideas, none tried: part of each page frame (the
   page window's `header-line-format` / `mode-line-format`, or a
   header/footer child frame per page frame); content from a configurable
   function of page number and document; margins from `page-metrics`
   (top/bottom).  The pinned strips can then go, or become a toolbar-like
   thing (though configuring Emacs' own tool bar may be better).
2. **WP-like point behaviour, as a `defcustom`.**  Observed: scrolling
   point out of the visible area makes it disappear (the cursor is not
   strictly on screen, unlike Emacs); the mode line's line number stays
   stable; scrolling back does **not** put the cursor back where it was.
   That is word-processor behaviour (scrolling does not move the cursor)
   but breaks the Emacs norm.  Wanted: a `defcustom` choosing `wp` or
   `emacs` (scrolling keeps point visible, as `scroll-up-command` does).
   The restore failure is *probably* ours: `rvt--place` calls
   `set-window-point` to the page start whenever a slot is reassigned, so
   the cursor position held in a recycled window is lost (*inferred*, not
   diagnosed).

   `wp` behaviour (decided):
   - Scrolling (wheel, scroll bar, `rvt-scroll-by-px`, page-up/down style
     scroll commands) never moves point and may leave it off-screen.
   - **Snap back:** when point is off-screen (its page or line outside the
     viewport), any *input or non-scroll motion command* — self-insert,
     deletion, arrow keys, `evil` motions (`h j k l`, `w`, `b`, ...),
     `C-n`/`C-p`/`C-f`/`C-b`, mouse clicks excluded (a click sets point
     where it lands) — first scrolls the viewport so point's line is
     visible, as a word processor does.  Open question: does the snapping
     command also execute its normal motion from the restored view (Word:
     the keystroke applies at the cursor, the view just jumps back), or
     is the first keystroke consumed?  Leaning: execute it; the jump only
     fixes the view.  Needs a classification of commands as scroll /
     non-scroll (likely `this-command` vs a defcustom list of scroll
     commands, plus `evil`'s scroll commands), checked in
     `pre-command-hook` (view must be restored before redisplay) rather
     than after.
   - Typing near the cursor keeps it on-screen as usual (scroll to keep the
     cursor line visible when an edit or motion pushes it off).

   **Chosen implementation for now: option B** — the buffer's point is the
   truth.  Whenever a page frame is mounted or remounted, set its window
   point to the buffer's point if point lies inside that page's range, else
   to the page start.  No slot is kept for the cursor.  Nothing about the
   focus model changes.

   **Alternatives, noted for when we get to focus routing (item 3):**
   - *A — pin a cursor slot:* the slot whose page holds point is exempt
     from recycling; when its page scrolls out of view the frame is hidden,
     not reassigned, so its window point (and selection) survive and it is
     reused when the page returns.  Costs a pool slot while hidden (3
     frames become 2 for display); an invisible frame probably cannot keep
     keyboard focus (*inferred*), so it only helps if input lives in a page
     frame.
   - *C — input stays in the placeholder window:* the placeholder (selected,
     hidden under the viewer) owns the real point; page frames are
     display-only.  The page window containing point gets its window point
     set to point and shows a cursor via `cursor-in-non-selected-windows`.
     Clicks in a page are intercepted and set the placeholder's point
     (`posn-point`).  Avoids focus routing between frames, keeps the
     minibuffer and mode line natural, and recycling can never disturb the
     real point.  Costs: click and region handling, and the placeholder
     redisplays hidden text to keep point visible.  Untested; the owner
     found it interesting.  Probably the best fit for item 3.
3. **Keyboard motion across pages and focus routing.**  Biggest remaining
   design piece.  Today typing goes to the selected (hidden) placeholder
   window while the cursor shows in a page frame; `next-line` at a page's
   last line makes that window scroll itself instead of crossing to the
   next page.  Needed: find point's page (binary search on `rvt--starts`)
   after each command, mount/select that page's frame, scroll the host to
   keep the cursor line visible (a page, about 1056 px at letter, is often
   taller than the window), restore the old window's start.  Includes mouse
   clicks, region/selection across pages, isearch, goto-line, mode line
   (the placeholder's shows the inactive face).  Decide the focus model
   first (input in a page frame, vs input in the placeholder with
   display-only pages — option C under item 2); it determines how much of
   this is needed.
4. **Startup / pagination cost.**  Lazy, idle, chunked pagination riding
   behind `face-extra-render-ahead`; size the host from an estimate
   (characters / average characters per page) and revise as pages are
   measured, preserving the scroll pixel offset.
5. **Real pagination:** pixel heights (AGENTS.md "Pass 4 height cache")
   instead of N visual lines and a fixed frame height; page breaks inside
   paragraphs; widow/orphan control; incremental repagination while typing
   (page boundaries move; recycling and the cursor's page must follow).
6. **Pixel-accurate page geometry** for the page frames: left/right margins
   as exact window fringes/margins from `page-metrics`, rather than through
   Olivetti's column rounding; decide whether Olivetti stays on in the
   document buffer while this is active (it resizes margins of every window
   on the buffer).
7. **Window narrower than the page / split windows / several documents:**
   fallback to the normal view (as in `AGENTS.md`, "Window narrower than the
   page"); behaviour with the placeholder split or the document shown twice;
   more than one paged buffer.
8. **`face-extra` with several windows on one buffer:** three page windows
   plus the placeholder redisplay the same buffer; check the per-window
   assumptions (`face-extra--window-selected`, `window-end` caps, the
   justify ring and visual-line caches, pass-3 flush timers) and cost.
   Possibly related to the slowdown seen with the vscroll test.
9. **Robustness:** frame deletion mid-session is handled (`rvt-stop` via
   `delete-frame-functions`); consider what happens on frame resize,
   monitor change, theme change, `text-scale-mode`, and Emacs builds other
   than pgtk (X11 child-frame behaviour differs).
10. Promote from `recycler-test.el` to a real package/module and normalise
    naming (`rvt-` is a throw-away prefix) once the above settle.
11. **Desktop colour:** now `rvt-desktop-color` nil = the background of
    Olivetti's `olivetti-fringe` face (falling back to `fringe`, `default`),
    read at start.  Not yet live-checked; confirm it is the colour the owner
    meant, and decide whether it should follow theme changes while running.
12. **Focus gets lost (OBSERVED, not diagnosed):** in several situations
    point is "not in any visible spot" and motion/editing does nothing until
    a window is clicked; turning `rvt-mode` off is one of them.  Likely
    candidates (all unverified): editing happens in the hidden placeholder
    window while pointer/input focus is on a child frame; deleting the
    focused child frame hands the focus to no window; making child frames
    visible takes input focus under pgtk.  Cheap things to try: select the
    placeholder and `select-frame-set-input-focus` its frame at the end of
    start and of stop; `no-accept-focus` on the viewer and page frames.
    Related to option C in item 2 (input stays in one real window).
13. **Typing freeze (OBSERVED once):** with Olivetti off, backspace froze
    Emacs until `C-g`.  Probable cause (inferred): pass 3 measured in the
    placeholder, which was full width, so stamps and wraps disagreed in
    the pages and the reflow looped.  `rvt--match-placeholder` now narrows
    the placeholder to the page's text width; recheck, and if it recurs use
    `M-x toggle-debug-on-quit` then `C-g` to get a backtrace.

## Status notes (latest session)

- Sheet = paper size × text-scale zoom (`rvt--zoom`); page height is
  pixel-based, lines per page is derived (`rvt--paginate`).  Margins are the
  page window's header-line (top) and mode-line (bottom, absorbing the
  leftover pixels and holding the page number).
- `window-text-pixel-size` adds the height of the screen line containing TO
  unless IGNORE-LINE-AT-END is passed; forgetting that made every page one
  line too short (bottom margin 40% of the page).
- Olivetti is turned off in the document while `rvt-mode` is on and
  restored on stop (`rvt--disable-olivetti`); the page windows get their
  own left/right window margins (whole columns, up to half a column of
  error each).  Not yet live-checked.

## Justification across pages (found and fixed; live-confirmed stable)

Justification is stamped by pass 3 from the geometry of the window that
`get-buffer-window` / `vertical-motion` pick: the selected frame's window.
Three separate things went wrong:

1. **Placeholder width.**  With Olivetti off the placeholder was the full
   width of the user's window.  `rvt--match-placeholder` now narrows its
   text area with fringes (pixel-exact; margins are whole columns) to the
   page window's, and `rvt--relayout` discards stamps made for the old
   width (fringe changes do not change a window's total size, so
   `horizontal-layout--window-size-change` never hears of them).
2. **One space of slack (measured, harness).**  A line justified to
   exactly fill the placeholder is too wide for a page window: the page
   pushes the trailing break space or the last word down and every later
   line shifts.  Unstamped text breaks identically in the placeholder and a
   page (0 of 40 lines differ); stamped, 36 of 40 differed.  Slack of 1, 2
   and 4 px did nothing, 8 px (one space) fixed it.  `rvt-placeholder-slack-px`
   nil = measure a space in the document (`rvt--measure-slack`).
3. **Selected window / frame sizes (inferred; fix confirmed live, the two
   changes were not tested separately).**  Every page recycle fires
   `face-extra--window-scroll`, which schedules a pass-3 flush that runs in
   whatever window is selected; clicking a page selects a page window.
   `rvt--in-placeholder` (around advice on `face-extra--dispatch-pass3` and
   `text-align--post-command-reflow`, `rvt-stamp-in-placeholder`) runs them
   with the placeholder selected.  Separately, pool frames were only sized
   when a page was first placed in them; an unplaced one was seen 16 px
   narrower (741 vs 757 px), so `rvt--paginate` now sizes all pool frames
   first.

Also: pagination does fewer whole-page measurements (`rvt--fit-page`
binary-searches the lines that fit; it used to drop one at a time),
`rvt--px` runs with `fontification-functions` off, and `rvt-diagnose`
(`C-u N M-x rvt-diagnose`) reports window sizes, the multi-window guard,
justified-line counts and placeholder-vs-page line breaks for a page.

Still open: the backspace freeze (not reproduced; typing happens in the
selected window, possibly a page), focus loss (item 12), the page-metrics /
Olivetti 6 px width difference (763 vs 757 in the owner's document).
A throw-away live harness (not in the repo) ran `emacs -Q` with a test Org
file and logged to `/tmp`; it could not reproduce the scroll problem.

### If the justification problem comes back (notes, not implemented)

- **Guard on frame size when a page is brought into view.**  The pool
  frames used to be sized only when a page was first placed in them, and one
  was seen 16 px narrower than the others (741 vs 757 px).  Pagination now
  sizes every pool frame first (`rvt--paginate`), but a cheap check in
  `rvt--place` / `rvt--set-margins` would make the invariant explicit: before
  showing a page in a slot, compare the frame's text size
  (`frame-text-width` / `frame-text-height`) with `rvt--width` and
  `(rvt--max-h)`, and call `set-frame-size` if they differ.  Two integer
  comparisons per placement; this also covers a frame that was resized by
  something else after pagination.
- **Margins instead of fringes in the placeholder, as a possible fix for the
  standing one-word-overflow bug (untested).**  The placeholder is narrowed
  with fringes, the pages use window margins.  Stamped lines that fill the
  zone exactly are too wide for a page window unless the placeholder is kept
  one space narrower (`rvt-placeholder-slack-px`); unstamped text breaks
  identically in both, so the difference is in the fit test of a full line
  (the mechanism is not identified; a guess is the trailing break space no
  longer hanging past the edge).  In a normal Olivetti window stamps and
  display happen in the same window and the quirk stays hidden.  If margins
  in the placeholder make slack 0 work, that points at the fringe/margin
  difference as the cause, and the same mismatch may explain the old "justify
  stops working when Olivetti is too narrow" bug and the "one-word overflow"
  entry in `AGENTS.md`.  Margins are whole columns, so a pixel-exact match
  needs the Olivetti refactor (or a pixel-precise fork of it) — test this
  then, together with leaving one space of room in `text-align--stamp`'s zone
  as the principled fix.
