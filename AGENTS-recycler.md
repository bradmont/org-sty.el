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
  work).  Further away, page starts are approximate and the footer reads
  "Page X of ~N" until the pagination is complete.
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

`pagination-break-sources` and a `^L` source scanning with
`page-delimiter`; `rvt--fit-page` re-fits with the event position as the
limit when an event lies in the fitted page; the delimiter line is hidden
(font-lock decoration with `invisible`) so it costs no row.  **Acceptance:**
a test document with `^L` lines (alone on a line, after a paragraph without a
blank line, at the very start, doubled) paginates with the break right after
the delimiter line, never an empty page, and agrees with step 2's reading.
Edits that insert or delete a `^L` repaginate from that page.

### Step 4: `break-before` / `break-after`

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
