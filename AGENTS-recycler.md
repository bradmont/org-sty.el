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
  **Off by default (`rvt-strips` nil); code kept.**  The page number is now
  "p.X/N" (a ✓ after N once complete) in the document buffer's mode line,
  *in place of the line number*: a buffer-local copy of `mode-line-position`
  with its `line-number-mode` element replaced by ours (fallback if no such
  element: appended to `mode-line-misc-info`).  `rvt-modeline-page`, default
  t; `rvt--update-modeline` is called from `rvt--update`,
  `force-mode-line-update` only when the text changes; `rvt--stop` kills the
  local copy (the line number comes back).  The nested viewer covers only the placeholder
  window's body, so its mode line stays visible; page windows use
  window-parameter mode lines and are unaffected.  Harness-checked
  (default mode line; text updates on scroll, local variable restored on
  stop); not run live in the user's Doom setup, where the mode line is
  rendered in the tab bar by `header-modeline` (the tab bar is redrawn on
  `force-mode-line-update`, read in `xdisp.c`, not tested).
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
   **Status:** the `defcustom` exists now, `rvt-scroll-style` (`emacs`
   default, `wp`), and affects the WHEEL only (keyboard scroll commands
   always move point, as before).  `emacs`: `rvt-wheel` calls
   `rvt--scroll-view` with KEEP-Y nil (point stays while in view, else the
   nearest row; harness-checked: point in view at every step, up and down;
   not run live).  `wp` is UNFINISHED and not the default: a phantom cursor
   shows at the very start of each page that scrolls into view, until the
   next command.  Seen live with and without evil.  Tried (no effect live,
   and not reproducible in the harness, which cannot see a drawn cursor):
   window cursor type nil before the first display (`rvt--make-page-frame`,
   `rvt--place`), parking the window point, forcing a redraw when the point
   page's cursor is turned on.  The cursor is at the page start, which is
   where `rvt--place` puts the window point; the cause is not found.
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
    **Owner (live): working for a while, looks good.**  Only the theme-change
    question remains.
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
    **Status: not seen recently (owner, live).**  The entry dates from the
    first prototype, before input was kept in the placeholder and re-selected
    after a click.  Watch only; check that point responds after toggling
    `rvt-mode` off.  Reopen if it recurs.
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

## Pagination cost and incremental pagination (implemented; not run live in the owner's session)

**Problem (measured in the owner's profile, 101-page document).**  `rvt-refresh`
repaginated the whole document, synchronously, 0.5 s after every edit:
about 22 s, 83 % of the samples (`window-text-pixel-size` about 62 %,
`vertical-motion` about 19 %, GC about 8 %).  That was the "freeze after
backspace": not a hang, a full repagination per pause in typing.

**Step 1 -- narrowed layout (`rvt-narrow-measure`, default t).**
`vertical-motion` and `window-text-pixel-size` begin their layout at the
start of the logical line, so a row deep in a long paragraph costs the whole
paragraph above it, and a page is quadratic in the rows of its paragraphs.
`rvt--call-narrowed` narrows the buffer to start at the row (technique of
`test/narrow-vm-probe.el`, including the `line-prefix`/`wrap-prefix` swap on
a continuation row); `rvt--next-line` and `rvt--px` use it through
`rvt--measure`, which repeats every `rvt-narrow-sample`th (25) call without
narrowing and lets the plain result win on a difference
(`rvt--narrow-calls/-checks/-diffs`, shown by `rvt-report`).
Measured in a throw-away harness (`emacs -Q`, letter pages, 71 pages of
14-sentence paragraphs, narrowing on in all runs except the plain one):
full pagination 213 s plain vs 36 s narrowed (about 6x), identical page
starts, heights and line counts; 0 differences in 16,291 sampled calls (and
0 in 9,728 in a run with 23 pages of short paragraphs, where there is no
speed-up to speak of: 2 s either way).  Later full paginations in the same
session took 19 s (the 36 s included the first fontification).  Not
measured: the owner's own document, with `narrow-measure-probe` loaded
(`nmp--around-measure` passes through when `nmp--row-starts` is unbound, as
it is here).

**Steps 2-3 -- exact prefix, estimated or stale tail, background reflow.**
- `rvt--valid` leading entries of `rvt--starts` are exact; the last is the
  frontier (its page is not fitted yet).  The four page vectors always have
  the same length; entries after the frontier are the tail.
- Tail = estimates from the average page length (`rvt--extend-estimates`,
  starts moved back to a logical line start), regenerated whenever the
  frontier moves; or, after an edit in a fully paginated document
  (`rvt--tail-exact`), the old exact starts shifted by the edit.
- `rvt--after-change` shifts the tail, moves the frontier back to the page
  holding the edit (the page before, if the edit is within
  `rvt--backflow-chars` of its start), and asks for `p + 2 +
  rvt-lookahead-pages` exact starts.  Idle `rvt-repaginate-delay` (1 s) later `rvt--work` fits one
  page, updates the host and frames, and reschedules itself (idle 0.05 s)
  while `rvt--wanted` says there is more, stopping when input is pending.
- **Rejoin:** if a fitted page ends exactly at a shifted old start, beyond
  everything edited (`rvt--dirty-hi`), every later page is as it was: the
  old tail (starts, heights, counts) is spliced back and the pagination is
  complete.  This is the common case (an edit that does not change a wrap).
  An edit that adds or removes a row changes every later page start (a
  ripple); the work then stops at the lookahead and the tail stays stale.
- The viewport is chased only when it is within the lookahead of the
  frontier (`rvt--vis-hi`, set by `rvt--update`, which also schedules the
  work).  Further away, page starts are approximate; the footer reads
  "Page X of N", with " ✓" added once the pagination is complete (the
  count is exact).  (It used to read "~N" while unfinished; changed
  because an estimate is the normal case.)
- `rvt-lookahead-pages`: 5 by default; 0 = only what is in view or edited
  (battery); t = the whole document in the background (mains).
  `rvt-initial-pages` (8) pages are fitted synchronously at start.
  `M-x rvt-refresh` is now the manual, blocking, exact repagination.
- Harness results (same documents): after an edit the exact prefix always
  equalled a from-scratch pagination (A..F: a 3-character insert, an insert
  at a page start, deletes, a 600-character insert, a new paragraph,
  L = 0, 5, t); a no-ripple edit rejoined after 3 steps (page 5 start);
  ripple edits stopped at the lookahead (7-8 steps for L = 5, 3 for L = 0),
  and with L = t the whole document (65 steps) ended equal to the reference.
  Not tested: GUI behaviour in the owner's session (scrolling into the
  stale tail, host rebuild while scrolled, typing in a page window).
- Known gaps: a stale tail after a ripple edit stays stale until the
  viewport is near the frontier or `rvt-refresh`; estimated pages can show a
  few lines too many or too few in their (fixed-height) sheet; the page count
  in the host changes as estimates are replaced (the scroll position is
  restored by pixels).

**Step 4 (not started): wrap-event prediction.**  A keystroke that
face-extra predicts will not change any wrap (`face-extra--predict-wrap`)
cannot move a page end, so even the one-page fit could be skipped.  No hook
point has been looked at yet.

## Start at point; full pass on start (implemented; harness-checked only)

- `rvt--start` remembers point (`rvt--start-pos`), paginates exactly up to
  the page holding it (`rvt--paginate-to`, blocking, with a message), scrolls
  the viewer to that page and sets that page window's point there
  (`rvt--show-point`).  Harness (23 pages, point at 60 %): page 14 shown,
  window point and buffer point both at the original position.
- `rvt-paginate-all-on-start` (default t): a full background pass after
  start, one page per idle tick (`rvt--full-pass`, overrides
  `rvt-lookahead-pages`, cleared when the pagination is complete), so the
  estimated page count ("~N", reported 8-10 % high; cause not examined, a
  guess is that the first pages, with the title and headings, hold fewer
  characters than the average) becomes exact.  nil for a battery.

## Keyboard movement across pages (SKETCH, nothing implemented)

Facts from the code: point is the doc buffer's point; the selected window
is normally the placeholder (laid over by the viewer, same text width as a
page window), page windows show the same buffer with their own window
point; nothing but the wheel is bound (`rvt--make-doc-map`).  Since the
document is one buffer, a motion command that only moves point already
"flows across pages" as a position; what is missing is the view following
point, and the commands that use the window's size.

1. *Follow point* (the core): a buffer-local `post-command-hook` function
   `rvt--follow`.  Page p = `rvt--page-at` point (if p is past the frontier,
   `rvt--paginate-to` point first, blocking, as at start).  If p is not in
   the viewport, or the cursor row is outside it, scroll the host by the
   least amount (or snap to the page top, a user choice).  Then
   `rvt--update`, and `set-window-point` of the slot showing p to point so
   that page window draws the cursor (`cursor-in-non-selected-windows`
   buffer-locally `box` to draw it solid), and the other slots back to their
   page start.  Cursor row y: `pos-visible-in-window-p` with PARTIALLY t on
   the page window gives (X Y) in pixels, so host y = top of page p + margin
   + Y.  Cost per command: a binary search and one position query; skip when
   point is still in the same row.
2. *Row motion* (`next-line`, `previous-line`, evil `j k gj gk`, arrows):
   works as is, since they use `vertical-motion` in the selected (placeholder)
   window whose text width matches a page's (checked: same line ends).  The
   goal column carries across a page boundary.  Risk: the hidden placeholder
   scrolls itself at its own edge (`scroll-margin`, `scroll-conservatively`);
   harmless but it redisplays text; keep both 0/high in the placeholder.
3. *Screen scrolling* (`PgUp`/`PgDn`, `C-v`/`M-v`, evil `C-f C-b C-d C-u`):
   these scroll by the selected window's height, which is meaningless here
   (the placeholder is not what is seen).  Decision (owner): they move by
   the SCREEN (the viewer's body height), not by a page, as in other
   document viewers: when less than a page is on screen a page-sized step
   would skip text.  Remap them (`[remap scroll-up-command]`,
   `[remap scroll-down-command]`, `[remap evil-scroll-page-down]` ...) in
   `rvt--make-doc-map` to scroll the host by the viewer body height less a
   context overlap (`next-screen-context-lines` in pixels), and `C-d`/`C-u`
   by half of it.  Point moves with the view, to the row at the same
   viewer y as before (y -> page by the pitch; y in a gap between sheets
   goes to the nearest page edge; y within the page -> position with
   `posn-at-x-y` on the page window after `rvt--update`, which may need a
   `redisplay`: to be tried).  Line scrolling and `zt zz zb`/`recenter`
   (`C-e`, `C-y`) scroll the host and then move point into view.
4. *`#G` goes to page number #* (owner decision, like DocView): remap
   `evil-goto-line` and `evil-goto-first-line` (`G`, `gg`) with a count to
   `rvt-goto-page`: point at the start of page N (clamped to the last page);
   without a count `gg` and `G` still go to the start and the end of the
   document.  Page N's start is exact once `rvt--valid` > N-1, so the
   command advances the pagination (blocking, with the message) until then,
   or is instant when the background pass has finished.  `goto-line`
   (`M-g g`) stays a line command.  Plain `M-x rvt-goto-page` too.
   *Other jumps* (`C-s`, `consult`, `imenu`, org-goto, mouse
   click): point lands anywhere.  `rvt--follow` handles it, but the target
   page may be far past the exact frontier: exact pagination up to it costs
   about 0.2-0.5 s per page here (a 100-page document: tens of seconds).
   Decision needed: (a) block up to the target, with progress, (b) show an
   approximate page anchored at the row containing point (footer "~"), let
   the background pass correct it and re-follow when it does (recommended
   with `rvt-paginate-all-on-start`, where only the first minutes need it),
   or (c) refuse until exact.  A point inside the exact range is free.
5. *After pagination changes* (`rvt--work`, edits, the background pass):
   call `rvt--follow` again, because page starts shift and the cursor row may
   move to the next page (typing at a page end).
6. *Selection*: clicking a page window selects it and keys then go through
   that window (scroll commands scroll the page window, wrong).  Simplest:
   a mouse-1 binding that sets point from the click and re-selects the
   placeholder, so there is one input window.  Not examined: focus of child
   frames on pgtk (TODO 12 in this file).
7. *Other callers of window geometry*: `isearch` (`isearch-update-post-hook`),
   `occur`, `pos-visible-in-window-p` users, `evil-scroll-*`,
   `evil-window-top/middle/bottom` (`H M L`), `recenter-top-bottom`: each
   either runs `rvt--follow` through the command hook or needs a remap;
   test list: arrows, `j k`, `gj gk`, `C-f C-b`, `C-d C-u`, `H M L`, `zt zz zb`,
   `10G`, `gg`, `G`, `/` search, PgUp/PgDn, click, undo (moves point).
Suggested order: 1 (+5), then 3, then 4(b), then 6; 2 needs only a check.

### Cursor in the page windows (fixed; screenshot-checked in the harness)

After start, point was right but no cursor showed until a click.  Cause:
the selected window is the placeholder, so a page window is a non-selected
window, and Doom sets `cursor-in-non-selected-windows` to nil globally
(`doom-start.el`).  `rvt--sync-cursor` (end of `rvt--update`) sets it
buffer-locally to the buffer's `cursor-type` (restored by `rvt--stop`), and
gives every page window but the one holding point a window cursor type of
nil.  Harness (exported frame PNGs, compared byte for byte): with the
global value nil no cursor is drawn; with `t` a hollow box; with `box` a
solid one; a window cursor type of nil hides the cursor even when the
buffer allows it, but a window type of `box` does not show one when the
buffer value is nil (so the buffer value must be set).  Not checked live:
evil state changes (bar in insert state) following `cursor-type`; it is
copied on every update, so it should.

## Following point and keyboard movement (implemented; harness-checked, not run live)

The sketch above is now code (section "Following point, and keyboard
movement across pages" in `recycler-test.el`).  What there is:

- `rvt--follow` (buffer-local `post-command-hook`): if point or the text
  changed since the last call (so a wheel scroll is not undone), make the
  page holding point exact when that is cheap (at most
  `rvt--follow-block-pages` estimated pages past the exact ones, blocking),
  else ask the background work for it (`rvt--need-pos`; the work follows
  point again when it gets there, and the page shown meanwhile is the
  estimated one); while editing it never paginates (the idle work does).
  Then `rvt--reveal`: if the page is not in a page window, scroll to its
  top; then scroll the least amount that puts the cursor row between
  `rvt-follow-margin-px` (56) of the viewer's edges.  Cursor y comes from
  `pos-visible-in-window-p` on the page window (checked: Y counts from the
  window top, header line included; the window is 1 px inside its frame;
  a freshly placed page answers without a redisplay).
- Screen scrolling (remapped in `rvt--make-doc-map`): `scroll-up/down-command`
  (PgDn/PgUp, `C-v`/`M-v`), evil `C-f`/`C-b` by a screen = viewer height less
  `next-screen-context-lines` rows; `C-d`/`C-u` half of that; `C-e`/`C-y` by
  rows; `zt zz zb` and `recenter-top-bottom`.  Point moves to the row at the
  same screen height (`posn-at-x-y` on the page window, same coordinates as
  `pos-visible-in-window-p`); at the ends it goes to the end and then
  signals.  The row must fit between the margins or the follow scrolls
  again (found in the harness).
- `rvt-goto-page` and advice on `evil-goto-line`/`evil-goto-first-line`:
  with a count, go to the start of that page (clamped), paginating up to it
  first (blocking, with a message).  Without a count the originals run.
  `M-g g` is untouched.
- Mouse: `down-mouse-1` in a page window sets point there and moves the
  keyboard back to the placeholder (a selected page window would scroll
  itself); the up event is swallowed.  Drag selection in page windows is
  lost; elsewhere it is `mouse-drag-region`.  Focus handling on pgtk is
  `select-frame-set-input-focus`; not checked live.
- Harness (23 pages, partial pagination to start): `C-n` across a page
  boundary, `C-u 10 C-n` x 12, PgDn/PgUp/`C-v`/`M-v` (about one screen less
  the context, 873 and 812 px for 911/850 px viewers), `C-l`, goto page 15,
  999 (clamped to 23) and 2, a jump to the end with a partial pagination
  (15 background steps, then the cursor row moves from the estimated
  position to the exact one), typing, a synthetic click, and a stub
  `evil-goto-line`: no errors and the cursor row always inside the viewer.
- Not done: `H M L`, `gj`-style commands were not tried, drag selection,
  operators over a screen scroll, a page-number prompt UI, evil's own
  `evil-scroll-*` counts.  Real evil/Doom behaviour is untested here (the
  harness is `emacs -Q`): check that the remaps win over evil's maps and
  that `#G` reaches the advice.

### Anchored page, settle pass, per-tick follow (implemented; harness-checked, not run live)

Added after the owner's first live test ("`G` or `#G` late in the buffer
seem to miss while pagination hasn't finished; settled after a little
run time").  *Inferred, not confirmed live*: the estimated page starts
(measured 8-10% high on long documents) do not contain the cursor's row, so
the cursor is not in any page window until the exact pages arrive
(`rvt--need-pos` chases from the frontier, one page per tick: tens of
seconds on 100 pages).

- **Anchored page** (`rvt--anchor`, `rvt--anchor-here`).  When the cursor
  row is not visible in its estimated page window (`rvt--cursor-unseen`),
  an estimated start is inserted among the estimates at the row start three
  rows above point (`vertical-motion -3` in the first pool window), the
  estimates within avg/2 of it dropped (`rvt--extend-estimates`), and the
  pages re-synced.  The cursor row is then visible at once; the real page
  boundaries still arrive from the background.  It is cleared once the
  frontier passes it.  Not used when `rvt--tail-exact` (an exact old tail
  that is edited: a bogus entry would survive the rejoin test as a page).
  Harness (long doc, 3 initial pages): after `G` and after a jump to the
  middle the cursor row was visible immediately.
- **Per-tick follow.**  While `rvt--anchor` and `rvt--need-pos` are set,
  `rvt--work` follows point again each tick (the anchor's page index
  moves by one now and then as the estimates are regenerated).  Wheel
  scrolling (`rvt-scroll-by-px`) clears `rvt--need-pos`, so the work does
  not drag the view back to point.
- **Settle pass** (`rvt-settle-delay`, default 10.0 s idle, nil = never).
  When pagination is incomplete and nothing more is wanted,
  `rvt--arm-settle` arms an idle timer; it sets `rvt--full-pass` so the
  whole document is paginated in the background, and typing cancels it
  (`rvt--after-change`).  The default is a proposal, not agreed; on battery
  set it to nil.  Observed in the harness once (full-pass became t after
  idle).
- **`#G`** blocks (`rvt-goto-page` paginates until `rvt--valid` reaches the
  page), so a miss there would not come from estimates.  Unexplained; check
  `(list rvt--valid (length rvt--starts))` when it happens.

### Edits early in the buffer (the ripple)

An edit that does not change a wrap is handled: the tail is shifted by the
character delta and rejoined (`rvt--tail-exact`).  An edit that adds or
removes a row shifts every later page start by a row; the exact repair is a
refit from the edit to the end, which in the background happens only through
`rvt-lookahead-pages` `t`, the settle pass, or the viewport chase.  Not
started: (a) wrap-event prediction from face-extra (step 4: skip the one-page
fit when no wrap changes); (b) an analytic one-row shift of the tail (needs
the per-row height of the row that appeared or vanished).

### Mouse drag selection (owner's observation, not worked on)

Drag selection works, but the region is not highlighted in a page until the
mouse is released, and a drag across pages fails.

### Open observation: narrowed layout differing from plain

Seen once on the long document (`rvt: narrowed layout differs at 6313:
narrowed 1, plain 19`): a narrowed `window-text-pixel-size` returned height
1.  The plain result wins on sampled calls, so that pagination was correct;
an unsampled call could be wrong.  Not reproduced on the short document
(`rvt-narrow-sample` 1, 4,205 calls, 0 diffs, with the pool windows' points
at various places, so not window-point).  Cause unknown.

### Prefetched pages (implemented; harness-checked, not run live)

`rvt-prefetch-pages` (default 1) keeps that many pages on each side of the
viewport in frames placed outside the viewer, and `rvt-pool-size` is now 5
(was 3: the visible pages need at most `ceil(viewer height / pitch) + 1`,
2 in the harness, so there was one spare frame and nothing used it).
`rvt--update` releases only pages outside the prefetch range; visible pages
get their own slot, else a free one, else the slot of the farthest
prefetched page; prefetched pages, nearest first, get free slots only.

- **Reason (the owner's report):** during a fast scroll a page seemed to
  change content after it entered the screen.  Recycling a frame is
  `set-window-start` followed by a redisplay, so the frame shows its
  previous content until that redisplay (*measured*: right after
  `rvt--place` the window's `window-end` is still the old page's; it is
  right after the next `redisplay`).  Prefetch draws the page before it
  scrolls in.
- **Checked in the harness (pgtk, `emacs -Q`):** a page frame placed fully
  outside the viewer (up to 600 px beyond its edge) is still redisplayed on
  the next redisplay (`window-end` follows the new page) and stays visible.
  Scroll test (viewer 833 px, pitch 1080, 23 pages; scrolled by 60 px x 90,
  300 x 18, 900 x 6; a step counts if a viewport page's frame did not yet
  hold its page right after the update): prefetch 0: 4/90, 5/18, 5/6 steps;
  prefetch 1 and 2: 0 in all.  This measures frame state, not what was seen
  on screen.
- **Not checked:** that a clipped frame does not paint over anything outside
  the viewer (page frames are children of the viewer, so they should be
  clipped at its edge; a screenshot could not show it: `x-export-frames`
  leaves child frames out); behaviour in the owner's session; cost of the
  extra redisplayed frames while typing.  A scroll faster than one page per
  redisplay still outruns the prefetch.
- **Not addressed:** the second possible cause of the symptom, an estimated
  page start being refined while scrolling (an on-screen page's
  window-start is reset when the viewport chase makes starts exact).  If
  the text still shifts with prefetch on, it is that.  An existing session
  needs `rvt-mode` off and on after changing `rvt-pool-size`.

### Deferred: performance (owner's decision: after the module is functionally stable)

Not to be worked on yet.  Things to measure then: the cost of the extra
redisplayed prefetch frames (`rvt-prefetch-pages`, `rvt-pool-size`) while
typing and scrolling, the pagination cost (narrowing, background work, the
settle pass), and the battery effect of the idle timers.  The pagination
estimates are expected to be replaced by real row heights from the planned
pass-4 height cache, so no effort goes into the temporary estimation code.

### Observed after prefetch (owner, live)

Feels better.  An occasional shift is still seen on a rendered page, now
about one line at a time (before: a large paragraph replaced by a series of
short lines).  *Inferred, not checked:* a page start being refined from an
estimate to the exact value moves the page's first row by a row or so.  It
should go away with exact row heights.

## Pass 4 and measured row heights (DESIGN NOTE; harness-checked, nothing implemented)

Context: the pass-4 design in `AGENTS.md` ("Pass 4 — height cache
architecture") derives a line's height from text properties,
`n_visual × max(spacer_px, char_height_px)`.  The owner rejects that as the
height source: paragraphs can have variable row heights (long inline
footnotes, rare but real).  Also wanted: start pass 4 on a 0 s idle timer
instead of the documented 3 s.  Both are recorded here because `AGENTS.md`
is not edited by the agent; its "Height source" and "Idle-timer ordering"
sections need the owner's edit.

### `window-lines-pixel-dimensions` (Emacs 30.2, `window.c:2148`)

*Read from the source and measured in a harness (`emacs -Q`, pgtk), page
windows of the recycler:*

- Signature `(window-lines-pixel-dimensions &optional WINDOW FIRST LAST BODY
  INVERSE LEFT)`.  Returns one `(ROW-WIDTH . BOTTOM-Y)` per row; Y is the
  bottom edge, cumulative from the top of the window (from the top of the
  text area with BODY non-nil), so a row's height is the difference of
  consecutive Y values.  It returns nil in batch mode, and when the window's
  glyph matrix is not current (`window_end_valid`, `window_outdated`,
  `clip_changed`, `windows_or_buffers_changed`): after an edit, while busy,
  or when the frame is not being redisplayed.  Callable after a completed
  `(redisplay)` and from a 0 s idle timer.
- **Strict `<` in the C loop** (`row->y + row->height < max_y`): a row that
  ends exactly at the bottom of the text area is dropped.  Our pages are
  fitted exactly, so the last row is always missing (44 rows for a 45-row
  page).  Fill it in as body height minus the last Y, or take the page end
  from `window-end`.
- **Row start positions** (the result has none): `posn-at-x-y` at the middle
  of each row, with the header-line height added to y.  The 44 rows of a page
  agreed with a `vertical-motion` walk (no layout work).
- **Page end:** `window-end` (no UPDATE) after the redisplay equalled the
  exact next page start on 23 of 23 pages, both in a document with uniform
  19 px rows and in one with variable rows (43, 34 and 19 px).  Row heights
  include `line-prefix` spacers and display-property heights, so variable
  heights come for free.
- **Partial last row:** the path for a partly visible last row
  (`pos-visible-in-window-p` returning more than two elements, then the page
  ends at that row's start) is **not tested**: fitted pages never had one.
  It matters for a measuring frame and for estimated pages.
- **Cost:** about 40-56 ms per page for placing the page and a whole-frame
  redisplay, read included (not isolated).  The narrowed fit: about 87 ms per
  page on short paragraphs, about 500 ms on long ones.  Not measured: the
  cost of the read during typing.
- It measures what is displayed: justify stamps and prefixes are included,
  natural widths cannot be had from it; visible rows only.

### Frames must be visible

*Measured:* a frame placed fully outside the viewer but visible (clipped by
its parent) is still redisplayed and the function returns its rows; after
`make-frame-invisible` it returns nil and `window-end` stays stale; after
`make-frame-visible` it works again.  So a measuring frame is "visible but
clipped away", like the prefetch frames; it cannot be a hidden frame.  When
the viewer or main frame is not visible (document in another tab, minimized
frame) it stops working, so the narrowed fitter stays as a fallback.
Untested: `(window-end w t)` returned a value on an invisible frame (it
computes a layout without a redisplay); not compared with the exact page
ends, so it is not known to be a usable shortcut.  Any code that releases or
resizes the probe frame (`rvt--update`, `rvt--on-window-change`) interferes;
the harness had to detach those hooks.

### Proposed uses (not started)

1. **Row records for displayed pages.**  A 0 s idle callback after a
   redisplay reads the rows of the pool windows (visible and prefetched
   pages), stores `(start, height)` per row, and compares the page end with
   the recorded next start.  A wrong (estimated) start then corrects itself
   when the page is displayed; probably the cause of the remaining
   one-line shifts.
2. **A measuring frame for background pagination:** a visible-but-clipped
   frame whose text area is `rvt--page-px` tall; per frontier page: place,
   redisplay, read `window-end` (and the partial-row check), repeat from an
   idle timer.  Could replace `rvt--fit-page`: no extra layout calls,
   heights as drawn, redisplay's fontification and pass 3 are paid anyway.
   Open: fixed geometry (today the pages absorb leftover pixels in the
   mode-line, which varies per page; a measuring window needs a constant
   text area and then the partial-row rule), typing-time cost of the 0 s
   timer, and the two-fitter fallback above.
3. Off-screen text that was never measured keeps an estimate; there is no
   free source for it.

The owner stopped here for now.

## `pagination`: structure and build plan (DESIGN; owner-agreed direction, nothing implemented)

Decisions (owner, this session):
- Pass 4 (pagination) belongs with face-extra as a separate module,
  `pagination.el`, independent of the dispatcher (it runs from an
  idle-0 callback, not per span).  It is not a face property; it is a
  consumer of properties and of measured rows.
- **Scope of the first build: one page style per document.**  Columns
  (areas) and mixed geometry (styles per section, `#+PAGE_STYLE:` and a
  heading property) and widow/orphan/keep-with-next hints are "someday";
  the structure below only has to leave room for them.
- The recycler view is the page display.  The overlay page-break model
  (`pagebreak-test.el`, `page-layout.el` on the `text-align` branch) is
  abandoned; nothing needs to account for it.
- Face-extra-pages registers its hints as ordinary synthetic properties
  (`face-extra-define-property`, `:mode` its own minor mode, pass 1: they
  only stamp a text property) and consumes the stamps in pass 4.  No new
  machinery in the dispatcher.  Initial set (my reading of "break-before
  makes sense on a level-1 heading"; confirm): `break-before`,
  `break-after` (value `page`).  Later: `break-inside`, `keep-with-next`,
  `orphans`, `widows`, `page` (style name).

### Forced breaks: `^L`

- Norm (*measured in Emacs 30.2*): `forward-page` stops just after the
  `^L`, and `narrow-to-page` on `one ^L two ^L three` gives exactly
  `two\n`.  The delimiter line is a separator belonging to neither page;
  printers treat a form feed as "advance to the next sheet".  (An earlier
  note here said "begins the next page, as Emacs does"; that was wrong.)
- Rule adopted: **`^L` ends its page, like a newline ends a line.**  The next
  page starts right after the `^L`, and after the newline that follows it if
  the `^L` is alone on its line.  The delimiter line is hidden and costs no
  row; it never shows at the top of the next page.
- The paginator finds it by scanning the buffer with `page-delimiter`
  (default `^\f`), never by reading properties.  Fontification only
  decorates it (hide, or a faint rule in a non-paged view).  Reason
  (*checked in batch*): Org gives a `^L` no face; it parses as its own
  paragraph when blank lines surround it and merges into the previous
  paragraph when adjacent; so recommend blank lines around it.

### Break events

Pagination reads an ordered list of break events from the text, scanned
forward from the page start only as far as the page can reach (no
document-wide index):

| kind | position where the next page starts |
|---|---|
| `forced` (`^L`) | after the delimiter line |
| `before` (hint `break-before`) | the start of the element carrying it |
| `after` (hint `break-after`) | the end of the element |
| later: `style` (`#+PAGE_STYLE:`), `column` | -- |

A break source is a function `(fn BEG LIMIT)` returning the first event in
[BEG, LIMIT) or nil, registered in `pagination-break-sources`; the
`^L` source is generic, the hint source reads the stamped property, Org
sources (keywords, heading properties) live in a backend section like
`body-face`'s.  Hints depend on fontification; the `^L` source does not.
Open: a stamped hint that appears later (region fontified after the page
was fitted) must invalidate the page; not designed.

### Page table (owned by the document buffer)

Per page: `start`, `end` (= next start), `style` (a symbol, one constant
default for now), `areas` (list of `(x width height)`, one area for now),
row heights/count, `exact` flag.  Data lives in parallel vectors as in the
recycler (`rvt--starts/heights/line-counts/line-sums`), plus a **prefix-sum
vector of page tops** so that page position is a lookup, not `p × pitch`.
Proposed API (prefix `pagination-`): `-count`, `-start p`, `-end p`,
`-page-at pos`, `-top p`, `-style p`, `-areas p`, `-exact-p p`,
`pagination-changed-hook` (argument: first changed page).  Edits
shift the tail, move the frontier back, and rejoin as today
(`rvt--after-change`); the estimates in the tail stay a temporary measure.
The pagination state moves out of `rvt-` into the table; the recycler
keeps the viewer, frames, prefetch, input, follow and chase logic.

### Width and the layout window

Today pass 3 measures in the placeholder window
(`rvt--in-placeholder`, `rvt--match-placeholder`), whose text width is made
equal to a page's.  With several widths one placeholder cannot do it.
Seed (not designed): one hidden "layout window" per distinct text width;
pass-3 entry points select the window for the style of the position being
processed; typing selects the one for point's style; jit-lock chunks that
straddle a style change are split at it (a style change falls on a block
boundary, so it is clean).  Open (inferred, not tested): whether
`get-buffer-window` with several windows on one buffer picks the selected
one on every measurement path.  Hedge for now: pass-3 window selection goes
through one function, `pagination-layout-window POS`, returning the
placeholder.

### Hedges in the first build (cheap now, expensive to retrofit)

1. Page records carry a style and an areas list, constants for now.
2. Page position by prefix sums (`-top`), not `p × pitch`.
3. Pass-3 window choice through `layout-window POS`.
4. Break events behind the source registry; a single-area page.

### Build order

1. Page table and API in `pagination.el`; the recycler reads and
   writes through it; uniform style, prefix-sum tops.  Behaviour unchanged.
2. Idle-0 driver and row records for displayed pages: read the rows of the
   pool windows after a redisplay (`window-lines-pixel-dimensions`,
   `posn-at-x-y`, `window-end`; see the measured-row-heights note), verify
   each page's end against the next start, correct it.  Expected to remove
   the remaining one-line shifts.
3. `^L` as a break event in the existing narrowed fitter (`page-delimiter`,
   hidden delimiter line).
4. Register `break-before` / `break-after`; the fitter honours them.
5. Measuring frame as the fitter (visible but clipped away), narrowed
   fitter kept as fallback (hidden viewer or frame).
6. `layout-window POS` hook made real once a second width exists.

Someday: page styles and variable pitch, columns (areas filled in sequence;
a column is a window and column 2 starts at column 1's `window-end`),
widows/orphans/keep-with-next, per-width layout windows.

### Risks and unknowns (from the measured-rows note and this design)

Partial-last-row path untested; typing-time cost of an idle-0 read not
measured; the measuring window needs constant geometry (pages absorb
leftover pixels in the mode-line today); hint invalidation; per-width
measurement windows; the `AGENTS.md` pass-4 sections (height source, 3 s
delay) and the `ARCHITECTURE.org` §2.6 stub need the owner's edit.

## Implementation plan for `pagination` (PLAN; not approved yet, nothing implemented)

Based on a read of `recycler-test.el` (2,399 lines): the pagination state is
`rvt--starts` (64 uses), `rvt--valid` (29), `rvt--complete` (24),
`rvt--tail-exact`, `rvt--dirty-hi`, `rvt--heights`, `rvt--line-counts`,
`rvt--line-sums`, and the pitch arithmetic (`rvt--pitch` 9 uses,
`rvt--k` 11).  Scheduling and view state (`rvt--edit-target`, `rvt--anchor`,
`rvt--need-pos`, `rvt--full-pass`, `rvt--vis-hi`) stays in the recycler.
There are no tests for the recycler; the equivalence checks so far were
throw-away harness runs in `/tmp`.

### Step 1: page table (behaviour-preserving)

**Goal:** pagination state and its pure operations move to
`pagination.el` behind an API; the recycler uses only the API; no
visible change.  **Non-goals:** measuring, fitting, timers, break events,
hints (later steps).  The fit (`rvt--fit-page`, `rvt--advance`) stays in the
recycler, writing through the table, so the measurement code is not
entangled until step 5.

**Data:** a `cl-defstruct` table (parallel vectors, as today): `starts`,
`heights`, `rows` (line counts), `row-sums`, `valid`, `complete`,
`tail-exact`, `dirty-hi`, `buffer`; plus `tops` (prefix sums, rebuilt when
the count changes), `pitch` (uniform now) and constant `style`/`areas`
slots.  The recycler holds it in `rvt--table` (global, like `rvt--doc`); it is
also stored buffer-locally in the document (`pagination--table`) so
other consumers can find it.

**API (prefix `pagination-`):**
reads `-count`, `-start`, `-end`, `-page-at POS`, `-top P`,
`-page-at-top Y` (binary search on tops), `-height`, `-rows`, `-valid`,
`-complete-p`, `-exact-p P`, `-style`, `-areas`; writes `-reset`,
`-install` (today's `rvt--install`, moved verbatim), `-extend-estimates`
(today's, taking the anchor as an argument; snapping to a logical line start
through the table's buffer), `-shift` (today's `rvt--shift` loop and the
`valid`/`complete`/`tail-exact`/`dirty-hi` updates of `rvt--after-change`,
returning the edit's page so the recycler can set `rvt--edit-target`),
`-finish` and `-rejoin` (the two "complete" branches of `rvt--advance`);
hook `pagination-changed-hook` (argument: first changed page).

**Sub-steps and checkpoints:**
1. *Golden data, before touching anything.*  With the existing harness
   (short doc and `RVT_LONG`), write to `/tmp` the starts, heights, rows and
   row-sums after full pagination, and after the edit scripts used before
   (3-character insert, insert at a page start, deletes, 600-character
   insert, new paragraph, with lookahead 0, 5 and t), plus samples of
   `rvt--page-at`.  Checkpoint: the file exists and is reproducible (two
   runs identical).
2. *Module and unit tests.*  `pagination.el` and
   `test/test-pagination.el` (ERT, batch, no frames: the table needs
   only a buffer); add the suite to `test/run-tests.sh`.  Tests: install and
   rejoin index arithmetic, shift (edit before, inside, after a start),
   `-page-at` at the boundaries, `-top`/`-page-at-top` inverse, estimates
   snapped to line starts, backflow.  Checkpoint: suite green; byte-compile
   clean.
3. *Migrate the reads* mechanically (`(aref rvt--starts i)`,
   `(length rvt--starts)`, `rvt--page-at`, vector reads of heights and
   counts), file region by region, compiling after each region.
   Checkpoint: clean compile; harness smoke run (the follow-point script)
   passes.
4. *Migrate the writes* (`rvt--reset-pagination`, `rvt--install`,
   `rvt--extend-estimates`, `rvt--advance`'s completion branches,
   `rvt--shift`, `rvt--after-change`) to the table operations, deleting the
   old copies.  Checkpoint: golden data identical.
5. *Tops.*  Replace `(* page (rvt--pitch))` and the floor division in
   `rvt--update` (lo/hi, footer page number) with `-top`/`-page-at-top`.
   The host is still built with `k` lines per page (variable pitch needs a
   per-page host build, "someday").  Checkpoint: golden data identical,
   harness scroll test identical (the prefetch metric, the placement lists).
6. *Notes* (`AGENTS-recycler.md`); commit only when asked.

**Acceptance:** the golden data are byte-identical; ERT green; harness
scenarios (start at point, goto page, follow, typing, prefetch) behave as
before; no new byte-compile warnings; no `rvt--starts` etc. left in
`recycler-test.el`.  **Risk:** `rvt--install`'s index arithmetic and the
`rvt--after-change` tail logic are subtle; they are moved verbatim and
covered by the golden edit scripts.  **Size:** about 300 lines of module,
150 of tests, 64+ edit sites.

### Step 2: idle-0 driver and row records (new behaviour)

A zero-delay idle callback, scheduled when pages are placed or a pool
window redisplays, reads each displayed page window
(`window-lines-pixel-dimensions` with BODY, add the dropped last row;
`posn-at-x-y` with the header height for row starts; `window-end`, or the
start of a partly visible last row, for the page end).  Policy: a page whose
start is exact and whose measured end is the next start extends nothing; if
the end differs it corrects the next start and moves the frontier back
(`valid`); the frontier page itself, once displayed, becomes exact and
advances `valid` (displayed pages push the frontier).  Counters for
corrections and nil reads.  **Acceptance:** after scrolling through a
document, no page shows a start that later changes; the harness reports 0
corrections on an exact document; with a deliberately wrong start it
corrects it in one idle cycle.  **Needs first:** the partial-last-row test,
a measurement of the read's cost during typing.

### Step 3: `^L` as a break event (narrowed fitter)

**FUTURE FEATURE** (owner, 2026-12-21: not needed yet; nothing implemented).

`pagination-break-sources` and a `^L` source scanning with
`page-delimiter`; `rvt--fit-page` re-fits with the event position as the
limit when an event lies in the fitted page; the delimiter line is hidden
(font-lock decoration with `invisible`) so it costs no row.  **Acceptance:**
a test document with `^L` lines (alone on a line, after a paragraph without a
blank line, at the very start, doubled) paginates with the break right after
the delimiter line, never an empty page, and agrees with step 2's reading.
Edits that insert or delete a `^L` repaginate from that page.

### Step 4: `break-before` / `break-after`

**FUTURE FEATURE**, with step 3 (nothing implemented).

Register both with `face-extra-define-property` (`:pass 1`, `:mode
pagination-mode`, `:apply` stamps `pagination--break`,
`:clear` removes it); a break source reads the stamps; the configuration
(level-1 headings `break-before page`) lives in the style plist, not the
module.  A break before the first row of a page is a no-op.  A stamp that
appears after a page was fitted invalidates from that page
(`pagination-invalidate`).  **Acceptance:** each level-1 heading
starts a page; the first heading of the document, and one that already falls
at a page start, add no empty page.

### Step 5: measuring frame as the fitter

A visible, clipped-away frame with constant geometry (header = top margin,
no mode-line, text area = page-px) that fits the frontier page by
place, redisplay, read, from an idle timer; the narrowed fitter stays as
the fallback when the viewer or frame is not visible.  **Acceptance:**
starts, heights and rows equal the narrowed fitter's (golden data) on the
short and long documents; time per page measured against the 87 ms and
500 ms figures; typing latency not worse (profile).  **Needs first:** the
partial-row rule and the typing-cost measurement from step 2.

**Built (in `recycler-test.el`, `rvt-measure-frame`, default t; not yet
live-checked by the owner).**  The acceptance above was changed: the oracle
is the display, not the narrowed fitter, because live the narrowed fitter
is wrong on about a third of the pages (the observer `corrected` counter).
- `rvt--mf-window`: a child frame of the viewer, positioned below the
  viewer's bottom edge (clipped), made visible (an invisible frame is not
  redisplayed), with the page window's margins, header line = top margin,
  `mode-line-format` `none`.  Created lazily, re-set-up when the geometry
  key changes, deleted in `rvt--stop`.
- `rvt--mf-fit-1`: fontify `from` .. `from` + 2 chunks, window start forced
  to the page start, `(redisplay)`, `face-extra--observe-read-window`, and
  `(LINES END HEIGHT HEIGHT)` back.  Fall-back reasons, counted in
  `rvt--mf-stats` and shown in `rvt-report` ("measuring frame:" line):
  `no-frame`, `geometry` (body height != `rvt--page-px` even after one
  redisplay), `interrupted` (`redisplay` returned nil), `start-moved`
  (Emacs moved the window start: paragraph rewind), `unreadable`, `no-rows`
  (a row taller than the page), `last-partial` (rows reach the document
  end but the last is cut off), `error`; `stale` counts a fit dropped
  because the frontier moved meanwhile.
- Used only from the idle path (`rvt--advance` with IDLE, passed by
  `rvt--work`): the reader needs a settled redisplay, which a command does
  not give.  The synchronous callers (initial pagination, `paginate-to`,
  `paginate-all`) keep the narrowed fitter, which is also the fall-back.

**Measured (read the code, then harness, pgtk Emacs 30.2, `test/scrooge.org`,
77 pages).**
- The header line is 17 px until the frame has been displayed once and 96 px
  after it (measured); body height is checked after a redisplay, not
  before.
- A `redisplay` lets TIMERS RUN (pgtk waits for the frame clock; measured:
  the background timer started a second fit of the same page from inside the
  first, whose stale record then completed the table after page 1 as "last
  page").  `rvt--advancing` makes `rvt--work` a no-op while a fit is under
  way, and `rvt--advance` drops a fit whose frontier moved (the observer can
  correct the table in the same window): both needed.
- Per page, warm document, whole-document pass: frame fitter mean 64 ms,
  median 44 ms, max 285 ms (77 pages, 4.9 s); narrowed fitter mean 131 ms,
  median 104 ms, max 324 ms in the same session (10.1 s).  Per fit:
  redisplay 11..170 ms (the first pages are the slowest), read 3..7 ms.
- The two tables differ: 69 of 77 starts, first divergence at page 8
  (narrowed 14618, frame 14560), everything after it shifted.  Scrolling
  through all 77 pages of the frame-fitted table: observer `corrected` 0,
  `fitted` 0, `same` 451 (a table fitted by the display is stable under the
  observer, which is the new acceptance).  Fall-backs in that run: none.
- **Live follow-up (owner's reports, table complete at 98 pages, then
  corrections while scrolling, forwards and backwards).**  Read in code:
  `org-block-appear` shows BOTH delimiter lines of the block point is in
  (`org-block-appear--post-command`, on any motion), and `org-appear` shows
  emphasis markers at point: rows appear and vanish as scrolling moves
  point, so the layout depends on point and the observer "corrects" the
  pages around it (the corrected entries cluster there), each correction
  dropping `valid` and refitting pages up to a rejoin.  `rvt-suppress-reveal`
  (default t) advises those two functions to do nothing in the document
  while `rvt-mode` is on, and hides a block revealed at start.  NOT
  confirmed live.  Also found: the reader's boundary-pixel read (the
  position at the bottom of the last whole row) was refused next to hidden
  lines (harness: nil reads right at a hidden block) and could land in the
  last row on a 1 px error; it now samples the middle of the last row and
  takes the start of the next screen row with `vertical-motion` (harness,
  `org-block-appear-mode` on, 75 pages: slack reading equals the exact-fit
  reading with a mode line, 0 mismatches, 0 nil reads).  Also: the
  background work used to fall back to the narrowed fitter whenever the
  frame could not answer (16 `unreadable` live); narrowed entries have row
  counts the display does not give (34 against 37 in the trace), a source
  of corrections: still open (retry instead of falling back).
- **Slack reads vs exact reads (owner's report: valid 74 of 99, corrected
  29, fitted 17, "no reveals in the pages I scrolled").**  There are two
  ways the reader gets the end of the whole rows: with the rows filling the
  text area exactly (`body <= last row`) it is `window-end`; with slack
  below them it is inferred (sample the middle of the last row, then the
  start of the next row by `vertical-motion`).  The report's `fitted` then
  `corrected` pairs (p67 136408 -> 136544, p66 134487 -> 134681, p63
  127971 -> 128069, p62 124996 -> 125103, p61 122912 -> 122985, p60 120669
  -> 120758) are all the same shape: the OBSERVER fits the frontier page
  from its page window while that still has the full body (`body=1032`,
  slack path, `trows=0`), then `rvt--set-margins` sizes the window to the
  fitted height and the exact read gives a LATER end (73 to 194 characters
  later), with identical row count and height.  So the slack-path end was
  wrong live, the exact one is the display's, and each pair cascaded
  (frontier dropped, refit).  The measuring frame's own fits were not in
  these pairs (stats fit=80 stale=5).  Not reproduced in the harness (slack
  = exact, 0 mismatches), so the cause of the slack error is NOT known
  (candidates: layout from the paragraph start by `vertical-motion` when the
  page starts mid-paragraph; a y offset in live page windows).  Fix, which
  does not depend on the cause: (a) `pagination--observe` no longer trusts
  an end read from a window with slack (`body > rows height`, end before the
  document end): a slack read of the frontier is `skipped` (the measuring
  frame fits it), of an earlier page only updates row count and height
  (`metrics`), the end kept from the table; the exact read after the page
  window is resized decides the end.  Log entries carry `:slack t`.
  (b) the measuring frame can read a fit a second time in a window sized to
  the rows (`rvt--mf-exact`: the mode line is the bottom margin plus the
  slack, as in page windows, so the frame and window keep their size;
  `force-mode-line-update` is needed or the old mode line height stays,
  measured 103 px instead of 96).  Every fit costs about four times as much
  with it (harness 214 ms against 47 ms), so it is sampled:
  `rvt-mf-exact-sample` (default 10); the report counts `exact-checked`,
  `exact-end-moved` and `exact-differs`, which says live whether the slack
  end of the frame is also wrong.  Harness: 8 sampled checks, none moved;
  scroll over 77 frame-fitted pages: corrected 0, fitted 0.  NOT run live.
- **Second live report (diagnostic, 18 sampled pages, every one differs from
  the exact window): the pixel lookup is the fault.**  Candidates compared with
  the end read from the exact-height window: the slack end (`posn-at-x-y` at
  the middle of the last row, then `vertical-motion 1`) 0/18, the same with the
  buffer narrowed to start at the page 0/18, the position drawn at the first
  pixel below the last row 0/18; `vertical-motion N` from the page start (N =
  the whole-row count), narrowed or not, 18/18.  So the paragraph-start layout
  theory is refuted (narrowed = unnarrowed every time); `posn-at-x-y` lands
  2-4 rows above the last whole row (about the header line's 115 px, a guess
  from row counts, not confirmed; the harness has a 96 px header and does not
  show it).  Row counts and heights from `window-lines-pixel-dimensions` were
  right (n = n2, h = h2 on all 18).  Change: `rvt--mf-end` takes the end of a
  measuring-frame fit as N rows down from the page start, narrowed (the
  paragraph-start scan is skipped); the plain one runs too, on every fit, for
  now: counters `rows-agree`/`rows-differ`, `rows-unusable`, `rows-past-window`,
  per-fit timings and the differing cases in `rvt-report` ("rows-down end").
  The sampled exact check stays (`rvt-mf-exact-sample`), its `exact-end-moved`
  now measures the new end.  Risk: `window-lines-pixel-dimensions` can list a
  buffer row twice (measured earlier), which would make N too large; the
  sampled check would show it.  Harness: rows-agree 77/77.  NOT run live.
  Idea, not done: loop `face-extra--line-end-from` (record hops) instead; needs
  a window argument on `face-extra--vm1`, and the layout is probably a small
  share of a fit next to the redisplays.
- **Third live report: recalculate-on-scroll gone, but early pages were still
  mid-row.**  Owner's check (`vertical-motion 0` from every table start, in a
  page window) on the complete 95-page table: 10 of the first 31 starts were
  44-93 characters into a row, none in pages 32-94 (0/64).  The early pages
  (up to point, about page 32) had been fitted by the BLOCKING narrowed fitter
  (`rvt--paginate-initial`, `rvt--paginate-to` in `rvt--start`), the later
  ones by the frame.  The one-in-three rate matches the narrowed fitter's old
  error rate.  Paging up to those pages corrected them when displayed (the
  "recalculate").  Why a mid-row start is wrong at all (read in the Emacs 30.2
  source, report from the owner): `set-window-start` marks the start as a
  continuation, and when the start lies inside a changed span the redisplay
  moves it to the nearest row start of the unnarrowed layout
  (`compute_window_start_on_continuation_line`).  Invariant: every page start
  must be a row start in the UNNARROWED layout.  No switch turns it off.
- **Switch (owner's decision): every fit goes through the measuring frame.**
  `rvt--advance` (background work, `rvt--paginate-initial`,
  `rvt--paginate-to`, `rvt-goto-page`, `rvt--paginate-all`, the post-command
  `rvt--ensure-exact`) tries `rvt--mf-fit` first and falls back to the
  narrowed `rvt--fit-page` only when the frame cannot answer (outcome counted
  in `rvt--mf-stats`: `no-frame`, `unreadable`, `interrupted`, ...).
  `rvt--mf-end` now swaps the prefixes through `rvt--call-narrowed`.
  Harness (scrooge.org, 1400x900, no config; `rvt-mode` started from a key
  command with point at 33% of the buffer, 29 pages fitted at start):
  frame: 11.4-11.8 s at start, 28-29 fits, no fall-back, `rows-agree` all,
  `last-error` nil, mid-row starts nil, then the settle pass to 52 pages in
  25 s with 0 stale/corrected/metrics; narrowed (same run, `rvt-measure-frame`
  nil): 8.1 s, 4 mid-row starts of 31 and `corrected=1`.  So the frame costs
  about 3 s more at start (cold text: fontification and pass 3 dominate, the
  fit itself is in the same time), and the table is right.  Works inside a
  command (`redisplay` is not suppressed).  A timer firing inside the fit's
  redisplay can start a nested `rvt--work` (guarded by `rvt--advancing`).
  NOT run live.
- **Start-up cost: profile, and the changes made for it (owner's profile of
  `rvt-mode` start, about 19,000 samples).**  Shares: the redisplay forced by
  the final `message` (which fontifies the displayed pages) 52%; automatic
  GC 21%; making frames about 14% (measuring frame 5%, header/footer strips
  5%, page frames 3%); the initial fits 14%.  Inside the frame making:
  `set-face-attribute` on `body` runs `variable-spacing--body-face-refresh`
  (it also fires when a new frame recalculates its faces), which clears
  every stamp (`variable-spacing-clear`, a buffer-wide scan), drops the
  char-width cache and the justify stamps (`face-extra--invalidate-cache`)
  and flushes font-lock.  Read: that undoes fontification done before a frame
  exists, and re-warms the char-width cache (`window-text-pixel-size` under
  `text-align--stamp`, 7%).  Also seen: `cconv-make-interpreted-closure` and
  `macroexpand-all` (6%): code loaded by eval-buffer is interpreted.
  Changes (not run live): (1) `variable-spacing--inhibit-face-refresh`
  (variable-spacing.el) and `rvt--make-frame`, which binds it around every
  `make-frame` of the prototype; (2) `rvt--start` binds `gc-cons-threshold` to
  `rvt-start-gc-threshold` (256 MB) while it runs; (3) `rvt--prefontify`
  (`rvt-prefontify`, default t): two sweeps over the whole document before
  the first fit, passes 0-2 with `face-extra--pass3-skip` bound, then
  `face-extra--dispatch-pass3` per chunk with the placeholder selected
  (a single sweep left a pending flush: pass 3 measuring unfontified text
  fontifies it inside the measurement and the nested walk is refused).
  The start message now says how many seconds were the pre-pass.
  Harness numbers (default GC, compiled copy, cold char-width cache; the
  harness placeholder is the full 1400 px frame, so its justify stamps are not
  those of the real layout and it cannot show the benefit of the pre-pass):
  start with 29 fits 11.3 s before, 7.0 s after (1) and (2); with the
  pre-pass 10.1 s (pre-pass 2.4-2.6 s, fits not faster).  Measured separately:
  passes 0-2 plus Org keywords over the whole 195,000 characters take about
  0.14 s; pass 3 is the cost, and about 7 s of its first 20,000 characters is
  the char-width cache warming up (then 0.07 s for the same text again).
  Decision to take from the owner's live comparison: `(setq rvt-prefontify
  nil)` vs t.
- NOT measured: typing latency (the fit runs only when idle, but the
  redisplay it forces is not free), behaviour with the viewer scrolled far
  from the frontier, a window narrower than a page.  Cold start (nothing
  fontified) was part of the first run only (first fits 21..32 ms plus
  152 ms for a page with cold pass 3).

### Step 6: layout-window hook

`pagination-layout-window POS` returns the placeholder; pass-3
entry points call through it.  Real only when a second width exists.

### Decisions wanted before step 1

1. Module name and prefix: `pagination.el`, `pagination-`.
2. Table lives in `rvt--table` plus a buffer-local copy; step 1 moves data
   and pure operations only, the fit stays in the recycler.
3. Golden-data equivalence plus ERT on the table as the verification
   (the golden harness stays in `/tmp`, not in the repo).
4. `AGENTS.md` (file table, pass-4 sections) and `ARCHITECTURE.org` §2.6:
   your edits, after step 1.

## Pass 4 as an observation pass: triggers, rate limits, healing (DESIGN; supersedes "Step 2" of the plan above; nothing implemented)

Direction (owner): pass 4 is generalised from "pagination" to **observation of
the realised layout**.  It reads the display engine's rows once per window
(`window-lines-pixel-dimensions`, positions on demand, see the measured-rows
note) and hands them to registered **observers**.  Pagination
(`pagination`) is one observer; verifiers owned by `text-align`
(justified rows flush right, no unexpected extra row, overflow),
`variable-spacing` (a row shorter than its expected spacer means a missing
stamp; taller is legitimate) and the line records (row count) are others.
The core (reader, scheduler, registry) lives in `face-extra.el`; an optional
`:verify (fn ROWS WINDOW)` slot on `face-extra-define-property` registers a
verifier gated by the owning `:mode`, sugar over a plain
`face-extra-define-observer` that pagination uses.  Verifiers start
read-only (log and count).

### Triggers (what makes an observer run)

1. **Wrap events (eager, certain that something moved).**
   `face-extra--post-command` knows `wrap` (`overflow`, `underflow`,
   `backflow`, or nil) for each typing command, from the prediction or from
   `face-extra--update-natural` (read, `face-extra.el` ~2757).  A new generic
   hook there (`face-extra-post-change-functions`, args `CTX WRAP`, run for
   every typing command including WRAP nil, so observers can count events)
   marks the edited page dirty for the pagination observer.  A wrap event
   is a reason to READ, not a row count: a mid-paragraph overflow often
   only pushes words down and the paragraph's last row absorbs it, while
   one on a paragraph's last row adds a row; only a read says whether the
   page end moved.
2. **Buffer changes the typing path does not predict** (multi-character
   edits, newlines, yank, undo): `after-change` marks the page dirty, as
   `rvt--after-change` does now.
3. **Layout changes:** resize, scale, font, fold
   (`face-extra-invalidate-cache-functions` and the window hooks): mark all
   displayed pages dirty.
4. **Placement:** a page newly shown with an estimated start, or the
   frontier page being displayed (a displayed page with an exact start makes
   the next start exact, advancing `valid`).
5. **Safety net by count:** every N-th typing event or observation
   opportunity, whether or not a wrap event occurred.  Reason (*inferred*):
   no wrap event does not prove the page end did not move; completing
   markup (`*bold*`) changes widths of a whole run and a face or a display
   property can change a row height, neither seen by the width-based
   prediction.  N is a defcustom per observer
   (`face-extra-observe-interval`); the read itself is cheap enough for the
   pagination observer (a few windows), verifiers use larger N.

### Cascade

A page whose measured end differs from the next recorded start corrects it
and pulls the frontier back (`valid`).  That page's window then redisplays
with a new start; the next idle-0 read checks it in turn: one page per
cycle, lazily, only for displayed pages.  Pages that are not displayed are
fixed when they are (or by the measuring frame, step 5).

### Timing and rate limits

- Pagination reads run from an idle-0 callback after the redisplay, only
  when the dirty set or a trigger above says so; at most one read per
  redisplay.
- Verifiers run later (about 0.1 s idle) and only every N-th opportunity, so
  they add nothing to typing latency; a nil read (stale matrix) is skipped,
  never counted as a mismatch.
- Healing is infrequent: a verifier acts only after a mismatch is seen on two
  consecutive reads and at most once per M seconds, to avoid a
  restamp-redisplay-read loop.  The first version only logs.

### Effect on the plan

Step 1 (page table) is unchanged.  Step 2 becomes: (2a) the observation core
in `face-extra.el` (row reader, scheduler, observer registry, the
post-change hook, a "dump rows" command, counters), (2b) pagination as the
first observer with the triggers above.  Verifiers follow one at a time, each
after a calibration run on known-good text: justify overflow first (rows
read from the page windows also check `rvt-placeholder-slack-px`, since pass
3 measures in the placeholder but the pages display in slightly wider
windows), then spacing, then row counts, then flush-right (tolerance must be
measured: a wrapped row keeps its trailing break space inside the zone).
Costs not yet measured: the read per redisplay, positions per row.

### Naming and layering (owner decisions, this session)

- The module is **`pagination.el`**, prefix `pagination-` (internal
  `pagination--`), minor mode `pagination-mode`.  This follows the repo
  convention (`body-face.el` / `body-face-mode`, `variable-spacing.el` /
  `variable-spacing-mode`).  Earlier sections of this file that said
  `face-extra-pages` were renamed mechanically.  The name was checked only
  locally (no `pagination` library or symbol in this Emacs or the straight
  build); check MELPA before publishing.
- Dependency: **`face-extra` only** (the observation core, the property
  registry).  Not `body-face`, `variable-spacing`, `horizontal-layout` or
  `text-align`; it must work with none of them loaded.  The observation core
  itself stays in `face-extra.el` under the `face-extra-observe-` prefix.
- The viewer (today `recycler-test.el`, prefix `rvt-`) is a separate
  consumer of the page table, not part of `pagination`; its final name is
  open.  Independence of `pagination` from any viewer arrives with step 5,
  when it owns its measuring frame; until then the fitter still lives in the
  recycler.
- Hint property names (owner decision): prefixed, `pagination-break-before`
  and `pagination-break-after` (and later `pagination-break-inside`,
  `pagination-keep-with-next`, ...), following the repo convention.
- The viewer keeps the name **recycler view** (the pattern it is modelled
  on): eventually `recycler-view.el`, `recycler-view-mode`, prefix
  `recycler-view-`.  The prototype `recycler-test.el` keeps its `rvt-`
  prefix until it is promoted (TODO 10); step 1 does not rename it.

## Step 1 of the `pagination` plan: the page table (DONE; batch- and harness-verified, not run live in the owner's session)

What moved.  The page-table state and its arithmetic left
`recycler-test.el` for the new `pagination.el` (prefix `pagination-`;
requires only `cl-lib`).  The recycler holds one table, `rvt--table`,
created in `rvt--start` (`(pagination-make rvt--doc)`) and dropped in
`rvt--stop`.  The nine old variables (`rvt--starts`, `-heights`,
`-line-counts`, `-line-sums`, `-valid`, `-complete`, `-tail-exact`,
`-dirty-hi`, `-anchor`) and the functions `rvt--page-at`, `rvt--install`,
`rvt--extend-estimates`, `rvt--shift` are gone; `rvt--advance` now only
fits the frontier page (`rvt--fit-page`, still in the recycler) and hands
the result to `pagination-record-fit`, which holds the whole post-fit
branch tree (last page / rejoin the old tail / keep the tail / fresh
estimates).  `rvt--after-change` calls `pagination-after-change` and sets
`rvt--edit-target` from the page it returns.  Scheduling and view state
(`rvt--edit-target`, `rvt--need-pos`, `rvt--full-pass`, `rvt--vis-hi`)
stay in the recycler, which also clears `rvt--full-pass` and
`rvt--edit-target` when the table reports complete.

API (all read from the code; see the file commentary):
- read: `-count -start -end -height -rows -row-sum -valid
  -frontier-start -complete-p -tail-exact-p -exact-p -anchor -style
  -areas -page-at`; `-style`/`-areas` are constants until page styles
  exist.
- tops: `-set-pitch -top -page-at-top` (`-page-at-top` gives -1 above the
  first page).  The recycler calls `rvt--page-top` / `rvt--page-at-y`,
  which set the pitch first, so the pitch follows scale changes.  The
  host is still built with k lines per page; only the arithmetic moved,
  and with it the only place that assumes equal pages is one function
  (`pagination--tops`), ready for real row heights.
- change: `-reset -extend-estimates -record-fit -after-change
  -set-anchor`, `pagination-changed-hook` (table, first changed page).
- tests/debugging: `-snapshot` / `-restore`.
The anchor is a table slot (cleared by reset and when
`-extend-estimates` finds it behind the frontier or past the end).

Verification:
- `test/test-pagination.el`, 34 ERT tests, buffer-only; registered in
  `test/run-tests.sh`.  They pin the arithmetic as it was, including
  that an edit in page `p` leaves `p` exact starts (`p-1` within 600
  characters of the page start, never fewer than 1), so the frontier is
  page `p-1` (or `p-2`) and one page before the edited one is refitted
  as well; that is the old behaviour, kept on purpose.
- Golden data (throw-away harness in `/tmp`, not in the repo): the table
  after the initial pagination, with an anchor, to 60 %, full, then 10
  edit scenarios x lookahead {0, 5, t} each as after-edit and after-work
  with the number of background steps, and `page-at` samples at every
  start +-1.  Short document: byte-identical before and after the
  migration (and identical across two runs before it).  Long document
  (60 headings x 14-sentence paragraphs, ~23 pages, `insert600-p5` also
  with t): byte-identical after the table migration (steps 3 and 4).
  Step 5 (tops) was checked with the short golden (identical) and a
  placement capture (scroll every 137 px past the end, `show-point` and
  `reveal` to six positions: slot pages and y, footer text, `vis-hi`,
  cursor geometry, `pos-at-screen-y`): identical to before, 199 lines.
  The long golden was not rerun after step 5 (it does not touch tops).
- Difference found while converting, accepted: `rvt--vis-hi` (and so the
  prefetch range) is now -1 instead of a lower negative number when the
  viewer window is shorter than the space above the first page; no effect
  seen.

Not done in step 1 (as planned): the table is not stored buffer-locally
in the document (nothing else reads it yet); no fitting, no measuring
frame, no break events, no observation (steps 2-5).  The pass-4 sections
of `AGENTS.md`, its file table and `ARCHITECTURE.org` §2.6 still describe
the old plan; they are the owner's to edit.

## Step 2 of the `pagination` plan: observation core and pagination as first observer

Status: built, batch-tested, checked in a throw-away GUI harness; **not run
live in the owner's session**.  Not committed.  Labels: *measured* = harness
or batch numbers, *read* = from code, *inferred* = not checked.

### Design as built

- **Observation core, `face-extra.el` §8c** (prefix `face-extra-observe-`).
  Generic, Org-agnostic, knows nothing about pages.
  - Reader: `face-extra-observe-read-function` (default reads a window).  It
    returns a `face-extra-rows` struct (`window start end bottoms exact-last`)
    built from `window-lines-pixel-dimensions` (BODY nil) and `window-end`.
    Nil when the matrix is stale or the frame is invisible (counted as
    `nil-reads`).  Row starts are never read (see costs below).
  - Registry: `face-extra-define-observer NAME :mode :function :windows
    :interval`; function called `(KEY WINDOW ROWS)`; `:windows` returns
    windows or `(KEY . WINDOW)` conses.  `face-extra-remove-observer`.
  - Triggers: `face-extra-observe-request NAME` (idle-0 timer, coalesced),
    `face-extra-observe-run-now` (synchronous), a count-based safety net
    (`face-extra-observe-attach` counts real character changes through
    `buffer-chars-modified-tick`; every `face-extra-observe-interval`, 16, it
    requests), and the abnormal hook `face-extra-post-change-functions`
    (CTX WRAP, run from `face-extra--post-command`, guarded; only in pass-3
    buffers).
  - Counters (`face-extra-observe-count NAME KEY`: requests runs reads
    nil-reads errors events), `face-extra-observe-dump`.  Errors in an
    observer are caught and counted.
- **Pagination as observer, `pagination.el`** (now requires `face-extra`).
  - `pagination-observe-fit TABLE PAGE LINES END H SUM` returns:
    `skipped` (start is an estimate), `fitted` (page is the frontier, goes
    through `pagination-record-fit`), `same` (end = next start, same rows
    and height; the fitter's `SUM` is a diagnostic and is not compared;
    also the last page of a complete table seen again unchanged),
    `metrics` (end = next start, rows/height differ: updated, changed hook
    run), `corrected` (end ≠ next start: frontier moved back to PAGE, rest
    dropped for fresh estimates, PAGE fitted).  Counters `pagination-stat`.
  - `pagination-mode` (`:interactive nil`) creates the table buffer-locally
    (`pagination-table`), attaches the core, hooks after-change and the wrap
    event to request observations.  The owner of the views sets
    `pagination-windows-function` (alist `(PAGE . WINDOW)`) and may use
    `pagination-observed-hook` (TABLE PAGE RESULT; fitted/corrected/metrics).
  - Each run reads all displayed page windows in page order.  A window whose
    start is not the recorded start of its page is `stale` (the cascade then
    moves one page per cycle: placement, redisplay, idle-0 read).
- **Recycler wiring** (`recycler-test.el`): `rvt--start` turns on
  `pagination-mode` in the doc and `rvt--table` is that table; `rvt--place`
  requests an observation when it sets a window start; `rvt--on-observed`
  clears `rvt--edit-target` / `rvt--full-pass` as the table says and calls
  `rvt--resync` (host update, or a rebuild when count/pitch changed);
  `rvt--stop` removes everything.  `rvt-report` shows the counters.

### Measurements

- Page window in the harness: header line 96 px, mode line 100 px, body
  855 px.  `window-lines-pixel-dimensions` with BODY nil lists the header
  row, then whole text rows including one that ends exactly at the body
  bottom (when something follows the text area) and partly visible rows;
  with BODY non-nil a row ending exactly at the bottom is dropped.
- `window-end` (no update) after redisplay is the end of the last WHOLE row
  ONLY WHEN THE ROWS FILL THE TEXT AREA EXACTLY (zero slack), as on fitted
  pages, where the window body equals the fitted height.  **With slack
  below the last whole row it includes the partly visible row after it**
  (measured later, `/tmp/rvt-w.el`, scrooge, windows of 562..604 px body:
  every case with 1..17 px of slack ended one row, 89-97 characters, too
  far).  The first measurement here was wrong because it only used exact
  pages.  This was the cause of the page-boundary jitter: a frontier page's
  window is the whole sheet (`rvt--page-px`, with slack), so the observer
  recorded `fitted` with an end one row too far; once the window was
  resized to the fitted height the same rows read back a row shorter
  (`corrected`), moving the next page's start twice, and the corrections
  chained.  Fix (`face-extra--observe-whole-end`): with slack, `end` is the
  position `posn-at-x-y` gives at the top of the first non-whole row, accepted only if
  `vertical-motion` over the counted rows from the window start agrees; else
  the read is nil (unreadable, retried).  Not run in the live session yet.
  Fit height of page 4 (855) equals the observed last bottom (45 rows).
  `rows` may be one short when `exact-last` is nil (no mode line or divider
  below the text); `end` is still right.
- Cost: `window-lines-pixel-dimensions` about 0.00 ms per call (x200),
  `window-end` about 0.001 ms; `posn-at-x-y` about 6 ms PER ROW, so row
  starts are never read per redisplay.  The cost of the idle-0 reads while
  typing was NOT measured.
- Harness (23-page exact document, `/tmp/rvt-o1.el`, not in the repo):
  - A, scroll through the whole document in 211 px steps, two observe
    cycles per step: starts unchanged, still complete, `same 856`, `fitted
    0`, `corrected 0`, `metrics 0`, `stale 0`; reads 856 (85 nil-reads:
    invisible/unredisplayed frames, not diagnosed), runs 262.  A first run
    of this showed `fitted 32` and `metrics 22`: the last page of a complete
    table was refitted at every read, and the fitter's per-line sum was
    compared to the page height.  Both fixed (ERT cases added).
  - B, a start planted 37 characters wrong (page 5): corrected in 1 cycle;
    after settling all exact starts equal the original.
  - C, an insert in page 6 with the recycler's timers cancelled, then scroll
    to page 5: the exact frontier moved 5 to 7 to 8 of 23 over a few cycles
    by observation alone (it stops there: only displayed pages 4, 5, 6 are
    read); the observer's starts agree with `rvt--paginate-all`'s for the
    whole exact part.  One narrowed fit still ran (via `rvt--advance`);
    the caller above `rvt--advance` was not captured (*inferred*: the
    cursor's page being made exact, `rvt--ensure-exact`).
  - Identity: the short golden data is byte-identical to the step-1
    reference (the golden harness does not redisplay, so the observer does
    not run there); the placement capture is byte-identical.
- Tests: `test/test-face-extra.el` 141 (16 new `fe-observe/*`),
  `test/test-pagination.el` 49.  `test-horizontal-layout.el` (22) and
  `test-variable-spacing.el` (15) fail as before, and so do
  `os/parity/apply-faces-stores-suppressor-before-dispatch` and
  `hl/reflow/forced-fontification-skips-pass-3-but-the-walk-does-not`
  (both checked to fail at HEAD too).

### Open

- Whether the first read after a redisplay that also fontified text is
  settled (pass 3 may restamp after it).  Not handled; later reads
  self-correct.
- The 85 nil-reads in scenario A.
- Behaviour live, and the cost of idle-0 reads during typing.
- Only one tall-row case exercised for the partial-last-row path.
- Verifier observers (text-align overflow, spacing, row counts, flush
  right) and a `:verify` sugar are later work; healing is log-only first.
- Next in the plan: step 3 (`^L` break events), only on the owner's go-ahead.

## Measured row heights and the Emacs source (read; harness and live measured; not run live since)

Labels: *measured* = `test/row-height-check.el` (`rhc-check`), *read* =
Emacs 30.2 `src/xdisp.c`, *inferred* = reasoning.

### The model that fits the data

Row height H = max(SP, A+D), where SP is the pixel height inside the row's
`line-prefix` (first row of a logical line) or `wrap-prefix` (continuation
row), and A, D are the largest font ascent/descent of the row's text.
*Measured:* text rows exact in 170–176 of 176 rows (real buffer), 139–140 of
140 (harness).  Two exceptions, both on blank rows (a row holding only a
newline): (a) a blank row ignores its prefix: height A+D; (b) a blank row
that is the FIRST row of a window is taller: 28 (SP 30, A+D 22) and 24
(SP 26, A+D 19).

### Why (read; both exceptions explained, see numbers below)

1. `produce_stretch_glyph` (`xdisp.c` ~32106) appends a glyph only when
   `width > 0 && height > 0`.  The spacer `(space :width 0 :height (N))`
   has width 0, so it appends NO glyph.  It still sets `it->ascent/descent`
   and, at the end of `gui_produce_glyphs`, `it->max_ascent/max_descent`
   (~33374), so on a text row the spacer's height survives into the row
   height.
2. On a blank row the next element is the newline.  At the end of the row
   `display_line` calls `append_space_for_newline` (`xdisp.c` ~23587).  Its
   block `if (n == 0)` (n = glyphs in the row so far; 0 here, because the
   zero-width spacer added none) *assigns* `it->max_ascent = it->ascent;
   it->max_descent = it->descent;` from the newline's font (plus any
   `line-height` / `line-spacing` property) and sets `glyph_row->height = 0`
   so `compute_line_metrics` recomputes it.  The spacer's contribution is
   overwritten, so the blank row is A+D.  This is exception (a).
3. That block does NOT reset `it->max_phys_ascent`, which still holds the
   spacer's ascent.  The spacer's ascent is `SP * FONT_BASE / FONT_HEIGHT`
   (integer division; `produce_stretch_glyph`, no `:ascent` given).
   `compute_line_metrics` (`xdisp.c` ~23497) has: for the first text row of
   the window's matrix, if `phys_ascent > ascent`, `height += phys_ascent -
   ascent` ("makes accented characters fully visible").  So the first row
   of a window, if blank, gets A+D plus `floor(SP*A/(A+D)) - A`.
   Check: real 30*17/22 = 23.18 -> 23, 23-17 = 6, 22+6 = 28 (measured 28);
   harness 26*15/19 = 20.5 -> 20, 20-15 = 5, 19+5 = 24 (measured 24).  This
   is exception (b).  It applies only to the first text row of a window,
   and only when that row is blank.  (Assumes FONT_HEIGHT = A+D, which fits
   both fonts; not checked in the source for other fonts.)

### Consequences

- Row-height model for pagination: normal row max(SP, A+D); blank row A+D
  (A+D plus the extra above when it is the first row of a window).
- A page that starts on a blank row is the only place (b) matters.  Either
  model it (formula above) or choose break positions that do not start a
  page on a blank row.
- If blank rows should keep the paragraph spacing, two ways, neither tried:
  put a `line-height` text property equal to SP on the blank newline (the
  `n == 0` block honours it: `ascent = height - descent` when larger), or
  give the spacer `:width 1` so a glyph is appended (shifts text 1 px; the
  exceptional first-row case then also goes away).  Not decided; changes
  `variable-spacing`, so the owner's call.
- Window-top clipping or `vscroll` was not involved (the first-row effect
  was reproduced with `set-window-start` at a line start).

### Blank-line option in `variable-spacing` (implemented; harness-checked, not run live)

`variable-spacing-blank-line-spacing` (defcustom, default nil).  Blank-line
newlines (a newline whose previous character is a newline) are split out of
each span in `variable-spacing--apply-ratio` and never get the
`line-prefix`/`wrap-prefix` spacer:

- nil: the blank row is plain A+D everywhere, including as the first row of
  a window (no stale spacer ascent, so the first-row extra is gone).
- t: the newline gets `line-height` = the spacer's pixel height (integer =
  pixels, `calc_line_height_property`), so the blank row is as tall as a
  text row, also as the first row.
- `variable-spacing-clear` now also removes `line-height` in sentinel spans.
- After changing the option, `font-lock-flush` the buffer.

Harness (measured, windows with `set-window-start` at a blank line, SP 26,
A+D 19): nil: blank first row 19 (was 24), blank as second row 19; t: blank
as first and second row 26; switching back to nil restores 19.  Unit tests
`vs/blank-newlines/*`, `vs/apply-ratio/blank-*`, `vs/clear/removes-line-height`
pass.  Consequence for pagination: with nil, blank rows are A+D (no
first-row exception); with t, they are SP; either way rows are uniform per
mode.  `rhc` models treat a blank row as SP=0, which fits nil.

### `rhc-check-all` (test/row-height-check.el; harness-run, not run live)

`M-x rhc-check-all` (needs `rvt-mode`; runs at the next idle moment) shows
every fitted page of the page table in the measuring frame, reads its rows
like `rhc-check`, and writes `/tmp/rhc-all-report.txt` (summary, row classes
over the whole document, mismatches, special rows, page checks) and
`/tmp/rhc-all-rows.tsv` (one line per row: page, start, end, measured, H1,
SP, A, D, kind, special, face, text) for later comparisons (for example with
pass-3 line records).

Harness run (scrooge.org, 99 pages, B=859, SP 26, A+D 19, blank option nil,
7.8 s after the table was complete): 3,450 whole rows, all plain (no special
rows: the file has headings, footnotes, a table, blocks, drawers, but none
used display strings/overlay strings in this setup); H1 exact on 3,441; the
first row of every page exact (98/98); greedy fit of H1 reproduces the row
count of every page; every page's rows end exactly at the table's next
start; every slack is below the next row (0..24).  Row classes seen (all
exact): body text 26 (line and wrap), blank 19, org-level-1/2/3/4 26,
org-footnote 26, org-table 26, org-block 26, comment 26, block begin/end
lines 10, meta line 10, drawer 10, keyword 10 or 19.
Exceptions (not diagnosed): (1) page 97 (second last): 8 rows whose measured
heights are the complement of the model (text 19 where 26, blank 26 where
19), next to a 4-character row "Thus" before ", we do not necessarily
keep": the rows `vertical-motion` found and the rows the window displayed
seem to differ there, as if the layout changed between the redisplay and the
read (inferred); (2) page 35 (start 64702) could not be shown: the window
start moved off the table's start, so that start is not a row start in the
layout seen now (inferred: stamps changed since the page was fitted); (3)
the empty row at the end of the buffer reads 10 px (model 0), harmless.

### First live `rhc-check-all` (owner's run, 92 pages) and the window-start snap (measured; cause not found)

Live (blank option nil): 3,110 whole rows from 84 of 92 pages; plain rows
exact on 3,023 of 3,026 (the three: the first `#+title:` row 30 vs 22, one
list-bullet row 22 vs 30 on page 88, the empty last row).  First row of each
page exact on 82 of 84.  Special rows (84) are the ones the model does not
cover: `org-hide` heading rows with an overlay string 24 vs 22 (22 rows, the
org-num overlay string, inferred), footnote rows with `display` 23 vs 15,
quote/verse rows with `display` 24 or 27 vs 22, block begin lines with an
overlay string 22 (match).  Not modelled yet: overlay-string and `display`
rows.

8 of 92 table pages (2, 10, 29, 32, 35, 39, 46, 47) could not be shown at
their table start: after `set-window-start` + `redisplay` the window start is
elsewhere ("not read: ... window start moved"), and 13 pages end somewhere
other than the table's next start (by 1 to 134 characters).  In every case
the table start is inside the last row of the previous page.

Harness (99 pages) shows the same thing once, page 35: table start 64702.
Measured there: 64702 IS a row start (rows of the previous page end at
64702, `vertical-motion` from the paragraph start gives 64519 64607 64702
64796), yet `set-window-start` at 64702 + `redisplay` leaves the window start
at 64607 (the row before), on every try (4/4, also NOFORCE); it is the only
one of 99 pages.  A second chain run reproduces the first exactly, so it is
deterministic, not a transient.  Read (`xdisp.c` 19219):
`compute_window_start_on_continuation_line` recomputes a window start that
lies on a continuation line, using its own `move_it_to` scan from the
logical line start and the screen line nearest the old start; it is called
when `windows_or_buffers_changed` (~20069) or when text changed at or before
the start (~20490).  Not established: whether this is the call that moves it
here, and why its scan would not give 64702 as a row start.
Consequence: a page whose table start is mid-paragraph may be displayed one
row earlier than asked.  The fitter then reads rows from the wrong start (the
`start-moved` outcome falls back to the narrowed fitter, counted in
`rvt--mf-stats`).  `rhc-check-all` now also re-paginates in a chain (each
page at the end of the previous one's rows) twice and compares with the
table, to show this.

#### Cause of the harness window-start snap (found; measured and read)

Supersedes "cause not found" above.  Emacs 30.2 `redisplay_window`: when
`windows_or_buffers_changed` is set it calls
`compute_window_start_on_continuation_line` (`xdisp.c` ~20069), and that
function limits its candidate row starts with `PT` (it will not choose a
start after point: "if CHARPOS (pos) > PT pos = pos_before_pt", ~19290).
For a window that is not the selected one, `PT` is only set to the window's
own point later (~20085, "Point refers normally to the selected window").
So at that moment `PT` is the BUFFER's point.  If the document's point lies in
the same logical line as the window start, before it, the window start moves
back to the last row start at or before the buffer's point.
Measured in the harness (buffer point 64615, page start 64702 in the same
paragraph, rows 64607 / 64702 / 64796): unselected window: start 64702 and
64796 both become 64607 (every try); the same window selected
(`with-selected-window`): holds; buffer point set to the page start (or
`point-min`, or start+1) during the redisplay: holds; all 99 table starts hold
with point at the start.  Not the stamps (removing the paragraph's `display`
stamps changed nothing), not hooks, not `scroll-*` variables, not
word-wrap.  This is the same effect `rvt--rewind-risk-p` and
`rvt--heal-start-p` work around for the page windows.

Fix applied to the measuring frame only (`rvt--mf-fit-1`): `(goto-char from)`
inside its existing `save-excursion` before `set-window-start`, so a fit
cannot be disturbed by where the user's point is.  `rhc-check-all` does the
same.  Harness after the change: 0 start-moved fits (before: 1, which fell
back to the narrowed fitter and put a wrong start in the table), the chain
reproduces the table exactly (0 differences, twice), all 98 pages readable,
the greedy fit gives every page's row count, every page ends at the table's
next start.  Not run live.  The page windows (`rvt--place`) still rely on
the heal logic; setting the window's point does not help, the BUFFER's point
is what is used.

Live report not explained by this: 8 of 92 pages unreadable and 13 with a
different end.  One buffer point can move at most the pages starting in its
own paragraph, so that is not 8 pages.  In those, the table start lay inside
the previous page's last row (offsets 1 to 134 characters from the rows'
end), i.e. not a row start of the layout seen then (harness: none).  Not
diagnosed; needs the live report from the new `rhc-check-all` (chain
section: what the window start became, and whether a second chain agrees).
NOTE: my harness runs overwrote the owner's `/tmp/rhc-all-report.txt` and
`/tmp/rhc-all-rows.tsv`; harness runs now write `/tmp/h-rhc-all-*`.

### Second live `rhc-check-all` (owner, 92 pages): the narrowed end was wrong (measured; cause of the difference unknown)

Live stats at the time: `fit` 87, `unreadable` 4, `rows-agree` 72, `rows-differ`
15 (the narrowed N-rows-down end differed from the plain one in 17% of fits;
harness: 0 of 98).  `rvt--mf-end` returned the narrowed end.  The chain
(each page displayed at the end of the previous page's rows, read from the
window itself) differs from the table on 85 of 92 pages, starting at page 2
(table 3971, chain 4080: 3971 lies inside a row), growing to hundreds of
characters; the second chain equals the first (stable), the window start
never moved (the point fix works), and the plain N-rows-down end equals the
window's own rows-end on 91 of 92 pages.  So the window and the plain layout
agree with each other and the narrowed layout is the odd one out; the table
built from narrowed ends has starts inside rows (14 pages unreadable at
their table start, 17 pages ending elsewhere than the table's next start).
Why narrowing changes the layout in the live buffer but not in the harness
is not known (the harness has no quote/verse margins, no `org-block-appear`
overlay strings; the first divergence is right after a verse block whose
begin line is an overlay string; inferred, not tested).

Change: `rvt--mf-end` now returns the plain end (the narrowed one is still
computed for the `rows-agree`/`rows-differ` counters and `rvt--mf-rows-diffs`,
which `rhc-check-all` now prints).  Harness unchanged (0 differences before and
after).  To check live: eval `recycler-test.el` and `test/row-height-check.el`,
toggle `rvt-mode` off and on (the old table keeps the bad starts), run
`rhc-check-all`: expect 0 unreadable pages and 0 chain differences.  Cost:
the plain call scans from the paragraph start (timed in `rvt--mf-rows-secs`).

### Third live run (plain end): not fixed

After the plain-end change (table 93 pages): 14 pages unreadable at their
table start (window start moved), 19 pages whose rows end elsewhere than the
table's next start, chain differs from table on 85 of 92 pages.  The plain
`vertical-motion` end was now the one that disagreed with the window's own
rows (the chain's rows-end, which is stable and self-consistent).  The bad
starts are 1-21 characters before a real row end (measured in `scrooge.org`:
table 4076, row end 4080, text "The |value"; 20736 vs 20740; 15727 vs 15748), i.e.
a page that ended one word EARLY in the fit-time layout while the settled
layout puts that word on the page's last row.  Narrowed vs plain
differed in only 6 fits, so the first-fit end is wrong even where both
agree (not caused by narrowing).

Hypothesis (read in `face-extra--dispatch-pass3-walk`, not tested live):
pass 3 (justify stamps) is window dependent and its multi-window guard
(`run-p`) skips or defers the walk when the buffer is shown in several
windows and the selected one is not the widest; pass 3 also measures with
the selected window's width, not the measuring frame's.  So the stamps seen
by the first fit differ from the settled ones, and wraps move by a word.
Test: `M-x rvt-refresh` (repaginate with stamps now settled), then
`M-x rhc-check-all`; if the differences drop to about 0 the cause is the
unsettled stamps at the first fit.

### After `rvt-refresh` (fourth live run)

`rvt-refresh` then `rhc-check-all`: 92 pages, 0 unreadable, 0 window-start
moves, 1 page whose rows end elsewhere than the table's next start (page 2:
rows-end 5871, table 5894).  The table is right there: the page's last row is
5871-5894 (one whole row) and N `vertical-motion`s give 5894; the window's
rows-end (a slack reading) landed a row early.  The 89 chain differences
were that one error carried forward (the chain started page 3 at 5871).  So
the table made at start was bad and the one made after a moment was good.
Changes: `rvt-verify-delay` (default 3 s): after the first complete
pagination, one `rvt-refresh` when idle; `rhc--all-chain` now starts each
page at the plain end like the table.  Not run live.  Open: why the first fits are
wrong (unsettled pass-3 stamps is a guess).

### Placeholder vs measuring window (`rvt-compare-windows`, live)

Placeholder body 743 px (fringes 104/105), page window and measuring window
both 757 px, margins 13/13: the measuring window equals a page window; the
placeholder is narrower by the slack (14 px = one space), by design.  Rows
break differently between placeholder and measuring window on 1 of 52 pages
(page 8, row 34: 18657 vs 18667), the effect of that slack.
Found in `rvt--start-1`: `rvt--prefontify` ran BEFORE `rvt--prepare-geometry`
(which is what narrows the placeholder and calls `rvt--relayout`), so the
pre-pass stamped the document for the placeholder's old width and the stamps
were then discarded.  Now `rvt--prepare-geometry` runs first.  Not run live;
check: `rhc-check-all` right after start (before `rvt-verify-delay` fires:
set it to nil to test) should show 0 unreadable pages.

### Fifth live run (prepare-geometry before prefontify): first table still bad

20:39, `rvt-verify-delay` not fired (table 93 pages = the first-pass table; the
refreshed one has 92): 13 unreadable pages, 19 rows-end mismatches, same
kind as before (page 1 ends at 4068, real row end 4080; "voice.  The" moved
to the next row).  The chain (rows N down, plain end) gives exactly the
starts of the refreshed table (4080, 5894, 7738, 10029, ...), and the second
chain is identical to the first.  The settled layout is stable; the first-pass
table differs from run to run for the same page (4076, 3971, 4068), so the
fits of the first pass see a transient layout (stamps made on first
fontification, "one-word overflow" family) and the reorder did not change it.
`rvt-verify-delay` repairs it.  Harness never shows the first-pass error.

### Start trace (`rvt-trace`)

`(setq rvt-trace t)`, toggle `rvt-mode` off/on, `M-x rvt-trace-show`: the number
of justified spaces in the document at key points (before/after
`rvt--prepare-geometry`, after each prefontify sweep, creation and resizing of the
measuring frame, every few fits) and each call of `font-lock-flush`,
`face-extra--invalidate-cache`, `face-extra-bump-layout-gen`,
`face-extra-vline-invalidate`, `face-extra--schedule-pass3-flush`, `rvt--relayout`
with the functions that called it.  Question it answers: are the stamps made by
the prefontify still there when the first fits run, and what discards or
reschedules them.  Read in the code: `horizontal-layout--window-size-change`
keeps ONE `horizontal-layout--last-avail` per buffer but looks at the first window
of each frame (placeholder 743 px, pages and measuring window 757 px), so size
events of different frames alternate it, bump the layout generation and schedule
a pass-3 flush over that window's range.  Not run live.

### Why an exactly-full justified line overflows (Emacs 30.2 `xdisp.c`, read)

Two rules, both in the line-fitting code (`display_line` ~25526,
`move_it_in_display_line_to` ~10166, which `vertical-motion` uses):

A. **Window with a right fringe (the placeholder, Olivetti windows):** a glyph
   that ends EXACTLY at the right edge (`new_x == last_visible_x`) does not
   fit on a window system frame; it is wrapped ("we can't draw the cursor
   after the glyph").  So a line stamped to exactly the window's pixel width
   (`window-body-width`) is one pixel too wide there, and `vertical-motion`
   wraps its last word: the "one-word overflow".  Needs 1 px.

B. **Window without a right fringe (page windows, fringes 0 0):** in
   `init_iterator` (~3396) `last_visible_x -= continuation_pixel_width`, the
   width of the continuation glyph `\` (`produce_special_glyphs`, face id 0, the
   frame's default font, not the buffer's remapped default: about one frame
   column, 9 px here) is reserved at the right edge.  The usable text width is
   body width minus that glyph; an exactly-fitting glyph is allowed there.

So the placeholder (fringed) and a page window (not) wrap at different
widths for the same `window-body-width`, which is what `rvt--slack` papers
over (measured earlier: 1, 2, 4 px slack changed nothing, 8 px worked).  Exact
values: page limit = page body - c (c = width of `\`); placeholder limit =
body - 1 (strictly less than body).  Stamps made to the placeholder's zone `Z`
fit the page iff Z <= page body - c and break like the placeholder iff
Z <= body_ph - 1.

Proposed fix (not applied): (1) `text-align` avail = `window-body-width` - 1
when the window has a right fringe (all the `avail` sites in
`horizontal-layout.el` 1200, 1484, 1538, 1602 and `face-extra.el` 1564, 2489);
(2) `rvt--slack` = c (measure `\` in the frame's default face) instead of one space.

### Applied: no-special-glyphs and 1 px for fringed windows (harness only)

- Test frame (b17, pgtk): with frame parameter `no-special-glyphs` t, the same
  text in the same-size fringe-less window broke differently in 58 of 200
  rows (first row ends at 128 instead of 123); `\` is 8 px there.  Rule B
  confirmed, and the parameter removes it without a display table.
- `rvt-no-special-glyphs` (default t): page frames and the measuring frame get
  the parameter; `rvt--slack` is then 0 (placeholder = page width).
- `face-extra-window-text-width` (face-extra.el): body width minus 1 px with a
  right fringe (rule A), minus a frame column without a fringe and without
  the parameter (rule B); used for `avail` in `horizontal-layout.el` (4 sites) and
  the line context in `face-extra.el`.  Tests `fe-text-width/*`.
- Harness `rhc-check-all` (97 pages): 0 unreadable, 0 rows-end mismatches, 0 chain
  differences, 0 greedy mismatches, every fit rows-agree.  Not run live.

### Sixth live run (restart, new geometry, refresh off), 21:18

First-pass table (92 pages): 14 unreadable, 18 rows-end mismatches, 89 chain
differences.  The table's early starts (4080, 5894, 7738) are the OLD settled
values (reserve in the page windows); the chain now gives 4093, 5907, 7751
(+13 chars, as `no-special-glyphs` should).  So the first-pass fits still
see the old layout while the same window shows the new one afterwards.
Added: `rvt-stamps-compare` (with `rvt-trace` on when the mode starts, a
snapshot of all justified spaces is taken at the first complete pagination;
the command compares it with the stamps now: counts, pages, examples).

### First trace + stamp comparison (live, restart, refresh off)

`rvt-stamps-compare`: first pagination 18,580 justified spaces, later 18,605;
18,539 identical, 25 differ by 1 px (6 -> 7, pages 47-48), 16 only in the first,
41 only in the later.  So the stamps made during the first pagination are
essentially the settled ones: unsettled stamps are NOT the main cause.
Trace timeline: `rvt--relayout` (placeholder width changed) at 2.05 s
(`prepare-geometry`), fits from 7.4 s (50 pages valid at 17.2 s), then a SECOND
`rvt--relayout` + `font-lock-flush` at 18.41 s, right after the 50th page, i.e. the
placeholder width changed again (all stamps invalid, restamped for the new
width during the remaining fits).  The 14 unreadable pages of the same
session's `rhc-check-all` were all <= 49: the pages fitted before the second
relayout.  During `rhc-check-all` (111-144 s) `rvt--relayout` ran about 50 more
times in bursts (placeholder width flipping, or something resetting its
fringes).  The trace now logs placeholder width changes with the page
window's body, margins, fringes and slack, and the caller lists skip
macro/trace frames.

## First-pagination error: root cause (trace, 2026-12-19)

*Measured* (rvt-trace on, restart): the placeholder was matched to the
first POOL frame's window.  That frame is invisible until a page is placed
in it, so its margin columns (13+13) were still taken at the frame font's
width: body 741 px.  The first ~50 pages were fitted under a 741-based
placeholder.  At 15.95 s, in a redisplay (`rvt--pre-redisplay` ->
`rvt--sync-viewer` -> `rvt--match-placeholder`), the pool window had
become 757 px; the placeholder was changed, `rvt--relayout` flushed
everything and the other pages were fitted at 757.  The measuring frame
(visible, redisplayed) was 757 from the start.  Stamps compared equal
(0 differences) once finished, so it was never "unsettled stamps".

Fix (not run live yet): `rvt--reference-window` returns the measuring
frame's window when shown; `rvt--prepare-geometry` shows it and
`redisplay`s once before `rvt--match-placeholder`.

Window jank (minibuffer, debugger/report buffers): NOT reproduced.
Hypothesis (unverified): a window-configuration change makes
`rvt--on-window-change` -> `rvt--sync-viewer` -> `rvt--match-placeholder`
see another width, and `rvt--relayout` flushes the whole document, each
way.  Fix only after it is reproduced: no relayout while another window
shares the frame; debounce sync behind an idle timer.

### Result of the placeholder fix, and window jank (2026-12-19, later)

*Measured* (trace, restart, verify on): one "placeholder width" change, at
the start (936 -> 757, before the pre-pass), no relayout at 16 s.  The
first pagination's page starts at 10, 20 ... 90 pages (16038, 38028, 58391,
80233, 102630, 126504, 148137, 167209, 188798, 193828) are identical to
the verify refresh's.  The "restart from zero when nearly done" was the
verify refresh (`rvt-verify-delay`), which starts right after completion.
The run took 83 s against 61 s earlier: the owner had switched to another
application (inferred: redisplay of the invisible frames is slower then).
`rhc-check-all` not run on this table yet.

Jank: the owner sees the minibuffer or a tool window inside a page frame,
dividing it.  *Read*: `rvt-trace-show` opened its buffer in the selected
page frame; popup rules use `display-buffer-in-side-window`, which ignores
`unsplittable`.  Why a page frame is selected is not known.  Changes (not
run live): `rvt--heal-foreign-windows` (called from `rvt--on-window-change`)
deletes extra windows in a page frame and restores the document;
`display-buffer-alist` entry `rvt--display-entry` redirects to the main
frame while one of our frames is selected; `rvt--on-select` returns the
selection to the placeholder (idle 0); the measuring frame's key no longer
contains the viewer height (a popup changing it caused the "measuring
frame: resizing" lines at 125 s and 136 s), its position is set apart.
Trace lines: "foreign window in a page frame", "display-buffer ... redirected",
"selection was on frame ...".

### Stale table after a display-only change (2026-12-19, owner's live run)

`rhc-check-all` found the table at 92 pages with starts 3787, 5683, 7178 ...
while a fresh chain gave 91 pages with the earlier starts (4093, 5907,
7751 ...).  Cause (the owner's account, consistent with the numbers; not
yet confirmed by a refresh): `org-block-appear-mode` was toggled off and on.
Off, every `#+begin_`/`#+end_` line is a visible row, so pages hold fewer
rows and the table was refitted shorter; on again, only display properties
changed, so nothing refitted it.  The page table is invalidated by buffer
text changes only.  Display-only changes (org-block-appear reveal near
point, org-cite-appear, folds, overlays) do not reach it.  Idea, not
designed: have pagination observe the layout generation
(`face-extra-bump-layout-gen`) or an observation-core event for rows whose
height changed.  The owner also expects block-appear to be replaced, as it
changes layouts constantly; modelling its rows is not worth it for now.

Row model (probe `test/row-height-check.el`, not yet confirmed live):
`rhc--face-ad` now uses `font-at` on a string, since `face-font` ignores
buffer face remaps (heading number strings measured 24 against 22);
overlay strings, display strings and `(raise N)` are counted;
`rhc-explain-line` dumps a line's pieces.  The first raise model gave 27
for footnote rows measured 23.

## Height estimates for the unpaginated tail (2026-12-20, harness only, not run live)

Goal: the pages after the paginated frontier get real starts instead of the
average-length guess, without laying the document out.  Switch:
`rvt-estimate-from-heights` (default nil).  Module `pagination-heights.el`.

### Design

- **Row model.**  A row's height is predicted from a signature
  `(SPACER BLANK ASCENT DESCENT SPECIAL)` (spacer from `line-prefix` /
  `wrap-prefix`, face ascent/descent, flags for display/overlay strings).
  A seed formula gives the first guess (`max(spacer, asc+desc)`, blank rows
  ignore the spacer); a per-buffer signature cache then learns the
  *most frequent* measured height per signature (policy `mode`).
- **Units.**  A unit is the rows of one logical line.  Stored as text
  property `pagination-heights` on its first character: `(GEN WIDTH SIGGEN
  INV LEN MEASURED ROWS HS OFFS)`.  HS = row heights (integer, `(FIRST . REST)`
  or vector), OFFS = offsets of rows 1.. from the unit start.  Row starts
  are stored so that a page that starts or ends mid-paragraph needs no
  layout.  Estimated units go stale when the signature cache is relearned
  (SIGGEN); measured units do not.  Edits clear the line and its
  neighbours; a layout generation or width change stales everything.
- **Row ends** come from face-extra line records when intact, else one
  `vertical-motion` (~1.1 ms).
- **Pages.**  `pagination-heights-estimate-starts` adds whole units while
  they fit, then breaks inside the unit by rows.  Time-limited
  (`pagination-heights-estimate-seconds`, 0.04).  `pagination.el` calls it
  through `pagination-estimate-function` in `pagination-extend-estimates`
  and fills the rest with the old average.
- **Delivery in rvt.**  A sync estimate with a 0.01 s budget, plus idle
  slices (`rvt--heights-prime`, `rvt-heights-slice` 0.15 s) that finish the
  cold computing, and `rvt--work` calls a slice after each background fit.
- **Learning.**  `pagination-heights-learn-rows` (from every rvt fit and from
  the `pagination-rows-read-functions` hook) compares measured rows with the
  estimate, teaches the signature cache and stores the page's units as
  measured.

### Debug option: poorly estimated rows

`(setq pagination-heights-debug t)`.  Every row whose estimate differs from
the measured height (and every unit whose total differs) is logged to the
ring `pagination-heights-log` (`pagination-heights-log-max`, 300) and, if
`pagination-heights-log-file` is set, appended as one line per entry.  Entry
keys: `:kind row|unit :page :start :end :text :sig :est :measured :diff
:source learned|seed`.  `M-x pagination-heights-report` groups the log by
signature and lists ambiguous signatures (same signature, different
measured heights).  Those are the cases to compensate for (a new signature
feature, or a correction rule).  With the switch off nothing is logged;
counters (`pagination-heights-stat`) still count.

### Results (harness, 97 pages, measured)

- From an exact frontier a full-deadline estimate gave exact tail starts on
  100% of pages at four snapshots (92/92, 84/84, 66/66, 36/36); pages seed
  model only, cold cache: 96/96 exact from exact starts.
- Policy `max` (bias to the tallest) was exact on only 52/96; `mode`
  96/96.  `mode` is used.
- Learning log: 0 poorly estimated rows in 3560 learned (14 signatures) on
  the test document, so there was nothing to analyse.  The earlier probe
  saw ambiguous signatures around the footnote region of one document
  (blank rows 26 vs 19); the debug log is how to see them live.
- Cost: cold ~3 ms per unit, ~60 ms per page, once per document (units are
  then kept).  Eager full pagination: 99 s with the estimator on against
  73 s off (estimator 17 s over 292 calls, learning 5 s over 139).  So when
  the whole document is paginated at once the estimator is a net cost; its
  value is the tail the scrollbar and page count show *before* the
  pagination reaches it.
- Tail in the table at snapshots: first ~18 pages exact at valid=31 and 61
  (0 with the switch off); at valid=5 and 13 the table tail was still
  average-based (0 exact) because the cold computing had not finished.
- Final table with the switch on: 0 unreadable, 0 chain differences, 0
  window-start moves, 0 rows-end mismatches (same as off).

### Known gaps

- Display-only changes (org-block-appear reveal, folds beyond the
  invisible-at-start flag, overlays, org-cite-appear) leave stored units
  stale until the line is edited or the layout generation bumps.
- Forced page breaks, widow/orphan control and keep-together are not
  modelled.
- Not run live; only in throw-away harness windows.
- Open: default on or off; whether priming should wait for idle when the
  whole document is paginated eagerly anyway.

## Lazy pagination: estimate everything, render near point (2026-12-20, harness only, not run live)

Owner's goal: rendering a page is expensive, so the start and the
background work should not render pages to find page breaks.  Switch:
`rvt-estimate-pagination` (default t since 2026-12-20; implies `rvt-estimate-from-heights`;
needs `rvt-measure-frame`; takes effect on `rvt-mode` on).

### What it does

- **Start.**  After the pre-fontify pass (still needed: row heights need
  faces and spacing stamps) the whole table is estimated from row heights,
  with no time limit (`rvt--paginate-estimated`).  No page is fitted: no
  `rvt-initial-pages`, no `rvt--paginate-to` point, no full pass.
- **Lazy table** (`pagination-set-lazy`).  `valid` stays 1 (only the start
  of page 0 is exact).  Everything else is a displayed estimate.
- **Observation corrects.**  `pagination-observe-fit` on a page past the
  frontier of a lazy table (`pagination--observe-estimated`): ends at the
  next start -> `same`/`metrics`; ends elsewhere -> `corrected`: the next
  start becomes where it ended and the starts after it are estimated again
  from there (`pagination-extend-estimates table FROM`, which keeps the
  row count and height of pages whose start did not change).  Page ends
  at the document end -> later pages dropped.
- **Nothing rendered ahead.**  `rvt--wanted` is nil, so no background
  fits, no settle pass, no `rvt--ensure-exact` / `rvt--paginate-to` on
  cursor movement, `rvt-goto-page` just goes to the estimated start.  Only
  the pool frames render (pages in view plus `rvt-prefetch-pages`).  The
  footer keeps its `~`; the "(n)" frontier number is hidden.
- **Learning propagates.**  When what a displayed page showed changed the
  height model (`pagination-heights--sig-gen`), an idle timer estimates the
  table again from the frontier (`rvt--lazy-reestimate`); pages whose start
  moves are re-placed and read again by the usual cascade.  Stale
  estimated units are priced again from their stored row boundaries
  without layout (`pagination-heights--reprice`).
- **Edits.**  `rvt--after-change` forgets the edit page's metrics (its
  window was sized to the old height and could not show a row the edit
  made room for; measured: the page ended one row short and the table
  followed it) and marks the page dirty; after the idle delay
  `rvt--lazy-refresh` estimates the starts after it again (only edited
  lines are laid out again; the edited text is fontified first,
  `pagination-heights--compute`) and asks for another reading.  A
  correction also schedules up to 3 re-readings in 5 s
  (`rvt--lazy-verify-later`).
- **Guard against runaway tables.**  A lazy table estimated from its first
  page with an estimator that gives nothing used an average page of 1
  character (a page count of 1216 was seen in a harness run); it now uses
  the average of the old starts.

### Results (harness `/tmp/rvt-b21.el`, 97-page test document, point at 33%)

All measured on the harness machine at the time; absolute times vary a
lot with the load of the machine (the same classic pagination took 73 s
in one run and 20 s in another), so compare within a run.

- Start: 4.9 s in all, of which pre-fontify 2.3 s and the whole-document
  estimate 0.9 s (cold).  Classic start (8 pages + pages up to point,
  same run conditions): 5.3 s, then 97 fits (8.4 s of measuring-frame
  time, 20 s wall) in the background.  Lazy: 0 fits.
- The initial estimate equalled the exact table (a later `rvt-refresh`):
  97 of 97 starts.  After visiting pages 60, 90 and 30: still 97/97, 0
  corrections, 12 `metrics`, 12 `same` observations.
- After inserting a 14-sentence paragraph on page 31 and waiting 8 s: the
  table equalled the exact one on 98 of 98 pages (0 mf fits).  Before the
  forgetting of the edit page's metrics: 85 of 98 (13 pages one row off).
- Deliberately wrong model (every seed height +1 px; `RVT_BIAS=1`): start
  count 102 instead of 97; after the visits 98.  Pages whose row
  signatures had been learned were right, others off by rows (page 30
  start 53314 against 53836).  So an unlearned signature that is wrong
  stays wrong until a page using it is shown.  Not a realistic error
  (the seed model matched on the real document), but it is the failure
  shape: errors sit in pages never shown, and the shown page is corrected
  against its own start, not against the true flow from page 0.
- Classic mode (switch off) still passes `rhc-check-all`: 0 unreadable, 0
  chain differences.
- Tests: `test-pagination.el` 61 (9 new lazy ones), `test-pagination-heights.el` 43.

### Known gaps / open

- A page seen only from an estimated start is a valid page but may not
  be the page a full flow from page 0 would give, if an earlier,
  never-shown page was mis-estimated.  A model that is exact makes this
  moot; ambiguous signatures (page 11 of the probe document) are where it
  would show.
- `pagination-heights-debug` logs the misestimated rows, which is how to
  find such signatures.
- Estimating cold costs about 1 ms per row (layout + features); a text
  scale or width change stales every unit, so the next estimate is cold
  again (about a second for 100 pages); the budget
  `rvt-lazy-estimate-seconds` (1.0) cuts it and the average fills the
  rest until the next correction.
- Page 31 correction path was exercised in the harness once (the edit
  case); the unit tests cover the arithmetic.
- `rvt-refresh` still fits every page exactly (blocking).
- `face-extra-render-ahead-mode` (the owner's config) is separate and
  untouched; it fontifies ahead, it does not paginate.

## Point, focus, cursor and the window-start rewind (2026-12-20; owner-checked live except where noted)

### Point and focus model

- The document's point is the buffer's point, held by the selected
  *placeholder* window.  Page frames are `no-accept-focus`;
  `handle-switch-frame` is advised to drop switches to our frames;
  pre/post-command hooks reclaim the selection (with a circuit breaker).
  Focus goes back to the main frame in `rvt--stop`.
- The page that holds point has its window point set to point
  (`rvt--sync-cursor`); other pages park theirs at their start.

### Cursor

- Phantom box on the first character of the page below the holder: for a
  non-selected window, `get_window_cursor_type` (`xdisp.c`) returns any
  `cursor-in-non-selected-windows` value other than `t` without looking at
  the window's own cursor type.  Fix: that variable is set buffer-locally
  to `t`, and the window's own `cursor-type` does the choosing.
- `rvt-solid-box-cursor` (default t): an overlay (`rvt--cursor-ov`,
  limited to the holder window) paints the character at point in the
  cursor colours; a `(bar . 1000)` cursor at EOL / invisible / display
  text; hollow box otherwise.  The cursor is full row height (glyph strings
  are `row->height` tall); that cannot be shortened.

### Window-start rewind (read in `xdisp.c`; workaround live-checked)

- Symptom: a page that starts in the middle of a paragraph shows the
  previous page's last rows at its top.  The first row is the row holding
  point on the previous page and follows point up and down; once point
  passes the paragraph's first character the page snaps back.
- Cause (read): `redisplay_window` calls
  `compute_window_start_on_continuation_line` whenever
  `windows_or_buffers_changed` is non-zero (before the force-start check,
  so forcing the start does not help).  For a window whose start is
  mid-line it picks the row start closest to the old start that is not
  after PT, and PT there is the *buffer's* point (the document's point),
  not the window's.  Point earlier in the same logical line therefore
  moves the start to point's row; point before the line leaves it alone.
- What flags the windows: `wset_redisplay` on a non-selected window,
  `bset_redisplay` (overlay moves in a buffer shown in two windows),
  `force-window-update`, `select-window` without norecord, and others.  In
  practice every point move.  Not preventable here.
- Tried and failed: re-setting the start with force before every redisplay
  (it is rewound again at the next one).
- Workaround (`rvt--mask-sync`, `rvt--rewind-bol`): while point is in a
  page's first paragraph before the page's start, an overlay with the
  `window` property (`invisible` `rvt-hidden`, added to
  `buffer-invisibility-spec`) hides the text from the paragraph start to
  the page start in that window only.  Whatever row Emacs starts the
  window at, the first visible row is the page's.  Removed when point
  leaves; `mask page N` lines in the trace.  The existing heal
  (`rvt--heal-start-p`) restores the start afterwards.
- Known artefacts (owner accepts for now, as a reminder it is a
  workaround): a one-space indentation before the first displayed row
  (the row begins in the hidden text and the line-prefix / wrap-prefix
  logic at the start of the row; cause not examined); with fast point
  movement the hidden rows show briefly before the mask catches up
  (the mask is updated in `pre-redisplay`, so a redisplay that does not
  reach it, or point moving between it and the rewind, shows them);
  hanging-indent paragraphs may use the first-line indent for the first
  row while the mask is on.
- Ideas for removing it: find why the first row is indented and fix the
  mask; or keep point out of the rewind by not setting the holder's
  window point (overlay cursor only); or start such pages at the
  paragraph start and hide the earlier rows with a mask permanently.
- `rvt-debug-page-points` (TEMPORARY, default t) traces page windows whose
  start or point differs from the table, as `pre-redisplay(...)` lines in
  `rvt-report`; remove it when the rewind is settled.

## Row-height estimator accuracy (2026-12-21; read in `xdisp.c`; measured in the owner's live runs; fixes batch-tested only)

Goal: the estimator should hit each row the first time (cold start).  Page
misses are the result of row misses, so only rows are tracked.

### Tooling (`recycler-test.el`)

- `rvt-accuracy-run` (from the document's Org buffer): stops the viewer,
  resets the learned table and font cache (`rvt--reset-learning`;
  restarting `rvt-mode` does NOT clear them), turns the debug log on, tours
  the document with an idle-timer chain (`rvt-tour`), and writes
  `/tmp/rvt-run-YYYYmmdd-HHMMSS.txt` (`rvt-run-directory`).  The report has
  accuracy, page misses, per-signature row misses, an `rvt-explain-row`
  breakdown of the worst row of the three worst signatures, the learned
  table, and the log.  Log entries carry `:point` (the document's point
  during the read).
- `rvt-explain-row` shows the row as it is NOW, not as it was when measured.
  Cursor and reveal modes can make the two differ.

### What the display engine does (read, `xdisp.c`, Emacs 30.2)

- Row height = max ascent + max descent over the glyphs, separately.
- `(raise F)`: shift = truncated F x the glyph's font height; a raise adds
  to the ASCENT only, a lowering to the DESCENT only.
- A face with `:overline` adds `overline-margin` (default 2) to the ascent.
  `:box` adds its thickness to both (not handled; no theme face uses it).
- `handle_line_prefix` runs at the start of a row after the iterator has
  skipped invisible text, so the prefix is that of the FIRST VISIBLE
  character, not of the row's first character.  It is `wrap-prefix` only
  when the iterator has `continuation_lines_width > 0`, else `line-prefix`.
- A prefix string is drawn on the (remapped) default face plus its own
  `face` (`push_prefix_prop`, `base_face_id`).  A width-only
  `(space :width N)` glyph takes the HEIGHT OF THAT FONT; so a prefix with
  a taller face makes the row taller than its text.

### Fixed in the estimator (batch-tested; not yet run live)

- Raise/lowering: ascent only / descent only (footnote labels).
- Overline margin on the ascent (org-level headings measured 24, were 22).
- Prefix looked up at the first visible character (a row that starts with
  hidden text, e.g. the title row at position 1, was read as having no
  prefix; the spacer at the first visible character made it 30).
  The title row stopped missing after this (run 073741).

### Tried and refuted: width-only prefix glyphs take their face's font

Read in `produce_stretch_glyph`: a `(space :width N)` glyph is as tall as
its face's font, and a prefix string is drawn on the remapped default plus
its own face.  I added that to the estimator.  Run 073741 refuted it:
footnote rows with the prefix `(space :width 4)` on
`horizontal-layout-margin-face` were estimated 18 (the face's font as
`font-at` reports it, 14/4) and measure 15, 154 times.  Removed again
(test `ph/features/width-only-prefix-adds-no-height`).  Probable reason
(inferred): `font-at` on a bare face symbol gives the global default
font, not the buffer's remapped one (floor size), so the estimate for a
face that sets no font attributes of its own is wrong for any glyph whose
real base face is the remapped default.  The estimator uses one font per
face symbol and ignores what it is merged onto; see "Open".

### Formatting bugs (TO FIX in the formatting code)

1. **Prefix strings carry `horizontal-layout-margin-face`** rather than
   the face of the line they are on.  No measured effect on row height (see
   above), but it is the wrong face; change it (footnotes certainly,
   probably everywhere) so a prefix glyph can never differ from its text.
2. **Titles do not render as intended** (owner): they are not centred and
   are probably smaller than they should be.  Not examined yet.  Related:
   the title row (`#+title:` line, hidden start) gets a `line-prefix`
   spacer (30) on its first visible character, so it is 30 px high.

### Open (not fixed)

- Learner counts the same row once per read: page 0 is read several times,
  so one row (the title row) can cast several votes and a first-seen
  outlier needs as many later samples to be outvoted.  Idea: one vote per
  row position (or per read generation).  Inferred, not verified.
- Run 073741 (1632/1663 rows, 98.1%; 34/34 pages): the remaining
  misses are mostly one pattern around footnotes that follow a quote:
  the last (short) row of a footnote measures 23 (est 15), the next
  footnote's first row 22 (est 23) and the blank row after it 30 (est 22),
  e.g. rows 23941 / 23963 / 24036.  +8, -1, +8: the 8 px is the paragraph
  spacer minus body height, so something adds ~8 px to ascent on those
  rows.  Not explained; `rvt-explain-row` shows the row after the fact and
  nothing odd.  Next step: capture the explanation at the moment of a miss
  (a hook in `pagination-heights--learn-rows-1`) instead of afterwards.
- Blank row 30 vs 22: 6 of 185 blank rows; same pattern as above.
- Footnote first rows with a cite overlay: 23 estimated, 22 measured (2 of
  ~50); not explained.
- Cursor face (colour-only plist) makes the estimator use the default font
  for that run (transient).
- Hypothesis "misses are rows near the cursor (reveal modes)": checked in
  run 070248 with `:point` in the log; refuted (14 of 15 misses are
  700-7000 characters from point).
- Results: cold run after overline+raise fixes 2178/2232 rows exact
  (97.6%); next run (shorter tour, 29 pages) 1355/1370 (98.9%).

### Row-height misses: cause found, session stopped (2026-12-21; measured in the owner's runs; read in `xdisp.c`/`window.c`)

Parked until the one-word-overflow bug (AGENTS.md "Justify stamps cause
one-word overflow") is diagnosed.

- Most remaining row misses were NOT height errors.  `pagination-heights`
  paired the Nth row of its own list with the Nth bottom of
  `window-lines-pixel-dimensions`; where its row list differed from the
  window's rows (an end one word off) every row after got its neighbour's
  height, so misses showed only where heights change (30 px blank rows
  before body text, footnote label rows, the row before a label).  Measured
  on the page-7 trio: each measured height equals the estimate for the row
  below.
- Fix made (estimator side): `pagination-heights-learn-rows` takes row ends
  from a fresh `vertical-motion` (`pagination-heights--fresh-ends`), not
  from face-extra's stored line records.  The estimating path still uses the
  records.  Batch tests pass; the long tour after it was not completed
  cleanly (short runs: 0 page misses, 98.6% rows).
- Why the ends differed: the stored record (`text-align--intact-end`) is
  one word longer than a fresh layout in the same window (e.g. dropped text
  "l'Ancien ", "and ", "spectacle, "), on ordinary justified lines with no
  overlay string; 9 of 42 rows on page 2.  Stamps are all inside the shorter
  row.  That is the one-word-overflow bug, not citation-overlay staleness
  (which I first inferred; refuted: `org-cite-appear` already requests a
  reflow and the line hash already covers overlay before-strings).
- Open: why the stamped line wraps a word early in the measuring window.
  Windows on the buffer in that run have two widths, 757 px and 741 px
  (`rvt--page-check` prints them), and stamps are text properties shared by
  every window; the hash uses only `get-buffer-window`'s width.  Not
  established as the cause.  The other candidate is the 1 px at the wrap
  threshold.
- Tooling left in place: `pagination-heights-page-check-function` and
  `rvt--page-check` (section "row alignment of the pages that had a miss"
  in the run report): for each page with a miss, whether the window's rows
  are our rows, and each row whose stored record differs from a fresh layout.
- Footnote definition label: new face `org-footnote-extra-definition-label`
  (0.8) and `org-footnote-extra-definition-raise` (0.2), because the number
  at 1.2 / raise 0.3 made the first row of every footnote taller (visible gap
  between consecutive footnotes).  The estimator read it correctly (65 of 66
  label rows).  Owner confirmed the look.
- The margin-prefix-face change (prefix strings wearing the text's face) was
  tried and reverted; it did not affect the spacing.

### One-word overflow on footnote definition rows: FIXED (2026-12-21; measured, harness; thesis run measured; commit `11a6f05`)

The row-pairing errors above came from this.  Cause: `[fn:` is invisible,
so redisplay starts a definition row at the first VISIBLE character (the
label digit) and takes `line-prefix` from there.  Only the `[` carried
`horizontal-layout-suppress-line-prefix`, so the margin prefix showed on the
label row: body text started 9 px further right than
`window-text-pixel-size` says (x 41 against 32), the justify stamp
over-distributed slack, and the last word wrapped down.  Fix: mark the whole
`[fn:N]` label (`org-footnote-extra--fontify-definitions`).  Reproduced on a
footnote-rich copy of `test/scrooge.org` (9 of 157 justified rows differed,
all first rows of definitions; 0 of 167 after).  Test:
`test/test-org-footnote-extra.el`.  Not fixed: stamps are shared by windows
of different widths (separate limitation, see `AGENTS.md`).  The recycler
harness (`/tmp/oneword-rvt.el`) spins at 100% CPU on the footnote-rich
document and never finished; cause unknown, the real thesis run is fine.

## Status: estimation-based pagination called stable (2026-12-21; owner's decision)

Thesis tour after the fix (`rvt-accuracy-run`, 108 screens, 69 s): 32/32
pages ended as predicted, 0 corrected, 0 page misses, rows 1367/1387 exact
(98.6%).  Remaining 20 row misses, parked:
- 9 rows: the first row after a `#+end_quote` (est 30, measured 22, always
  +8).  The row starts on the hidden end line, the paragraph's spacer is on
  the first VISIBLE character.  *Inferred:* the hidden text includes a
  newline, so redisplay does not use the prefix of a character reached
  mid-row; unlike the footnote label case, where it did.  Owner's decision:
  refactor `org-block-appear` first, then look again.
- 5 rows: footnote label rows / footnote text with a citation overlay string
  (est 18 vs 15, 3 px), `(display)` rows 15 vs 16, 1 px footnote-final rows.
- 1 candidate pairing shift (page 43, rows 151422 and 151477: each measured
  value equals the estimate of the row after it); not confirmed, the
  row-alignment section only runs for pages with a miss.
- Ignored by decision: the "【Annotation】#[[id:" rows.

### Where the `pagination` plan stands

| Step | State |
|---|---|
| 1 page table (`pagination.el`) | done |
| 2 observation core, pagination as first observer | done |
| (added) estimates for the tail, lazy pagination near point, `pagination-heights.el` | done, now called stable |
| 3 `^L` as a break event (`pagination-break-sources`, `page-delimiter`, hidden delimiter line) | FUTURE FEATURE (owner, 2026-12-21: not needed yet; no code) |
| 4 `break-before` / `break-after` synthetic properties (pass 1, stamps `pagination--break`; level-1 headings in the style plist) | FUTURE FEATURE, same mechanism as step 3; do together (no code) |
| 5 measuring frame as the fitter | done (`rvt-measure-frame`, default t) |
| 6 layout-window hook (several widths) | not needed until a second width exists |

Not modelled by the estimator either: forced breaks, widow/orphan, keep
together (listed under "Height estimates ... Known gaps").  The estimator
must learn the forced-break events too (an estimated page that contains a
`^L` or a `break-before` ends there).

Other open items, from the TODO list and this session:
- Per-page headers and footers as real content (TODO 1).
- `rvt-scroll-style` `wp` unfinished (phantom cursor at the start of each
  page that scrolls in), TODO 2.
- Window narrower than the page / split windows / several documents (7);
  `face-extra` with several windows on one buffer (8): stamps shared by
  windows of different widths is a real, unfixed limitation.
- Robustness: text-scale, theme change, monitor change, non-pgtk (9);
  desktop colour following the theme (11).
- Pixel-accurate page margins (6; also owner's TODO: margins in pixels, not
  columns).  DONE 2026-12-21, harness-checked only (not run live, not
  committed yet): the page windows' left/right margins are now persistent
  window FRINGES in pixels (`rvt--margin-px`, `rvt--apply-window-margins`),
  the `fringe` face of the page frames is painted in the page colour.  They
  were window margins in whole columns, each off by up to half a column (about
  4 px).  The test document's margins were exactly 12 columns = 96 px, so
  nothing moves there; a document whose margin is not a whole number of
  columns now gets its exact value.  Harness: 7 windows, page windows
  fringes (96 96), body 620 px as before, 6878 sampled justified lines, 0
  mismatches.  Side effect wanted by the owner: fringe indicators (diff-hl,
  flymake, ...) now show in the page side margins; at export time disable
  the packages that add them.  Seen in a page export (both old and new
  code): the header-line title starts at x=193, twice the margin; the page
  number was not visible in the exported page.  Not looked into.
- Promote `recycler-test.el` out of the `rvt-` prototype (10); the recycler
  has no ERT tests, only throw-away harnesses.
- Learner: one vote per row position (first-sample pollution); title rows
  not centred / too small (owner's list).
- Page-bottom footnotes: DESIGN DECIDED (2026-12-21); step 1 (the page fit
  keeps room for the notes) IMPLEMENTED behind `rvt-footnote-zones`, the
  footnote windows themselves are not; see "Page-bottom footnotes" below
  and "Footnote-aware page fit".  The old overlay "footnote zone" design
  in `AGENTS.md` is superseded.
- Performance work is deferred by the owner until the module is functionally
  stable.

## Page-bottom footnotes (design decided 2026-12-21; spike done, nothing implemented)

**Decision (owner): footnote windows, footnotes in a trailing section.**
Each page frame gets, below its body window, a footnote window (or several)
showing the definitions of the notes referenced on that page, as live views of
the SAME document buffer (the definitions sit in a trailing `* Footnotes`
section, so body pages never reach them).  Rejected: physically moving
definitions to page bottoms (lazy-on-render, ephemeral, with a continuation
mark for broken paragraphs and notes).  Its remaining costs, after the owner's
point that moves can be lazy (only on pages being rendered): the buffer is
edited on scroll (modified flag, undo, save-time restore), our own moves look
like edits to the pagination table, moved text is refontified and restamped,
two kinds of continuation mark, and continuation is much simpler with windows
(a window that starts at a mid-note row).  Owner's idea for a split note's
continuation, kept for the record: the first half ends with a reference
`[fn:5b]` to a second definition that holds the rest, the tag hidden.

**Pagination (not circular).**  Measure a full-page-high window once (the rows
are a superset of any page), then walk the rows: add each row's height; a row
with a footnote reference adds the cached height of that note (plus the
separator for the first); stop when the next row would overflow.  Note heights
depend only on width: measure once, cache by content.  A note that does not
fit is cut at a row boundary; the rest is carried over and takes the top of
the next page's footnote zone.  The estimator does the same with estimated
heights.

**Spike (harness, throw-away `emacs -Q`, `/tmp/fw-rvt.el`, doc
`/tmp/scrooge-end.org` = `scrooge-fn.org` with its 83 definitions moved to a
trailing section; measured).**  A child frame like a page frame, two windows
on the document buffer (body window over a footnote window):
- Exact pixel sizes work: `(let ((window-resize-pixelwise t))
  (split-window w1 (- w2-total) 'below t))`.  WITHOUT binding
  `window-resize-pixelwise` the split snapped to multiples of the character
  height (17 px; errors of up to 8 px, a visible sliver of the next row).
  Exact: body 765/765, 666/666, 793/793; notes 66/66, 158/158, 45/45.
  Resizing an existing split by ±37 px, 40 times with a redisplay each: 0
  inexact, 0.039 s each (including the redisplay).
- No sliver: `pos-visible-in-window-p` of the next body row and of the next
  note is nil when the sizes are exact.
- A header-line or mode-line cannot be smaller than a text line (about 17
  px): a 2 px "gap" line came out 17 px.  So the slack between the last body
  row and the zone (under one row) goes into the bottom margin line (zone
  floats up by it), and the separator is a fixed 20 px header line of the
  footnote window.
- The note window renders as the body does (same faces, hanging indent,
  justification): 0 of the sampled justified rows differed from a fresh
  layout in either window (few rows: most notes are one row).
- A window started mid-note (the second visual row of a long note) draws that
  row with the hanging indent (x = 32 px, the same as in a window started at
  the note's beginning), so continuation by `window-start` works.
- Hiding the trailing section from the last body page: an overlay with
  `invisible` `rvt-hidden` and the `window` property (the mask mechanism
  already in `rvt--mask-sync`) leaves that window blank below its last row
  while the note windows still show the definitions.
- Images viewed: notes at the page bottom in the right style, blank where the
  section was hidden, continuation row indented.

**Separator and blank rows (spike 2, 2026-12-21; harness, measured).**
Decided (owner): the separator is a header line of the footnote window;
blank rows between notes are hidden, not removed (`org-footnote-normalize`
writes each definition as newline, text, newline, i.e. a blank line between
definitions, so removing them would mean overriding it).
- A rule drawn as a stretch glyph with `:height 1` does NOT make a 1 px
  rule: the glyph's background fills the whole header row (8 px header: 8
  red rows).  A 1 px rule is a face `:overline` on a header-line stretch
  glyph: `(propertize " " 'display '(space :width (W) :height (H) :ascent 50)
  'face '(:overline COLOR :background BG))` gave exactly one pixel row, W
  px wide, at the top row of the header (Emacs 30.2 pgtk, `pgtkterm.c`: the
  overline is a 1 px rectangle at the row's top, drawn for stretch glyphs
  too).  The header line starts at the window's left edge in this test (rule
  x from 1, not from the 96 px fringe), so a left spacer of the margin is
  needed.
- The header line's minimum height is the height of the `header-line` face's
  font.  With `header-line` `:height 20` set on the frame: 8 px and 6 px
  headers were exact; 4 px came out 5 px (a sliver: the body was then 1 px
  short).  Use at least 6 px with that face, or measure
  `window-header-line-height` and size the split from it.
- Blank rows: the blank line's newline carries a face that makes its row 19
  px (a text row is 14 px).  Hiding it: `face (:height 0.1)` on that newline
  gives 2 px rows (zone 122 px for notes 1,2,3,4,6,7); `invisible t` on it
  removes the row (zone 110 px).  Both keep exact sizing.  Needs a real
  implementation that survives font-lock (`font-lock-face` or a keyword in
  `org-footnote-extra`; plain `face` is stripped by refontification).
- Zone height: read it from the pixel row of the next note
  (`posn-at-point` y of the first position past the zone in a tall window),
  NOT from counting `vertical-motion` rows: with invisible blank newlines
  the count was one row too many (the next note showed at the bottom of the
  zone).
- Order of notes in the test file is 1,2,3,4,6,7,5 (the scrooge file), so
  "zone = definitions between D(1) and D(5)" covered six notes.

**Not tested / open.**  The cursor and point (point in a note: the holder
window is the note window, the page must stay; needs the position -> (page,
note window) map and the overlay cursor in note windows); `window-min`
effects with very short zones (smallest zone in the test was 45 px); several
note windows per page (the test used one window per zone: consecutive
definitions share one, a gap in the numbering needs another); pool recycling
with the extra windows; whether page windows really never show rows past
their page (only the last page was masked); what pass 3 stamps for rows of
the section that no placeholder view reaches (the spike prefontified the
section with `jit-lock-fontify-now` and found stamps); interaction of the note
windows with `rvt--heal-foreign-windows`, `rvt--on-window-change` and the
measuring frame; the estimator and the pagination fit with a footnote cost;
nested notes and orphan or multiply referenced notes.

## Footnote-aware page fit (2026-12-21; implemented behind `rvt-footnote-zones`, default nil; batch- and harness-checked, not run live)

What it does: pages end earlier so each keeps room for the notes first
referenced on it.  The notes are not displayed yet; the room shows as blank
space between the last row and the bottom margin (footnote windows come
next).  No trailing `* Footnotes` section, or the option off: nothing changes.

**Pieces**
- `pagination-footnotes.el` (new, standalone on `pagination-heights`):
  index of the buffer (section = last heading `org-footnote-section`; a
  non-trailing section disables the feature), validated by
  `buffer-chars-modified-tick`: definition starts (`^[fn:LABEL]` in the
  section) and the position of each label's FIRST reference in the body
  (`[fn:LABEL]` not at BOL; `[fn::...]` and `[fn:x:...]` ignored).
  `pagination-footnotes-zone win beg end` = separator
  (`pagination-footnotes-separator-px`, 8) + the heights of the notes first
  referenced in `beg..end`, 0 with none.  A note's height = its definition's
  units in the layout window (`pagination-heights--unit`), memoised per
  (tick, width, signature generation); blank lines between definitions count
  `pagination-footnotes-blank-px` (0: they will be hidden in the note window).
- `pagination-heights--page-end`: new buffer-local hooks
  `pagination-heights-zone-function` (rows taken so far + zone must fit the
  budget, checked per unit and per row) and `pagination-heights-end-function`
  (the paginated text ends there).  The first row of an empty page is always
  taken (a row with more notes than the page holds is not split; no cut notes
  and no carry-over yet).
- `pagination-end-function` (pagination.el): `pagination--doc-end` is the end
  of the body, so the last page ends where the section starts.
- recycler: `rvt-footnote-zones` (needs lazy pagination); `rvt--page-h` of a
  page with no recorded height is the estimate's row height
  (`rvt--footnote-page-h`, from `pagination-heights--page-end`), NOT the whole
  budget, otherwise the window would show one more row whose notes nothing
  reserved and the observation would move the next start (observation and
  estimate then agree: a fixpoint).  `rvt--tail-mask-sync` hides
  [body-end, point-max) in the window showing the last page.

**Checks** (batch: `test/test-pagination-footnotes.el`, 13 tests; the 61
`test-pagination` and 49 `test-pagination-heights` tests still pass.  Harness
`/tmp/pf-rvt.el` on `/tmp/scrooge-end2.org` = the test doc with its 83
definitions in a trailing section, nothing after it, each label referenced
once; measured):
- note heights: estimate vs the pixel distance between consecutive
  definitions in a tall window, 40 notes, 0 differ (blank unit 19 px counted
  as such for the check);
- no page has rows + zone over the budget (all pages);
- page count 107 without zones, 106 estimated / 107 after touring with zones
  (the estimate is slightly off somewhere: one `corrected` observation during
  the tour, not looked into);
- touring 14 pages: each displayed window's body height = `rvt--page-h` =
  recorded height, window end = next table start (stats: fitted 1, corrected
  1, metrics 4 after the first observations, same 8; earlier touring of 30
  pages: corrected 0);
- last page: window end = body end, tail mask present, section not shown.

**Known gaps / next**
- Footnote windows (the display), point/cursor in a note, several notes per
  page frame, cut notes with carry-over, hiding blank rows between notes.
- Eager (non-lazy) fit paths (`rvt--mf-fit`, `rvt--fit-page`, `rvt-refresh`)
  ignore zones; the option needs lazy pagination.
- A page whose first row has more notes than fit goes over budget.
- A section that is not the last heading (e.g. text after it) disables the
  feature silently.
- The test doc `/tmp/scrooge-end.org` had a `Local Variables` block and a
  `* PREFACE` heading after the section; use `scrooge-end2.org`.

## Footnote windows (2026-12-21; implemented behind `rvt-footnote-zones`; harness-checked, not run live)

What it does: each page frame that has notes gets a second, child frame
holding the notes of the page at the bottom of its text area, below a rule.
The note frame is a live view of the document buffer (so it renders exactly
like the section, edits in it are edits of the document).  Not committed
(owner: "no don't commit").

**Design (child frame per pool slot, child of the PAGE frame)**
- Slot vector is now `[FRAME PAGE START X Y KEY NOTE-FRAME NOTE-KEY]` (8).
  Splitting the page frame's root window was rejected: `frame-root-window`
  semantics are used in ~30 places of the recycler.
- Note frame: width `rvt--width`, height = the page's zone, left 0, top
  `rvt--margin-top + rvt--page-px - zone` (bottom of the text area);
  `child-frame-border-width` 0; mode line none; fringes = the page margins
  (`rvt--apply-window-margins`); header line = the rule (`rvt--rule-line`,
  window parameter `header-line-format`, 1 px overline of a stretch glyph,
  height `pagination-footnotes-separator-px` = 8, face `header-line` with
  `:height 20`: Emacs 30.2 has no `header-line-active` faces); the faces of
  a page frame are painted on it (`rvt--paint-frame-faces`).
  `window-start` = the first note's definition.  `rvt--place-notes` runs at
  the end of `rvt--place`; a released slot hides its note frame
  (`rvt--hide-notes`); teardown deletes them.
- Blank lines between definitions are hidden by overlays with
  `invisible 'rvt-fnblank` (`rvt--fn-blank-sync`, keyed on section length and
  sxhash).

**Measured while building (harness)**
- `set-frame-size` needs `(window-min-height 1)` bound, or a frame under 4
  lines tall comes out 68 px.
- The left spacer glyph of the rule line needs `:ascent 50`, or the header
  line is 10 px instead of 8.
- With both: header 8 px, body = sum of the notes exactly, the next note not
  visible, `window-start` right, on 8 sampled pages.
- `x-export-frames` of a page frame does not include its child note frame;
  export the note frame separately.
- Child-frame `frame-edges` (native) are not usable to check positions (they
  were off by whole pages); the audit compares the `top`/`left` parameters.

**Point and cursor**
- `pagination-position-function` (pagination.el, buffer-local): maps a
  position outside the pages to one on a page; `pagination-page-at` uses it.
  `pagination-footnotes-ref-position` = the first reference of the note holding
  the position, so a position in a note belongs to the page of its first
  reference, and an edit in a note moves the frontier to that page.
  `pagination-footnotes-note-at pos` = index of the definition holding POS.
- `rvt--sync-cursor`: when point is in a note of a holder page, the box
  cursor overlay is placed in the note window (`window` property), the
  window point of the note window is point, other note windows are parked
  (cursor nil, point at window start), the page window is parked.
- Observer `rvt-notes` (mode `pagination-mode`, windows = the shown note
  windows): learns from the note windows' rows as page windows do; if the
  zone differs from the frame height, the page is fitted again, at most 3
  times in a row.
- Typing in a note (real key events, `execute-kbd-macro`, harness): 1 char
  and 300 chars grew the zone (167 -> 181 -> 206), the note frame and the
  page window followed (page window body 684 -> 658 -> 639 = table height),
  page count stayed 106, the next note not visible.  Screenshot of the
  typed note frame viewed.

**Not a bug (a harness artefact), recorded so nobody chases it again**: with
`insert` called from Lisp (not the command loop) the note's justify stamps
stayed stale; `vertical-motion` then gave a spurious 3-character row
("boo|ks") and the stored unit had 9 rows against the display's 8.  Real key
events (pre/post-command hooks of the live justify) leave the stamps right:
unit 8 rows, zone = frame height.  A first attempt at a fix (forget the units
of the section on idle after an edit of it) was removed; it was not needed.
The same stale-stamps state could still arise from a non-typing change (undo,
yank) in a note; not tested.

**Audit** (harness `/tmp/pf5-rvt.el`, `/tmp/scrooge-end2.org`, compiled code;
measured): touring pages 1, 5, 16, 17, 18, 30, 60, 90, 20, 105, 106, 3: a
page's note frame is visible iff the page has notes, with the right height,
`window-start`, `top`, `left` 0, width = `rvt--width`; 0 problems.  Same
after text scale +1, -1, 0 and after goto 30, 16, 70.  `rvt-mode` off: only
the main frame is left.  Option off (`rvt-footnote-zones` nil), mode on
again: no note frames, 107 pages.  Note frames are created on demand: 4 live
after the tour.

**Known problem: text-scale change is ~10x slower with zones on**
(measured, compiled code, `/tmp/pf6-pf11-rvt.el`): `rvt--rescale` 11 s with
zones against 1.2 s without (geometry 7 s against 0.8 s, show 4 s against
0.3 s).  Time is CPU in pass 3 (`text-align--stamp`, `window-text-pixel-size`
7381 calls against 2116), all on BODY text in the main-frame windows, with
about 3.7x as many lines stamped.  Ruled out: the number of layout-generation
bumps (identical, 5 + 8 in both runs), note frames visible during the geometry
step (they are now hidden at the start of `rvt--rescale`; no change), the
signature generation in the `rvt--footnote-page-h` key (tried; no change,
reverted).  Not found: why the estimate/fit stamps so much more with zones;
suspects (unmeasured): `rvt--footnote-page-h` per placed page, stamps made
for windows of different widths (measuring window, placeholder, page windows)
undoing each other.  Page counts after a scale round trip drift (106 -> 109)
with zones and also without (107 -> 130 -> 132 in one run): not related to
notes.

**Known gaps (not done)**
- Several note windows per page; a page whose first row has more notes than
  fit goes over budget.  (Cut notes with carry-over: see "Notes that continue
  on the next page" below; mouse clicks in note frames: done, same section.)
- Orphan, multiply referenced and nested notes;
  notes not consecutive in the section (then none shown, a trace line says so);
  undo/yank inside a note (stale stamps, see above).
- Eager fit paths ignore zones; point on the section heading or a blank row
  maps to the last page (masked).
- Doom live use, tab-bar and the mode-line page indicator with note frames.

**`org-footnote-section` "*paragraph*" (2026-12-21, owner's live finding)**: with
`org-footnote-extra`'s "*paragraph*" strategy in the buffer (set by
`org-sty-config.el`), the section search looked for a heading named
`*paragraph*` and the feature stayed off silently.  `rvt-mode` now sets
`org-footnote-section` buffer-locally to "Footnotes" at start when
`rvt-footnote-zones` is on and the value is "*paragraph*" (so
`org-footnote-extra` does not put new definitions after their paragraph), and
restores the previous value (local or not) when the mode stops.  Harness
(measured): section "Footnotes" while running, body-end found, 2 note frames
on page 16, "*paragraph*" local again after the mode is off.  Not run live.

**Separator look (2026-12-21, owner's request)**: the rule is short and the
separator has space above it.  `pagination-footnotes-separator-px` is now 12:
a tab line of `rvt-footnote-rule-above` (6) px of blank (`rvt--rule-space`), then
a header line (`rvt--rule-line`, 6 px) whose first pixel row is the rule, the
overline of a stretch glyph `rvt-footnote-rule-width` (0.3) of the text width
long, `rvt-footnote-rule-indent` (0) px from the left.  Two rows because a
stretch glyph paints its whole row (a 1 px glyph made a black bar the height
of the row) and an overline sits at the row's top.  Measured in the harness
(page 15 and 16 note frames, exported PNG): tab 6 + header 6, body = the notes'
sum exactly, the rule one pixel at y=6, x 96..281 (186 px = 0.3 of 620).  Not
run live; the `tab-line` face is set to `:height 20` like the header-line faces.

## Notes that continue on the next page (2026-12-21/22; harness-checked; OFF by default because of a crash, not run live)

Switches (2026-12-22 policy; `pagination-footnotes.el`, `pagination-heights.el`):
- `pagination-footnotes-split` (nil = a note is never cut: the old behaviour
  and the default).  `pagination-footnotes-min-rows` is an obsolete alias, so
  `(setq pagination-footnotes-min-rows 2)` still turns it on.
- `pagination-footnotes-min-body-rows` (3; only with split): rows of text a page
  keeps whatever its notes need.  Brad's case: *Sanctorum Communio*, pages
  almost all notes; a maximum zone of more than half a page is intended.
- `pagination-heights-min-body-rows` (0; number or function, buffer-local):
  generic form of the same limit; the footnote module sets it to a function.

**Policy (implemented 2026-12-22, replaces the old "first `min-rows` rows
mandatory")**: notes stay WHOLE in the mandatory zone.  `--page-end` takes the
first `min-body-rows` rows without asking for the zone, then caps the zone at
the budget minus those rows' height (the last page is uncapped).  Only when
the notes of a page need more than that are they cut (at a row) and the rest
becomes the carry.  Measured reason (scrooge-end2, old policy, pf42): the zone
was first 2 rows of the last note, so pages packed body first and 31 of the 35
pages whose last own note had more than 2 rows were cut (30 or 31 of 106
pages); there was no maximum zone, median zone 53 px, max 392 of 859.  With
the new policy and the same document: 0 cuts (all notes fit whole).
- The carry now stands for notes J.. through the last note first referenced
  before the page's own notes (or before the page end): several own notes can
  be pushed out together (`pagination-footnotes--carry-notes`); before, one
  cursor was carried and such pages came out `(not-consecutive ...)`.
- The sections must still be in order of first reference (as
  `org-footnote-normalize` writes them); a test document that breaks that
  produced missing rows and duplicates in the coverage check, which is why the
  coverage harness needs a document with ordered notes.

**Design (implemented in `pagination-footnotes.el`)**
- A page's zone shows, in section order: the CARRY (the rest of a note cut on
  the previous page), then the notes first referenced on the page.  Only the
  last of them can be cut, at a row boundary; the rest is the carry of the
  next page.  A place is a cursor `(J . R)`: row R of note J.
- Fit.  `pagination-footnotes-zone` returns the MANDATORY zone: separator +
  carry + all own notes, whole (superseded: it used to be the first `min-rows`
  rows of the last own note; see Policy above).  New
  hook `pagination-heights-after-page-function (win start next height bound)`
  runs at the end of `pagination-heights--page-end`; `pagination-footnotes--
  after-page` uses it to record what the page passes on: room = bound - height,
  rows taken in order until the next one does not fit (the first is always
  taken).  Carry tables: `pagination-footnotes--carry` = (KEY INS OUTS), hash
  tables page start -> cursor in / out, dropped when (tick, layout-gen, layout
  width) changes.  A missing entry is derived page by page from the page
  table's heights (`--derive-in`); `unknown` when a height is missing.
- Rows of a note come from `pagination-footnotes--note-rows` (starts and
  heights of its rows from the heights units; blank lines hidden).
- `pagination-footnotes-spec` gives (WSTART ZONE) of a page from the recorded
  carry out (else from the room the page's rows leave).
  `pagination-footnotes-ref-position` maps a position in a note to the start
  of the page that SHOWS its row (the cut row is on the next page), so
  `pagination-page-at` and `rvt--sync-cursor` put the cursor in the right note
  window.  `rvt--pool-window-p` is true for note windows, so a click there
  selects the placeholder and moves point (`rvt-click`).

**Checked in the harness (measured, scrooge-end2.org, 83 notes, 343 note rows,
106 pages, `min-rows` 2, old policy)**: 31 pages have a carry in and 31 a cut; every row
of every shown note appears on exactly one page (342 of 343; the missing one
is note 6 row 0, on a page whose notes `(6 4)` are not consecutive in the
section, the old rule: none shown there) and no duplicates; on each page the
note window starts at the carry row's start and the cut row is not visible
(0 bad on 9 tours); frame geometry audit 0 problems after goto, text-scale
+1/-1/0 and option off; the cursor overlay follows a position in row 1 to page
15's note window and a position in row 2/3 to page 16's; synthetic
`down-mouse-1` events in a note window and in a page window select the
placeholder, set point to the clicked position, set and clear `rvt--swallow-up`.
ERT: 61 + 49 + 22 pass (new: long note continues, cut leaves a carry, first
rows stay with the reference, last page takes every row, ref-position of a cut
note, no cut by default).

**Crash with cut notes (measured; cause only partly found)**: with
`min-rows` 2, typing ONE character in a note that is cut across two pages
(`execute-kbd-macro "x"` in the harness, point in row 1 of note 12, which
continues on the next page) makes the harness Emacs segfault in most runs
(exact counts not kept; passes were the minority, a few runs never finished).
Without cuts (`min-rows` nil or 1000) 10 of 10 runs passed, and so did the
committed code (`2b98308`) in all of about 11 runs of the same edit.  Static use
with cuts (tours, goto, scale, mouse) never crashed.
- C stack (gdb, stripped binary): `cairo_get_target` called from `pgtk_copy_bits`
  (call sites 0x2a462f/0x2a4662 of `/usr/bin/emacs-pgtk`, the first one in
  `pgtk_copy_bits`: `FRAME_CR_SURFACE (f)` = `cairo_get_target (FRAME_CR_CONTEXT
  (f))`, `pgtkterm.c:3055`) from the redisplay scroll-copy path
  (`scroll_run_hook`).  `FRAME_CR_CONTEXT` is NULL when the frame was resized
  (`pgtk_cr_update_surface_desired_size` destroys it) and not redrawn yet.
  *Read, not proved*: the redisplay that follows the edit scrolls a note window
  of a frame whose context is NULL.
- Last Lisp calls before a crash (ring of function entries written to a file
  on every call): `rvt--sync-cursor`, `rvt--place-notes`/`rvt--hide-notes`,
  then `face-extra--window-scroll` twice (a window's start changed in
  redisplay).
- Also seen after the edit (log of `rvt--place-notes` for page 16): the note
  window's start is set to 198772 (carry row start after the edit), and
  redisplay puts it back to 198642 (start of the previous row, `SCROLL` event)
  on every cycle, so `rvt--place-notes` sets it again each time: a start in the
  middle of a logical line that redisplay does not keep.  Not understood
  (candidates, unmeasured: the row boundaries of the heights window and of the
  note window differ after the edit because the justify stamps of the edited
  note are made later; Emacs moves a window start whose line changed above it).
- Tried and no effect: hiding the note frame while it is resized
  (`make-frame-invisible` before `set-frame-size`): same crash rate.
- Not tried: setting the note window's start at the note's first row and
  hiding the earlier rows with `window-vscroll` (limited to the first row
  in practice, so it cannot hide several rows); showing a cut note's later
  rows in a window of its own that starts at a logical line (not a row);
  `redraw-frame` after every start change of a note frame.
- Repeated crashes at `/usr/bin/emacs-pgtk` exist before this work (coredumpctl:
  SIGABRT/SIGSEGV on Dec 19, 20 and 21 13:38).

**Known gaps**: the crash above (why the option is off); a carry larger than
the page budget (rows are taken until the budget ends; a very long note
simply goes on for several pages, each taking at least one row); widow/orphan
control beyond `min-rows` (no rule for the rows left on the next page); the
carry tables are dropped on every edit and re-derived from the table's
heights (`unknown` for pages whose height is estimated: the page then shows no
carry until it is fitted); a page that follows a page with non-consecutive
notes still gets the carry that page would have passed on.

### 2026-12-22: new policy, checks, and the crash reports

**ERT** (batch): 61 + 49 + 25 pass (new: a note stays whole in the zone,
a page keeps its minimum of body rows, min-body-rows ignored without split,
several notes pushed out together with every row shown once in order).

**Harness (measured; not run live)**, `/tmp/pf14b-rvt.el` coverage and carry
audit with `pagination-footnotes-split` on, default min-body 3:
- scrooge-end2.org: 106 pages, 343 of 343 rows, 0 duplicates, 0 cuts, audits 0
  problems.  (The old policy cut 31 pages.)
- `/tmp/bigfn.org` (generated, 60 paragraphs, 77 notes of 5 to 2000 words, so
  many notes longer than a page): 71 pages, 3254 of 3254 rows, 0 duplicates, 38
  pages with a carry in and 38 with a cut; every cut row is outside its note
  window and the window start equals the carry row on every tour page (0 bad);
  pages are mostly notes (note window body 768 px of an 859 px budget) with 3
  body rows.  Frame audit 0 problems for goto and for text-scale +1/-1/0
  (scrooge, split on and off), option-off audit: 1 "page has notes but frame
  hidden" — expected from the audit itself, which asks the spec function
  directly (inferred; not checked against the earlier commit).
- Split OFF with `/tmp/bigfn.org` (notes taller than a page): zone frames up to
  2263 px on a page of ~860 px (`geometry off` in the audit, negative top), and
  the tour was too slow to finish in 300 s (cause not looked at).  This is the
  old no-split behaviour with a document it was not meant for; with split off a
  note taller than a page has no sensible display.  Not fixed.
- Typing in a note (`/tmp/pf41-rvt.el`, default options): 3 of 3 runs finish;
  the note frame grows on idle (e.g. 79 px after the keystroke + 1.5 s), no
  crash.

**Brad's live crash (2026-12-22)**: a segfault during a SCROLL, not typing.
Typing in a note works for him without a crash.  Not known whether cutting was
enabled in that session (he was told to set `pagination-footnotes-min-rows`);
scrolling reuses slots and resizes note frames, so cutting may not be needed
(inferred).  His decision: not resizing the note frame is an acceptable
workaround for now.  Consequences in the code:
- `rvt-grow-notes-while-typing` (nil by default): the immediate resize of the
  note frame at the edit (`rvt--place-notes-at-point`, harness: frame already
  79 of 79 px right after the keystroke) is opt-in; by default the frame
  follows when Emacs is idle, as before.
- Resizing frames happens in every scroll (a pool slot gets a note frame of
  another size).  The crash is in resize followed by a scroll-copy
  (`pgtk_copy_bits` with a NULL cairo context after `pgtk_cr_update_surface_
  desired_size`).  Not understood further.

**Brad's idea for next turn (his words, not designed)**: since the crash seems
tied to RESIZING a frame and not to creating one, use the recycler (pool)
frames: build a new page/note frame with the larger or smaller note area and
swap it in, on idle.  Things to settle then: a pool of note frames per size
instead of resizing; when to swap (idle only, never in a command or in
redisplay); what to do with point/cursor and window start while swapping;
whether the page frame needs the same.

### 2026-12-22 (later): cut-off last row, off-coloured rule box, a livelock (fixed; harness-checked, not run live)

Brad's report: the last row of some notes is cut off, and the rule above the
notes sits in a lighter box (theme `foxglove-vellum-dark`).  Pixel check of
his screenshot (measured): the rule glyph (156..402 px) has a 3 px border of
(47,41,35) round a (37,33,26) interior, the page being (37,33,26); the frame
holds 6 rows of 16.8 px but shows 5.
- **Cause (read from the screenshot, reproduced in the harness with a box on
  the `header-line` face): the header line.**  The separator is the header
  line (the 6 px above the rule is the tab line).  Its height is that of its
  base face's font at least, and a box of that face adds to it; the rule glyph
  had no `:box nil`, so it inherited the theme's box, and the row came out
  about 13 px taller than the separator, taking the room of the last row.
  The frame-local `:height 20`/`:box nil` that `rvt--make-note-frame` set on
  `header-line` is lost when a theme is loaded (a frame's faces are
  recalculated); the harness test with the theme loaded BEFORE the frames
  showed no box, which is why it never reproduced.  Measured in a bare frame:
  a glyph's own `:box nil`/`:height` does NOT shrink the row (31 px either
  way), only the base face does.
- **Fix**: `rvt--style-note-frame` (paint + `:height 20 :box nil` on header-line
  and tab-line faces, on the frame) and `rvt--ensure-note-faces` called from
  every `rvt--place-notes`: repaints and re-sizes if the attributes were
  reset.  The rule glyph also gets `:box nil :underline nil :foreground`.
  Harness: box and height 160 put on the frame's header-line, next placement
  gives hdr 6 px again, image clean.  Not run live; a theme change while the
  mode is on is covered by the same check (not tested with a real
  `load-theme`).
- **Second cause of a cut last row (measured): the zone can be 1-2 px short.**
  The model's rows are whole pixels, the display's are not (13.25 px rows
  come out 13 and 14), so 5 to 12 rows can differ by 2 px, and the last row
  is then partly hidden.  The observer only compared the zone with the frame
  height, so it never saw it.  Same page, same document, different order of
  visits: zone 93 in one run, 91 in another.  Now `rvt--note-measure-extra`
  measures the zone's text with `window-text-pixel-size` (up to the `STOP` of
  the spec) and records the missing pixels in `rvt--note-extra` (page start ->
  px); the frame is `zone + extra` tall, the top stays where the fit put the
  zone, so it grows downwards into the margin and covers no body text.
  Harness (scrooge-end2, 9 gotos, 14 note windows): no cut row.  The fit does
  not know about the extra (a page whose body fills its budget keeps it).
- **`pagination-footnotes-spec` returns (WSTART ZONE STOP)** (a third element):
  where the text of the zone ends (start of the first row not shown, else the
  definition after the last note, else the buffer end).
- **Livelock found on the way (measured; existed at `2b98308`): a frame cannot
  be smaller than a line of its font plus the separator.**  `scrooge-end2.org`
  page 12 has a one-row note: zone 26 px, frame 34 px (its window needs at
  least one line of the frame's default font, 17 px here, plus the 6 px
  header line and the tab line; `window--min-size-1`, pixelwise).  The
  observer saw "zone != frame", re-fitted the page (at most 3 times) and
  asked again; `rvt--notes-retries` was ONE counter that every page that
  agreed reset, so pages 12 and 13 reset each other and it never stopped:
  `rvt--observe-notes` and `rvt--schedule` about 10 times a second,
  `pagination-footnotes--layout` 1000 times a second, Automatic GC 2/3 of the
  samples, and the harness never got past `rvt-goto-page 12`.  Fix: the
  counter is per page and restarts when the zone changes; `rvt--note-min-h`
  remembers the height the frame refused to go below and a frame at that
  height counts as agreeing.  With the user's larger font the least height is
  larger, so this probably happened on every one-row-note page of his (not
  confirmed; he reported no freeze).
- **A frame taller than its zone shows the next note's first row** (image
  checked): `rvt--hide-after-notes` puts an overlay with `invisible
  rvt-fnstop` and a `window` property from STOP to the end of the buffer,
  only for frames taller than the zone (`rvt-hide-after-notes`, default t).
  Not `display`: a `display` overlay ignores the `window` property and hid
  the text in every window (first try).  Hiding it for every frame changed
  the learned heights (a 2 px shortfall in one page) so it is limited to the
  oversize case.
- ERT: 61 + 49 + 26.  Not done: the harness audit `pf--audit` still compares
  the frame height with the zone (so "geometry off" by the extra px, 1 per
  case); a real theme change in a running session; the stale `extra` of a
  page whose text became shorter is replaced at the next observation.

## 2026-12-22 (evening): notes taller than the page, a blank note frame, navigating into notes, PgUp/PgDn

Labels: *measured* = harness run (`emacs -Q`, scrooge-end2 / bigfn), *read* =
from code, *inferred* = unverified.  None of this was run live.

### KNOWN BUG: notes taller than the page

*Measured* (`/tmp/bigfn.org`, `pagination-footnotes-split` nil): a page whose
notes are not cut (a note taller than the page) gets a zone up to 2263 px on
an 859 px page.  The zone frame then has a negative top, the geometry
audit fails, the view is wrong there and a tour through such pages is slow
(each page is fitted again and again).  With notes allowed to take most of a
page (`pagination-footnotes-split` t, the carry across pages) it needs a
note longer than a page, which is very rare in real text; so it is
documented, not fixed.

Containment, *measured* (26 overflow pages of bigfn, split nil): in
`rvt--place-notes` a zone taller than `rvt--page-px` is clamped to the page
(frame height = page, top = the page's top margin), so a zone that keeps
changing does not resize the frame again (the key holds the clamped zone);
`rvt--note-measure-extra` and the observer's re-fit ignore such pages.
Every such page showed a frame of 859 px at top 96.  What is still wrong
(*inferred*): the text of the notes past the page's height is not
reachable in the frame (it is cut), and the model still plans the page with
the full zone.  A proper
fix is part of the frame-swap/zone design (not started).

### A note frame that stays blank until text in it is selected (not diagnosed)

User report: occasionally a note frame shows no content until text in it is
selected; the page text looks as if it ended early with a blank space below.
*Inferred, not verified*: the frame was resized in place (`set-frame-size`)
or its start changed, and pgtk did not redraw it (the surface is recreated
on a resize; selecting text forces a redisplay).  Possibly newly visible
since the observer started resizing the frame (`rvt--note-measure-extra`).
Mitigation, not verified (could not reproduce in the harness):
`rvt--note-redraw-later` calls `redraw-frame` on the frame 0.1 s idle after
a resize, a start change or when it is made visible (one pending timer per
frame, kept in the frame parameter `rvt-redraw`; `rvt-redraw-frames`
nil switches it off).  If it still happens: note whether the frame was just
resized, and try `(redraw-frame FRAME)` and `(force-window-update WINDOW)`
by hand to see which one repairs it.

### Moving point into another page's notes

Point moving off the end of a notes frame with `j`/`k`/arrows lands in the
note of the next/previous page.  The viewer showed that page top-aligned, so
its notes (at the bottom of the page) were below the screen, and
`rvt--cursor-geometry` returned nil for a position in a note (the note text
is not in the page window), so `rvt--reveal` never corrected it.  Now:
- `rvt--cursor-geometry` handles a position in a note through
  `rvt--note-cursor-geometry`: the note window's `pos-visible-in-window-p`
  plus the note frame's `top` parameter (the frame is a child of the page
  frame, whose position is the page's top).  *Measured*: Y = page frame
  native top (-172) + frame top 929 + 12 = 769, equal to what the function
  returned.
- `rvt--reveal`, when the page has no window yet and point is in a note,
  uses `rvt--show-page` with NOTE: the page is bottom-aligned (same formula
  as the maximum scroll of `rvt--set-scroll-px`), otherwise top-aligned as
  before.  When the page is already shown the usual least scroll applies, now
  also to notes (moving up from a lower page puts the notes at the top
  margin).
*Measured* (scrooge-end2): a jump into a note of page 42 from page 2 and
back to page 12: the cursor row is inside the viewer both ways (Y 684 and
716 of 848).

### PgUp/PgDn with point in a note

`rvt--scroll-view` (all the screen/half-screen/line scrolls) took point as
the start: in a note it is at the end of the buffer, so cursor geometry and
the new point came from the notes and the point could land among other
notes (large jumps).  Now `rvt--body-point` replaces a point in a note by the
last body position of the page that shows the note, and point is moved
there before the scroll.  *Measured*: from note 17 (page 22), PgDn scrolled
798 px (one screen less context) and point ended on page 23's body; PgUp
ended on page 22's body.  Side effect: point leaves the note on the first
scroll key.  The zero-moved branch (end of the document) still goes to
`rvt--doc-end`, which is the end of the notes when the document has a footnote
section.

### Observed, not diagnosed: the document jumps to the bottom of the body text

User report: a couple of times the document unexpectedly jumped to the
bottom of the body text.  He thinks it may be the earlier behaviour
recurring in a specific case; asked to document it and NOT to fix it.
*Read, not verified, no evidence it is the cause*: `rvt--scroll-view`'s
end-of-document branch (`goto-char (rvt--doc-end)` when a scroll moved the
view by 0), and the cursor-unseen anchoring in `rvt--reveal`
(`rvt--cursor-unseen` / `rvt--anchor-here`, which use `(point)`).  Next
time: `M-x rvt-report` at once (the trace shows the last events: scroll-view,
sync-cursor, cross lines) and note which command was last and whether point
was in a note.

### Page frame blank until text is selected (same symptom, reported 2026-12-22 with an `rvt-report`)

A page just scrolled to is sometimes blank until text in it is selected
(long-standing).  The report taken in that state shows nothing wrong in the
model (*read* from the report: page windows have the right start and end, the
table agrees, the pages are visible frames, the viewer scrolled in 48 px
steps from 48 to 960 and page 1 came into view, page 2 had no measured
rows yet).  So the text is in the window and what is missing is the
painting: *inferred*, not verified, a page frame is kept visible but
placed outside the viewer (prefetch, clipped by its parent), so pgtk never
paints it, and Emacs, which believes it is up to date, does not redisplay it
when it is moved in; selecting text forces a redisplay of that window.
Mitigation, not verified (not reproduced in the harness): `rvt--place`
calls `rvt--redraw-frame-later` (idle 0.1 s, `redraw-frame`, one timer per
frame) when a page frame moves from outside the viewer to inside it and when
it is made visible; the same function the note frames use.  If it still
happens: before selecting anything run `(redraw-frame FRAME)` and
`(force-window-update WINDOW)` of the blank page by hand and see which
repairs it; if neither does, the cause is not painting.

Clarification from Brad: selecting does NOT repaint the whole frame; only
the selected text becomes visible.  That fits the painting hypothesis
better than a model fault: a region redisplay redraws only the rows it
changes, so the rows Emacs believes are already drawn stay unpainted, and the
window's content (checked in the report) is right.  `redraw-frame`
garbages the frame and redraws every row, so it should bring all of it back.
An alternative not excluded: text drawn in the background colour (a frame
whose default face colours are wrong, the highlight having its own);
`rvt-report` already prints the frame's default bg/fg.  New command
`M-x rvt-redraw` redraws every page and note frame at once, to try when it
happens: it repairs painting, and does nothing for a colour fault.
