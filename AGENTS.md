# AGENTS.md — org-sty

## What this repo is

A collection of Emacs Lisp packages that form a word-processor visual layer for Org mode.
The packages are independently usable and publishable; `org-sty-config.el` is personal configuration, not a published package.

**Architecture, contracts, and API surfaces are documented in `ARCHITECTURE.org`.** That document is the source of truth for module boundaries, the rendering pipeline, the face-extra lifecycle, measurement rules, and what constitutes an architectural change. Read it before making structural changes.

| File | Purpose |
|---|---|
| `face-extra.el` | Generic synthetic face-property engine: registry, pass dispatcher (passes 0–3), `face-extra-mode`, `face-extra-mode-require`/`release` lifecycle API |
| `body-face.el` | Body-face hierarchy: `defface body`, `body-face-mode`, backend registry, Org backend, body-stamp pass-0 |
| `variable-spacing.el` | Per-element proportional line spacing; depends on `body-face` |
| `horizontal-layout.el` | Left/right margins, hanging indent, text alignment (centre, right, justify); depends on `face-extra` |
| `org-sty.el` | Style dispatcher: reads `#+FILETAGS`, merges style plists, applies them; provides `org-sty-mode`. Depends on `face-extra`, `body-face`; all other package deps optional via `:eval` |
| `org-title-fold.el` | Folds `#+KEYWORD:` lines below `#+TITLE:`; standalone |
| `org-block-appear.el` | Hides `#+begin_`/`#+end_` lines; reveals near point; standalone |
| `org-footnote-extra.el` | Inline paragraph-local footnote rendering; depends on `face-extra`, `body-face`, `horizontal-layout` |
| `org-cite-appear.el` | Hides raw `[cite:@key]` markup behind rendered text; standalone (soft-dep citar) |
| `page-metrics.el` | Physical page geometry (mm/pt/in → px); standalone (soft-dep olivetti) |
| `org-sty-config.el` | **Personal config, not a package.** Wires all modules into a WP style via `org-sty`'s `:eval` key |

## Build / test / lint

- **No build system.** Files are plain `.el`; load with `require` or `load-file`.
- **Test suite:** `test/` contains ERT tests per module. Run all: `bash test/run-tests.sh`. Run one suite: `emacs --batch -L . -l test/test-face-extra.el -f ert-run-tests-batch-and-exit`.
- **Byte-compile check:** `emacs --batch -L . -f batch-byte-compile face-extra.el body-face.el variable-spacing.el horizontal-layout.el org-sty.el org-footnote-extra.el` (adjust file list). Fix all warnings, not just errors. This is the CI pass.
- **Lint:** `package-lint` and `checkdoc` are the conventional Emacs Lisp linters; run them before publishing.

## Code conventions

- **`lexical-binding: t`** is required in every file (already present in all
  four; never remove it).
- **Naming:** `package-name-` prefix for public symbols; `package-name--`
  (double dash) for internal/private ones. Match the pattern already in use
  per file.
- **Prefer `cl-lib` forms** (`cl-loop`, `cl-pushnew`, etc.) over deprecated
  `cl` macros.
- **`defcustom` for user-facing vars**, `defvar-local` for buffer-local
  internal state, `defconst` for fixed values.
- **No global side-effects at load time** except: (1) `face-extra.el` installs `advice-add` on `font-lock-fontify-keywords-region`, `font-lock-ensure`, `window-scroll-functions`, and `window-selection-change-functions` at load time — this is intentional, permanent, and documented; (2) each package's load-time `face-extra-define-property` calls populate the global registry. All other global hooks or advice must be scoped to mode bodies (add on enable, remove on disable).
- **All new features go through `:eval`**, not new plist keys, unless the
  feature is a genuine primitive that belongs in the style plist itself.

## Architecture and contracts

See **`ARCHITECTURE.org`** — the authoritative source of truth for module
boundaries, the rendering pipeline, face-extra property contracts, lifecycle
semantics, measurement rules, and what constitutes an architectural change.
Read it before making any structural change.

## Package refactor history (branch: `package-refactor`)

All six phases complete. Summary of what was done:

- **Phase 1** — Renamed `text-body` → `body` throughout.
- **Phase 2** — Moved body-face machinery out of `variable-spacing.el`.
  Final destination: new standalone `body-face.el` (originally planned for
  `face-extra.el`; split out to keep `face-extra` Org-agnostic).
- **Phase 3** — `face-extra-mode` as `define-minor-mode :interactive nil`
  with `face-extra-mode-require`/`release` ref-counted public API.
  `body-face-mode` in `body-face.el`. Global dispatch advice installed
  permanently at load time. `:pre-clear` → `:before-pass3-walk`;
  `:pre-command` → `:before-keystroke`. `:mode` made a required key on
  all `face-extra-define-property` calls; dispatcher enforces the guard
  centrally, callbacks need no guard of their own.
- **Phase 4** — `variable-spacing.el` stripped to spacing-only; calls
  `(body-face-mode 1/−1)` as a dependency.
- **Phase 5** — `(require 'variable-spacing)` removed from `org-sty.el`;
  `(require 'body-face)` added.
- **Phase 6** — Package headers (`Package-Requires`, `URL`, `Keywords`)
  added to all 10 publishable files.

## Known planned work (not yet implemented)

### ~~⚑ HIGH PRIORITY — Move `text-body` and bare-text scan to `face-extra`~~ — superseded

This work is superseded and significantly expanded by the package refactor plan. See **Package refactor plan** above.

### v1 release

- **~~Rename `org-filetag-style` → `org-sty`~~** — DONE.
- **~~`org-sty-mode` minor mode~~** — DONE.  `org-style-mode` is a
  `defalias`.  Disable body tracks and reverses face remaps and `:eval`-
  activated modes via `org-sty--eval-activated-modes`.
- **Git tag `v1.0-beta`:** Tag the rename commit as `v1.0-beta`.
- **⚑ BEFORE MERGING `vline-markers` TO `master` — full code review by the
  owner (TODO, required).**  The branch is ~21 commits of mostly
  agent-written code (steps 5–14 in `ARCHITECTURE.org` §2.5a: line records
  and hops, typing narrowing, CUR-COL, ring rebuild, pass-3 skip in the
  forced fontification, the passes 0–2 fix; plus tests) which the owner has
  not followed line by line.  Review all of it (`git diff master...HEAD`),
  not just the diffs of the latest commits: correctness of the invariants
  stated in `ARCHITECTURE.org`, the sampled verification paths and their
  debug/log code (`face-extra-chain-*`), dead or temporary code, docstring
  accuracy, and test coverage.  Do this before the cleanup pass and before
  the merge; do not merge on the strength of the batch tests and live use
  alone.  Related pre-merge items: fix the stale test suites
  (`test-horizontal-layout.el`, `test-variable-spacing.el`), formalise or
  drop the narrow-fontify probe, remove the TEMPORARY items listed in
  "Performance status and outstanding work".

### ~~`face-extra` branch~~ — DONE (see Package refactor plan)

- **~~New file `face-extra.el` — generic synthetic attribute core~~** — DONE.
  `face-extra.el` is the registry, cache, and dispatch core.  `body-face.el`
  owns body-face machinery and the Org backend.  See Package refactor plan
  for the complete record of design decisions and what landed where.



- **Text alignment (`text-align` as a synthetic face property):** Left,
  centre, right, and justify, implemented as a symbol property on faces.
  Registered at pass 3.  Implementation order: centre first (simplest; used
  to build and validate the linewise Pass 3 infrastructure), then right, then
  justify.

  **Centre alignment** (`text-align = center`): for each visual line, compute
  `offset = (available-px - text-px) / 2` and stamp a `line-prefix`
  `(space :align-to offset-px)` spec at BOL.  `available-px` is derived from
  the window pixel width minus the left and right margin values read from the
  `line-prefix`/`wrap-prefix` display properties stamped by Pass 2.
  `text-px` is measured via `window-text-pixel-size` on the live buffer.
  Re-processing is idempotent (overwrites the same stamp).  Stale stamps from
  a previous window width are cleared by the `window-size-change-functions`
  hook that calls `font-lock-flush`.

  **Pass 0 font-lock keyword (future refactor):** body-text stamping in Pass 0
  is currently done via `:after` advice on `font-lock-fontify-keywords-region`.
  The natural long-term home is a font-lock keyword appended to
  `font-lock-keywords`, which would integrate with Org's own keyword list and
  give guaranteed ordering without advice.  Not a blocker for any current work;
  mark for refactoring after the Pass 3 infrastructure is stable.

  **Justify** (`text-align = justify`): stamps `(space :width Npx)` on each
  interword space to distribute slack across the line.  Unlike centre/right,
  justify mutates character display widths, which risks re-triggering
  line-breaking and a jit-lock feedback loop.  Whether to use a deferred
  execution path (`jit-lock-register` with `defer=t`) is an open decision.
  Justify must clear old interword-space stamps before re-measuring (stale
  stamps inflate `string-pixel-width`).

- **Smarter handling of multi-character deletes, inserts and changes
  (TODO, requested; not designed):** today only single-character
  self-insert and single-character delete commands get the incremental
  path (line context, wrap prediction, ring-walk, kept visual-line cache).
  Every other change is treated as unpredictable and falls back to
  "drop the caches and regenerate".  *Read* in the code, not measured:
  - `face-extra--vline-after-char-change` drops the visual-line cache with
    reason `after-change-multi` for any change that is not a single-char
    insertion (yank, undo, evil replace/change, completion, `kill-word`,
    `kill-line`, region delete, query-replace, ...), and for any deletion
    not judged boundary-safe by the pre-change phase;
  - the pass-3 handlers (`text-align--pre-change`/`--post-change`) only run
    for `face-extra--insert-commands` and the delete command lists; other
    commands reach pass 3 only through jit-lock, which walks the whole
    paragraph (clear every line's stamps, restamp; per-line content hashes
    spare only the measurement);
  - `face-extra--invalidate-cache` (char-width cache, ring, line hashes)
    is the blunt tool used for font/scale changes.
  Goal: for a change `[beg, end)` replacing `len` characters, work out from
  the cached per-line data (`natural`, `avail`, `next-word`, widths in the
  char-width cache) which visual lines can actually change, so that
  (a) only those lines are re-measured and restamped, (b) the visual-line
  cache is kept or repaired for the lines before and after the change
  instead of dropped, and (c) caches keyed by character/face survive (they
  are still valid; only line-level data is stale).  Likely shape: treat the
  change as a sequence of per-line edits, using the widths of the removed
  and inserted text (cache hits, `string-pixel-width` for misses) to
  predict the wrap events (`overflow`/`underflow`/`backflow`) that the
  single-character path already predicts, and reflow only from the first
  line whose boundary can move.  Start with the common cases: deleting a
  word/region within one visual line, and pasting a short single-line
  string.  A simple logging mode belongs with this item: for each edit
  currently treated as unpredictable (deletes included) it should say which
  rule rejected the incremental path, so the cases worth handling can be
  chosen from real use.
  *Observed live (2026-12-07, evil `u`, granular undo, after a long edit):*
  the lines below the undone text were left ragged/unjustified (stale
  stamps or none, not told apart) until point was moved a moment later.
  Sampled hop and CUR-COL checks around it showed 0 mismatches, and the
  reflow (step 14) is not on this path, so it is probably the stamping side
  of the whole-paragraph jit-lock walk: non-typing changes schedule no idle
  flush (only typing does), and undo reinserts deleted text with the stamps
  and line hashes it had when deleted (inferred, not confirmed).  Cheap
  hardening if it recurs: schedule the idle flush for the changed paragraph
  after any non-typing change.  Probe to run at the moment it shows, before
  moving point: `(list face-extra--pass3-flush-timer
  face-extra--pass3-flush-beg face-extra--pass3-flush-end (current-idle-time)
  (cl-loop for i from (point) below (min (point-max) (+ (point) 800))
  count (get-text-property i 'text-align--justify-space)))`.
- **Document portability / style snapshots:** For a genuine WP workflow,
  a document should be viewable identically by another user who does not
  have the same `org-sty-alist` configuration.  A function to export or
  snapshot the fully-resolved style for the current buffer — writing it as
  file-local variables or a portable header block — would allow the style to
  travel with the file.  Not yet designed; note the requirement here so the
  `:faces` / `org-sty-remap` API is kept serialisation-friendly.

- **`variable-spacing--spacer` off-screen height (`variable-spacing`):**
  The `frame-char-height` fallback in `variable-spacing--spacer` will
  return the small floor size once the global default is shrunk.  For
  on-screen content this is masked by the `font-at` path, but it is wrong
  for off-screen content.  This must be fixed — by reading effective
  `:height` from `face-remapping-alist` plus frame DPI rather than from a
  window — before pagination can be implemented correctly.  Pagination
  requires reliable line-height figures for arbitrary buffer positions,
  including content that is not currently displayed in any window.
- **Pagination:** computing cumulative pixel heights over a document to
  support page-break markers and page-count display.  Depends on the
  `variable-spacing--spacer` fallback fix above.
- **Generalising `variable-spacing-mode`** beyond Org via pluggable backends
  is partially done (text backend exists) but not fully exercised outside Org.

- **`raise` and `lower` as synthetic face properties (`face-extra`):**
  Superscript and subscript positioning cannot be expressed as standard Emacs
  face attributes — `:raise` is silently ignored by `face-remap-add-relative`
  and `defface`.  Vertical offset must be applied as a `display` text property
  (`(raise N)`, where N is a float in units of the character's own font
  height).

  Currently `org-footnote-extra` hard-codes `(raise 0.5)` directly on the
  label span.  The right long-term home is a face-extra synthetic property:

  ```elisp
  (face-extra-define-property 'raise
    :pass 1   ; vertical metrics, no line-break dependency
    :apply #'face-extra--apply-raise
    :clear #'face-extra--clear-raise)

  ;; then, in org-footnote-extra--install-styling:
  (face-extra-add-relative 'org-footnote-extra-reference 'raise 0.3)
  ```

  The `:apply` function walks `spans` and calls
  `(put-text-property beg end 'display \`(raise ,value))` on each span.
  `:clear` removes those `display` properties.

  `lower` is syntactic sugar for a negative `raise` value and can share the
  same implementation (`(raise -N)` drops text below the baseline for
  subscripts); expose it as an alias or a separate property that negates its
  value before delegating to `raise`.

  When implemented, both properties should compose cleanly with
  `variable-spacing-ratio` (a raised span in a double-spaced paragraph should
  not inflate the visual line height above the surrounding line rhythm) — this
  may require the `:apply` function to check whether a `line-prefix` spacer
  is already present and leave it undisturbed.

## Pass-3 performance architecture — decisions and known issues

This section records the design decisions made during the justify
performance work so future sessions can reason from a known baseline.

### What the profiler showed (starting point)

Before optimisation, a typical typing profile showed:
- `citar-org-cite-basic-activate` ~28% — citar re-scanned bibliography
  files on every citation activation, twice per cite (once for entry
  lookup, once for format).
- `face-extra--dispatch-pass3` ~29% — full O(paragraph_lines) visual-line
  walk + `window-text-pixel-size` per space on every keystroke, because
  font-lock widens the edit region to whole logical lines
  (`font-lock-extend-region-wholelines`) and, in soft-wrapped
  (`visual-line-mode`) buffers, a paragraph is one logical line.  The chunk
  is therefore the full paragraph before face-extra sees it.  This is a
  property of soft wrapping, not of Org: Org adds no paragraph-level
  extender (its after-change extender only handles `#+begin`/`#+end`
  blocks), and in hard-wrapped text the region would be a single line.
  `font-lock-multiline` stamps (org-footnote-extra, org-cite-appear,
  org-block-appear) can widen it further.  Verified on Org 9.7.11 /
  Emacs 30.2.

### Optimisations implemented

**Citar activation defer** (`org-sty.el`):
- `citar-org-cite-basic-activate` adviced globally via `with-eval-after-load
  'citar-org` (not in the mode enable/disable body — that caused the advice
  to be removed globally when any one buffer disabled the mode).
- When `org-sty-mode` is active and Emacs is not idle: apply only the cheap
  `org-cite` face; schedule an idle-0 `font-lock-flush` so full activation
  runs the moment typing pauses.
- `citar-org-local-bib-files` adviced to cache the bibliography file list
  per `buffer-chars-modified-tick` — eliminates the `org-collect-keywords`
  `re-search-forward` that was running on every citation activation.

**Pass-3 debounce** (`face-extra.el`, `face-extra--dispatch-pass3`):
- Passes 1–2 (`face-extra--dispatch`): narrowed to point's visual line
  when not idle. Adjacent blocks swept into the jit-lock region by Org
  (e.g. a quote block after the paragraph) are skipped; they keep their
  existing stamps (still correct for unchanged content and faces).
- Pass 3 (`face-extra--dispatch-pass3`): similar point-line narrowing with
  a fast paragraph-final pre-check that avoids `vertical-motion` entirely
  for the common case (typing at end of paragraph):
  1. Point outside chunk → skip.
  2. `end-of-line` + `char-after (1+eol)` = `\n` or EOB → paragraph-final
     logical line → skip without any `vertical-motion` calls.
  3. Otherwise → narrow to visual line with `vertical-motion 0` + `1`.
  4. Visual-final line of a non-final logical line → skip.
- Full-paragraph flush deferred to `face-extra--pass3-flush-delay` seconds
  of idle (default 2.0s). Timer stored in buffer-local var with named
  callback function — avoids per-keystroke closure allocation that was
  driving GC.

**Paragraph-final guard hoisted** (`horizontal-layout.el`,
`text-align--stamp`):
- The `unless (eq (char-after (1- lend)) ?\n)` guard was inside the
  function body AFTER all `let*` bindings including `window-text-pixel-size`.
  Hoisted to a top-level `unless` wrapping the entire function body so
  the guard fires before any measurement or face lookup.

**`lend` clipping removed** (`face-extra.el`):
- The walk loop previously used `(lend (min rend (point)))`. When `rend`
  landed exactly on the `\n`, `(1- lend)` pointed to the last content char
  rather than `\n`, silently disabling the paragraph-final guard.  Changed
  to `(lend (point))` — unclipped — so the guard sees the `\n`.

**Content hash for flush lines** (`horizontal-layout.el`,
`text-align--apply`) — **STATUS: PARTIAL; the description originally written
here was never fully true.**  What the code does today:
- `text-align--apply` computes `(sxhash-equal (buffer-substring-no-properties
  lbeg lend))` per visual line.
- A hash hit only passes the cached `text-align--line-natural-prop` to
  `text-align--stamp`, which then skips `window-text-pixel-size`.  The line
  is STILL re-stamped: there is deliberately no short-circuit (see the
  "No short-circuit" comment in `text-align--apply`), because a cascade
  shifts the boundaries of every line below it.
- The global `:before-pass3-walk` (`text-align--pre-clear-stamps`, and
  `horizontal-layout--pre-clear-right-margin`) is STILL registered and
  clears every justify stamp in the walk region before the walk.  It is
  load-bearing: the per-visual-line hash is only stable when the walk runs
  on natural geometry (stale stamps move `lbeg`).  Two earlier attempts to
  remove it (per-visual-line hash; logical-line hash) failed — see
  `archive/justify-performance-restructure.md`; the second was entangled
  with the since-fixed re-entrancy loop and was never properly diagnosed.
- Consequence: every idle flush and every post-command reflow costs one
  `vertical-motion` per visual line of the region plus a hash per line, and
  a `window-text-pixel-size` per line whose text changed — O(lines), not
  O(cascade).  A true short-circuit is the main open performance item; see
  "Edit-driven per-line justify" under Ideas to explore.
- `text-align--justify-clear` still clears hash props when called from
  `text-align-clear` (mode disable or re-apply), so font/scale changes
  correctly invalidate all hashes.

**`line-spans` hash table reuse** (`face-extra.el`):
- Previously `make-hash-table` was called fresh in every pass-3 walk.
  Now a buffer-local `face-extra--line-spans-table` is allocated once and
  `clrhash`ed between walks, eliminating per-walk GC allocation.

**Pre-command hook infrastructure** (`face-extra.el`, `horizontal-layout.el`):
- `face-extra-define-property` has a `:before-keystroke` slot (formerly `:pre-command`).
  `face-extra--pre-command` is added to `pre-command-hook` buffer-locally
  when pass-3 is enabled; it fires only for self-insert and delete commands,
  maintains a cached visual BOL/EOL in `face-extra--vline-beg/end`
  (recomputed via `vertical-motion` only when point leaves the cached range),
  and dispatches to any pass-3 property that registered `:before-keystroke`.
- `face-extra--pass3-force-full`: buffer-local flag consumed by
  `face-extra--dispatch-pass3` on the next jit-lock cycle.  When set,
  the visual-line narrowing is bypassed so `face-extra--expand-to-lines`
  sees the full logical line (= paragraph for soft-wrapped text).  Set by
  overflow handlers to force a full paragraph re-justify.

**Live justify: pre-command stamps + space ring** (`horizontal-layout.el`):
The idle-flush reflow is now complemented by a per-keystroke path that
keeps the line at point justified in real time without any
`window-text-pixel-size` call per keystroke (after the cache warms up).

*Data structures (buffer-local):*
- `text-align--char-width-cache` — `(face . char-code) → pixel-width`.
  Natural space width (`(face . ?\s)`) replaces the old
  `text-align--space-width-cache`, which has been removed.  Cleared on font
  or scale change via `face-extra-invalidate-cache-functions`.
- `text-align--line-natural-px` — running total of natural character widths
  on point's visual line.  `nil` = stale; defers to idle flush.
- `text-align--line-zone-px` — zone width (avail − margins) at last stamp.
- `text-align--space-ring` — list of `(marker . extra-px)` for every
  interword space on point's visual line; built by `text-align--stamp` for
  point's line only.  Invariant: `sum(extra-px) = zone − line-natural-px`.
- `text-align--ring-lbeg` — visual BOL when the ring was built; used to
  detect when point has moved to a different line (stale ring).
- `text-align--ring-cursor-idx` — integer index of the next space to reduce;
  initialised to `remainder − 1` (last long space in the Bresenham
  distribution); advances backward by 1 for each pixel removed, wrapping
  from 0 to `n − 1`.

*Pre-command path (`text-align--pre-command-justify`):*
- When the ring is **warm** (valid for point's line): looks up
  `last-command-event` in the char-width cache.  Cache hit → exact overflow
  check before the character is inserted; on overflow, clears the next
  visual line's stamps and schedules `text-align--post-command-reflow`
  buffer-locally (fires before redisplay).  No-overflow → schedules
  `text-align--post-command-ring-walk`.  Cache miss → uses `?W` width or
  1.5 × space-width as a conservative bound.  Space character → ring is
  stale after insertion (new gap added); invalidate ring and schedule full
  reflow.  Does **not** clear the current line's stamps when the ring is
  warm — the ring-walk re-stamps correctly in post-command.
- When the ring is **stale**: clears the current line's stamps and falls
  back to the avg-based overflow heuristic (1.5 × avg-char-px).

*Post-command ring walk (`text-align--post-command-ring-walk`):*
  One-shot; removes itself, then:
  1. Measures the just-typed character at `(1- (point))` via the cache
     (O(1) hit; one `window-text-pixel-size` call on first encounter).
  2. Increments `line-natural-px` by char-px.
  3. Overflow: invalidate ring, clear next visual line, call
     `text-align--post-command-reflow` directly (same post-command cycle,
     before redisplay).
  4. No overflow: call `text-align--ring-walk` to reclaim char-px pixels of
     slack from the ring.

*Ring walk (`text-align--ring-walk`):*
  Removes 1 px per step, advancing `ring-cursor-idx` backward by 1 on each
  step (wrapping 0 → n−1).  Starting from the last long space and working
  left mirrors the Bresenham stamp direction — the last long space loses its
  extra pixel first, matching what the idle reflow would produce and
  minimising the visual shift when the flush fires.  Updates `display`
  properties in place; spaces that reach `extra-px = 0` have their stamp
  removed.

*Overflow cascade prevention:*
  On near-overflow in pre-command (slack < 1.5 × avg-char-px for the stale
  path, or exact detection for the cache-hit path), the next visual line's
  justify stamps are cleared before the character is inserted.  This prevents
  the wrapping word from landing on expanded spaces and cascading through the
  paragraph.  When overflow is confirmed in post-command ring-walk,
  `text-align--post-command-reflow` triggers a full-paragraph pass-3 walk
  with `face-extra--pass3-force-full` set, firing before redisplay.

### Performance floor

With the above changes, the per-keystroke cost for typing at the end of a
paragraph is approximately:
- Org font-lock (link activation, emphasis, etc.): ~18% of profiler samples.
  This is Org's own baseline cost — irreducible without patching Org.
- `face-extra--dispatch` (passes 1–2 narrow): ~6%.
- Pass-3 narrow path (final line): near-zero (paragraph-final heuristic
  fires before any `vertical-motion`).
- `face-extra--pass3-flush-delay`: 0.05 s (lowered from 0.15 s; faster
  flush is needed to prevent metric drift in the live-justify ring from
  accumulating across keystrokes and causing cascade overflows).
- Ring-walk path (mid-paragraph non-final line): O(char-px) iterations over
  ~5–10 spaces per keystroke; `nth` on a small list.  Effectively free after
  the char-width cache warms up (~80 (face, char) pairs for Latin prose).

The remaining ~6% overhead above Org's baseline is our unavoidable cost.
Turning off `text-align-mode` still shows some lag, meaning passes 1–2
and/or Org keyword activation are the remaining contributors.

### Known remaining issues

**⚑ TEMPORARY WORKAROUND — `face-extra-reset-on-return-mode` (goal: delete it):**
A cover-all for various minor display glitches (stale `display`,
`line-prefix`/`wrap-prefix` and justify stamps, missing spacing on a
paragraph after editing, etc.) whose root causes are **not yet diagnosed**.
It is enabled from `wp-eval` in `org-sty-config.el` and listed in
`org-sty--known-eval-modes` for teardown.

- `face-extra-reset-paragraph` (interactive, `face-extra.el` §8b): computes
  the paragraph via `face-extra--paragraph-bounds` (falls back to the
  current line on a boundary line), strips **every** text property
  (`set-text-properties` nil — including `face`, `fontified`, `invisible`,
  so Org folds in the region are lost), deletes display-decoration
  overlays wholly inside it, runs `face-extra--invalidate-cache` (hooks
  clear the char-width cache, justify ring, line hashes), refontifies with
  `font-lock-ensure`, and schedules a pass-3 flush with
  `face-extra--pass3-force-full` set.  Returns `(BEG . END)`.
- `face-extra-reset-on-return-mode` (buffer-local): after RET/C-j *that
  actually changed the buffer* (checked via `buffer-chars-modified-tick`
  recorded in `pre-command-hook`), resets the paragraph at point and the
  one containing the preceding line.  Errors are swallowed so Emacs never
  drops the `post-command-hook` function.

**Policy:** do not build new features on top of this mode, and do not rely
on it to mask a bug that is being investigated — turn it off
(`(face-extra-reset-on-return-mode -1)`) when diagnosing a stamping
artefact, otherwise RET will silently repair the evidence.  It costs a
synchronous `font-lock-ensure` on one or two paragraphs per RET.  As each
underlying artefact is diagnosed and fixed, check whether the mode is still
needed; **once none remain, remove the mode, its hooks, the `wp-eval`
line and the `org-sty--known-eval-modes` entry.**  `face-extra-reset-paragraph`
itself is worth keeping as a manual escape hatch.

**`text-scale-mode` increase breaks justification** (FIXED):
Two-part fix:
1. `variable-spacing--text-scale-refresh`: add `(face-extra--invalidate-cache)'
   which runs `face-extra-invalidate-cache-functions' and fires
   `text-align--clear-char-width-cache' — clearing the char-width cache,
   ring, and natural-px.
2. `text-align--clear-char-width-cache': also remove all
   `text-align--line-hash-prop' from the buffer.  Without this, the content
   hash check in `text-align--apply' sees unchanged buffer text, declares a
   hit, and skips re-stamping — leaving old stamps at the wrong scale even
   after `font-lock-flush' had re-triggered pass 3.

**Heading justification: over-wide spaces and wrong visual-line wrap** (FIXED):
Root cause: `org-hide` (the face Org applies as a `face` text property to
leading heading stars) was absent from `body-face-org-metadata-faces` (formerly `variable-spacing-metadata-faces`).
`body-face--org-explicit-face-p` returned nil for it, so pass 0 stamped `body` on
the star characters.  Pass 3 then saw `body` → `justify` on those
positions and applied justification to the whole heading visual line.

Fix: added `org-hide` to `body-face-org-metadata-faces`.

**Debugging path — for future "something fontifies wrong" bugs:**
When a pass-3 property (e.g. `text-align`) fires on an element where it
shouldn't, the first question is always "why does pass 0 think that position
is bare body text?"  Use `describe-char` on the offending character and check
the `face` text property.  If it contains a face that is absent from both
`body-face-org-content-faces` and `body-face-org-metadata-faces`,
`body-face--org-explicit-face-p` returns nil and pass 0 stamps `body` on it —
which then propagates `text-align`, `variable-spacing-ratio`, and any other
`body`-inherited property to that position.  The fix is to add the face
to the appropriate list.

**Mid-paragraph spacing goes crazy** (UNFIXED — ⚑ HIGH PRIORITY):
When editing in the middle of a paragraph (not on the final line), spacing
stamps from `variable-spacing-mode` become erratic — line spacing gets very
large or inconsistent.

**Root cause:** the logical-line narrowing in `face-extra--dispatch` (passes
1–2) only re-stamps the current logical line during typing commands.  All
other lines in the paragraph chunk are not re-stamped on the typing path.
With `font-lock-extra-managed-props` removed (see below), those other lines
retain their existing stamps undisturbed — which is the correct behaviour —
but the narrowing still means those lines may not get refreshed when their
content changes via, e.g., a paragraph reflow triggered by the current edit.

**Fix:** remove the logical-line narrowing from `face-extra--dispatch`.  The
comment in the code already anticipates this removal.  The full walk is fast
enough without narrowing because Org's paragraph fontification produces a
small number of face spans.  After removal, update ARCHITECTURE.org §2.4 to
remove the mention of narrowing.  The command lists
(`face-extra--insert-commands`, `face-extra--delete-backward-commands`,
`face-extra--delete-forward-commands`, `face-extra--edit-commands`), the
frequency-ordered union `face-extra--typing-commands` (keep it in sync with
the four lists) and `face-extra--typing-command-p` are also used by
`face-extra--pre-command` and `text-align--pre-command-justify`, so they
stay even after the narrowing is removed.

**`font-lock-extra-managed-props` prefix stripping — justify overflow** (FIXED):
`line-prefix`, `wrap-prefix`, and their marker props were listed in
`font-lock-extra-managed-props`.  Font-lock stripped them from the entire
jit-lock chunk before matchers ran.  During typing, passes 1–2 narrowed to
point's logical line, so only that line had its prefix re-added; the rest of
the paragraph chunk was left without `line-prefix`/`wrap-prefix` when pass 3
fired at idle.  Pass 3 then measured `text-px` without the prefix contribution,
treated the missing prefix width as free slack, over-distributed it into
interword spaces, and caused line-wrap shifts.

**Fix:** removed all four props from `font-lock-extra-managed-props`.
Cleanup is handled by `horizontal-layout-clear`, called at the top of
`--apply-margin-left` before re-stamping, using the persistent marker props
to find stamped positions.

**Known remaining edge case:** if a span transitions from a margin face to a
no-margin face (so `--apply-margin-left` never fires for it), stale stamps
linger until the mode is toggled.  The `:clear` callbacks are still no-ops.
A future dispatcher improvement — checking for the marker prop on spans whose
face no longer carries the synthetic property — will handle this cleanly.

**`--apply-margin-right-pass3` hang-stripping — continuation line overflow** (FIXED):
Step 1 of `--apply-margin-right-pass3` restored `wrap-prefix` to
`(space :width left)` for all continuation lines, discarding the
hanging-indent component added by `horizontal-layout-hanging-wrap`.
Every pass-3 run therefore clobbered the hang; `text-align--stamp` measured
`text-px` without it, treated the hang width as available slack, and
over-distributed into spaces — causing overflow on footnote definition
continuation lines and any other hanging-indent element.

**Fix:** step 1 now resolves `horizontal-layout-hanging-wrap` from the face
(same `cl-some`/`face-extra--resolve-property` pattern used for `left`) and
restores `wrap-prefix` to `(space :width left+hang)` for continuation lines.

**Right-margin measurement in quote/verse blocks** (UNFIXED):
`window-text-pixel-size` for `text-px` includes the after-string overlay
from the right-margin stamp at `(1- lend)`, inflating the measurement and
making slack negative (justify thinks the line overflows). The right margin
was removed from `org-quote`/`org-verse` as a workaround. The fix requires
measuring text-px BEFORE applying or excluding the right-margin after-string.

**Justify stamps cause one-word overflow (FIXED for footnote definition rows, 2026-12-21, commit `11a6f05`; multi-window-width case still open)**:

*Cause found (measured in a throw-away harness, footnote-rich copy of
`test/scrooge.org`):* every mismatching row was the first row of a footnote
definition.  `[fn:` is invisible, so redisplay starts the row at the first
visible character, the label digit, and takes `line-prefix` from there; only
the `[` carried `horizontal-layout-suppress-line-prefix`, so the margin
prefix showed on the label row (body text at x=41, `window-text-pixel-size`
says 32).  The stamp measured without it, over-distributed 8 to 9 px, and
the last word wrapped.  Fix: the suppress mark now covers the whole
`[fn:N]` label.  0 of 167 rows differ afterwards (9 of 157 before);
test `test/test-org-footnote-extra.el`.  Ordinary body rows never
mismatched in a single window (924 lines, widths 640 to 840 px).  The
description below is the older, partly wrong picture ("occasionally",
"1 px at the threshold"), kept for the record.  Still open: stamps are text
properties shared by windows of different widths (752 vs 736 px reproduced:
stamps made for one width show a word early in the other); `text-align--line-hash`
uses only `get-buffer-window`'s width.

`text-align--stamp` occasionally computes space widths that make the
stamped line fractionally too wide, pushing the last word onto the next
visual line.  Confirmed via `face-extra-vline-debug-mode`: the unstamped
line wraps at position N (cached value); with stamps applied, `vertical-motion`
returns N-word (one word earlier); toggling `text-align-mode` off restores
the wrap to N, matching the cache.  Behaviour is self-correcting after one
toggle cycle, suggesting `window-text-pixel-size` returns a slightly
different value on the first call to a freshly-fontified line vs subsequent
calls once display has settled.

Likely fix: subtract 1 px from `available_px` before distributing slack
(`available_px - text_px - 1`) so stamps never reach exactly the wrap
threshold.  This makes lines 1 px short of flush-right, which is visually
imperceptible.  Deeper fix: ensure stamps are only computed after display
has fully settled (the idle-flush path is supposed to guarantee this —
investigate why the first-pass measurement differs).

*New leads (2026-12-21, from the recycler row-height work; details in
`AGENTS-recycler.md`, "Row-height misses: cause found, session stopped").*
Labels: *measured* = from a live run; *inferred* = not established.
- *Measured:* it is common, not occasional.  In a thesis tour, 9 of 42
  rows on one page had a stored line end (`text-align--intact-end`) one word
  longer than a fresh `vertical-motion` in the same window; others (page 1,
  page 6) too.  Dropped text was a plain word ("l'Ancien ", "and ",
  "spectacle, ") on ordinary justified lines, no overlay string in most; all
  the justify stamps lay inside the shorter row.  It is not the citation
  overlay: `org-cite-appear` already requests a reflow and the line hash
  covers overlay before-strings.
- *Measured:* the windows showing the buffer had two text widths in that
  run, 757 px and 741 px.  Justify stamps and line records are text
  properties shared by every window, and `text-align--line-hash` uses only
  `get-buffer-window`'s width.  *Inferred:* stamps made for one width are
  displayed in the other.  Not established; it does not obviously explain a
  line that wraps SHORTER in a 757 px window.  The other candidate stays the
  1 px at the wrap threshold above.
- Check next: print the widths at the moment a stamp is computed (which
  window `text-align--stamp` measures in) against the width of the window
  whose layout disagrees; `rvt--page-check` (recycler-test.el) already
  prints both lists and the rows that disagree.

**Right-margin double-subtract** (UNFIXED):
Intermittent: pass-3 re-fires on positions it already restored, causing
`combined - right` double-subtraction that collapses the left margin to zero.

**Passes 1–2 lag for non-final lines** (KNOWN, partly addressed):
When editing in the middle of a long paragraph, passes 1–2 still walk
point's full visual line (needed for correct margin/spacing stamps on that
line). The 2 `vertical-motion` calls for visual-line boundary detection are
unavoidable here. No fast logical-line heuristic applies because mid-paragraph
lines are not paragraph-final.

**variable-spacing not applied when an org-cite-appear citation straddles a line break** (UNFIXED, not yet diagnosed):
When an inlined citation rendered by `org-cite-appear-mode` wraps across a
visual line boundary, `variable-spacing` spacing stamps appear to be missing
or incorrect on the line(s) affected by the citation overlay.  Suspected
interaction between the display overlay's contribution to visual-line
geometry and passes 1–2 face resolution, possibly related to the invisible-
region face-lookup fix in `face-extra--dispatch-pass3` (commit 213dfb5) not
covering the passes 1–2 path.  Reproduce by placing a citation near the end
of a long line so it wraps.

**Passes 1–2 not applied to some paragraphs on initial open** (OPEN, root cause unknown):
In large or structurally complex Org buffers (e.g. a file containing both
test-case EXPECT blocks and thousands of lines of body text), some paragraphs
on the first visible screen render without variable-spacing height stamps or
margins, while neighbouring paragraphs render correctly.  The face at
affected positions is correctly `body` (pass-0 runs), but `line-prefix`
is absent (passes 1–2 did not run).  Removing the passes 1–2 narrowing
entirely does not fix it and introduces a regression (justify clears on
focus loss).  The idle-0 refresh that correctly handles simpler files does
not reliably repair the affected paragraphs in the problem case.  Root cause
not yet identified; needs targeted instrumentation of `face-extra--dispatch`
to determine which jit-lock chunks are processed, at what idle state, and
whether the affected paragraphs are ever included in a full-region passes 1–2
run.

**Occasional paragraph spacing not applied during editing** (OBSERVED, not yet diagnosed):
Intermittent: some paragraphs lose their `variable-spacing` height stamps
during normal editing — neighbours render correctly while the affected
paragraph shows no line-prefix spacing.  First noticed after the
`text-align-clean` merge (delete-path ring-walk + underflow detection
commits).  Unclear whether caused by the new pre-clear logic, the
window-end cap in `post-command-reflow`, or the stale-ring discard.
Distinguish from the "initial open" bug below by checking whether the
affected paragraph had stamps before the edit and lost them, vs never
receiving stamps at all.  Needs reproduction steps before diagnosis.

*Live observation, step 11 session (measured by the user; the mechanism
below is read from the code, the trigger is NOT found):* typing "and then a
thing" at the end of the final line of a mid-screen paragraph (insert state,
evil; two paragraphs visible above and below).  On the LAST letter, `g`,
every visible paragraph except the one being typed in lost its spacing at
once; `<escape>` and `M-x` came after the user noticed (so the minibuffer /
focus change is not the trigger; `face-extra--window-selected` only
reschedules the pass-3 flush).  Snapshot at point in an affected paragraph:
`line-prefix` nil, `face` `body`, `font-lock-face` nil, `fontified` t — pass
0 ran, passes 1–2 did not (or their stamps were stripped).  The key history
(`M-x view-lossage`) showed nothing else unusual.  The chain log had
nothing: it records mismatches and marks, not stamp loss.  Not a step 11
regression as far as can be told (the bug predates it; the rebuild only
reads stamps), and not caused by the cold-ring / narrowing-end work.

*Why only the edited paragraph survives (read, `face-extra--dispatch`):*
while a typing command runs (`(null (current-idle-time))` and
`face-extra--current-typing-command-p`), passes 1–2 are narrowed to the
logical line holding the edit (`face-extra--typing-edit-pos`).  A jit-lock
chunk with no edit in it gets `passes-beg = passes-end` and is skipped
outright.  That is only safe if the other chunks still carry valid stamps.
So if anything strips or invalidates stamps window-wide, or marks the whole
window unfontified, during a typing command, the edited paragraph is
restamped and every other chunk is refontified (pass 0 stamps `body`) but
never restamped — exactly the observed picture.  Nothing repairs them
afterwards: pass 3 has a deferred idle flush, passes 1–2 have none, so the
loss lasts until the next full refontification.  This is the same hole as
"initial open" below, reached from a different side.

*What was ruled out by reading:* `variable-spacing-clear` is only called by
the text-scale and `body`-face-refresh advices, by `variable-spacing--apply-ratio`
(on its own span) and by `variable-spacing-mode` disable; none of them runs
on a plain self-insert.  The bundled Org does not add `line-prefix` to
`font-lock-extra-managed-props` (`org-indent` does not set it), and this
repo no longer does either, so an ordinary refontification does not strip
it.  `horizontal-layout-clear` runs per span from `--apply-margin-left`,
i.e. only on the narrowed line.  What did strip or invalidate window-wide on
that keystroke is unknown.

*Candidate fixes (neither implemented):* (1) a deferred repair — when the
typing narrowing skips a chunk, record the region (as for the pass-3
pending region) and run passes 1–2 over it from an idle timer; cheap when
stamps are intact (`variable-spacing--stamped-p` skips them), and it makes
the loss self-healing whatever the trigger.  (2) a trap — an idle check that
logs, once, the first moment a visible `body` paragraph has no
`line-prefix`, with `(recent-keys)` and the paragraph bounds, to name the
trigger.  Next time the symptom is seen: first try
`M-x face-extra-reset-paragraph` on an affected paragraph to see whether
re-stamping repairs it, and note whether the affected paragraphs are above or
below the edit.

**Repeated pass-3 cycles on one line after an underflow; a stale natural width is stored** (OBSERVED, UNFIXED, ⚑ IMPORTANT — part of the "wasted pass-3 work"):
Labels: *measured* = from a live trace; *inferred* = reasoning, not
instrumented.

*Measured* (live, commit `bf4581d`, an `org-quote` paragraph, evil
backspace, `face-extra-debug-setup` on): the delete predicts
`wrap=underflow` correctly (`natural=702 avail=728 nw=26 sp=5`,
`char-px=7`; the line really did grow, `[15850,15944)` →
`[15850,15947)`).  Then, between `jd del-pre: UNDERFLOW` and
`jd reflow: start=...`, the SAME single line `[15850,15947)` goes through
`pre-clear` → `apply` → `stamp` TEN times with identical numbers:
- first: `hash=miss cached-natural=695.0`, stamp `text-px=728 zone=728
  slack=0` (a freshly cleared line measures exactly the zone);
- the other nine: `hash=HIT cached-natural=728.0 pre-nat=728.0`, no
  measurement, same result;
- the reflow walk then stamps it once more (HIT).
Result: the line ends with a stored natural width of 728 (= zone), and
every later HIT reuses it.  Ten apply cycles ran where one was needed.
The `[9 times]` lines in the earlier restamp trace are the same shape.

*Inferred, not confirmed*: a freshly cleared line cannot measure exactly
the zone; the measurement saw justify stamps.  This is the same family as
the bug fixed in `989add6` (`text-align--post-command-delete-restamp`):
measuring an unfontified line inside `window-text-pixel-size` makes
redisplay fontify it, which runs the pass-3 walk INSIDE the measurement;
the inner walk stamps the line and the outer measurement reads the stamped
width and stores it as natural.  Re-entry is also the leading candidate for
the ten repeats (each fontification re-runs the walk over the edit line,
which pre-clears and restamps again).  The true natural width is probably
about 726 (702 − 7 for the deleted space + 26 for the word that flowed up
+ 5 for the space after it), i.e. the stored value is probably 2 px high.
That estimate is arithmetic on the logged numbers, not a measurement.

Not caused by step 4a–4b (the numbers are in net units there: 728 =
764 − 36), and the 4a–4b trace is consistent; it is recorded here because
the measurement-while-stamped pattern keeps coming back through new paths.

Fix directions (not tried): (1) on the reflow path call
`jit-lock-fontify-now` over the region before any measurement, as
`989add6` does for the restamp path; (2) guard `text-align--stamp` against
re-entry (a buffer-local flag so a nested walk skips lines being
measured); (3) never store a natural width from a measurement taken while
the line's `text-align--line-justified-prop` is present.  Reproduce: a
justified paragraph, `face-extra-debug-setup`, backspace in a word so the
next line's first word flows up, and look for repeated
`pre-clear`/`apply`/`stamp` triples on one line.  Related: the earlier
observation that pass-3 `pre-clear`/`apply` also runs on lines of OTHER
paragraphs during typing.

**Whole-paragraph pass-3 walk after every keystroke at the end of a paragraph** (OBSERVED, UNFIXED, ⚑ IMPORTANT — part of the "wasted pass-3 work"):
*Measured* (live trace, step 5 build, typing " here?" at the end of a
four-line paragraph): seven consecutive keystrokes each produced
`jd pre-clear: [19657,N) ring-live=nil idle=nil cmd=nil` with N growing by
the typed characters, then four `apply`/`stamp` pairs, every one
`hash=HIT` with identical numbers, and no `jd reflow:` line (so it is not
the reflow path).  `cmd=nil` and `idle=nil` mean the walk is not run by the
typing command and not by an idle timer; the dispatcher's typing narrowing
(`this-command`) therefore did not apply and the whole paragraph was
walked, its stamps cleared and put back unchanged each time.  *Not
established*: which caller runs it (a `jit-lock-context`/stealth timer is the
candidate; reading only).  *Inferred cause and change (step 6, not yet
checked live)*: redisplay between a command and the next key runs with
`this-command` nil and Emacs not idle, so both debounce gates missed it;
they now use `face-extra--current-typing-command-p` (`this-command`, else
`last-command`).  *Measured live (step 6)*: the whole-paragraph
`cmd=nil idle=nil` walks are gone.  *Step 7 (not yet checked live)*: the
"edit is in this chunk" test used `(point)`, which is the chunk start
inside jit-lock, so it was true for every chunk `jit-lock-context-fontify`
(which unfontifies from the edit to the end of the buffer) offered ahead of
the edit; both gates now use `face-extra--typing-edit-pos` (line context),
only the edited paragraph is scheduled for the idle flush, and
`face-extra--record-flushed` merges only overlapping flush regions so the
scroll event after a small flush does not schedule a whole-window flush.
Original fix direction: a line whose
hash hits and whose stamps are intact needs neither the clear nor the
restamp.  Same family as the entry above and the "pass-3 runs on lines of
OTHER paragraphs during typing" observation (one trace line shows
`pre-clear [20578,20677)` with `cmd=org-self-insert-command` while point was
in the paragraph before: the jit-lock chunk did not contain point, so the
narrowing took the chunk's own first line).

**Next paragraph loses its variable-spacing while typing in the previous one** (OBSERVED once, UNDIAGNOSED):
User report with a trace: typing at the end of paragraph A, the paragraph B
that follows lost its line spacing on one of the last two keystrokes, and it
came back on the first keystroke inside B.  *Measured*: the keystroke just
before shows pass 3 running on a line of B (see above).  *Reading only*:
passes 1–2 skip a chunk that does not contain point (`face-extra--dispatch`),
which is the only way spacing is restored on a refontified chunk, and
coming back on the first keystroke inside B matches passes 1–2 then covering
B's whole logical line.  Not established: what removed or failed to restamp
B's `line-prefix`.  The check that would settle it, when it happens again:
`(get-text-property B-bol 'line-prefix)` and `'face` at B's first
character (absent vs present-with-height-0 vs present-and-correct).
Likely the same bug as "Occasional paragraph spacing not applied during
editing".

**Backflow not predicted after a fallback deletion** (FIXED, step 5 follow-up):
`text-align--justify-clear` removed the previous-slack property at the
cleared range's first position, which belongs to the line BEFORE the range
(`text-align--stamp` writes it at the next line's BOL).  The first deletion
on a continuation line that took the fallback path (a space, or no warm
ring) therefore erased the slack backflow needs, and later deletions in the
first word of that line were not predicted to flow back up.  Seen live: a
35 px word on a final line with 39 px of slack on the line above did not
move up as characters were deleted.  Now kept at the range start; copies
inside the range are still cleared.  Batch-tested
(`hl/justify-clear/keeps-previous-slack-at-beg`); not yet re-checked live.

**Right-aligned wrapped lines end one space short of the edge** (KNOWN, minor, deferred cleanup):
With `text-align right`, the break space that ends a wrapped line hangs
inside the zone, so the visible text ends about one space (5 px at body
size) short of the right edge.  Centre was corrected (the text is shifted
right by `min(space, slack) / 2`, `text-align--trailing-space-px`); right
cannot be corrected with the offset, because the line already ends exactly
at the edge and the space must fit there too: shifting the text right makes
Emacs wrap the last word down (the one-word-overflow bug).  Possible way
out, not tried: display the break space with zero width when the next word
is wider than `zone - text`, so nothing can be pulled up into the gap; it
needs its own stamp and clearing.  Details: ARCHITECTURE.org §2.5a, "Step 4
specifics", chunk 4c.

**Footnote definition gap collapses when org-cite-appear expands a citation** (UNFIXED):
When `org-cite-appear-mode` is active and the cursor moves into a footnote
definition that contains a citation, `org-cite-appear` re-renders the citation
from its collapsed `(...)` form to the full inline form.  This re-fontification
fires `--fontify-definitions` again, and the `window-text-pixel-size` call
that computes the gap on `]` appears to run at a moment when the citation
overlay has already altered visual layout — the resulting gap pixel value is
wrong (collapses to near zero).  Additionally, while typing in a footnote
that contains a citation, each keystroke triggers a citation re-render, and
the gap oscillates visibly between correct and collapsed sizes (jitter).

The core issue: `--fontify-definitions` computes the gap during font-lock
fontification using `window-text-pixel-size`, but `org-cite-appear` overlays
change the rendered width of the line at an unpredictable point relative to
when font-lock fires, making the measurement unstable.

Possible approaches:
  1. Move the gap stamp out of the font-lock function and into a pass-2
     face-extra property that runs after `org-cite-appear` has settled
     (i.e. after idle, not inline).  Requires the gap stamp to coexist with
     justify without participating in justify's space ring — the existing
     `(not (get-text-property pos 'display))` guard in the space collector
     already handles this.
  2. Re-run `--fontify-definitions` on the affected line via a post-command
     hook that fires after `org-cite-appear` finishes, so the measurement
     sees the final rendered state.

### Known remaining live-justify issues

**Pre-command overflow heuristic — keep but refine (deferred):**
`text-align--pre-command-justify` falls back to `?W` width then
`1.5 × space-width` on a cache miss when predicting whether the
about-to-be-typed character will overflow the line.  On cache-miss paths
the heuristic can over-estimate (narrow chars like `i`, `.`) and trigger
a spurious cascade reflow, or under-estimate and miss a cascade.  Simply
removing the check is not safe: on the very first occurrence of a wide
character in a face the pre-command path is the only guard that fires
before the display engine renders — removing it leaves one frame of stale
justify stamps visible after insertion.

**Planned fix (defer until other overflow edge cases are resolved):**
Replace the `?W` / `1.5×space-width` heuristic with an exact measurement
gated on the near-overflow zone:
1. Cache hit → use it as now.
2. Cache miss + `slack > 1.5 × space-width` → line cannot overflow;
   return nil and let the post-command ring-walk handle it.
3. Cache miss + `slack ≤ 1.5 × space-width` (near-overflow zone) →
   measure the character exactly via `string-pixel-width` (Emacs 29+;
   no window, no buffer insertion needed), cache the result, then decide.
This eliminates spurious cascade refloads for narrow characters while
preserving the pre-insertion guard for the rare wide-character / near-full
line case.  The measurement is slow (~1 ms) but fires only on the first
occurrence of each `(face, char)` pair when the line is nearly full —
effectively never after a brief warm-up period.  Do not implement until
the right-margin double-subtract (B3), one-word overflow (B2), and
mid-paragraph spacing (A1) bugs are resolved; those bugs produce overflow
conditions that make it impossible to validate this path reliably.

**Cascade detection drifts with a warm cache:**
`text-align--line-natural-px` is tracked cumulatively (`+= char-px` per
keystroke).  `char-px` comes from the cache — measured once, reused.
Actual rendered character width varies slightly per-position due to
kerning, sub-pixel hinting, and ligatures.  Over several keystrokes these
deltas accumulate, shifting the cascade threshold by a few pixels.  The
cascade fires one keystroke late or early, leaving downstream lines with
stale stamps until the next idle flush.  The idle flush resets everything
from a fresh `window-text-pixel-size` measurement.  Fix: periodically
re-sync `line-natural-px` by re-measuring the actual line width, or accept
the current behaviour (corrects on idle pause) and reduce flush delay.

### Ideas to explore (not decided, not implemented)

**1. Slow settle pass: long idle delay + full-paragraph refontify.**
No justify drift has been observed in practice, even with
`face-extra--pass3-flush-delay` raised to 10 s, so the 0.05 s flush is not
earning its keep for single-character typing — and after a post-command
reflow it just repeats the same walk (nothing cancels the pending flush for a
region the reflow already covered).  Idea: raise the delay to ~2.5–3 s and
make the flush a "settle" pass that does what `face-extra-reset-paragraph`
does (refontify the paragraph so passes 0–2 and 3 are all regenerated).
This would also be the route to retiring `face-extra-reset-on-return-mode`.
Open questions: reset is destructive (wipes Org folds/`invisible`) and runs
`font-lock-ensure` synchronously, so a non-destructive variant is needed;
the flush's other jobs must be covered elsewhere first (non-typing
triggers — scroll/resize/scale/ensure/focus/cite re-render; centre/right and
right-margin on paragraph-final lines, which the narrowed path skips; the
region past `window-end`; re-warming the ring and `line-natural` /
`next-word` metadata, which only `text-align--stamp` writes).

**2. Edit-driven per-line justify with boundary-stable recursion** (the
direction chosen for the justify short-circuit; NOT logical-line hashing).
On edit commands, call `text-align--stamp` directly for point's visual line
instead of invoking the pass.  After restamping a line compare its new
`lend` with the previously recorded end (`text-align--line-length-prop` at
`lbeg`, read BEFORE clearing).  Unchanged → stop: line k+1 and everything
below is untouched (greedy wrapping is deterministic given an unchanged
start).  Moved forward (overflow, a word pushed down) or backward
(underflow, a word pulled up) → restamp line k+1 the same way; stop at the
first line whose end does not move.  An edit inside the first word of line k
can also pull that word onto line k−1, so check k−1's slack against the new
first-word width.  Requirements: clear the target line's stamps before
`vertical-motion` (stale stamps distort breaks — this is why the global
pre-clear exists); move/remove the per-line metadata props when a boundary
moves; keep the pass-3 path for cold regions (scroll, resize, scale,
`font-lock-ensure`, non-single-char commands).  Existing pieces to reuse:
`text-align--stamp`, `text-align--post-command-delete-restamp` (already a
single-line restamp), the pre-clear of the next line on overflow,
`text-align--line-next-word-prop` for underflow.  Target cost per keystroke:
O(cascade length), typically 1–3 lines, instead of O(visual lines to
`window-end`) per space typed or overflow.
Motivation: typing near the START of a very long logical line is slow, and
worse in multi-face paragraphs (italics, footnotes, cites).  At the start,
every space typed invalidates the ring and triggers a post-command reflow of
every line below (all hash-miss because their text shifted, so each pays a
`window-text-pixel-size`); at the end the paragraph-final shortcut skips all
of it.  Multi-face paragraphs add per-space face/display lookups in the walk.
Profile typing at the start vs the end of the same paragraph before and after
to confirm.

**3. Passes 1–2 scale with the paragraph, not the edit.**  During typing,
passes 1–2 narrow to point's *logical* line, which in soft-wrapped text is the
whole paragraph, so cost scales with the number of face spans (italics,
footnotes, cites) regardless of caret position.  The tag-gate design (a
sentinel carrying the resolved face/cache-generation, skipping spans whose tag
is current) would make this proportional to what changed and would let the
logical-line narrowing — the suspected root cause of the mid-paragraph
spacing bug — be deleted.  See also "Mid-paragraph spacing goes crazy".

### Potential next optimisations

- **Personal-config option: switch off bidi reordering (and maybe
  auto-composition) in WP buffers (NOT applied; the user may add it to
  their own config).**  *Measured* in the thesis buffer, compiled code, a
  `vertical-motion 1` walk over one paragraph (17 and 21 visual lines),
  each variable bound with `let` for the walk only; baseline varies about
  ±40% between runs of the same paragraph, so only large differences count:

  | Variable | 17 lines | 21 lines |
  |---|---|---|
  | baseline | 166.5 ms | 157.6 ms |
  | `bidi-display-reordering` nil | 92.7 ms | 120.0 ms |
  | `auto-composition-mode` nil | 97.8 ms | 123.4 ms |
  | `display-line-numbers` nil | 132.2 ms | 157.6 ms |

  Line numbers made no difference; overlays (0 in the paragraph, 522 in the
  buffer) and face remaps were not the cause either.  To apply, in the
  `wp-eval` block of `org-sty-config.el` or any hook:
  `(setq-local bidi-display-reordering nil)`.  It also speeds up every
  redisplay of the buffer, not just our walks.  Cost: right-to-left text
  would display in the wrong order.  `(setq-local auto-composition-mode nil)`
  saves a similar amount but disables ligatures and combining-character
  composition (a base letter plus a combining mark, emoji sequences);
  test with the user's typical text before keeping it.  Not measured
  together.  The walks themselves are the real cost (step 8 below).

- **Step 8 — hop over intact line records in the pass-3 walk** (IMPLEMENTED,
  batch-tested, checked live; committed with `face-extra-chain-enabled` t).
  Design: ARCHITECTURE.org "Step 8
  specifics".  `face-extra--line-end-from` replaces the per-line
  `vertical-motion` in `face-extra--dispatch-pass3` with a hop over the
  stored record (`:intact-end`, `text-align--intact-end`) when it is intact;
  `text-align--line-hash` now covers the next word, face at BOL,
  `invisible`/`display` runs and `face-extra--layout-gen`.  Live check:
  `(setq face-extra-chain-debug t)` in the buffer for a session, then
  `(list face-extra--chain-hops face-extra--chain-layouts
  face-extra--chain-checks face-extra--chain-mismatches)`: mismatches must
  stay 0 and hops should outnumber layouts after the first display.
  *First live run (debug on, thesis buffer; counters (hops checks layouts
  mismatches) were (215 1036 641 4) when hops were not counted in debug
  mode, so about 1250 hops against 641 layouts):* 4 of 1036 checked hops
  disagreed with `vertical-motion` (about 0.4%); in normal mode each would
  stay wrong until the line's text changed.  Three were one line on three
  successive keystrokes (start shifting 84717, 84722, 84730 as text above was
  typed; true length alternating 79, 91, 79, each record holding the
  previous walk's value).  *Suspected, not established:* a line that
  crosses the end of the walked range is laid out with part of its text
  outside the pre-clear (stamps still on), and that layout is stored as the
  record; the old code recomputed every walk so it never lasted.  The
  mismatch message now says `crosses-rend`, `unfontified`, `display-runs`,
  `logical-bol`, `gen`, `idle`, `cmd`.  `face-extra-chain-enabled` nil
  turns hopping off.  *Second live run (describe message added): 0
  mismatches in 562 checked hops* (counters hops/layouts/checks/mismatches
  1050/1401/562/0); at the first run's rate about 2 were expected, so this
  is inconclusive, and the cause of the four early mismatches is still
  unknown.  If one reappears with `crosses-rend=t`, clear stamps through the
  end of the line that crosses the range end, or refuse to store a layout
  that ends beyond `rend`.  *Compiled profile with hops (thesis buffer, about
  27,700 samples):* layout (`vertical-motion`, folded into
  `face-extra--line-end-from` self time) fell from about 49% to about 10%;
  hash/hop tests about 0.4%.  Watch for stale justification after folding,
  citation expansion (`org-cite-appear`) and `org-appear` (documented gaps:
  a display overlay or a width-changing face change that leaves the text
  unchanged).

- **Step 8 live check, left on (TEMPORARY).**  `face-extra-chain-sample` N
  validates every Nth hop with a real layout (about 1/N of the debug
  mode's cost; the layout wins, so a validated line is healed) and
  `face-extra-chain-log-file` receives each mismatch with context (the
  `describe` string, counters, the last 12 keys, window pixel width, buffer
  tick, the start of the line's text) plus a counter summary line about
  once a minute while checks run.  `org-sty-config.el` enables N=5 in
  `wp-eval` and logs to `test/chain-log.txt` (gitignored).  Read it with
  `grep MISMATCH test/chain-log.txt`; the last `summary` line has the
  rates.  *First sampled session (thesis buffer, 388 checks):* 5
  mismatches.  Four in ONE walk while the buffer loaded (continuation lines
  with no display runs, `rend=3044`, `gen=32`, ends off by -24, +6, +6, +12
  characters; the config resizes the frame there): the hash now includes the
  window's text-area pixel width, retest by reloading.  One on scroll, a
  footnote definition line with 2 display runs, true end 4 characters
  (`[fn:`?) past the record: not diagnosed, left with the known footnote
  layout errors.  Typing, paste, RET, text scale, a jump to fresh text:
  no mismatch.  *Later sessions:* the load burst did not come back with the
  width in the hash, but a reload that barely ran the walk (1 check) proves
  nothing; one more mismatch at 12:46:46 predates the width hash (record 134
  characters, layout 11, window 759 px: a record made at a wider window).
  *One with `crosses-rend=t` (12:55:55):* the line starting at a
  `#+begin_quote` line (hidden by `org-block-appear`, so its visual line
  runs on into the first content line), the walk range ending at the end of
  that begin line (`rend` 13 characters after `lbeg`), record 118765, layout
  118750, 13 display runs.  That is the case suspected after the first live
  run: a line that crosses the end of the walked range keeps justify stamps
  on its tail outside the pre-clear, so its layout, and the record stored
  from it, are not the natural ones.  Not yet fixed.  Candidate: when a
  laid-out line ends past `rend`, clear the stamps from `rend` to its end
  (`:before-pass3-walk`) and lay that one line out again before it is
  stamped and recorded; one extra layout, only for such lines.  The old
  code recomputed every walk so it never lasted; with hops a bad record
  persists until the line's text changes or the layout generation bumps.  Remove the config lines (and the `defconst` at the top of
  `org-sty-config.el`) when no mismatch has appeared for long enough or
  step 8 is done; the code in `face-extra.el` can stay as a switch.

- **Step 8c — cheap reflow cleanups** (DONE except the experiment and the
  config line; details and the measured shares are in ARCHITECTURE.org
  "Step 8c").
  - DONE: `face-extra-char-pixel-width` no longer measures text that is
    unfontified AND has no face, in a jit-lock buffer
    (`face-extra--key-unreliable-p`; returns nil, caches nothing).  NOT the
    blunt "nil whenever `fontified` is nil" I first proposed: jit-lock
    marks EVERY changed character `fontified nil` (`jit-lock-after-change`,
    read), and just-typed text inherits its neighbour's face, so it has a
    right key and the live-justify ring walk needs its width; returning nil
    for it would have made every keystroke reclaim 0 px.  Callers: the
    ones that use `(or ... 0)` (`text-align--trailing-space-px`, the ring
    walk) either see styled text or count an unfontified trailing space as
    0 until the next walk; the rest treat nil as unknown.  Its speed share
    is NOT measured (it stops measurements, and the nested jit-lock walks
    they trigger, on text that was not fontified yet); it mainly removes a
    wrong-key cache entry.  Batch tests: `fe-width/unfontified-*`.
  - DONE: the `text-align--post-command-reflow` docstring describes the
    hop (cost follows the cascade, every line still restamped).
  - NOT DONE, an experiment: `(window-end win t)` in
    `text-align--post-command-reflow`, `face-extra--window-scroll`,
    `face-extra--after-ensure` and `horizontal-layout--window-size-change`.
    Passing nil would NOT save the fontification: redisplay fontifies the
    same text a moment later (inferred, not measured), and nil may return a
    stale value.  The one possible gain is during fast typing, when
    redisplay is skipped while input is pending but the forced layout
    still runs per keystroke.  A measurement, not a fix (A/B profile of a
    one-line change); deferring the cap to an idle callback only reorders
    the work.
  - NOT DONE, scheduled, a correctness fix found by the sampled check: a
    line that crosses the end of the walked range (`crosses-rend=t`, e.g.
    the visual line starting at a hidden `#+begin_quote` line) keeps
    justify stamps on its tail outside the pre-clear, so its layout and the
    record stored from it are not natural.  Candidate: when a laid-out line
    ends past `rend`, clear the stamps from `rend` to its end
    (`:before-pass3-walk`) and lay that line out again before it is stamped
    and recorded.  See the live-check entry above for the log line.
  - NOT CODE: the personal-config bidi / auto-composition switch (above).

- **Step 8d — predicted line ends** (OPTIONAL, deferred by decision: the
  passes 1–2 work below comes first, because it is a bigger share of the
  profile now).  Predict each line's end from cached widths (the
  arithmetic of `face-extra--predict-wrap`), verified by one
  `vertical-motion` at the stop line, so a cascade step costs no layout.
  It targets the ripple: a wrap near the top of a paragraph changes every
  line below, so no record is intact and every line is laid out.
  Ceiling: the reflow walk's layout share, about 5.4% of samples in the
  last profile, and zero for typing at the end of a paragraph (no
  ripple).  The largest and riskiest piece: a wrong prediction is a
  visibly wrong line break; validate with `face-extra-chain-sample` and
  start only if a profile after the passes 1–2 work still shows the ripple.

- **Profiling checklist (do ALL before starting the profiler).**  Turn off
  `flyspell-mode` and `emojify-mode` (both showed up as triggers, not
  causes, and swamp the report).  `(setq face-extra-chain-sample nil)` in
  the buffer so the sampled check does not add a layout per fifth hop.  Do
  not use `M-x` while the profiler runs: vertico/marginalia completion
  cost 1063 samples (6.6%) in profile 3.  Start with `(profiler-start
  'cpu)` and stop with `(run-with-timer 90 nil #'profiler-stop)`, type for
  the 90 s, then `M-x profiler-report`.  Expand with `C-u RET` on an entry,
  or the `my/profiler-expand-all` snippet given in chat (not in the repo).
  Primitives called from compiled code do not get their own frames, so
  `vertical-motion`, `window-text-pixel-size` and friends show up as SELF
  time of the Lisp function that calls them.

- **Profile 3 (thesis buffer, compiled, about 16,000 samples; after the
  pass-1 skip).**  Passes 0–2 inside `face-extra--dispatch`: about 1,520
  samples, 9.5% of the total (it was 18.8% in profile 2; sessions differ,
  compare shares, not samples).  `variable-spacing--apply-ratio` 4.3% to
  0.7% (115 samples, `variable-spacing--stamped-p` 95 of them),
  `body-face--org-add-face` 4.8% to 2.9% (472), `horizontal-layout--apply-
  margin-left` 1.0% (159); the per-span `cl-some`/`cl-find`/`cl-remove-if-
  not` residue is about 120 samples (0.8%), so the per-span cache (item 2
  of the passes 1–2 list) is NOT worth doing.  Other shares: Org's own
  font-lock keywords about 12%, Org unfontify 3.4%; `face-extra--post-
  command` 35%, all of it `text-align--post-command-reflow` (the pass-3
  walk 16%, of which `text-align--stamp` 9% and `line-end-from` 6%, and a
  forced `jit-lock-function` from its `(window-end win t)` 16%);
  `face-extra--dispatch-pass3` under redisplay 16.6%, of which
  `line-end-from` 710 and about 1,950 samples (12%) of SELF time; the same
  function nested in the reflow's forced jit-lock (1,269 samples) has about
  970 of self time.  About 2,900 samples (18%) of `face-extra--dispatch-
  pass3` self time is the top unexplained item.  *Inferred, not measured:*
  it is the typing narrowing at the top of the function, `(vertical-motion
  0)` then `(vertical-motion 1)` from the edit position, each of which lays
  the logical line out from its start up to the point (so a paragraph of 20
  visual lines costs about 10 line layouts per call, twice), on every
  jit-lock call while typing.  Candidate: take the visual line from the
  line context / the two-marker cache (`face-extra-vline-beg`,
  `face-extra-vline-next-beg`) and fall back to `vertical-motion` only when
  the cache is invalid.  Check first by reading the walk: the narrowing is
  the only `vertical-motion` pair outside `face-extra--line-end-from`.
  **Step 9:** the narrowing now asks `face-extra--narrow-line`.  First
  version (both ends from the cache): MEASURED live, the self time of
  `face-extra--dispatch-pass3` under redisplay went from about 12% to
  nothing, but 28 of 97 sampled checks disagreed, always with the right
  start and a cached END too long by a word (a word wrapped down, which the
  cache does not see), and six new `crosses-rend` hop mismatches came with
  them.  So the end is no longer taken from the cache: the start is, the
  end is one `vertical-motion 1` from it (three layouts per call become
  two).  Not live-checked in this form.  Sampled like the hops
  (`face-extra-chain-sample`; `NARROW-MISMATCH` in `test/chain-log.txt`
  now means a wrong cached START); counters `face-extra--narrow-hits`,
  `-misses`, `-checks`, `-mismatches`, `-end-mismatches`.  Added after the
  first live test: a wrap event (predicted or found) drops the cache in
  `face-extra--post-command` before the handlers run, and the sampled check
  also compares the cached END and logs `NARROW-END` lines (file only) with
  what the prediction saw (`wrap=`, `predicted=`, `natural=`, `avail=`).
  Read them: `NARROW-END` with `wrap=nil` is a wrap nothing predicted.  Open:
  the rest of the 12% needs those to be rare, plus the crossing-`rend` fix
  (ARCHITECTURE.org Step 9, point 6).  First sampled data (53 checks, 0
  start mismatches, 5 end mismatches, all `wrap=nil` and all after `SPC`):
  the layout, not the cache, was the transient one — a typed space
  discarded the ring and the reflow's forced jit-lock laid the line out with
  its old stamps plus the space.
- **Step 10 (implemented, not yet live-checked):** a space typed on a warm
  ring (no predicted overflow) now ring-walks its width first and then
  reflows (`space-reflow` in `text-align--pre-change` / `-post-change`;
  ARCHITECTURE.org "Step 10 specifics").  Check: no `NARROW-END` with
  `wrap=nil` after `SPC`, and the `crosses-rend` hop mismatches that
  followed a space gone.  Still open: the cold-ring branch (same transient,
  no ring) and the crossing-`rend` fix.
- **Step 11 (implemented for inserts, not yet live-checked):** the cold-ring
  branch now tries `text-align--rebuild-ring` in `text-align--pre-change`:
  the ring is read off the line's stamps (guards: justified sentinel, stored
  length, stored hash, extras summing to `avail - natural` within 1 px;
  otherwise refused and the old reflow path runs).  The first keystroke on a
  line is then a `ring-walk`/`space-reflow` instead of a full reflow.
  `face-extra-line` has a free-form `note` slot (`warm`, `rebuilt`,
  `refused:REASON`) that `NARROW-END` log lines show as `note=`; counters
  `text-align--ring-rebuilds`/`-refusals`.  Check live: `NARROW-END` with
  `wrap=nil` after moving to a line should be gone; if `note=refused:sum`
  appears every time, `avail - natural` is not the stamp's slack.
  Live-checked for inserts (4 rebuilds, 0 refusals after the width-lookup
  fix: the cache key includes `display`, so a stamped space must be looked
  up under the display-less key).  **Step 11b (implemented, not yet
  live-checked):** the delete branch of `text-align--pre-change` tries the
  same rebuild on a cold ring when its reverse ring-walk case would
  otherwise apply (letter deleted on point's line, no predicted underflow,
  width known, line justified); backspace at a visual BOL and underflow
  keep their old paths.  A deleted SPACE inside the line (not the one that
  ends it) is handled too: `text-align--prepare-space-delete` removes its
  ring entry and the other spaces take up natural + extra pixels (point 8
  of the design).  Watch out for: `face-extra` measures a stamped space
  under a `display`-keyed cache entry (the stamped width), so the handler
  overwrites the context's `edit-px` with the natural width, otherwise
  `face-extra--update-natural` stores a natural width too small by the extra.
- **Step 12 (implemented; live-checked, 0 mismatches in 643 checks;
  measured 23% faster mid-paragraph in `test/typing-bench.el`, no change
  typing near a paragraph's start): `CUR-COL` 0 from a known
  visual line start.**  Profile (typing near the start of a complex
  paragraph, about 35,600 samples): `vertical-motion` layout about 19%
  (walk `line-end-from` 8.3% in the reflow, `narrow-line` 6.3%), stamp
  measurement 9.6%, passes 0–2 under font-lock 14.4% (`body-face--org-add-face`
  5.2%), reflow total 40% of which 18% is the forced jit-lock (work redisplay
  would do anyway), Org's own keywords about 20% and unfontify 5%.  Reading
  `indent.c`/`xdisp.c`: `vertical-motion` from mid-logical-line scans from the
  logical line start twice, and once when CUR-COL is given.  New
  `face-extra--vm1 (known)` is used by the walk's layout (`chain-p`), the
  crossing settle and the narrowing; `face-extra-cur-col-motion` (default t)
  switches it; every Nth call (`face-extra-chain-sample`) is also made the
  plain way, the plain end wins, `curcol-checks=`/`curcol-mismatches=` in the
  log summary and `CURCOL-MISMATCH` lines.  Design: ARCHITECTURE.org "Step 12
  specifics".  Check live: no `CURCOL-MISMATCH` (none so far).  The
  typing-bench file is an untracked personal helper (not committed).
- **Passes 0–2: `font-lock-face` search was quadratic in the run count
  (fixed; batch-measured, not yet live-checked).**  Both walks over a
  fontified chunk (`body-face--org-add-face`, pass 0, and the passes 1–2 walk
  in `face-extra--dispatch`) called `next-single-property-change` for
  `font-lock-face` from every `face` run.  Org seldom sets that property, so
  each call scanned the rest of the chunk's text-property intervals:
  quadratic in the number of runs.  Now the position is cached and searched
  again only when the walk reaches it (neither walk changes `font-lock-face`).
  Measured in batch on compiled code, synthetic Org paragraph (bold, links,
  code), chunk of 5,700 characters and 290 face runs: pass 0 10.1 → 2.2 ms,
  passes 0–2 together 13.7 → 5.7 ms per call; at 1,400 characters and 74 runs
  0.9 → 0.5 ms and 1.8 → 1.3 ms.  Each chunk runs both walks on every
  keystroke (and twice on reflow keystrokes), and in a soft-wrapped buffer the
  chunk is the whole paragraph.  Tests `fe-dispatch/spans-split-at-face-and-
  font-lock-face-changes` and `fe-body/pass-0-stamps-only-bare-runs` pass on
  the old and the new code.  Remaining cost of the passes 1–2 walk: per span
  list building and `cl-some`/`cl-find` over the cache entry; a per-walk memo
  keyed on the span's face value is the next candidate.
- **Step 14 (candidate B; implemented, batch-tested, NOT live-checked): no
  pass 3 inside the reflow's forced fontification.**  Design:
  ARCHITECTURE.org "Step 14 specifics".  `text-align--post-command-reflow`
  forces jit-lock with `(window-end win t)` and then walks pass 3 itself, so
  the narrowed pass-3 walk inside the forced fontification (narrowing, a
  layout and a stamp of the edit line, on text still carrying the stamps of
  the pre-edit line) was redundant.  The reflow now binds
  `face-extra--pass3-skip` around that call; `face-extra--dispatch-pass3`
  (now a wrapper of `face-extra--dispatch-pass3-walk`) then only drops
  `face-extra--pass3-pending`.  Switch: `face-extra-skip-forced-pass3`
  (default t; set it to nil with `setq-local` to compare).  Ceiling about
  3.9% of samples (measured share of the nested narrowing and layout in an
  earlier profile); the stamp's measurement moves to the reflow's walk, so
  the real saving is smaller.  Check live: fewer `narrow-checks` per
  keystroke, no new `mismatches`/`NARROW-MISMATCH`, no lost justify stamps
  (watch the lines below an edit after an overflow), and the profile's
  `face-extra--dispatch-pass3` under `window-end` gone.
- **Crossing-`rend` fix (8c item 4; committed `66af998`, live-checked so
  far: 3 settled, 0 hop mismatches):**
  `face-extra--line-end-from` (now given `rend` for this) refuses a record
  end past `rend` and, when a layout ends past `rend`, calls
  `face-extra--settle-crossing-line`: clear the stamps in [`rend`, end)
  with the `:before-pass3-walk` callbacks (`face-extra--run-before-walk`),
  lay the line out again, repeat while the end moves later.  Counter
  `face-extra--chain-crossings` (`crossings=` in the log summary).  Design:
  ARCHITECTURE.org Step 8c item 4.  Check live: no `crosses-rend=t` hop
  mismatches.  The nine stale `fe-*` tests (registry key shape, `:mode`,
  removed `face-extra--collect-spans`) were rewritten; the face-extra suite
  is green (116/116).  `test-horizontal-layout.el` (21) and
  `test-variable-spacing.el` (15) still fail on the same kind of API drift
  (`apply-margin-left`/`apply-ratio` take `(beg end value)` per span now).
  Not ours: `projectile-update-mode-line-on-window-change` 4.5% (it runs
  `all-completions` through orderless), M-x completion 6.6% (profiling
  artefact, see the checklist).

- **Passes 1–2 (and 0) cost — STARTED on this branch (item 1 done, item 2
  dropped, see Profile 3 above).**  Profile 2 attributed about 18.8% to
  `face-extra--dispatch` passes 0–2
  (`body-face--org-add-face` 4.8%, `variable-spacing--apply-ratio` 4.3%,
  `horizontal-layout--apply-margin-left` 1.5%), because on typing they
  narrow to the LOGICAL line (the whole paragraph) every keystroke.
  Originally scheduled after the branch; brought forward by decision.  Read
  (not measured, not yet profiled per item) findings, quick candidates
  first:
  1. *Pass 1 skip-if-equal (`variable-spacing--apply-ratio`).*  IMPLEMENTED
     (uncommitted), in a safer form than the sentinel-value idea below:
     `variable-spacing--stamped-p` skips when `line-prefix` AND
     `wrap-prefix` are `eq` to the cached spacer over the whole span and the
     sentinel is set.  The sentinel stays `t`.  A span carrying a pass-2
     margin (a composed prefix) is not `eq`, so it is rewritten as before,
     which keeps the clean-up of a stale margin when a span stops having
     one (skipping those would have lost it).  Body paragraphs carry no
     pass-2 margin in `org-sty-config.el` (margins are on quote, verse and
     footnote), so they skip.  Counters to read live:
     `(list variable-spacing--stamp-skips variable-spacing--stamp-writes)`.
     Batch tests: `vs/apply-ratio/second-identical-call-writes-nothing` and
     three more (the other 15 failures in `test-variable-spacing.el` are
     pre-existing: stale API, same 15 at HEAD).  Original idea, kept for
     the record: it clears
     `line-prefix`, `wrap-prefix` and the sentinel over the span and puts
     all three back, every time, though font-lock's unfontify does not
     remove them (`line-prefix`/`wrap-prefix` are not in
     `font-lock-extra-managed-props`), so on a typing keystroke it rewrites
     identical values.  A check on `line-prefix` itself cannot work: pass 2
     replaces it with a composed string.  Instead store the spacer object as
     the VALUE of the `variable-spacing--spacing` sentinel (it is only ever
     tested for truthiness: `variable-spacing-clear` and the tests) and skip
     when `(not (text-property-not-all beg end variable-spacing--prop
     spacer))`.  The spacer is cached, so `eq` works, and the check is by
     construction about the span's own resolved face and ratio: text typed
     into a span inherits the neighbour's properties and passes, a span
     whose face changed fails and is restamped.  Side effects to check: pass
     1 no longer wipes pass-3 `line-prefix` alignment stamps or an
     `org-indent` prefix in a skipped span (the first is probably good; the
     second only matters if `org-indent-mode` is ever on).
  2. *Per-span overhead in the `face-extra--dispatch` walk.*  For every span
     the walk recomputes `suppressed` (a `maphash` over
     `face-extra--local-properties` for each face) and, for every property,
     a `cl-some`/`cl-find` through the face cache.  Both are pure functions
     of the face list, the local properties and the registry, and every
     change of local properties already calls `face-extra--invalidate-cache`
     (`face-extra-add-relative`, `face-extra-remove`), so the result can be
     stored in the per-face cache entry (for example `:suppressed`, and the
     resolved value per property) and cleared with it.  This is the "cl-some
     etc." residue of the 18.8%; its share is not separated in the profile.
  3. *Pass 2 (`horizontal-layout--apply-margin-left`, 1.5%).*  It calls
     `horizontal-layout-clear` (which allocates a fresh propertized spacer
     per run), composes and puts three properties per run.  A skip needs a
     tag that cannot go stale when pass 1 does restamp: pass 1's clear
     removes `line-prefix` but not `horizontal-layout--prop`, so a bare
     marker would wrongly skip.  Tag it with the composed object and check
     `eq` against the live `line-prefix`.  Small share; do after 1 and 2.
     The right-margin pass-2 overlays (delete and recreate per span?) were
     not read.
  4. *Pass 0 (`body-face--org-add-face`, 4.8%).*  Runs over the whole chunk
     (not narrowed), and `body-face-remove-body-face` scans for stale
     `body` stamps that font-lock's unfontify has already removed on the
     jit-lock path.  Needed after Org re-fontifies, so the room is in the
     redundant removal scan and in `add-face-text-property` calls; not
     examined further.
  5. *Narrowing.*  Once 1 and 2 make an unchanged span cheap, the logical-
     line narrowing of passes 1–2 can be removed (it is the suspected root
     cause of "Mid-paragraph spacing goes crazy"); then update
     ARCHITECTURE.org §2.4.
  Bigger candidate: the full tag-gate design under "Mid-paragraph spacing
  goes crazy" (skip spans whose tag is current), of which 1 is the first
  instance.

- **Skip pass-3 flush for lines unchanged since last justify.** PARTIAL —
  the content hash only skips the *measurement*, not the re-stamp or the
  `vertical-motion` walk; see "Content hash for flush lines" above.

- **~~Idle render-ahead window~~** — DONE.  `face-extra-render-ahead.el`
  implements `face-extra-render-ahead-mode`, a buffer-local minor mode.  An
  idle timer (default 0.6 s) finds the first unfontified position past the
  maximum `window-end` across all live windows on the buffer and calls
  `jit-lock-fontify-now` on a fixed-size chunk.  This drives the full
  font-lock + face-extra pipeline (passes 0–3) for that region.  Pass 3
  (justify/alignment) fires automatically because `face-extra--dispatch-pass3`
  is registered as a jit-lock function; its typing-command debounce gate
  checks `(current-idle-time)`, which is non-nil on the idle timer, so it
  runs in full.  Window-resize staleness is handled by the existing
  `window-size-change-functions` → `font-lock-flush` path.  The timer
  re-arms after each chunk until the buffer is fully fontified, then sets an
  `--exhausted` flag; scroll events clear the flag and re-arm.  Also a
  prerequisite for Pass 4 (height accumulator), which reads `line-prefix`
  spacers off-screen.

- **`face-extra-vline-end` — cached visual-line-end function (stashed, needs validation).**
  `vertical-motion` accounts for ~58% of profiler samples in
  `text-align--post-command-reflow` and is the dominant cost in every
  pass-3 walk.  A prototype is stashed as
  `wip: face-extra-vline-end cache (needs validation)` on the
  `pagebreak-test` branch.

  **Design (agreed, partially implemented):**
  - `defconst face-extra--vline-length-prop` — text property at visual-line
    BOL encoding: `nil` = never visited; `0` = EOB; `-1` = chain marker
    (known BOL, no length yet); `N > 0` = line is N chars, valid only when
    `(lbeg + N)` also carries the property.
  - `face-extra--vline-length-write (lbeg lend)` (internal) — writes the
    length at `lbeg`; writes `-1` at `lend` as a chain marker if `lend`
    carries no property yet.  No range-clearing; chain marker is the
    staleness signal.
  - `face-extra-vline-end (lbeg)` (public) — O(1) on cache hit (chain
    intact); falls back to `vertical-motion` on miss or broken chain, then
    caches.  Public so pass-3, pass-4, and derived modes can iterate visual
    lines without duplicating the caching logic.
  - Walk loop in `face-extra--dispatch-pass3`: replace inline
    `vertical-motion` with `face-extra-vline-end`; add explicit
    `(goto-char lend)` to advance the loop (the function uses
    `save-excursion`); replace `(zerop moved)` EOB guard with
    `(<= lend lbeg)`.
  - Cache cleared wholesale by `face-extra--clear-vline-length-cache` on
    `face-extra-invalidate-cache-functions` (font/scale/resize).
  - `face-extra--pre-command`: clear the prop at `vline-beg` before each
    self-insert/delete so walk 1 always recomputes the edited line's length
    via `vertical-motion`; walks 2–N then hit the fresh cached value.

  **Known issue / why stashed:** the stashed prototype has occasional
  visible artifacts and a suspected per-keystroke performance regression.
  The chain-marker staleness check is not fully reliable for all edit
  patterns (e.g. overflow, evil replace).  The likely source of the perf
  regression is the `face-extra--pre-command` invalidation added to handle
  the edited line: it calls `with-silent-modifications` +
  `remove-text-properties` on `vline-beg` for every self-insert and delete,
  which fires on nearly every keystroke in a stamped justified paragraph.
  This should be replaced by a targeted `after-change-functions` hook that
  removes the prop only at the BOL of actually-modified lines — cheaper and
  more precise than a blanket pre-command clear.

  **What is needed before landing:**
  1. **Debug validation pass** — run both the cache path and `vertical-motion`
     in parallel, assert they agree, and log any discrepancy.  This surfaces
     the conditions under which the cache goes stale.
  2. **`after-change-functions` invalidation** — explicitly remove the prop
     at the BOL of any modified line on every buffer change, rather than
     relying solely on the chain-marker heuristic and the pre-command clear
     at `vline-beg`.  With this in place the cache is correct for all edit
     patterns including overflow and evil replace.
  3. **`text-align--line-length-prop` retirement** — once
     `face-extra-vline-end` is validated, `text-align--stamp` should drop
     its own `text-align--line-length-prop` write and consume
     `face-extra-vline-end` instead, unifying the two caches.

- **`window-text-pixel-size` cache for text-px.** Cache the whole-line
  text-px measurement keyed by line content hash + face-remapping state.
  Would make the stamp essentially free for unchanged lines even when the
  hash check misses (e.g. after font change).

- **~~Passes 1–2 narrow path: logical-line expansion.~~** DONE — narrowing
  now uses `line-beginning-position`/`line-end-position` instead of
  `vertical-motion`, covering all visual wraps of the logical line and
  fixing missing variable-spacing heights on word-wrapped new lines.

- **`make-hash-table` in `face-extra--collect-spans`.** Each per-keystroke
  pass-1/2 dispatch creates a spans hash table. Reuse the same buffer-local
  table pattern applied to `line-spans`.

- **~~Org font-lock cost (~18%).~~** SUPERSEDED (2026-12-08).  The cost was
  not Org's per-keyword work but how much text was refontified: the whole
  paragraph per keystroke.  See "Performance status and outstanding work"
  below (emojify's extender + Emacs's whole-line widening; the
  `test/fontify-narrow-probe.el` stand-in removes ~37% of samples).

- **~~Cite-block visual replacement (`org-cite-appear-mode`).~~** DONE —
  `org-cite-appear.el` is implemented as a standalone minor mode.  See that
  file for the current implementation.  The face-extra performance motivation
  (O(citation_length) → O(1) per span) is realised.

- **~~Live justify — zero-measurement keystroke path.~~** DONE — see
  "Pre-command hook infrastructure" and "Live justify" in the Optimisations
  implemented section above, and "Known limits" for remaining gaps.

## Performance status and outstanding work (2026-12-08)

Where typing performance stands after steps 8–14, the passes 0–2 fix and
the narrow-fontify probe, and what is left.  Labels: *measured* = live
profile or log in the real buffer; *read* = from code; *inferred* =
unverified.

### Why the whole paragraph was refontified per keystroke (found, *measured*)

Every typed character left the whole logical line (= the whole paragraph in
soft-wrapped prose, ~2,000 characters in the test buffer) marked
unfontified, and font-lock refontified all of it, in ~13 consecutive
`font-lock-fontify-region` calls, ~170 ms of wall-clock time per keystroke
(call-start timestamps, includes the passes run as jit-lock functions).
Two independent causes, both required to remove it:

1. **emojify.**  `emojify-after-change-extend-region-function` is on
   `jit-lock-after-change-extend-region-functions` and widens the after-change
   region to the whole line.  *Measured* with an `after-change-functions`
   logger recording the `fontified`-nil run around each edit: a one-character
   edit left 82847..84816 (the paragraph) unfontified with emojify on.
   **emojify must stay off in WP buffers**; `org-sty-config.el` disables it in
   `wp-eval` (guarded by `fboundp`).  It is also the first thing to turn off
   when profiling.
2. **Emacs's whole-line widening.**  With emojify off and the probe off, the
   run was still the whole paragraph.  `font-lock-extend-jit-lock-region-after-change`
   pre-enlarges to whole lines when `font-lock-extend-region-wholelines` is in
   `font-lock-extend-region-functions` (*read*), and
   `font-lock-default-fontify-region` extends to whole lines again at
   fontify time.

Ruled out on the way (so nobody chases them again): the idle
`jit-lock-context-fontify` (setting `jit-lock-context-unfontify-pos` to nil
changed nothing); Org's `org-fontify-extend-region` (returns a small
region); `font-lock-multiline` runs (the run around point was 800
characters, not the paragraph); our own `font-lock-flush`/`font-lock-ensure`
callers (the stacks were plain redisplay → `jit-lock-function`).  flyspell
only appears in the stacks because its `sit-for` forces a redisplay.

### The probe (`test/fontify-narrow-probe.el`, untracked, loaded by the config)

`fontify-narrow-probe-mode` replaces `font-lock-extend-region-wholelines`
in `font-lock-extend-region-functions`, buffer-locally, with
`fnp--extend-region`.  When the font-lock region is tiny, inside one logical
line, during a face-extra typing command (not idle), and the characters
within `fnp-margin` (1) of it are plain text (`face` nil or `body`, no
markup characters, not invisible), it extends only to the enclosing
whitespace-delimited word.  Otherwise it calls the stock function.  Every
`fnp-sample`-th (10) narrowed edit schedules an idle full refontify of the
paragraph and logs any `face` difference to `*fnp-log*`
(`(fnp-stats)` → `(NARROWED FALLBACK CHECKS DIFFS)`; NARROWED is inflated,
font-lock calls the extender more than once per fontify).

Evidence:
- *Batch* (real Org 9.7.11, temp buffer with emphasis, links, footnotes,
  cites, dates, lists, quote block, `word*star`, `a_b_c`, `5 * 3 * 2`,
  bare `~`, URL): 1,628 narrowed insertions/deletions at margin 1 (15
  inserted characters including `* _ / [ ] = ~ + : <`), 0 differences from a
  full refontify.  Typed newlines found a real bug (a split line) and now
  fall back (`(<= e eol)` rule).  Batch has no window, so it says nothing
  about passes 1–3.
- *Live profile*, same memorised text typed both times (typing not
  perfectly controlled, but close), emojify and flyspell off, sampling off;
  ≈45,200 samples probe off vs ≈32,700 probe on:

  | | probe off | probe on |
  |---|---|---|
  | `font-lock-fontify-region` (both paths) | 17,838 (39%) | ≈640 (2%) |
  | – Org keywords | 10,535 (23%) | <1% |
  | – `org-unfontify-region` | 2,902 (6.4%) | ≈0 |
  | – `face-extra--dispatch` (passes 0–2) | 4,262 (9.4%) | 268 (0.8%) |
  | pass 3, both paths | 10,610 | 7,446 |
  | probe overhead (`fnp--extend-region` + `fnp--check`) | – | ≈0.25% |

  Passes 1–2 shrank too: they walk the (now small) fontified chunk, not the
  whole logical line as feared.  Live sampled checks so far are few
  (`(42 2 1 0)`); a long writing session is needed before trusting it.
- Writing "feels snappy" with emojify off even without the probe; the
  probe-off profile still showed the 39% (not explained).

**Formalisation (TODO, user is living with the probe first):**
design section in `ARCHITECTURE.org` first (extender contract, eligibility
rules, interaction with `face-extra--typing-edit-pos`, the after-change
anticipation that the swap disables, emojify), then a real
`face-extra` implementation (a defcustom, not a throwaway; keep the
fallback-to-stock rule and the sampled idle validation), a batch property
test against real Org like the one used above (kept in `test/`), then remove
the probe, its `org-sty-config.el` lines, and its entry in
`org-sty--known-eval-modes`.  Known gaps: eligibility rules are
conservative (first line of a paragraph — edit < 3 chars from BOL —, list/
heading/`#`/`:`/`|` lines, any markup within 1 character fall back; fallbacks
were ~1 in 20 in the short live run, *measured* only on a tiny sample);
undo falls back (not a typing command); multi-character edits fall back.

### What the profile with the probe on shows is left (*measured*, ≈32,700 samples)

In decreasing size; percentages of the whole profile.

1. **`text-align--stamp` — 15% (5,097 samples), the largest remaining
   item.**  Called from `text-align--apply` in the reflow's pass-3 walk
   (`text-align--post-command-reflow` is 27% in total; the walk is 21%).
   Its children listed in the profile (`justify-spaces`, `line-reserve`,
   `word-pixel-width`, `natural-space-px`) add up to only ~250, so the
   cost is the stamp's own measurement, almost certainly
   `window-text-pixel-size` (*inferred*: it is native code and is not shown
   as a child).  Ideas, none designed or measured:
   - The existing "`window-text-pixel-size` cache for text-px" item above
     (key: line content hash + face-remapping state + stamps present).
   - Predict line widths from the char-width cache (the live ring already
     does this for the typed character) instead of measuring each
     rippled line.  Risk: kerning/ligature drift, see "Cascade detection
     drifts with a warm cache".
   - Step 13's predicted line ends (parked on branch `step13-shadow`;
     accuracy was fine on settled lines, estimated gain 5–9% *inferred*,
     rejected as too much code).  Revisit only if the stamp measurement
     itself can be skipped by the same prediction.
   - Restamp fewer lines per keystroke: find out how many lines a typing
     reflow actually walks vs how many change (add a counter before
     designing anything).
2. **`face-extra--line-end-from` / `vm1` / `narrow-line` — ≈4% in the reflow
   path** (1,391), plus `narrow-line` ≈1,700 in the probe-off redisplay
   path.  *Read*, not profiled: the edit line is laid out more than once per
   redisplay pass-3 walk (the narrowing's `face-extra--narrow-end` on
   stale-stamp geometry, then the walk's `line-end-from` after the
   `:before-pass3-walk` pre-clear), and reflow keystrokes add a layout in
   the walk, `face-extra-vline-refresh` and the stamp's measurement.  Idea:
   pre-clear the edit line before the narrowing so its end is clean and the
   walk can hop over a stored record.  ~2–5% guess; medium chunk, regression
   risk around lines crossing the walk's end.  Count `vertical-motion` and
   `window-text-pixel-size` calls per keystroke first.
3. **Org's own self-insert work, ≈5%:** `org-fold-core--fix-folded-region`
   2%, `org-element--cache-after-change` 1.4%, `org-num--verify` 1%
   (`org-num-mode` is in `org-sty--known-eval-modes`; turning it off for
   prose would save the 1%).  Not ours; levers are config only.
4. **User completion config, ≈5% (not in this repo):**
   `corfu-auto--complete-deferred` → `yasnippet-capf` →
   `thing-at-point-looking-at` ≈4%, `orderless` filtering ≈1.5%.  It runs
   synchronously in a timer and can cause latency spikes in prose.
5. **`face-extra--pre-command` 1.8%** (`vertical-motion` 1.2%): the cached
   visual BOL/EOL recompute when point leaves the cached range.
6. **GC ≈2.7%**; `org-appear--post-cmd` 0.7%; `read--expression` 3% is the
   profiler session's own `M-:` evals.

### Profiling recipe (so the next session is comparable)

Turn off `flyspell-mode`, `emojify-mode` (and check it stays off) and
`(setq-local face-extra-chain-sample nil)`; no `M-x`/`M-:` while the
profiler runs (use ` FNP` in the mode line to confirm the probe state);
`(profiler-start 'cpu)`, `(run-with-timer 90 nil #'profiler-stop)`; type
the same memorised text each run; expand with `test/profiler-expand.el`.
To see what region font-lock is handed per keystroke, advise
`font-lock-fontify-region` `:before` to log `(beg end size idle this-command)`
and add an `after-change-functions` logger (depth 95) recording
`previous-/next-single-property-change` of `fontified` around the edit; the
`jit-lock-after-change-extend-region-functions` value says who widens it.

### Outstanding elsewhere (not performance; details in their own sections)

Multi-character edits and undo (above, under Known planned work), the
mid-paragraph spacing bug, spacing loss, initial-open passes 1–2 gaps,
one-word overflow, right-margin double-subtract, footnote gap with
org-cite-appear, stale `test/test-horizontal-layout.el` (21 failures) and
`test/test-variable-spacing.el` (15), release prep, and
`face-extra-reset-on-return-mode` (to be deleted once its causes are fixed).

## Architecture notes — `body` face model

> **Ownership note:** `body` (formerly `text-body`) and the bare-text scan loop now live in `body-face.el`.  The move from `variable-spacing.el` is complete.  `defface body` is `'((t :inherit default))` — neutral, no sizing opinion; height is supplied by the style config (`(body . (:height 2.0 :variable-spacing-ratio 1.6))` in `wp-faces`).

Body-text sizing uses `default` as a true floor (very small, e.g. 6pt);
body text opts in to a larger `body` face via two orthogonal mechanisms:

1. **Buffer-local face remaps** (`face-remap-add-relative`): a curated list
   of faces (`body-face-org-content-faces`) each receive `(:inherit body)`
   injected into their effective attribute chain.  Three populations:
   - Heading faces `org-level-1`…`org-level-8` — applied by Org as
     `font-lock-face`; remap is the only way to lift them above the floor.
   - Primitive emphasis faces `bold`, `italic`, `underline` — applied by
     Org's anchor functions directly as `face`; without a remap they would
     fall to the floor.
   - Content block / inline markup faces: `org-quote`, `org-verse`,
     `org-block`, `org-block-begin-line`, `org-block-end-line`, `org-table`,
     `org-formula`, `org-code`, `org-verbatim`, `org-link`, `org-link-id`,
     `org-cite`, `org-cite-key`, `org-footnote`, `org-list-dt`.

2. **After-fontify pass** (`font-lock-fontify-keywords-region` `:after`
   advice, installed permanently by `face-extra.el` at load time): after Org's
   complete keyword list has run for each jit-lock chunk, `body-face--org-stamp-body-text`
   scans the region for characters with *neither* `face` nor `font-lock-face`
   (plain paragraph text Org leaves bare) and stamps `body` on those runs,
   skipping bare `\n` characters.  Stale stamps are cleared before re-stamping
   so that text newly covered by an Org face does not retain a stale stamp.
   The advice targets `font-lock-fontify-keywords-region` (not the outer
   `font-lock-fontify-region`) because that inner function is called with the
   already-extended `[fstart, fend]` bounds that jit-lock marks as clean —
   advising the outer function would miss text covered by region extension.

On `body-face-mode` **disable**: `body-face-remove-body-face` is called over
the full buffer to clean up stamps.

`body` `:height` is expressed as a float `2.0` in the style config (via
`(body . (:height 2.0 :variable-spacing-ratio 1.6))` in `wp-faces`) relative
to `default`, so `text-scale-mode`'s float multiplier on `default` propagates
through `body` to all content faces correctly.  The floor remap on `default`
remains absolute (`variable-spacing-floor-height`), so metadata elements
stay small regardless of text scale.

### Content and metadata face lists

Two `defcustom` lists (now in `body-face.el`) govern which faces receive
the `body` remap and which are exempt from the after-fontify stamp:

  - **`body-face-org-content-faces`** — document content: headings,
    body blocks, tables, quotes.  Receive a buffer-local
    `(:inherit body)` remap on `body-face-mode` enable.  The after-fontify
    pass also skips them (they are already sized).

  - **`body-face-org-metadata-faces`** — structural annotations:
    drawers, property blocks, keyword tags, block delimiter lines.
    Receive no remap.  Also excluded from the stamp so they inherit
    floor size from the `default` remap.

The distinction is functional, not visual: a user may style metadata
faces at any size.  "Metadata" means the element is about the document
rather than part of its readable content.

**`org-document-title` vs `org-document-info-keyword`:** `org-document-title`
is the face for the rendered title value — it is content.
`org-document-info-keyword` is the face for the `#+TITLE:` tag itself — it
is metadata.  Both are handled correctly by their respective lists.

**Per-document customisability:** both lists are `defcustom` values and
can be set buffer-locally via `setq-local` in file-local or dir-local
variables.  This is the intended hook for the document portability /
style-snapshot feature: the snapshot captures and restores these lists
alongside the style plist so that another user's Emacs renders the
document identically without requiring the same global configuration.

### Per-face styling in org-sty

The `org-sty-alist` plist separates three concerns:

  1. **`default` remaps** (`:font`, `:font-size`) — handled buffer-locally
     by `--apply-font`.
  2. **Document-wide mode toggles** (`variable-spacing-mode`, `hl-line-mode`,
     etc.) — handled by `:eval`; idempotent.
  3. **Face attribute overrides** (heading heights, block backgrounds, etc.)
     — handled via `:faces` / `org-sty-remap`; buffer-local, tracked, and
     cleaned up on style change or buffer kill.

#### Why `set-face-attribute` in `:eval` is wrong

`set-face-attribute` with `frame = nil` mutates the global face definition.
In a multi-buffer session this means face changes leak across all buffers and
are never reversed when a style is re-applied, a tag is changed, or the
buffer is killed.  `face-remap-add-relative`, by contrast, is buffer-local
and fully reversible via `face-remap-remove-relative`.

#### `org-sty-default` is always the base layer

`org-sty-default` is applied to **every** Org buffer before any tag-specific
style is layered on top.  It is not a fallback for untagged buffers — it is a
permanent base.  Tag styles are additive layers over it, not replacements for
it.  This is an explicit architectural norm, not an implementation accident.

#### Two mechanisms, one implementation path

**1. `:faces` declarative key**

A `:faces` key in the style plist accepts an alist of `(FACE . ATTRS-PLIST)`
pairs.  It is pure syntax sugar: `--apply-faces` iterates the alist and calls
`org-sty-remap` for each entry.  Example:

    ("thesis" . (:font "Times New Roman" :font-size 12
                 :num-level 3 :indent nil :olivetti-width 68
                 :faces ((org-level-1 . (:height 2.4))
                         (org-level-2 . (:height 2.2))
                         (org-quote   . (:slant italic
                                         :variable-spacing-ratio 1.0)))
                 :eval (progn
                         (variable-spacing-mode 1)
                         (org-title-fold-mode 1))))

**2. `org-sty-remap` helper**

For cases requiring runtime values or conditional logic, a public helper is
available for use inside `:eval`:

    (org-sty-remap FACE &rest ATTRS)

It installs a buffer-local face remap for FACE (handling
`:variable-spacing-ratio` specially — see below) and records the cookie into
the same tracked list as `:faces`.

#### Stacked remaps — Emacs norms apply

Remaps follow the standard Emacs `face-remap-add-relative` stacking model.
The default style's remaps are installed first; tag-style remaps are
installed on top and take priority on attributes they specify.  There is no
deep per-face attribute merge and no nil-out mechanism.  To override an
attribute set by the default style, supply an explicit value in the tag style
(e.g. `:slant normal` to cancel `:slant italic`).  This matches how Emacs
face remapping works everywhere else.

#### Cookie tracking and idempotency

A single buffer-local list `org-sty--face-remap-cookies` holds all cookies
from both `:faces` and `org-sty-remap` calls.  On each call to
`org-sty-apply`, all cookies are removed via `face-remap-remove-relative`
(and symbol-property side-effects reversed — see below) before the full
style is re-applied.  Re-applying a style is therefore fully idempotent.

#### `:variable-spacing-ratio` dispatch

`:variable-spacing-ratio` is not a standard face attribute and cannot be passed to
`face-remap-add-relative`.  Both `--apply-faces` and `org-sty-remap` detect it
via the `face-extra--registry` lookup (it is a registered extra property), strip it
from the attrs plist, and route it to `face-extra-add-relative` (buffer-local),
storing the cookie in `org-sty--face-remap-cookies` alongside the standard remap
cookies.  Teardown calls `face-extra-remove` on those cookies.

If `face-extra` is not loaded (unusual — `org-sty` now requires it), `:variable-spacing-ratio`
entries are silently skipped.

#### What stays in `:eval`

`:eval` remains correct for:

  - Enabling/disabling minor modes (`variable-spacing-mode`, `org-title-fold-mode`, etc.)
  - Any logic requiring runtime conditions or imperative sequencing

All face attribute changes should go through `:faces` or `org-sty-remap` so
they are tracked and cleaned up correctly.  Bare `set-face-attribute` calls
in `:eval` are now an anti-pattern.

## Emacs version requirement

- `org-title-fold` requires Org 9.6+ (`org-fold-core`).
- `variable-spacing` uses `org-element-at-point` with the element cache;
  requires a recent Org (9.5+ for reliable cache behaviour).
- All files use `lexical-binding` and standard `cl-lib`; no Emacs version
  below 27 is supported.

---

## Page layout — design decisions

Decisions recorded from design session. Not yet implemented.

### Physical measurements (`page-metrics.el`)

All user-facing measurements are expressed in **mm, pt, or inches**.  Pixels
are an internal derived quantity.  A new `page-metrics.el` module is the
single source of truth for all physical → pixel conversions; no other module
does raw DPI arithmetic.

```elisp
(page-metrics-mm-to-px mm &optional frame)
(page-metrics-pt-to-px pt &optional frame)   ; face :height = (* 10 pt)
(page-metrics-in-to-px in &optional frame)
(page-metrics-px-to-mm px &optional frame)
(page-metrics-char-width-px &optional frame) ; default face char width in px
```

All functions accept an optional `frame` argument so they work correctly on
multi-monitor setups where DPI varies per display.  Measurements are
recomputed on `move-frame-functions` (monitor change) and
`window-size-change-functions` (geometry change).

**DPI source:** `(/ (display-pixel-width frame) (display-mm-width frame))`.
This is unreliable on X11 (often reports 96 dpi regardless of actual
screen).  A user-overridable `page-metrics-dpi-override` per frame should be
provided so the user can supply the real physical DPI.

**Char-width rounding:** fill-column and character-column measurements are
derived from pixels by dividing by `(frame-char-width frame)`.  All rounding
happens at the conversion boundary inside `page-metrics.el`; internal
calculations stay in pixels as long as possible.

### Page width and wrapping

**Foundation: `olivetti-mode`.**  Olivetti already handles centering a
fixed-width body in the window and degrades gracefully when the window is
narrower than the body.  It is the foundation for page-width control rather
than a replacement.  `page-metrics-apply` feeds Olivetti an integer body
width derived from physical measurements:

```elisp
(setq olivetti-body-width body-cols)
; body-cols = round(body-px / frame-char-width)
; body-px   = body-pt × font-info[2] × 10 / face-default-height-tenths
```

**`text-scale-mode` is handled by Olivetti internally** via
`olivetti-scale-width`, which reads the `:height` factor from
`face-remapping-alist` and scales the pixel body width accordingly.
`page-metrics-apply` does NOT need to be called on text-scale changes;
the integer `olivetti-body-width` stays constant and Olivetti zooms the
page correctly on its own.

**Column round-trip and print correspondence.**  The current approach
converts physical mm → px → integer columns, then Olivetti converts
columns → px again internally (`olivetti-normalize-width` multiplies by
`frame-char-width`).  The `round()` in both directions introduces up to
`frame-char-width / 2` pixels (~4–5 px) of error — acceptable for screen
display but not for pixel-perfect screen/print correspondence.

The correct long-term path is to **bypass the column round-trip entirely**
and drive Olivetti's layout with pixels throughout.  Olivetti's internal
layout already operates in pixels; the only lossy step is `set-window-margins`,
which only accepts integer column counts.  The pixel-precise alternative is
to express all page geometry through **fringes** (`set-window-fringes` takes
integer pixels):

- Outer fringe = desktop colour, sized to centre the page in the window
- Inner fringe = physical page margin (left/right gutter)
- Zero character margins

This eliminates `set-window-margins` entirely.  The body width the display
engine renders into becomes `window-pixel-width − 2×outer-fringe −
2×inner-fringe` in exact pixels, and word-wrap fires at the correct physical
boundary.  Implementing this requires overriding or forking
`olivetti-set-window`; the rest of Olivetti (window-resize hooks, split-window
handling, mode-line) can be reused.

Questions added by user: does emacs have a concept of outer and inner fringes? Will they render as we like, with a different background colour for the "desktop" vs the page "margin"? Alternatively, could we modify the window-margins to use a different width character? Perhaps with a pixel-wise :display property as we're doing for justification padding, or substituting some other space for the frame-char-width space?

### Window narrower than the page

**First choice — revert to non-paginated view.**  When
`window-pixel-width < page-pixel-width` (i.e. Olivetti cannot maintain the
declared body width), pagination is disabled for that window and a
mode-line indicator or message informs the user.  The document remains fully
editable; only the page-break overlay and footnote-zone rendering are
suppressed.  Non-paginated view is the same as the current `variable-spacing`
+ `horizontal-layout` baseline.

**Re-enabling pagination.**  The user controls zoom via `text-scale-mode`
(decreasing zoom reduces the effective pixel width of the body).  After each
`text-scale-mode` change the page-layout layer checks whether the window is
now wide enough for the current body width and, if so, automatically
re-enables pagination without prompting.  The check also fires on
`window-size-change-functions`.

**Second choice — auto-fit zoom.**  If it becomes desirable to stay in
paginated view at all times, zoom can be computed as
`window-pixel-width / page-pixel-width` and applied as a buffer-local face
height multiplier on `default`.  Because scaling is uniform, fill-column in
characters is invariant (the zoom factor cancels in
`text-area-px / char-width-px`), so line breaks do not change.  This is
complex to wire correctly and is deferred until the first choice proves
insufficient.

**Horizontal scroll is not an option.**  Emacs's `word-wrap` always fires at
the window text-area boundary.  There is no mechanism to make it wrap at a
column wider than the window.  `truncate-lines t` removes wrapping entirely
and does not provide a fixed wider wrap point.  This was investigated and
confirmed at the C display-engine level (`it->last_visible_x` in `xdisp.c`).

### Page background and chrome

**Desktop / page separation.**  `default` face is remapped buffer-locally to
the desktop colour (gray).  A low-priority buffer-spanning overlay with
`:extend t` paints the text area page-white.  Fringe face is remapped
buffer-locally to the desktop colour.  Margin areas inherit from `default`
and therefore show the desktop colour without additional work.

**Left border.**  `line-prefix` and `wrap-prefix` are set to a propertized
border character (e.g. `▏`) appearing at the left edge of the text area on
every screen line, including continuations.

**Right border.**  No clean solution: Emacs has no `line-suffix` text
property.  Deferred.  Options when revisited: fringe bitmap at the inner
edge of the right fringe, or per-line `after-string` overlays (expensive).

**Document zoom** is separate from `text-scale-mode`.  `text-scale-mode`
remains the user's accessibility/preference control.  Document zoom is a
multiplier on the style's declared font size, either auto-computed (auto-fit)
or user-pinned (100% view).

### Pagination — prerequisite

~~**Fix `variable-spacing--spacer` off-screen height before implementing
pagination.**  Replace the `frame-char-height` fallback with: effective face
`:height` resolved from `face-remapping-alist` → converted to px via frame
DPI × `variable-spacing-ratio`.  This must work for arbitrary buffer
positions with no window.  Pagination requires reliable cumulative line
heights across the entire buffer, including off-screen content.~~  **DONE.**
`frame-char-height` removed; replaced with `face-font` + `font-info` on
`(selected-frame)` as the fallback frame.  `face-font` is called in the
current buffer's context so it correctly consults the buffer-local
`face-remapping-alist` regardless of whether a live window exists.

### Pass 4 — height cache architecture

Pass 4 is the page-height accumulator: it walks the buffer summing per-line
pixel heights to determine where page breaks fall.  It runs as a **separate
idle-timer pass**, after jit-lock has settled for the region being walked
(passes 1–2 must have stamped `line-prefix` spacers before any line height
is measured).

#### Height source

A logical line's pixel height is derived entirely from text properties
already in the buffer — no window or `window-text-pixel-size` call is needed:

```
per_vis_px      = max(spacer_px, char_height_px)
line_height_px  = n_visual_lines × per_vis_px
```

`spacer_px` is the `:height` value inside the `line-prefix` display spec
stamped by pass 1.  `char_height_px` is `font-info` index 2 for the
effective face at that position.  Both are readable off-screen.

**Why `max`, not `+`.**  Variable-spacing sets the `line-prefix` space to
`ratio × char_height` — the *total* desired line height, not the extra space
above the character.  Emacs renders each visual line at
`max(line-prefix-height, char-height)`, so the two heights compete rather
than stack.  Adding them would approximately double the measured line height
and produce page breaks at roughly half the correct frequency.

**Invisible lines (metadata) have height 0.**  `page-layout--measure-line`
checks `(invisible-p lbeg)` before measuring; if the line is invisible under
any active fold spec (Org drawer fold, `org-title-fold`, etc.) it returns 0.
This ensures that hidden drawers and `#+KEYWORD:` lines never shift page
break positions — they are transparent to the page engine regardless of
whether they are currently revealed by a posframe or any other mechanism.

A multi-visual-line (wrapped) logical line contributes one spacer per
visual sub-line (each visual BOL carries the `line-prefix` stamp), so the
total logical-line height is the sum over all its visual sub-lines.

#### Window resize

The height cache is **not** invalidated on window resize.  Olivetti absorbs
resize events by growing or shrinking its fringes, keeping the text-area body
width constant.  Line wrapping therefore does not change, and all cached
heights remain valid.  (This holds strictly once Olivetti is switched to
pixel-width fringe geometry; with the current char-width margin approach
there is up to `frame-char-width / 2` of rounding error at the body edge,
which is acceptable for now.)

The only resize event that matters to pagination is the window becoming
**narrower than the page** — in that case pagination is disabled entirely
and the buffer falls back to a non-paginated view.  This is a simple
boolean check on each `window-size-change-functions` call; no cache work.

#### Per-line height cache

Per-logical-line pixel heights are stored as a text property
(`page-layout--line-height-px`) at each logical BOL.  `after-change-functions`
clears this property on the affected line(s) — the *only* work done on the
hot path.  Heights are recomputed lazily by Pass 4 when first needed after
invalidation.

Markers are **not** used for per-line storage.  Markers impose O(lines-after-
edit) update cost on every buffer modification.  Text properties shift with
the text at the C level with no per-property overhead.

#### Chunk vector

To avoid O(N) forward-line walking for prefix-sum queries (e.g. "what is
the cumulative pixel height at line 2000?"), logical lines are grouped into
variable-size chunks.  The chunk vector is a buffer-local Lisp vector of
`[marker chunk-height-px]` pairs:

- `marker` — points to the logical BOL of the first line in the chunk.
  Only O(N/K) markers exist (one per chunk, not one per line), so marker
  update overhead is negligible.
- `chunk-height-px` — sum of `page-layout--line-height-px` for all lines
  in this chunk, or `nil` if stale.

**Critical: each entry stores the chunk's own height, not the cumulative
total from the buffer start.**  This makes edit invalidation local: an edit
stales exactly one chunk entry, never any other.

Prefix-sum query for position P:
1. Binary-search the chunk vector by marker position → chunk C containing P.
2. Sum `chunk-height-px` for chunks 0 … C-1 (pure vector arithmetic;
   recompute any `nil` entries encountered by walking that chunk's lines).
3. Walk within chunk C from its marker to P, summing `page-layout--line-height-px`.

Total cost: O(N/K) additions + O(K) `forward-line` calls.  With K = 64 and
N = 10,000: ~220 operations ≈ 70 µs.  With K = 64 and N = 100,000: ~1,630
operations ≈ 0.5 ms.

#### Chunk rebalancing (idle, not on hot path)

`after-change-functions` does **not** restructure the chunk vector.  On a
newline insertion it increments a buffer-local counter
`page-layout--new-lines-since-rechunk`.  When that counter crosses K (the
target chunk size), an idle timer is scheduled to run
`page-layout--rechunk`:

- Walk each chunk from its marker; count lines to the next chunk's marker.
- Any chunk over 2K: insert a new `[marker-at-midpoint nil]` into the
  vector at that position.  New entries are stale (nil); heights are
  recomputed lazily.
- Fragmentation from deletion (many sub-K/4 chunks) is not aggressively
  repaired — it is harmless in practice and can be addressed if profiling
  ever shows it matters.

Chunk vector operations are O(C) where C = N/K ≈ 156 for a 10,000-line
document at K = 64.  This is negligible even as a synchronous operation,
but it stays off the hot path regardless.

#### Visual-line subdivision for mid-paragraph page breaks

When pagination determines a page break falls *within* a wrapped logical
line, it needs the positions of that line's visual sub-line BOLs to place
the break overlay correctly.  `line-move-visual` is called **on demand for
that specific logical line only** — not pre-cached across all wrapped lines.

This keeps the common case (break at a paragraph boundary) entirely free of
`line-move-visual` cost.  The uncommon case (break mid-paragraph) pays for
exactly one paragraph's worth of `line-move-visual` calls per page, which
is acceptable.

#### Idle-timer ordering

Pass 4 must fire *after* jit-lock has settled and passes 1–2 have stamped
`line-prefix` for the region being walked.  The idle delay for Pass 4 should
be strictly greater than the pass-3 flush delay (`face-extra--pass3-flush-delay`,
default 2.0 s) so the full pipeline has settled before page breaks are
recomputed.  A recommended default is 3.0 s idle.

### Page break and footnote zone rendering

**First choice — monolithic overlays + `pixel-scroll-precision-mode`.**
Page breaks are thin overlays (a few display lines) at the break position in
the buffer.  The footnote zone is a single `before-string` overlay containing
all footnote content for that page.  `pixel-scroll-precision-mode` (Emacs
29+) scrolls through large display elements incrementally and resolves the
scroll-jerk issue that monolithic overlays otherwise cause.  This is the
lowest-complexity approach and the correct starting point.

**Second choice — ephemeral anchor characters.**  If `pixel-scroll-precision-mode`
is insufficient (e.g. Emacs < 29, or very dense footnote pages), insert N
characters from the Unicode private-use area (U+E000–U+F8FF) just before the
page break — one per footnote display line.  Each character:

- Has `(display "")` — invisible in the buffer
- Is inserted with `(let ((buffer-undo-list t) (inhibit-modification-hooks t)) ...)`
  so it is absent from undo history and does not trigger Org's change hooks
- Carries a single-line `before-string` overlay with one line of footnote content
- Is marked with an `org-sty-ephemeral` text property

N independent one-line overlays at N distinct buffer positions scroll
smoothly because the display engine handles each as a separate display line.

**Ephemeral characters must never reach disk.**  A `write-file-functions`
hook collects the buffer string, strips all characters bearing the
`org-sty-ephemeral` property, and writes the stripped content to disk,
returning `t` to suppress the normal save.  Autosave is disabled
buffer-locally (`(setq-local auto-save-default nil)`) to avoid the autosave
path bypassing the hook.

Use **non-newline** private-use characters, not `\n`.  Org's parser treats
extra `\n` characters as paragraph separators; private-use characters in a
text run are ignored by Org's structural parser.

**Footnote side window (UX fallback).**  If overlay-based footnote rendering
proves unworkable, a dedicated split window below the body window shows the
current page's footnotes in a separate buffer updated by a
`window-scroll-functions` hook.  This gives correct scrolling performance at
the cost of showing only one page's footnotes at a time, with a visible snap
at page boundaries.

**Child frame per page (long-term / exploratory).**  Each page is a child
frame of fixed pixel dimensions, split into header / body / footnote /
footer windows.  A pool of ~3 frames is recycled as the user scrolls (virtual
scroll view).  Correct scrolling and footnote placement at no overlay cost.
Requires: pagination as a prerequisite, a custom scroll-event model
(replacing Emacs's built-in), and careful focus/input routing.  Not planned
for near-term implementation; noted here so the architecture is not designed
in a way that forecloses it.

**Recycler-view pagination — recalled design sketch (from the owner's
memory, 2026-12-12; no earlier chat or file records it; NOT designed, NOT
implemented).**  The child-frame idea above, fleshed out:

- *Host buffer + position-relative child frames.*  The document buffer is
  shown in a "host" window.  Page frames are child frames positioned
  relative to host-buffer positions, not independent top-level windows.
- *One very tall line per page in the host.*  The host buffer displays one
  very tall display line per page, so the host window's scroll bar (and
  scroll position) represents the whole document at the right scale.  The
  child frames sit over those tall lines and show the real content.
- *Pool of ~3 frames, recycled.*  Only the pages at or near the viewport
  have a live frame; as the user scrolls a frame is re-pointed at the next
  page (as in Android's RecyclerView), so cost is bounded by the pool, not
  the page count.
- *Buffer narrowing per page.*  Each page frame shows its page's range of
  the document via narrowing (indirect buffers or per-window narrowing;
  the choice is open).  Consequence to work out: `face-extra` state is
  per buffer (jit-lock, line records, char-width cache, justify ring, pass-3
  pending region, `face-extra--vline-*`), so the choice between one buffer
  narrowed per frame and an indirect buffer per frame decides what is
  shared.
- *Footnotes stay inline in the body text.*  Footnotes are rendered inside
  the page body by `org-footnote-extra` (as today); they are NOT moved to a
  separate footnote window or a footnote zone.  This is a deliberate
  decision: the current inline rendering works well.  It makes the
  "Footnote side window" fallback above and a per-page footnote window
  unwanted for this design.  The page's height accounting (Pass 4) must
  therefore include footnote lines as ordinary body lines.  Editing helpers
  for the `[fn:...]` tags are a separate item; see "Footnote editing and
  consistency helpers" below.
- *Still open (not discussed or not remembered):* scroll-event model
  (host scroll vs frame scroll, wheel/touchpad, `pixel-scroll-precision`),
  point and selection crossing page boundaries, focus routing between
  frames, how frame size/position tracks the host's tall line (including
  during text-scale and window resize), how a page-height change while
  typing moves later page boundaries (re-narrow, re-flow), and how
  `face-extra`'s per-keystroke machinery behaves when the edited line is in
  a recycled frame's window.

### Print correspondence (long-term goal)

The ultimate goal of the page layout system is **pixel-perfect
screen/print correspondence**: a document that looks identical on screen
and on paper, with line breaks, page breaks, and element positions
matching between the two renderings.

This requires two things to be true simultaneously:

1. **Screen geometry is physically accurate.**  The body width in pixels
   must equal `text-area-mm × px/mm` with no rounding error.  The current
   column-based approach introduces up to `frame-char-width / 2` (~4–5 px)
   of error per edge.  The fix is to express all geometry through
   `set-window-fringes` (pixel-accurate) rather than `set-window-margins`
   (column-quantized); see the "Page width and wrapping" section above.

2. **Print output uses the same metrics.**  When printing via
   `ps-print`, `htmlize` + browser, or an Org export backend, the
   rendered widths, spacings, and page breaks must be computed from
   the same physical measurements (`page-metrics-*` vars) that drive
   the screen layout — not re-derived independently from the export
   backend's own defaults.  This means org-sty must either hook into
   the export pipeline to inject the correct page geometry, or produce
   output (e.g. CSS/PostScript) that encodes those measurements
   directly.

These two are independent prerequisites: screen accuracy can be
implemented without touching export, and export integration does not
require screen accuracy.  Both are long-term work; neither is planned
for the near term.  Do not design the `page-metrics` API in a way that
forecloses either path — keep physical measurements as first-class
values rather than deriving everything through Emacs pixel coordinates.

### Visual page chrome — design decisions

This section records the agreed design for the full visual page layout: the
"desktop" gap around each page, physical top/bottom margins with a page
number footer, and the treatment of metadata (drawers, keywords) that does
not appear in print.

#### Page break overlay structure

Each between-page break is a single zero-width overlay at the visual BOL of
the first line of the new page.  Its `after-string` encodes the complete
visual gap between the two pages:

```
"\n"                         ← close the last text line of page N
[bottom margin space]        ← blank, page-metrics-margin-bottom-px tall,
                               break face, full text-area width
[footer line]                ← page N number, centred in text area,
                               footer face; omitted on page N = 0
[desktop bar]                ← the coloured separator, 1 char-cell tall
[header line]                ← optional; currently unused
[top margin space]           ← blank, page-metrics-margin-top-px tall,
                               break face, full text-area width
```

Each of the blank margin spaces is a `(space :width (W) :height (H))`
display spec in the break face — the same pixel-space technique used for the
bar itself.  `W` = `window-text-width` (pixelwise); `H` =
`page-metrics-margin-{bottom,top}-px` converted via `page-metrics-mm-to-px`.

The footer string is right-aligned (or centred) within the text area using
the same `(space :align-to ...)` technique as Pass 3 alignment.

#### Top-of-document overlay

The very first page has no preceding break overlay, so no top margin or
desktop gap appears above it by default.  A dedicated overlay at
`(point-min)` with a `before-string` supplies this:

```
[desktop bar]                ← same bar as between pages
[top margin space]           ← page-metrics-margin-top-px
```

`before-string` at position 1 appears above the first character of the
buffer — no buffer modification required.  This overlay is stored under
key `0` in `page-layout--overlays` and is placed unconditionally when
`page-layout-mode` is enabled, not driven by the height accumulator.

#### End-of-document overlay

The last page needs a bottom margin and footer below its final text line.
A dedicated overlay near `(point-max)` with an `after-string` supplies:

```
"\n"
[bottom margin space]        ← page-metrics-margin-bottom-px
[footer line]                ← last page number
[desktop bar]                ← trailing desktop
```

This overlay is stored under a reserved key (e.g. `page-layout--eod-key`
= `-1`) in `page-layout--overlays`.  It is repositioned whenever the last
page break moves (i.e. whenever `page-layout--max-page` changes).

#### Margin space pixel height

`page-metrics-margin-{top,bottom}-px` are not exposed by `page-metrics.el`
directly; derive them via:

```elisp
(page-metrics-mm-to-px page-metrics-margin-top)
(page-metrics-mm-to-px page-metrics-margin-bottom)
```

These values change with the document's page-size setting and must be read
at overlay-construction time (not at file load).

#### Metadata visibility and page height

Drawers (`:PROPERTIES:`, `:LOGBOOK:`, etc.) and `#+KEYWORD:` lines below
`#+TITLE:` do not appear in print and must not affect page break positions.

**Hiding:**
- `#+KEYWORD:` lines are already handled by `org-title-fold-mode`.
- Drawers are folded via `(org-fold-hide-drawer-all)` when `page-layout-mode`
  enables; restored via `(org-fold-show-all '(drawers))` on disable.

**Height accounting:**
- `page-layout--measure-line` returns 0 for any line where `(invisible-p
  lbeg)` is non-nil (any active Org fold spec).
- This is a hard invariant: hidden content is always height 0 from the page
  engine's perspective, regardless of how it is revealed.

**Revealing metadata without disrupting layout — posframe (planned):**
- When point enters a hidden region, a child frame (`posframe`) appears
  positioned just below (or at) the last visible buffer position before the
  hidden block.
- The posframe displays an indirect buffer narrowed to the hidden lines plus
  a small context window (N lines above and below), so the user sees where
  in the document the metadata lives.
- Edits in the posframe are live edits to the main buffer (indirect buffer
  semantics).
- The posframe is dismissed on `C-g`, on `post-command-hook` detecting point
  has left the trigger region, or on `page-layout-mode` disable.
- The main buffer's page geometry is unaffected: the hidden lines remain 0
  height throughout.
- **Open question:** should `org-block-appear` also migrate to posframe for
  `#+begin_/#+end_` delimiter reveal?  Arguments for: consistent model,
  delimiter lines are also height 0 so page breaks never shift near blocks.
  Arguments against: block bodies *are* visible in the main buffer so inline
  reveal is less surprising; posframe for a single delimiter line may feel
  heavyweight.  Decision deferred; both modes remain independent for now.
- **Dependency:** `posframe` package.  Soft-required (`require 'posframe nil
  t`); graceful fallback to inline reveal if not available.

### Implementation order

1. ~~`page-metrics.el` — physical unit conversions, font-metric px/pt~~  DONE
2. ~~`variable-spacing--spacer` off-screen fix — `face-font` + `font-info`
   on `selected-frame`; no `frame-char-height`~~  DONE
3. ~~Pass 4 height cache (`page-layout.el`) — per-line text-property cache,
   idle-timer pagination driver, break overlay placement~~  DONE (chunk-vector
   optimisation deferred)
4. ~~`per-vis` formula fix — `max(spacer, char-h)` not `spacer + char-h`~~  DONE
5. **Top-of-document overlay** — `before-string` at `(point-min)` with
   desktop bar + top margin; stored as page 0 in `page-layout--overlays`.
6. **Full page-break overlay** — expand `page-layout--place-break` to
   emit bottom margin + footer + desktop bar + top margin instead of the
   current single-line bar.
7. **End-of-document overlay** — trailing desktop bar + bottom margin +
   footer for the last page; repositioned when `page-layout--max-page` changes.
8. **Invisible-line height guard** — `page-layout--measure-line` returns 0
   for lines where `(invisible-p lbeg)` is non-nil.
9. **Drawer and keyword hiding** — `page-layout-mode` enable/disable calls
   `org-fold-hide-drawer-all` / `org-fold-show-all`.
10. Metadata posframe reveal (`org-metadata-fold.el` or extension of
    `org-title-fold.el`) — planned, not yet designed in detail.
11. Footnote zone — monolithic overlay first; ephemeral anchors if needed.
12. Page background and chrome — desktop colour, page-white overlay, border.
13. Pixel-accurate geometry — fringe-based layout, fork/override
    `olivetti-set-window`; prerequisite for print correspondence.

---

## Bug log

A permanent record of confirmed bugs, their root causes, and fixes.
Entries are never removed — they document patterns that have caused
regressions before and may do so again.

### `org-footnote-extra`: footnote gap jitters on every keystroke while typing in a definition

**Symptom:** When typing inside a named footnote definition, the
pixel-space gap between the superscript label and the body text
alternates between the correct wide value and near-zero on every
keystroke.  The jitter also causes the last word of the first visual
line to flow onto a second visual line and back on alternating
keystrokes (the correct gap is wide enough to push the word off; the
collapsed gap is not).

**File:** `org-footnote-extra.el` —
`org-footnote-extra--fontify-definitions`

**Root cause:** The `label-px` measurement used to compute the gap width
was `(window-text-pixel-size win pfx-beg sfx-end)`, where `sfx-end` is
the position *after* the `]` character.  The `]` character
(`sfx-beg..sfx-end`) carries the gap stamp `(space :width (gap-px))`
from the previous font-lock run.  Font-lock does not clear `display`
text properties between runs, so on every re-fontification (triggered
by `font-lock-multiline` covering the whole definition block) the
old gap stamp is included in `label-px`:

```
label-px  = 0 (hidden [fn:)  +  label_render_px  +  old_gap_px
new_gap   = hang_px − label_render_px − old_gap_px
```

With the correct `old_gap_px = hang_px − label_render_px − bracket_px`
(where `bracket_px` is the natural `]` glyph width, ~5 px):

```
new_gap = bracket_px            ← collapses to ~5 px
```

The following run finds `old_gap_px = bracket_px`, so:

```
new_gap = hang_px − label_render_px − bracket_px   ← correct again
```

This produces a perfect every-keystroke alternation between the correct
gap and a near-zero gap.

**Fix:** Change the end bound of the `window-text-pixel-size` call from
`sfx-end` to `sfx-beg`, excluding `]` from the measurement.  The range
then covers only the hidden `[fn:` prefix (0 px) and the raised label
glyph, which is stable across re-fontifications regardless of what
`display` property `]` carries.

```elisp
;; Before (buggy — includes old gap stamp on `]' in label-px):
(label-px (car (window-text-pixel-size win pfx-beg sfx-end)))
;; After (fixed — excludes `]' entirely):
(label-px (car (window-text-pixel-size win pfx-beg sfx-beg)))
```

**General pattern:** Any font-lock matcher that (a) writes a
`display` property derived from a `window-text-pixel-size` measurement
and (b) measures a range that includes the character it is about to
stamp will produce this alternating-collapse bug.  The fix is always
to exclude the target character from the measurement range, or to
temporarily remove the old stamp before measuring.

---

### Bug: org-quote/verse/block and org-footnote spurious spacing and missing italics (fixed `8c4451a`)

**Symptoms:** In WP Org buffers, `org-quote`, `org-verse`, `org-block`,
and `org-footnote` text received unwanted `line-prefix` height stamps from
`variable-spacing`.  `org-quote`/`org-verse` text was not italic despite
`:slant italic` being declared in the style.

**Root cause 1 — Stale `.elc` shadowing `.el`.**  A compiled bytecode
file was newer than the source, so every `load-file` / `require` loaded
the old committed bytecode.  All config changes were silently ignored.
Symptom: `org-sty--face-remap-cookies` matched exactly the committed
`wp-faces` (15 entries) regardless of what the source said.  Fix: delete
`.elc` files; never commit compiled bytecode for actively edited config.

**Root cause 2 — `org-sty-default :faces` clobbered by shallow merge.**
`org-sty--merge` replaces the `:faces` key wholesale with the override
style's `:faces`.  Suppressors and `:slant italic` entries placed in
`org-sty-default :faces` were silently dropped whenever a WP tag style
was active.  Fix: move all WP-specific face attributes (body ratio,
org-quote/verse slant, suppressors) into `wp-faces` and `wp-eval` where
they survive the merge.

**Root cause 3 — Suppressor timing: `:faces` runs after first
fontification.**  `(variable-spacing-mode 1)` in `:eval` may trigger a
jit-lock cycle before `:faces` runs.  The face-extra cache is built at
that moment without the `:variable-spacing-ratio 0` suppressors for
`org-quote`, `org-verse`, and `org-block`.  `variable-spacing--apply-ratio`
stamps spacers at that point.  Its span-only clear loop never touches
positions in the suppressed set, so those stamps persist even after `:faces`
installs the suppressors.  Fix: install suppressors via `org-sty-remap`
in `:eval` **before** `(variable-spacing-mode 1)`.

**Root cause 4 — `org-footnote-extra-mode` hard-coding ratio 1.0.**
`org-footnote-extra--install-styling` called
`(face-extra-add-relative 'org-footnote 'variable-spacing-ratio 1.0)`.
If the mode ran after `org-sty-apply` (e.g. later in `org-mode-hook`),
it silently overwrote the `:faces` suppressor (ratio 0) that had just
been installed.  Fix: remove the ratio from `--install-styling` entirely.
Spacing policy belongs in the style config (`wp-faces`), not in the mode.
The `:variable-spacing-ratio 0` suppressor in `wp-faces` is still required
because `org-footnote-extra-mode` installs `(:inherit body)` on
`org-footnote`, which would otherwise let ratio 1.6 flow through from
`body`.  Also added `org-footnote-extra-mode 1` to `wp-eval` and
`org-footnote-extra-mode` to `org-sty--known-eval-modes` for clean teardown.

**Diagnostic pattern — when cookies are missing from `org-sty--face-remap-cookies`:**
Evaluate `(mapcar #'car org-sty--face-remap-cookies)` immediately after
`org-sty-apply`.  The list should contain one entry per `:faces` and `:eval`
`org-sty-remap` call.  If entries are missing, cross-reference against the
*committed* `org-sty-alist` (not the source file) — a stale `.elc` will
cause the in-memory alist to match the bytecode, not the edited `.el`.
Check with `(seq-take (plist-get (cdr (car org-sty-alist)) :faces) 3)` to
confirm the live alist reflects the current source.

---

### Bug: `frame-char-width` used as a proxy for face character width in pixel calculations

**Symptoms (recurring pattern):** Any calculation that multiplies a
margin or spacing value (in canonical character widths) by
`(frame-char-width)` to obtain pixels produces wrong results in WP
buffers.  Manifested as:
- Right-margin step 1 writing `wrap-prefix: (space :width 36)` instead
  of `4` at visual-continuation-line BOLs — causing ~45% indentation on
  wrapped lines in `org-quote` blocks.
- `variable-spacing--spacer` returning wrong spacer heights for
  off-screen content (the `frame-char-height` analogue of the same bug;
  now fixed separately).
- `text-align--stamp` computing incorrect `zone` offsets for center/right
  alignment when margins are expressed as face-character-width multiples.

**Root cause:** `(frame-char-width)` returns the pixel width of a
character in the **frame's default font** — the global default face, not
the buffer-local remapped one.  In WP buffers, `variable-spacing-mode`
installs a buffer-local remap on `default` to a small floor face
(e.g. Iosevka Aile 6pt, ~4–5 px/char).  Body text and quote-block text
use `body` → Times New Roman 12pt (~8–9 px/char).  `frame-char-width`
returns the floor font's width, which is roughly half the body font's width.

When a `(space :width N)` display spec is evaluated by the display engine,
`N` (if an integer) means N times the width of a space character **in the
face active at that buffer position** — not N times `frame-char-width`.
So the same integer `N = 4` produces ~36 px in org-quote context (4 × 9 px)
but only ~20 px from `frame-char-width × 4` (4 × 5 px).  The two values
are incommensurable, and mixing them corrupts any arithmetic that tries to
compute slack, offsets, or zone widths.

**General rule:** Never use `frame-char-width` (or `frame-char-height`) as
a pixel-conversion factor for a value that will be stored in or compared
against a `(space :width N)` display spec.  The two live in different unit
systems.

**Correct approaches by use case:**

- **Storing a margin/prefix as a display spec** — use the raw configured
  value (integer number of character widths) directly as `N` in
  `(space :width N)`.  Let the display engine convert using the face's own
  font at render time.  This is what pass 2 (`--apply-margin-right-pass2`)
  does correctly.

- **Pixel arithmetic for alignment offsets** (`:align-to (Npx)`) — resolve
  actual pixel widths via `window-text-pixel-size` on a live buffer position
  with the correct face in context.  `frame-char-width × N` is wrong; use
  the measurement.

- **Justify zone/slack calculation** — do not subtract margins from the
  zone using `frame-char-width × N`.  Instead, ensure the measurement
  (`window-text-pixel-size`) includes the margin display specs (via the
  line-prefix/wrap-prefix and after-string overlay) so that margins cancel
  naturally: `slack = avail − text-px` where `text-px` already includes
  both left and right margin visual widths in the face's own units.

- **Detecting whether a line is "full"** (overflow guard) — measure in
  pixels via `window-text-pixel-size`; never compare character-width values
  to pixel values without a face-aware conversion.

**Fix applied (right-margin pass 3):** Removed `(* (frame-char-width) ...)`
from step 1 of `--apply-margin-right-pass3`, which restores `wrap-prefix` to
left-only at the visual-line BOL.  The raw configured value is used directly,
matching the unit pass 2 stored.  Additionally, the `has-align` suppression
of the right-margin after-string was narrowed to center/right only: for
justify, the after-string must be present during `window-text-pixel-size`
measurement so `text-px = left + body + right` (all in face-character-width
units), giving `slack = underfill` with no unit-system mixing.

---

## Footnote portability — design notes (unimplemented, ideas only)

### The copy-paste key-collision problem

Org footnotes are keyed by name or number (`[fn:2]`, `[fn:smith]`).  When
text containing an inline footnote *reference* is copied from document A into
document B that already has a footnote with the same key, the result is
ambiguous: the reference in B silently binds to B's existing definition
rather than the intended one from A.  The pasted definition (if any) is
either a duplicate or is never inserted at all.

This is a latent data-loss hazard in any workflow that assembles documents
from fragments (e.g. pulling sections from a notes file into a paper).

### Approach 1 — transient inline conversion on cut, migrate on paste

**Cut side:**
- Advise the cut/kill family of functions (at minimum `kill-region`,
  `evil-delete`, `evil-yank`; ideally via `interprogram-cut-function` or
  a `kill-ring-filter-functions` hook once one exists).
- Before the text is placed in the kill ring, scan it for `[fn:KEY]`
  references.  For each, look up its definition in the current buffer and
  splice it inline: `[fn:KEY]` → `[fn:: DEFINITION TEXT]`.  Store the
  transformed text in the kill ring instead of the raw text.

**Paste side:**
- Advise `yank` / `evil-paste-*`.  After insertion, call
  `org-footnote-normalize` or a custom `-migrate` function that:
  - Finds all anonymous inline footnotes `[fn:: ...]` in the pasted region.
  - Assigns each a fresh key (auto-numbered or UUID-based; see Approach 2).
  - Moves the definition to the document's footnote section with the new key.

**Risks and open questions:**
- Enumerating all cut/yank entry points reliably across Emacs, Evil, and
  third-party modes (e.g. `vterm`, `corfu` completion) is fragile.
  `interprogram-cut-function` only fires for system-clipboard writes, not
  kill-ring-only kills.
- Inline footnote definitions can themselves contain markup, links, or even
  nested footnote references — the splice must be recursive or it silently
  loses nested depth.
- The round-trip is lossy for named footnotes (`[fn:smith]`) where the name
  carries semantic meaning; the paste side would assign a new anonymous key.
- Large definitions (multi-paragraph footnotes) produce unwieldy inline
  form; Org's parser handles it, but the kill-ring text becomes hard to read
  and may break tools that inspect kill-ring strings as plain text.

### Approach 2 — UUID keys with display-property numbering

**Core idea:** never use bare integers as footnote keys.  Instead:

- Each footnote is assigned a UUID at creation time:
  `[fn:b3d4f1a2-8e7c-4b9d-a3f1-0c2d5e6f7890]`.
- The displayed number (`¹`, `2`, `[3]`, etc.) is a pure display property
  computed at render time from the footnote's document-order position — not
  stored in the buffer text.
- A buffer-local `org-sty--footnote-order` list maps UUID → display index;
  rebuilt on every `org-element-parse-buffer` cycle (or lazily via an
  after-change hook).

**Copy-paste becomes safe by construction:**
- Copying `[fn:b3d4f1a2-...]` into another document carries the UUID
  verbatim.  If B already has that UUID (essentially impossible), the
  references naturally share a definition — which is the correct semantic.
  In all realistic cases the UUID is globally unique and no collision occurs.
- The definition block travels with the fragment or is absent in B; either
  way the reference is unambiguous.

**Costs and open questions:**
- UUID keys are ugly in raw buffer text.  `org-block-appear`-style hiding
  (show only the display number, reveal UUID on point) is needed for
  authoring comfort — a non-trivial overlay management task.
- Org's own footnote machinery (`org-footnote-action`,
  `org-footnote-normalize`, `org-export-*`) all operate on the raw key
  string.  Export backends will emit the UUID unless intercepted; every
  export path needs a pre-processing step that substitutes display indices.
- `org-footnote-normalize` would destructively rename UUIDs to integers if
  called naively.  It must be either advised to skip UUID-keyed footnotes or
  replaced entirely.
- Interop with vanilla Org users (who share the `.org` file) degrades: they
  see UUID keys everywhere and Org's built-in commands work correctly but
  display raw UUIDs in the minibuffer and in exported output.
- The display-index list must be kept consistent with buffer edits
  (footnotes added/deleted/reordered).  This is the same bookkeeping problem
  as citation numbering in `org-cite`; a similar after-change + idle-recompute
  pattern should work.

### Desired semantics (copy vs cut)

- **Copy** (`kill-ring-save`): the definition travels with the copied text.
  The original definition stays in the source buffer untouched.
- **Cut** (`kill-region`): the definition travels with the cut text.
  Additionally, if the source buffer has **no other reference** to that key
  (i.e. the cut region contained the only reference), the definition block is
  also deleted from the source buffer.  If other references remain, the
  definition is left in place.

### Chosen approach — inline splice on copy/cut, normalize on paste

**Rationale:** this is the minimum-scope path that satisfies the semantics
above without new key management infrastructure.

**Copy/cut side — advise `kill-ring-save` and `kill-region`:**

1. Scan the region text for `[fn:KEY]` references (both named and numeric).
2. For each KEY, look up its definition in the current buffer via
   `org-footnote-get-definition` (or equivalent).
3. Build a modified copy of the region string where every `[fn:KEY]`
   reference is replaced by its inline form `[fn:: DEFINITION TEXT]`.
4. Place the modified string in the kill ring instead of the raw text.
5. **Cut only:** for each KEY where the buffer now has zero remaining
   references (the cut region contained the only one), delete the
   `[fn:KEY] DEFINITION` block from the source buffer.  If other references
   remain, leave the definition in place.

**Paste side — no custom hook required:**

The pasted text is valid Org.  Inline footnotes (`[fn:: ...]`) are a
first-class Org construct; the document is fully readable and exportable
immediately after paste without any further action.

Optionally, advise `yank` to call `org-footnote-normalize` after insertion,
which demotes all inline footnotes in the buffer to numbered definitions at
the bottom.  This can also be left as a manual step (`M-x
org-footnote-normalize`) since it is non-destructive and idempotent.

**Why this avoids key collision:**

Inline footnotes have no key at all in the kill-ring text — the definition is
embedded.  `org-footnote-normalize` assigns fresh sequential numbers when it
promotes them to definition blocks, so there is no risk of clashing with keys
already present in the destination buffer.

**Hook surface:**

`kill-ring-save` and `kill-region` are the canonical Emacs copy/cut
primitives.  Evil's `evil-yank` and `evil-delete` call through to
`kill-new` (and for region operations, to `kill-region`) so advising these
two functions covers both vanilla Emacs and Evil without enumerating every
Evil operator.  The system clipboard path (`interprogram-cut-function`) only
fires for clipboard writes; cross-application paste will not carry
definitions, which is acceptable — this is an Org-buffer-to-Org-buffer
feature.

### Edge cases to handle

- **Nested footnotes:** a definition that itself contains `[fn:KEY2]` refs.
  The splice must recurse; otherwise the pasted definition silently refers
  to a key that may not exist in the destination buffer.
- **Multi-paragraph definitions:** `[fn:: paragraph one\n\nparagraph two]`
  is valid Org but rarely tested.  Verify `org-footnote-normalize` handles
  it correctly before relying on it.
- **Multiple refs to the same key within the copied region:** the splice
  converts every occurrence to inline form; `org-footnote-normalize`
  will create one definition and update all refs to the same new key.
- **Named footnotes (`[fn:smith]`):** the name is lost after splice +
  normalize (the paste site gets a numeric key).  This is acceptable; named
  keys are typically author-assigned for cross-references, and a
  cross-reference that survives copy-paste into a different document is
  unusual.

### Comparison

| | Inline splice (chosen) | UUID keys |
|---|---|---|
| Safe cross-doc paste | Yes (no keys in kill ring) | Yes, by construction |
| Raw buffer readability | Good (numeric keys in dest) | Poor (UUID noise) |
| Export compatibility | Transparent | Requires pre-processing |
| Vanilla Org interop | Transparent | Degrades |
| Implementation scope | Small (2 advices + normalize) | Large (overlay mgmt + export hooks) |
| Named footnotes preserved | No (splice → anonymous) | Yes (UUID is permanent identity) |

No implementation is planned yet.  Record this section so the design space
is not re-explored from scratch when the time comes.

### Footnote editing and consistency helpers (TODO, not designed)

Footnotes are rendered inline in the body text (`org-footnote-extra`), and
this is the intended long-term presentation, including under pagination
(see "Recycler-view pagination" above: no separate footnote window).  Since
the user works with the rendered form, helpers will eventually be needed to
create, edit and maintain consistency with the underlying Org `[fn:...]`
tags: references and definitions in step (no orphan or duplicate keys),
renumbering, jumping between reference and definition, safe
delete/move of a reference together with its definition, and the
copy/cut handling described above.  Scope and UI undecided.
