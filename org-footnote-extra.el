;;; org-footnote-extra.el --- Enhanced footnote placement and rendering -*- lexical-binding: t -*-

;; Author: Brad
;; Keywords: org, convenience, wp
;; Version: 0.1.0
;; Package-Requires: ((emacs "27.1") (cl-lib "0.5") (org "9.5")
;;                   (face-extra "0.1.0") (body-face "0.1.0")
;;                   (horizontal-layout "0.1.0"))
;; URL: https://github.com/bradmont/org-sty.el

;;; Commentary:

;; Extends Org's footnote machinery with a third definition-placement
;; strategy — "right after the paragraph" — alongside Org's built-in
;; document-section and chapter-section modes.
;;
;; PLACEMENT STRATEGY
;; ------------------
;; Org's `org-footnote-section' controls where new definitions go:
;;
;;   "Footnotes"    — collected under a dedicated heading (Org default)
;;   nil            — end of current outline section (before next heading)
;;   "*paragraph*"  — immediately after the paragraph containing the
;;                    reference (this library's extension)
;;
;; Set `org-footnote-section' to "*paragraph*" to activate paragraph
;; placement.  All other values are passed through to Org unchanged.
;;
;; When "*paragraph*" is active, an :around advice on
;; `org-footnote-create-definition' intercepts the call, temporarily
;; binds `org-footnote-section' to nil (so Org's cond takes the local
;; branch), and shadows `org-footnote--goto-local-insertion-point' with
;; `org-footnote-extra--paragraph-insertion-point' via `cl-letf'.  The
;; rest of `org-footnote-create-definition' (blank-line logic, label
;; insertion, return value) runs unmodified.
;;
;; RENDERING  (forthcoming)
;; ------------------------
;; `org-footnote-extra-mode' will eventually also:
;;   - [fn:N] references in body text are rendered as raised, small-caps
;;     markers (hiding the [fn: and ] delimiters) via font-lock display
;;     properties and the `org-footnote-extra-reference' face.
;;   - Apply a dedicated `org-footnote-extra-body' face to definition
;;     paragraphs so they render at a smaller size with single spacing
;;     and justified alignment, distinct from body text.

;;; Code:

(require 'cl-lib)
(require 'org-footnote)
(require 'face-extra)
(require 'body-face)
(require 'variable-spacing)
(require 'horizontal-layout)

;;;; ----------------------------------------------------------------
;;;; Group and faces
;;;; ----------------------------------------------------------------

(defgroup org-footnote-extra nil
  "Enhanced footnote placement and rendering for Org mode."
  :group 'org-footnote)

(defface org-footnote-extra-body
  '((t :inherit default))
  "Face for footnote definition paragraphs in `org-footnote-extra-mode'.

Intended to be styled smaller than body text — e.g. 10 pt with single
spacing and justified alignment — so footnote definitions are visually
distinct from main paragraph content.  The default simply inherits
`default' as a neutral starting point; customise to taste."
  :group 'org-footnote-extra)

(defface org-footnote-extra-reference
  '((t :height 1.2))
  "Face for footnote reference markers in body text.

Applied to the label portion of `[fn:N]' references after the `[fn:'
prefix and `]' suffix are hidden via display properties.  Sets the label to 1.2× the inherited (floor) size — the `org-footnote'
remap chains through `body', so the effective size is relative to
the floor face, not body text.  Raise 0.5 lifts it to roughly cap-height.  The vertical raise is applied separately as
a `display' \\='(raise 0.7) property.  (`:raise' is not a valid face
attribute; see AGENTS.md for planned face-extra support.)
Inherits color, weight, and family from `org-footnote'."
  :group 'org-footnote-extra)

(defface org-footnote-extra-definition-label
  '((t :height 0.8))
  "Face for the number that starts a footnote definition.
Smaller than `org-footnote-extra-reference' on purpose: a raised glyph
adds its raise to the ascent of its row, so a number at 1.2x size raised
0.3 makes the first row of every definition taller than the rest and
shows as a gap between consecutive footnotes.  At this size and
`org-footnote-extra-definition-raise' the number stays within the ascent
of the text beside it."
  :group 'org-footnote-extra)

(defcustom org-footnote-extra-definition-raise 0.2
  "Raise of the definition label, as a fraction of its own font height.
Passed as `(raise N)' in the `display' property of the label.  The
raise is added to the ascent of the row, so keep it small enough that
the label does not extend above the text beside it."
  :type 'number
  :group 'org-footnote-extra)

;;;; ----------------------------------------------------------------
;;;; Paragraph insertion point helpers
;;;; ----------------------------------------------------------------

(defun org-footnote-extra--para-beg (pos)
  "Return the start of the paragraph containing POS.
A paragraph begins on the line following the nearest preceding blank
line, or at `point-min' if none exists."
  (save-excursion
    (goto-char pos)
    (if (re-search-backward "^[ \t]*$" nil t)
        (progn (forward-line 1) (point))
      (point-min))))

(defun org-footnote-extra--prev-ref-label (ref-pos para-beg)
  "Return the label of the footnote reference just before REF-POS.
Searches backward within the paragraph bounded by PARA-BEG.  Returns
nil when REF-POS is the first reference in the paragraph.

Only matches named references `[fn:LABEL]'; anonymous `[fn::]' inline
footnotes are ignored, as are definitions at the start of a line.

When called from `org-footnote-create-definition', REF-POS is the
position just after the newly inserted reference's closing `]', so the
first backward search finds the new reference itself (`match-end' ==
REF-POS).  In that case we search once more to find the actual
preceding reference."
  (save-excursion
    (goto-char ref-pos)
    (when (re-search-backward "\\[fn:\\([-_[:word:]]+\\)\\]" para-beg t)
      (if (= (match-end 0) ref-pos)
          ;; Found the newly inserted reference itself; search again.
          (when (re-search-backward "\\[fn:\\([-_[:word:]]+\\)\\]" para-beg t)
            (match-string 1))
        (match-string 1)))))

(defun org-footnote-extra--goto-para-end ()
  "Move point to the insertion position at the end of the current paragraph.
Stops at the first blank line OR the first heading (`^\\*'), whichever
comes first.  For a blank line, advances one line past it so that
`org-back-over-empty-lines' sees count=1 (no extra \\n inserted).  For
a heading, positions at its start so that `org-back-over-empty-lines'
sees count=0 and inserts the required separator \\n automatically."
  (if (re-search-forward "^[ \t]*$\\|^\\*" nil t)
      (if (eq (char-after (match-beginning 0)) ?*)
          (goto-char (match-beginning 0))   ; heading: sit before it
        (forward-line 1))                   ; blank line: advance past it
    (goto-char (point-max))
    (unless (bolp) (insert "\n"))))

(defun org-footnote-extra--para-end (pos)
  "Return the buffer position of the start of the definitions block for POS.
This is the first line after the paragraph's trailing blank line, or
the heading that immediately follows the paragraph if there is no
blank line.  Used to anchor forward searches for existing definitions."
  (save-excursion
    (goto-char pos)
    (if (re-search-forward "^[ \t]*$\\|^\\*" nil t)
        (if (eq (char-after (match-beginning 0)) ?*)
            (match-beginning 0)
          (progn (forward-line 1) (point)))
      (point-max))))

(defun org-footnote-extra--after-def (label search-from)
  "Return the buffer position just after the definition of LABEL.
Searches forward from SEARCH-FROM for `^[fn:LABEL]', then advances to
the blank line or next definition that ends it, and returns the position
one line past that so that `org-back-over-empty-lines' sees count=1.
Returns nil if the definition is not found."
  (save-excursion
    (goto-char search-from)
    (when (re-search-forward
           (concat "^\\[fn:" (regexp-quote label) "\\]") nil t)
      (if (re-search-forward "^[ \t]*$\\|^\\[fn:" nil t)
          (goto-char (match-beginning 0))
        (goto-char (point-max)))
      (skip-chars-backward " \r\t\n")
      (forward-line 2)  ;; one line to blank, one past it → count=1 on back-over
      (point))))

;;;; ----------------------------------------------------------------
;;;; Paragraph insertion point
;;;; ----------------------------------------------------------------

(defun org-footnote-extra--paragraph-insertion-point ()
  "Position point for a new footnote definition in document order.

Called as a replacement for `org-footnote--goto-local-insertion-point'
inside `org-footnote-create-definition' (which runs inside
`org-with-wide-buffer', so point is at the reference location).

Strategy:
  1. If there is a footnote reference immediately before the new one in
     the same paragraph, insert the new definition right after that
     reference's existing definition — preserving document order even
     when footnotes are added between existing ones.
  2. Otherwise (first reference in the paragraph), insert before any
     existing definitions by positioning at the paragraph's blank line.

In both cases the position is chosen so that `org-back-over-empty-lines'
returns 1 (one blank line seen), suppressing the extra separator `\\n'
that `org-footnote-create-definition' would otherwise prepend."
  (let* ((ref-pos   (point))
         (para-beg  (org-footnote-extra--para-beg ref-pos))
         (prev-label (org-footnote-extra--prev-ref-label ref-pos para-beg)))
    (if prev-label
        ;; Case 1: preceding reference exists — insert after its definition.
        (let* ((para-end (org-footnote-extra--para-end ref-pos))
               (after-def (org-footnote-extra--after-def prev-label para-end)))
          (if after-def
              (goto-char after-def)
            ;; Preceding definition not in buffer yet: fall back to para end.
            (goto-char para-end)))
      ;; Case 2: first reference in paragraph — go to start of definitions block.
      (goto-char ref-pos)
      (org-footnote-extra--goto-para-end))))

;;;; ----------------------------------------------------------------
;;;; Advice on org-footnote-create-definition
;;;; ----------------------------------------------------------------

(defun org-footnote-extra--around-create-definition (orig-fn label)
  "Intercept `org-footnote-create-definition' for the \"*paragraph*\" strategy.

When `org-footnote-section' is \"*paragraph*\", binds it to nil so
Org's internal dispatch takes the local-insertion branch, and shadows
`org-footnote--goto-local-insertion-point' with
`org-footnote-extra--paragraph-insertion-point' for the duration of
the call via `cl-letf'.  All other values of `org-footnote-section'
are passed through to ORIG-FN without modification."
  (if (equal org-footnote-section "*paragraph*")
      (let ((org-footnote-section nil))
        (cl-letf (((symbol-function 'org-footnote--goto-local-insertion-point)
                   #'org-footnote-extra--paragraph-insertion-point))
          (funcall orig-fn label)))
    (funcall orig-fn label)))

;;;; ----------------------------------------------------------------
;;;; Styling — font-lock, spacing, alignment
;;;; ----------------------------------------------------------------

(defvar-local org-footnote-extra--remap-cookie nil
  "Cookie from `face-remap-add-relative' for the `org-footnote' body remap.
Installed by `org-footnote-extra--install-styling' when
`variable-spacing-mode' is already active; removed on mode disable.")

(defvar-local org-footnote-extra--face-extra-cookies nil
  "List of cookies from `face-extra-add-relative' for footnote properties.
Installed by `org-footnote-extra--install-styling'; removed on disable.")

;;;; ----------------------------------------------------------------
;;;; Reference superscript rendering
;;;; ----------------------------------------------------------------

(defconst org-footnote-extra--ref-re
  "\\(\\[fn:\\)\\([-_[:word:]]+\\)\\(\\]\\)"
  "Regexp matching a named footnote reference (not a definition or inline).
Group 1: `[fn:'  — hidden via `display' \"\".
Group 2: the label — displayed with `org-footnote-extra-reference' face.
Group 3: `]'     — hidden via `display' \"\".")

(defconst org-footnote-extra--ref-prop 'org-footnote-extra--ref
  "Marker text-property set on reference spans for cleanup.")

(defun org-footnote-extra--fontify-references (limit)
  "Font-lock matcher: apply superscript display to footnote references.
Searches forward to LIMIT for `org-footnote-extra--ref-re', skipping
any match whose `[' is at the beginning of a line (those are definitions,
not references).  For each reference found, hides the `[fn:' prefix and
`]' suffix via `display' \"\" properties and applies
`org-footnote-extra-reference' face to the label.

Returns t if a match was found (font-lock protocol), nil otherwise.
The match data is left pointing at the full match so the caller can
use `(0 nil)' as a no-op highlighter — all actual highlighting is done
here as a side effect."
  (catch 'found
    (while (re-search-forward org-footnote-extra--ref-re limit t)
      (let ((mbeg (match-beginning 0))
            (pfx-beg  (match-beginning 1)) (pfx-end  (match-end 1))
            (lbl-beg  (match-beginning 2)) (lbl-end  (match-end 2))
            (sfx-beg  (match-beginning 3)) (sfx-end  (match-end 3)))
        ;; Skip definition lines: `[' at column 0 is a definition.
        (unless (= mbeg (line-beginning-position))
          ;; Hide [fn:
          (put-text-property pfx-beg pfx-end 'invisible t)
          (put-text-property pfx-beg pfx-end org-footnote-extra--ref-prop t)
          ;; Style the label as a superscript.  Use add-face-text-property
          ;; so our face appends to the list rather than replacing it
          ;; (Org's own org-activate-footnote-links also uses add-face-text-property).
          (add-face-text-property lbl-beg lbl-end 'org-footnote-extra-reference)
          ;; `:raise' is not a face attribute — apply it as a display spec.
          (put-text-property lbl-beg lbl-end 'display '(raise 0.3))
          (put-text-property lbl-beg lbl-end org-footnote-extra--ref-prop t)
          ;; Hide ]
          (put-text-property sfx-beg sfx-end 'invisible t)
          (put-text-property sfx-beg sfx-end org-footnote-extra--ref-prop t)
          ;; Mark multiline just in case a reference ever spans a line.
          (put-text-property mbeg sfx-end 'font-lock-multiline t)
          (throw 'found t))))
    nil))

(defun org-footnote-extra--clear-reference-display (beg end)
  "Remove superscript display properties from reference spans in BEG..END.
Only touches positions marked with `org-footnote-extra--ref-prop' to
avoid disturbing `display' properties set by other packages.
Does not remove `face' properties; those belong to font-lock and will
be cleaned up naturally on the next refontification."
  (with-silent-modifications
    (let ((pos beg))
      (while (< pos end)
        (let ((next (next-single-property-change pos org-footnote-extra--ref-prop
                                                 nil end)))
          (when (get-text-property pos org-footnote-extra--ref-prop)
            (remove-text-properties pos next
                                    (list 'invisible nil
                                          'display nil
                                          org-footnote-extra--ref-prop nil
                                          'font-lock-multiline nil)))
          (setq pos (or next end)))))))

(defconst org-footnote-extra--ref-font-lock-keywords
  ;; The matcher function does all the work (display, face, marker properties).
  ;; The highlighter `(0 (progn ... nil))' returns nil so font-lock sets no
  ;; face on the match — the face was already applied inside the matcher.
  `((org-footnote-extra--fontify-references (0 (progn nil))))
  "Font-lock keyword invoking `org-footnote-extra--fontify-references'.
The matcher function applies all display and face properties as side
effects; the `(0 (progn nil))' highlighter is a no-op (returns nil,
so font-lock leaves the face property untouched).")

;;;; ----------------------------------------------------------------
;;;; Definition label styling
;;;; ----------------------------------------------------------------

(defun org-footnote-extra--fontify-definitions (limit)
  "Font-lock matcher: render definition labels as superscripts.
Searches forward to LIMIT for `org-footnote-extra--ref-re', firing only
when the match is at the beginning of a line (definition label, not an
inline reference).  Hides `[fn:' and `]' via `display' \"\"; applies
`org-footnote-extra-definition-label' face and `display' (raise
`org-footnote-extra-definition-raise') to the label: smaller than an
inline reference, so the first row of a definition is not taller than
the others.  The space character
following `]' in the buffer acts as the label/body separator."
  (catch 'found
    (while (re-search-forward org-footnote-extra--ref-re limit t)
      (let ((mbeg (match-beginning 0))
            (pfx-beg (match-beginning 1)) (pfx-end (match-end 1))
            (lbl-beg (match-beginning 2)) (lbl-end (match-end 2))
            (sfx-beg (match-beginning 3)) (sfx-end (match-end 3)))
        (when (= mbeg (line-beginning-position))
          ;; Hide [fn: prefix.
          (put-text-property pfx-beg pfx-end 'invisible t)
          (put-text-property pfx-beg pfx-end org-footnote-extra--ref-prop t)
          ;; Raise and shrink the label.
          (add-face-text-property lbl-beg lbl-end
                                  'org-footnote-extra-definition-label)
          (put-text-property lbl-beg lbl-end 'display
                             `(raise ,org-footnote-extra-definition-raise))
          (put-text-property lbl-beg lbl-end org-footnote-extra--ref-prop t)
          ;; Replace ] with a stretch gap so body text always aligns
          ;; with the left-margin column regardless of label width.
          ;; ] is char 93 (not ?\s) so justify's space-ring builder never
          ;; collects it — the gap is stable across justify passes.
          ;; The actual space char after ] is hidden so it too is excluded
          ;; from justify and the alignment never varies.
          ;; Suppress line-prefix on this line so pass-2 margin-left only
          ;; applies wrap-prefix here; the gap ensures body text aligns.
          ;; The whole label `[fn:N]' is marked, not just its first
          ;; character: `[fn:' is invisible, so redisplay starts the row at
          ;; the first VISIBLE character and takes `line-prefix' from
          ;; there.  With only the `[' suppressed the margin prefix on the
          ;; label's digits was displayed (measured: the label row started
          ;; one margin to the right and its text 9 px further than
          ;; `window-text-pixel-size' says), so the justify stamp, which
          ;; measures without it, left the row too wide and the last word
          ;; wrapped down (the one-word overflow on definition rows).
          (put-text-property mbeg sfx-end
                             horizontal-layout-suppress-line-prefix t)
          (put-text-property mbeg (1+ mbeg) org-footnote-extra--ref-prop t)
          ;; The gap is `(space :align-to COL)', COL being the column the
          ;; continuation lines start at: the left margin plus any hanging
          ;; indent, in the same canonical character widths pass 2 puts in
          ;; `wrap-prefix' as `(space :width COL)'.  Both resolve against
          ;; the same column unit, so the first line's text lines up with
          ;; the wrapped lines whatever the label's width, and nothing is
          ;; measured.  (It used to be `(space :width (PX))' with PX =
          ;; hang - label measured by `window-text-pixel-size' on
          ;; `(selected-window)'.  That measured the wrong buffer whenever
          ;; another window was selected, and was unstable while an
          ;; `org-cite-appear' overlay changed the line's width.)
          (let* ((left (face-extra--resolve-property
                        'org-footnote 'horizontal-layout-margin-left))
                 (hang (face-extra--resolve-property
                        'org-footnote 'horizontal-layout-hanging-wrap))
                 (col  (+ (if (numberp left) left 0)
                          (if (numberp hang) hang 0))))
            (put-text-property sfx-beg sfx-end
                               'display (if (> col 0)
                                            `(space :align-to ,col)
                                          '(space :width 1)))
            (put-text-property sfx-beg sfx-end org-footnote-extra--ref-prop t)
            ;; Hide the space after ] so it doesn't participate in justify.
            (let ((sp-pos sfx-end))
              (when (and (< sp-pos (point-max))
                         (= (char-after sp-pos) ?\s))
                (put-text-property sp-pos (1+ sp-pos) 'invisible t)
                (put-text-property sp-pos (1+ sp-pos)
                                   org-footnote-extra--ref-prop t))))
          (throw 'found t))))
    nil))

(defconst org-footnote-extra--def-font-lock-keywords
  `((org-footnote-extra--fontify-definitions (0 (progn nil))))
  "Font-lock keyword rendering definition labels as superscripts.
`[fn:' and the post-label space are hidden; `]' is replaced with a
`(space :align-to COL)' stretch so body text aligns with the
hanging-indent column.")

;;;; ----------------------------------------------------------------
;;;; Definition body font-lock keyword
;;;; ----------------------------------------------------------------

(defun org-footnote-extra--fontify-def-body (limit)
  "Font-lock matcher: stamp `org-footnote' on footnote definition body text.
Searches forward to LIMIT for a definition label at BOL (matched via
`org-footnote-definition-re'), then stamps `org-footnote' (prepended)
on all body text: the rest of the label line plus every continuation
line.  A continuation line is any non-blank line that does not begin a
new `[fn:' definition and is not an Org heading (`*').  Stamping stops
at the first blank line, new definition, or heading encountered.

Sets `font-lock-multiline' across the whole block so jit-lock
refontifies it as a unit when any line in it changes.

Returns t if a match was found (font-lock protocol); the match data is
left as `org-footnote-definition-re' last matched, and the
`(0 (progn nil))' highlighter in `org-footnote-extra--font-lock-keywords'
is a no-op — all stamping is done here as a side effect."
  (catch 'found
    (while (re-search-forward org-footnote-definition-re limit t)
      ;; `org-footnote-definition-re' has a BOL anchor; match-end 0 is just
      ;; after the closing `]' of the label.
      (let* ((block-beg  (match-beginning 0))
             (first-body (match-end 0))
             (block-end  (line-end-position)))
        ;; Extend block-end over non-blank continuation lines.
        ;; Intentionally not bounded by LIMIT: font-lock matchers may stamp
        ;; text properties beyond the chunk boundary, and doing so here
        ;; ensures font-lock-multiline covers the full block on first
        ;; fontification even when the chunk boundary falls mid-block.
        ;; Without this, a font-lock-flush (e.g. triggered by face-extra
        ;; cache invalidation) can split the label line into one chunk and
        ;; continuation lines into another; the second chunk finds no
        ;; definition label and never stamps org-footnote on those lines.
        (save-excursion
          (forward-line 1)
          (while (and (not (eobp))
                      (not (looking-at "^[ \t]*$"))
                      (not (looking-at "^\\[fn:"))
                      (not (looking-at "^\\*")))
            (setq block-end (line-end-position))
            (forward-line 1)))
        ;; Stamp org-footnote on body text from after `]' to end of block.
        ;; The `[fn:N]' label span is intentionally excluded — left to
        ;; `org-activate-footnote-links' to avoid face duplication that
        ;; caused hanging-wrap double-application.
        (when (< first-body (point-max))
          (add-face-text-property first-body (min block-end (point-max))
                                  'org-footnote))
        ;; Mark the full block as multiline so jit-lock treats it as one unit.
        (put-text-property block-beg (min (1+ block-end) (point-max))
                           'font-lock-multiline t)
        (throw 'found t)))
    nil))

(defconst org-footnote-extra--font-lock-keywords
  `((org-footnote-extra--fontify-def-body (0 (progn nil))))
  "Font-lock keywords stamping `org-footnote' on footnote definition body text.
Uses `org-footnote-extra--fontify-def-body' as the matcher, which stamps
`org-footnote' on the rest of the label line and all continuation lines
(non-blank lines that are not a new `[fn:' definition or heading).
Sets `font-lock-multiline' across the full block so jit-lock refontifies
it as a unit when any line changes.
The `[fn:N]' label span is left to `org-activate-footnote-links' alone,
avoiding the face duplication that caused hanging-wrap double-application.")

(defun org-footnote-extra--install-styling ()
  "Install font-lock keywords, face remap, and face-extra properties."
  ;; 1a. Superscript display on reference markers.
  (font-lock-add-keywords nil org-footnote-extra--ref-font-lock-keywords t)
  ;; 1b. Hide [fn: and ] delimiters on definition labels.
  (font-lock-add-keywords nil org-footnote-extra--def-font-lock-keywords t)
  ;; 1c. Stamp org-footnote across entire definition lines.
  (font-lock-add-keywords nil org-footnote-extra--font-lock-keywords t)
  ;; 2. Register org-footnote as a content face buffer-locally so
  ;;    `face-extra--org-explicit-face-p' returns t for it and
  ;;    body is not stamped over definition text.
  (setq-local body-face-org-content-faces
              (cons 'org-footnote body-face-org-content-faces))
  ;; 3. `variable-spacing-mode' installs content-face remaps at enable
  ;;    time, before this mode exists.  Install the (:inherit body)
  ;;    remap for org-footnote now so it scales with body text.
  (when (bound-and-true-p variable-spacing-mode)
    (setq org-footnote-extra--remap-cookie
          (face-remap-add-relative 'org-footnote :inherit 'body)))
  ;; 4. Justify definition lines.  Spacing ratio is intentionally not
  ;;    set here — it is the style config's responsibility (e.g. via
  ;;    :variable-spacing-ratio in :faces) so that the config can
  ;;    suppress or override spacing without fighting a hard-coded default.
  (setq org-footnote-extra--face-extra-cookies
        (list (face-extra-add-relative 'org-footnote
                                       'text-align 'justify)))
  (font-lock-flush))

(defun org-footnote-extra--uninstall-styling ()
  "Remove font-lock keywords, face remap, and face-extra properties."
  (font-lock-remove-keywords nil org-footnote-extra--ref-font-lock-keywords)
  (font-lock-remove-keywords nil org-footnote-extra--def-font-lock-keywords)
  (org-footnote-extra--clear-reference-display (point-min) (point-max))
  (font-lock-remove-keywords nil org-footnote-extra--font-lock-keywords)
  (setq-local body-face-org-content-faces
              (delq 'org-footnote body-face-org-content-faces))
  (when org-footnote-extra--remap-cookie
    (face-remap-remove-relative org-footnote-extra--remap-cookie)
    (setq org-footnote-extra--remap-cookie nil))
  (dolist (cookie org-footnote-extra--face-extra-cookies)
    (face-extra-remove cookie))
  (setq org-footnote-extra--face-extra-cookies nil)
  (font-lock-flush))

;;;; ----------------------------------------------------------------
;;;; Minor mode
;;;; ----------------------------------------------------------------

;;;###autoload
(define-minor-mode org-footnote-extra-mode
  "Enhanced footnote placement and rendering for Org buffers.

When enabled:

PLACEMENT — advises `org-footnote-create-definition' to support the
\"*paragraph*\" placement strategy: set `org-footnote-section' to the
string \"*paragraph*\" and new footnote definitions will be placed
immediately after the paragraph containing their reference, rather than
at the end of the section or under a document-level heading.  The other
two standard strategies (nil and \"Footnotes\") continue to work as
usual.

REFERENCE RENDERING — `[fn:N]' references in body text are displayed
as raised, small superscript markers by hiding the `[fn:' and `]'
delimiters and applying `org-footnote-extra-reference' face to the
label.  The underlying text is unchanged."
  :lighter " FnX"
  (if org-footnote-extra-mode
      (progn
        (advice-add 'org-footnote-create-definition :around
                    #'org-footnote-extra--around-create-definition)
        (advice-add 'kill-ring-save :around
                    #'org-footnote-extra--kill-ring-save-advice)
        (advice-add 'kill-region :around
                    #'org-footnote-extra--kill-region-advice)
        (org-footnote-extra--install-styling))
    (advice-remove 'org-footnote-create-definition
                   #'org-footnote-extra--around-create-definition)
    (advice-remove 'kill-ring-save
                   #'org-footnote-extra--kill-ring-save-advice)
    (advice-remove 'kill-region
                   #'org-footnote-extra--kill-region-advice)
    (org-footnote-extra--uninstall-styling)))

;;;; ----------------------------------------------------------------
;;;; Copy / cut with footnotes
;;;; ----------------------------------------------------------------

(defun org-footnote-extra--refs-in-string (text)
  "Return a list of unique footnote labels referenced in TEXT.
Only named references `[fn:KEY]' are collected; anonymous inline
footnotes `[fn::]' and definition lines (BOL `[fn:') are ignored."
  (let (labels)
    (with-temp-buffer
      (insert text)
      (goto-char (point-min))
      (while (re-search-forward "\\[fn:\\([-_[:word:]]+\\)\\]" nil t)
        (let ((label (match-string 1)))
          ;; Skip definitions (match beginning at column 0).
          (unless (= (match-beginning 0) (line-beginning-position))
            (cl-pushnew label labels :test #'equal)))))
    (nreverse labels)))

(defun org-footnote-extra--ref-count-in-buffer (label)
  "Count the number of non-definition references to LABEL in the buffer.
Searches the whole buffer, ignoring narrowing."
  (org-with-wide-buffer
   (goto-char (point-min))
   (let ((re (format "\\[fn:%s\\]" (regexp-quote label)))
         (count 0))
     (while (re-search-forward re nil t)
       ;; Skip definition lines (BOL).
       (unless (= (match-beginning 0) (line-beginning-position))
         (cl-incf count)))
     count)))

(defun org-footnote-extra--splice-definitions (text)
  "Replace named footnote references in TEXT with inline definitions.
For each `[fn:KEY]' reference found in TEXT, looks up the definition of
KEY in the current buffer (using `org-footnote-get-definition') and
rewrites the reference as `[fn:: DEFINITION-TEXT]'.

Returns the transformed string.  References whose definitions cannot be
found in the buffer are left as-is (the reference is not converted)."
  (let ((labels (org-footnote-extra--refs-in-string text)))
    (dolist (label labels)
      (let* ((def-info (org-footnote-get-definition label))
             (def-text (nth 3 def-info)))
        (when def-text
          (setq text
                (replace-regexp-in-string
                 (format "\\[fn:%s\\]" (regexp-quote label))
                 (format "[fn:: %s]" def-text)
                 text
                 nil   ; do not use regexp
                 t))))) ; literal replacement
    text))

(defun org-footnote-extra--delete-orphaned-definitions (labels-before-cut beg end)
  "Delete definitions whose sole reference was in the just-cut region.
LABELS-BEFORE-CUT is the list of labels that were referenced in the cut
region.  BEG and END delimit the region that has already been removed
from the buffer (used only for documentation; the region is already gone).

For each label in LABELS-BEFORE-CUT, counts remaining references in the
buffer.  If none remain, deletes the definition via
`org-footnote-delete-definitions'."
  (ignore beg end) ; region already removed; kept for call-site clarity
  (dolist (label labels-before-cut)
    (when (zerop (org-footnote-extra--ref-count-in-buffer label))
      (org-footnote-delete-definitions label))))

(defun org-footnote-extra--kill-ring-save-advice (orig-fn beg end &rest args)
  "Advice for `kill-ring-save': splice footnote definitions into kill text.
When `org-footnote-extra-mode' is active and the buffer is in Org mode,
replaces named `[fn:KEY]' references in the copied text with their
inline `[fn:: DEFINITION]' equivalents so the definition travels with
the text into the kill ring.  The buffer is not modified."
  (if (and org-footnote-extra-mode (derived-mode-p 'org-mode))
      (let ((new-text (org-footnote-extra--splice-definitions
                       (buffer-substring-no-properties beg end))))
        ;; Call orig first so region deactivation and the echo-area
        ;; message happen normally; then replace its kill-ring entry.
        (apply orig-fn beg end args)
        (when (and kill-ring new-text)
          (setcar kill-ring new-text)))
    (apply orig-fn beg end args)))

(defun org-footnote-extra--kill-region-advice (orig-fn beg end &rest args)
  "Advice for `kill-region': splice footnote definitions, then tidy source.
When `org-footnote-extra-mode' is active and the buffer is in Org mode:
1. Collects labels referenced in BEG..END before deletion.
2. Transforms references to inline definitions in the kill-ring text.
3. Calls the original `kill-region' to perform the actual deletion.
4. Deletes the definition block for any label that now has zero remaining
   references in the source buffer."
  (if (and org-footnote-extra-mode (derived-mode-p 'org-mode))
      (let* ((text     (buffer-substring-no-properties beg end))
             (labels   (org-footnote-extra--refs-in-string text))
             (new-text (org-footnote-extra--splice-definitions text)))
        ;; Replace what goes into the kill ring with the spliced version.
        ;; We do this by pre-loading the kill ring entry, then calling
        ;; orig with a read-only region trick — but the simplest approach
        ;; is to call orig (which kills the region), then replace the car
        ;; of kill-ring.
        (apply orig-fn beg end args)
        ;; Splice definitions into the just-added kill-ring entry.
        (when (and kill-ring new-text (not (equal (car kill-ring) new-text)))
          (setcar kill-ring new-text))
        ;; Remove definitions whose only reference was in the cut region.
        (org-footnote-extra--delete-orphaned-definitions labels beg end))
    (apply orig-fn beg end args)))

;;;; ----------------------------------------------------------------
;;;; Sort and migration
;;;; ----------------------------------------------------------------

(defun org-footnote-extra--sort-insertion-point (scan-from insert-before)
  "Position point for a definition insertion.
SCAN-FROM is the first line after the paragraph's blank line: where to
look for any definitions already inserted in this sort pass.
INSERT-BEFORE is where to place the definition when none have been
inserted yet — typically the blank line's own `\\n' so the definition
lands before the trailing blank line rather than after it.

Walks forward from SCAN-FROM over `[fn:]' definition lines only
(blank lines stop the walk — they mark the end of the block) and
positions after the last one found, or at INSERT-BEFORE if none."
  (let ((prev-def-end
         (save-excursion
           (goto-char scan-from)
           (let (last-end)
             (while (looking-at "\\[fn:[-_[:word:]]+\\]")
               (setq last-end (line-beginning-position 2))
               (forward-line 1))
             last-end))))
    (goto-char (or prev-def-end insert-before))))

;;;###autoload
(defun org-footnote-extra--delete-section (name)
  "Delete the outline section with heading NAME and its content.
Unlike `org-footnote--clear-footnote-section', does not recreate the
section afterward.  Does nothing if no heading named NAME exists."
  (org-with-wide-buffer
   (goto-char (point-min))
   (when (re-search-forward
          (format "^\\*+[ \t]+%s[ \t]*$" (regexp-quote name))
          nil t)
     (let ((beg (match-beginning 0)))
       (org-end-of-subtree t t)
       (delete-region beg (point))))))

(defun org-footnote-extra-sort ()
  "Move all footnote definitions to just after their reference paragraphs.

Collects all non-inline definitions in document order, deletes them,
cleans up any now-empty footnote-section heading, and reinserts each
definition immediately after the paragraph containing its reference —
maintaining the order of references within each paragraph.

This is the paragraph-placement equivalent of `org-footnote-sort'.
For a full inline-to-paragraph migration, use `org-footnote-extra-migrate'."
  (interactive)
  (org-preserve-local-variables
   (let* ((references  (org-footnote--collect-references))
          (definitions (org-footnote--collect-definitions 'delete))
          (total        (length (cl-remove-if (lambda (c) (nth 3 c)) references)))
          (count        0))
     ;; Remove any leftover footnote-section heading (empty after deletion).
     ;; When org-footnote-section is "*paragraph*", definitions may have
     ;; come from a "Footnotes" section created by org-footnote-normalize
     ;; during a migrate call — clean that up too.
     (let ((section (cond
                     ((equal org-footnote-section "*paragraph*") "Footnotes")
                     ((and org-footnote-section
                           (not (equal org-footnote-section "*paragraph*")))
                      org-footnote-section))))
       (when section
         (org-footnote-extra--delete-section section)))
     (org-with-wide-buffer
      (let (inserted)
        (dolist (cell references)
          (let ((label  (car cell))
                (refpos (marker-position (nth 1 cell)))
                (inline (nth 3 cell)))
            (unless (or (member label inserted) inline)
              (push label inserted)
              (cl-incf count)
              (message "org-footnote-extra: placing [fn:%s] (%d/%d)…"
                       label count total)
              (goto-char refpos)
              (let* ((scan-from (org-footnote-extra--para-end refpos))
                     ;; Insert before the trailing blank line, not after it.
                     ;; Blank-line case: scan-from follows \n\n (para-end \n
                     ;; + blank \n), so (1- scan-from) is the blank \n.
                     ;; Heading / EOB case: only one \n before scan-from —
                     ;; insert at scan-from (before the heading or at EOB).
                     (insert-before
                      (if (and (> scan-from 1)
                               (eq (char-before scan-from) ?\n)
                               (> (1- scan-from) 0)
                               (eq (char-after (- scan-from 2)) ?\n))
                          (1- scan-from)
                        scan-from)))
                (org-footnote-extra--sort-insertion-point scan-from insert-before)
                (let ((def-text (or (cdr (assoc label definitions))
                                    (format "[fn:%s] DEFINITION NOT FOUND." label))))
                  (insert def-text "\n\n\n")
                  ;; Collapse any run of 4+ newlines introduced by inserting
                  ;; "\n\n\n" immediately before an existing blank line.
                  ;; Preserve exactly \n\n\n (two blank lines) after this
                  ;; definition so Org's element parser sees its separator
                  ;; `^([ \t]*\n){2,}' and does not absorb the following
                  ;; paragraph into the footnote body.
                  (save-excursion
                    (backward-char (+ (length def-text) 3))
                    (while (re-search-forward "\n\n\n\n+" nil t)
                      (replace-match "\n\n\n")))))))))))))

;;;###autoload
(defun org-footnote-extra--fix-normalize-newlines ()
  "Ensure every footnote definition block ends with two blank lines.

Org's element parser (`org-element--footnote-separator') terminates a
footnote definition at two or more consecutive blank lines, i.e. the
regexp `^\\([ \t]*\\n\\)\\{2,\\}'.  A single blank line is NOT a
separator — the following paragraph is absorbed into the footnote body
on export.

This function walks the buffer finding each definition block's terminal
line (the last `[fn:]' line before a non-definition continuation) and
ensures exactly two blank lines follow it.  Does NOT insert blank lines
between consecutive `[fn:]' definitions — those terminate each other
via the `^\\[fn:' branch of the separator regexp.  Collapses any
accidental runs of 4+ newlines back down to three."
  (org-with-wide-buffer
   (goto-char (point-min))
   (while (re-search-forward "^\\[fn:[-_[:word:]]+\\]" nil t)
     ;; Advance past this definition's body (continuation lines that are
     ;; non-blank, not a new [fn:], and not a heading).
     (while (and (not (eobp))
                 (progn (forward-line 1)
                        (not (or (looking-at "^[ \t]*$")
                                 (looking-at "^\\[fn:")
                                 (looking-at "^\\*")
                                 (eobp))))))
     ;; Point is now on: blank line, next [fn:] def, heading, or EOB.
     ;; Only act at a real non-def continuation — headings and paragraphs.
     ;; Skip if we're at another [fn:] (same block, no separator needed).
     (unless (or (eobp) (looking-at "^\\[fn:"))
       (cond
        ;; Exactly one blank line present — need a second one.
        ((and (looking-at "^[ \t]*$")
              (save-excursion (forward-line 1)
                              (not (looking-at "^[ \t]*$"))))
         (insert "\n"))
        ;; No blank line at all (heading or paragraph immediately follows).
        ((not (looking-at "^[ \t]*$"))
         (insert "\n\n")))))
   ;; Collapse accidental runs of 4+ newlines back to three.
   (goto-char (point-min))
   (while (re-search-forward "\n\n\n\n+" nil t)
     (replace-match "\n\n\n"))))

;;;###autoload
(defun org-footnote-extra-migrate ()
  "Convert all inline footnotes to numbered paragraph-local definitions.

Runs `org-footnote-normalize' with standard \"Footnotes\" section
placement to assign sequential [fn:N] labels and extract all inline
`[fn::...]' and `[fn:LABEL:...]' definitions, then runs
`org-footnote-extra-sort' to move each definition to immediately after
the paragraph containing its reference.

Note: `org-footnote-normalize' inserts each definition with only a
single trailing newline, which causes Org's exporter to absorb the
following paragraph into the footnote body.  `org-footnote-extra-sort'
inserts with double newlines and therefore corrects this; the normalize
step's output is thrown away by sort (it deletes the temporary Footnotes
section before reinserting).  `org-footnote-extra--fix-normalize-newlines'
is called defensively to guard against any edge case where sort does not
fully cover the normalize output."
  (interactive)
  (message "org-footnote-extra: normalizing footnotes…")
  ;; Normalize into a temporary Footnotes section regardless of the
  ;; current org-footnote-section setting (which may be "*paragraph*").
  (let ((org-footnote-section "Footnotes"))
    (org-footnote-normalize))
  (org-footnote-extra-sort)
  ;; Guard: ensure every definition block ends with a blank line.
  (org-footnote-extra--fix-normalize-newlines)
  (message "org-footnote-extra: done."))

(provide 'org-footnote-extra)
;;; org-footnote-extra.el ends here
