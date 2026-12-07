;;; test-horizontal-layout.el --- ERT tests for horizontal-layout.el -*- lexical-binding: t; -*-

;;; Commentary:
;; Run with:
;;   emacs --batch -L /path/to/org-sty.el -l ert \
;;         -l test/test-horizontal-layout.el -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'face-extra)
(require 'horizontal-layout)

;;; -----------------------------------------------------------------------
;;; Helpers
;;; -----------------------------------------------------------------------

(defmacro hl-test--with-buffer (&rest body)
  "Run BODY in a fresh buffer with clean face-extra state."
  (declare (indent 0))
  `(with-temp-buffer
     (setq face-extra--local-properties nil
           face-extra--face-cache nil)
     ,@body))

(defun hl-test--line-prefix-at (pos)
  "Return the `line-prefix' text property at POS."
  (get-text-property pos 'line-prefix))

(defun hl-test--wrap-prefix-at (pos)
  "Return the `wrap-prefix' text property at POS."
  (get-text-property pos 'wrap-prefix))

(defun hl-test--sentinel-at (pos)
  "Return the horizontal-layout sentinel property at POS."
  (get-text-property pos horizontal-layout--prop))


;;; -----------------------------------------------------------------------
;;; Registration
;;; -----------------------------------------------------------------------

(ert-deftest hl/margin-left-registered ()
  "horizontal-layout-margin-left is registered in face-extra--registry."
  (should (gethash 'horizontal-layout-margin-left face-extra--registry)))

(ert-deftest hl/margin-left-is-pass-2 ()
  "horizontal-layout-margin-left is registered at pass 2."
  (let ((entry (gethash 'horizontal-layout-margin-left face-extra--registry)))
    (should (eql 2 (plist-get entry :pass)))))


;;; -----------------------------------------------------------------------
;;; horizontal-layout--compose-prefix
;;; -----------------------------------------------------------------------

(ert-deftest hl/compose-prefix/nil-existing ()
  "compose-prefix with no existing prefix returns a char-width-only spec."
  (should (equal '(space :width 40)
                 (horizontal-layout--compose-prefix 40 nil))))

(ert-deftest hl/compose-prefix/with-height ()
  "compose-prefix preserves the :height from an existing pass-1 spacer."
  (let ((existing '(space :width 0 :height (30))))
    (should (equal '(space :width 40 :height (30))
                   (horizontal-layout--compose-prefix 40 existing)))))

(ert-deftest hl/compose-prefix/zero-width-returns-nil ()
  "compose-prefix returns nil when width is 0."
  (should (null (horizontal-layout--compose-prefix 0 nil)))
  (should (null (horizontal-layout--compose-prefix 0 '(space :width 0 :height (30))))))

(ert-deftest hl/compose-prefix/non-space-existing ()
  "compose-prefix handles a non-space existing prefix gracefully (no height)."
  (should (equal '(space :width 20)
                 (horizontal-layout--compose-prefix 20 'something-else))))


;;; -----------------------------------------------------------------------
;;; horizontal-layout--strip-width
;;; -----------------------------------------------------------------------

(ert-deftest hl/strip-width/restores-height-only ()
  "strip-width removes :width, returning a height-only pass-1 spacer."
  (should (equal '(space :width 0 :height (30))
                 (horizontal-layout--strip-width '(space :width 40 :height (30))))))

(ert-deftest hl/strip-width/no-height-returns-nil ()
  "strip-width returns nil when the spec has no :height (nothing to restore)."
  (should (null (horizontal-layout--strip-width '(space :width 40))))
  (should (null (horizontal-layout--strip-width nil))))

(ert-deftest hl/strip-width/non-space-returns-nil ()
  "strip-width returns nil for non-space values."
  (should (null (horizontal-layout--strip-width 'something))))


;;; -----------------------------------------------------------------------
;;; horizontal-layout--block-start-p
;;; -----------------------------------------------------------------------

(ert-deftest hl/block-start/detects-invisible-preceding-nl ()
  "block-start-p returns t when the char before beg is an invisible \\n."
  (hl-test--with-buffer
    (insert "\nHello")
    ;; Make the \n at position 1 invisible (simulating org-block-appear).
    (put-text-property 1 2 'invisible 'org-block-appear)
    ;; beg = 2 (the 'H'); char-before is invisible \n.
    (should (horizontal-layout--block-start-p 2))))

(ert-deftest hl/block-start/visible-nl-is-not-block-start ()
  "block-start-p returns nil when the preceding \\n is visible."
  (hl-test--with-buffer
    (insert "\nHello")
    ;; \n is present but NOT invisible.
    (should (null (horizontal-layout--block-start-p 2)))))

(ert-deftest hl/block-start/non-nl-preceding-char ()
  "block-start-p returns nil when the preceding char is not a \\n."
  (hl-test--with-buffer
    (insert "aHello")
    (put-text-property 1 2 'invisible 'org-block-appear)
    ;; Preceding char is 'a', not \n.
    (should (null (horizontal-layout--block-start-p 2)))))

(ert-deftest hl/block-start/at-point-min ()
  "block-start-p returns nil at point-min (no preceding character)."
  (hl-test--with-buffer
    (insert "Hello")
    (should (null (horizontal-layout--block-start-p 1)))))


;;; -----------------------------------------------------------------------
;;; horizontal-layout--apply-margin-left
;;; -----------------------------------------------------------------------

(ert-deftest hl/apply-margin-left/sets-line-prefix ()
  "apply-margin-left sets line-prefix and wrap-prefix on the span."
  (hl-test--with-buffer
    (insert "hello world")
    (horizontal-layout-mode 1)
    (horizontal-layout--apply-margin-left '((1 6 4)))
    (should (equal '(space :width 4) (hl-test--line-prefix-at 1)))
    (should (equal '(space :width 4) (hl-test--wrap-prefix-at 1)))))

(ert-deftest hl/apply-margin-left/sets-sentinel ()
  "apply-margin-left stamps the sentinel property on applied spans."
  (hl-test--with-buffer
    (insert "hello world")
    (horizontal-layout-mode 1)
    (horizontal-layout--apply-margin-left '((1 6 4)))
    (should (hl-test--sentinel-at 1))
    (should (null (hl-test--sentinel-at 7)))))

(ert-deftest hl/apply-margin-left/composes-with-height ()
  "apply-margin-left preserves :height from a pre-existing pass-1 spacer."
  (hl-test--with-buffer
    (insert "hello world")
    (horizontal-layout-mode 1)
    (put-text-property 1 6 'line-prefix  '(space :width 0 :height (30)))
    (put-text-property 1 6 'wrap-prefix  '(space :width 0 :height (30)))
    (horizontal-layout--apply-margin-left '((1 6 4)))
    (should (equal '(space :width 4 :height (30)) (hl-test--line-prefix-at 1)))
    (should (equal '(space :width 4 :height (30)) (hl-test--wrap-prefix-at 1)))))

(ert-deftest hl/apply-margin-left/skips-zero-width ()
  "apply-margin-left does nothing when value is 0."
  (hl-test--with-buffer
    (insert "hello world")
    (horizontal-layout-mode 1)
    (horizontal-layout--apply-margin-left '((1 6 0)))
    (should (null (hl-test--line-prefix-at 1)))
    (should (null (hl-test--sentinel-at 1)))))

(ert-deftest hl/apply-margin-left/no-op-when-mode-off ()
  "apply-margin-left is a no-op when horizontal-layout-mode is off."
  (hl-test--with-buffer
    (insert "hello world")
    (horizontal-layout--apply-margin-left '((1 6 4)))
    (should (null (hl-test--line-prefix-at 1)))))

(ert-deftest hl/apply-margin-left/multiple-spans ()
  "apply-margin-left handles multiple disjoint spans correctly."
  (hl-test--with-buffer
    (insert "hello world")
    (horizontal-layout-mode 1)
    (horizontal-layout--apply-margin-left '((1 4 2) (6 11 4)))
    (should (equal '(space :width 2) (hl-test--line-prefix-at 1)))
    (should (equal '(space :width 4) (hl-test--line-prefix-at 6)))
    (should (null (hl-test--line-prefix-at 5)))))

(ert-deftest hl/apply-margin-left/clears-stale-before-reapply ()
  "apply-margin-left clears stale margin before re-applying a new value."
  (hl-test--with-buffer
    (insert "hello world")
    (horizontal-layout-mode 1)
    (horizontal-layout--apply-margin-left '((1 6 4)))
    (should (equal '(space :width 4) (hl-test--line-prefix-at 1)))
    (horizontal-layout--apply-margin-left '((1 6 2)))
    (should (equal '(space :width 2) (hl-test--line-prefix-at 1)))))

(ert-deftest hl/apply-margin-left/varies-by-lp-boundary ()
  "apply-margin-left composes correctly across varying pass-1 heights."
  (hl-test--with-buffer
    (insert "aaaaabbbbb")
    (horizontal-layout-mode 1)
    (put-text-property 1  6  'line-prefix '(space :width 0 :height (20)))
    (put-text-property 6  11 'line-prefix '(space :width 0 :height (30)))
    (horizontal-layout--apply-margin-left '((1 11 4)))
    (should (equal '(space :width 4 :height (20)) (hl-test--line-prefix-at 1)))
    (should (equal '(space :width 4 :height (30)) (hl-test--line-prefix-at 6)))))

(ert-deftest hl/apply-margin-left/block-start-gets-overlay ()
  "apply-margin-left creates a before-string overlay on beg when beg-1 is invisible \\n."
  (hl-test--with-buffer
    ;; Simulate: invisible \n (pos 1) then content H (pos 2).
    (insert "\nHello")
    (horizontal-layout-mode 1)
    (put-text-property 1 2 'invisible 'org-block-appear)
    ;; Span starts at pos 2 (the 'H'); beg-1 is the invisible \n.
    (horizontal-layout--apply-margin-left '((2 7 4)))
    ;; beg (pos 2) should NOT have line-prefix (overlay handles it instead).
    (should (null (hl-test--line-prefix-at 2)))
    ;; beg should NOT have the sentinel text property.
    (should (null (hl-test--sentinel-at 2)))
    ;; An overlay with the sentinel property should exist at beg.
    (let ((ovs (cl-remove-if-not
                (lambda (ov) (overlay-get ov horizontal-layout--prop))
                (overlays-at 2))))
      (should (= 1 (length ovs)))
      (let ((bs (overlay-get (car ovs) 'before-string)))
        (should bs)
        (should (equal '(space :width 4)
                       (get-text-property 0 'display bs)))))
    ;; Characters after beg (pos 3+) should have line-prefix normally.
    (should (equal '(space :width 4) (hl-test--line-prefix-at 3)))))

(ert-deftest hl/apply-margin-left/does-not-skip-mid-block-nl ()
  "apply-margin-left does not skip \\n within a block.
A mid-block \\n is preceded by a visible \\n (the char before beg is not
invisible), so block-start-p returns nil and line-prefix is applied normally."
  (hl-test--with-buffer
    ;; Span starting at a visible character — beg-1 is not an invisible \n.
    (insert "ab\ncd")
    (horizontal-layout-mode 1)
    (horizontal-layout--apply-margin-left '((1 6 4)))
    ;; All characters including the \n at pos 3 get line-prefix.
    (should (equal '(space :width 4) (hl-test--line-prefix-at 1)))
    (should (equal '(space :width 4) (hl-test--line-prefix-at 3)))))


;;; -----------------------------------------------------------------------
;;; horizontal-layout-clear
;;; -----------------------------------------------------------------------

(ert-deftest hl/clear/removes-line-prefix ()
  "horizontal-layout-clear removes line-prefix and wrap-prefix."
  (hl-test--with-buffer
    (insert "hello world")
    (horizontal-layout-mode 1)
    (horizontal-layout--apply-margin-left '((1 6 4)))
    (horizontal-layout-clear 1 6)
    (should (null (hl-test--line-prefix-at 1)))
    (should (null (hl-test--wrap-prefix-at 1)))))

(ert-deftest hl/clear/removes-sentinel ()
  "horizontal-layout-clear removes the sentinel property."
  (hl-test--with-buffer
    (insert "hello world")
    (horizontal-layout-mode 1)
    (horizontal-layout--apply-margin-left '((1 6 4)))
    (horizontal-layout-clear 1 6)
    (should (null (hl-test--sentinel-at 1)))))

(ert-deftest hl/clear/restores-height-only-prefix ()
  "horizontal-layout-clear restores the pass-1 height-only spacer."
  (hl-test--with-buffer
    (insert "hello world")
    (horizontal-layout-mode 1)
    (put-text-property 1 6 'line-prefix  '(space :width 0 :height (30)))
    (put-text-property 1 6 'wrap-prefix  '(space :width 0 :height (30)))
    (horizontal-layout--apply-margin-left '((1 6 4)))
    (should (equal '(space :width 4 :height (30)) (hl-test--line-prefix-at 1)))
    (horizontal-layout-clear 1 6)
    (should (equal '(space :width 0 :height (30)) (hl-test--line-prefix-at 1)))
    (should (equal '(space :width 0 :height (30)) (hl-test--wrap-prefix-at 1)))))

(ert-deftest hl/clear/leaves-outside-span-intact ()
  "horizontal-layout-clear does not touch text outside the cleared range."
  (hl-test--with-buffer
    (insert "hello world")
    (horizontal-layout-mode 1)
    (horizontal-layout--apply-margin-left '((1 12 4)))
    (horizontal-layout-clear 1 6)
    (should (null (hl-test--line-prefix-at 1)))
    (should (equal '(space :width 4) (hl-test--line-prefix-at 7)))))

(ert-deftest hl/clear/no-op-on-unmarked-text ()
  "horizontal-layout-clear is a no-op on text with no sentinel."
  (hl-test--with-buffer
    (insert "hello world")
    (put-text-property 1 6 'line-prefix '(space :width 0 :height (30)))
    (horizontal-layout-clear 1 6)
    (should (equal '(space :width 0 :height (30)) (hl-test--line-prefix-at 1)))))

(ert-deftest hl/clear/removes-block-start-overlay ()
  "horizontal-layout-clear removes the before-string overlay created for block starts."
  (hl-test--with-buffer
    (insert "\nHello world")
    (horizontal-layout-mode 1)
    (put-text-property 1 2 'invisible 'org-block-appear)
    (horizontal-layout--apply-margin-left '((2 13 4)))
    ;; Overlay exists before clear.
    (should (cl-some (lambda (ov) (overlay-get ov horizontal-layout--prop))
                     (overlays-at 2)))
    (horizontal-layout-clear 1 13)
    ;; Overlay should be gone after clear.
    (should (null (cl-some (lambda (ov) (overlay-get ov horizontal-layout--prop))
                           (overlays-at 2))))))

;;; -----------------------------------------------------------------------
;;; Reservations and the justify stamp (step 4a/4b)
;;; -----------------------------------------------------------------------

(ert-deftest hl/reserve/callbacks-declare-what-the-apply-functions-stamp ()
  (hl-test--with-buffer
    (face-extra-add-relative 'fe-hl-test-face 'horizontal-layout-margin-left 4)
    (face-extra-add-relative 'fe-hl-test-face 'horizontal-layout-margin-right 2)
    (face-extra-add-relative 'fe-hl-test-face 'horizontal-layout-hanging-wrap 3)
    (should (equal '(4)     (horizontal-layout--reserve-margin-left
                             'fe-hl-test-face 'first)))
    (should (equal '(4)     (horizontal-layout--reserve-margin-left
                             'fe-hl-test-face 'continuation)))
    (should (equal '(nil . 2) (horizontal-layout--reserve-margin-right
                               'fe-hl-test-face 'first)))
    (should-not (horizontal-layout--reserve-hanging-wrap
                 'fe-hl-test-face 'first))
    (should (equal '(3) (horizontal-layout--reserve-hanging-wrap
                         'fe-hl-test-face 'continuation)))
    ;; A face with nothing, or explicitly suppressed (0), reserves nothing.
    (should-not (horizontal-layout--reserve-margin-left 'fe-hl-none 'first))
    (face-extra-add-relative 'fe-hl-test-face 'horizontal-layout-margin-left 0)
    (should-not (horizontal-layout--reserve-margin-left
                 'fe-hl-test-face 'first))))

(ert-deftest hl/reserve/registered-on-pass-2-only ()
  (dolist (prop '(horizontal-layout-margin-left horizontal-layout-margin-right
                  horizontal-layout-hanging-wrap))
    (should (functionp (plist-get (gethash (cons prop 2) face-extra--registry)
                                  :reserve))))
  ;; The pass-3 registration of margin-right must not count twice.
  (should-not (plist-get (gethash '(horizontal-layout-margin-right . 3)
                                  face-extra--registry)
                         :reserve)))

(defun hl-test--stamp-justify (reserve measured)
  "Stamp a justify line with RESERVE (LEFT . RIGHT) px; return the results.
The measurement returns MEASURED px, the body is 800 px, a space is 5 px.
Result: (NATURAL PREV-SLACK EXTRA RESERVE-ARGS) where EXTRA is the total
width added to the interword spaces."
  (with-temp-buffer
    (insert "aa bb cc dd ee ff")
    (let ((args nil))
      (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) 'fake-win))
                ((symbol-function 'window-body-width) (lambda (&rest _) 800))
                ((symbol-function 'window-text-pixel-size)
                 (lambda (&rest _) (list measured 20)))
                ((symbol-function 'text-align--natural-space-px)
                 (lambda (&rest _) 5))
                ((symbol-function 'face-extra-word-pixel-width)
                 (lambda (&rest _) 20))
                ((symbol-function 'face-extra-line-reserve)
                 (lambda (&rest a) (setq args a) reserve)))
        ;; Line [1,13) = "aa bb cc dd ", the visual line before "ee ff".
        (text-align--stamp 1 13 'justify))
      (let ((extra 0))
        (dolist (sp '(3 6 9))
          (let ((d (get-text-property sp 'display)))
            (when d
              (cl-incf extra (- (car (plist-get (cdr d) :width)) 5)))))
        (list (get-text-property 1 text-align--line-natural-prop)
              (get-text-property 13 text-align--line-prev-slack-prop)
              extra args)))))

(ert-deftest hl/stamp-justify/natural-is-text-only ()
  ;; Measured 700 px of which 54 are reservation: natural 646, and the zone
  ;; is 800 - 54, so the slack is 100 either way.
  (let ((r (hl-test--stamp-justify '(36 . 18) 700)))
    (should (= 646 (nth 0 r)))
    (should (= 100 (nth 1 r)))
    (should (= 100 (nth 2 r)))
    (should (equal '(1 first) (nth 3 r)))))

(ert-deftest hl/stamp-justify/slack-is-unchanged-by-the-reservation ()
  ;; The same line with no reservation: natural is the whole measurement,
  ;; and the slack and the distributed width are identical.
  (let ((with (hl-test--stamp-justify '(36 . 18) 700))
        (none (hl-test--stamp-justify '(0 . 0) 700)))
    (should (= 700 (nth 0 none)))
    (should (= (nth 1 with) (nth 1 none)))
    (should (= (nth 2 with) (nth 2 none)))))

(ert-deftest hl/stamp-justify/precomputed-natural-is-used-as-stored ()
  ;; A hash hit passes the stored (net) natural; it must not have the
  ;; reservation taken off a second time.
  (with-temp-buffer
    (insert "aa bb cc dd ee ff")
    (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) 'fake-win))
              ((symbol-function 'window-body-width) (lambda (&rest _) 800))
              ((symbol-function 'window-text-pixel-size)
               (lambda (&rest _) (error "must not measure")))
              ((symbol-function 'text-align--natural-space-px)
               (lambda (&rest _) 5))
              ((symbol-function 'face-extra-word-pixel-width)
               (lambda (&rest _) 20))
              ((symbol-function 'face-extra-line-reserve)
               (lambda (&rest _) '(36 . 18))))
      (text-align--stamp 1 13 'justify 646.0))
    (should (= 646 (get-text-property 1 text-align--line-natural-prop)))
    (should (= 100 (get-text-property 13 text-align--line-prev-slack-prop)))))

(ert-deftest hl/stamp-justify/continuation-line-asks-for-continuation ()
  (with-temp-buffer
    (insert "aa bb cc dd ee ff")
    (let ((kind nil))
      (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) 'fake-win))
                ((symbol-function 'window-body-width) (lambda (&rest _) 800))
                ((symbol-function 'window-text-pixel-size)
                 (lambda (&rest _) (list 700 20)))
                ((symbol-function 'text-align--natural-space-px)
                 (lambda (&rest _) 5))
                ((symbol-function 'face-extra-word-pixel-width)
                 (lambda (&rest _) 20))
                ((symbol-function 'face-extra-line-reserve)
                 (lambda (_pos k) (setq kind k) '(0 . 0))))
        ;; Mid logical line: [7,16) is a continuation visual line.
        (text-align--stamp 7 16 'justify))
      (should (eq 'continuation kind)))))

;;; -----------------------------------------------------------------------
;;; Centre / right on the reservation (step 4c)
;;; -----------------------------------------------------------------------

(defun hl-test--stamp-align (value lbeg lend reserve measured
                                   &optional twice space-px)
  "Stamp [LBEG,LEND) of a test line with centre/right VALUE.
The line starts with the margin prefix (space :width 4 :height 30).  RESERVE
is a (LEFT . RIGHT) pair or a function of the line kind; MEASURED is what
`window-text-pixel-size' returns (body 800 px).  A space measures SPACE-PX
\(default 5).  With TWICE, stamp a second
time.  Return (PREFIX-AFTER SEEN-DURING-MEASURE MARKER-P KINDS) where PREFIX-AFTER
is the prefix property at LBEG, SEEN-DURING-MEASURE the value it had while
`window-text-pixel-size' ran (last call), MARKER-P the alignment sentinel, and
KINDS the line kinds asked of `face-extra-line-reserve'."
  (with-temp-buffer
    (insert "aa bb cc dd ee ff")
    (let* ((logical (= lbeg 1))
           (prop    (if logical 'line-prefix 'wrap-prefix))
           (seen nil) (kinds nil))
      (put-text-property lbeg (1+ lbeg) prop '(space :width 4 :height 30))
      (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) 'fake-win))
                ((symbol-function 'window-body-width) (lambda (&rest _) 800))
                ((symbol-function 'window-text-pixel-size)
                 (lambda (&rest _)
                   (setq seen (get-text-property lbeg prop))
                   (list measured 20)))
                ((symbol-function 'face-extra-char-pixel-width)
                 (lambda (&rest _) (or space-px 5)))
                ((symbol-function 'face-extra-line-reserve)
                 (lambda (_pos kind)
                   (push kind kinds)
                   (if (functionp reserve) (funcall reserve kind) reserve))))
        (text-align--stamp lbeg lend value)
        (when twice (text-align--stamp lbeg lend value)))
      (list (get-text-property lbeg prop) seen
            (get-text-property lbeg text-align--prop) (nreverse kinds)))))

(ert-deftest hl/stamp-align/center-offsets-from-the-reservation ()
  ;; zone = 800 - 36 - 18 = 746; (746 - 400) / 2 = 173; offset = 36 + 173,
  ;; plus half the 5 px break space that ends this wrapped line (2 px).
  (let ((r (hl-test--stamp-align 'center 1 13 '(36 . 18) 400)))
    (should (equal '(space :align-to (211) :height 30) (nth 0 r)))
    (should (nth 2 r))))

(ert-deftest hl/stamp-align/center-shift-never-exceeds-half-the-slack ()
  ;; Slack 2 px: the space (5 px) must still fit, so the shift is 1 px.
  (let ((r (hl-test--stamp-align 'center 1 13 '(36 . 18) 744)))
    (should (equal '(space :align-to (38) :height 30) (nth 0 r))))
  ;; A wider space cannot push past the slack either.
  (let ((r (hl-test--stamp-align 'center 1 13 '(36 . 18) 400 nil 900)))
    (should (equal '(space :align-to (382) :height 30) (nth 0 r)))))

(ert-deftest hl/stamp-align/paragraph-final-line-has-no-shift ()
  ;; The last line of the buffer ends in no break space: plain centring.
  (let ((r (hl-test--stamp-align 'center 13 18 '(36 . 18) 100)))
    ;; 36 + (746 - 100) / 2 = 359.
    (should (equal '(space :align-to (359) :height 30)
                   (nth 0 r)))))

(ert-deftest hl/stamp-align/right-ends-at-the-right-reservation ()
  ;; 800 - 18 - 400 = 382: the text ends 18 px (the margin) from the edge.
  (let ((r (hl-test--stamp-align 'right 1 13 '(36 . 18) 400)))
    (should (equal '(space :align-to (382) :height 30) (nth 0 r)))))

(ert-deftest hl/stamp-align/measures-without-the-prefix-on-the-first-stamp ()
  ;; The margin prefix used to be counted on a line's first stamp only.
  (let ((r (hl-test--stamp-align 'center 1 13 '(36 . 0) 400)))
    (should (equal '(space :width 0 :height 30) (nth 1 r)))))

(ert-deftest hl/stamp-align/first-and-later-stamps-agree ()
  (let ((once  (hl-test--stamp-align 'center 1 13 '(36 . 18) 400))
        (twice (hl-test--stamp-align 'center 1 13 '(36 . 18) 400 t)))
    (should (equal (nth 0 once) (nth 0 twice)))
    (should (equal '(space :width 0 :height 30) (nth 1 twice)))))

(ert-deftest hl/stamp-align/line-filling-the-zone-keeps-its-margin ()
  ;; zone 746; a 750 px line gets no stamp, and the margin prefix that was
  ;; neutralised for the measurement is put back.
  (let ((r (hl-test--stamp-align 'center 1 13 '(36 . 18) 750)))
    (should (equal '(space :width 4 :height 30) (nth 0 r)))
    (should-not (nth 2 r))))

(ert-deftest hl/stamp-align/continuation-line-includes-the-hang ()
  ;; Mid logical line, so a continuation: the reservation carries the
  ;; hanging indent (63 px = 36 + 27), which the old code ignored.
  (let ((r (hl-test--stamp-align
            'center 7 16
            (lambda (kind) (if (eq kind 'continuation) '(63 . 0) '(36 . 0)))
            400)))
    ;; zone 800 - 63 = 737; 63 + (737 - 400) / 2 = 231, plus 2 px for half
    ;; of the 5 px break space ending this wrapped line.
    (should (equal '(space :align-to (233) :height 30) (nth 0 r)))
    (should (equal '(continuation) (nth 3 r)))))

;;; -----------------------------------------------------------------------
;;; Natural width for paragraph-final lines (step 5)
;;; -----------------------------------------------------------------------

(defmacro hl-test--final-env (measured reserve &rest body)
  "Run BODY with a stubbed window: MEASURED px lines, RESERVE (LEFT . RIGHT)."
  (declare (indent 2))
  `(cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) 'fake-win))
             ((symbol-function 'window-body-width) (lambda (&rest _) 800))
             ((symbol-function 'window-text-pixel-size)
              (lambda (&rest _) (list ,measured 20)))
             ((symbol-function 'face-extra-line-reserve)
              (lambda (&rest _) ,reserve)))
     ,@body))

(ert-deftest hl/final-natural/stores-text-only-width-and-hash ()
  (with-temp-buffer
    (insert "aa bb cc\n")
    (hl-test--final-env 300 '(36 . 0)
      (text-align--store-final-natural 1 10))
    (should (= 264 (get-text-property 1 text-align--line-natural-prop)))
    (should (floatp (get-text-property 1 text-align--line-natural-prop)))
    (should (get-text-property 1 text-align--line-hash-prop))
    (should-not (get-text-property 1 text-align--line-justified-prop))))

(ert-deftest hl/final-natural/measures-without-the-newline ()
  (with-temp-buffer
    (insert "aa bb cc\n")
    (let ((range nil))
      (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) 'w))
                ((symbol-function 'window-body-width) (lambda (&rest _) 800))
                ((symbol-function 'window-text-pixel-size)
                 (lambda (_w from to &rest _) (setq range (cons from to))
                   (list 100 20)))
                ((symbol-function 'face-extra-line-reserve)
                 (lambda (&rest _) '(0 . 0))))
        (text-align--store-final-natural 1 10))
      (should (equal '(1 . 9) range)))))

(ert-deftest hl/final-natural/hash-hit-does-not-measure ()
  (with-temp-buffer
    (insert "aa bb cc\n")
    (hl-test--final-env 300 '(0 . 0)
      (text-align--store-final-natural 1 10))
    (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) 'w))
              ((symbol-function 'window-body-width) (lambda (&rest _) 800))
              ((symbol-function 'window-text-pixel-size)
               (lambda (&rest _) (error "must not measure"))))
      (text-align--store-final-natural 1 10))
    (should (= 300 (get-text-property 1 text-align--line-natural-prop)))))

(ert-deftest hl/final-natural/changed-text-is-measured-again ()
  (with-temp-buffer
    (insert "aa bb cc\n")
    (hl-test--final-env 300 '(0 . 0)
      (text-align--store-final-natural 1 10))
    (goto-char 9)
    (insert "d")
    (hl-test--final-env 310 '(0 . 0)
      (text-align--store-final-natural 1 11))
    (should (= 310 (get-text-property 1 text-align--line-natural-prop)))))

(ert-deftest hl/final-natural/removes-what-a-wrapped-line-left-behind ()
  (with-temp-buffer
    (insert "aa bb cc\n")
    (put-text-property 1 2 text-align--line-length-prop 8)
    (put-text-property 1 2 text-align--line-justified-prop t)
    (put-text-property 1 2 text-align--line-next-word-prop 40.0)
    (put-text-property 1 2 text-align--line-natural-prop 700.0)
    (hl-test--final-env 300 '(0 . 0)
      (text-align--store-final-natural 1 10))
    (should-not (get-text-property 1 text-align--line-length-prop))
    (should-not (get-text-property 1 text-align--line-justified-prop))
    (should-not (get-text-property 1 text-align--line-next-word-prop))
    (should (= 300 (get-text-property 1 text-align--line-natural-prop)))))

(ert-deftest hl/final-natural/empty-line-stores-nothing ()
  (with-temp-buffer
    (insert "\n")
    (hl-test--final-env 0 '(0 . 0)
      (text-align--store-final-natural 1 2))
    (should-not (get-text-property 1 text-align--line-natural-prop))))

(ert-deftest hl/final-natural/apply-stores-for-final-lines-and-does-not-stamp ()
  (with-temp-buffer
    (insert "aa bb cc\n")
    (let ((stamped nil))
      (hl-test--final-env 300 '(0 . 0)
        (cl-letf (((symbol-function 'text-align--stamp)
                   (lambda (&rest _) (setq stamped t))))
          (text-align--apply '((1 10 justify)))))
      (should-not stamped)
      (should (= 300 (get-text-property 1 text-align--line-natural-prop))))))

;; `text-align--pre-change' on a final line.

(defun hl-test--pre-change (final natural &optional justified wrap)
  "Run the insert `:pre-change' handler on a line; return (ACTION CLEARED).
FINAL, NATURAL as in the context; JUSTIFIED puts the sentinel on the line;
WRAP is the predicted wrap event."
  (with-temp-buffer
    (insert "aa bb cc dd\nee ff\n")
    (when justified
      (put-text-property 1 2 text-align--line-justified-prop t))
    (let ((ctx (face-extra--make-line))
          (cleared nil)
          (this-command 'self-insert-command))
      (setf (face-extra-line-beg ctx) 1
            (face-extra-line-next-beg ctx) 13
            (face-extra-line-final-p ctx) final
            (face-extra-line-natural ctx) natural
            (face-extra-line-avail ctx) 800)
      (setq text-align--pending-action nil
            text-align--space-ring nil
            text-align--ring-lbeg nil)
      (cl-letf (((symbol-function 'text-align--justify-clear)
                 (lambda (&rest a) (push a cleared))))
        (text-align--pre-change ctx wrap))
      (prog1 (list text-align--pending-action cleared)
        (setq text-align--pending-action nil)))))

(ert-deftest hl/final-natural/pre-change-final-with-data-takes-no-action ()
  (should (equal '(nil nil) (hl-test--pre-change t 300.0))))

(ert-deftest hl/final-natural/pre-change-final-without-data-reflows-no-clear ()
  ;; The next line belongs to the next paragraph: never cleared.
  (should (equal '(reflow nil) (hl-test--pre-change t nil))))

(ert-deftest hl/final-natural/pre-change-final-with-sentinel-reflows ()
  (should (equal '(reflow nil) (hl-test--pre-change t 300.0 t))))

(ert-deftest hl/final-natural/pre-change-final-overflow-reflows-no-clear ()
  (should (equal '(reflow nil) (hl-test--pre-change t 790.0 nil 'overflow))))

(ert-deftest hl/final-natural/pre-change-wrapped-line-unchanged ()
  ;; A non-final line without data still clears the next line and reflows;
  ;; with data it still reflows (no warm ring).
  (let ((r (hl-test--pre-change nil nil)))
    (should (eq 'reflow (car r)))
    (should (= 1 (length (cadr r)))))
  (should (equal '(reflow nil) (hl-test--pre-change nil 300.0))))

(ert-deftest hl/final-natural/pre-change-wrapped-overflow-still-clears ()
  (let ((r (hl-test--pre-change nil 790.0 nil 'overflow)))
    (should (eq 'reflow (car r)))
    (should (= 1 (length (cadr r))))))

;; A typed space on a warm ring: ring-walk first, then reflow (step 10).

(defun hl-test--warm-pre-change (event wrap)
  "Run the insert pre-change on a warm-ring line typing EVENT; return the state.
Returns (ACTION RING-KEPT CLEARED)."
  (with-temp-buffer
    (insert "aa bb cc dd\nee ff\n")
    (let ((ctx (face-extra--make-line))
          (cleared nil)
          (this-command 'self-insert-command)
          (last-command-event event))
      (setf (face-extra-line-beg ctx) 1
            (face-extra-line-next-beg ctx) 13
            (face-extra-line-final-p ctx) nil
            (face-extra-line-natural ctx) 700.0
            (face-extra-line-avail ctx) 800)
      (setq text-align--pending-action nil
            text-align--space-ring (list (cons (copy-marker 3) 2))
            text-align--ring-lbeg 1)
      (cl-letf (((symbol-function 'text-align--justify-clear)
                 (lambda (&rest a) (push a cleared)))
                ((symbol-function 'vertical-motion)
                 (lambda (&rest _) (goto-char (point-max)) 1)))
        (text-align--pre-change ctx wrap))
      (prog1 (list text-align--pending-action
                   (and text-align--space-ring t)
                   (length cleared))
        (setq text-align--pending-action nil
              text-align--space-ring nil
              text-align--ring-lbeg nil)))))

(ert-deftest hl/space/warm-ring-space-keeps-the-ring-for-the-ring-walk ()
  (should (equal '(space-reflow t 0) (hl-test--warm-pre-change ?\s nil))))

(ert-deftest hl/space/warm-ring-letter-is-still-a-plain-ring-walk ()
  (should (equal '(ring-walk t 0) (hl-test--warm-pre-change ?a nil))))

(ert-deftest hl/space/predicted-overflow-still-reflows-and-clears-next-line ()
  (should (equal '(reflow t 1) (hl-test--warm-pre-change ?\s 'overflow))))

(defun hl-test--post-change (action wrap)
  "Run `text-align--post-change' for ACTION and WRAP; return the call order.
Each element is (CALL RING-PRESENT-AT-THE-CALL)."
  (with-temp-buffer
    (let ((calls nil)
          (ctx (face-extra--make-line)))
      (setq text-align--pending-action action
            text-align--space-ring (list (cons (point-marker) 1))
            text-align--ring-cursor-idx 0)
      (cl-letf (((symbol-function 'text-align--post-command-ring-walk)
                 (lambda (_c)
                   (push (list 'ring-walk (and text-align--space-ring t))
                         calls)))
                ((symbol-function 'text-align--post-command-reflow)
                 (lambda (_c)
                   (push (list 'reflow (and text-align--space-ring t))
                         calls))))
        (text-align--post-change ctx wrap))
      (nreverse calls))))

(ert-deftest hl/space/post-change-ring-walks-then-reflows-without-the-ring ()
  ;; The ring-walk sees the ring; the reflow runs after it is dropped.
  (should (equal '((ring-walk t) (reflow nil))
                 (hl-test--post-change 'space-reflow nil))))

(ert-deftest hl/space/post-change-overflow-skips-the-ring-walk ()
  (should (equal '((reflow nil))
                 (hl-test--post-change 'space-reflow 'overflow))))

(ert-deftest hl/justify-clear/keeps-previous-slack-at-beg ()
  ;; The slack at BEG describes the line before the range; a copy inside
  ;; the range describes a cleared line.
  (with-temp-buffer
    (insert "aa bb cc dd ee ff gg hh\n")
    (put-text-property 7 8 text-align--line-prev-slack-prop 39)
    (put-text-property 13 14 text-align--line-prev-slack-prop 12)
    (put-text-property 7 8 text-align--line-natural-prop 700.0)
    (text-align--justify-clear 7 20)
    (should (= 39 (get-text-property 7 text-align--line-prev-slack-prop)))
    (should-not (get-text-property 13 text-align--line-prev-slack-prop))
    (should-not (get-text-property 7 text-align--line-natural-prop))))

;;; Line records: hash and intact-end (step 8)

(defun hl-test--chain-record (lbeg lend)
  "Store a record for [LBEG, LEND) as `text-align--apply' and the stamp do."
  (put-text-property lbeg (1+ lbeg) text-align--line-length-prop (- lend lbeg))
  (put-text-property lbeg (1+ lbeg) text-align--line-hash-prop
                     (text-align--line-hash lbeg lend)))

(ert-deftest hl/chain/intact-record-gives-the-line-end ()
  (with-temp-buffer
    (insert "aa bb cc dd ee ff gg hh\n")
    (hl-test--chain-record 1 10)
    (should (= 10 (text-align--intact-end 1)))))

(ert-deftest hl/chain/no-record-or-final-line-is-not-intact ()
  (with-temp-buffer
    (insert "aa bb cc dd ee ff gg hh\n")
    (should-not (text-align--intact-end 1))
    ;; A record that ends at a newline describes a final line: never trusted.
    (hl-test--chain-record 1 25)
    (should-not (text-align--intact-end 1))))

(ert-deftest hl/chain/edit-in-the-line-breaks-the-record ()
  (with-temp-buffer
    (insert "aa bb cc dd ee ff gg hh\n")
    (hl-test--chain-record 1 10)
    (goto-char 4)
    (insert "x")
    (should-not (text-align--intact-end 1))))

(ert-deftest hl/chain/edit-in-the-next-lines-first-word-breaks-it ()
  ;; A shortened first word on the next line can flow up and move this
  ;; line's end, so the hash covers it.
  (with-temp-buffer
    (insert "aa bb cc dd ee ff gg hh\n")
    (hl-test--chain-record 1 10)
    (goto-char 12)
    (delete-char 1)
    (should-not (text-align--intact-end 1)))
  ;; Text after that word is not part of the record.
  (with-temp-buffer
    (insert "aa bb cc dd ee ff gg hh\n")
    (hl-test--chain-record 1 10)
    (goto-char 16)
    (insert "zzz")
    (should (= 10 (text-align--intact-end 1)))))

(ert-deftest hl/chain/layout-generation-breaks-the-record ()
  (with-temp-buffer
    (insert "aa bb cc dd ee ff gg hh\n")
    (hl-test--chain-record 1 10)
    (face-extra-bump-layout-gen)
    (should-not (text-align--intact-end 1))))

(ert-deftest hl/chain/window-width-breaks-the-record ()
  ;; A width change the size-change hook has not reported yet (it runs
  ;; after the redisplay) must still make the records stale.
  (with-temp-buffer
    (insert "aa bb cc dd ee ff gg hh\n")
    (let ((width 800))
      (cl-letf (((symbol-function 'get-buffer-window)
                 (lambda (&rest _) 'fake-win))
                ((symbol-function 'window-body-width)
                 (lambda (&rest _) width)))
        (hl-test--chain-record 1 10)
        (should (= 10 (text-align--intact-end 1)))
        (setq width 900)
        (should-not (text-align--intact-end 1))
        (setq width 800)
        (should (= 10 (text-align--intact-end 1)))))))

(ert-deftest hl/chain/face-at-line-start-breaks-the-record ()
  ;; A margin from a different face moves the wrap.
  (with-temp-buffer
    (insert "aa bb cc dd ee ff gg hh\n")
    (put-text-property 1 2 'face 'body)
    (hl-test--chain-record 1 10)
    (put-text-property 1 2 'face 'org-quote)
    (should-not (text-align--intact-end 1))))

(ert-deftest hl/chain/invisible-and-display-runs-break-the-record ()
  (with-temp-buffer
    (insert "aa bb cc dd ee ff gg hh\n")
    (hl-test--chain-record 1 10)
    (put-text-property 4 6 'invisible t)
    (should-not (text-align--intact-end 1))
    (remove-text-properties 4 6 '(invisible nil))
    (should (= 10 (text-align--intact-end 1)))
    (put-text-property 4 6 'display "X")
    (should-not (text-align--intact-end 1))))

(ert-deftest hl/chain/our-own-justify-stamps-are-not-part-of-the-record ()
  (with-temp-buffer
    (insert "aa bb cc dd ee ff gg hh\n")
    (hl-test--chain-record 1 10)
    (put-text-property 3 4 'display '(space :width (7)))
    (put-text-property 3 4 text-align--justify-prop t)
    (should (= 10 (text-align--intact-end 1)))))

(ert-deftest hl/chain/registered-for-pass-3 ()
  (should (eq #'text-align--intact-end
              (plist-get (gethash '(text-align . 3) face-extra--registry)
                         :intact-end))))

(provide 'test-horizontal-layout)
;;; test-horizontal-layout.el ends here
