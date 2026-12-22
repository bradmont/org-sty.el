;;; face-extra.el --- Generic synthetic face-attribute registry and dispatch -*- lexical-binding: t; -*-

;; Author: Brad
;; Keywords: faces, display
;; Version: 0.1.0
;; Package-Requires: ((emacs "27.1") (cl-lib "0.5"))
;; URL: https://github.com/bradmont/org-sty.el

;;; Commentary:

;; `face-extra' provides a generic mechanism for defining synthetic face
;; attributes — properties that drive display effects not expressible as
;; standard Emacs face attributes (e.g. line-spacing ratio, text alignment).
;;
;; A synthetic property is registered once at load time:
;;
;;   (face-extra-define-property 'variable-spacing-ratio
;;     :pass  1
;;     :after nil
;;     :apply #'my-apply-fn   ; called with (spans) = list of (beg end value)
;;     :clear #'my-clear-fn)
;;
;; Properties can be attached to faces globally or buffer-locally:
;;
;;   ;; Global — affects all buffers:
;;   (face-extra-add 'body 'variable-spacing-ratio 1.5)
;;
;;   ;; Buffer-local — per-document styling:
;;   (face-extra-add-relative 'org-quote 'variable-spacing-ratio 1.0)
;;
;; Both return a cookie; pass it to `face-extra-remove' to undo.
;;
;; Passes 1–3 correspond to the rendering pipeline described in AGENTS.md:
;;   Pass 1 — vertical metrics (spacing ratios, space-before/after)
;;   Pass 2 — horizontal bounds (margins, indent, tab stops)
;;   Pass 3 — line-break-dependent (justification, alignment)
;;
;; The after-fontify dispatch (section 5) is wired up in Phase 3.

;;; Code:

(require 'cl-lib)

;; Forward declaration — defined in horizontal-layout.el.
;; Suppresses byte-compiler "free variable" warning when face-extra.el
;; is compiled before horizontal-layout.el.
(defvar text-align--debug)
(require 'face-remap)


;;;; ================================================================
;;;; Section 1 — Registry
;;;; ================================================================

(defvar face-extra--registry (make-hash-table :test #'equal)
  "Global hash table mapping (property . pass) → registration plist.

The key is a cons `(PROPERTY . PASS)' so that the same property symbol
may be registered independently at multiple passes (e.g. a property
that does pass-2 narrowing and pass-3 expansion).

Each entry has the form:
  (:pass PASS :after AFTER-LIST :apply APPLY-FN :clear CLEAR-FN)

where PASS is 1, 2, or 3; AFTER-LIST is a list of property symbols
in the same pass that must run before this one; APPLY-FN is called
once per dispatch with a list of (beg end value) triples; CLEAR-FN
is called with a cookie to undo a global installation.")

(defvar face-extra--pass-order (make-hash-table :test #'eql)
  "Hash table mapping pass number (1, 2, 3) → sorted list of property symbols.

Entries are recomputed by `face-extra--sort-pass' whenever a new
property is registered for that pass.")


(defun face-extra-registered-p (property)
  "Return non-nil if PROPERTY is registered in any pass."
  (or (gethash (cons property 0) face-extra--registry)
      (gethash (cons property 1) face-extra--registry)
      (gethash (cons property 2) face-extra--registry)
      (gethash (cons property 3) face-extra--registry)))

(defun face-extra--validate-after (property after pass)
  "Signal an error if any symbol in AFTER is not registered in PASS.
This enforces that modes defining properties with `:after' dependencies
must be enabled after the modes that own those dependencies.  An error
here means modes were enabled out of order — check the `:eval' block
in your style config and ensure the dependency mode is enabled first."
  (dolist (dep after)
    (unless (gethash (cons dep pass) face-extra--registry)
      (error "face-extra: `%s' (pass %d) has :after `%s' but that \
property is not registered; enable the mode that provides it first"
             property pass dep))))

(defun face-extra--sort-pass (pass)
  "Compute the topological sort order for all properties in PASS.

Updates `face-extra--pass-order' entry for PASS in place.
Signals an error if a dependency cycle is detected.

The algorithm is Kahn's: collect all registered properties for PASS,
build an in-degree map from the :after constraints, and iteratively
remove zero-in-degree nodes."
  (let ((props-in-pass nil))
    ;; Collect all properties registered for this pass.
    ;; Registry keys are (property . pass) cons cells; filter by cdr.
    (maphash (lambda (key _entry)
               (when (eql (cdr key) pass)
                 (push (car key) props-in-pass)))
             face-extra--registry)
    (if (null props-in-pass)
        (puthash pass nil face-extra--pass-order)
      ;; Build adjacency (before → list-of-dependents) and in-degree maps.
      (let ((in-degree (make-hash-table :test #'eq))
            (dependents (make-hash-table :test #'eq)))
        (dolist (sym props-in-pass)
          (puthash sym 0 in-degree))
        (dolist (sym props-in-pass)
          (let ((after (plist-get (gethash (cons sym pass) face-extra--registry) :after)))
            (dolist (dep after)
              ;; dep must run before sym → dep → sym edge.
              (push sym (gethash dep dependents))
              (puthash sym (1+ (gethash sym in-degree 0)) in-degree))))
        ;; Kahn's algorithm.
        (let ((queue (cl-remove-if (lambda (s) (> (gethash s in-degree 0) 0))
                                   props-in-pass))
              (sorted nil))
          (while queue
            (let ((node (pop queue)))
              (push node sorted)
              (dolist (dep (gethash node dependents))
                (let ((new-deg (1- (gethash dep in-degree 0))))
                  (puthash dep new-deg in-degree)
                  (when (zerop new-deg)
                    (push dep queue))))))
          (when (< (length sorted) (length props-in-pass))
            (error "face-extra: dependency cycle detected in pass %d properties" pass))
          (puthash pass (nreverse sorted) face-extra--pass-order))))))

;; `face-extra-mode' is defined here (before `face-extra-define-property')
;; so that `face-extra-mode-require' can call `(face-extra-mode 1)'.
(define-minor-mode face-extra-mode
  "Infrastructure minor mode: active while face-extra dispatch is running.

Enabled by `face-extra-mode-require' when the first property mode
enables in the current buffer; disabled by `face-extra-mode-release'
when the last property mode disables.  Do not toggle directly — use
`face-extra-mode-require' and `face-extra-mode-release' instead."
  :lighter " FExtra"
  :interactive nil
  (if face-extra-mode
      (face-extra--enable-dispatch)
    (face-extra--disable-dispatch)))

(defvar-local face-extra--buffer-users 0
  "Ref count: number of property modes currently active in this buffer.
Incremented by `face-extra-mode-require'; decremented by
`face-extra-mode-release'.  When it transitions 0→1 `face-extra-mode'
is enabled; when it transitions 1→0 `face-extra-mode' is disabled.")

(defun face-extra-mode-require ()
  "Increment the face-extra ref count in the current buffer.

Called from property mode enable bodies (e.g. `variable-spacing-mode',
`horizontal-layout-mode', `body-face-mode').  On the 0→1 transition,
enables `face-extra-mode' (which installs dispatch advice globally and
registers pass-3 jit-lock dispatch in this buffer).

Each call to `face-extra-mode-require' must be paired with exactly one
call to `face-extra-mode-release' in the corresponding disable body."
  (cl-incf face-extra--buffer-users)
  (when (= face-extra--buffer-users 1)
    (face-extra-mode 1)))

(defun face-extra-mode-release ()
  "Decrement the face-extra ref count in the current buffer.

Called from property mode disable bodies.  On the 1→0 transition,
disables `face-extra-mode' (which removes dispatch advice and unregisters
pass-3 jit-lock dispatch from this buffer).

Each call to `face-extra-mode-release' must be paired with an earlier
call to `face-extra-mode-require'."
  (cl-decf face-extra--buffer-users)
  (when (<= face-extra--buffer-users 0)
    (setq face-extra--buffer-users 0)
    (face-extra-mode -1)))

;;;###autoload
(defun face-extra-define-property (property &rest plist)
  "Register a synthetic face PROPERTY with the face-extra dispatch system.

PLIST must contain:
  :pass   Integer 0, 1, 2, or 3 (pipeline pass number).
          Pass 0: bare-text fontification; :apply called as (fn beg end).
          Passes 1–2: inline dispatch; :apply called as (fn beg end value)
          once per span.
          Pass 3: linewise batch; :apply called as (fn spans) where spans
          is a list of (beg end value) triples, one per visual line.
  :apply  Function — see :pass above for call signature.
  :mode   The minor-mode symbol that owns this property (e.g.
          `variable-spacing-mode').  Required.  The dispatcher checks
          `(symbol-value :mode)' before invoking :apply, :before-pass3-walk,
          :pre-change or :post-change in any buffer.  This is how
          globally-registered
          properties are suppressed in buffers where the owning mode is
          not active — the check lives in the dispatcher, not in the
          individual callback functions.

Optional:
  :clear      Function called with a cookie to undo a global installation.
  :after      List of property symbols in the same PASS that must run before
              this property.  Cross-pass references are rejected.  Not valid
              for pass 0.
  :before-pass3-walk  Function called with (beg end) before the pass-3
              visual-line walk.  Used to clear stale pass-3 stamps so
              `vertical-motion' sees natural character widths.
  :pre-change  Pass 3 only.  Function called with (CTX WRAP) from
              `pre-command-hook' before each editing keystroke.  CTX is the
              `face-extra-line' context (the line point is on, as plain
              integers); WRAP is `overflow', `underflow' or nil (always nil
              for now; see ARCHITECTURE.org §2.5a).
  :post-change  Pass 3 only.  Function called with (CTX WRAP) from
              `post-command-hook' after each editing keystroke, before
              redisplay.  CTX is the SAME struct the :pre-change handler
              saw, so its positions are the pre-edit ones.  Handlers MUST
              NOT use `face-extra-vline-beg' or `face-extra-vline-next-beg'
              here to find the edited line: the cache is dropped on any
              deletion.
  :reserve    Function called with (FACE KIND) for each face at a line's
              first character; declares the horizontal space this property
              reserves on that line.  KIND is `first' (the line starts a
              logical line, `line-prefix' applies) or `continuation'
              (`wrap-prefix' applies).  Return nil if FACE has no
              reservation, else a cons (LEFT . RIGHT): the widths, in the
              `:width' units the property stamps (a number is N in
              `(space :width N)'), of the space before and after the text;
              either may be nil.  Valid for any pass; give it to ONE
              registration per property (the values of all registrations
              are summed).  See `face-extra-line-reserve'.
  :intact-end  Pass 3 only.  Function called with (LBEG), where LBEG is a
              known visual line start.  Return the end of that line if the
              property's stored record for it is still valid (the line
              would wrap at the same place), else nil.  The pass-3 walk
              then skips the `vertical-motion' for that line; see
              `face-extra--line-end-from' and ARCHITECTURE.org §2.5a,
              step 8.  A property without it does not stop the walk from
              hopping, provided some other property supplies the record.

Properties are registered at load time, once globally, and remain in
the registry permanently.  Buffer-local lifecycle is managed via
`face-extra-mode-require' and `face-extra-mode-release'."
  (let ((pass         (plist-get plist :pass))
        (mode         (plist-get plist :mode))
        (after        (plist-get plist :after))
        (apply-fn     (plist-get plist :apply))
        (clear-fn     (plist-get plist :clear))
        (before-pass3-walk (plist-get plist :before-pass3-walk))
        (pre-change        (plist-get plist :pre-change))
        (post-change       (plist-get plist :post-change))
        (reserve           (plist-get plist :reserve))
        (intact-end        (plist-get plist :intact-end)))
    (unless (memql pass '(0 1 2 3))
      (error "face-extra-define-property: :pass must be 0, 1, 2, or 3 (got %S)" pass))
    (when (plist-member plist :before-keystroke)
      (error "face-extra-define-property: :before-keystroke was replaced by :pre-change/:post-change"))
    (when (and (or pre-change post-change) (not (eql pass 3)))
      (error "face-extra-define-property: :pre-change/:post-change are valid for pass 3 only"))
    (unless (symbolp mode)
      (error "face-extra-define-property: :mode must be a symbol (got %S)" mode))
    (unless mode
      (error "face-extra-define-property: :mode is required"))
    (unless (functionp apply-fn)
      (error "face-extra-define-property: :apply must be a function"))
    (when (and reserve (not (functionp reserve)))
      (error "face-extra-define-property: :reserve must be a function"))
    (when (and intact-end (not (eql pass 3)))
      (error "face-extra-define-property: :intact-end is valid for pass 3 only"))
    (when (and intact-end (not (functionp intact-end)))
      (error "face-extra-define-property: :intact-end must be a function"))
    (when (and after (= pass 0))
      (error "face-extra-define-property: :after is not valid for pass 0"))
    (let ((ref-key (cons property pass)))
      (when (and (> pass 0) after)
        (face-extra--validate-after property after pass))
      (puthash ref-key
               (list :pass pass :mode mode :after after :apply apply-fn
                     :clear clear-fn :before-pass3-walk before-pass3-walk
                     :pre-change pre-change :post-change post-change
                     :reserve reserve :intact-end intact-end)
               face-extra--registry)
      (when (> pass 0)
        (face-extra--sort-pass pass))
      ;; Invalidate all caches since a new property may affect resolution.
      (face-extra--invalidate-all-caches))))


;;;; ================================================================
;;;; Section 2 — Per-face cache (data structures; populated in Phase 3)
;;;; ================================================================

(defvar-local face-extra--local-properties nil
  "Buffer-local hash table: (face . property) → value.

Nil until first use; created lazily by `face-extra-add-relative'.
A value of 0 means \"explicitly suppressed\" — stops inheritance search.")

(defvar-local face-extra--pass3-pending nil
  "Cons `(beg . end)' of the region pass-2 processed in the current
jit-lock cycle, set by `face-extra--dispatch' and consumed by
`face-extra--dispatch-pass3'.

`font-lock-fontify-keywords-region' (where pass-2 runs via :after
advice) receives font-lock's extended region — for multiline constructs
like org-quote blocks this covers the full block.  The jit-lock
registered function (where pass-3 runs) receives only the original
smaller jit-lock chunk.  This variable bridges that gap so pass-3
always covers at least the region pass-2 processed.  Multiple calls
to `face-extra--dispatch' within one jit-lock cycle accumulate the
union of all sub-regions.")

(defvar-local face-extra--pass3-flush-timer nil
  "Buffer-local idle timer that runs a deferred full pass-3 flush.
Set by `face-extra--dispatch-pass3' when it detects active typing and
defers the full pending region to idle time.  Cancelled and rescheduled
on each keystroke so only one flush fires per typing burst.")

(defvar-local face-extra--pass3-flush-beg nil
  "Buffer position BEG for the pending pass-3 flush, or nil.")

(defvar-local face-extra--pass3-flush-end nil
  "Buffer position END for the pending pass-3 flush, or nil.")

(defvar-local face-extra--line-spans-table nil
  "Reusable hash table for the pass-3 visual-line walk.
Allocated once per buffer and cleared between walks to avoid
per-walk allocation that drives GC during active typing.")

(defvar-local face-extra--pass3-force-full nil
  "When non-nil, skip visual-line narrowing in `face-extra--dispatch-pass3'.
Consumed (reset to nil) at the start of the narrowing check so it applies
to exactly one jit-lock cycle.  Set by callers such as
`text-align--pre-change' when overflow is detected and the full
logical-line walk is needed on the very next redisplay cycle.")

(defcustom face-extra-skip-forced-pass3 t
  "When non-nil, run no pass 3 inside the reflow's forced fontification.
`text-align--post-command-reflow' forces jit-lock with
`(window-end win t)' and then walks pass 3 itself, so the narrowed walk
the forced fontification would run is redundant (ARCHITECTURE.org, step
14).  Nil restores it, to compare timings."
  :type 'boolean
  :group 'face-extra)

(defvar face-extra--pass3-skip nil
  "Non-nil while a caller forces fontification and walks pass 3 itself.
Bound by the caller around the forcing call, never set globally.
`face-extra--dispatch-pass3' then runs no walk.  See
`face-extra-skip-forced-pass3'.")

(defvar-local face-extra--pass3-last-flushed-beg nil
  "Buffer position BEG of the most recently completed pass-3 flush region.
Updated by `face-extra--pass3-flush-callback' after dispatch completes.
Used by `face-extra--window-scroll' to suppress re-scheduling when the
new visible region is already covered by the last flush — breaking the
feedback loop where stamping display properties changes line heights,
causing Emacs to fire `window-scroll-functions', scheduling another flush.")

(defvar-local face-extra--pass3-last-flushed-end nil
  "Buffer position END of the most recently completed pass-3 flush region.
See `face-extra--pass3-last-flushed-beg'.")

;;;; Visual-line cache
;;
;; The cache describes ONE visual line — the one `face-extra--pre-command'
;; last saw point on — by two markers (see ARCHITECTURE.org §2.5a):
;;
;;   beg   BOL of the line (`vertical-motion' 0 from point).
;;   next  BOL of the NEXT visual line (position after `vertical-motion' 1).
;;         This is the exclusive end of the line; with word wrap it includes
;;         the break space.  It is NOT the last character and NOT
;;         `line-end-position'.
;;
;; Both markers have insertion type nil, so a character typed AT a boundary
;; ends up after the marker (the first character of the line starting
;; there), and typing inside the line shifts `next' automatically.  The
;; markers are a hint, not an authority: see `face-extra--vline-after-change'
;; and `face-extra-vline-invalidate' for when they are dropped.

(defvar-local face-extra--vline-beg-marker nil
  "Marker at the BOL of the cached visual line, or nil if never allocated.
Detached (points nowhere) when the cache is invalid.  Use
`face-extra-vline-beg' to read it.")

(defvar-local face-extra--vline-next-marker nil
  "Marker at the BOL of the visual line after the cached one.
Detached when the cache is invalid.  Use `face-extra-vline-next-beg'.")

(defvar-local face-extra-vline-debug nil
  "When non-nil, validate every reuse of the visual-line cache.
`face-extra--pre-command' then recomputes the true line with
`vertical-motion' whenever it reuses or chains the cache, compares, logs a
\"face-extra vline MISMATCH\" message on disagreement, increments
`face-extra--vline-mismatches', and uses the true values.  Every check is
counted in `face-extra--vline-checks'.  Costs two
`vertical-motion' calls per keystroke; for diagnosis only.")

(defvar-local face-extra--vline-mismatches 0
  "Number of cache/`vertical-motion' disagreements seen while debugging.
Only counted when `face-extra-vline-debug' is non-nil.")

(defvar-local face-extra--vline-checks 0
  "Number of cache validations performed while `face-extra-vline-debug' is on.
Compare with `face-extra--vline-mismatches': zero checks means the
validator never ran, which is different from zero mismatches.")

(defvar-local face-extra--vline-stats nil
  "Alist (KEY . COUNT) of cache events, kept only while debugging.
Keys: `typing' (pre-command saw a typing command), `hit', `chain', `miss'
(which cache path it took), `refresh-keep' (a reflow re-checked the cache
and it was still right), and `inv:REASON' for every invalidation that
dropped a valid cache, where REASON says who asked (`resize',
`invalidate-cache', `disable', `refresh-moved', `after-change-newline',
`after-change-space-at-boundary', `after-change-delete',
`after-change-multi', or `unspecified').  Reset with
`face-extra-vline-stats-reset'.")

(defun face-extra--vline-count (key)
  "Increment KEY in `face-extra--vline-stats'."
  (let ((cell (assq key face-extra--vline-stats)))
    (if cell
        (setcdr cell (1+ (cdr cell)))
      (push (cons key 1) face-extra--vline-stats))))

(defun face-extra-vline-stats-reset ()
  "Zero the visual-line cache debug counters in the current buffer."
  (interactive)
  (setq face-extra--vline-stats nil
        face-extra--vline-checks 0
        face-extra--vline-mismatches 0))

(defun face-extra-vline-beg ()
  "Return the cached visual-line BOL as an integer, or nil if invalid."
  (and face-extra--vline-beg-marker
       (marker-position face-extra--vline-beg-marker)))

(defun face-extra-vline-next-beg ()
  "Return the cached BOL of the next visual line as an integer, or nil.
This is the exclusive end of the cached line."
  (and face-extra--vline-next-marker
       (marker-position face-extra--vline-next-marker)))

(defvar-local face-extra--vline-chars-tick nil
  "`buffer-chars-modified-tick' as of the last change the cache handled.
Text-property changes (stamping `display', `line-prefix', ...) call
`after-change-functions' with the same arguments as a one-character
replacement but do not advance this tick, so
`face-extra--vline-after-change' uses it to ignore them.")

(defun face-extra--vline-set (beg next)
  "Record BEG and NEXT (integers) as the cached visual line."
  (unless (markerp face-extra--vline-beg-marker)
    (setq face-extra--vline-beg-marker  (make-marker)
          face-extra--vline-next-marker (make-marker)))
  (set-marker face-extra--vline-beg-marker  beg)
  (set-marker face-extra--vline-next-marker next)
  (setq face-extra--vline-chars-tick (buffer-chars-modified-tick)))

(defun face-extra-vline-refresh ()
  "Re-check the cached visual line after something may have changed wrapping.
Cheaper than dropping the cache: one `vertical-motion' from the cached BOL.
If the line after it still begins at the cached next-BOL the cache is kept;
otherwise it is dropped (the next typing command recomputes it).

Known blind spot: if the cached line's only word moved up onto the previous
line, the check can pass although the cached BOL is no longer a BOL.
`face-extra-vline-debug' catches that."
  (let ((vb (face-extra-vline-beg))
        (vn (face-extra-vline-next-beg)))
    (when (and vb vn)
      (let ((nn (save-excursion
                  (goto-char vb)
                  (let ((fontification-functions nil))
                    (vertical-motion 1))
                  (point))))
        (if (= nn vn)
            (when face-extra-vline-debug
              (face-extra--vline-count 'refresh-keep))
          (face-extra-vline-invalidate 'refresh-moved))))))

(defun face-extra-vline-invalidate (&optional reason)
  "Drop the cached visual line in the current buffer.
Call this whenever something that can change line wrapping happens that
the cache cannot see: an overflow or underflow reflow, a window width
change, a font or scale change.  The next typing command recomputes the
line with `vertical-motion'.  Cheap and idempotent.

REASON is a symbol naming the caller; it is only used to attribute the
invalidation in `face-extra--vline-stats' under `face-extra-vline-debug'."
  (when face-extra--vline-beg-marker
    (when (and face-extra-vline-debug
               (marker-position face-extra--vline-beg-marker))
      (face-extra--vline-count
       (intern (format "inv:%s" (or reason 'unspecified)))))
    (set-marker face-extra--vline-beg-marker  nil)
    (set-marker face-extra--vline-next-marker nil)))

(defvar-local face-extra--pass3-geometry-unsettled nil
  "Non-nil while the pass-3 visual-line walk is executing in this buffer.

This is a display-geometry gate, not merely a reentrancy guard.

Pass-3 calls `window-text-pixel-size' to measure line widths for
justification.  That measurement requires settled display geometry —
the same geometry the user sees on screen.  The walk achieves this by
running from an idle-timer callback, after the display engine has
finished a full render cycle.

`vertical-motion' inside the walk asks the display engine to compute
visual-line boundaries, which unsettles geometry for the duration of
each step.  If jit-lock fires during `vertical-motion' and calls
`face-extra--dispatch-pass3' again, any `window-text-pixel-size' call
in that inner invocation would measure against mid-motion geometry and
produce wrong pixel widths — causing visible over- or under-spacing.

When this flag is non-nil, geometry is unsettled: a call to
`face-extra--dispatch-pass3' defers to a flush scheduled for after the
outer walk completes, at which point geometry will be settled again.
When nil, geometry is settled and the walk may proceed.")

;; Typing commands are classified by what the live-justify code can model.
;; `face-extra--typing-command-p' is the union and is the single gate for
;; passes 1–2 narrowing, pass-3 debounce and `:pre-change'/`:post-change'
;; dispatch.
;; `text-align--pre-change' consults the individual lists.  Quoted
;; literals: allocated once at load, never rebuilt per call; do not mutate
;; them destructively (use `add-to-list', which conses a new head).

(defvar face-extra--insert-commands
  '(self-insert-command                   ; first: common case, one `eq'
    org-self-insert-command)              ; Org mode's self-insert wrapper
  "Commands that insert one character at point.
Live justify can predict the width change and ring-walk it.")

(defvar face-extra--delete-backward-commands
  '(delete-backward-char                  ; backspace in most modes
    backward-delete-char-untabify         ; backspace with tab expansion
    org-delete-backward-char              ; backspace in Org mode
    evil-delete-backward-char-and-join    ; Evil normal/insert backspace
    evil-org-delete-backward-char)
  "Commands that delete the single character BEFORE point.
Live justify measures the character at `(1- (point))'.")

(defvar face-extra--delete-forward-commands
  '(delete-forward-char                   ; C-d / forward delete
    delete-char                           ; forward delete variant
    org-delete-char                       ; Org's forward delete
    evil-delete-char                      ; Evil `x'
    evil-org-delete-char)
  "Commands that delete the single character AT point.
Live justify measures the character at `(point)'.")

(defvar face-extra--edit-commands
  '(evil-org-delete
    evil-change
    evil-replace)
  "Editing commands that change text in ways the single-character paths
cannot model (operators over ranges, replacement).  They count as typing
for passes 1–2 narrowing, the pass-3 debounce and visual-line caching, but
live justify takes no per-keystroke action for them; the debounced flush
re-stamps afterwards.  Move a command to one of the lists above only if it
really inserts or deletes exactly one character at the stated position.")

(defvar face-extra--typing-commands
  '(org-self-insert-command               ; every key typed in Org buffers
    self-insert-command                   ; non-Org fallback
    org-delete-backward-char              ; backspace in Org buffers
    evil-delete-backward-char-and-join    ; Evil insert-state backspace
    delete-backward-char
    evil-delete-char                      ; Evil `x'
    evil-org-delete-char
    org-delete-char                       ; C-d / forward delete in Org
    delete-char
    delete-forward-char
    evil-org-delete-backward-char
    backward-delete-char-untabify
    evil-change
    evil-org-delete
    evil-replace)
  "Union of the four classified command lists, ordered by frequency.
This is the single gate for passes 1–2 narrowing, the pass-3 debounce and
`:pre-change'/`:post-change' dispatch (via `face-extra--typing-command-p'),
so one `memq' short-circuits near the head of the list for common keystrokes
instead of scanning four lists in turn.  Most frequent first: in Org buffers
`self-insert-command' is remapped to `org-self-insert-command' and
`delete-backward-char' to `org-delete-backward-char', so the Org variants
lead and the generic ones are fallbacks.

MUST contain exactly the commands in `face-extra--insert-commands',
`face-extra--delete-backward-commands', `face-extra--delete-forward-commands'
and `face-extra--edit-commands'.  To support another command, add it to the
matching classified list AND to this one (near the front if it is frequent):
  (add-to-list \\='face-extra--delete-forward-commands \\='my-delete-command)
  (add-to-list \\='face-extra--typing-commands \\='my-delete-command)")

(defsubst face-extra--typing-command-p (command)
  "Return non-nil if COMMAND is treated as active typing.
A single `memq' on the frequency-ordered `face-extra--typing-commands'."
  (memq command face-extra--typing-commands))

(defsubst face-extra--current-typing-command-p ()
  "Return non-nil if the command being run, or just finished, is typing.
Redisplay and jit-lock run after a command and before the next key is
read with `this-command' nil and Emacs not yet idle; the command they
belong to is then `last-command'.  The debounce gates of passes 1-3 use
this, not `this-command' alone, so those runs are narrowed like a run
inside the command (ARCHITECTURE.org §2.5a, step 6)."
  (face-extra--typing-command-p (or this-command last-command)))

(defvar face-extra--pass3-flush-delay 0.05
  "Idle delay in seconds before the deferred full-paragraph pass-3 flush runs.
During active typing, pass-3 processes only the visual line at point;
the full paragraph region is deferred until this many seconds of idle
time have elapsed.  Raise this for faster hardware where the flush feels
intrusive; lower it if justification settling on pause feels too slow.")

(defvar-local face-extra--face-cache nil
  "Buffer-local hash table: face-symbol → per-pass sorted apply lists.

Nil until first use; populated lazily by `face-extra--build-cache-entry'
during dispatch.  Each value is a plist:

  (:pass1 [(prop val apply-fn) ...]
   :pass2 [...]
   :pass3 [...])

Cache is invalidated (set to nil) on:
  - New property registered (face-extra-define-property)
  - face-remapping-alist changes (org-sty-apply)
  - face-extra--local-properties changes (face-extra-add-relative/remove)
  - Global symbol property mutation (face-extra-remove for global cookie)")

(defvar face-extra-invalidate-cache-functions nil
  "Abnormal hook run in the current buffer when the per-face cache is cleared.

Each function is called with no arguments, in the current buffer.  Use
this to clear any secondary caches (e.g. natural-space-width tables) that
derive from font metrics and therefore become stale whenever face remapping
changes — typically after `org-sty-apply', font-family change, or
`text-scale-mode'.

Register with `add-hook':
  (add-hook \\='face-extra-invalidate-cache-functions #\\='my-clear-fn)")

(defvar-local face-extra--char-width-cache nil
  "Hash table: ((FACE . CHAR) . DISPLAY) → natural pixel width, or nil.
Owned by `face-extra'; filled by `face-extra-char-pixel-width' and
`face-extra-word-pixel-width' (and, through the alias
`text-align--char-width-cache', by the justify code).  Depends on font
metrics, so it is cleared by `face-extra--invalidate-cache'.  FACE is the
`font-lock-face' or `face' property at the character, DISPLAY its
`display' property (nil for ordinary text).")

(defvar-local face-extra--layout-gen 0
  "Integer that changes whenever line breaks can move without a text change.
Stored line records (see `:intact-end' in `face-extra-define-property')
include it in their content hash, so a record written at an older
generation never counts as intact.  Bumped by `face-extra-bump-layout-gen':
font and scale changes (`face-extra--invalidate-cache') and window width
changes.  ARCHITECTURE.org §2.5a, step 8.")

(defun face-extra-bump-layout-gen ()
  "Invalidate every stored line record in the current buffer.
Call when something other than the text changes where lines wrap: the
window width, the font, the scale, a face's size."
  (setq face-extra--layout-gen (1+ face-extra--layout-gen)))

(defun face-extra-window-text-width (win)
  "Return the pixels of text a line in WIN can hold without wrapping.
This is `window-body-width' (pixelwise) less what the display engine
keeps back at the right edge (Emacs 30.2 `xdisp.c', read, and measured
for the second case in a test frame):
- a window with a right fringe wraps a glyph that ends exactly at the edge
  (`display_line', `move_it_in_display_line_to': \"fits exactly\"), so a
  line must end at least 1 px short: 1 px is left;
- a window with no right fringe reserves the width of the continuation
  glyph `\\' (`init_iterator': `last_visible_x -= continuation_pixel_width'),
  unless its frame has the parameter `no-special-glyphs': one frame column
  is left (the width of `\\' in the frame's default font, approximated by
  `frame-char-width').
A text terminal frame gets the plain body width.  A line stamped to
exactly `window-body-width' used to be wrapped by `vertical-motion' one
word early (the \"one-word overflow\")."
  (let ((w (window-body-width win t))
        (f (and (window-live-p win) (window-frame win))))
    (cond
     ((not (and f (display-graphic-p f))) w)
     ((> (nth 1 (window-fringes win)) 0) (1- w))
     ((frame-parameter f 'no-special-glyphs) w)
     (t (- w (frame-char-width f))))))

(defun face-extra--invalidate-cache ()
  "Clear the per-face cache for the current buffer.
Also runs `face-extra-invalidate-cache-functions' so secondary caches
that depend on font metrics (e.g. space-width tables) are cleared too.
Also drops the visual-line cache and the character-width cache: font and
scale changes alter wrapping and glyph widths, and the stored line records
\(`face-extra-bump-layout-gen')."
  (face-extra-bump-layout-gen)
  (setq face-extra--face-cache nil
        face-extra--char-width-cache nil)
  (face-extra-vline-invalidate 'invalidate-cache)
  (run-hooks 'face-extra-invalidate-cache-functions))

;;;; Character and word widths (exact; see ARCHITECTURE.org §2.5a, step 3a)

(defun face-extra--char-cache ()
  "Return the character-width table for the current buffer, creating it."
  (or face-extra--char-width-cache
      (setq face-extra--char-width-cache
            (make-hash-table :test #'equal))))

(defun face-extra--char-key (pos)
  "Return the width-cache key for the character at POS."
  (cons (cons (or (get-text-property pos 'font-lock-face)
                  (get-text-property pos 'face))
              (char-after pos))
        (get-text-property pos 'display)))

(defun face-extra--key-unreliable-p (pos)
  "Non-nil if the cache key at POS cannot yet name the face POS renders in.
That is the case, in a buffer fontified by jit-lock, for text that is
not fontified and has no `face' or `font-lock-face' at all: it gets its
face when fontified, and a measurement would trigger that fontification
\(running pass-3 walks from inside ours) and be cached under a key with no
face.  Text typed into a styled run is also not yet fontified (jit-lock
marks every change) but inherits its neighbour's face, so it is reliable."
  (and (bound-and-true-p jit-lock-mode)
       (not (get-text-property pos 'fontified))
       (not (get-text-property pos 'font-lock-face))
       (not (get-text-property pos 'face))))

(defun face-extra-char-pixel-width (pos &optional window)
  "Return the natural pixel width of the character at POS, or nil.
Looks in the character-width cache; on a miss measures the single
character with `window-text-pixel-size' in WINDOW (default: a window
showing the current buffer) and caches the result.  Returns nil, without
measuring or caching, for an invisible character, at the end of the buffer,
when no window is available, or for text that has not been fontified and
has no face yet (see `face-extra--key-unreliable-p').

A character that starts a visual line usually carries `line-prefix' or
`wrap-prefix', and `window-text-pixel-size' counts that prefix in the
width (measured live: 44 px at a wrapped line start against 8 px for the
same character mid-line).  The measurement therefore strips both
properties from POS for its duration and restores them, silently, so the
cached width is the character's own."
  (let ((ch (char-after pos)))
    (when (and ch (not (get-text-property pos 'invisible))
               (not (face-extra--key-unreliable-p pos)))
      (let ((cache (face-extra--char-cache))
            (key   (face-extra--char-key pos)))
        (or (gethash key cache)
            (let ((win (or window (get-buffer-window (current-buffer)))))
              (when win
                (let ((w (face-extra--measure-char-bare pos win)))
                  (puthash key w cache)
                  w))))))))

(defun face-extra--measure-char-bare (pos win)
  "Return the pixel width of the character at POS in WIN, without any prefix.
Temporarily removes `line-prefix' and `wrap-prefix' at POS (see
`face-extra-char-pixel-width') and puts them back before returning."
  (let ((lp (get-text-property pos 'line-prefix))
        (wp (get-text-property pos 'wrap-prefix)))
    (if (not (or lp wp))
        (car (window-text-pixel-size
              win pos (1+ pos) (* 2 (window-body-width win t))))
      (with-silent-modifications
        (remove-text-properties pos (1+ pos)
                                '(line-prefix nil wrap-prefix nil))
        (unwind-protect
            (car (window-text-pixel-size
                  win pos (1+ pos) (* 2 (window-body-width win t))))
          (when lp (put-text-property pos (1+ pos) 'line-prefix lp))
          (when wp (put-text-property pos (1+ pos) 'wrap-prefix wp)))))))

(defun face-extra--word-cache-sum (beg end)
  "Sum cached widths of the visible characters in [BEG, END).
Return (SUM . COMPLETE).  COMPLETE is nil when any visible character is
missing from the cache, in which case SUM is a partial sum that MUST NOT
be used as a width.  Return nil when the range has no visible character.
Never measures."
  (let ((cache (face-extra--char-cache))
        (sum 0) (any nil) (complete t) (pos beg))
    (while (< pos end)
      (unless (get-text-property pos 'invisible)
        (setq any t)
        (let ((w (gethash (face-extra--char-key pos) cache)))
          (if w (setq sum (+ sum w)) (setq complete nil))))
      (setq pos (1+ pos)))
    (and any (cons sum complete))))

(defun face-extra-word-pixel-width (beg end &optional window)
  "Return the natural pixel width of the text in [BEG, END), or nil.
The width is the sum of the per-character widths from
`face-extra-char-pixel-width': a cached character costs a lookup, a missing
one is measured on its own and cached, so the cache warms as words are
asked about.  The sum ignores kerning between characters.

Returns nil, never a partial sum, when the range is empty or fully
invisible, or when any visible character cannot be measured (no window).
The range may start at a visual line start: the line prefix is not counted
\(see `face-extra-char-pixel-width')."
  (when (< beg end)
    (let ((win (or window (get-buffer-window (current-buffer))))
          (sum 0) (any nil) (ok t) (pos beg))
      (while (and ok (< pos end))
        (unless (get-text-property pos 'invisible)
          (let ((w (face-extra-char-pixel-width pos win)))
            (if w
                (setq sum (+ sum w) any t)
              (setq ok nil))))
        (setq pos (1+ pos)))
      (and ok any sum))))

;;;; Reservations (ARCHITECTURE.org §2.5a, step 4)

(defun face-extra-space-unit-px (&optional frame)
  "Return the pixel width of one `:width' unit of a `space' display spec.
An integer N in `(space :width N)' (or in a `line-prefix' space) renders
N times this value.  Measured (ARCHITECTURE.org, \"Step 4 specifics\"): it
is the frame's column width, `frame-char-width' of FRAME (default: the
selected frame), whatever the face at the position and the text scale.
This is the single place to change if margins ever follow either."
  (frame-char-width frame))

(defun face-extra--face-symbols-at (pos)
  "Return the face symbols at POS (`font-lock-face', else `face'), or nil."
  (let ((f (or (get-text-property pos 'font-lock-face)
               (get-text-property pos 'face))))
    (cond ((null f) nil)
          ((symbolp f) (list f))
          ((listp f) (cl-remove-if-not #'symbolp f)))))

(defun face-extra-line-reserve (pos kind)
  "Return (LEFT-PX . RIGHT-PX): horizontal space reserved on a line at POS.
POS is the line's first character and KIND is `first' or `continuation'.
Sums, in pixels, the `:reserve' declarations of every registered property
whose `:mode' is on in this buffer.  For each property the callback is
tried on each face at POS in turn and the first non-nil answer counts, so
a multi-face position such as (org-link-id org-quote) finds the value on
the face that has one.  Both numbers are integers, 0 when nothing is
reserved."
  (let ((faces (face-extra--face-symbols-at pos))
        (left 0) (right 0))
    (when faces
      (maphash
       (lambda (_key entry)
         (let ((fn   (plist-get entry :reserve))
               (mode (plist-get entry :mode)))
           (when (and fn mode (boundp mode) (symbol-value mode))
             (let ((r (cl-some (lambda (fa) (funcall fn fa kind)) faces)))
               (when r
                 (setq left  (+ left  (or (car r) 0))
                       right (+ right (or (cdr r) 0))))))))
       face-extra--registry))
    (let ((unit (face-extra-space-unit-px)))
      (cons (round (* unit left)) (round (* unit right))))))

(defun face-extra--invalidate-all-caches ()
  "Clear the per-face cache in every live buffer."
  (dolist (buf (buffer-list))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (setq face-extra--face-cache nil)))))

(defun face-extra--invalidate-face (face)
  "Remove the cache entry for FACE in the current buffer, if any."
  (when face-extra--face-cache
    (remhash face face-extra--face-cache)))


;;;; ================================================================
;;;; Section 3 — Public install API
;;;; ================================================================

;; Cookie format:
;;   Global:       (global FACE PROPERTY OLD-VALUE)
;;   Buffer-local: (local  FACE PROPERTY BUFFER)
;;
;; Using the buffer reference in the local cookie lets `face-extra-remove'
;; operate correctly even when called from a different buffer context.

;;;###autoload
(defun face-extra-add (face property value)
  "Set synthetic PROPERTY on FACE to VALUE globally (all buffers).

Stores VALUE via `(put FACE PROPERTY VALUE)' so it is visible to
`face-extra--resolve-property' in every buffer.

Returns an opaque cookie.  Pass it to `face-extra-remove' to restore
the previous value precisely (including nil if the property was unset).

Use this for library-level defaults that should apply everywhere.
For per-document styling, use `face-extra-add-relative' instead."
  (let ((old (get face property)))
    (put face property value)
    ;; Invalidate the per-face entry in every buffer so the new global
    ;; value is picked up on the next dispatch cycle.
    (dolist (buf (buffer-list))
      (when (buffer-live-p buf)
        (with-current-buffer buf
          (face-extra--invalidate-face face))))
    (list 'global face property old)))

;;;###autoload
(defun face-extra-add-relative (face property value)
  "Set synthetic PROPERTY on FACE to VALUE in the current buffer only.

Writes into `face-extra--local-properties' (a buffer-local hash table),
leaving the global symbol property on FACE untouched.

Returns an opaque cookie.  Pass it to `face-extra-remove' to undo the
buffer-local assignment and restore the previous local value (if any).

Use this for per-document styling (the usual case in org-sty and
variable-spacing).  Global library-level defaults should use
`face-extra-add' instead."
  (unless face-extra--local-properties
    (setq face-extra--local-properties (make-hash-table :test #'equal)))
  (let* ((key      (cons face property))
         (old      (gethash key face-extra--local-properties :face-extra-unset))
         (old-real (if (eq old :face-extra-unset) :face-extra-unset old))
         (buf      (current-buffer)))
    (puthash key value face-extra--local-properties)
    ;; Invalidate the whole cache, not just the entry for FACE.  Any face
    ;; that inherits from FACE through face-remapping-alist or face :inherit
    ;; may have cached a stale value resolved before this change was made.
    ;; Single-face invalidation (`face-extra--invalidate-face') is
    ;; insufficient when the changed face is a base like `body' whose
    ;; properties propagate transitively to dozens of inheriting faces (e.g.
    ;; `org-list-dt', all `org-level-*', etc.).  A full wipe is safe because
    ;; the cache is rebuilt lazily on next access.
    (face-extra--invalidate-cache)
    (list 'local face property old-real buf)))

;;;###autoload
(defun face-extra-remove (cookie)
  "Undo the property installation described by COOKIE.

COOKIE must be a value previously returned by `face-extra-add' or
`face-extra-add-relative'.  The function restores the prior value
(including removing the entry entirely if the property was previously
unset)."
  (pcase (car cookie)
    ('global
     (let ((face     (nth 1 cookie))
           (property (nth 2 cookie))
           (old      (nth 3 cookie)))
       (if (null old)
           (setplist face (cl-loop for (k v) on (symbol-plist face) by #'cddr
                                   unless (eq k property)
                                   append (list k v)))
         (put face property old))
       ;; Invalidate the whole cache in every buffer — removing a global
       ;; property may affect all faces that inherited it transitively.
       (dolist (buf (buffer-list))
         (when (buffer-live-p buf)
           (with-current-buffer buf
             (face-extra--invalidate-cache))))))
    ('local
     (let ((face     (nth 1 cookie))
           (property (nth 2 cookie))
           (old      (nth 3 cookie))
           (buf      (nth 4 cookie)))
       (when (buffer-live-p buf)
         (with-current-buffer buf
           (let ((key (cons face property)))
             (if (eq old :face-extra-unset)
                 (remhash key face-extra--local-properties)
               (puthash key old face-extra--local-properties)))
           ;; Full cache wipe for the same reason as face-extra-add-relative:
           ;; inherited faces cached before this removal are now stale.
           (face-extra--invalidate-cache)))))
    (_
     (error "face-extra-remove: unrecognised cookie format: %S" cookie))))


;;;; ================================================================
;;;; Section 4 — Pass-0 registration is handled via
;;;;              face-extra-define-property :pass 0 in Section 1.
;;;;              Body-face machinery (body face, backends, remaps,
;;;;              body-face-mode) has moved to body-face.el.
;;;; ================================================================


(defgroup face-extra nil
  "Generic synthetic face properties and dispatch infrastructure."
  :group 'faces)

;;;; ================================================================
;;;; Section 5 — Per-face cache resolver and dispatch
;;;; ================================================================


;;;; ================================================================

;;;; ------ Cache resolver ------

(defun face-extra--resolve-property (face property)
  "Resolve the effective value of synthetic PROPERTY for FACE.

Resolution order:
  1. Buffer-local `face-extra--local-properties' table.
  2. Global symbol property via `(get face property)'.
  3. `:inherit' entries in `face-remapping-alist' for FACE (buffer-local
     remap chain; each entry's :inherit attr is followed recursively).
  4. Global face `:inherit' attribute(s).

A value of 0 at any level means \"explicitly suppressed\" and stops
the search immediately, returning nil.  Returns nil if the property is
not found at any level.

Cycle guard: the VISITED argument (an eq-hash-set) prevents
infinite loops in inheritance graphs that contain cycles."
  (face-extra--resolve-property-1 face property (make-hash-table :test #'eq)))

(defun face-extra--resolve-property-1 (face property visited)
  "Inner recursive resolver for `face-extra--resolve-property'.
VISITED is a hash table of already-examined face symbols."
  (when (gethash face visited)
    (cl-return-from face-extra--resolve-property-1 nil))
  (puthash face t visited)
  (cl-block face-extra--resolve-property-1
    ;; Level 1: buffer-local table.
    (when face-extra--local-properties
      (let* ((key (cons face property))
             (local-val (gethash key face-extra--local-properties
                                 :face-extra-unset)))
        (unless (eq local-val :face-extra-unset)
          (cl-return-from face-extra--resolve-property-1
            (and (not (eql local-val 0)) local-val)))))
    ;; Level 2: global symbol property.
    (let ((global-val (get face property)))
      (when global-val
        (cl-return-from face-extra--resolve-property-1
          (and (not (eql global-val 0)) global-val))))
    ;; Level 3: face-remapping-alist :inherit chain (buffer-local remaps).
    ;; Each element of face-remapping-alist for FACE is either a full spec
    ;; plist or a face symbol.  We look for :inherit entries among them.
    (let ((remap-entries (cdr (assq face face-remapping-alist))))
      (dolist (spec remap-entries)
        (let ((inherits
               (cond
                ((symbolp spec)
                 ;; A bare face symbol in the remap list — treat as :inherit.
                 (list spec))
                ((and (consp spec) (keywordp (car spec)))
                 ;; A plist: extract the :inherit value.
                 (let ((inh (plist-get spec :inherit)))
                   (when inh
                     (if (symbolp inh) (list inh) inh))))
                (t nil))))
          (dolist (iface (cl-remove-if-not #'symbolp inherits))
            (let ((val (face-extra--resolve-property-1 iface property visited)))
              (when val
                (cl-return-from face-extra--resolve-property-1 val)))))))
    ;; Level 4: global face :inherit attribute.
    ;; Guard with facep: in batch mode or early init, unknown faces would
    ;; signal "Invalid face" from face-attribute.
    (let ((global-inherit (and (facep face) (face-attribute face :inherit t))))
      (when (and global-inherit (not (eq global-inherit 'unspecified)))
        (let ((ifaces (if (symbolp global-inherit)
                          (list global-inherit)
                        (cl-remove-if-not #'symbolp global-inherit))))
          (dolist (iface ifaces)
            (let ((val (face-extra--resolve-property-1 iface property visited)))
              (when val
                (cl-return-from face-extra--resolve-property-1 val)))))))
    nil))

(defun face-extra--build-cache-entry (face)
  "Build and cache the pass-dispatch entry for FACE in the current buffer.

Iterates all registered properties, resolves each via
`face-extra--resolve-property', and accumulates per-pass lists of
  (property value apply-fn)
triples, pre-sorted according to `face-extra--pass-order'.

Returns the entry plist, which is also stored in `face-extra--face-cache'."
  (unless face-extra--face-cache
    (setq face-extra--face-cache (make-hash-table :test #'eq)))
  (let ((pass1 nil) (pass2 nil) (pass3 nil))
    ;; Iterate in pass-order to get pre-sorted lists directly.
    (dolist (pass-num '(1 2 3))
      (dolist (prop (gethash pass-num face-extra--pass-order))
        (let ((val (face-extra--resolve-property face prop)))
          (when val
            (let* ((entry    (gethash (cons prop pass-num) face-extra--registry))
                   (apply-fn (plist-get entry :apply))
                   (triple   (list prop val apply-fn)))
              (pcase pass-num
                (1 (push triple pass1))
                (2 (push triple pass2))
                (3 (push triple pass3))))))))
    (let ((cache-entry (list :pass1 (nreverse pass1)
                             :pass2 (nreverse pass2)
                             :pass3 (nreverse pass3))))
      (puthash face cache-entry face-extra--face-cache)
      cache-entry)))

(defun face-extra--get-cache-entry (face)
  "Return the cached dispatch entry for FACE, building it if absent."
  (or (and face-extra--face-cache
           (gethash face face-extra--face-cache))
      (face-extra--build-cache-entry face)))

;;;; ------ Pass-3 batch dispatch ------

(defun face-extra--run-pass3 (spans-table)
  "Run all registered pass-3 properties using SPANS-TABLE.

Called exclusively by `face-extra--dispatch-pass3' after its linewise
visual-line walk has built the per-property span table.  Passes 1 and 2
use the inline walk in `face-extra--dispatch' instead.

For each pass-3 property in topological order, calls its :apply function
with the full list of (beg end value) triples.  Properties absent from
SPANS-TABLE are skipped with zero overhead."
  (dolist (prop (gethash 3 face-extra--pass-order))
    (let* ((spans (gethash prop spans-table))
           (entry (and spans (gethash (cons prop 3) face-extra--registry)))
           (mode  (and entry (plist-get entry :mode))))
      (when (and mode (symbol-value mode))
        (funcall (plist-get entry :apply) (nreverse spans))))))

;;;; ------ Dispatch ------



(defun face-extra--dispatch (beg end &optional _loudly)
  "After-fontify dispatch: add body face to bare text; run pass-1/2 properties.

Advises `font-lock-fontify-keywords-region' with :after.  Active while
`face-extra-mode' is on (i.e. while the registry is non-empty).

Steps:
  1. Call every registered pass-0 :apply function with (beg end).
  2. Walk BEG..END by face-change boundaries.  At each span, for each
     pass-1 then pass-2 property (in topological order), resolve the
     effective value from the face at that position and call the
     property's :apply function directly with (beg end value).
     Properties whose mode is inactive, or for which no face in the
     span carries a value, are skipped with minimal overhead.
  3. Pass-3 is deferred to `face-extra--dispatch-pass3' (jit-lock
     registered), which runs after the display engine has settled so
     `vertical-motion' and `window-text-pixel-size' are safe."
  ;; Run pass-0 and passes 1-2 when dispatch is active (face-extra-mode is on
  ;; iff the registry is non-empty, i.e. some mode has defined properties).
  (when face-extra-mode
    ;; Pass 0: add face to bare text — call every registered pass-0 :apply
    ;; function with (beg end), guarded by the property's :mode so it only
    ;; runs in buffers where the owning mode is active.
    (maphash (lambda (key entry)
               (let ((mode (plist-get entry :mode)))
                 (when (and (consp key) (= (cdr key) 0)
                            mode (symbol-value mode))
                   (funcall (plist-get entry :apply) beg end))))
             face-extra--registry)
      ;; Always accumulate the FULL region for pass-3 before any narrowing,
      ;; so the pass-3 flush covers everything font-lock dirtied.
      (setq face-extra--pass3-pending
            (if face-extra--pass3-pending
                (cons (min beg (car face-extra--pass3-pending))
                      (max end (cdr face-extra--pass3-pending)))
              (cons beg end)))
      ;; Passes 1–2: inline walk — no intermediate span collection.
      ;; At each face-boundary position all pass-1 properties fire first (in
      ;; topological order), then all pass-2 properties.  Each property's
      ;; :apply is called directly with (pos span-end value); no hash table or
      ;; span list is allocated.
      ;;
      ;; Pass 3 runs separately via jit-lock-register
      ;; (face-extra--dispatch-pass3) after the display engine has settled,
      ;; so vertical-motion and window-text-pixel-size are safe there.
      ;;
      ;; The logical-line narrowing below is a performance heuristic for
      ;; soft-wrapped workflows, where a paragraph is a single logical line
      ;; and font-lock's whole-line extension makes the region the full
      ;; paragraph on every keystroke.  It is redundant once the
      ;; stored-value / skip-if-equal mechanism is implemented (which will
      ;; naturally skip unchanged spans) and should be removed then.
      (let ((passes-beg beg)
            (passes-end end))
        (when (and (null (current-idle-time))
                   (face-extra--current-typing-command-p))
          ;; The edited line from the line context, not `(point)' (which
          ;; is the chunk start inside jit-lock; step 7).  nil: the edit
          ;; is not in this chunk, so skip it.
          (let ((pt (face-extra--typing-edit-pos beg end)))
            (if pt
                (save-excursion
                  (goto-char pt)
                  (setq passes-beg (line-beginning-position)
                        passes-end (line-end-position)))
              (setq passes-beg passes-end))))
        (unless (= passes-beg passes-end)
          ;; Walk by face-change boundaries and dispatch each property
          ;; inline.  Suppressor-wins: if any face at a position has an
          ;; explicit local 0-value for a property, that property is
          ;; skipped for all faces at that position.
          (let ((pos passes-beg)
                ;; Next `font-lock-face' change, searched again only when
                ;; POS reaches it: Org seldom sets that property, so a
                ;; search from every `face' run scans the rest of the
                ;; range each time (quadratic in the run count).  The
                ;; :apply functions do not touch `font-lock-face'.
                (fl-end nil))
            (while (< pos passes-end)
              (let* ((next-face    (next-single-property-change
                                    pos 'face nil passes-end))
                     (span-end     (progn
                                     (unless (and fl-end (< pos fl-end))
                                       (setq fl-end
                                             (or (next-single-property-change
                                                  pos 'font-lock-face nil
                                                  passes-end)
                                                 passes-end)))
                                     (min (or next-face passes-end) fl-end)))
                     (f            (or (get-text-property pos 'font-lock-face)
                                       (get-text-property pos 'face)))
                     (faces        (cond
                                    ((null f)      nil)
                                    ((symbolp f)   (list f))
                                    ((and (consp f) (keywordp (car f))) nil)
                                    ((listp f)     (cl-remove-if-not #'symbolp f))
                                    (t             nil))))
                (when faces
                  (let ((suppressed
                         (when face-extra--local-properties
                           (let (supp)
                             (dolist (face faces)
                               (maphash
                                (lambda (key val)
                                  (when (and (eq (car key) face) (eql val 0))
                                    (cl-pushnew (cdr key) supp)))
                                face-extra--local-properties))
                             supp))))
                    (dolist (pass-num '(1 2))
                      (dolist (prop (gethash pass-num face-extra--pass-order))
                        (unless (memq prop suppressed)
                          (let ((reg-entry (gethash (cons prop pass-num)
                                                    face-extra--registry)))
                            (when reg-entry
                              (let ((mode (plist-get reg-entry :mode)))
                                (when (and mode (symbol-value mode))
                                  (let* ((pass-key (if (= pass-num 1)
                                                       :pass1 :pass2))
                                         (val
                                          (cl-some
                                           (lambda (face)
                                             (nth 1 (cl-find
                                                     prop
                                                     (plist-get
                                                      (face-extra--get-cache-entry
                                                       face)
                                                      pass-key)
                                                     :key #'car)))
                                           faces)))
                                    (when val
                                      (funcall (plist-get reg-entry :apply)
                                               pos span-end val))))))))))))
              (setq pos span-end))))))))

;;;; ------ Advice wiring ------

(defun face-extra--after-ensure (&rest _)
  "Run pass-3 on the visible window after `font-lock-ensure'.

`font-lock-update' calls `font-lock-ensure' which drives
`font-lock-fontify-region' directly, bypassing jit-lock entirely.
Pass-2 runs (via the :after advice on `font-lock-fontify-keywords-region')
but `jit-lock-register' functions never fire, so pass-3 is skipped.

This advice closes that gap: after `font-lock-ensure' finishes (outside
jit-lock, so `vertical-motion' is safe), pass-3 is run on the currently
visible window region.  Off-screen content is corrected lazily when the
user scrolls and jit-lock processes it normally."
  (when (and face-extra-mode
             (gethash 3 face-extra--pass-order))
    (let ((win (get-buffer-window (current-buffer) t)))
      (when win
        (face-extra--schedule-pass3-flush
         (current-buffer)
         (window-start win)
         (window-end win t))))))

(defun face-extra--window-scroll (win _new-start)
  "Schedule a pass-3 flush when window WIN scrolls.
Added to `window-scroll-functions' so that unjustified-but-fontified
content (paragraphs with no citations that jit-lock never re-dirtied)
gets stamped when scrolled into view."
  (let ((buf (window-buffer win)))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (when (and face-extra-mode
                   (gethash 3 face-extra--pass-order))
          (let ((wstart (window-start win))
                (wend   (window-end win t)))
            ;; Only schedule if the new visible region is not already covered
            ;; by the last completed flush.  Display-property stamping changes
            ;; line heights, causing Emacs to fire `window-scroll-functions'
            ;; even when the user hasn't scrolled; without this guard that
            ;; produces a flush → scroll-event → flush → … feedback loop.
            ;; 20-char slack absorbs `window-end' jitter (~a word) from line
            ;; height changes near the bottom of the screen.
            (unless (and face-extra--pass3-last-flushed-beg
                         face-extra--pass3-last-flushed-end
                         (>= wstart face-extra--pass3-last-flushed-beg)
                         (<= wend   (+ face-extra--pass3-last-flushed-end 20)))
              (face-extra--schedule-pass3-flush buf wstart wend))))))))

(defun face-extra--enable-dispatch ()
  "Register pass-3 jit-lock dispatch in the current buffer.
Called by `face-extra-mode' enable body.  Also registers advice and
global hooks if not already installed (idempotent — `advice-add' and
`add-hook' are both idempotent).

The global dispatch advice (`face-extra--dispatch') is installed at load
time, so this function only needs to handle the per-buffer pass-3
registration."
  (when (gethash 3 face-extra--pass-order)
    (face-extra--enable-dispatch-pass3)))

(defun face-extra--disable-dispatch ()
  "Unregister pass-3 jit-lock dispatch from the current buffer.
Called by `face-extra-mode' disable body.  Global advice and hooks
installed at load time are intentionally left in place — removing them
here would break any other buffer that still has `face-extra-mode'
active."
  (face-extra--disable-dispatch-pass3))

;;;; ------ Pass-3 jit-lock dispatch ------

(defun face-extra--expand-to-lines (beg end)
  "Expand BEG..END to logical-line boundaries within already-fontified text.

Extends BEG backward to `line-beginning-position' and END forward to
`line-end-position', but only if the gap region is entirely fontified.
Drops partial lines at unfontified boundaries — they will be processed
when their own jit-lock chunk fires.

Returns a (BEG . END) cons, or nil if the region is empty after clipping."
  (let* ((lbeg (save-excursion (goto-char beg) (line-beginning-position)))
         (lend (save-excursion (goto-char end) (line-end-position))))
    ;; Extend backward only if [lbeg, beg) is entirely fontified.
    (when (and (< lbeg beg)
               (not (text-property-any lbeg beg 'fontified nil)))
      (setq beg lbeg))
    ;; Extend forward only if [end, lend) is entirely fontified.
    (when (and (> lend end)
               (not (text-property-any end lend 'fontified nil)))
      (setq end lend))
    (when (< beg end)
      (cons beg end))))

;;;; ------ Line records: hop instead of lay out (step 8) ------
;;
;; `vertical-motion' from a visual line start lays out the logical line
;; from its beginning (measured: a 17-line paragraph walks in ~120 ms in the
;; thesis buffer, one layout of a line costing ~0.75 ms), so a walk costs
;; about N^2/2 layouts.  A line whose stored record is intact needs none:
;; for a line that begins at a known position its end follows from its text,
;; the width and the faces.  ARCHITECTURE.org §2.5a, "Step 8 specifics".

(defcustom face-extra-chain-enabled t
  "When non-nil, the pass-3 walk may hop over intact stored line records.
Nil makes every line cost one `vertical-motion', as before step 8: use it
to compare performance, or if a hop is suspected of leaving a stale line."
  :type 'boolean
  :group 'face-extra)
(make-variable-buffer-local 'face-extra-chain-enabled)

(defvar-local face-extra-chain-debug nil
  "When non-nil, check every hop over a stored line record.
`face-extra--line-end-from' then also lays the line out with
`vertical-motion', compares, counts the check in `face-extra--chain-checks',
logs a \"face-extra chain MISMATCH\" message and counts
`face-extra--chain-mismatches' on disagreement, and uses the true end.
Costs the layout the hop saves; for diagnosis only.")

(defvar-local face-extra--chain-hops 0
  "Number of lines whose end came from a stored record (no layout).
Counted in debug mode too, where each is also a check.")

(defvar-local face-extra--chain-layouts 0
  "Number of lines whose end came from `vertical-motion' in a pass-3 walk.")

(defvar-local face-extra--chain-crossings 0
  "Number of lines laid out again because they crossed the end of the range.
A visual line that starts inside the range a pass-3 walk cleared and ends
after it; see `face-extra--settle-crossing-line'.")

(defcustom face-extra-cur-col-motion t
  "When non-nil, lay out from a known visual line start with CUR-COL 0.
`vertical-motion' from the middle of a logical line scans from the logical
line start to point twice; given a CUR-COL argument it scans once.  The
pass-3 walk and the typing narrowing know where their visual lines start,
so they pass 0 (see `face-extra--vm1').  Nil makes every call the plain
`(vertical-motion 1)': use it to compare timings, or if
`face-extra--curcol-mismatches' is ever not zero.  ARCHITECTURE.org §2.5a,
step 12."
  :type 'boolean
  :group 'face-extra)
(make-variable-buffer-local 'face-extra-cur-col-motion)

(defvar-local face-extra--curcol-checks 0
  "Calls of `face-extra--vm1' also made the plain way and compared.")

(defvar-local face-extra--curcol-mismatches 0
  "Checked calls of `face-extra--vm1' whose two ends disagreed.")

(defvar-local face-extra--curcol-sample-tick 0
  "Calls of `face-extra--vm1' seen since the counters were reset.")

(defvar-local face-extra--chain-checks 0
  "Hops validated against `vertical-motion' while `face-extra-chain-debug'.")

(defvar-local face-extra--chain-mismatches 0
  "Hops that disagreed with `vertical-motion' while `face-extra-chain-debug'.")

(defvar-local face-extra--chain-sample-tick 0
  "Hops seen since the counters were reset, for `face-extra-chain-sample'.")

;; Typing narrowing from the visual-line cache (step 9; see below).

(defvar-local face-extra--narrow-hits 0
  "Number of typing narrowings answered by the visual-line cache.")

(defvar-local face-extra--narrow-misses 0
  "Number of typing narrowings that fell back to `vertical-motion'.")

(defvar-local face-extra--narrow-checks 0
  "Cache narrowings validated against `vertical-motion'.")

(defvar-local face-extra--narrow-mismatches 0
  "Validated cache narrowings that disagreed with `vertical-motion'.")

(defvar-local face-extra--narrow-end-mismatches 0
  "Validated cache narrowings whose cached END was not the layout's.
Counted only when the start agreed.  The end is not used (see
`face-extra--narrow-line'); this says how often it could have been.")

(defvar-local face-extra--narrow-sample-tick 0
  "Cache narrowings seen since the counters were reset, for the sampling.")

(defvar-local face-extra--last-wrap nil
  "Wrap event of the last typing command, as its handlers received it.
One of `overflow', `underflow', `backflow' or nil.  For the logs.")

(defvar face-extra--line-ctx)           ; defined with the line context

(defun face-extra-chain-stats-reset ()
  "Zero the line-record and typing-narrowing counters in this buffer."
  (interactive)
  (setq face-extra--chain-hops 0
        face-extra--chain-layouts 0
        face-extra--chain-crossings 0
        face-extra--curcol-checks 0
        face-extra--curcol-mismatches 0
        face-extra--curcol-sample-tick 0
        face-extra--chain-checks 0
        face-extra--chain-mismatches 0
        face-extra--chain-sample-tick 0
        face-extra--narrow-hits 0
        face-extra--narrow-misses 0
        face-extra--narrow-checks 0
        face-extra--narrow-mismatches 0
        face-extra--narrow-end-mismatches 0
        face-extra--narrow-sample-tick 0))

;; Sampled validation (cheap enough to leave on): every Nth hop is also laid
;; out and compared, so the layout cost is about 1/N of the debug mode's.

(defcustom face-extra-chain-sample nil
  "When a positive integer N, validate every Nth hop against the layout.
A validated hop is also laid out with `vertical-motion' and compared; the
layout wins, a disagreement is counted in `face-extra--chain-mismatches',
messaged and, if `face-extra-chain-log-file' is set, logged there with
its context.  Costs about 1/N of `face-extra-chain-debug'.  Nil: off."
  :type '(choice (const :tag "Off" nil) (integer :tag "Every Nth hop"))
  :group 'face-extra)
(make-variable-buffer-local 'face-extra-chain-sample)

(defcustom face-extra-chain-log-file nil
  "File to which sampled and debug checks append their results, or nil.
Mismatches are logged with context as they happen; a summary of the
counters is appended about once a minute while checks run.  Each line
starts with a time stamp and the buffer name."
  :type '(choice (const nil) file)
  :group 'face-extra)

(defvar-local face-extra--chain-summary-time nil
  "Time (`float-time') of the last summary line logged from this buffer.")

(defconst face-extra--chain-summary-interval 60
  "Seconds between summary lines in `face-extra-chain-log-file'.")

(defun face-extra--chain-validate-p ()
  "Return non-nil if the hop being taken is to be checked against a layout.
True in debug mode, and for every Nth hop when `face-extra-chain-sample'
is a positive integer N."
  (or face-extra-chain-debug
      (and (natnump face-extra-chain-sample)
           (> face-extra-chain-sample 0)
           (zerop (mod (setq face-extra--chain-sample-tick
                             (1+ face-extra--chain-sample-tick))
                       face-extra-chain-sample)))))

(defun face-extra--chain-counters ()
  "Return the line-record counters of this buffer as a string."
  (format (concat "hops=%d layouts=%d checks=%d mismatches=%d sample=%s "
                  "debug=%s narrow-hits=%d narrow-misses=%d narrow-checks=%d "
                  "narrow-start-mismatches=%d narrow-end-mismatches=%d "
                  "crossings=%d curcol-checks=%d curcol-mismatches=%d")
          face-extra--chain-hops face-extra--chain-layouts
          face-extra--chain-checks face-extra--chain-mismatches
          face-extra-chain-sample (and face-extra-chain-debug t)
          face-extra--narrow-hits face-extra--narrow-misses
          face-extra--narrow-checks face-extra--narrow-mismatches
          face-extra--narrow-end-mismatches
          face-extra--chain-crossings
          face-extra--curcol-checks face-extra--curcol-mismatches))

(defvar face-extra--chain-log-session nil
  "Log file to which this Emacs session has already written its marker.
Not buffer-local: one marker per session and file, written lazily by the
first `face-extra--chain-log' call, so loading the library does nothing.")

(defun face-extra--chain-log-write (text)
  "Append TEXT as one line, with a time stamp and the buffer name, to the log."
  (write-region (format "%s [%s] %s\n"
                        (format-time-string "%F %T")
                        (buffer-name) text)
                nil face-extra-chain-log-file 'append 'silent))

(defun face-extra--chain-log (text)
  "Append TEXT, with a time stamp and the buffer name, to the log file.
Does nothing when `face-extra-chain-log-file' is nil.  The first line a
session writes to a file is preceded by a \"=== new Emacs session\" marker
\(pid and start time), so the entries of different runs can be told apart.
Errors are swallowed: logging must never break a walk."
  (when face-extra-chain-log-file
    (condition-case nil
        (progn
          (unless (equal face-extra--chain-log-session
                         face-extra-chain-log-file)
            (setq face-extra--chain-log-session face-extra-chain-log-file)
            (face-extra--chain-log-write
             (format "=== new Emacs session (pid %d, started %s)"
                     (emacs-pid)
                     (format-time-string "%F %T" before-init-time))))
          (face-extra--chain-log-write text))
      (error nil))))

(defun face-extra--chain-log-summary ()
  "Log the counters if a minute has passed since the last summary."
  (when face-extra-chain-log-file
    (let ((now (float-time)))
      (when (or (null face-extra--chain-summary-time)
                (>= (- now face-extra--chain-summary-time)
                    face-extra--chain-summary-interval))
        (setq face-extra--chain-summary-time now)
        (face-extra--chain-log (concat "summary " (face-extra--chain-counters)))))))

(defun face-extra--chain-context (lbeg far)
  "Return a string of context for a mismatch on the line starting at LBEG.
FAR is the farther of the two ends.  Gives the counters, the last 12
keys typed (oldest first), the pixel width of the window showing the
buffer, the buffer's modification tick and the start of the line's text."
  (let* ((win (get-buffer-window (current-buffer) t))
         (keys (recent-keys)))
    (format "%s keys=%S win-px=%s tick=%d text=%S"
            (face-extra--chain-counters)
            (key-description (substring keys (max 0 (- (length keys) 12))))
            (and win (window-body-width win t))
            (buffer-chars-modified-tick)
            (buffer-substring-no-properties lbeg (min far (+ lbeg 40))))))

(defun face-extra--intact-line-end (lbeg)
  "Return the end of the visual line at LBEG from stored records, or nil.
Asks every enabled pass-3 property that registered `:intact-end'.  All of
them must return an end, and the same one; if none registered, return nil.
LBEG must be a known visual line start, or the answer means nothing."
  (let ((end nil) (any nil) (ok t))
    (dolist (prop (gethash 3 face-extra--pass-order))
      (when ok
        (let* ((entry (gethash (cons prop 3) face-extra--registry))
               (fn    (plist-get entry :intact-end))
               (mode  (plist-get entry :mode)))
          (when (and fn mode (symbol-value mode))
            (let ((e (funcall fn lbeg)))
              (cond ((null e)                  (setq ok nil))
                    ((and any (not (= e end))) (setq ok nil))
                    (t                         (setq any t end e))))))))
    (and ok any end)))

(defun face-extra--chain-describe (lbeg hop true rend)
  "Return a string describing a hop that disagreed with the layout.
LBEG is the line start, HOP the end from the record, TRUE the end from
`vertical-motion', REND the end of the range being walked (or nil).  Says
where the line stands relative to REND (a line that crosses it is laid out
with part of its text outside the range the walk cleared), whether it is
fully fontified, how many `display' runs it has, and the command, so the
cause can be read off the message."
  (let* ((far (max hop true))
         (runs 0) (pos lbeg))
    (while (< pos far)
      (when (get-text-property pos 'display) (setq runs (1+ runs)))
      (setq pos (next-single-property-change pos 'display nil far)))
    (format (concat "lbeg=%d record-end=%d true-end=%d rend=%s crosses-rend=%s "
                    "unfontified=%s display-runs=%d logical-bol=%s "
                    "gen=%d idle=%s cmd=%s")
            lbeg hop true rend
            (and rend (< lbeg rend) (> far rend))
            (and (text-property-any lbeg far 'fontified nil) t)
            runs
            (= lbeg (save-excursion (goto-char lbeg) (line-beginning-position)))
            face-extra--layout-gen
            (and (current-idle-time) t) this-command)))

(defun face-extra--curcol-validate-p ()
  "Return non-nil if this `face-extra--vm1' call is to be checked.
True in `face-extra-chain-debug', and for every Nth call when
`face-extra-chain-sample' is a positive integer N."
  (or face-extra-chain-debug
      (and (natnump face-extra-chain-sample)
           (> face-extra-chain-sample 0)
           (zerop (mod (setq face-extra--curcol-sample-tick
                             (1+ face-extra--curcol-sample-tick))
                       face-extra-chain-sample)))))

(defun face-extra--vm1 (known)
  "Move point to the start of the next visual line; return the count.
Like `(vertical-motion 1)' with `fontification-functions' off.  KNOWN
non-nil means point is at a visual line start, so the column is 0 and the
call can pass CUR-COL 0, which skips one of the two scans from the logical
line start (`face-extra-cur-col-motion'; ARCHITECTURE.org §2.5a, step 12).
Every Nth such call is also made the plain way from the same start and
compared; the plain result wins, a disagreement is counted in
`face-extra--curcol-mismatches' and logged as CURCOL-MISMATCH."
  (let ((fontification-functions nil))
    (if (not (and known face-extra-cur-col-motion))
        (vertical-motion 1)
      (let* ((start (point))
             (moved (vertical-motion 1 nil 0)))
        (if (not (face-extra--curcol-validate-p))
            moved
          (let ((fast (point)))
            (goto-char start)
            (let ((plain-moved (vertical-motion 1)))
              (setq face-extra--curcol-checks (1+ face-extra--curcol-checks))
              (unless (= fast (point))
                (setq face-extra--curcol-mismatches
                      (1+ face-extra--curcol-mismatches))
                (let ((report (format "start=%d cur-col-end=%d plain-end=%d %s"
                                      start fast (point)
                                      (face-extra--chain-context
                                       start (max fast (point))))))
                  (message "face-extra CURCOL MISMATCH %s" report)
                  (face-extra--chain-log (concat "CURCOL-MISMATCH " report))))
              plain-moved)))))))

(defun face-extra--run-before-walk (beg end)
  "Call the `:before-pass3-walk' function of each enabled pass-3 property.
They clear the stamps in BEG..END so that a layout sees natural widths."
  (dolist (prop (gethash 3 face-extra--pass-order))
    (let* ((entry  (gethash (cons prop 3) face-extra--registry))
           (mode   (plist-get entry :mode))
           (pre-fn (plist-get entry :before-pass3-walk)))
      (when (and pre-fn mode (symbol-value mode))
        (funcall pre-fn beg end)))))

(defun face-extra--settle-crossing-line (lbeg lend rend &optional known)
  "Lay out the line at LBEG again with its tail unstamped; return the count.
KNOWN non-nil means LBEG is a visual line start (see `face-extra--vm1').
The line [LBEG, LEND) was laid out while the text past REND, the end of the
range the walk cleared, still carried justify stamps; stamps only widen, so
it ended too early.  Clear the stamps in [REND, LEND), lay the line out
again, and repeat while the end moves later, clearing the text it newly
covers.  Point is left at the final end; the value is that of the last
`vertical-motion'.  ARCHITECTURE.org §2.5a, step 8c item 4."
  (setq face-extra--chain-crossings (1+ face-extra--chain-crossings))
  (let ((from rend) (moved 1))
    (while (progn
             (face-extra--run-before-walk from lend)
             (goto-char lbeg)
             (setq moved (face-extra--vm1 known))
             (when (> (point) lend)
               (setq from lend
                     lend (point))
               t)))
    moved))

(defun face-extra--line-end-from (lbeg chain-p &optional rend)
  "Move point to the end of the visual line starting at LBEG; return a count.
CHAIN-P non-nil means LBEG is a known visual line start (a logical line
start, or the end of the line before): a stored record may then supply the
end without laying the line out, and the return value is 1.  Otherwise, or
when no record is intact, one `vertical-motion' finds it and its value is
returned (0 at the end of the buffer).  Point is left at the end either
way.  `face-extra-chain-enabled' nil disables hopping; see also
`face-extra-chain-debug' and `face-extra-chain-sample'.

REND is the end of the range being walked, whose stamps the walk has
cleared.  A line that starts before REND and would end after it has a
tail that still carries stamps: a record end past REND is not trusted (the
record may come from such a layout), and a layout that ends past REND is
redone by `face-extra--settle-crossing-line'."
  (let* ((hop0 (and chain-p face-extra-chain-enabled
                    (face-extra--intact-line-end lbeg)))
         (crossing-p (and rend (< lbeg rend)))
         (hop (and hop0 (not (and crossing-p (> hop0 rend))) hop0))
         (moved (face-extra--line-end-from-1 lbeg hop rend chain-p)))
    (if (and crossing-p (> (point) rend))
        (face-extra--settle-crossing-line lbeg (point) rend chain-p)
      moved)))

(defun face-extra--line-end-from-1 (lbeg hop rend known)
  "Move point to the end of the visual line at LBEG; return a count.
HOP is the end from an intact stored record, or nil: with it the line is
not laid out (unless the sampled check validates it).  REND is only used
to describe a mismatch.  KNOWN non-nil means LBEG is a visual line start
\(`face-extra--vm1').  The body of `face-extra--line-end-from'."
  (cond
   ((and hop (face-extra--chain-validate-p))
    (goto-char lbeg)
    (let ((moved (face-extra--vm1 known))
          (true  (point)))
      (setq face-extra--chain-hops   (1+ face-extra--chain-hops)
            face-extra--chain-checks (1+ face-extra--chain-checks))
      (unless (= true hop)
        (setq face-extra--chain-mismatches (1+ face-extra--chain-mismatches))
        (let ((report (concat (face-extra--chain-describe lbeg hop true rend)
                              " "
                              (face-extra--chain-context
                               lbeg (max hop true)))))
          (message "face-extra chain MISMATCH %s" report)
          (face-extra--chain-log (concat "MISMATCH " report))))
      (face-extra--chain-log-summary)
      moved))
   (hop
    (setq face-extra--chain-hops (1+ face-extra--chain-hops))
    (goto-char hop)
    1)
   (t
    (setq face-extra--chain-layouts (1+ face-extra--chain-layouts))
    (goto-char lbeg)
    (face-extra--vm1 known))))

;;;; ------ Typing narrowing from the visual-line cache (step 9) ------
;;
;; ARCHITECTURE.org §2.5a, "Step 9 specifics".

(defun face-extra--narrow-layout (pt)
  "Return (BEG . END) of the visual line containing PT, from the display.
BEG is the line start and END the start of the next line, both from
`vertical-motion'; two layouts of the logical line."
  (save-excursion
    (goto-char pt)
    (let ((fontification-functions nil) beg)
      (vertical-motion 0)
      (setq beg (point))
      ;; Point is now at a visual line start.
      (face-extra--vm1 t)
      (cons beg (point)))))

(defun face-extra--narrow-validate-p ()
  "Return non-nil if this cache narrowing is to be checked against a layout.
True in `face-extra-chain-debug', and for every Nth narrowing when
`face-extra-chain-sample' is a positive integer N."
  (or face-extra-chain-debug
      (and (natnump face-extra-chain-sample)
           (> face-extra-chain-sample 0)
           (zerop (mod (setq face-extra--narrow-sample-tick
                             (1+ face-extra--narrow-sample-tick))
                       face-extra-chain-sample)))))

(defun face-extra--narrow-detail ()
  "Return a string with the wrap prediction inputs of the current command.
For the end-mismatch log: whether the cached end was stale although no
wrap had been predicted or found, and what the prediction saw."
  (let ((ctx face-extra--line-ctx))
    (format (concat "wrap=%s predicted=%s natural=%s avail=%s edit-px=%s "
                    "bound=%s final=%s note=%s")
            face-extra--last-wrap
            (and ctx (face-extra-line-predicted ctx))
            (and ctx (face-extra-line-natural ctx))
            (and ctx (face-extra-line-avail ctx))
            (and ctx (face-extra-line-edit-px ctx))
            (and ctx (face-extra-line-edit-px-bound ctx))
            (and ctx (face-extra-line-final-p ctx))
            (and ctx (face-extra-line-note ctx)))))

(defun face-extra--narrow-end (beg)
  "Return the start of the visual line after the one starting at BEG.
One layout call (`face-extra--vm1'; BEG must be a visual line start, as
the cache and the layout give it); leaves point alone."
  (save-excursion
    (goto-char beg)
    (face-extra--vm1 t)
    (point)))

(defun face-extra--narrow-line (pt)
  "Return (BEG . END) of the visual line containing PT, END exclusive.
BEG comes from the visual-line cache when it is valid and holds PT, with
no layout; END always from one `vertical-motion' from BEG: the cache's
next BOL is not used, because it does not see a word that wrapped down
\(measured: every one of 28 sampled disagreements had the right BEG and a
cached END too long).  Without a usable cache both come from
`vertical-motion' (`face-extra--narrow-layout').  Every Nth cache BEG (see
`face-extra--narrow-validate-p') is compared with the layout, which wins;
a disagreement is counted, messaged and logged as NARROW-MISMATCH."
  (let ((vb (face-extra-vline-beg))
        (vn (face-extra-vline-next-beg)))
    (if (and vb vn (<= vb pt) (< pt vn))
        (progn
          (setq face-extra--narrow-hits (1+ face-extra--narrow-hits))
          (if (face-extra--narrow-validate-p)
              (let ((true (face-extra--narrow-layout pt)))
                (setq face-extra--narrow-checks (1+ face-extra--narrow-checks))
                (cond
                 ((/= (car true) vb)
                  (setq face-extra--narrow-mismatches
                        (1+ face-extra--narrow-mismatches))
                  (let ((report
                         (format "pt=%d cache-beg=%d true-beg=%d %s"
                                 pt vb (car true)
                                 (face-extra--chain-context
                                  (car true) (cdr true)))))
                    (message "face-extra narrowing MISMATCH %s" report)
                    (face-extra--chain-log (concat "NARROW-MISMATCH " report))))
                 ;; The start is right: how often would the cached end have
                 ;; been too?  Logged to the file only (it is frequent), with
                 ;; what the wrap prediction saw.
                 ((/= (cdr true) vn)
                  (setq face-extra--narrow-end-mismatches
                        (1+ face-extra--narrow-end-mismatches))
                  (face-extra--chain-log
                   (format "NARROW-END pt=%d cache-end=%d true-end=%d %s %s"
                           pt vn (cdr true) (face-extra--narrow-detail)
                           (face-extra--chain-context
                            (car true) (max vn (cdr true)))))))
                true)
            (cons vb (face-extra--narrow-end vb))))
      (setq face-extra--narrow-misses (1+ face-extra--narrow-misses))
      (face-extra--narrow-layout pt))))

(defun face-extra--record-flushed (b e)
  "Record that [B, E) was flushed, for `face-extra--window-scroll'.
Merge with the previously recorded region when the two overlap or touch;
otherwise replace it.  A plain min/max would claim the gap between two
disjoint flushes as flushed, and a plain replace would make a small flush
of the edited paragraph forget that the whole window was flushed, so the
next scroll event would schedule a whole-window flush again."
  (let ((ob face-extra--pass3-last-flushed-beg)
        (oe face-extra--pass3-last-flushed-end))
    (if (and ob oe (<= b oe) (>= e ob))
        (setq face-extra--pass3-last-flushed-beg (min b ob)
              face-extra--pass3-last-flushed-end (max e oe))
      (setq face-extra--pass3-last-flushed-beg b
            face-extra--pass3-last-flushed-end e))))

(defun face-extra--pass3-flush-callback (buf)
  "Idle timer callback: run the deferred pass-3 flush for BUF.
Reads the pending region from buffer-local `face-extra--pass3-flush-beg'
and `face-extra--pass3-flush-end'.  Using a named function avoids
allocating a new closure on every keystroke.

If BUF is not currently visible in the selected frame (e.g. the user
has switched focus to another frame), the flush is deferred: the
pending region is left intact and the timer cleared so no CPU is spent
on `vertical-motion' and `window-text-pixel-size' calls for a buffer
the user is not looking at.  `face-extra--window-selected' reschedules
the flush when the buffer's frame regains focus.

Existing justify/alignment stamps are intentionally preserved in this
case — the `:before-pass3-walk' in `face-extra--dispatch-pass3' would strip
them before re-applying, so leaving the function early without calling
dispatch keeps the buffer correctly stamped until focus returns."
  (when (buffer-live-p buf)
    (with-current-buffer buf
      (setq face-extra--pass3-flush-timer nil)
      (when (and face-extra--pass3-flush-beg face-extra--pass3-flush-end)
        (if (not (get-buffer-window buf))
            ;; Buffer not visible in the selected frame.  Leave the pending
            ;; beg/end in place so `face-extra--window-selected' can
            ;; reschedule the flush when focus returns.  Do NOT call
            ;; `face-extra--dispatch-pass3': that would run `:before-pass3-walk'
            ;; (stripping justify stamps) and then fail to re-apply them
            ;; because `window-text-pixel-size' needs a live window.
            nil
          ;; Buffer is visible: run the flush normally.
          ;; Refine the accumulated region to paragraph boundaries here,
          ;; at idle time, rather than on every keystroke.  This clips the
          ;; region at Org structural boundaries (headings, #+, [fn:) so
          ;; the walk never bleeds into adjacent structural elements —
          ;; without paying the regex cost on the hot keystroke path.
          (let* ((raw-b face-extra--pass3-flush-beg)
                 (raw-e face-extra--pass3-flush-end)
                 (para  (face-extra--paragraph-bounds raw-b raw-e))
                 (b     (car para))
                 (e     (cdr para)))
            (setq face-extra--pass3-flush-beg nil
                  face-extra--pass3-flush-end nil)
            (face-extra--dispatch-pass3 b e)
            ;; Record the flushed region so `face-extra--window-scroll'
            ;; can suppress re-scheduling for the same on-screen region.
            (face-extra--record-flushed b e)))))))

(defun face-extra--window-selected (frame)
  "Reschedule any pending pass-3 flush when a buffer gains focus.
Added to `window-selection-change-functions' by `face-extra--enable-dispatch'.

Fires whenever the selected window changes — including when an Emacs
frame gains OS focus.  If the newly-selected buffer has a pending
flush region that was deferred by `face-extra--pass3-flush-callback'
(because the buffer was not visible in the selected frame at the time),
this schedules a new idle timer to run it now that the buffer is focused.

FRAME is the frame whose selected window changed (passed by Emacs)."
  (let* ((win (frame-selected-window frame))
         (buf (window-buffer win)))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (when (and face-extra--pass3-flush-beg
                   face-extra--pass3-flush-end
                   (not face-extra--pass3-flush-timer))
          (setq face-extra--pass3-flush-timer
                (run-with-idle-timer face-extra--pass3-flush-delay nil
                                     #'face-extra--pass3-flush-callback buf)))))))

(defun face-extra--schedule-pass3-flush (buf beg end)
  "Accumulate BEG..END into the pending pass-3 flush region for BUF.
Only creates a new idle timer if none is already running.  This means
rapid bursts of fontified=nil marks (e.g. from org-cite-appear
formatting citations one by one) do not keep resetting the delay clock;
the flush fires `face-extra--pass3-flush-delay' seconds after the
FIRST event in the burst, covering the union of all regions dirtied
during that burst."
  (with-current-buffer buf
    (setq face-extra--pass3-flush-beg
          (if face-extra--pass3-flush-beg
              (min beg face-extra--pass3-flush-beg)
            beg))
    (setq face-extra--pass3-flush-end
          (if face-extra--pass3-flush-end
              (max end face-extra--pass3-flush-end)
            end))
    ;; Do not create a new timer while a pass-3 walk is already in progress
    ;; (geometry-unsettled = t).  The walk was triggered by a flush; creating
    ;; another timer here would cause it to fire immediately once the current
    ;; flush callback returns (Emacs is already past the idle threshold), and
    ;; the flush would reschedule itself on every jit-lock or font-lock call
    ;; that happens inside the walk (e.g. from vertical-motion), producing a
    ;; 100% CPU busy loop.  The beg/end accumulation above is still done so
    ;; that if a timer already exists it will cover the full union; but the
    ;; walk itself will process the region correctly before returning.
    (unless (or face-extra--pass3-flush-timer
                face-extra--pass3-geometry-unsettled)
      (setq face-extra--pass3-flush-timer
            (run-with-idle-timer face-extra--pass3-flush-delay nil
                                 #'face-extra--pass3-flush-callback buf)))))

(defun face-extra--paragraph-bounds (beg end)
  "Return a (BEG . END) cons expanded to paragraph boundaries.

A paragraph boundary is a blank line (a line containing only whitespace),
an Org keyword line (#+begin_…, #+end_…, or any #+KEYWORD:), a footnote
definition label (\\[fn:… at column 0), a heading (one or more leading
stars followed by a space), or the buffer start/end.

Using only blank lines as boundaries caused the flush region to absorb
adjacent Org structural elements (quote blocks, footnote definitions) when
there is no blank line separating them from the body paragraph.  Pass-3
would then walk over those elements and leak justify/spacing stamps onto
faces (e.g. `org-quote') that carry explicit suppressors — suppressors that
only fire when the face appears in the same span as the body text, not when
the body text's flush region is simply expanded to include unrelated lines.

Expansion is done with `re-search-backward'/`re-search-forward' and
`case-fold-search' t (to match both #+BEGIN_ and #+begin_) — no
`vertical-motion' calls, so safe to call during active editing.

The returned BEG is the start of the first line of the paragraph that
contains the original BEG; the returned END is the end of the last line
of the paragraph that contains the original END."
  (let ((boundary-re
         (rx bol
             (or (seq (* (any " \t")) eol)   ; blank line
                 (seq (* (any " \t")) "#+" ) ; any Org keyword (begin_, end_, etc.)
                 "[fn:"                       ; footnote definition label
                 (seq (+ "*") " ")))))        ; heading (one or more stars + space)
    (cons (save-excursion
            (goto-char beg)
            (let ((case-fold-search t))
              (if (re-search-backward boundary-re (point-min) t)
                  ;; Found a boundary — the paragraph starts on the next line.
                  (line-beginning-position 2)
                (point-min))))
          (save-excursion
            (goto-char end)
            (let ((case-fold-search t))
              (if (re-search-forward boundary-re (point-max) t)
                  ;; Found a boundary — the paragraph ends just before it.
                  (match-beginning 0)
                (point-max)))))))

(defun face-extra--dispatch-pass3 (beg end)
  "jit-lock-register pass-3 dispatch for BEG..END (see the walk).
Does nothing but drop the pending pass-2 region while
`face-extra--pass3-skip' is non-nil, i.e. while the reflow forces
fontification and walks pass 3 itself; otherwise
`face-extra--dispatch-pass3-walk'."
  (if face-extra--pass3-skip
      (setq face-extra--pass3-pending nil)
    (face-extra--dispatch-pass3-walk beg end)))

(defun face-extra--dispatch-pass3-walk (beg end)
  "jit-lock-register pass-3 dispatch: one visual-line walk, not spanwise.

Registered via `face-extra--enable-dispatch-pass3'; fires after
`face-extra--dispatch' (passes 1 and 2) has stamped line-prefix/
wrap-prefix spacers and margins.

Pass 3 is fundamentally linewise, not spanwise.  A typical visible
window produces O(face_boundaries) spans from `face-extra--collect-spans'
— potentially hundreds per screen on cite-heavy documents — but only
O(visual_lines) lines need to be processed.  Using `collect-spans' then
iterating spans with `vertical-motion' per span would be O(spans) walks;
this function does one O(lines) walk and resolves properties at the BOL
of each visual line via the face cache.

The per-pass-3-property span lists passed to `:apply' functions contain
one (lbeg lend value) triple per visual line where the property is active.
Apply functions must not call `vertical-motion' themselves.

`vertical-motion' is safe here because jit-lock-register functions fire
after the display engine has settled for the chunk.  It would deadlock
inside the :after advice where `face-extra--dispatch' (passes 1-2) runs."
  ;; Geometry-settled gate.  Pass-3 calls `window-text-pixel-size', which
  ;; requires settled display geometry.  `vertical-motion' inside the walk
  ;; unsettles geometry; any call that arrives while the walk is running
  ;; (face-extra--pass3-geometry-unsettled = t) must NOT run the walk — it
  ;; would measure wrong widths.  Schedule a flush instead so the region
  ;; is processed after the outer walk finishes and geometry settles again.
  (if face-extra--pass3-geometry-unsettled
      (face-extra--schedule-pass3-flush (current-buffer) beg end)
    (when (and face-extra-mode
               (gethash 3 face-extra--pass-order))
      (let ((face-extra--pass3-geometry-unsettled t)
            (pass3-narrowed nil))
    ;; Expand beg/end by any region pass-2 covered in this jit-lock cycle.
    ;; Pass-2's :after advice receives font-lock's extended region (e.g.
    ;; the full org-quote block); jit-lock only passes us the smaller
    ;; original chunk.  Without this, the tail of a multi-line block never
    ;; gets pass-3 treatment because font-lock already marked it fontified.
    ;;
    ;; Debounce: during active typing, defer pass 3 to idle so that
    ;; `vertical-motion' and `window-text-pixel-size' see settled geometry.
    ;; For non-typing events (scroll, window-focus change, initial fontify)
    ;; pass 3 runs immediately — no feedback loop risk when the buffer is
    ;; not being modified.
    ;;
    ;; font-lock-extend-region-wholelines widens the jit-lock chunk to whole
    ;; logical lines, and in soft-wrapped buffers a paragraph is one logical
    ;; line, so the chunk is the full paragraph before face-extra sees it
    ;; (hard-wrapped text would give a single line; Org itself adds no
    ;; paragraph-level extender).  font-lock-multiline stamps can widen it
    ;; further.  The pending region therefore ≈ chunk, making a size-based
    ;; threshold useless.
    ;;
    ;; When deferred, the flush fires immediately when Emacs goes idle
    ;; (idle-0 timer via face-extra--schedule-pass3-flush), so justification
    ;; settles as soon as the user pauses with no perceptible lag.

    ;; First, merge any pending region accumulated by face-extra--dispatch.
    (when face-extra--pass3-pending
      (setq beg (min beg (car face-extra--pass3-pending))
            end (max end (cdr face-extra--pass3-pending)))
      (setq face-extra--pass3-pending nil))
    ;; Multi-window guard: skip the pass-3 walk when the buffer is visible
    ;; in more than one window and the selected window is not the widest.
    ;; `vertical-motion' and `window-body-width' use the selected window's
    ;; geometry; a narrow side window temporarily showing this buffer (e.g.
    ;; ilist-plus before it installs its own buffer) would compute wrong
    ;; avail and lend values, producing justify stamps for the wrong width.
    ;; Schedule a flush so the walk fires when the correct window is selected.
    (let* ((wins  (get-buffer-window-list (current-buffer) nil t))
           ;; `vertical-motion' uses the selected window's column geometry
           ;; regardless of which buffer is current.  If the selected window
           ;; is not showing this buffer (e.g. a sidebar that briefly showed
           ;; this buffer and then installed its own), or is showing it but
           ;; is narrower than the widest window on the buffer, the walk
           ;; would compute wrong lend values and wrong justify stamps.
           (run-p (and (eq (window-buffer (selected-window)) (current-buffer))
                       (or (null (cdr wins))
                           ;; Allow up to 2 columns of difference: olivetti's
                           ;; column-based margin arithmetic rounds differently
                           ;; depending on each window's pixel width, so two
                           ;; windows of the same nominal body width can report
                           ;; body-widths that differ by 1-2 columns.  A genuine
                           ;; narrow side window (e.g. ilist-plus at 30% of
                           ;; frame width) is 20+ columns narrower and is still
                           ;; correctly rejected.  Fixing the root rounding
                           ;; requires olivetti to operate in pixels rather than
                           ;; columns — deferred to the pixel-layout work.
                           (<= (- (apply #'max (mapcar #'window-body-width wins))
                                  (window-body-width (selected-window)))
                               2)))))
      (unless run-p
        (face-extra--schedule-pass3-flush (current-buffer) beg end))
      (when run-p
    ;; Debounce: during active typing, narrow the walk to the single visual
    ;; line containing point rather than walking the full paragraph.
    ;;
    ;; This gives O(1) vertical-motion calls per keystroke (2: one to find
    ;; BOL, one to find EOL of point's line) instead of O(paragraph_lines).
    ;; Lines other than point's keep their existing stamps — those stamps are
    ;; correct as long as their content hasn't changed; any line whose breaks
    ;; shift (overflow) will be corrected by the deferred flush.
    ;;
    ;; The full region is always scheduled for a flush after
    ;; `face-extra--pass3-flush-delay' seconds of idle, so justification
    ;; settles correctly on any genuine pause.  Brief inter-keystroke
    ;; hesitations (< flush-delay) do not trigger the full-paragraph walk.
    ;;
    ;; The deferral is gated on `face-extra--typing-command-p' (not on
    ;; (current-idle-time) alone) so that scroll, window-focus, and other
    ;; non-typing events run pass 3 immediately.  The measurement-mid-keystroke
    ;; feedback loop that originally motivated the unconditional idle-gate
    ;; only arises when buffer content is being modified; for read-only
    ;; events (scroll, focus change) running pass 3 synchronously is safe
    ;; and eliminates the visible snap/jitter after scrolling.
    ;; Consume force-full unconditionally so it is never left stuck at t.
    ;; post-command-reflow calls dispatch-pass3 directly with this-command=nil,
    ;; which bypasses the when-typing-commands block below; without this early
    ;; consume the flag would never be reset and every subsequent jit-lock call
    ;; would see force=t permanently.
    (let ((force-full (prog1 face-extra--pass3-force-full
                        (setq face-extra--pass3-force-full nil))))
    (when text-align--debug
      (message "jd dispatch3: cmd=%s idle=%s force=%s beg=%d end=%d pt=%d"
               this-command (current-idle-time) force-full
               beg end (point)))
    (when (and (null (current-idle-time))
               (face-extra--current-typing-command-p))
      ;; The edited line within this chunk, from the line context (not
      ;; `(point)': a jit-lock function runs with point at the chunk start,
      ;; so a point test passes for every chunk jit-lock offers, including
      ;; the ones AHEAD of the edit that `jit-lock-context-fontify' marks
      ;; unfontified; ARCHITECTURE.org §2.5a, step 7).  nil: the edit is not
      ;; in this chunk.
      (let ((pt (face-extra--typing-edit-pos beg end)))
      ;; Schedule the idle flush for the edit's own paragraph only (the
      ;; callback expands this position to paragraph bounds).  Overflow
      ;; cascades only propagate forward within the paragraph.  A chunk that
      ;; does not hold the edit is not scheduled: its lines keep their
      ;; stamps, and text that first becomes visible is covered by
      ;; `face-extra--window-scroll'.
      (when pt
        (face-extra--schedule-pass3-flush
         (current-buffer) pt (min (point-max) (1+ pt))))
      ;; Narrow beg/end to point's visual line, unless force-full is set.
      (if force-full
          nil  ; skip narrowing — let expand-to-lines cover the full line
      ;; Normal narrowing path: reduce to point's visual line.
      ;;
      ;; New ordering:
      ;;   1. Edit outside chunk → skip (no vertical-motion).
      ;;   2. Paragraph-final logical line (end-of-line + char-after, cheap)
      ;;      → skip (no vertical-motion).
      ;;   3. Non-final line → narrow with vertical-motion 0 + 1.
      ;;   4. Visual-final wrap of non-final logical line → skip.
        (cond
         ;; Edit outside the jit-lock chunk: skip entirely.
         ((null pt)
          (setq beg end))
         ;; Non-final line: narrow to point's visual line.
         (t
          ;; The visual-line cache supplies the line start when it holds PT
          ;; (one `vertical-motion' for the end); otherwise two (step 9).
          ;; Do NOT clip by outer end: paragraph-final guard in
          ;; text-align--apply needs to see the trailing \\n.
          (let ((line (face-extra--narrow-line pt)))
            (setq beg (car line)
                  end (cdr line)))
          (when text-align--debug
            (message "jd narrow t-branch: beg=%d end=%d char-before-end=%s"
                     beg end (and (> end 0) (char-to-string (char-after (1- end))))))
          ;; Visual-final line of a non-final logical line: skip.
          ;; Otherwise mark that narrowing succeeded.
          (if (and (< beg end)
                   (eq (char-after (1- end)) ?\n))
              (setq beg end)
            (setq pass3-narrowed t)))))))  ; closes cond / let pt / if force-full
    (when text-align--debug
      (message "jd dispatch3 post-narrow: pass3-narrowed=%s beg=%d end=%d"
               pass3-narrowed beg end))
    ;; Walk the (possibly narrowed) region.  beg = end → loop never runs.
    ;; When pass3-narrowed, skip expand-to-lines: beg/end are exact visual-
    ;; line positions; expanding to the logical line re-inflates to the full
    ;; paragraph for soft-wrapped text, defeating the narrowing entirely.
    (let ((region (if pass3-narrowed
                      (when (< beg end) (cons beg end))
                    (face-extra--expand-to-lines beg end))))
      (when region
        (let ((rbeg (car region))
              (rend (cdr region))
              ;; line-spans: property → list of (lbeg lend value) triples,
              ;; one per visual line.  Reuse a buffer-local table (cleared
              ;; below) to avoid per-walk allocation that drives GC.
              ;; Non-nil once the walk stands on a known visual line start,
              ;; which is what lets a stored record supply a line's end.
              (chain nil)
              (line-spans (or face-extra--line-spans-table
                              (setq face-extra--line-spans-table
                                    (make-hash-table :test #'eq)))))
          ;; Clear the reused table from any previous walk.
          (clrhash line-spans)
          ;; Before-pass3-walk pass: call :before-pass3-walk for each registered
          ;; pass-3 property.  Used to clear stale stamps so vertical-motion
          ;; during the walk sees natural character widths.
          (face-extra--run-before-walk rbeg rend)
          (save-excursion
            (goto-char rbeg)
            ;; The first line is a known start only if RBEG is a logical
            ;; line start or the narrowing found it with `vertical-motion'.
            (setq chain (or pass3-narrowed
                            (= rbeg (line-beginning-position))))
            (while (< (point) rend)
              (let* ((lbeg  (point))
                     ;; One `vertical-motion', or a hop over an intact
                     ;; line record (step 8); leaves point at the line end.
                     (moved (prog1 (face-extra--line-end-from lbeg chain rend)
                              (setq chain t)))
                     ;; Do NOT clip lend by rend.  The paragraph-final guard
                     ;; in text-align--apply checks (char-after (1- lend));
                     ;; for the last line of a paragraph lend must land past
                     ;; the trailing \n, not at it.  Clipping to rend when
                     ;; rend sits on that \n shifts lend one position early,
                     ;; making (char-after (1- lend)) the last content char
                     ;; rather than \n — silently disabling the guard.
                     ;; The apply functions already receive lend bounded by
                     ;; the buffer, so no clipping is needed here.
                     (lend  (point))
                     ;; Face at visual-line BOL.  font-lock-face takes
                     ;; priority (Org regexp keywords); fall back to face
                     ;; (Org anchor functions, body stamp).
                     ;;
                     ;; When lbeg is inside an invisible (folded) region —
                     ;; e.g. the "#+TITLE: " prefix folded by
                     ;; org-title-fold-mode — the face there belongs to the
                     ;; keyword markup, not the content.  Scan forward to
                     ;; the first non-invisible position so that
                     ;; org-document-title (applied to the title value text)
                     ;; is resolved correctly.  The line-prefix stamp is
                     ;; still written at lbeg: the display engine reads
                     ;; line-prefix from the buffer BOL regardless of
                     ;; whether that position is invisible.
                     (fpos  (if (get-text-property lbeg 'invisible)
                                (let ((p (next-single-property-change
                                          lbeg 'invisible nil lend)))
                                  (or p lend))
                              lbeg))
                     (f     (when (< fpos lend)
                              (or (get-text-property fpos 'font-lock-face)
                                  (get-text-property fpos 'face))))
                     (faces (cond
                              ((null f)                          nil)
                              ((symbolp f)                       (list f))
                              ((and (consp f) (keywordp (car f))) nil)
                              ((listp f) (cl-remove-if-not #'symbolp f))
                              (t                                 nil))))
                (when faces
                  ;; Resolve pass-3 properties from the face cache.
                  ;; Use a per-line alist to take the first (highest-priority)
                  ;; value when multiple faces on the same BOL carry the same
                  ;; property (e.g. body + org-cite both have text-align).
                  (let ((line-props nil))
                    (dolist (face faces)
                      (let ((entry (face-extra--get-cache-entry face)))
                        (dolist (triple (plist-get entry :pass3))
                          (let ((prop (nth 0 triple))
                                (val  (nth 1 triple)))
                            (unless (assq prop line-props)
                              (push (cons prop val) line-props))))))
                    (dolist (pair line-props)
                      (push (list lbeg lend (cdr pair))
                            (gethash (car pair) line-spans)))))
                (when (zerop moved)
                  (goto-char rend)))))
          (face-extra--run-pass3 line-spans)
          ;; Record the completed region so `face-extra--window-scroll'
          ;; can suppress re-scheduling for the same on-screen content.
          ;; This is needed for inline (non-idle) runs too: when pass 3
          ;; fires synchronously on scroll, stamping changes line heights
          ;; which makes Emacs fire `window-scroll-functions' again; without
          ;; this guard that produces an endless flush → scroll-event loop.
          (setq face-extra--pass3-last-flushed-beg
                (min rbeg (or face-extra--pass3-last-flushed-beg rbeg)))
          (setq face-extra--pass3-last-flushed-end
                (max rend (or face-extra--pass3-last-flushed-end rend))))))))))))) ; closes let force-full, when run-p, let* wins/run-p

;;;; Line context passed to pass-3 `:pre-change' / `:post-change' handlers
;;
;; See ARCHITECTURE.org §2.5a.  One mutable instance per buffer, reused for
;; every keystroke (per-keystroke allocation was a measured GC cost), filled
;; by `face-extra--pre-command' from the visual-line cache as PLAIN INTEGERS.
;; The post-change handler receives the same instance, so its positions are
;; the PRE-edit values: that is what makes it safe to read them after the
;; global cache has been dropped by a deletion.

;; Per-line metadata the stamping property writes at each visual-line BOL
;; and the dispatcher reads to predict wraps (ARCHITECTURE.org §2.5a, 3c).
;; Only `text-align--stamp' writes them today (through its aliases).

(defconst face-extra-line-natural-prop 'face-extra--line-natural
  "BOL text property: natural width in pixels of this visual line.
The text only, including the trailing break space: what
`window-text-pixel-size' reports for the line minus the line's
reservations (`face-extra-line-reserve': margin, hanging indent, right
margin).  Compare it with the context's `avail', which is net of the same
reservations.  Kept current by `face-extra--post-command' after each
single-character edit; rewritten by the stamp.")

(defconst face-extra-line-next-word-prop 'face-extra--line-next-word
  "BOL text property: pixel width of the first word of the NEXT visual line.
Used to predict underflow after a deletion.")

(defconst face-extra-line-prev-slack-prop 'face-extra--line-prev-slack
  "BOL text property: unused pixels on the PREVIOUS visual line.
Written by the previous line's stamp at its end.  Used to predict
backflow: a deletion that shortens this line's first word until it fits
the previous line's slack.")

(cl-defstruct (face-extra-line (:constructor face-extra--make-line)
                               (:copier nil))
  "Facts about the visual line being edited, for pass-3 change handlers.
Read-only for handlers; never retain the struct or its values past the
call.  Slots marked (later) are nil until the step of the line-context plan
that fills them (ARCHITECTURE.org §2.5a)."
  (beg nil)         ; visual BOL of point's line, integer
  (next-beg nil)    ; BOL of the next visual line (exclusive end), integer
  (prev-beg-cache nil)   ; cache for `face-extra-line-prev-beg'; do not read
  (kind nil)        ; `first' (line-prefix applies) or `continuation'
  (final-p nil)     ; non-nil if the char before `next-beg' is a newline
  (edit-pos nil)    ; earliest position the command affects
  (edit-px nil)     ; pixel width of the deleted character (pre), or of the
                    ; key about to be typed if its width is cached
  (edit-px-bound nil)    ; conservative width for a typed key not yet cached
  (start-beg nil)   ; BOL where re-work must start; `beg', or `prev-beg' when
                    ; the edit position lies before `beg'
  (left nil)        ; pixels reserved before the text (margin, hanging indent)
  (right nil)       ; pixels reserved after the text (right margin)
  (avail nil)       ; capacity of the line in pixels: window body width
                    ; minus `left' and `right'; nil if no window
  (natural nil)     ; stored natural width of the line (text only, with its
                    ; trailing break space), nil if never stamped
  (next-word nil)   ; stored width of the next line's first word, or nil
  (break-px nil)    ; width of the break space ending the line (deletion)
  (first-word nil)  ; width of this line's first word (characters only),
                    ; when a deletion edits it on a continuation line
  (first-word-break nil) ; width of the whitespace that ends that word (it
                    ; must fit too when the word moves up), 0 if the word
                    ; ends at a newline or buffer end, nil if unknown
  (first-word-edit nil) ; non-nil when a deletion edits the first word of a
                    ; continuation line (`first-word' then applies)
  (boundary-safe nil) ; set pre-edit: non-nil if this deletion cannot move
                    ; any line boundary, so the visual-line cache stays valid
  (prev-slack nil)  ; stored unused pixels on the previous line, or nil
  (predicted nil)   ; the WRAP predicted pre-edit (`overflow'/`underflow'/
                    ; `backflow'/nil)
  (note nil)        ; free-form: a handler may leave a symbol or string here
                    ; for the logs (e.g. the state of its ring); never read
                    ; for decisions
  (phase nil))      ; `pre' or `post'

(defun face-extra-line-prev-beg (ctx)
  "Return the BOL of the visual line before CTX's, or nil if there is none.
Computed on demand with `vertical-motion' -1 and remembered in CTX, so only
handlers that need it pay for it.  Call it in the pre-change phase where
possible: the buffer still matches the positions CTX holds."
  (or (face-extra-line-prev-beg-cache ctx)
      (setf (face-extra-line-prev-beg-cache ctx)
            (let ((beg (face-extra-line-beg ctx)))
              (when (and beg (> beg (point-min)))
                (let ((prev (save-excursion
                              (goto-char beg)
                              (let ((fontification-functions nil))
                                (vertical-motion -1))
                              (point))))
                  (and (< prev beg) prev)))))))

(defvar-local face-extra--line-ctx nil
  "The reusable `face-extra-line' for this buffer, or nil before first use.")

(defun face-extra--ctx-edit-beg ()
  "Return the BOL of the line the current typing command edits, or nil.
Taken from the line context filled by `face-extra--pre-command', not from
the live visual-line cache: a deletion drops that cache, while the context
keeps the pre-edit line (see ARCHITECTURE.org §2.5a).  Meaningful only
while a typing command is running; callers gate on
`face-extra--typing-command-p'."
  (and face-extra--line-ctx
       (face-extra-line-start-beg face-extra--line-ctx)))

(defun face-extra--typing-edit-pos (beg end)
  "Return a position on the edited line within chunk [BEG, END), or nil.
For the typing debounce of passes 1-3.  `(point)' cannot say where the user
is: a jit-lock function runs with point at the chunk start (measured), so
a test against it is true for every chunk jit-lock offers, including the
ones AHEAD of the edit that `jit-lock-context-fontify' unfontifies
\(ARCHITECTURE.org §2.5a, step 7).  The edited line comes from the line
context filled by `face-extra--pre-command': the pre-edit visual line
\[`start-beg', `next-beg').  Returns its first position inside the chunk,
or nil if that line does not overlap it.  Without a context (no pass-3
property is registered, so the pre-command hook is not installed) falls
back to point, if inside the chunk."
  (let* ((ctx face-extra--line-ctx)
         (sb   (and ctx (face-extra-line-start-beg ctx)))
         (nb   (and ctx (face-extra-line-next-beg ctx))))
    (if (and sb nb)
        (and (< sb end) (> nb beg) (max sb beg))
      (and (>= (point) beg) (< (point) end) (point)))))

(defvar-local face-extra--post-change-pending nil
  "Non-nil between a typing command's pre-command and post-command phases.
Set by `face-extra--pre-command', consumed by `face-extra--post-command',
so non-typing commands cost the post hook one variable test.")

(defun face-extra--fill-line-context (ctx beg next)
  "Fill CTX for the visual line [BEG, NEXT) and the current command."
  (setf (face-extra-line-beg ctx)       beg
        (face-extra-line-next-beg ctx)  next
        (face-extra-line-prev-beg-cache ctx) nil
        (face-extra-line-kind ctx)
        (if (= beg (save-excursion
                     (goto-char beg)
                     (line-beginning-position)))
            'first
          'continuation)
        (face-extra-line-final-p ctx)   (and (> next beg)
                                             (eq (char-before next) ?\n))
        (face-extra-line-edit-pos ctx)
        (if (memq this-command face-extra--delete-backward-commands)
            (max (point-min) (1- (point)))
          (point))
        (face-extra-line-edit-px ctx)   nil
        (face-extra-line-start-beg ctx) beg
        (face-extra-line-edit-px-bound ctx) nil
        (face-extra-line-left ctx)      nil
        (face-extra-line-right ctx)     nil
        (face-extra-line-avail ctx)     nil
        (face-extra-line-natural ctx)   nil
        (face-extra-line-next-word ctx) nil
        (face-extra-line-break-px ctx)  nil
        (face-extra-line-first-word ctx) nil
        (face-extra-line-first-word-break ctx) nil
        (face-extra-line-first-word-edit ctx) nil
        (face-extra-line-boundary-safe ctx) nil
        (face-extra-line-prev-slack ctx) nil
        (face-extra-line-predicted ctx) nil
        (face-extra-line-note ctx)      nil
        (face-extra-line-phase ctx)     'pre)
  ;; The edit belongs to the previous visual line (a backward delete with
  ;; point at BEG removes that line's last character, normally its trailing
  ;; break space): re-work must start there.  One `vertical-motion' -1, paid
  ;; only by this class of edit, while the buffer still matches CTX.
  (when (< (face-extra-line-edit-pos ctx) beg)
    (let ((prev (face-extra-line-prev-beg ctx)))
      (when prev
        (setf (face-extra-line-start-beg ctx) prev))))
  (condition-case-unless-debug err
      (face-extra--fill-line-metrics ctx)
    (error (message "face-extra: line metrics failed: %S" err))))

(defun face-extra--fill-line-metrics (ctx)
  "Fill CTX's width slots for the current command (pre-change phase).
Sets `left' and `right' (the line's reservations, see
`face-extra-line-reserve'), `avail' (window body width in pixels minus
those), `natural' and `next-word' (the stored BOL properties), and for a
single-character edit its pixel width:
- deletion: `edit-px' is the width of the character about to go, measured
  without its line prefix if not cached, and `break-px' the width of the
  space that ends the line;
- insertion: `edit-px' is the cached width of the key about to be typed, or
  nil with `edit-px-bound' a conservative stand-in (cached `W', else 1.5
  spaces) when it is not cached.  The key does not exist yet, so it cannot
  be measured."
  (let* ((win  (get-buffer-window (current-buffer)))
         (beg  (face-extra-line-beg ctx))
         (next (face-extra-line-next-beg ctx))
         (res  (and win (face-extra-line-reserve
                         beg (face-extra-line-kind ctx)))))
    (setf (face-extra-line-left ctx)
          (car res)
          (face-extra-line-right ctx)
          (cdr res)
          (face-extra-line-avail ctx)
          (and res (- (face-extra-window-text-width win) (car res) (cdr res)))
          (face-extra-line-natural ctx)
          (get-text-property beg face-extra-line-natural-prop)
          (face-extra-line-next-word ctx)
          (get-text-property beg face-extra-line-next-word-prop)
          (face-extra-line-prev-slack ctx)
          (get-text-property beg face-extra-line-prev-slack-prop))
    (cond
     ((memq this-command face-extra--insert-commands)
      (when (characterp last-command-event)
        (let* ((face  (or (get-text-property (point) 'font-lock-face)
                          (get-text-property (point) 'face)))
               (cache (face-extra--char-cache))
               (exact (gethash (cons (cons face last-command-event) nil)
                               cache)))
          (if exact
              (setf (face-extra-line-edit-px ctx) exact)
            (setf (face-extra-line-edit-px-bound ctx)
                  (or (gethash (cons (cons face ?W) nil) cache)
                      (let ((sp (gethash (cons (cons face ?\s) nil) cache)))
                        (and sp (* 1.5 sp)))))))))
     ((or (memq this-command face-extra--delete-backward-commands)
          (memq this-command face-extra--delete-forward-commands))
      (let ((pos (if (memq this-command face-extra--delete-forward-commands)
                     (point)
                   (1- (point)))))
        (when (and (>= pos (point-min)) (< pos (point-max))
                   (not (eq (char-after pos) ?\n)))
          (setf (face-extra-line-edit-px ctx)
                (face-extra-char-pixel-width pos win))
          ;; Edit inside the first word of a continuation line: its width
          ;; decides whether the shortened word flows back up.
          (when (and (eq (face-extra-line-kind ctx) 'continuation)
                     (>= pos beg))
            (let ((wend (save-excursion
                          (goto-char beg)
                          (skip-chars-forward "^ \t\n")
                          (point))))
              (when (< pos wend)
                ;; Characters only; the whitespace that ends the word is
                ;; kept apart.  It moves up with the word and has to fit
                ;; too (a word that fit only without it stayed down), but
                ;; a word ending at a newline or buffer end needs none.
                (setf (face-extra-line-first-word-edit ctx) t
                      (face-extra-line-first-word ctx)
                      (face-extra-word-pixel-width beg wend win)
                      (face-extra-line-first-word-break ctx)
                      (if (eq (char-after wend) ?\s)
                          (face-extra-char-pixel-width wend win)
                        0)))))
          (when (and next (> next beg)
                     (eq (char-before next) ?\s))
            (setf (face-extra-line-break-px ctx)
                  (face-extra-char-pixel-width (1- next) win)))))))))

(defun face-extra--single-edit-p (ctx)
  "Non-nil if the edit in CTX is a single-character edit on CTX's own line.
That is: the context's re-work starts at its own line (the edit does not
belong to the previous visual line)."
  (eql (face-extra-line-start-beg ctx) (face-extra-line-beg ctx)))

(defun face-extra--underflow-p (ctx natural)
  "Non-nil if, with the line at width NATURAL, the next word fits up.
Uses CTX's `avail', `next-word' and `break-px'.  Nil if any is unknown."
  (let ((avail (face-extra-line-avail ctx))
        (nw    (face-extra-line-next-word ctx))
        (sp    (face-extra-line-break-px ctx)))
    (and natural avail nw sp
         (>= (- avail natural) (+ nw sp)))))

(defun face-extra--backflow-p (ctx)
  "Non-nil if the deletion in CTX shortens the line's first word to fit up.
That is: the edit is inside the first word of a continuation line, and the
word without the deleted character, plus the whitespace that ends it
\(`first-word-break', 0 at a newline), is no wider than the previous
line's stored slack.  The previous line's own break space is already in
its natural width.  Nil if any input is unknown."
  (let ((fw (face-extra-line-first-word ctx))
        (fb (face-extra-line-first-word-break ctx))
        (px (face-extra-line-edit-px ctx))
        (ps (face-extra-line-prev-slack ctx)))
    (and fw fb px ps (<= (+ (- fw px) fb) ps))))

(defun face-extra--predict-wrap (ctx)
  "Predict the wrap event the pending command will cause, from CTX.
Return `overflow' when a typed character would not fit on the line,
`underflow' when a deletion frees enough room for the first word of the
next line to flow up, `backflow' when a deletion shortens this line's
first word enough to fit on the previous line, else nil (also when an
input is unknown).  `backflow' wins over `underflow': its re-work starts
earlier and covers both.  No safety margin beyond the conservative
stand-in width for an uncached key: lines are justified, so a margin of a
character would predict overflow on a large share of keystrokes.  Pure:
reads only CTX and `this-command'."
  (let ((nat   (face-extra-line-natural ctx))
        (avail (face-extra-line-avail ctx)))
    (when (face-extra--single-edit-p ctx)
      (cond
       ((memq this-command face-extra--insert-commands)
        (let ((px (or (face-extra-line-edit-px ctx)
                      (face-extra-line-edit-px-bound ctx))))
          (and nat avail px (> (+ nat px) avail) 'overflow)))
       ((or (memq this-command face-extra--delete-backward-commands)
            (memq this-command face-extra--delete-forward-commands))
        (let ((px (face-extra-line-edit-px ctx)))
          (cond
           ((face-extra--backflow-p ctx) 'backflow)
           ((and nat avail px (face-extra--underflow-p ctx (- nat px)))
            'underflow))))))))

(defun face-extra--boundary-safe-p (ctx wrap)
  "Non-nil if the pending deletion in CTX cannot move any line boundary.
WRAP is what `face-extra--predict-wrap' returned.  True only for a
single-character, non-whitespace deletion on CTX's own line, with no wrap
predicted and every input of the three predictions known: the line's
`natural', `avail', `edit-px', `next-word' and `break-px' (underflow), and,
when the edit is inside the first word of a continuation line,
`first-word', `first-word-break' and `prev-slack' (backflow).  An unknown
input means \"cannot tell\", which is nil.  Whitespace is excluded: deleting
it can glue two words and change where the line breaks.  Pure."
  (let ((pos (face-extra-line-edit-pos ctx)))
    (and (null wrap)
         (or (memq this-command face-extra--delete-backward-commands)
             (memq this-command face-extra--delete-forward-commands))
         (face-extra--single-edit-p ctx)
         pos (>= pos (point-min)) (< pos (point-max))
         (not (memq (char-after pos) '(?\s ?\t ?\n)))
         (face-extra-line-natural ctx)
         (face-extra-line-avail ctx)
         (face-extra-line-edit-px ctx)
         (face-extra-line-next-word ctx)
         (face-extra-line-break-px ctx)
         (or (not (face-extra-line-first-word-edit ctx))
             (and (face-extra-line-first-word ctx)
                  (face-extra-line-first-word-break ctx)
                  (face-extra-line-prev-slack ctx)))
         t)))

(defun face-extra--update-natural (ctx)
  "Keep the stored natural width current after a single-character edit.
Called from `face-extra--post-command' before the handlers.  Adds the
typed character's width or subtracts the deleted one from the property at
CTX's `beg', and returns the wrap the NEW width implies (`overflow' or
`underflow') or nil.  Does nothing, returning nil, when the width was not
stored, the edit belongs to the previous line, or a width is unknown (an
unusable stored value is removed so nothing predicts from it)."
  (let ((nat (face-extra-line-natural ctx))
        (beg (face-extra-line-beg ctx))
        (ins (memq this-command face-extra--insert-commands)))
    (when (and nat beg (< beg (point-max)) (face-extra--single-edit-p ctx)
               (or ins
                   (memq this-command face-extra--delete-backward-commands)
                   (memq this-command face-extra--delete-forward-commands)))
      (let* ((px (if ins
                     (and (> (point) beg)
                          (face-extra-char-pixel-width (1- (point))))
                   (face-extra-line-edit-px ctx)))
             (new (and px (if ins (+ nat px) (- nat px)))))
        (with-silent-modifications
          (if new
              (put-text-property beg (1+ beg) face-extra-line-natural-prop new)
            (remove-text-properties beg (1+ beg)
                                    (list face-extra-line-natural-prop nil))))
        (and new
             (if ins
                 (and (face-extra-line-avail ctx)
                      (> new (face-extra-line-avail ctx))
                      'overflow)
               (and (face-extra--underflow-p ctx new) 'underflow)))))))

(defun face-extra--run-change-handlers (key ctx wrap)
  "Call every active pass-3 handler registered under KEY with CTX and WRAP.
KEY is `:pre-change' or `:post-change'; WRAP is `overflow', `underflow',
`backflow' or nil.  An error in a handler is reported
with `message' and does not propagate: an error escaping
`pre-command-hook' or `post-command-hook' makes Emacs drop the function
from the hook, which would silently end live justification."
  (dolist (prop (gethash 3 face-extra--pass-order))
    (let* ((entry (gethash (cons prop 3) face-extra--registry))
           (mode  (plist-get entry :mode))
           (fn    (plist-get entry key)))
      (when (and fn mode (symbol-value mode))
        (condition-case-unless-debug err
            (funcall fn ctx wrap)
          (error (message "face-extra: %s handler %S for %S failed: %S"
                          key fn prop err)))))))

(defun face-extra--pre-command ()
  "Dispatch `:pre-change' handlers for registered pass-3 properties.
Added to `pre-command-hook' buffer-locally by
`face-extra--enable-dispatch-pass3'.

Fires only for self-inserting and deletion commands — the cases where a
single keystroke may alter line width and cause a justified line to
overflow before jit-lock can re-measure.  Other commands (navigation,
etc.) are skipped immediately.  For those commands it also arms
`face-extra--post-change-pending' so `face-extra--post-command' runs the
`:post-change' handlers.

Maintains the visual-line cache (see `face-extra-vline-beg' and
`face-extra-vline-next-beg'), then fills the line context from it:
- If point is within [beg, next) the cached line is reused: no
  `vertical-motion' call.
- If point is exactly at `next' (it has just crossed onto the next line,
  typically by typing at the end of a line) that position is the new BOL,
  so only one `vertical-motion' is needed to find the line after it.
- Otherwise both are recomputed with two `vertical-motion' calls.
Under `face-extra-vline-debug' the first two cases are checked against
`vertical-motion'."
  (when (face-extra--typing-command-p this-command)
    (let* ((pt   (point))
           (beg  (face-extra-vline-beg))
           (next (face-extra-vline-next-beg)))
      (when face-extra-vline-debug
        (face-extra--vline-count 'typing))
      (cond
       ;; Hit: point is on the cached line.
       ((and beg next (>= pt beg) (< pt next))
        (when face-extra-vline-debug
          (face-extra--vline-validate "hit")))
       ;; Chain: point sits exactly on the next line's BOL.
       ((and beg next (= pt next))
        (save-excursion
          (let ((fontification-functions nil))
            (vertical-motion 1)
            (face-extra--vline-set pt (point))))
        (when face-extra-vline-debug
          (face-extra--vline-validate "chain")))
       ;; Miss: recompute from scratch.
       (t
        (when face-extra-vline-debug
          (face-extra--vline-count 'miss))
        (save-excursion
          (let ((fontification-functions nil)
                vbeg)
            (vertical-motion 0)
            (setq vbeg (point))
            (vertical-motion 1)
            (face-extra--vline-set vbeg (point))))))
      ;; Plain integers in the context: a handler that edits the buffer must
      ;; not see its positions shift under it, and the post-change handler
      ;; must still see the pre-edit line after a deletion has dropped the
      ;; global cache.
      (let ((ctx (or face-extra--line-ctx
                     (setq face-extra--line-ctx (face-extra--make-line)))))
        (face-extra--fill-line-context ctx
                                       (face-extra-vline-beg)
                                       (face-extra-vline-next-beg))
        (setq face-extra--post-change-pending t)
        (let ((wrap (condition-case-unless-debug err
                        (face-extra--predict-wrap ctx)
                      (error (message "face-extra: wrap prediction failed: %S"
                                      err)
                             nil))))
          (setf (face-extra-line-predicted ctx) wrap
                (face-extra-line-boundary-safe ctx)
                (condition-case-unless-debug nil
                    (face-extra--boundary-safe-p ctx wrap)
                  (error nil)))
          ;; Backflow moves the break on the PREVIOUS line: re-work starts
          ;; there.  One `vertical-motion' -1, paid only when predicted,
          ;; while the buffer still matches CTX.
          (when (eq wrap 'backflow)
            (let ((prev (face-extra-line-prev-beg ctx)))
              (when prev
                (setf (face-extra-line-start-beg ctx) prev))))
          (face-extra--run-change-handlers :pre-change ctx wrap))))))

(defun face-extra--post-command ()
  "Dispatch `:post-change' handlers after a typing command.
Permanent buffer-local `post-command-hook' member, installed by
`face-extra--enable-dispatch-pass3' at depth -50 so it runs before
unrelated post-command hooks, as the one-shot hooks it replaces did.  Does
nothing unless `face-extra--pre-command' armed it.  Handlers receive the
same `face-extra-line' the `:pre-change' handlers saw, with `phase' set to
`post'.  WRAP is the wrap predicted before the edit, else the one the new
natural width implies (`face-extra--update-natural'), which also keeps the
stored width of the edited line current."
  (when face-extra--post-change-pending
    (setq face-extra--post-change-pending nil)
    (let ((ctx face-extra--line-ctx))
      (when ctx
        (setf (face-extra-line-phase ctx) 'post)
        (let* ((found (condition-case-unless-debug err
                          (face-extra--update-natural ctx)
                        (error (message "face-extra: natural update failed: %S"
                                        err)
                               nil)))
               (wrap  (or (face-extra-line-predicted ctx) found)))
          (setq face-extra--last-wrap wrap)
          ;; A wrap moves a line end that the cache still holds: drop it NOW,
          ;; not at the end of the reflow (`face-extra-vline-refresh'), whose
          ;; forced jit-lock reaches the typing narrowing before that.  The
          ;; handlers read CTX, not the cache; the next typing command
          ;; recomputes it.
          (when wrap
            (face-extra-vline-invalidate 'wrap-event))
          (face-extra--run-change-handlers :post-change ctx wrap)
          (face-extra--observe-notify-change ctx wrap))))))

(defun face-extra--vline-validate (why)
  "Compare the visual-line cache with `vertical-motion' at point; repair it.
WHY is a short string naming the cache path being checked (\"hit\" or
\"chain\").  Logs and counts a mismatch, then stores the true line so the
callbacks see correct values.  Debug only: see `face-extra-vline-debug'."
  (let ((pt (point)) tbeg tnext)
    (save-excursion
      (let ((fontification-functions nil))
        (vertical-motion 0)
        (setq tbeg (point))
        (vertical-motion 1)
        (setq tnext (point))))
    (cl-incf face-extra--vline-checks)
    (face-extra--vline-count (intern why))
    (unless (and (eql tbeg (face-extra-vline-beg))
                 (eql tnext (face-extra-vline-next-beg)))
      (cl-incf face-extra--vline-mismatches)
      (message "face-extra vline MISMATCH (%s): cached [%s,%s) true [%d,%d) pt=%d cmd=%s"
               why (face-extra-vline-beg) (face-extra-vline-next-beg)
               tbeg tnext pt this-command)
      (face-extra--vline-set tbeg tnext))))

(defun face-extra--vline-after-change (beg end len)
  "Keep the visual-line cache honest across a buffer change.
Buffer-local `after-change-functions' member.  BEG, END and LEN are the
usual arguments.

Changes that only alter text properties are ignored (see
`face-extra--vline-chars-tick').

The markers already follow ordinary single-character insertion inside
the line.  What they cannot know is when an edit changes which line a
boundary belongs to, so the cache is dropped for:
- any deletion EXCEPT one the pre-change phase judged boundary-safe
  (`face-extra--deletion-kept-p').  A shorter line can pull a word up from
  the next line (the true next BOL moves later than the marker) and a
  shortened first word can move up onto the previous line (the true BOL
  moves earlier); observed live as validator mismatches on backspace.  Both
  are predicted from stored widths (underflow, backflow), so a
  non-whitespace single-character deletion for which no wrap is predicted
  and every input is known keeps the cache.  Insertions do not need this:
  they can only wrap a word DOWN, which the overflow prediction and the
  reflow's `face-extra-vline-refresh' already handle;
- any other change that is not a single-character insertion
  (yank, undo, evil replace, multi-character completion, ...);
- a newline inserted anywhere (splits the line);
- whitespace inserted exactly at a cached boundary (it lands at the END of
  the previous line, but the non-advancing marker stays before it)."
  ;; Text-property-only changes (stamping) report as a replacement of
  ;; `len' = END - BEG characters but leave the chars tick alone: ignore.
  (let ((tick (buffer-chars-modified-tick)))
    (unless (eql tick face-extra--vline-chars-tick)
      (setq face-extra--vline-chars-tick tick)
      (face-extra--vline-after-char-change beg end len))))

(defun face-extra--deletion-kept-p (beg len vb)
  "Non-nil if the deletion of LEN characters at BEG leaves the cache valid.
VB is the cached line's BOL.  True only when this command's pre-change phase
judged exactly this deletion boundary-safe (see
`face-extra--boundary-safe-p'): the line context is still in its `pre'
phase, describes the cached line, and its edit position is BEG.  The
markers have already moved with the deletion."
  (let ((ctx face-extra--line-ctx))
    (and ctx
         face-extra--post-change-pending
         (= len 1)
         (face-extra-line-boundary-safe ctx)
         (eq (face-extra-line-phase ctx) 'pre)
         (eql (face-extra-line-edit-pos ctx) beg)
         (eql (face-extra-line-beg ctx) vb))))

(defun face-extra--vline-after-char-change (beg end len)
  "Handle a real character change BEG END LEN.
See `face-extra--vline-after-change' for the rules."
  (let ((vb (face-extra-vline-beg))
        (vn (face-extra-vline-next-beg)))
    (when (and vb vn)
      (cond
       ;; Single-character insertion.
       ((and (= len 0) (= end (1+ beg)))
        (let ((c (char-after beg)))
          (cond
           ((eq c ?\n)
            (face-extra-vline-invalidate 'after-change-newline))
           ((and (or (= beg vb) (= beg vn))
                 (memq c '(?\s ?\t)))
            (face-extra-vline-invalidate 'after-change-space-at-boundary)))))
       ;; Any deletion: see the docstring of `face-extra--vline-after-change'.
       ((and (= beg end) (> len 0))
        (if (face-extra--deletion-kept-p beg len vb)
            (when face-extra-vline-debug
              (face-extra--vline-count 'delete-kept))
          (face-extra-vline-invalidate 'after-change-delete)))
       (t
        (when face-extra-vline-debug
          (message "face-extra vline: multi-char change beg=%d end=%d len=%d cmd=%s"
                   beg end len this-command))
        (face-extra-vline-invalidate 'after-change-multi))))))

(defun face-extra--enable-dispatch-pass3 ()
  "Register `face-extra--dispatch-pass3' as a jit-lock function.
Also adds `face-extra--pre-command' to `pre-command-hook',
`face-extra--post-command' to `post-command-hook' and
`face-extra--vline-after-change' to `after-change-functions',
buffer-locally.
`jit-lock-register' is buffer-local; this must be called in each buffer
that requires pass-3 dispatch.  Called by `face-extra-mode-require' (via
`face-extra--enable-dispatch') when pass-3 properties exist.  Idempotent."
  (jit-lock-register #'face-extra--dispatch-pass3)
  (add-hook 'pre-command-hook #'face-extra--pre-command nil t)
  (add-hook 'post-command-hook #'face-extra--post-command -50 t)
  (add-hook 'after-change-functions #'face-extra--vline-after-change nil t))

(defun face-extra--disable-dispatch-pass3 ()
  "Unregister `face-extra--dispatch-pass3' from jit-lock in the current buffer.
Also removes the hooks added by `face-extra--enable-dispatch-pass3' and
drops the visual-line cache.
Called by `face-extra-mode-release' when the ref count reaches zero."
  (jit-lock-unregister #'face-extra--dispatch-pass3)
  (remove-hook 'pre-command-hook #'face-extra--pre-command t)
  (remove-hook 'post-command-hook #'face-extra--post-command t)
  (remove-hook 'after-change-functions #'face-extra--vline-after-change t)
  (setq face-extra--post-change-pending nil
        face-extra--line-ctx nil)
  (face-extra-vline-invalidate 'disable))


;;;; ================================================================
;;;; Section 8b — Emergency reset
;;;; ================================================================

(defconst face-extra--reset-overlay-props
  '(display invisible before-string after-string line-prefix wrap-prefix)
  "Overlay properties that mark an overlay as display decoration.
`face-extra-reset-paragraph' deletes overlays wholly inside the
paragraph that carry any of these.")

(defvar face-extra-reset-paragraph-functions nil
  "Abnormal hook run by `face-extra-reset-paragraph' once it has finished.
Each function is called with two arguments, BEG and END, the bounds of
the paragraph that was reset, with the buffer current.  Text properties
in the region have been wiped and the region refontified; display
overlays carrying `display', `invisible', `before-string' etc. wholly
inside it have been deleted.  Packages that render with such overlays
\(e.g. `org-cite-appear-mode') add a buffer-local function here to
rebuild them.  Errors in a function are demoted to messages.")

;;;###autoload
(defun face-extra-reset-paragraph ()
  "Wipe all text properties and display overlays from the paragraph at point.
Then refontify it from scratch.

This is a blunt recovery tool for leftover `display', `line-prefix',
`wrap-prefix', `invisible' and bookkeeping properties.  It:

  1. Computes the paragraph via `face-extra--paragraph-bounds'.
  2. Removes *every* text property in that region
     (`set-text-properties' to nil), including `face', `font-lock-face',
     `fontified', `invisible' (so Org folds in the region are lost) and
     all stamps and hashes owned by org-sty modules.
  3. Deletes overlays wholly inside the region that carry display
     decoration (see `face-extra--reset-overlay-props').
  4. Clears the per-face cache and runs
     `face-extra-invalidate-cache-functions' (char-width cache,
     justify ring, line hashes).
  5. Refontifies the region with `font-lock-ensure' (passes 0–2 run via
     the dispatch advice) and schedules a full pass-3 flush.
  6. Runs `face-extra-reset-paragraph-functions' with the region's
     bounds so overlay-based renderers can rebuild their overlays."
  (interactive)
  (let* ((bounds (face-extra--paragraph-bounds (point) (point)))
         (beg (car bounds))
         (end (cdr bounds)))
    (when (>= beg end)
      ;; Point on a boundary line (blank line, heading, #+keyword):
      ;; fall back to the current logical line.
      (setq beg (line-beginning-position)
            end (min (point-max) (1+ (line-end-position)))))
    (when (>= beg end)
      (user-error "Nothing to reset at point"))
    (let ((inhibit-read-only t)
          (buf (current-buffer))
          (count 0))
      ;; 1 & 2. Wipe text properties.  Silent: no undo, no change hooks,
      ;; buffer stays unmodified.
      (with-silent-modifications
        (set-text-properties beg end nil))
      ;; 3. Delete decorative overlays wholly inside the region.
      (dolist (ov (overlays-in beg end))
        (when (and (>= (overlay-start ov) beg)
                   (<= (overlay-end ov) end)
                   (cl-some (lambda (p) (overlay-get ov p))
                            face-extra--reset-overlay-props))
          (delete-overlay ov)
          (cl-incf count)))
      ;; 4. Drop derived caches (also clears justify ring/hash state).
      (face-extra--invalidate-cache)
      (setq face-extra--pass3-last-flushed-beg nil
            face-extra--pass3-last-flushed-end nil
            face-extra--pass3-force-full t)
      ;; 5. Refontify from scratch, then queue pass 3 (needs settled
      ;; display geometry, so it runs from the idle flush).
      (font-lock-ensure beg end)
      (when (gethash 3 face-extra--pass-order)
        (face-extra--schedule-pass3-flush buf beg end))
      ;; 6. Let overlay-based renderers rebuild what step 3 deleted.
      (with-demoted-errors "face-extra reset hook: %S"
        (run-hook-with-args 'face-extra-reset-paragraph-functions beg end))
      (when (called-interactively-p 'interactive)
        (message "face-extra: reset paragraph %d–%d (%d overlay%s removed)"
                 beg end count (if (= count 1) "" "s")))
      (cons beg end))))

(defvar-local face-extra--reset-tick nil
  "`buffer-chars-modified-tick' recorded before the current command.")

(defun face-extra--reset-pre-command ()
  "Record the buffer modification tick before each command."
  (setq face-extra--reset-tick (buffer-chars-modified-tick)))

(defun face-extra--reset-post-command ()
  "Reset the paragraph(s) around point if RET just edited the buffer.
Fires only when the triggering key was RET or C-j *and* the command
actually changed buffer text, so RET as plain navigation (e.g. in
Evil normal state) is ignored.  Both the paragraph at point (the new
line) and the paragraph containing the preceding line are reset, since
a split or a new paragraph affects both."
  (when (and (memq last-command-event '(?\r ?\n))
             face-extra--reset-tick
             (/= face-extra--reset-tick (buffer-chars-modified-tick)))
    (setq face-extra--reset-tick nil)
    ;; An error escaping `post-command-hook' makes Emacs drop the hook
    ;; function, so swallow everything (e.g. "Nothing to reset" at EOB).
    (condition-case err
        (let* ((prev (and (> (line-beginning-position) (point-min))
                          (1- (line-beginning-position))))
               (bounds (ignore-errors (face-extra-reset-paragraph))))
          (when (and prev
                     (not (and bounds
                               (>= prev (car bounds))
                               (<= prev (cdr bounds)))))
            (save-excursion
              (goto-char prev)
              (ignore-errors (face-extra-reset-paragraph)))))
      (error (message "face-extra-reset-on-return: %S" err)))))

;;;###autoload
(define-minor-mode face-extra-reset-on-return-mode
  "Run `face-extra-reset-paragraph' after RET edits the buffer.
A stop-gap for stale display artefacts left behind when a paragraph
is split or a new one is started.  Resets the paragraph at point and
the one containing the preceding line.  Buffer-local."
  :lighter " FXRet"
  (if face-extra-reset-on-return-mode
      (progn
        (add-hook 'pre-command-hook  #'face-extra--reset-pre-command  nil t)
        (add-hook 'post-command-hook #'face-extra--reset-post-command nil t))
    (remove-hook 'pre-command-hook  #'face-extra--reset-pre-command  t)
    (remove-hook 'post-command-hook #'face-extra--reset-post-command t)
    (setq face-extra--reset-tick nil)))


;;;; ================================================================
;;;; Section 8c — Observation of the realised layout ("pass 4")
;;;; ================================================================
;;
;; Passes 0-3 stamp text; they cannot know what the display engine made of
;; the stamps.  Observation reads that back: the rows of a window after
;; redisplay (how many, how tall, where the text ends) and hands them to
;; registered OBSERVERS.  Pagination (pagination.el) is one; verifiers of
;; the passes (justified rows flush right, spacing present, row counts)
;; can be others.
;;
;; Reading is cheap (`window-lines-pixel-dimensions' and `window-end' are
;; table lookups on the current glyph matrix: measured below 0.01 ms per
;; window), but only valid after a redisplay, so observers run from an
;; idle-0 timer.  Never read the start position of every row per
;; redisplay: `posn-at-x-y' was measured at about 6 ms per row.
;;
;; What triggers a read is the observer's business: `face-extra-observe-
;; request' asks for one.  The core adds a count-based safety net: every
;; N-th change of the buffer's characters requests every attached
;; observer, whether or not a wrap was predicted, since no wrap event does
;; not prove that nothing moved (markup completion changes the width of a
;; run, a face can change a row's height).  Wrap events themselves reach
;; observers through `face-extra-post-change-functions'.

(defcustom face-extra-observe-interval 16
  "Request every attached observer after this many changes of the buffer.
A safety net on top of the observers' own triggers; an observer can
override it with its `:interval' slot."
  :type 'natnum
  :group 'face-extra)

(defvar face-extra-post-change-functions nil
  "Abnormal hook run after each typing command, with CTX and WRAP.
CTX is the `face-extra-line' of the edited line and WRAP is `overflow',
`underflow', `backflow' or nil.  Runs for every typing command that the
pass-3 handlers see (so only in buffers with a pass-3 property enabled),
including those with WRAP nil, so a listener can count events.  An error
in a function is reported and does not propagate.")

(defvar face-extra-observe-read-function #'face-extra--observe-read-window
  "Function that reads a window's rows for observers, or nil if it cannot.
Called with the window.  Replaced by tests, which have no display.")

(cl-defstruct (face-extra-rows (:constructor face-extra--make-rows)
                               (:copier nil))
  "What a window shows, read after a redisplay."
  window                                ; the window read
  start                                 ; `window-start'
  end                                   ; `window-end': end of the last whole row
  bottoms                               ; vector: bottom y of each whole row,
                                        ; from the top of the text area
  exact-last                            ; non-nil if a row ending exactly at
                                        ; the bottom of the text is counted
  trace)                                ; plist of how a slack end was read
                                        ; (see `face-extra--observe-last-trace')

(defun face-extra-rows-count (rows)
  "Return the number of whole rows in ROWS."
  (length (face-extra-rows-bottoms rows)))

(defun face-extra-rows-height (rows)
  "Return the pixel height of the whole rows in ROWS, from the text top."
  (let ((b (face-extra-rows-bottoms rows)))
    (if (zerop (length b)) 0 (aref b (1- (length b))))))

(defvar face-extra--observe-refusals nil
  "The last few reads `face-extra--observe-whole-end' refused, newest first.
Each is a plist: :time :window :n (rows counted) :y :we (`window-end')
:start :posn (position shown at Y) :vm (the start of the screen row that
holds :posn).  For finding out why an observer cannot read a window.")

(defvar face-extra--observe-refusal-count 0
  "Number of reads `face-extra--observe-whole-end' has refused.")

(defvar face-extra--observe-last-trace nil
  "What the last slack-path end read of `face-extra--observe-whole-end' saw.
A plist: :y :posn (position shown at Y) :vm (start of the screen row after
it) :we (`window-end') :start :n.  Copied into the `trace' slot of the
rows, for finding out why such an end disagrees with the window's own.")

(defun face-extra--observe-whole-end (window n y)
  "Return the end of the N whole rows of WINDOW, or nil if it is doubtful.
Y is a pixel y inside the last whole row (its middle), counted from the
top of the window's rows including any tab or header line (that is what
`posn-at-x-y' counts from; measured with a 115 px header line).
`window-end' is the end of the whole rows only when they fill the text
area exactly: with slack below them it includes the partly visible row
after them (measured).  Then the end is where the screen row after the
one holding the position shown at Y starts (`vertical-motion' 1).  A
pixel at the boundary of two rows was tried first: a pixel of error put
it in the last row, and next to hidden (`invisible') lines the position
shown there is not the start of a row, which refused the read.  N is not
used to lay rows out: `window-lines-pixel-dimensions' can list one
buffer row twice (measured), so N is not a row count of the buffer."
  (let* ((we (window-end window))
         (start (window-start window))
         (buf (window-buffer window)))
    (cond
     ((zerop n) start)
     ((>= we (with-current-buffer buf (point-max))) we)
     (t
      (let* ((posn (posn-at-x-y 0 y window))
             (p (and posn (posn-point posn)))
             (p (and (integerp p) (>= p start) (<= p we) p))
             (q (and p (with-current-buffer buf
                         (save-excursion
                           (goto-char p)
                           (and (> (vertical-motion 1 window) 0)
                                (point)))))))
        (setq face-extra--observe-last-trace
              (list :y y :posn p :vm q :we we :start start :n n))
        (or (and q (> q p) (<= q we) q)
            (progn
              (cl-incf face-extra--observe-refusal-count)
              (push (list :time (float-time) :window window :n n :y y
                          :we we :start start
                          :posn (let ((x (posn-at-x-y 0 y window)))
                                  (and x (posn-point x)))
                          :vm q)
                    face-extra--observe-refusals)
              (when (> (length face-extra--observe-refusals) 20)
                (setq face-extra--observe-refusals
                      (cl-subseq face-extra--observe-refusals 0 20)))
              nil)))))))

(defun face-extra--observe-read-window (window)
  "Read WINDOW's rows after a redisplay as a `face-extra-rows', or nil.
Nil when the glyph matrix is not current (inside a command, the frame
invisible, no display), or when the end of the whole rows cannot be
established (`face-extra--observe-whole-end').  Counted rows are the
whole ones: those that end within the text area, including one that ends
exactly at its bottom.
`window-lines-pixel-dimensions' with BODY nil limits itself to the whole
window, so that exactly fitting row is listed as long as something
(a mode line, a divider) follows the text area; `exact-last' says whether
that holds.  `end' is the end of the last whole row, which is
`window-end' only when no partly visible row follows."
  (when (and (window-live-p window)
             (frame-visible-p (window-frame window)))
    (let ((dims (window-lines-pixel-dimensions window)))
      (when dims
        (let* ((tab (window-tab-line-height window))
               (hdr (window-header-line-height window))
               (top (+ tab hdr))
               (body (window-body-height window t))
               (limit (+ top body))
               (skip (+ (if (> tab 0) 1 0) (if (> hdr 0) 1 0)))
               (bottoms nil))
          (catch 'done
            (dolist (d (nthcdr skip dims))
              (if (<= (cdr d) limit)
                  (push (- (cdr d) top) bottoms)
                (throw 'done nil))))
          (setq bottoms (vconcat (nreverse bottoms)))
          (let* ((n (length bottoms))
                 (last (if (zerop n) 0 (aref bottoms (1- n))))
                 (prev (if (< n 2) 0 (aref bottoms (- n 2))))
                 (_ (setq face-extra--observe-last-trace nil))
                 (end (if (<= body last)
                          (window-end window)
                        (face-extra--observe-whole-end
                         window n (+ top (/ (+ prev last) 2))))))
            (when end
              (face-extra--make-rows
               :window window
               :start (window-start window)
               :end end
               :bottoms bottoms
               :exact-last (< limit (window-pixel-height window))
               :trace (and face-extra--observe-last-trace
                           (append face-extra--observe-last-trace
                                   (list :top top :body body :last last
                                         :prev prev)))))))))))

;;;; Observers

(defvar face-extra--observers nil
  "Alist of (NAME . PLIST), the registered observers.")

(defvar face-extra--observe-stats (make-hash-table :test #'equal)
  "Counters: (NAME . COUNTER) -> number.  See `face-extra-observe-stats'.")

(defvar-local face-extra--observe-pending nil
  "Names of the observers asked to run in this buffer.")

(defvar face-extra--observe-buffers nil
  "Buffers with a pending observation.")

(defvar face-extra--observe-timer nil
  "The idle-0 timer that runs pending observations, or nil.")

(defvar-local face-extra--observe-attached nil
  "Names of the observers attached to this buffer's change counting.")

(defvar-local face-extra--observe-events nil
  "Alist (NAME . N): changes counted for each attached observer.")

(defvar-local face-extra--observe-seen-tick nil
  "`buffer-chars-modified-tick' when changes were last counted.")

(defun face-extra-observe-count (name counter)
  "Return the value of COUNTER (a symbol) for the observer NAME, 0 if unset.
Counters: `requests', `runs', `reads', `nil-reads', `retries', `errors',
`events'."
  (gethash (cons name counter) face-extra--observe-stats 0))

(defun face-extra--observe-bump (name counter)
  "Add one to COUNTER of observer NAME."
  (puthash (cons name counter) (1+ (face-extra-observe-count name counter))
           face-extra--observe-stats))

(defun face-extra-observe-stats-reset ()
  "Zero every observer counter."
  (clrhash face-extra--observe-stats))

(defun face-extra-define-observer (name &rest plist)
  "Register the observer NAME, replacing any earlier one.
PLIST keys:
`:mode'      (required) a minor-mode variable; the observer runs only in
             buffers where it is non-nil.
`:function'  (required) called as (FUNCTION KEY WINDOW ROWS) for each
             window it asked for; ROWS is a `face-extra-rows'.  The
             current buffer is the observed buffer.
`:windows'   called with no arguments in the observed buffer, returns the
             windows to read: each a window or a cons (KEY . WINDOW).
             Default: the live windows showing the buffer, KEY nil.
`:interval'  safety-net period in changes (default
             `face-extra-observe-interval')."
  (unless (plist-get plist :mode)
    (error "face-extra-define-observer: :mode is required for %S" name))
  (unless (plist-get plist :function)
    (error "face-extra-define-observer: :function is required for %S" name))
  (setf (alist-get name face-extra--observers) plist)
  name)

(defun face-extra-remove-observer (name)
  "Unregister the observer NAME."
  (setf (alist-get name face-extra--observers nil t) nil))

(defun face-extra--observe-default-windows ()
  "Return the live windows showing the current buffer."
  (get-buffer-window-list (current-buffer) nil t))

(defun face-extra--observe-arm ()
  "Arm the idle-0 timer that runs pending observations."
  (unless (timerp face-extra--observe-timer)
    (setq face-extra--observe-timer
          (run-with-idle-timer 0 nil #'face-extra--observe-run))))

(defun face-extra-observe-request (name &optional buffer)
  "Ask observer NAME to read the windows of BUFFER (default current).
The read happens from an idle-0 timer, after the redisplay.  Requests
for an observer already pending are merged."
  (when (assq name face-extra--observers)
    (with-current-buffer (or buffer (current-buffer))
      (face-extra--observe-bump name 'requests)
      (cl-pushnew name face-extra--observe-pending)
      (cl-pushnew (current-buffer) face-extra--observe-buffers)
      (face-extra--observe-arm))))

(defun face-extra-observe-run-now (name)
  "Run observer NAME in the current buffer immediately.
Reads each window the observer asks for and calls its function.  Only
meaningful right after a redisplay.  An error is reported and counted.
Return non-nil if some window could not be read (its matrix was not
current), so the caller may try again later."
  (let* ((obs (alist-get name face-extra--observers))
         (mode (plist-get obs :mode))
         (unread nil))
    (when (and obs (boundp mode) (symbol-value mode))
      (face-extra--observe-bump name 'runs)
      (dolist (item (funcall (or (plist-get obs :windows)
                                 #'face-extra--observe-default-windows)))
        (let* ((key (and (consp item) (car item)))
               (window (if (consp item) (cdr item) item))
               (rows (funcall face-extra-observe-read-function window)))
          (if (null rows)
              (progn (setq unread t)
                     (face-extra--observe-bump name 'nil-reads))
            (face-extra--observe-bump name 'reads)
            (condition-case-unless-debug err
                (funcall (plist-get obs :function) key window rows)
              (error
               (face-extra--observe-bump name 'errors)
               (message "face-extra: observer %S failed: %S" name err)))))))
    unread))

(defcustom face-extra-observe-retries 8
  "How many times an observation is tried again when a window is unreadable.
Right after the redisplay that placed a window, its glyph matrix may not
be current yet (the idle-0 timer ran first); the read then returns nil
and is retried every `face-extra-observe-retry-delay' seconds of idle."
  :type 'natnum
  :group 'face-extra)

(defcustom face-extra-observe-retry-delay 0.05
  "Seconds of idle before an unreadable observation is retried."
  :type 'number
  :group 'face-extra)

(defvar-local face-extra--observe-tries nil
  "Alist (NAME . N): retries made so far for the observers of this buffer.")

(defun face-extra--observe-retry (buf name)
  "Idle-timer function: request observer NAME again in BUF."
  (when (buffer-live-p buf)
    (face-extra-observe-request name buf)))

(defun face-extra--observe-run ()
  "Run the pending observations; idle-0 timer function.
An observer that could not read some window is asked again after
`face-extra-observe-retry-delay', at most `face-extra-observe-retries'
times in a row."
  (setq face-extra--observe-timer nil)
  (let ((buffers (nreverse face-extra--observe-buffers)))
    (setq face-extra--observe-buffers nil)
    (dolist (buf buffers)
      (when (buffer-live-p buf)
        (with-current-buffer buf
          (let ((names (nreverse face-extra--observe-pending)))
            (setq face-extra--observe-pending nil)
            (dolist (name names)
              (if (not (face-extra-observe-run-now name))
                  (setf (alist-get name face-extra--observe-tries nil t) nil)
                (let ((n (or (alist-get name face-extra--observe-tries) 0)))
                  (if (>= n face-extra-observe-retries)
                      (setf (alist-get name face-extra--observe-tries nil t)
                            nil)
                    (setf (alist-get name face-extra--observe-tries) (1+ n))
                    (face-extra--observe-bump name 'retries)
                    (run-with-idle-timer face-extra-observe-retry-delay nil
                                         #'face-extra--observe-retry
                                         buf name)))))))))))

;;;; Counting changes: the safety net

(defun face-extra-observe-event (name)
  "Count one change for observer NAME in this buffer; request it on the Nth.
N is the observer's `:interval' or `face-extra-observe-interval'."
  (let* ((obs (alist-get name face-extra--observers))
         (n (1+ (or (alist-get name face-extra--observe-events) 0)))
         (interval (max 1 (or (plist-get obs :interval)
                              face-extra-observe-interval))))
    (setf (alist-get name face-extra--observe-events) n)
    (face-extra--observe-bump name 'events)
    (when (zerop (mod n interval))
      (face-extra-observe-request name))))

(defun face-extra--observe-post-command ()
  "Count a change for each attached observer if the text changed."
  (let ((tick (buffer-chars-modified-tick)))
    (unless (eql tick face-extra--observe-seen-tick)
      (setq face-extra--observe-seen-tick tick)
      (dolist (name face-extra--observe-attached)
        (face-extra-observe-event name)))))

(defun face-extra-observe-attach (name)
  "Count changes of the current buffer for observer NAME (safety net).
Adds a buffer-local `post-command-hook' function; idempotent."
  (cl-pushnew name face-extra--observe-attached)
  (setq face-extra--observe-seen-tick (buffer-chars-modified-tick))
  (add-hook 'post-command-hook #'face-extra--observe-post-command 90 t))

(defun face-extra-observe-detach (name)
  "Stop counting changes of the current buffer for observer NAME."
  (setq face-extra--observe-attached (delq name face-extra--observe-attached)
        face-extra--observe-events
        (assq-delete-all name face-extra--observe-events)
        face-extra--observe-pending
        (delq name face-extra--observe-pending))
  (unless face-extra--observe-attached
    (remove-hook 'post-command-hook #'face-extra--observe-post-command t)))

(defun face-extra--observe-notify-change (ctx wrap)
  "Run `face-extra-post-change-functions' with CTX and WRAP, guarded."
  (when face-extra-post-change-functions
    (condition-case-unless-debug err
        (run-hook-with-args 'face-extra-post-change-functions ctx wrap)
      (error (message "face-extra: post-change listener failed: %S" err)))))

;;;; Debugging

(defun face-extra-observe-dump (&optional window)
  "Read WINDOW (default the selected one) and show what observers see.
Needs a current redisplay, so it reports nil rows when called from a
command that has not finished displaying."
  (interactive)
  (let* ((w (or window (selected-window)))
         (rows (funcall face-extra-observe-read-function w)))
    (message "face-extra rows: %s; observers: %s"
             (if (null rows)
                 "nil (matrix not current)"
               (let ((b (face-extra-rows-bottoms rows)))
                 (format "start=%d end=%d rows=%d height=%d exact-last=%s last=%S"
                         (face-extra-rows-start rows) (face-extra-rows-end rows)
                         (length b) (face-extra-rows-height rows)
                         (face-extra-rows-exact-last rows)
                         (append (and (> (length b) 3) (list '...))
                                 (last (append b nil) 3)))))
             (mapconcat
              (lambda (o)
                (let ((n (car o)))
                  (format "%s req=%d runs=%d reads=%d nil=%d err=%d"
                          n
                          (face-extra-observe-count n 'requests)
                          (face-extra-observe-count n 'runs)
                          (face-extra-observe-count n 'reads)
                          (face-extra-observe-count n 'nil-reads)
                          (face-extra-observe-count n 'errors))))
              face-extra--observers "; "))))


;;;; ================================================================
;;;; Section 9 — Load-time dispatch wiring
;;;; ================================================================
;;
;; The dispatch advice is installed once at load time, globally and permanently.
;; The buffer-local `face-extra-mode' guard makes it a cheap no-op in
;; inactive buffers.  `jit-lock-register' cannot be made buffer-local via
;; advice; pass-3 is registered per-buffer by `face-extra-mode-require'.

(advice-add 'font-lock-fontify-keywords-region :after #'face-extra--dispatch)
(advice-add 'font-lock-ensure :after #'face-extra--after-ensure)
(add-hook 'window-scroll-functions #'face-extra--window-scroll)
(add-hook 'window-selection-change-functions #'face-extra--window-selected)


;;;; ================================================================
;;;; TEMPORARY — live-test helpers (delete when the line-context work is done)
;;;; ================================================================
;;
;; Interactive commands for the live test routine, so it does not depend on
;; `M-:' history.  They change no behaviour unless run.  Remove this section
;; once the debug traces (`text-align--debug-delete', the vline validator)
;; are retired.

(defun face-extra-debug-setup ()
  "TEMPORARY: switch on the live-test debug traces in this buffer.
Sets `face-extra-vline-debug' and `text-align--debug-delete', zeroes the
visual-line counters, and echoes the resulting state.  Read the counters
with (message \"%S\" face-extra--vline-stats)."
  (interactive)
  (setq face-extra-vline-debug t)
  (when (boundp 'text-align--debug-delete)
    (set 'text-align--debug-delete t))
  (face-extra-vline-stats-reset)
  (message "jd setup: vline-debug=%s debug-delete=%s text-align-mode=%s fboundp-warm=%s"
           face-extra-vline-debug
           (and (boundp 'text-align--debug-delete)
                (symbol-value 'text-align--debug-delete))
           (bound-and-true-p text-align-mode)
           (fboundp 'text-align-debug-warm-paragraph)))

(defun face-extra-debug-mark (label)
  "TEMPORARY: put a \"=== LABEL (pt=N)\" separator in *Messages* and the log.
The log is `face-extra-chain-log-file', when set.  Also makes sure the
sampled checks are on in this buffer: if `face-extra-chain-sample' is not a
positive integer (nil, or `t' by mistake) it is set to 5 here.  The line
says which value the checks run with."
  (interactive "sLabel: ")
  (unless (and (natnump face-extra-chain-sample)
               (> face-extra-chain-sample 0))
    (setq-local face-extra-chain-sample 5))
  (let ((line (format "=== %s (pt=%d, sample=%d)"
                      label (point) face-extra-chain-sample)))
    (message "%s" line)
    (face-extra--chain-log line)))

(defun face-extra-debug-unit-check ()
  "TEMPORARY: measure what `(space :width 4)' is worth for three faces.
Displays a scratch buffer in the selected window with this buffer's
`face-remapping-alist', compares `ab' with and without a `line-prefix' of
`(space :width 4)' for `default', `body' and `org-quote', and echoes
`unit-check2 fcw=... ((FACE :ab W :prefix-px PX) ...)'.  The window and
buffer are restored.  Result so far: PX is 36 for all three faces at any
text scale, i.e. one unit is `frame-char-width'."
  (interactive)
  (let* ((fra face-remapping-alist)
         (win (selected-window))
         (buf (get-buffer-create " *unit*"))
         (res nil))
    (save-window-excursion
      (set-window-buffer win buf)
      (with-current-buffer buf
        (setq-local face-remapping-alist fra)
        (dolist (face '(default body org-quote))
          (erase-buffer)
          (insert (propertize "ab" 'face face))
          (let ((w0 (car (window-text-pixel-size win 1 3 2000))))
            (erase-buffer)
            (insert (propertize "ab" 'face face
                                'line-prefix '(space :width 4)))
            (push (list face :ab w0
                        :prefix-px (- (car (window-text-pixel-size
                                            win 1 3 2000))
                                      w0))
                  res)))))
    (kill-buffer buf)
    (message "unit-check2 fcw=%s %S" (frame-char-width) (nreverse res))))


(provide 'face-extra)
;;; face-extra.el ends here
