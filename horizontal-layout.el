;;; horizontal-layout.el --- Synthetic face properties for horizontal text layout -*- lexical-binding: t; -*-

;; Author: Brad
;; Keywords: faces, display, wp
;; Version: 0.1.0
;; Package-Requires: ((emacs "27.1") (cl-lib "0.5") (face-extra "0.1.0"))
;; URL: https://github.com/bradmont/org-sty.el

;;; Commentary:

;; !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!
;; NEVER USE `string-pixel-width' IN THIS FILE.
;;
;; `string-pixel-width' opens a temp buffer and measures using the GLOBAL
;; default face — it does NOT see the buffer-local face-remapping-alist.
;; In WP buffers, variable-spacing-mode remaps faces so body text renders
;; in a completely different font (e.g. Times New Roman) than the global
;; default (e.g. Iosevka Aile).  Any measurement via `string-pixel-width'
;; will be silently wrong, producing inflated or deflated pixel values
;; that corrupt justification, margin, and alignment calculations.
;;
;; ALWAYS measure from a live buffer position using:
;;   (window-text-pixel-size win pos (1+ pos) large-x-limit)
;; or for a range:
;;   (window-text-pixel-size win beg end large-x-limit)
;;
;; These see the actual face-remapping-alist in the current buffer and
;; return the true rendered pixel widths.
;; !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!

;; `horizontal-layout' provides synthetic face properties for horizontal
;; text placement, implemented as a face-extra pass-2 plugin.
;;
;; Currently supported properties:
;;
;;   `horizontal-layout-margin-left'
;;     Left indent in pixels.  Applied as `line-prefix'/`wrap-prefix'
;;     display specs on every character of matching spans.
;;
;; Properties are attached to faces via the face-extra API:
;;
;;   ;; Buffer-local (per-document, typical case):
;;   (face-extra-add-relative 'org-quote 'horizontal-layout-margin-left 40)
;;
;;   ;; Global (all buffers):
;;   (face-extra-add 'org-quote 'horizontal-layout-margin-left 40)
;;
;; Or declared in an org-sty style plist under :faces:
;;
;;   :faces ((org-quote . (:horizontal-layout-margin-left 40)))
;;
;; Enable the minor mode to ensure dispatch is active:
;;
;;   (horizontal-layout-mode 1)
;;
;; Or wire it in via org-sty's :eval key.
;;
;; Pass-1/pass-2 composition
;; ─────────────────────────
;; `variable-spacing--apply-ratio' (pass 1) writes `line-prefix' as
;; `(space :width 0 :height (Npx))'.  `horizontal-layout--apply-margin-left'
;; (pass 2) runs after pass 1 is complete (guaranteed by face-extra's pass
;; ordering), reads the existing `:height' from `line-prefix', and writes a
;; composed spec `(space :width Mpx :height (Npx))' that preserves vertical
;; rhythm while adding the horizontal offset.  `horizontal-layout-clear' is
;; the inverse: it strips `:width' and restores the height-only spec, or
;; removes the property entirely if no height component was present.
;;
;; Right margin
;; ────────────
;; Right margin (controlling where word-wrap occurs) requires window-level
;; intervention — Emacs has no `line-suffix' text property.  Per-face right
;; margin via text properties is not feasible; right-side control belongs at
;; the window/frame level (e.g. `olivetti-mode').  Only left margin is
;; implemented here.

;;; Code:

(require 'cl-lib)
(require 'face-extra)


;;;; ================================================================
;;;; Section 1 — Sentinel and internal helpers
;;;; ================================================================

(defconst horizontal-layout--prop 'horizontal-layout--margin
  "Sentinel text property marking spans styled by `horizontal-layout-mode'.
Used by `horizontal-layout-clear' to remove exactly this package's
display properties without disturbing Org's or other packages' uses of
`line-prefix'/`wrap-prefix'.")

(defconst horizontal-layout-suppress-line-prefix 'horizontal-layout-suppress-line-prefix
  "Text property that suppresses `line-prefix' stamping by `margin-left'.
When set at a buffer position, `horizontal-layout--apply-margin-left'
skips the `line-prefix' put for that position while still stamping
`wrap-prefix'.  Set by callers that need the left-margin indent to apply
only to wrapped continuations, not to the first visual line — e.g. the
label line of a footnote definition, where the label glyph sits at
column zero and the body text hangs via the wrap-prefix.")

(defconst horizontal-layout--right-prop 'horizontal-layout--right
  "Overlay property key for right-margin after-string overlays.
Set on overlays created by `horizontal-layout--apply-margin-right-pass3'.
Used by `horizontal-layout-clear' to find and remove these overlays.")

(defface horizontal-layout-margin-face
  '((t :underline nil :overline nil :strike-through nil :box nil
       :inverse-video nil))
  "Face applied to margin spacers produced by `horizontal-layout-mode'.
Explicitly clears decoration attributes (underline, overline,
strike-through, box, inverse-video) so that overlay faces from
flyspell, flycheck, or similar packages do not bleed their decorations
into the left-margin blank space."
  :group 'horizontal-layout)

(defun horizontal-layout--compose-prefix (width existing-prefix)
  "Return a propertized display string for a margin spacer of WIDTH.

WIDTH is the left margin in canonical character widths — a number N
means N times the width of a space character in the current font.  This
unit scales naturally with `text-scale-mode'.

EXISTING-PREFIX is the current `line-prefix' text-property value at a
position — expected to be a `(space ...)' spec written by
`variable-spacing--apply-ratio' in pass 1, or nil if pass 1 did not
run at this position.

If EXISTING-PREFIX carries a `:height' component it is preserved in the
returned spec so that vertical rhythm is not disturbed.  If WIDTH is
0 or nil, returns nil (no prefix needed).

The spacer is returned as a propertized string carrying both the display
spec and `horizontal-layout-margin-face', which suppresses underline,
overline, strike-through and other decorations.  This prevents overlay
faces from flyspell, flycheck, etc. from bleeding their decorations into
the blank margin area.

This implements the pass-1/pass-2 composition contract:
  pass 1 writes  (space :width 0  :height (Npx))
  pass 2 returns propertized string with (space :width W  :height (Npx))"
  (when (and (numberp width) (> width 0))
    (let* ((spec0  (horizontal-layout--unwrap-spec existing-prefix))
           (height (and spec0 (plist-get (cdr spec0) :height)))
           (spec   (if height
                       `(space :width ,width :height ,height)
                     `(space :width ,width))))
      (propertize " " 'display spec 'face 'horizontal-layout-margin-face))))

(defun horizontal-layout--block-start-p (beg)
  "Return non-nil if BEG is the first content character of a hidden block.

`org-block-appear-mode' hides the #+begin_ delimiter line including its
trailing \\n.  That \\n belongs to the `org-block-begin-line' face span,
not to the content face span, so the content span starts at the first
real content character (BEG).

When that \\n is invisible the screen line technically starts at the
hidden `#' of #+begin_, not at BEG.  BEG is not the screen-line-start
character even though it is the first visible character on the line, so
`line-prefix' on BEG does not fire.  An overlay `before-string' on BEG
fires unconditionally and appears as the leading visible content on that
screen line, providing the desired indent.

Detection: the character immediately before BEG is an invisible \\n."
  (and (> beg (point-min))
       (eq (char-before beg) ?\n)
       (get-text-property (1- beg) 'invisible)))

(defun horizontal-layout--unwrap-spec (prefix)
  "Return the `(space ...)' display spec from PREFIX, however it is stored.
PREFIX may be a raw `(space ...)' list (pass-1 form) or a propertized
string carrying `display' (pass-2 form).  Returns nil when PREFIX has
no recognisable space spec."
  (cond
   ((and (consp prefix) (eq (car prefix) 'space)) prefix)
   ((stringp prefix) (get-text-property 0 'display prefix))
   (t nil)))

(defun horizontal-layout--strip-width (prefix)
  "Return PREFIX with the `:width' component zeroed, or nil.

Used by `horizontal-layout-clear' to restore the pass-1 height-only
spacer after removing the horizontal offset.  Returns nil if PREFIX
carries no `:height' (meaning there was no pass-1 spacer to restore)."
  (let ((spec (horizontal-layout--unwrap-spec prefix)))
    (and spec
         (let ((height (plist-get (cdr spec) :height)))
           (and height
                (propertize " " 'display `(space :width 0 :height ,height)
                            'face 'horizontal-layout-margin-face))))))


;;;; ================================================================
;;;; Section 2 — Public clear API
;;;; ================================================================

;;;###autoload
(defun horizontal-layout-clear (&optional beg end)
  "Remove horizontal-layout margin display properties from BEG..END.
Defaults to the whole buffer.  Restores any pass-1 height-only
`line-prefix'/`wrap-prefix' spacer that was present before the margin
was applied; removes the property entirely if no height component was
present."
  (interactive (if (use-region-p)
                   (list (region-beginning) (region-end))
                 (list nil nil)))
  (let* ((beg (or beg (point-min)))
         (end (or end (point-max)))
         (pos beg))
    (with-silent-modifications
      (while (< pos end)
        (let ((next (or (next-single-property-change
                         pos horizontal-layout--prop nil end)
                        end)))
          (when (get-text-property pos horizontal-layout--prop)
            (let* ((lp       (get-text-property pos 'line-prefix))
                   (restored (horizontal-layout--strip-width lp)))
              (if restored
                  (progn
                    (put-text-property pos next 'line-prefix  restored)
                    (put-text-property pos next 'wrap-prefix  restored))
                (remove-text-properties pos next '(line-prefix nil
                                                   wrap-prefix nil))))
            (remove-text-properties pos next
                                    (list horizontal-layout--prop nil)))
          (setq pos next)))
    ;; Remove block-start indent overlays in the range.
    (dolist (ov (overlays-in beg end))
      (when (overlay-get ov horizontal-layout--prop)
        (delete-overlay ov)))
    ;; Remove right-margin after-string overlays.
    (dolist (ov (overlays-in beg end))
      (when (overlay-get ov horizontal-layout--right-prop)
        (delete-overlay ov))))
  ;; Clear hanging-wrap stamps (separate marker, separate pass).
  (horizontal-layout--clear-hang-region beg end)))


;;;; ================================================================
;;;; Section 3 — Apply and clear callbacks for face-extra
;;;; ================================================================

(defun horizontal-layout--apply-margin-left (beg end value)
  "Apply a left-margin character-width spacer for VALUE on BEG..END.

VALUE is the left margin width in canonical character widths (N = N ×
space-char width, scales with `text-scale-mode').  Called once per span
by the face-extra inline dispatcher.

Stale margins are cleared before re-application.  For each character
position within BEG..END, the existing `line-prefix' (from pass 1) is
read and its `:height' preserved in the composed spec.  See
`horizontal-layout--compose-prefix'.

Block-start detection: when the character immediately before BEG is an
invisible \\n (hidden by `org-block-appear-mode'), BEG is not at a
screen-line start when the block is hidden, so `line-prefix' on BEG
would not fire.  An overlay `before-string' is used instead: it fires
unconditionally and appears as the leading visible content on the screen
line.  BEG is excluded from the `line-prefix' loop to avoid double-indent
when the block is revealed.  All other characters — including \\n
characters that separate paragraphs within the block — receive
`line-prefix' normally.

Mode guard enforced by dispatcher via :mode \\='horizontal-layout-mode."
  ;; Mode guard enforced by dispatcher via :mode 'horizontal-layout-mode.
  (with-silent-modifications
    (horizontal-layout-clear beg end)
    (let ((width value))
      (when (and (numberp width) (> width 0))
            ;; Detect block-start: the char immediately before beg is an
            ;; invisible \n (hidden by org-block-appear).  In that case beg
            ;; is not at a screen-line start when the block is hidden, so
            ;; line-prefix on beg would not fire.  Use an overlay
            ;; before-string instead: it fires unconditionally and appears
            ;; as the leading visible content on the screen line.  When the
            ;; block is revealed the before-string still fires correctly, so
            ;; we do NOT also set line-prefix on beg (that would
            ;; double-indent when revealed).
            (let ((block-start-p (horizontal-layout--block-start-p beg)))
              (when (and block-start-p (< beg end))
                ;; Overlay before-string inherits background from the
                ;; adjacent character (e.g. org-verse/org-quote tint) —
                ;; standard Emacs behaviour for overlay strings.
                ;; line-prefix on other lines does not share this: it falls
                ;; through to `default' and shows the page background.
                ;; Bake the default background explicitly into the face spec
                ;; so the first-line indent matches the rest of the margin.
                (let* ((page-bg (face-background 'default nil 'default))
                       (bg-face `((:background ,page-bg)
                                  horizontal-layout-margin-face))
                       (ov      (make-overlay beg (1+ beg))))
                  (overlay-put ov horizontal-layout--prop t)
                  (overlay-put ov 'before-string
                               (propertize " "
                                           'display `(space :width ,width)
                                           'face bg-face))))
              ;; Walk from beg+1 (block-start) or beg (regular span).
              (let ((pos (if block-start-p (1+ beg) beg)))
                (while (< pos end)
                  (let* ((next     (min end
                                        (or (next-single-property-change
                                             pos 'line-prefix nil end)
                                            end)
                                        ;; Also break at suppress-property
                                        ;; boundaries so the suppress on the
                                        ;; label-line `[' only skips line-prefix
                                        ;; for that one char; subsequent BOLs
                                        ;; (continuation lines) are processed
                                        ;; separately and receive line-prefix.
                                        (or (next-single-property-change
                                             pos
                                             horizontal-layout-suppress-line-prefix
                                             nil end)
                                            end)))
                         (existing (get-text-property pos 'line-prefix))
                         (prefix   (horizontal-layout--compose-prefix
                                    width existing)))
                    (when prefix
                      (unless (get-text-property pos
                                                 horizontal-layout-suppress-line-prefix)
                        (put-text-property pos next 'line-prefix prefix))
                      (put-text-property pos next 'wrap-prefix  prefix)
                      (put-text-property pos next
                                         horizontal-layout--prop t))
                    (setq pos next)))))))))

(defun horizontal-layout--clear-margin-left (_cookie)
  "No-op `:clear' callback for `horizontal-layout-margin-left'.
Per-buffer text properties are cleaned up by `horizontal-layout-clear'
on mode disable or the next dispatch cycle."
  nil)


;;;; ================================================================
;;;; Section 3a-ii — Hanging wrap (pass 2)
;;;; ================================================================
;;
;; `horizontal-layout-hanging-wrap' sets ONLY `wrap-prefix' (never
;; `line-prefix'), adding the hang width on top of whatever width
;; `margin-left' has already placed in `wrap-prefix'.  The result is:
;;
;;   line-prefix  = (space :width left        :height H)  ; first-line
;;   wrap-prefix  = (space :width left + hang :height H)  ; continuations
;;
;; This produces a hanging indent: the first line of a paragraph starts
;; at `left', while wrapped continuation lines are indented by an
;; additional `hang' character-widths.
;;
;; Typical use — footnote definitions, where the superscript label sits
;; in the `hang' gutter and continuation lines align with the body text:
;;
;;   ¹ First sentence of the footnote, which might
;;     wrap onto this continuation line.
;;
;; The `:clear' callback is a no-op; `horizontal-layout-clear' cleans
;; up via a separate pass over `horizontal-layout--hang-prop' markers.

(defconst horizontal-layout--hang-prop 'horizontal-layout--hang
  "Marker text-property set on positions where a hanging wrap was stamped.
Used by `horizontal-layout-clear' to find and restore those positions.")

(defun horizontal-layout--apply-hanging-wrap (beg end value)
  "Apply hanging-wrap for VALUE on BEG..END: widen wrap-prefix, leave line-prefix.
VALUE is the extra indent width for continuation lines in canonical
character widths.  Called once per span by the face-extra inline
dispatcher.  Runs after `horizontal-layout-margin-left' (pass 2), so
`wrap-prefix' already carries the left-margin width; this adds VALUE on
top of it.
Mode guard enforced by dispatcher via :mode \\='horizontal-layout-mode."
  (with-silent-modifications
    (horizontal-layout--clear-hang-region beg end)
    (when (and (numberp value) (> value 0))
      (let ((pos beg))
        (while (< pos end)
          (let* ((next     (min end (or (next-single-property-change
                                         pos 'wrap-prefix nil end)
                                        end)))
                 (existing (horizontal-layout--unwrap-spec
                            (get-text-property pos 'wrap-prefix)))
                 (cur-w    (or (and existing
                                    (plist-get (cdr existing) :width))
                               0))
                 (height   (and existing
                                (plist-get (cdr existing) :height)))
                 (new-w    (+ cur-w value))
                 (spec     (if height
                               `(space :width ,new-w :height ,height)
                             `(space :width ,new-w)))
                 (prefix   (propertize " " 'display spec
                                       'face 'horizontal-layout-margin-face)))
            (put-text-property pos next 'wrap-prefix prefix)
            (put-text-property pos next horizontal-layout--hang-prop t)
            (setq pos next)))))))



(defun horizontal-layout--clear-hang-region (beg end)
  "Remove hanging-wrap stamps from wrap-prefix in BEG..END.
Restores wrap-prefix to match line-prefix (removing the hang addition),
or removes it if line-prefix is absent."
  (with-silent-modifications
    (let ((pos beg))
      (while (< pos end)
        (let ((next (or (next-single-property-change
                         pos horizontal-layout--hang-prop nil end)
                        end)))
          (when (get-text-property pos horizontal-layout--hang-prop)
            (let ((lp (get-text-property pos 'line-prefix)))
              (if lp
                  (put-text-property pos next 'wrap-prefix lp)
                (remove-text-properties pos next '(wrap-prefix nil))))
            (remove-text-properties pos next
                                    (list horizontal-layout--hang-prop nil)))
          (setq pos next))))))

(defun horizontal-layout--clear-hanging-wrap (_cookie)
  "No-op `:clear' callback for `horizontal-layout-hanging-wrap'."
  nil)


;;;; ================================================================
;;;; Section 3b — Right margin (pass 2 + pass 3)
;;;; ================================================================
;;
;; `horizontal-layout-margin-right' is registered at BOTH pass 2 and
;; pass 3 under separate `(property . pass)' registry keys, sharing the
;; same user-facing property name.
;;
;; Pass 2 (:after horizontal-layout-margin-left):
;;   Reads the existing `line-prefix' (which at this point carries
;;   `(space :width left :height H)' from margin-left) and replaces
;;   `:width' with `left + right'.  This narrows the display text area
;;   so word-wrap fires at `avail - left - right'.
;;
;; Pass 3 (:after nil, before text-align via :after constraint there):
;;   Walks visual-line spans (one triple per line) and atomically:
;;   1. Reads the combined width from line-prefix and restores it to
;;      left-only by subtracting VALUE.
;;   2. Stamps a display property on the final char `(1- lend)' that
;;      renders it as itself followed by a VALUE-wide trailing space.
;;
;;   Trailing stamp is skipped when:
;;     (a) `(char-after (1- lend))' is `\n' — last line of a paragraph.
;;     (b) The face at lbeg has a non-nil `text-align' — alignment takes
;;         ownership of the right boundary (see NEXT.md for geometry).

(defun horizontal-layout--apply-margin-right-pass2 (beg end value)
  "Narrow text area for right margin — pass-2 apply for margin-right.

VALUE is the right margin in canonical character widths.  Called once
per span by the face-extra inline dispatcher.  Runs after margin-left
(:after constraint) so the left-margin `line-prefix' is already stamped.
Reads `(space :width left :height H)' and replaces `:width' with
`left+right', narrowing the display text area so word-wrap fires at
`avail - left - right'.

Mode guard enforced by dispatcher via :mode \\='horizontal-layout-mode."
  (when (and (numberp value) (> value 0))
    (with-silent-modifications
      ;; Skip beg when org-block-appear has hidden the block delimiter:
      ;; beg is not at a screen-line start, but the block-start overlay
      ;; (from margin-left) already provides the indent via before-string.
      ;; Stamping line-prefix on beg as well would double the indent.
      (let ((pos (if (horizontal-layout--block-start-p beg) (1+ beg) beg)))
        (while (< pos end)
          (let* ((next     (min end
                                (or (next-single-property-change
                                     pos 'line-prefix nil end)
                                    end)))
                 (existing (horizontal-layout--unwrap-spec
                            (get-text-property pos 'line-prefix)))
                 (left     (and existing (plist-get (cdr existing) :width)))
                 (height   (and existing (plist-get (cdr existing) :height)))
                 (combined (+ (or left 0) value))
                 (prefix   (propertize " "
                                       'display (if height
                                                    `(space :width ,combined
                                                            :height ,height)
                                                  `(space :width ,combined))
                                       'face 'horizontal-layout-margin-face)))
            (put-text-property pos next 'line-prefix  prefix)
            (put-text-property pos next 'wrap-prefix  prefix)
            (put-text-property pos next horizontal-layout--prop t)
            (setq pos next)))))))

(defun horizontal-layout--clear-margin-right (_cookie)
  "No-op `:clear' callback for `horizontal-layout-margin-right'.
Per-buffer stamps are cleaned up by `horizontal-layout-clear'."
  nil)

(defun horizontal-layout--apply-margin-right-pass3 (spans)
  "Atomic right-margin expansion — pass-3 apply for margin-right.

SPANS is a list of (lbeg lend value) triples, one per visual line
(from `face-extra--dispatch-pass3').  VALUE is the right margin in
canonical character widths.  Must NOT call `vertical-motion'.

For each visual line, within `with-silent-modifications':
  1. Reads `line-prefix' width (left+right from pass 2) and restores
     it to left-only: `(space :width left :height H)'.
  2. Stamps a display property on `(1- lend)' rendering the character
     as itself followed by a VALUE-wide trailing space, unless:
       (a) `(char-after (1- lend))' is `\\n' — last line of paragraph.
       (b) The face at lbeg has a non-nil `text-align' — alignment
           takes ownership of the right boundary.

Mode guard enforced by dispatcher via :mode \\='horizontal-layout-mode."
  (with-silent-modifications
      (dolist (span spans)
        (let* ((lbeg  (nth 0 span))
               (lend  (nth 1 span))
               (right (nth 2 span)))
          (when (and (numberp right) (> right 0) (< lbeg lend))
            (let* ((existing (horizontal-layout--unwrap-spec
                              (get-text-property lbeg 'line-prefix)))
                   (height   (and existing (plist-get (cdr existing) :height)))
                   ;; Resolve the configured left-margin value directly from
                   ;; the face cache rather than deriving it from `combined -
                   ;; right'.  The derived approach double-subtracts when
                   ;; pass-3 has already run and restored line-prefix to
                   ;; left-only: the second run sees left as combined and
                   ;; subtracts right again, collapsing the margin to 0.
                   (f        (or (get-text-property lbeg 'font-lock-face)
                                 (get-text-property lbeg 'face)))
                   ;; Resolve margin-left across ALL faces at lbeg, not just
                   ;; the first symbol.  When lbeg is in a multi-face span
                   ;; (e.g. `(org-link-id org-quote)'), cl-find-if returns
                   ;; org-link-id, which has no margin configured; cl-some
                   ;; tries each face in turn and finds the value on org-quote.
                   (faces    (cond ((symbolp f) (list f))
                                   ((listp f)   (cl-remove-if-not #'symbolp f))
                                   (t           nil)))
                   (left     (or (cl-some (lambda (fa)
                                            (face-extra--resolve-property
                                             fa 'horizontal-layout-margin-left))
                                          faces)
                                 0)))
              ;; Step 1: restore the firing prefix to left-only (margin-right
              ;; held separately in the after-string overlay stamped in step 2).
              ;; line-prefix fires at logical BOL; wrap-prefix fires at
              ;; continuation visual-line starts.
              ;;
              ;; For wrap-prefix (continuation lines) we must also include any
              ;; hanging-wrap indent.  horizontal-layout-hanging-wrap widens
              ;; wrap-prefix to left+hang; restoring to just `left' erases the
              ;; hang.  text-align--stamp then measures text-px WITHOUT the hang
              ;; contribution, treats that width as available slack, and
              ;; over-distributes it into interword spaces — causing line-wrap
              ;; shifts on hanging-indent elements (footnote definitions, etc.).
              (let* ((logical-bol-p (= lbeg (save-excursion
                                              (goto-char lbeg)
                                              (line-beginning-position))))
                     (prefix-prop   (if logical-bol-p
                                        'line-prefix
                                      'wrap-prefix))
                     (hang          (if logical-bol-p
                                        0
                                      (or (cl-some
                                           (lambda (fa)
                                             (face-extra--resolve-property
                                              fa 'horizontal-layout-hanging-wrap))
                                           faces)
                                          0)))
                     (restore-w     (+ left hang))
                     (restored      (if height
                                        `(space :width ,restore-w :height ,height)
                                      `(space :width ,restore-w))))
                (put-text-property lbeg (1+ lbeg) prefix-prop restored))
              ;; Clear any stale right-margin overlay for this visual line.
              (dolist (ov (overlays-in lbeg lend))
                (when (overlay-get ov horizontal-layout--right-prop)
                  (delete-overlay ov)))
              ;; Step 2: right-margin after-string (unless skipped).
              (let* ((trail-pos (1- lend))
                     (trail-ch  (and (>= trail-pos lbeg)
                                     (char-after trail-pos)))
                     (f         (or (get-text-property lbeg 'font-lock-face)
                                    (get-text-property lbeg 'face)))
                     (faces2    (cond ((symbolp f) (list f))
                                      ((listp f)   (cl-remove-if-not #'symbolp f))
                                      (t           nil)))
                     (has-align (cl-some (lambda (fa)
                                           (face-extra--resolve-property
                                            fa 'text-align))
                                         faces2)))
                (unless (or (null trail-ch)
                            (eq trail-ch ?\n)
                            ;; For center/right, alignment computes an
                            ;; explicit pixel offset that already accounts
                            ;; for the right margin; the after-string would
                            ;; skew that measurement and is suppressed.
                            ;; For justify, the after-string MUST be present
                            ;; during window-text-pixel-size measurement so
                            ;; that text-px = left + body + right and
                            ;; slack = avail - text-px = natural underfill.
                            ;; Without it, slack ≈ right_visual_px and
                            ;; justify distributes the right margin into
                            ;; spaces, erasing the right gutter.
                            (memq has-align '(center right left)))
                  ;; Add a right-margin space via an overlay after-string.
                  ;; An after-string's display property is processed as a
                  ;; top-level display element (not nested), so
                  ;; `(space :width N)' correctly uses N × face-char-width.
                  ;; A display property inside a display string is ignored
                  ;; by Emacs, which is why a text-property approach fails.
                  (let* ((tf         (or (get-text-property trail-pos
                                                            'font-lock-face)
                                         (get-text-property trail-pos 'face)))
                         (trail-face (cond ((symbolp tf) tf)
                                           ((listp tf)   (cl-find-if
                                                          #'symbolp tf))
                                           (t            nil)))
                         (ov         (make-overlay trail-pos lend)))
                    (overlay-put ov 'after-string
                                 (propertize " "
                                             'face (list trail-face
                                                         'horizontal-layout-margin-face)
                                             'display `(space :width ,right)))
                    (overlay-put ov horizontal-layout--right-prop t))))))))))

(defun horizontal-layout--pre-clear-right-margin (beg end)
  "Remove right-margin overlays and restore `line-prefix' to left+right.
Called as `:before-pass3-walk' before the pass-3 `vertical-motion' walk.

After pass-3 `:apply' has run, `line-prefix' at each visual-line BOL
carries only the left-margin width (step 1 of `:apply' restores it from
`left+right' to `left'), with the right margin held in an after-string
overlay.  If `:before-pass3-walk' only deletes the overlay and does not restore
`line-prefix', the walk runs with `avail - left' word-wrap geometry
instead of `avail - left - right', producing wrong `lend' values for
every visual line — wrong span list, wrong slack for justify, etc.

Two-pass approach to avoid geometry feedback:
  Pass 1: record `(overlay-start)' positions and delete all overlays.
          After this pass, no after-strings affect `vertical-motion'.
  Pass 2: for each recorded position, use `vertical-motion' 0 to find
          the visual BOL (`lbeg'), then resolve `left' and `right'
          directly from the face cache (same raw character-width unit
          pass 2 used) and restore `line-prefix'/`wrap-prefix' at `lbeg'
          to `(space :width left+right :height H)'.

On the first run no overlays exist, so pass 1 collects nothing and
pass 2 is a no-op — correctly leaving `line-prefix' as pass 2 set it."
  ;; Pass 1: collect trail positions and delete all right-margin overlays.
  (let ((trail-positions nil))
    (dolist (ov (overlays-in beg end))
      (when (overlay-get ov horizontal-layout--right-prop)
        (push (overlay-start ov) trail-positions)
        (delete-overlay ov)))
    ;; Pass 2: restore line-prefix to left+right at each visual BOL.
    ;; vertical-motion is safe now — all after-strings are gone.
    (when trail-positions
      (with-silent-modifications
        (dolist (trail-pos trail-positions)
          (save-excursion
            (goto-char trail-pos)
            (let ((fontification-functions nil))
              (vertical-motion 0))
            (let* ((lbeg       (point))
                   (logical-p  (= lbeg (line-beginning-position)))
                   (pfx-prop   (if logical-p 'line-prefix 'wrap-prefix))
                   (existing   (horizontal-layout--unwrap-spec
                                (get-text-property lbeg pfx-prop)))
                   (height     (and existing (plist-get (cdr existing) :height)))
                   ;; Resolve left and right from the face cache — same
                   ;; raw character-width values pass 2 combined.
                   (f          (or (get-text-property lbeg 'font-lock-face)
                                   (get-text-property lbeg 'face)))
                   (face       (cond ((symbolp f) f)
                                     ((listp f)   (cl-find-if #'symbolp f))
                                     (t           nil)))
                   (left       (or (and face (face-extra--resolve-property
                                             face 'horizontal-layout-margin-left))
                                   0))
                   (right      (or (and face (face-extra--resolve-property
                                             face 'horizontal-layout-margin-right))
                                   0))
                   (combined   (+ left right))
                   (new-pfx    (if height
                                   `(space :width ,combined :height ,height)
                                 `(space :width ,combined))))
              (put-text-property lbeg (1+ lbeg) pfx-prop new-pfx))))))))

(defun horizontal-layout--clear-margin-right-pass3 (_cookie)
  "No-op `:clear' callback for `horizontal-layout-margin-right' pass 3.
Per-buffer stamps are cleaned up by `horizontal-layout-clear'."
  nil)


;;;; ================================================================
;;;; Section 4 — Minor mode
;;;; ================================================================

;;;###autoload
(define-minor-mode horizontal-layout-mode
  "Apply synthetic horizontal layout properties to faces in this buffer.

Margin values are configured via `face-extra-add-relative' (buffer-local)
or `face-extra-add' (global):

  (face-extra-add-relative \\='org-quote \\='horizontal-layout-margin-left 4)
  (face-extra-add-relative \\='org-quote \\='horizontal-layout-margin-right 4)

`face-extra--dispatch' owns passes 1-2; `face-extra--dispatch-pass3'
owns pass 3 (right-margin expansion).  Both are managed here."
  :lighter " HLay"
  (if horizontal-layout-mode
      (progn
        (face-extra-mode-require)
        (face-extra--invalidate-cache)
        (font-lock-flush))
    (face-extra-mode-release)
    (horizontal-layout-clear)))


;;;; ================================================================
;;;; Section 5 — face-extra registration (load time)
;;;; ================================================================

;; `:reserve' callbacks (see `face-extra-define-property' and
;; `face-extra-line-reserve').  Each returns the number the property stamps,
;; in `:width' units, or nil.  They resolve the value exactly as the apply
;; functions do, so the declared reservation is what is rendered.  Only the
;; pass-2 registration of each property carries `:reserve' (values of all
;; registrations are summed).

(defun horizontal-layout--reserve-margin-left (face _kind)
  "Return (LEFT . nil) for FACE's left margin, or nil.  Both line kinds."
  (let ((n (face-extra--resolve-property face 'horizontal-layout-margin-left)))
    (and (numberp n) (> n 0) (cons n nil))))

(defun horizontal-layout--reserve-margin-right (face _kind)
  "Return (nil . RIGHT) for FACE's right margin, or nil.  Both line kinds."
  (let ((n (face-extra--resolve-property face 'horizontal-layout-margin-right)))
    (and (numberp n) (> n 0) (cons nil n))))

(defun horizontal-layout--reserve-hanging-wrap (face kind)
  "Return (HANG . nil) for FACE's hanging indent on `continuation' lines."
  (and (eq kind 'continuation)
       (let ((n (face-extra--resolve-property
                 face 'horizontal-layout-hanging-wrap)))
         (and (numberp n) (> n 0) (cons n nil)))))

(face-extra-define-property 'horizontal-layout-margin-left
  :pass 2 :mode 'horizontal-layout-mode :after nil
  :apply #'horizontal-layout--apply-margin-left
  :clear #'horizontal-layout--clear-margin-left
  :reserve #'horizontal-layout--reserve-margin-left)

(face-extra-define-property 'horizontal-layout-margin-right
  :pass 2 :mode 'horizontal-layout-mode
  :after '(horizontal-layout-margin-left)
  :apply #'horizontal-layout--apply-margin-right-pass2
  :clear #'horizontal-layout--clear-margin-right
  :reserve #'horizontal-layout--reserve-margin-right)

(face-extra-define-property 'horizontal-layout-hanging-wrap
  :pass 2 :mode 'horizontal-layout-mode
  :after '(horizontal-layout-margin-left)
  :apply #'horizontal-layout--apply-hanging-wrap
  :clear #'horizontal-layout--clear-hanging-wrap
  :reserve #'horizontal-layout--reserve-hanging-wrap)

(face-extra-define-property 'horizontal-layout-margin-right
  :pass 3 :mode 'horizontal-layout-mode :after nil
  :before-pass3-walk #'horizontal-layout--pre-clear-right-margin
  :apply #'horizontal-layout--apply-margin-right-pass3
  :clear #'horizontal-layout--clear-margin-right-pass3)


;;;; ================================================================
;;;; Section 6 — text-align: pass-3 line-break-dependent alignment
;;;; ================================================================
;;
;; `text-align' is a synthetic face property (pass 3) that controls
;; text alignment per face.  SPANS received by the :apply function are
;; one (lbeg lend value) triple per visual line, as built by the
;; linewise walk in `face-extra--dispatch-pass3'.  Apply functions must
;; NOT call `vertical-motion' themselves.
;;
;; Supported values:
;;   `center'      — real centering via line-prefix align-to offset
;;   `test-marker' — dev stub: highlights char at character-midpoint

(defconst text-align--prop 'text-align--marker
  "Sentinel text property marking spans styled by `text-align-mode'.
Used by `text-align-clear' to remove exactly this package's properties.")

(defconst text-align--justify-prop 'text-align--justify-space
  "Sentinel text property on space characters stamped by justify.
Set alongside the `display' property so the pre-clear pass can find and
remove stale stamps before `window-text-pixel-size' measures the line.
Without this, stale display widths on spaces inflate the measured
text-px and cause the distributed slack to be too small.")

(defvar-local horizontal-layout--last-avail nil
  "Last known pixel width of the text area in this buffer's window.
Used by `horizontal-layout--window-size-change' to detect genuine
width changes (which require a pass-3 re-stamp) and ignore pure
height changes (minibuffer growth, vertico popup) which do not affect
justification geometry.")

(defvaralias 'text-align--char-width-cache 'face-extra--char-width-cache
  "Hash table: ((face . char-code) . display) → natural pixel width.
The table is owned by `face-extra' (see `face-extra-char-pixel-width' and
`face-extra-word-pixel-width'); this name is kept so the justify code reads
and fills the same table.  Cleared on font or scale changes by
`face-extra--invalidate-cache'.")

(defvar-local text-align--space-ring nil
  "List of (MARKER . EXTRA-PX) for the justified spaces on point's visual line.
MARKER points to a space character; EXTRA-PX is the pixels above natural
width currently stamped on it.  Invariant while valid:
  sum(extra-px) = zone - natural width of the line
\(both from the stamp that built the ring; `face-extra' now owns the
running natural width, see `face-extra-line-natural-prop').
Built by `text-align--stamp'; consumed by `text-align--post-command-ring-walk'.
Nil when stale — flush will rebuild.")

(defvar-local text-align--ring-lbeg nil
  "Visual BOL for which `text-align--space-ring' was built.
`text-align--post-command-ring-walk' checks this against
`face-extra-vline-beg' to detect when point has moved to a different line.")

(defvar-local text-align--ring-cursor-idx nil
  "Index into `text-align--space-ring' of the next space to reduce.
Initialised to the last long-space (remainder − 1) when the ring is built.
Advances backward by 1 for each pixel removed; wraps from 0 to (1- n).")

(defvar-local text-align--pending-delete-px nil
  "Pixel width of the character about to be deleted.
Set by `text-align--pre-change' when a delete command fires with
a warm ring; consumed by `text-align--post-command-reverse-ring-walk'.")

(defvar-local text-align--pending-action nil
  "Post-change action chosen by `text-align--pre-change', or nil.
One of `reflow', `space-reflow', `ring-walk', `reverse-ring-walk',
`delete-restamp'.
Consumed (and cleared) by `text-align--post-change', which face-extra
calls once after the edit, before redisplay.  Replaces the four
one-shot `post-command-hook' functions this state machine used to
install: the action is now data, and the pre-edit line geometry travels
in the `face-extra-line' context rather than being read from the live
visual-line cache (which an edit may have invalidated).")

(defvar text-align--edit-line-beg nil
  "Pre-edit visual BOL of the line being edited, or nil.
Let-bound by `text-align--post-command-reflow' and
`text-align--post-command-delete-restamp' to the context's `beg'.
`text-align--stamp' prefers it to `face-extra-vline-beg' when deciding
which line gets the space ring, so the ring is still rebuilt for the
edited line when a deletion has invalidated the global cache.")

(defun text-align--typing-ctx-p ()
  "Return non-nil while a typing command's line context is the live line.
True from the command's pre-change phase until idle: the jit-lock walk that
redisplay runs right after the command still sees `this-command' and no idle
time.  The live visual-line cache cannot be used there, since a deletion
drops it."
  (and (null (current-idle-time))
       (face-extra--typing-command-p this-command)
       face-extra--line-ctx
       (face-extra-line-start-beg face-extra--line-ctx)
       t))

(defun text-align--live-line-beg ()
  "Return the BOL of the visual line being edited, or nil.
While `text-align--typing-ctx-p' it is the context's edit line (the one the
ring belongs to), else the live visual-line cache's BOL."
  (if (text-align--typing-ctx-p)
      (face-extra--ctx-edit-beg)
    (face-extra-vline-beg)))

(defun text-align--natural-space-px (win pos _avail)
  "Return the natural pixel width of the space character at POS in WIN.
Delegates to `face-extra-char-pixel-width': cached by
\((face . ?\\s) . display), measured without any line prefix on a miss.
Returns nil without measuring or caching when the character at POS is
invisible — it has zero visual width and caching 0 would corrupt the entry
for the same face key on visible lines."
  (face-extra-char-pixel-width pos win))

(defconst text-align--line-hash-prop 'text-align--line-hash
  "Text property on visual-line BOL storing `buffer-hash' at last justify.
Used to skip re-justifying lines whose content has not changed since the
last flush, making the flush cost O(changed-lines) instead of O(all-lines).
Stored at (point lbeg) by `text-align--apply' after each successful stamp.
Cleared by `text-align--justify-clear' on mode disable so stale hashes
do not survive a font or scale change.")

(defconst text-align--line-natural-prop face-extra-line-natural-prop
  "Text property on visual-line BOL storing natural (unstamped) pixel width.
An alias of `face-extra-line-natural-prop': `text-align--stamp' writes it
for every non-final justified visual line, and `face-extra' keeps it
current after each single-character edit and uses it, with `avail', to
predict overflow and underflow (ARCHITECTURE.org §2.5a, step 3c).")

(defconst text-align--line-length-prop 'text-align--line-length
  "Text property on visual-line BOL storing the line char-count (lend - lbeg).
Stored by `text-align--stamp' alongside `text-align--line-natural-prop'.
Reserved for a future optimisation that avoids `vertical-motion' on hash-hit
lines by recovering lend as (+ lbeg stored-length).  Currently stored but
not yet consumed by the walk.")

(defconst text-align--line-next-word-prop face-extra-line-next-word-prop
  "Text property on visual-line BOL storing the pixel width of the first
word on the NEXT visual line.  An alias of `face-extra-line-next-word-prop'.
Stored by `text-align--stamp' for every non-final justified line.  Read by
the dispatcher (`face-extra--predict-wrap') to predict underflow: when the
slack after a deletion would exceed next-word-px plus a space width, a word
can flow back from the next line and a full paragraph reflow is needed.")

(defconst text-align--line-prev-slack-prop face-extra-line-prev-slack-prop
  "Text property on visual-line BOL: unused pixels on the PREVIOUS line.
Value is (zone - natural-px) of the line that ends where this one begins,
an integer; negative means the previous line already overflows its zone.

Purpose: backward reflow detection.  When characters are deleted from the
FIRST word of this line, that word may become short enough to fit back onto
the previous line.  The test is
  (first-word-px + space-px <= prev-slack)
and needs only this line's own BOL, with no lookup of the previous line's
BOL (which would cost a `vertical-motion' -1 or a stored back-link).

Ownership: the value describes the line BEFORE this BOL, so it is written
by the stamp of that previous line, at its END (= this line's BOL), and not
by this line's own stamp.  `text-align--stamp' therefore leaves it alone
when it clears the per-line metadata over [lbeg, lend) at its own BOL and
instead clears stale copies strictly inside that range.  Written only for
non-final justified lines, so the first line of a logical line carries none;
the line after a paragraph's last stamped line does carry one.

Freshness contract: as of the last `text-align--stamp' of the previous
line.  Typing on the previous line since then is not reflected (the live
ring-walk does not touch this property), and like
`text-align--line-natural-prop' it is not refreshed by the delete
ring-walk.  Absent means unknown.  A consumer must therefore treat it as a
hint and keep a safety margin; a stale-high value predicts a backward flow
that does not happen (cost: one recompute), a stale-low value misses one
\(cost: a stale cache the validator reports).  Cleared with the other
per-line metadata by `text-align--justify-clear' on mode disable and on
font or scale changes.  Not touched by `text-align--pre-clear-stamps'.")

(defconst text-align--line-justified-prop 'text-align--line-justified
  "Text property on visual-line BOL: non-nil when justify stamps are present.
Set to t by `text-align--stamp' after stamps are applied; removed by
`text-align--pre-clear-stamps' (the `:before-pass3-walk' callback) before
each walk.
Allows consumers to tell at a glance whether a line is currently stamped,
independently of the hash or natural-width cache.")

(defvar text-align--debug nil
  "When non-nil, enable debug messages on hot paths.
Toggle at runtime with (setq text-align--debug t) / nil.
Wraps (message \"jd ...\") calls in pre/post-command hooks and the
per-line apply walk; each guarded by (when text-align--debug ...)
so the check costs ~1 ns when nil.")

(defvar text-align--debug-delete nil
  "When non-nil, enable debug messages on the delete pre/post-command paths.
Toggle independently of `text-align--debug' to focus on deletion issues.")

(defconst text-align--debug-lend-prop 'text-align--debug-lend
  "Sentinel text property on the lend-1 character when
`text-align-justify-debug-mode' is active.  Used to paint a green
background on the last character of each justified visual line so the
lend boundary is visible during debugging.")

(defun text-align--clear-char-width-cache ()
  "Clear `text-align--char-width-cache' and invalidate ring state.
Registered on `face-extra-invalidate-cache-functions' alongside
`text-align--clear-space-width-cache'.  Any font or scale change makes
cached character widths and the derived ring state stale."
  (setq text-align--char-width-cache    nil
        text-align--space-ring          nil
        text-align--ring-cursor-idx     nil
        text-align--pending-delete-px   nil)
  ;; Clear per-line content hashes so the next pass-3 run re-measures
  ;; stamps at the new font metrics rather than skipping on hash hits.
  ;; Without this, font/scale changes leave old justify stamps in place
  ;; because buffer content is unchanged and the hash check declares hits.
  (with-silent-modifications
    (remove-text-properties (point-min) (point-max)
                            (list text-align--line-hash-prop nil))))

(defun text-align--justify-clear (beg end)
  "Remove stale justify display stamps from space characters in BEG..END.
Called as `:pre-clear' before the pass-3 `vertical-motion' walk so that
`window-text-pixel-size' measures natural (unstamped) character widths.
Does NOT clear `text-align--space-width-cache': that cache maps face to
natural-space-px and is stable across keystrokes.  It is cleared by
`text-align--clear-space-width-cache' via
`face-extra-invalidate-cache-functions' when font metrics actually change."
  (with-silent-modifications
    (let ((pos beg))
      (while (< pos end)
        (let ((next (or (next-single-property-change
                         pos text-align--justify-prop nil end)
                        end)))
          (when (get-text-property pos text-align--justify-prop)
            (remove-text-properties pos next
                                    (list 'display                 nil
                                          text-align--justify-prop nil)))
          (setq pos next))))
    ;; Clear line-hash stamps so re-justify runs fresh after a clear.
    ;; This ensures font/scale changes are picked up: when the mode is
    ;; re-applied after text-scale-mode, this runs and invalidates hashes.
    (remove-text-properties beg end (list text-align--line-hash-prop       nil
                                          text-align--line-natural-prop    nil
                                          text-align--line-length-prop     nil
                                          text-align--line-justified-prop  nil
                                          text-align--line-next-word-prop  nil))
    ;; The previous-slack property at BEG belongs to the line BEFORE the
    ;; range (its stamp writes it at the next line's BOL, see
    ;; `text-align--stamp'), which this clear does not touch: keep it.
    ;; Clearing it made backflow unpredictable after the first deletion
    ;; that took the fallback path on a continuation line.  Copies strictly
    ;; inside the range describe lines being cleared.
    (when (< (1+ beg) end)
      (remove-text-properties (1+ beg) end
                              (list text-align--line-prev-slack-prop nil)))
    ;; Also clear debug lend markers.
    (let ((pos beg))
      (while (< pos end)
        (let ((next (or (next-single-property-change
                         pos text-align--debug-lend-prop nil end)
                        end)))
          (when (get-text-property pos text-align--debug-lend-prop)
            (remove-text-properties pos next
                                    (list 'face                    nil
                                          text-align--debug-lend-prop nil)))
          (setq pos next))))))

;;;###autoload
(defun text-align-clear (&optional beg end)
  "Remove text-align display properties from BEG..END.
Defaults to the whole buffer.

For centering stamps, restores `line-prefix' to the height-only pass-1
spacer form `(space :width 0 :height H)' rather than removing it
entirely, preserving vertical rhythm.  For test-marker stamps, which do
not modify `line-prefix', this restoration is a no-op."
  (interactive (if (use-region-p)
                   (list (region-beginning) (region-end))
                 (list nil nil)))
  (let* ((beg (or beg (point-min)))
         (end (or end (point-max)))
         (pos beg))
    (with-silent-modifications
      (while (< pos end)
        (let ((next (or (next-single-property-change
                         pos text-align--prop nil end)
                        end)))
          (when (get-text-property pos text-align--prop)
            ;; Restore line-prefix or wrap-prefix if we modified it.
            ;; Logical BOL positions have a centering line-prefix;
            ;; continuation positions have a centering wrap-prefix.
            ;; Check both: exactly one will have :align-to.
            (dolist (prop '(line-prefix wrap-prefix))
              (let* ((val    (get-text-property pos prop))
                     (height (and (consp val)
                                  (eq (car val) 'space)
                                  (plist-get (cdr val) :height))))
                (when (and (consp val) (plist-get (cdr val) :align-to))
                  (if height
                      (put-text-property pos next prop
                                         `(space :width 0 :height ,height))
                    (remove-text-properties pos next (list prop nil))))))
            (remove-text-properties pos next
                                    (list text-align--prop nil
                                          'face            nil)))
          ;; Also sweep justify stamps in this range (they use a separate
          ;; sentinel so they're not caught by text-align--prop above).
          (text-align--justify-clear pos next)
          (setq pos next))))
    ;; Full clear also invalidates the char-width cache: mode disable or
    ;; explicit text-align-clear means a clean slate on next enable/flush.
    (setq text-align--char-width-cache nil)))

(defun text-align--trailing-space-px (lbeg lend win)
  "Return the pixel width of the whitespace that ends the line [LBEG, LEND).
That is the break space a word-wrapped line carries at its end, which the
line's measured width includes.  0 for a paragraph-final line (its end is a
newline or the end of the buffer) and when nothing ends the line.  Widths
come from the character-width cache in WIN; an unmeasurable character
counts 0."
  (if (or (<= lend lbeg) (>= lend (point-max)) (eq (char-before lend) ?\n))
      0
    (let ((px 0) (pos (1- lend)))
      (while (and (>= pos lbeg) (memq (char-after pos) '(?\s ?\t)))
        (setq px (+ px (or (face-extra-char-pixel-width pos win) 0))
              pos (1- pos)))
      px)))

(defun text-align--justify-spaces (lbeg lend &optional stamped)
  "Return the positions of the spaces in [LBEG, LEND) that justify may widen.
The interword spaces of the visual line, in order: visible, not under an
overlay that replaces them with a `display' string, not the wrap
character at (1- LEND), and without the gaps after the last word (those
are not widened).  A space with a `display' property is left out, since
something else owns it (a footnote gap), unless STAMPED is non-nil and the
property is our own justify stamp.  Shared by `text-align--stamp' and
`text-align--rebuild-ring', so the ring cannot list other spaces than the
stamp widened."
  (let ((spaces nil)
        (pos    lbeg))
    (while (< pos (1- lend))
      (unless (get-text-property pos 'invisible)
        (when (and (= (char-after pos) ?\s)
                   (or (not (get-text-property pos 'display))
                       (and stamped
                            (get-text-property pos text-align--justify-prop)))
                   (not (cl-some
                         (lambda (ov) (overlay-get ov 'display))
                         (overlays-at pos))))
          (push pos spaces)))
      (setq pos (1+ pos)))
    ;; Trim any trailing spaces that are not followed by a non-space
    ;; character before (1- lend).  These are gaps after the last word on the
    ;; line and should not be widened.
    (let ((ordered (nreverse spaces)))
      (while (and ordered
                  (let ((p (1+ (car (last ordered)))))
                    (while (and (< p (1- lend))
                                (eq (char-syntax (char-after p)) ?\ ))
                      (setq p (1+ p)))
                    (>= p (1- lend))))
        (setq ordered (butlast ordered)))
      ordered)))

(defun text-align--starts-in-overlay-string-p (lbeg)
  "Return non-nil when the visual line at LBEG may start inside an overlay string.
That is the case when an overlay that replaces the text before LBEG
with a string reaches LBEG: a `display' overlay covering (1- LBEG), or
an `invisible' overlay with a `before-string' that ends at LBEG (the
form `org-cite-appear' uses, so that its strings keep the wrap prefix).
A string that wraps puts its second half on a line whose first buffer
position is the overlay's end, so a measurement from LBEG misses that
half.  Overlays with a `before-string' that hide nothing (the
block-start margin of `horizontal-layout') do not count."
  (and (> lbeg (point-min))
       (cl-some (lambda (ov)
                  (or (overlay-get ov 'display)
                      (and (= (overlay-end ov) lbeg)
                           (overlay-get ov 'invisible)
                           (overlay-get ov 'before-string))))
                (overlays-at (1- lbeg)))))

(defun text-align--stamp (lbeg lend value &optional precomputed-natural-px)
  "Stamp a margin-aware alignment prefix for the visual line LBEG..LEND.

VALUE is `center', `right', or `justify'.  The offset or distribution
accounts for any left/right margins on the face at LBEG:
  center  — left_px + (zone - text_px) / 2             [line-prefix]
  right   — avail - right_px - text_px                 [line-prefix]
  justify — slack distributed across interword spaces  [display props]
where zone = avail - left_px - right_px.

The margins (and the hanging indent on continuation lines) come from
`face-extra-line-reserve': the properties declare them through `:reserve'
and one `:width' unit is `face-extra-space-unit-px' (measured: the frame's
column width, whatever the face).  For center/right the prefix is
neutralised before measuring, so `text-px' is the text alone.

`center', `right', and `justify' are all values of the same `text-align'
property, so each visual line produces exactly one measurement regardless
of which value is active.

Measures actual rendered text width via `window-text-pixel-size' in the
current window — no temp buffer, no `string-pixel-width'.  Measuring
from the live window is essential because `face-remapping-alist' entries
from `variable-spacing-mode' affect character widths for proportional
fonts and are absent in a temp buffer.

`line-prefix' fires at the start of the first visual line of a logical
line; `wrap-prefix' fires at the start of each continuation visual line.
Both are looked up from the character at each visual-line start, so
each carries a unique offset computed for that specific visual line.

Preserves the `:height' component written by pass 1 so vertical rhythm
is not disturbed.  Any prior alignment stamp not overwritten by pass 1
is explicitly neutralised before measuring to keep measurements clean.

For justify, the width stored as the line's natural width (and the zone
slack is taken from) is the text only: the measurement minus the line's
reservations from `face-extra-line-reserve'.  PRECOMPUTED-NATURAL-PX, when
given, is such a stored value and is used as is."
  ;; Paragraph-final guard — bail out before any measurement.
  ;; For justify, the last line of a paragraph has \n immediately before
  ;; lend; stretching it would look wrong.  Returning early skips the
  ;; window-text-pixel-size call and stamp neutralisation entirely, which
  ;; matters for the narrow (point's-line-only) keystroke path where this
  ;; function would otherwise fire on every keystroke for no effect.

  (unless (and (eq value 'justify)
               (eq (char-after (1- lend)) ?\n))
  (let* ((win   (get-buffer-window (current-buffer)))
         (avail (and win (face-extra-window-text-width win))))
    (when avail
      (let* (;; line-prefix fires at logical BOL; wrap-prefix fires at
             ;; continuation visual-line starts.
             (logical-bol-p (= lbeg (save-excursion
                                      (goto-char lbeg)
                                      (line-beginning-position))))
             ;; What the line reserves, in pixels (margins, and the
             ;; hanging indent on continuation lines): declared by the
             ;; properties through `:reserve' and summed over every face at
             ;; lbeg, so a multi-face position such as (org-link-id
             ;; org-quote) finds the margin on org-quote.  One :width unit
             ;; is `face-extra-space-unit-px', not the width of the face's
             ;; own characters.  (ARCHITECTURE.org §2.5a, step 4.)
             (reserve  (face-extra-line-reserve
                        lbeg (if logical-bol-p 'first 'continuation)))
             (left-px  (car reserve))
             (right-px (cdr reserve))
             ;; justify: what the measurement below contains besides the
             ;; text.  Step 1 of --apply-margin-right-pass3 restores
             ;; line-prefix/wrap-prefix at lbeg to left (+ hang), and step 2
             ;; stamps the right-margin after-string (justify only — see
             ;; comment there), so `window-text-pixel-size' returns
             ;;   left_visual + body + right_visual.
             ;; Those are the declared widths.  Subtracting them from both
             ;; the zone and the measurement leaves the slack as it was and
             ;; makes `natural' text only, in the units `avail' of the line
             ;; context uses.  center/right measure with the prefix
             ;; neutralised (below), so nothing is subtracted for them.
             (reserved-px (if (eq value 'justify)
                              (+ left-px right-px)
                            0))
             ;; Zone width for alignment/justification.
             ;; center, right: zone = avail - left - right; alignment offset
             ;;   computed relative to this zone.
             ;; justify: zone = avail - reserved-px (text only).
             (zone     (if (eq value 'justify)
                           (- avail reserved-px)
                         (- avail left-px right-px)))
             (prefix-prop   (if logical-bol-p 'line-prefix 'wrap-prefix))
             (saved-prefix  (get-text-property lbeg prefix-prop))
             (existing      (horizontal-layout--unwrap-spec saved-prefix))
             (height        (and existing (plist-get (cdr existing) :height)))
             (was-stamped   (get-text-property lbeg text-align--prop))
             ;; Neutralise the prefix before measuring: always for
             ;; center/right (so the measurement is the text alone, the
             ;; same on a line's first stamp and on every later one — the
             ;; margin prefix used to be counted on the first only), and for
             ;; justify only when a previous alignment stamp is present.
             (_ (when (or was-stamped (memq value '(center right)))
                  (if height
                      (put-text-property lbeg (1+ lbeg) prefix-prop
                                         `(space :width 0 :height ,height))
                    (remove-text-properties lbeg (1+ lbeg)
                                            (list prefix-prop nil)))))
             ;; Use the precomputed natural width when the caller has a
             ;; valid cached value (hash hit), avoiding window-text-pixel-size.
             ;; It is the stored property, already net of the reservations.
             ;; A fresh measurement is made net here.
             ;; truncate ensures text-px is always an integer: window-text-
             ;; pixel-size returns integers, but the cached value was stored
             ;; as (float text-px) for ring arithmetic and must be truncated
             ;; back — otherwise (% slack n) fails on a float slack.
             (text-px (truncate
                       (or precomputed-natural-px
                           (- (car (window-text-pixel-size
                                    win lbeg lend (* 2 avail)))
                              reserved-px)))))
        (cond
         ;; ── center / right ─────────────────────────────────────────
         ((memq value '(center right))
          (if (> zone text-px)
              (let* ((offset (pcase value
                               ;; The measured width includes the break
                               ;; space that ends a wrapped line, which
                               ;; hangs at the line's right.  Move the
                               ;; text right by half of it so the TEXT is
                               ;; centred, but never by more than half the
                               ;; slack: the space must still fit inside
                               ;; the zone or Emacs wraps the last word.
                               ;; `right' cannot be corrected: the line
                               ;; already ends exactly at the edge and its
                               ;; space must fit there too.
                               ('center (+ left-px
                                           (/ (- zone text-px) 2)
                                           (/ (min (text-align--trailing-space-px
                                                    lbeg lend win)
                                                   (- zone text-px))
                                              2)))
                               ('right  (- avail right-px text-px))))
                     (prefix (if height
                                 `(space :align-to (,offset) :height ,height)
                               `(space :align-to (,offset)))))
                (put-text-property lbeg (1+ lbeg) prefix-prop prefix)
                (put-text-property lbeg (1+ lbeg) text-align--prop t))
            ;; The line fills its zone: no stamp.  Put the margin prefix
            ;; back (it was neutralised for the measurement).  A previous
            ;; alignment stamp is not restored; it stays neutral.
            (when (and saved-prefix (not was-stamped))
              (put-text-property lbeg (1+ lbeg) prefix-prop saved-prefix))))

         ;; ── justify ────────────────────────────────────────────────
         ;; Skip the last line of a paragraph (ends with \n) — it should
         ;; be left-aligned, not stretched.  Also skip when slack ≤ 0
         ;; (line already fills or overflows the zone).
         ((eq value 'justify)
          ;; Update per-line metadata for every non-final justify line.
          ;; Before writing new values at lbeg, remove the old values from
          ;; the whole line [lbeg, lend) so stale props from a previous run
          ;; with different line breaks don't linger on characters other than
          ;; lbeg.  Hash is removed here too even though apply writes it
          ;; after stamp returns — this clears any stale mid-line hash prop.
          ;; Metadata is intentionally NOT cleared by pre-clear, so it
          ;; survives across flushes and lets apply do cache-hit re-stamps.
          (unless (eq (char-after (1- lend)) ?\n)
            (with-silent-modifications
              (remove-text-properties lbeg lend
                                      (list text-align--line-hash-prop      nil
                                            text-align--line-natural-prop   nil
                                            text-align--line-length-prop    nil
                                            text-align--line-justified-prop nil
                                            text-align--line-next-word-prop nil)))
            (put-text-property lbeg (1+ lbeg)
                               text-align--line-natural-prop (float text-px))
            (put-text-property lbeg (1+ lbeg)
                               text-align--line-length-prop (- lend lbeg))
            (put-text-property lbeg (1+ lbeg)
                               text-align--line-justified-prop t)
            ;; Unused pixels on THIS line, recorded at the NEXT line's BOL
            ;; (= lend) for backward-reflow detection; see
            ;; `text-align--line-prev-slack-prop'.  Stale copies strictly
            ;; inside (lbeg, lend) are cleared here; the one AT lbeg belongs
            ;; to the previous line's stamp and must be left alone, which is
            ;; why the prop is not in the clear list above.
            (remove-text-properties (1+ lbeg) lend
                                    (list text-align--line-prev-slack-prop nil))
            (when (< lend (point-max))
              (put-text-property lend (1+ lend)
                                 text-align--line-prev-slack-prop
                                 (- zone text-px)))
            ;; Store the pixel width of the first word on the NEXT visual
            ;; line so the delete pre-command path can detect underflow:
            ;; when enough characters are deleted that slack ≥ next-word-px
            ;; + space-px, that word can flow back and a full paragraph
            ;; reflow is needed.  Measured from the char-width cache only —
            ;; no window-text-pixel-size on this hot path.
            (let* ((word-end (save-excursion
                               (goto-char lend)
                               (skip-chars-forward "^ \t\n")
                               (point)))
                   ;; Exact (cache sum if fully warm, else measured and the
                   ;; cache filled): never a partial sum.  lend is a soft-wrap
                   ;; continuation (final lines were excluded above), so the
                   ;; measurement carries no line-prefix.
                   (nw-px   (and (> word-end lend)
                                 (face-extra-word-pixel-width lend word-end win))))
              (when (and nw-px (> nw-px 0))
                (put-text-property lbeg (1+ lbeg)
                                   text-align--line-next-word-prop nw-px))))
          ;; Debug: paint lend-1 green so the wrap boundary is visible.
          (when (bound-and-true-p text-align-justify-debug-mode)
            (put-text-property (1- lend) lend
                               'face '(:background "#00aa44" :foreground "white"))
            (put-text-property (1- lend) lend text-align--debug-lend-prop t))
          (unless (eq (char-after (1- lend)) ?\n)
          ;; Skip visual lines that start immediately after a display
          ;; overlay (e.g. a wrapped org-cite-appear citation).  On such
          ;; lines lbeg = overlay-end, so window-text-pixel-size misses
          ;; the overlay's contribution to this visual line (the second
          ;; half of its display string), making text-px far too small
          ;; and slack far too large — widening spaces until a word
          ;; overflows onto a third line.  Skipping is the safe first
          ;; step; a follow-up pass will compute the correct slack from
          ;; cached overlay word widths.
          (when (and text-align--debug-delete
                     (text-align--starts-in-overlay-string-p lbeg))
            (message "jd stamp: SKIP display overlay before lbeg=%s" lbeg))
          (unless (text-align--starts-in-overlay-string-p lbeg)
            (let ((slack (- zone text-px)))
              (when text-align--debug-delete
                (message "jd stamp: lbeg=%s lend=%s text-px=%s zone=%s slack=%s edit-beg=%s pre-nat=%s reserved=%s"
                         lbeg lend text-px zone slack
                         (or text-align--edit-line-beg
                             (text-align--live-line-beg))
                         precomputed-natural-px reserved-px))
              (when (> slack 0)
                ;; Collect interword space positions in the visual line,
                ;; excluding the wrap character at (1- lend).
                ;; Skip spaces that lie inside an overlay whose `display'
                ;; property replaces the whole span (e.g. org-cite-appear
                ;; overlays).  Those spaces are not rendered; stamping
                ;; extra width on them consumes slack without widening
                ;; anything visible, leaving the line short of the margin.
                ;; (`text-align--justify-spaces' does the scan and the trim;
                ;; the ring rebuild shares it.)
                (progn
                  (let ((ordered (text-align--justify-spaces lbeg lend)))
                    (let ((n (length ordered)))
                      (when (> n 0)
                        ;; Measure natural space width from an actual space
                        ;; in the line, not from `string-pixel-width'.
                        ;; `string-pixel-width' opens a temp buffer and
                        ;; uses the global default face — in a WP buffer
                        ;; where variable-spacing remaps default to a floor
                        ;; font (e.g. Iosevka Aile) but body text renders
                        ;; in a different font (e.g. Times New Roman via
                        ;; buffer-local face remapping), the two space
                        ;; widths diverge.  Stamping with the wrong
                        ;; natural-px inflates the line beyond zone.
                        ;; `window-text-pixel-size' on a buffer position
                        ;; sees the full face-remapping-alist in context.
                        (let* ((natural-px   (text-align--natural-space-px
                                                   win (car ordered) avail))
                               (base-extra   (/ slack n))
                               (remainder    (% slack n))
                               (i            0)
                               ;; Ring entries collected only for point's line.
                               ;; The walk loop ends with point at rend=lend, so
                               ;; (< (point) lend) is always nil — on-point-line
                               ;; never fires via (point).  Use vline-beg (set by
                               ;; pre-command-hook before the keystroke) which is
                               ;; reliably within the cursor's visual line.
                               (edit-beg
                                (or text-align--edit-line-beg
                                    (text-align--live-line-beg)))
                               (on-point-line
                                (and edit-beg
                                     (>= edit-beg lbeg)
                                     (<  edit-beg lend)))
                               (ring-entries nil))
                          (when text-align--debug-delete
                            (message "jd stamp: n=%d natural-px=%s on-point-line=%s"
                                     n natural-px on-point-line))
                          ;; Skip distribution if natural-px is nil or 0:
                          ;; text-align--natural-space-px returns nil when the
                          ;; sample space is invisible; with no valid base width
                          ;; stamps would collapse every space to extra px only.
                          (when (and natural-px (> natural-px 0))
                          ;; Distribute: first `remainder' spaces get
                          ;; base-extra+1 px, the rest get base-extra
                          ;; (Bresenham — every slack pixel is used).
                          (dolist (sp ordered)
                            (let* ((extra  (+ base-extra
                                              (if (< i remainder) 1 0)))
                                   (new-px (+ natural-px extra)))
                              (when (> extra 0)
                                (put-text-property sp (1+ sp)
                                                   'display
                                                   `(space :width (,new-px)))
                                (put-text-property sp (1+ sp)
                                                   text-align--justify-prop t))
                              ;; Collect ring entry for every space; extra=0
                              ;; entries are included so the invariant holds.
                              (when on-point-line
                                (push (cons (copy-marker sp t) extra)
                                      ring-entries)))
                            (setq i (1+ i)))
                          ;; Store ring and line state for point's line only.
                          (when on-point-line
                            (when text-align--debug
                              (message "jd ring-set: lbeg=%d natural=%.1f vline-beg=%s"
                                       lbeg (float text-px) edit-beg))
                            (setq text-align--space-ring      (nreverse ring-entries)
                                  text-align--ring-lbeg       lbeg
                                  ;; Cursor starts at the last long space
                                  ;; (index remainder-1), where remainder
                                  ;; is the number of +1 spaces.
                                  text-align--ring-cursor-idx (max 0 (1- (max remainder 1))))))))))))))))))))))  ; closes unless + when natural-px

;;;; ================================================================
;;;; Section 6b — justify debug mode
;;;; ================================================================

(defun text-align-debug-compare-word-widths ()
  "Compare exact and per-character-sum word widths in the paragraph (debug).
At each stamped line start in the paragraph at point, take the first word
of the NEXT line (the one `next-word' describes) and report
\(POS WORD EXACT SUM): EXACT is a direct `window-text-pixel-size' of the
word, SUM the per-character cache sum after `face-extra-word-pixel-width'
has filled the cache.  A positive EXACT - SUM is kerning; a large constant
difference on every word would mean the measurement includes a line prefix.
Also prints the stored `next-word' property.  Needs a live window."
  (interactive)
  (let* ((win   (get-buffer-window (current-buffer)))
         (avail (and win (face-extra-window-text-width win))))
    (unless avail
      (user-error "Buffer is not displayed in a window"))
    (let* ((para (face-extra--paragraph-bounds (point) (point)))
           (end  (cdr para))
           (rows nil))
      (let ((pos (car para)))
        (while (< pos end)
          (let ((len (get-text-property pos text-align--line-length-prop)))
            (when (and len (> len 0))
              (let* ((lend (+ pos len)))
                (when (< lend (point-max))
                  (let* ((word-end (save-excursion
                                     (goto-char lend)
                                     (skip-chars-forward "^ \t\n")
                                     (point)))
                         (api   (and (> word-end lend)
                                     (face-extra-word-pixel-width
                                      lend word-end win)))
                         (exact (and (> word-end lend)
                                     (car (window-text-pixel-size
                                           win lend word-end (* 2 avail)))))
                         (sum   (let ((s (and (> word-end lend)
                                              (face-extra--word-cache-sum
                                               lend word-end))))
                                  (and s (cdr s) (car s)))))
                    (push (list lend
                                (buffer-substring-no-properties lend word-end)
                                exact sum api
                                (get-text-property
                                 pos text-align--line-next-word-prop))
                          rows))))))
          (setq pos (1+ pos))))
      (message "jd words: (POS WORD exact sum api stored-next-word)\n%s"
               (mapconcat (lambda (r) (format "  %S" r))
                          (nreverse rows) "\n")))))

(defun text-align-debug-warm-paragraph (&optional remeasure)
  "Warm `text-align--char-width-cache' for the paragraph at point (debug aid).
Walk every character of the paragraph and make sure its natural pixel
width is in the cache, measuring with `window-text-pixel-size' on a miss.
With prefix argument REMEASURE, re-measure every character even if cached.
Newlines, invisible characters and characters carrying a `display'
property (including justify-stamped spaces, whose natural width the
stamp path already caches) are skipped.

Then recompute `text-align--line-next-word-prop' at every stamped line
BOL in the paragraph from the now-warm cache, and report old and new
values.  The next-word width is cache-only (a miss counts as 0 px), so a
large old/new difference shows the underflow check was working from a
cold cache.  Lines are located via `text-align--line-length-prop', so a
stale length from an earlier layout gives a stale word position."
  (interactive "P")
  (let* ((win   (get-buffer-window (current-buffer)))
         (avail (and win (face-extra-window-text-width win))))
    (unless avail
      (user-error "Buffer is not displayed in a window"))
    (let* ((para   (face-extra--paragraph-bounds (point) (point)))
           (beg    (car para))
           (end    (cdr para))
           (cache  (or text-align--char-width-cache
                       (setq text-align--char-width-cache
                             (make-hash-table :test #'equal))))
           (before (hash-table-count cache))
           (hits 0) (measured 0) (skipped 0)
           (changes nil) (lines 0))
      (let ((pos beg))
        (while (< pos end)
          (let ((ch (char-after pos)))
            (if (or (null ch)
                    (eq ch ?\n)
                    (get-text-property pos 'invisible)
                    (get-text-property pos 'display))
                (setq skipped (1+ skipped))
              (let ((key (face-extra--char-key pos)))
                (when remeasure (remhash key cache))
                (if (gethash key cache)
                    (setq hits (1+ hits))
                  ;; Measured without the line prefix (see
                  ;; `face-extra-char-pixel-width').
                  (face-extra-char-pixel-width pos win)
                  (setq measured (1+ measured))))))
          (setq pos (1+ pos))))
      (with-silent-modifications
        (let ((pos beg))
          (while (< pos end)
            (let ((len (get-text-property pos text-align--line-length-prop)))
              (when (and len (> len 0))
                (let ((lend (+ pos len)))
                  (when (< lend (point-max))
                    (let* ((word-end (save-excursion
                                       (goto-char lend)
                                       (skip-chars-forward "^ \t\n")
                                       (point)))
                           (new (and (> word-end lend)
                                     (face-extra-word-pixel-width
                                      lend word-end win)))
                           (old (get-text-property
                                 pos text-align--line-next-word-prop)))
                      (setq lines (1+ lines))
                      (when (and new (> new 0))
                        (put-text-property pos (1+ pos)
                                           text-align--line-next-word-prop new))
                      (unless (equal old new)
                        (push (list pos old new) changes)))))))
            (setq pos (1+ pos)))))
      (message "jd warm: para [%d,%d) cache %d -> %d (hits=%d measured=%d skipped=%d); next-word: %d lines, %d changed %S"
               beg end before (hash-table-count cache)
               hits measured skipped lines (length changes)
               (seq-take (nreverse changes) 20)))))

(defun text-align--justify-debug-echo ()
  "Echo justification metrics for the visual line at point.
Active via `post-command-hook' when `text-align-justify-debug-mode' is on.
Fires only when point is at visual-line beginning position."
  (when (and (bound-and-true-p text-align-justify-debug-mode)
             (= (point) (save-excursion (beginning-of-visual-line) (point))))
    (let* ((win   (get-buffer-window (current-buffer)))
           (avail (and win (face-extra-window-text-width win))))
      (when avail
        (let* ((lbeg (point))
               (lend (save-excursion (vertical-motion 1)
                                     (min (point-max) (point))))
               ;; zone = avail for justify: right margin is baked into
               ;; text-px via the after-string overlay.
               (zone     avail)
               (text-px  (car (window-text-pixel-size win lbeg lend (* 2 avail))))
               (slack    (- zone text-px)))
          ;; Collect and trim spaces the same way the stamp function does.
          ;; Skip spaces inside display overlays (mirrors the guard in
          ;; `text-align--stamp').
          (let ((spaces nil)
                (pos    lbeg))
            (while (< pos (1- lend))
              (unless (get-text-property pos 'invisible)
                (when (and (= (char-after pos) ?\s)
                           (not (get-text-property pos 'display))
                           (not (cl-some
                                 (lambda (ov) (overlay-get ov 'display))
                                 (overlays-at pos))))
                  (push pos spaces)))
              (setq pos (1+ pos)))
            (let ((ordered (nreverse spaces)))
              (while (and ordered
                          (let ((p (1+ (car (last ordered)))))
                            (while (and (< p (1- lend))
                                        (eq (char-syntax (char-after p)) ?\ ))
                              (setq p (1+ p)))
                            (>= p (1- lend))))
                (setq ordered (butlast ordered)))
              (let* ((n          (length ordered))
                     (natural-px (if (> n 0)
                                    (text-align--natural-space-px
                                     win (car ordered) avail)
                                  0))
                     (base-extra (if (> n 0) (/ slack n) 0))
                     (remainder  (if (> n 0) (% slack n) 0))
                     (widths     (cl-loop for i from 0 below n
                                          collect (+ natural-px base-extra
                                                     (if (< i remainder) 1 0)))))
                (message "line=%dpx  zone=%dpx  slack=%dpx  n=%d  extra=%dpx  widths=%S"
                         text-px zone slack n
                         (- (apply #'+ widths) (* n natural-px))
                         widths))))))))  )

;;;###autoload
(define-minor-mode text-align-justify-debug-mode
  "Show justification metrics in the echo area at visual-line BOL.

When active:
  - Moving point to visual-line BOL echoes: measured line width, zone,
    slack, space count, sum of distributed widths, per-space width list.
  - The lend-1 character of each justified visual line is painted with a
    green background so the wrap boundary is visible."
  :lighter " JDbg"
  (if text-align-justify-debug-mode
      (add-hook 'post-command-hook #'text-align--justify-debug-echo nil t)
    (remove-hook 'post-command-hook #'text-align--justify-debug-echo t)
    ;; Clear any lingering lend markers.
    (text-align--justify-clear (point-min) (point-max))))

(defun text-align--line-hash (lbeg lend)
  "Return the record hash of the visual line [LBEG, LEND).
Stored at LBEG by `text-align--apply' and compared by `text-align--intact-end'
and the hash-hit shortcut.  It covers what decides where the line wraps:
the text of the line and, for a wrapped line, the first word after it (a
shortened word there can flow up and move this line's end), the face at LBEG
\(margins), the `invisible' and `display' runs in that range (our own
justify stamps excluded: they are cleared before every walk and rewritten
after it), `face-extra--layout-gen' (font, scale, window width) and the
pixel width of the text area of the window showing the buffer.  The width is
there as well because `window-size-change-functions' runs after the
redisplay that changed it (inferred, not verified): a walk made during that
redisplay would otherwise trust records made at the old width, as when a
config resizes the frame while the buffer loads.  Known gap: a face change
inside the line that alters widths without altering the text is not seen."
  (let* ((hend (if (eq (char-after (1- lend)) ?\n)
                   lend
                 (save-excursion
                   (goto-char lend)
                   (skip-chars-forward "^ \t\n")
                   (point))))
         (sig nil)
         (pos lbeg))
    (while (< pos hend)
      (when (invisible-p pos)
        (push (cons 'i (- pos lbeg)) sig))
      (setq pos (next-single-char-property-change pos 'invisible nil hend)))
    (setq pos lbeg)
    (while (< pos hend)
      (let ((v (get-char-property pos 'display)))
        (when (and v (not (get-text-property pos text-align--justify-prop)))
          (push (cons 'd (cons (- pos lbeg) v)) sig)))
      (setq pos (next-single-char-property-change pos 'display nil hend)))
    ;; Overlay `before-string's (org-cite-appear shows its strings so): a
    ;; changed string changes the line's width and where it wraps.
    (dolist (ov (overlays-in lbeg hend))
      (let ((s (overlay-get ov 'before-string)))
        (when (and (stringp s) (overlay-get ov 'invisible))
          (push (list 'b (- (overlay-start ov) lbeg) (substring-no-properties s))
                sig))))
    (sxhash-equal
     (list face-extra--layout-gen
           (let ((win (get-buffer-window (current-buffer))))
             (and win (window-body-width win t)))
           (or (get-text-property lbeg 'font-lock-face)
               (get-text-property lbeg 'face))
           (buffer-substring-no-properties lbeg hend)
           sig))))

(defun text-align--intact-end (lbeg)
  "Return the end of the visual line at LBEG if its stored record is intact.
The `:intact-end' callback of `text-align'.  LBEG must be a known visual
line start.  The record is the line length stored by `text-align--stamp'
and the hash stored by `text-align--apply'; it is intact when the hash
still matches (`text-align--line-hash'), i.e. nothing that decides where
the line wraps has changed, so the line wraps where it did.  Returns nil
for a line without a record (never stamped, a paragraph-final line, a
record cleared by `text-align--justify-clear')."
  (let ((len  (get-text-property lbeg text-align--line-length-prop))
        (hash (get-text-property lbeg text-align--line-hash-prop)))
    (when (and (integerp len) (> len 0) hash)
      (let ((lend (+ lbeg len)))
        (and (<= lend (point-max))
             (not (eq (char-after (1- lend)) ?\n))
             (eq hash (text-align--line-hash lbeg lend))
             lend)))))

(defun text-align--store-final-natural (lbeg lend)
  "Store the natural width of the paragraph-final line [LBEG, LEND).
A final line is never stamped for justify, but its width lets
`face-extra' predict overflow while the user types at the end of the
paragraph, so a keystroke there needs no reflow (ARCHITECTURE.org §2.5a,
step 5).  Stores the text-only width (the newline excluded, the left
reservation subtracted) as `text-align--line-natural-prop' at LBEG,
with the content hash.  Removes the per-line properties a wrapped line
leaves behind first (length, justified sentinel, next word), so a line that
became final does not look stamped.  A hash hit with a stored width does
nothing.  Needs a live window; without one, or for an empty line, does
nothing.  Must run inside `with-silent-modifications'."
  (let ((win (get-buffer-window (current-buffer)))
        (tend (1- lend)))
    (when (and win (> tend lbeg))
      (let ((hash (text-align--line-hash lbeg lend)))
        (unless (and (eq hash (get-text-property lbeg text-align--line-hash-prop))
                     (get-text-property lbeg text-align--line-natural-prop)
                     (not (get-text-property lbeg
                                             text-align--line-justified-prop)))
          (let* ((left (or (car (face-extra-line-reserve
                                 lbeg
                                 (if (= lbeg (save-excursion
                                               (goto-char lbeg)
                                               (line-beginning-position)))
                                     'first
                                   'continuation)))
                           0))
                 (px   (- (car (window-text-pixel-size
                                win lbeg tend (* 2 (window-body-width win t))))
                          left)))
            (remove-text-properties lbeg lend
                                    (list text-align--line-hash-prop      nil
                                          text-align--line-natural-prop   nil
                                          text-align--line-length-prop    nil
                                          text-align--line-justified-prop nil
                                          text-align--line-next-word-prop nil))
            (put-text-property lbeg (1+ lbeg)
                               text-align--line-natural-prop (float px))
            (put-text-property lbeg (1+ lbeg)
                               text-align--line-hash-prop hash)))))))

(defun text-align--apply (spans)
  "Apply text alignment for SPANS from `face-extra--dispatch-pass3'.

SPANS is a list of (lbeg lend value) triples, one per visual line.
Apply functions must NOT call `vertical-motion'.

Dispatches on value:
  `center'      — stamps a centering `line-prefix'/`wrap-prefix' at lbeg.
  `right'       — stamps a right-align prefix at lbeg.
  `justify'     — distributes slack across interword spaces; skips last
                  line of paragraph.
  `test-marker' — dev stub: highlights the character-position midpoint
                  in hot pink; use `face-extra-add-relative' with value
                  `test-marker' to activate.
Mode guard enforced by dispatcher via :mode \\='text-align-mode."
  (with-silent-modifications
      (dolist (span spans)
        (let ((lbeg  (nth 0 span))
              (lend  (nth 1 span))
              (value (nth 2 span)))
          (pcase value
            ((or 'center 'right)
             (text-align--stamp lbeg lend value))
            ('justify
             ;; Paragraph-final guard: last line of paragraph is left-aligned.
             ;; text-align--stamp has the same guard internally, but checking
             ;; here avoids the function call overhead on every final line.
             ;; A final line is not stamped, but its natural width is stored
             ;; so typing at the end of a paragraph needs no reflow.
             (if (eq (char-after (1- lend)) ?\n)
                 (text-align--store-final-natural lbeg lend)
               ;; Ring-live skip: when post-command-ring-walk owns point's line
               ;; (ring-lbeg = vline-beg), leave those stamps untouched.
               ;; pre-clear-stamps also skipped this line, so its justified
               ;; sentinel is still t; overwriting the ring's Bresenham
               ;; distribution with a re-measured one causes visible jitter.
               ;; On overflow, post-command-reflow clears ring-lbeg first,
               ;; so this condition is false and the line is re-measured.
               (unless (and text-align--ring-lbeg
                            (eql text-align--ring-lbeg
                                 (text-align--live-line-beg))
                            (= lbeg text-align--ring-lbeg))
                 ;; Pre-clear has already removed justify stamps so vertical-motion
                 ;; during the walk sees natural geometry.  Now check whether
                 ;; content has changed since the last stamp.
                 ;;
                 ;; Hash hit  → pass cached natural-px to stamp; it skips
                 ;;             window-text-pixel-size.  O(spaces) per line.
                 ;; Hash miss → pass nil; stamp measures fresh.
                 ;;
                 ;; No short-circuit: every non-final line is always visited so
                 ;; re-stamps are applied even on lines below an overflow.
                 (let* ((hash           (text-align--line-hash lbeg lend))
                        (cached-hash    (get-text-property lbeg text-align--line-hash-prop))
                        (cached-natural (get-text-property lbeg text-align--line-natural-prop)))
                   (when text-align--debug-delete
                     (message "jd apply: lbeg=%s lend=%s hash=%s cached-natural=%s"
                              lbeg lend
                              (if (eq hash cached-hash) "HIT" "miss")
                              cached-natural))
                   (text-align--stamp lbeg lend 'justify
                                      (and (eq hash cached-hash) cached-natural))
                   ;; Store hash after stamp so stamp's per-line metadata cleanup
                   ;; (remove from [lbeg,lend)) fires first.
                   (put-text-property lbeg (1+ lbeg)
                                      text-align--line-hash-prop hash)))))
            ('test-marker
             (let ((mid (/ (+ lbeg lend) 2)))
               (when (and (> lend lbeg)
                          (< mid lend)
                          (not (eq (char-after mid) ?\n)))
                 (put-text-property mid (1+ mid)
                                    'face '( :background "#ff0066"
                                             :foreground "white"
                                             :weight bold))
                 (put-text-property mid (1+ mid) text-align--prop t)))))))))

(defun text-align--clear-marker (_cookie)
  "No-op `:clear' callback for `text-align' registration.
Per-buffer text properties are cleaned up by `text-align-clear'
on mode disable or the next dispatch cycle."
  nil)

(defun text-align--ring-walk (char-px natural-px)
  "Reduce `text-align--space-ring' by CHAR-PX pixels, updating display stamps.
NATURAL-PX is the natural (unstamped) width of one space on this line.

Removes 1 pixel per step, advancing `text-align--ring-cursor-idx' backward
by 1 on each step (wrapping from 0 to n-1).  Starting from the last long
space (remainder-1) and working backward, this matches the Bresenham
stamp direction: the last long space loses its extra pixel first, then
the one before it, etc., producing the same distribution as a full reflow."
  (let* ((ring text-align--space-ring)
         (n    (length ring))
         (idx  (or text-align--ring-cursor-idx (1- n))))
    (dotimes (_ char-px)
      (let* ((cell  (nth idx ring))
             (extra (cdr cell)))
        (when (> extra 0)
          (setcdr cell (1- extra))
          (let ((pos (marker-position (car cell))))
            (when pos
              (with-silent-modifications
                (if (> (cdr cell) 0)
                    (put-text-property pos (1+ pos)
                                       'display
                                       `(space :width (,(+ natural-px (cdr cell)))))
                  (remove-text-properties pos (1+ pos)
                                          (list 'display             nil
                                                text-align--justify-prop nil)))))))
        ;; Advance cursor backward on every step, wrapping at 0.
        (setq idx (if (> idx 0) (1- idx) (1- n)))))
    (setq text-align--ring-cursor-idx idx)))

(defun text-align--reverse-ring-walk (char-px natural-px)
  "Restore CHAR-PX pixels to `text-align--space-ring', updating display stamps.
NATURAL-PX is the natural (unstamped) width of one space on this line.

The inverse of `text-align--ring-walk': advances
`text-align--ring-cursor-idx' forward by 1 on each step (wrapping from
n-1 to 0) and adds 1 pixel — undoing the most recent reductions in
reverse order so the distribution converges back toward Bresenham."
  (let* ((ring text-align--space-ring)
         (n    (length ring))
         (idx  (or text-align--ring-cursor-idx (1- n))))
    (dotimes (_ char-px)
      ;; Advance cursor forward to the last-reduced space and add 1px.
      (setq idx (if (< idx (1- n)) (1+ idx) 0))
      (let ((cell (nth idx ring)))
        (setcdr cell (1+ (cdr cell)))
        (let ((pos (marker-position (car cell))))
          (when pos
            (with-silent-modifications
              (put-text-property pos (1+ pos) 'display
                                 `(space :width (,(+ natural-px (cdr cell)))))
              (put-text-property pos (1+ pos)
                                 text-align--justify-prop t))))))
    (setq text-align--ring-cursor-idx idx)))

(defun text-align--ring-valid-p (lbeg)
  "Non-nil if the space ring exists and was built for the line starting at LBEG."
  (and lbeg
       text-align--space-ring
       text-align--ring-lbeg
       (= text-align--ring-lbeg lbeg)))

(defun text-align--space-natural-px (pos)
  "Return the cached natural pixel width of the space at POS, or nil.
Looked up under the display-less key, as `ring-walk' does: the cache key
includes `display', so asking `text-align--natural-space-px' about a stamped
space would measure the stamp.  nil when the face has no entry (not yet
measured, or cleared by a scale change) or POS has no face."
  (when text-align--char-width-cache
    (let ((f (or (get-text-property pos 'font-lock-face)
                 (get-text-property pos 'face))))
      (and f (gethash (cons (cons f ?\s) nil)
                      text-align--char-width-cache)))))

(defvar-local text-align--ring-rebuilds 0
  "Number of space rings rebuilt from a line's stamps in this buffer.")

(defvar-local text-align--ring-refusals 0
  "Number of times a rebuild of the space ring was refused in this buffer.
The reason is left in the `note' of the line context (and so in the log).")

(defun text-align--rebuild-ring (ctx)
  "Build the space ring of CTX's line from the stamps the line carries.
Return non-nil and store the ring (`text-align--space-ring', `-ring-lbeg',
`-ring-cursor-idx') when the line's stamps can be trusted; else return nil
and leave the ring alone.  Leaves \"rebuilt\" or \"refused:REASON\" in the
`note' of CTX.  No layout and no measurement beyond the cached width of a
space: the line's extra pixels are read off its `display' stamps.

The stamps are trusted only if the line is marked justified, its stored
length and hash still match the text (nothing edited it since it was
stamped), and the extras add up to the slack the line was stamped with,
`avail' minus the stored natural width, to within a pixel.  A refusal
means the caller takes the reflow path, as it did before the ring could be
rebuilt.  Called before the insertion, from `text-align--pre-change'
\(ARCHITECTURE.org, step 11)."
  (let* ((lbeg  (face-extra-line-beg ctx))
         (lend  (face-extra-line-next-beg ctx))
         (nat   (face-extra-line-natural ctx))
         (avail (face-extra-line-avail ctx))
         (win   (get-buffer-window (current-buffer)))
         (why
          (cond
           ((not (and lbeg lend win)) 'no-line)
           ((not (and nat avail)) 'no-width)
           ((not (get-text-property lbeg text-align--line-justified-prop))
            'not-justified)
           ((not (eql (get-text-property lbeg text-align--line-length-prop)
                      (- lend lbeg)))
            'length)
           ((not (eql (get-text-property lbeg text-align--line-hash-prop)
                      (text-align--line-hash lbeg lend)))
            'hash)))
         (entries nil) (cursor 0))
    (unless why
      (let* ((spaces     (text-align--justify-spaces lbeg lend t))
             ;; The natural width of a space, from the display-less cache
             ;; key (live: asking about a stamped space measured the stamp
             ;; and every rebuild was refused).
             (natural-px (and spaces
                              (text-align--space-natural-px (car spaces))))
             (sum 0) (best -1) (least nil) (i 0))
        (cond
         ((null spaces) (setq why 'no-spaces))
         ((not (and natural-px (> natural-px 0))) (setq why 'no-space-width))
         (t
          (dolist (sp spaces)
            (let* ((disp  (get-text-property sp 'display))
                   ;; A stamp is `(space :width (N))': the plist value is
                   ;; the list (N), the width its car.
                   (width (and (consp disp) (eq (car disp) 'space)
                               (car-safe (plist-get (cdr disp) :width))))
                   (extra (cond ((null disp) 0)
                                ((and (numberp width) (>= width natural-px))
                                 (- width natural-px)))))
              (if (null extra)
                  (setq why 'bad-stamp)
                (setq sum (+ sum extra))
                (when (>= extra best) (setq best extra cursor i))
                (when (or (null least) (< extra least)) (setq least extra))
                (push (cons (copy-marker sp t) extra) entries)))
            (setq i (1+ i)))
          ;; The stamp's cursor is the last space with the extra pixel
          ;; (remainder - 1); with every extra equal that is index 0.
          (when (eql best least) (setq cursor 0))
          (when (and (null why)
                     (> (abs (- sum (- avail nat))) 1))
            (setq why 'sum))))))
    (setf (face-extra-line-note ctx)
          (if why (format "refused:%s" why) "rebuilt"))
    (if why
        (progn (cl-incf text-align--ring-refusals) nil)
      (cl-incf text-align--ring-rebuilds)
      (setq text-align--space-ring      (nreverse entries)
            text-align--ring-lbeg       lbeg
            text-align--ring-cursor-idx cursor)
      t)))

(defun text-align--prepare-space-delete (ctx del-pos)
  "Prepare the ring for deleting the stamped space at DEL-POS; non-nil if done.
Removes the space's entry from `text-align--space-ring' (its marker would
collapse onto the next character once the space is gone) and sets
`text-align--pending-delete-px' to the width the other spaces must take up:
the space's natural width plus the extra pixels it carried.  Also puts the
natural width in CTX's `edit-px': `face-extra' measured the stamped space,
and subtracting that from the line's stored natural width would leave it
too small by the extra (ARCHITECTURE.org, step 11, point 8).  Returns nil,
changing nothing, when DEL-POS is not in the ring, the natural width is not
cached, or no other space would be left to take the pixels."
  (let* ((ring text-align--space-ring)
         (cell (cl-find-if (lambda (c) (eql (marker-position (car c)) del-pos))
                           ring))
         (sp   (and cell (text-align--space-natural-px del-pos))))
    (when (and cell sp (> (length ring) 1))
      (let* ((k    (cl-position cell ring))
             (idx  text-align--ring-cursor-idx)
             (left (delq cell (copy-sequence ring)))
             (n    (length left)))
        (set-marker (car cell) nil)
        (setq text-align--space-ring left
              ;; Keep the cursor on the same space where it still exists.
              text-align--ring-cursor-idx
              (cond ((null idx) nil)
                    ((> idx k) (1- idx))
                    ((= idx k) (if (> k 0) (1- k) (1- n)))
                    (t idx))
              text-align--pending-delete-px (+ sp (cdr cell))
              text-align--pending-action    'reverse-ring-walk)
        (setf (face-extra-line-edit-px ctx) sp)
        t))))

(defun text-align--post-command-reverse-ring-walk (ctx)
  "Restore justify stamps after a deletion.
Called from `text-align--post-change'.  CTX is the `face-extra-line'
context captured before the edit; its `beg' is the pre-edit visual BOL
\(the live visual-line cache is not consulted: a deletion invalidates
it).  Uses `text-align--pending-delete-px' (the deleted character's
width) and calls `text-align--reverse-ring-walk' to add pixels back to
spaces; the line's natural width is kept by `face-extra'.
Falls through to `text-align--post-command-delete-restamp' if any
condition cannot be satisfied — ensures stamps are never left stale."
  (let ((walked nil)
        (vbeg   (face-extra-line-beg ctx)))
    (when text-align--debug-delete
      (message "jd del-post: pending=%s ring=%s lbeg=%s vbeg=%s"
               text-align--pending-delete-px
               (and text-align--space-ring t)
               text-align--ring-lbeg
               vbeg))
    (when (and text-align--pending-delete-px
               (text-align--ring-valid-p vbeg))
      (let* ((char-px     text-align--pending-delete-px)
             ;; Look up natural space width.  Use nil as the face key for
             ;; bare body text (no font-lock-face or face property) — the
             ;; body remap gives it a consistent space width that was
             ;; already cached under (nil . ?\s) by text-align--natural-space-px.
             (natural-space-px
              (when (and text-align--space-ring text-align--char-width-cache)
                (let* ((sp  (marker-position (caar text-align--space-ring)))
                       (f   (and sp (or (get-text-property sp 'font-lock-face)
                                        (get-text-property sp 'face)))))
                  (gethash (cons (cons f ?\s) nil) text-align--char-width-cache)))))
        (when text-align--debug-delete
          (message "jd del-post: char-px=%s natural-space-px=%s"
                   char-px natural-space-px))
        (when natural-space-px
          (text-align--reverse-ring-walk char-px natural-space-px)
          (setq walked t))))
    ;; If ring walk could not complete for any reason, fall back to a
    ;; full restamp so stamps are never silently left stale.
    (unless walked
      (when text-align--debug-delete
        (message "jd del-post: FALLBACK walked=nil"))
      (setq text-align--ring-lbeg       nil
            text-align--space-ring       nil
            text-align--ring-cursor-idx  nil)
      (text-align--post-command-delete-restamp ctx)))
  (setq text-align--pending-delete-px nil))

(defun text-align--post-command-delete-restamp (ctx)
  "Restamp the edited visual line with a fresh measurement after deletion.
Called from `text-align--post-change' (or as the fallback of
`text-align--post-command-reverse-ring-walk').  CTX is the pre-edit
`face-extra-line' context.  Fallback for when the ring is stale or a
space character was deleted.  Recomputes visual-line end via
`vertical-motion' on post-deletion content from the context's `start-beg'
\(the pre-edit BOL of the edited line, still a line start because a
deletion inside the line cannot move its BOL) and calls
`text-align--stamp' directly — no ring, no hash walk.  Edits that belong
to the previous line (`start-beg' before `beg') take the reflow path
instead."
  (let ((lbeg (face-extra-line-start-beg ctx)))
    (when (and lbeg (<= lbeg (point-max)))
      (let ((lend (save-excursion
                    (goto-char lbeg)
                    (let ((fontification-functions nil))
                      (vertical-motion 1))
                    (point)))
            (text-align--edit-line-beg lbeg))
        (when text-align--debug-delete
          (message "jd del-restamp: lbeg=%s lend=%s" lbeg lend))
        (when (< lbeg lend)
          ;; The edit left the line unfontified.  Measuring it in
          ;; `text-align--stamp' makes redisplay fontify it, which runs the
          ;; pass-3 walk INSIDE that measurement: the walk justifies the
          ;; line, the outer measurement then reads the stamped width
          ;; (text-px = zone, slack 0) and overwrites the line's stored
          ;; natural width with it (measured: 764 stored for a 741 px
          ;; line, so the next underflow was predicted far too late).
          ;; Fontify first, outside any measurement; the walk stamps the
          ;; line, and only a line it did not stamp is stamped here.
          (jit-lock-fontify-now lbeg lend)
          (unless (get-text-property lbeg text-align--line-justified-prop)
            (text-align--stamp lbeg lend 'justify nil)))
        (when text-align--debug-delete
          (message "jd del-restamp: after stamp ring=%s ring-lbeg=%s natural=%s final=%s justified=%s"
                   (and text-align--space-ring t)
                   text-align--ring-lbeg
                   (get-text-property lbeg text-align--line-natural-prop)
                   (and (> lend lbeg) (eq (char-before lend) ?\n))
                   (get-text-property lbeg text-align--line-justified-prop)))))))

(defun text-align--post-command-reflow (ctx)
  "Reflow the paragraph at point after overflow or underflow.
Called from `text-align--post-change' (and directly from
`text-align--post-command-ring-walk' on overflow).  CTX is the pre-edit
`face-extra-line' context.  Performs a pass-3 walk starting from the
edited visual line so the cascade from a line overflow is corrected
before redisplay.  The walk starts at the paragraph's first line, or the
edited line when known, and ends at the paragraph or window end.  A line
with an intact stored record is hopped, not laid out
\(`face-extra--line-end-from'), so the layout cost follows the cascade
\(the lines whose boundaries moved).  Every line is still restamped, and
the content hash in `text-align--apply' skips the measurement for the
lines that did not change."
  (let* ((para  (face-extra--paragraph-bounds (point) (point)))
         (cbeg  (face-extra-line-start-beg ctx))
         (start (or (and cbeg
                         (>= cbeg (car para))
                         (<= cbeg (cdr para))
                         cbeg)
                    (car para)))
         ;; Point's line gets the ring only when the pre-edit BOL is still a
         ;; line start, i.e. the edit did not belong to the previous line.
         (text-align--edit-line-beg
          (and (eql (face-extra-line-start-beg ctx) (face-extra-line-beg ctx))
               (face-extra-line-beg ctx)))
         (win   (get-buffer-window (current-buffer)))
         ;; Cap the synchronous walk at the window's last visible position.
         ;; Off-screen lines cannot be seen before the next redisplay, so
         ;; walking them wastes cycles.  jit-lock handles them lazily when
         ;; they scroll into view; the content-hash check makes those passes
         ;; O(1) per already-correct line.
         ;; TEMPORARY EXPERIMENT: UPDATE nil.  `(window-end win t)' lays out
         ;; the whole visible window after every edit (measured: ~1,000
         ;; samples, 4% of a typing profile) and, as a side effect, forced
         ;; the jit-lock fontification of the edited chunk with pass 3
         ;; skipped (`face-extra--pass3-skip') so none runs inside it.
         ;; Without UPDATE the value is BUF_Z - window_end_pos from the last
         ;; redisplay, which tracks insertions.  The fontification is done
         ;; explicitly below instead, over [START, END) only, before any
         ;; measurement: left to the measurement in `text-align--stamp' it
         ;; runs a pass-3 walk inside it (measured: `jit-lock-function'
         ;; inside `window-text-pixel-size'), the failure described in
         ;; `text-align--post-command-delete-restamp'.  Revert both this and the
         ;; `jit-lock-fontify-now' call below to `(window-end win t)' if
         ;; unjustified or unspaced lines appear.
         (wend  (and win (window-end win)))
         (end   (if (and wend (< wend (cdr para))) wend (cdr para))))
    (when win
      (let ((face-extra--pass3-skip face-extra-skip-forced-pass3))
        (jit-lock-fontify-now start end)))
    ;; Nil the ring before the walk so pre-clear and apply treat point's
    ;; line as a normal (non-ring-managed) line and re-measure it.
    (when text-align--debug-delete
      (message "jd reflow: start=%s end=%s edit-beg=%s pt=%s"
               start end text-align--edit-line-beg (point)))
    (setq text-align--ring-lbeg  nil
          text-align--space-ring nil)
    (setq face-extra--pass3-force-full t)
    (face-extra--dispatch-pass3 start end)
    (when text-align--debug-delete
      (message "jd reflow: walked ring=%s ring-lbeg=%s"
               (and text-align--space-ring t)
               text-align--ring-lbeg))
    ;; Nil the ring AGAIN after the walk.  `text-align--stamp' rebuilds the
    ;; ring for whichever visual line contains `face-extra--vline-beg'.  But
    ;; `face-extra--vline-beg' is set by pre-command — before the character
    ;; is inserted — so it still points to the pre-overflow line N even
    ;; though point has since moved to line N+1 (where the word wrapped).
    ;; The ring built during the walk is therefore for the wrong line.
    ;; Discarding it here means the first keystroke on N+1 goes through the
    ;; stale path (safe fallback), and the idle flush rebuilds the ring for
    ;; the correct line once `face-extra--vline-beg' has been updated by the
    ;; next pre-command.
    ;;
    ;; Exception: when point is still on the line the ring was built for
    ;; (ordinary mid-line typing, no wrap moved it) the ring the walk just
    ;; built is valid and is kept, so the next keystroke takes the cheap
    ;; ring-walk path instead of another stale-path reflow.
    ;; "Still on the ring's line" is decided without `vertical-motion':
    ;; `text-align--stamp' stored the line length at lbeg, so the line is
    ;; [lbeg, lbeg + length) and point must lie inside it.
    (let* ((lbeg (and text-align--space-ring text-align--ring-lbeg))
           (len  (and lbeg (get-text-property lbeg text-align--line-length-prop))))
      (unless (and len
                   (<= lbeg (point))
                   (< (point) (+ lbeg len)))
        (setq text-align--ring-lbeg      nil
              text-align--space-ring      nil
              text-align--ring-cursor-idx nil)
        (when text-align--debug-delete
          (message "jd reflow: ring discarded (pt=%s ring-lbeg=%s len=%s)"
                   (point) lbeg len))))
    ;; The reflow runs on overflow, underflow, and (on cold rings) on most
    ;; keystrokes with no wrap change at all, so the cached visual line may
    ;; or may not still match the display.  Re-check it AFTER the walk
    ;; (stamping above consults it to decide which line gets the ring):
    ;; one `vertical-motion', and the cache is kept if nothing moved.
    (face-extra-vline-refresh)))

(defun text-align--post-command-ring-walk (ctx)
  "Update justify stamps after a self-insert.
Called from `text-align--post-change'.  CTX is the pre-edit
`face-extra-line' context.  Looks up the just-typed character's pixel
width (caching on miss) and walks `text-align--space-ring' to reclaim that
many pixels of slack.  Overflow is not decided here: `face-extra' keeps the
line's natural width and reports it as WRAP, and `text-align--post-change'
reflows instead of calling this."
  (when (text-align--ring-valid-p (face-extra-line-beg ctx))
    (let* ((pos     (1- (point)))
           (win     (get-buffer-window (current-buffer)))
           ;; Cached, or measured once without the line prefix; an
           ;; invisible character adds nothing.
           (char-px (and win (>= pos (point-min))
                         (or (face-extra-char-pixel-width pos win) 0)))
           (natural-space-px
            (when (and char-px text-align--char-width-cache)
              (let* ((sp (marker-position (caar text-align--space-ring)))
                     (f  (and sp (or (get-text-property sp 'font-lock-face)
                                     (get-text-property sp 'face)))))
                (and f (gethash (cons (cons f ?\s) nil)
                                text-align--char-width-cache))))))
      (when natural-space-px
        (text-align--ring-walk char-px natural-space-px)))))

(defun text-align--post-change (ctx wrap)
  "`:post-change' handler for justify: run the action chosen pre-edit.
CTX is the `face-extra-line' context passed to `text-align--pre-change'
\(same instance, so its positions are pre-edit).  WRAP is the wrap event
`face-extra' predicted before the edit or found from the new natural width
\(`overflow', `underflow' or nil).  Any wrap takes the reflow path whatever
was chosen pre-edit: a ring-walk or restamp of one line cannot move words
between lines.  Otherwise dispatches on `text-align--pending-action'.
Clears the action."
  (let ((action text-align--pending-action))
    (setq text-align--pending-action nil)
    (cond
     ((and wrap (not (eq action 'reflow)))
      (when text-align--debug-delete
        (message "jd post: wrap=%s overrides action=%s" wrap action))
      ;; The ring describes a line whose words are about to move.
      (setq text-align--space-ring      nil
            text-align--ring-cursor-idx nil
            text-align--pending-delete-px nil)
      (text-align--post-command-reflow ctx))
     (t
      (pcase action
        ('reflow            (text-align--post-command-reflow ctx))
        ;; A typed space on a warm ring: take its width back from the ring
        ;; first, so the reflow's forced jit-lock sees a line of the zone's
        ;; width, not one a space too wide (which wraps its last word down).
        ;; The ring lacks the new gap, so it is dropped before the reflow
        ;; rebuilds it.
        ('space-reflow
         (text-align--post-command-ring-walk ctx)
         (setq text-align--space-ring      nil
               text-align--ring-cursor-idx nil)
         (text-align--post-command-reflow ctx))
        ('ring-walk         (text-align--post-command-ring-walk ctx))
        ('reverse-ring-walk (text-align--post-command-reverse-ring-walk ctx))
        ('delete-restamp    (text-align--post-command-delete-restamp ctx)))))))

(defun text-align--pre-change (ctx wrap)
  "`:pre-change' handler for justify: clear stamps and choose a post action.
CTX is the `face-extra-line' context for point's visual line (its `beg'
and `next-beg' are the visual-line bounds before the edit).  WRAP is the
wrap event `face-extra' predicts for this keystroke from the line's stored
natural width: `overflow' (a typed character will not fit), `underflow' (a
deletion lets the next line's first word flow up) or nil.  Sets
`text-align--pending-action' for `text-align--post-change'.

When the ring is warm, skips clearing so the line stays justified
throughout; the ring-walk redistributes slack after the edit.
When the ring is stale, clears stamps as a fallback.

For self-inserting commands:
- predicted overflow: clear the next line's stamps (clean geometry) and
  reflow after the edit;
- ring valid for this line, or rebuilt from the line's stamps by
  `text-align--rebuild-ring' (cold ring, justified line, no overflow
  predicted): `ring-walk'; a space `space-reflow' (reclaim its width from
  the ring, then discard the ring and reflow);
- otherwise reflow, first clearing the next line's stamps when the line's
  natural width is unknown (no data: be conservative)."
  (setq text-align--pending-action nil)
  (let ((vbeg (face-extra-line-beg ctx))
        (vend (face-extra-line-next-beg ctx)))
  (when (memq this-command face-extra--insert-commands)
    (let ((ring-warm
           (cond
            ((text-align--ring-valid-p vbeg)
             (setf (face-extra-line-note ctx) "warm")
             t)
            ;; An overflow reflows whatever the ring says; and a line that
            ;; carries no justify stamps has nothing to rebuild from.
            ((or (eq wrap 'overflow)
                 (not vbeg)
                 (not (get-text-property vbeg text-align--line-justified-prop)))
             nil)
            ;; Cold ring, stamped line: read the ring off the stamps
            ;; before the insertion (ARCHITECTURE.org, step 11).
            (t (text-align--rebuild-ring ctx)))))
      (cond
       ((eq wrap 'overflow)
        (when text-align--debug
          (message "jd pre: OVERFLOW predicted natural=%s avail=%s"
                   (face-extra-line-natural ctx) (face-extra-line-avail ctx)))
        ;; A final line's next line belongs to the next paragraph, and an
        ;; overflow there makes a new final line, not a cascade: nothing
        ;; to clear.
        (unless (face-extra-line-final-p ctx)
          (let ((next-end (save-excursion
                            (goto-char vend)
                            (let ((fontification-functions nil))
                              (vertical-motion 1))
                            (point))))
            (text-align--justify-clear vend next-end)))
        (setq text-align--pending-action 'reflow))
       (ring-warm
        (if (eq last-command-event ?\s)
            (progn
              (when text-align--debug
                (message "jd pre: SPACE warm — ring-walk, then reflow"))
              ;; The ring stays: post-change reclaims the space's width from
              ;; it before the reflow, so the line the reflow's forced
              ;; jit-lock lays out is not too wide (ARCHITECTURE.org, step
              ;; 10).  The reflow then discards it (it lacks the new gap).
              (setq text-align--pending-action 'space-reflow))
          (when text-align--debug
            (message "jd pre: ring-walk scheduled (warm)"))
          (setq text-align--pending-action 'ring-walk)))
       ;; Paragraph-final line with a stored width and no justify stamps
       ;; (step 5): nothing to restamp.  No action; if the key makes the line
       ;; too wide, `face-extra--update-natural' reports `overflow' after
       ;; the edit and `text-align--post-change' reflows.
       ((and (face-extra-line-final-p ctx)
             (face-extra-line-natural ctx)
             (not (get-text-property vbeg text-align--line-justified-prop)))
        (when text-align--debug
          (message "jd pre: FINAL line natural=%s avail=%s — no action"
                   (face-extra-line-natural ctx) (face-extra-line-avail ctx))))
       ;; Stale ring or no ring.
       (t
        (when text-align--debug
          (message "jd pre: STALE/NODATA lbeg=%s vbeg=%s natural=%s"
                   text-align--ring-lbeg vbeg (face-extra-line-natural ctx)))
        ;; No stored width: we cannot tell whether the word at the end of
        ;; this line will wrap onto the next, so clear the next line's
        ;; stamps before the insertion.
        (progn
          (unless (or (face-extra-line-natural ctx)
                      (face-extra-line-final-p ctx))
            (let ((next-end (save-excursion
                              (goto-char vend)
                              (let ((fontification-functions nil))
                                (vertical-motion 1))
                              (point))))
              (text-align--justify-clear vend next-end)))
          ;; ALWAYS restamp in this command.  The line used to be cleared
          ;; here and left for jit-lock to restamp, which is not guaranteed
          ;; (`redisplay-skip-fontification-on-input' skips jit-lock while
          ;; input is pending), and the clear wiped the stored natural width
          ;; so the next keystroke saw "no data" and reflowed: justification
          ;; alternated on/off per keystroke.  The reflow's own pre-clear
          ;; removes this line's stamps, so no clear is needed here, and the
          ;; line keeps its old stamps (at worst a few px off) until the
          ;; restamp lands in post-change, before redisplay.
          (setq text-align--pending-action 'reflow))))))
  ;; Delete commands: symmetric with the insert ring-walk path.
  ;;
  ;; Cases, in priority order:
  ;;
  ;; 0. The deleted character belongs to the previous line: see below.
  ;;
  ;; 1. Underflow (WRAP, predicted by `face-extra--predict-wrap'): deleting
  ;;    this character would open enough slack for the first word on the
  ;;    next visual line to flow back onto this line.
  ;;    Action: nil ring, clear from this line on, reflow after the edit.
  ;;
  ;; 2a. A space inside the line, in the ring, no wrap predicted: remove its
  ;;    ring entry, then the same reverse ring-walk with its natural width
  ;;    plus the extra it carried (`text-align--prepare-space-delete').
  ;;
  ;; 2. Ring warm, or rebuilt from the line's stamps (step 11), + non-space
  ;;    deleted (and no underflow): reverse ring-walk.
  ;;    Schedule `text-align--post-command-reverse-ring-walk' to add back
  ;;    the deleted character's pixels to the interword spaces.
  ;;
  ;; 3. Fallback — stale ring, space deleted, or no char-px: clear the
  ;;    visual line's stamps and schedule a fresh restamp.
  (when (or (memq this-command face-extra--delete-backward-commands)
            (memq this-command face-extra--delete-forward-commands))
    (let* ((del-pos  (if (memq this-command face-extra--delete-forward-commands)
                         (point)
                       (1- (point))))
           (del-char (and (>= del-pos (point-min))
                          (<  del-pos (point-max))
                          (char-after del-pos)))
           ;; Width of the character about to go: `face-extra' measured it
           ;; (cached, else bare of the line prefix) when filling CTX.
           (char-px  (face-extra-line-edit-px ctx))
           ;; The deleted character belongs to the PREVIOUS visual line when
           ;; the context's re-work start lies before point's line; the
           ;; ring and natural width describe point's line, not that one.
           (sbeg      (face-extra-line-start-beg ctx))
           (in-prev   (and sbeg vbeg (< sbeg vbeg)))
           ;; A space inside the line (not the one that ends it, which
           ;; glues the next line's first word on) with no wrap predicted:
           ;; its width goes back to the other spaces (point 8).
           (space-ok (and del-char (= del-char ?\s)
                          (null wrap) (not in-prev) vend
                          (/= del-pos (1- vend))))
           (ring-warm
            (and del-char
                 (not in-prev)
                 (cond
                  ((text-align--ring-valid-p vbeg)
                   (setf (face-extra-line-note ctx) "warm")
                   t)
                  ;; Cold ring: read it off the line's stamps, but only
                  ;; when a case below would use it (ARCHITECTURE.org,
                  ;; step 11, points 7 and 8).
                  ((and vbeg
                        (not (eq wrap 'underflow))
                        (or (and char-px (/= del-char ?\s))
                            space-ok)
                        (get-text-property vbeg
                                           text-align--line-justified-prop))
                   (text-align--rebuild-ring ctx))))))
      (when text-align--debug-delete
        (message
         "jd del-pre: cmd=%s del-char=%s char-px=%s ring-warm=%s natural=%s ring=%s vbeg=%s nw=%s sp=%s avail=%s wrap=%s"
         this-command
         (and del-char (char-to-string del-char))
         char-px ring-warm (face-extra-line-natural ctx)
         (and text-align--ring-lbeg text-align--space-ring t)
         vbeg (face-extra-line-next-word ctx) (face-extra-line-break-px ctx)
         (face-extra-line-avail ctx) wrap))
      (cond
       ;; Case 0 — The deleted character ends the previous visual line
       ;; (backspace at a visual BOL).  The break moves: the last word of
       ;; the previous line may join the first word of this one and wrap
       ;; as a whole, changing both lines and everything below.  Clear
       ;; both lines now and reflow from the previous line's BOL after the
       ;; edit; its end is recomputed from clean geometry, never from the
       ;; pre-edit BOL (which may now be mid-word).
       (in-prev
        (when text-align--debug-delete
          (message "jd del-pre: PREV-LINE start-beg=%s vbeg=%s" sbeg vbeg))
        (text-align--justify-clear sbeg vend)
        (setq text-align--ring-lbeg       nil
              text-align--space-ring       nil
              text-align--ring-cursor-idx  nil
              text-align--pending-delete-px nil
              text-align--pending-action    'reflow))
       ;; Case 1 — Underflow: word on next line can flow back.
       ;; Clear the full paragraph before deletion so vertical-motion
       ;; sees clean (unstamped) geometry when jit-lock re-runs.
       ;; Nil the ring so the ring-live guard does not suppress that clear.
       ((eq wrap 'underflow)
        (when text-align--debug-delete
          (message "jd del-pre: UNDERFLOW — clearing paragraph natural=%s avail=%s"
                   (face-extra-line-natural ctx) (face-extra-line-avail ctx)))
        (setq text-align--ring-lbeg       nil
              text-align--space-ring       nil
              text-align--ring-cursor-idx  nil
              text-align--pending-delete-px nil)
        ;; Only clear from the current line forward — lines before vbeg are
        ;; unaffected by underflow (a word flows from line N+1 back to line N;
        ;; lines N-1, N-2 … are unchanged).  Clearing the full paragraph would
        ;; leave those earlier lines cleared but un-re-stamped, because
        ;; `text-align--post-command-reflow' starts its walk from the
        ;; context's start-beg, not from (car para).
        (let* ((para (face-extra--paragraph-bounds vbeg vbeg)))
          (text-align--pre-clear-stamps vbeg (cdr para)))
        ;; Schedule a full paragraph reflow in post-command — same as the
        ;; overflow path.  Jit-lock only re-fontifies the narrow modified
        ;; region, not the full paragraph; without this hook the lines below
        ;; point keep their old (now-wrong) justify distribution.
        ;; `text-align--post-command-reflow' sets `face-extra--pass3-force-full'
        ;; and calls `face-extra--dispatch-pass3' over the whole paragraph.
        (setq text-align--pending-action 'reflow))
       ;; Case 2a — a stamped space inside the line: drop its ring entry
       ;; and give its width (natural + extra) back to the other spaces
       ;; (ARCHITECTURE.org, step 11, point 8).  Falls through to case 3
       ;; when the space is not in the ring or would leave it empty.
       ((and ring-warm space-ok (text-align--prepare-space-delete ctx del-pos))
        (when text-align--debug-delete
          (message "jd del-pre: space ring-walk px=%s"
                   text-align--pending-delete-px)))
       ;; Case 2 — Ring warm + non-space: reverse ring-walk.
       ((and ring-warm (not (= del-char ?\s)) char-px)
        (when text-align--debug-delete
          (message "jd del-pre: ring-walk path char-px=%s" char-px))
        (setq text-align--pending-delete-px char-px
              text-align--pending-action 'reverse-ring-walk))
       ;; Case 3 — Fallback: stale ring, space deleted, or char-px unknown.
       (t
        (when text-align--debug-delete
          (message "jd del-pre: FALLBACK ring-warm=%s del-char=%s"
                   ring-warm (and del-char (char-to-string del-char))))
        (text-align--justify-clear vbeg vend)
        (setq text-align--ring-lbeg       nil
              text-align--space-ring       nil
              text-align--ring-cursor-idx  nil
              text-align--pending-delete-px nil
              text-align--pending-action    'delete-restamp)))))))


;;;; ================================================================
;;;; Section 7 — text-align-mode minor mode
;;;; ================================================================

;;;###autoload
(define-minor-mode text-align-mode
  "Apply pass-3 text alignment to faces in this buffer.

Alignment values are configured via `face-extra-add-relative' (buffer-local)
or `face-extra-add' (global):

  (face-extra-add-relative \\='body \\='text-align \\='center)

`face-extra--dispatch-pass3' owns the apply loop; this mode ensures it
is registered and handles cleanup on disable."
  :lighter " TAlign"
  (if text-align-mode
      (progn
        (face-extra-mode-require)
        (face-extra--invalidate-cache)
        (font-lock-flush))
    (face-extra-mode-release)
    (text-align-clear)))


;;;; ================================================================
;;;; Section 8 — face-extra registration (load time, at bottom of file)
;;;; ================================================================
;; The text-align registration is at the bottom of the file so that all
;; referenced functions (:apply, :before-pass3-walk, :pre-change, :post-change, :clear) are
;; already defined when face-extra-define-property validates them.

(defun text-align--pre-clear-stamps (beg end)
  "Pre-clear: remove justify stamps and the `justified' sentinel from [BEG, END).

Called as `:before-pass3-walk' before each pass-3 visual-line walk.

Clears justify space stamps (display + `text-align--justify-prop') and the
`text-align--line-justified-prop' sentinel so `vertical-motion' during the
walk sees natural character widths.  Hash and natural-px are NOT touched.

Ring-live exception: when the ring is live for point's visual line —
i.e. `text-align--ring-lbeg' equals `face-extra-vline-beg' — that line's
stamps are left intact.  `text-align--post-command-ring-walk' already
re-stamped it; clearing and re-stamping would overwrite the ring's
distribution with a re-measured one, causing visible jitter.  The ring-live
check also protects the `justified' sentinel on that line so
`text-align--apply' knows to skip it.

On overflow, `text-align--post-command-reflow' clears `text-align--ring-lbeg'
before calling dispatch, breaking the ring-live condition and causing point's
line to be cleared and re-measured like any other line."
  ;; Determine whether the ring is live for point's visual line and
  ;; is within [beg, end).  If so, skip [vbeg, vend) in both loops below.
  ;; While a typing command runs the line comes from the line context, not
  ;; the live cache (a deletion drops that).  The context's `next-beg' is
  ;; pre-edit, so it only bounds the region: a single-character edit moves
  ;; it by one.  Within the edited line the region's end is its end.
  (let* ((from-ctx (text-align--typing-ctx-p))
         (live     (text-align--live-line-beg))
         (live-end (if from-ctx
                       (let ((nb (face-extra-line-next-beg
                                  face-extra--line-ctx)))
                         (and nb (<= end (1+ nb)) end))
                     (face-extra-vline-next-beg)))
         (ring-live (and live live-end
                         text-align--ring-lbeg
                         (= text-align--ring-lbeg live)
                         (>= live beg)
                         (<  live end)))
         (vbeg (and ring-live live))
         (vend (and ring-live live-end)))
    (when text-align--debug-delete
      (message "jd pre-clear: [%s,%s) ring-live=%s idle=%s cmd=%s"
               beg end ring-live (and (current-idle-time) t) this-command))
    (cl-flet ((clear-stamps (b e)
                (let ((pos b))
                  (while (< pos e)
                    (let ((next (or (next-single-property-change
                                     pos text-align--justify-prop nil e)
                                    e)))
                      (when (get-text-property pos text-align--justify-prop)
                        (remove-text-properties pos next
                                                (list 'display                 nil
                                                      text-align--justify-prop nil)))
                      (setq pos next))))))
      (with-silent-modifications
        (if ring-live
            ;; Process [beg, vbeg) and [vend, end) separately; skip [vbeg, vend).
            (progn (clear-stamps beg   vbeg)
                   (clear-stamps vend  end)
                   (remove-text-properties beg  vbeg (list text-align--line-justified-prop nil))
                   (remove-text-properties vend end  (list text-align--line-justified-prop nil)))
          (clear-stamps beg end)
          (remove-text-properties beg end (list text-align--line-justified-prop nil)))))))

;; text-align property is registered in text-align-mode enable body.

;; Clear the natural-space-width cache whenever face metrics change.
;; `face-extra--invalidate-cache' is called after org-sty-apply (font-family
;; changes) and whenever face-remapping-alist is updated — which includes
;; text-scale-mode, since variable-spacing-mode advises it and calls
;; face-extra--invalidate-cache via font-lock-flush → face-extra--dispatch.
(add-hook 'face-extra-invalidate-cache-functions
          #'text-align--clear-char-width-cache)

;; ---- Window resize: flush stale justify stamps when window width changes ----
;;
;; Pass-3 justify stamps encode `avail' (window pixel width) at stamp time.
;; After a resize all stamps are stale: the slack distribution was computed
;; for the old width.  `font-lock-flush' marks the buffer dirty so jit-lock
;; re-fontifies the visible region; the `:pre-clear' pass removes stale stamps
;; and the visual-line walk re-stamps with the new `avail'.
;; Deduplicates buffers shown in multiple windows on the same frame.

(defun horizontal-layout--window-size-change (frame)
  "Schedule a pass-3 flush when a window on FRAME changes pixel width.

Ignores pure height changes (minibuffer growth, vertico popup) which
do not affect justification geometry — only the available pixel WIDTH
matters for text-align stamps.  Avoids `font-lock-flush' entirely:
passes 1–2 stamps are in character units and don't depend on window
width, so no re-fontification is needed.  The flush's own `:pre-clear'
handles stale stamp removal atomically before re-stamping."
  (let ((seen nil))
    (dolist (win (window-list frame 'no-minibuffer))
      (let ((buf (window-buffer win)))
        (when (and (buffer-live-p buf) (not (memq buf seen)))
          (push buf seen)
          (with-current-buffer buf
            (when (or (bound-and-true-p horizontal-layout-mode)
                      (bound-and-true-p text-align-mode))
              (let ((avail (window-body-width win t)))
                (when (not (equal avail horizontal-layout--last-avail))
                  (setq horizontal-layout--last-avail avail)
                  ;; New width → new wrapping; the cached line and every
                  ;; stored line record are stale.
                  (face-extra-vline-invalidate 'resize)
                  (face-extra-bump-layout-gen)
                  (face-extra--schedule-pass3-flush
                   buf
                   (window-start win)
                   (window-end win t)))))))))))

(add-hook 'window-size-change-functions
          #'horizontal-layout--window-size-change)

;; ---- Text scale: invalidate metric caches and reflow after text-scale-set ----
;;
;; `text-scale-set' changes face `:height' via `face-remapping-alist', which
;; alters rendered character widths.  The space-width cache (face →
;; natural-space-px) is stale after scaling; `face-extra--invalidate-cache'
;; clears it via `face-extra-invalidate-cache-functions', and `font-lock-flush'
;; triggers a full reflow so stamps are recomputed with correct metrics.

(defun horizontal-layout--after-text-scale (&rest _)
  "Invalidate caches and reflow after `text-scale-set'."
  (when (or (bound-and-true-p horizontal-layout-mode)
            (bound-and-true-p text-align-mode))
    (setq horizontal-layout--last-avail nil)
    (face-extra--invalidate-cache)
    (font-lock-flush)))

(advice-add 'text-scale-set :after #'horizontal-layout--after-text-scale)

;; ---- org-appear: clear justify stamps on the visual line at point ----
;;
;; org-appear--show-with-lock calls font-lock-ensure BEFORE show-invisible,
;; so pass-3 runs and re-stamps with narrow (markers-hidden) geometry; then
;; show-invisible makes the markers visible, widening the line.  Redisplay
;; sees narrow stamps on a now-wider line → last word overflows → cascade.
;;
;; Fix for show: advise :after org-appear--show-invisible.  Markers are now
;; visible; clear stamps on the visual line at point and schedule a scoped
;; pass-3 flush for that line so the next redisplay sees natural spacing
;; rather than an overflowed line.
;;
;; Fix for hide: advise :before org-appear--hide-invisible.  Clear stamps on
;; the visual line before markers disappear; org-appear's own font-lock-flush/
;; ensure then drives a clean pass-3 reflow at the new narrower width.
;;
;; Visual line bounds are computed with vertical-motion — safe in post-command
;; (outside the pass-3 walk) and correctly scoped to one wrapped line.
;; fontification-functions is bound to nil to prevent jit-lock re-entry.
;;
;; Advice is installed once when org-appear loads, not per-buffer.

(defun horizontal-layout--org-appear-restamp (&rest _)
  "Synchronously re-stamp the visual line at point after org-appear toggle.

Called :after both `org-appear--show-invisible' and
`org-appear--hide-invisible' so that justify stamps are recomputed at
the correct geometry — wide with markers visible, narrow with markers
hidden — before the next redisplay cycle.

`face-extra--dispatch-pass3' is called directly rather than scheduling
an idle flush.  We are in post-command (outside any pass-3 walk), so
`face-extra--pass3-geometry-unsettled' is nil and `vertical-motion' is
safe.  Pass-3's own :pre-clear removes stale stamps before
re-measuring, so no separate clear step is needed.

The visual line bounds passed here are consumed by pass-3's non-idle
narrowing logic, which also computes them via `vertical-motion' — the
two calls are redundant but cheap and make the intent explicit."
  (when (bound-and-true-p text-align-mode)
    (when-let ((vline (horizontal-layout--org-appear-vline)))
      (face-extra--dispatch-pass3 (car vline) (cdr vline)))))

(defun horizontal-layout--org-appear-vline ()
  "Return (beg . end) of the visual line at point, or nil if no window."
  (when (get-buffer-window (current-buffer) t)
    (save-excursion
      (let ((fontification-functions nil))
        (vertical-motion 0)
        (let ((vbeg (point)))
          (vertical-motion 1)
          (cons vbeg (point)))))))

(with-eval-after-load 'org-appear
  (advice-add 'org-appear--show-invisible :after
              #'horizontal-layout--org-appear-restamp)
  (advice-add 'org-appear--hide-invisible :after
              #'horizontal-layout--org-appear-restamp))

;; Section 8 — text-align face-extra registration.
;; Placed here (after all function definitions) so that #' references
;; are resolved correctly by the byte-compiler.
(face-extra-define-property 'text-align
  :pass              3
  :mode              'text-align-mode
  :after             '(horizontal-layout-margin-right)
  :before-pass3-walk #'text-align--pre-clear-stamps
  :pre-change        #'text-align--pre-change
  :post-change       #'text-align--post-change
  :intact-end        #'text-align--intact-end
  :apply             #'text-align--apply
  :clear             #'text-align--clear-marker)

(provide 'horizontal-layout)
;;; horizontal-layout.el ends here
