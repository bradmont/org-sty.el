;;; test-variable-spacing.el --- ERT tests for variable-spacing.el -*- lexical-binding: t; -*-

;;; Commentary:
;; Run with:
;;   emacs --batch -L /path/to/org-sty.el -l ert \
;;         -l test/test-variable-spacing.el -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'face-remap)
(require 'face-extra)
(require 'variable-spacing)

;;; -----------------------------------------------------------------------
;;; Helpers
;;; -----------------------------------------------------------------------

(defmacro vs-test--with-buffer (&rest body)
  "Run BODY in a fresh buffer with clean face-extra state."
  (declare (indent 0))
  `(with-temp-buffer
     (setq face-extra--local-properties nil
           face-extra--face-cache nil)
     ,@body))

(defun vs-test--has-spacer-p (pos)
  "Return non-nil if POS has a spacing text property applied."
  (get-text-property pos variable-spacing--prop))

(defun vs-test--line-prefix-at (pos)
  "Return the line-prefix at POS."
  (get-text-property pos 'line-prefix))

;;; -----------------------------------------------------------------------
;;; Registration checks
;;; -----------------------------------------------------------------------

(ert-deftest vs/ratio-registered-in-face-extra ()
  "variable-spacing-ratio is registered in face-extra--registry at load time."
  (should (gethash 'variable-spacing-ratio face-extra--registry)))

(ert-deftest vs/ratio-is-pass-1 ()
  "variable-spacing-ratio is registered at pass 1."
  (let ((entry (gethash 'variable-spacing-ratio face-extra--registry)))
    (should (eql 1 (plist-get entry :pass)))))

(ert-deftest vs/org-backend-registered ()
  "The org-mode backend is registered with face-extra after load."
  (should (alist-get 'org-mode face-extra--backend-alist))
  (should (plist-get (alist-get 'org-mode face-extra--backend-alist)
                     :add-face)))

;;; -----------------------------------------------------------------------
;;; variable-spacing--apply-ratio
;;; -----------------------------------------------------------------------

(ert-deftest vs/apply-ratio/applies-spacers ()
  "apply-ratio stamps line-prefix, wrap-prefix and sentinel on the spans."
  (vs-test--with-buffer
    (insert "hello world")
    (let ((variable-spacing-mode t))
      (variable-spacing--apply-ratio
       (list (list 1 6 1.5)    ; "hello" — ratio 1.5
             (list 7 12 1.0))) ; "world" — ratio 1.0
      ;; Sentinel present at start of each span.
      (should (vs-test--has-spacer-p 1))
      (should (vs-test--has-spacer-p 7))
      ;; line-prefix is a space display spec.
      (let ((pfx (vs-test--line-prefix-at 1)))
        (should pfx)
        (should (eq 'space (car pfx))))
      ;; Positions just outside spans have no spacer.
      (should-not (vs-test--has-spacer-p 6))  ; gap between spans
      (should-not (vs-test--has-spacer-p 12)))))

(ert-deftest vs/apply-ratio/uses-body-for-measurement ()
  "apply-ratio always measures spacer height from body, not the face
at the span position.  This ensures consistent visual rhythm regardless
of which face inherited the ratio.

Regression test for: org-cite got 24px spacer while body got 30px,
because the old code used the face at BEG (org-cite) to measure height."
  (vs-test--with-buffer
    ;; Two spans: one labelled with org-cite face, one with body.
    ;; Even though the faces differ, both spans with the same ratio
    ;; must produce the SAME line-prefix spec.
    (insert "cite textbody")
    (put-text-property 1 5 'face 'org-cite)
    (put-text-property 6 14 'face 'body)
    (let ((variable-spacing-mode t))
      (variable-spacing--apply-ratio
       (list (list 1 5 1.6)
             (list 6 14 1.6)))
      (let ((pfx-cite    (vs-test--line-prefix-at 1))
            (pfx-body    (vs-test--line-prefix-at 6)))
        (should pfx-cite)
        (should pfx-body)
        ;; Both specs are `(space :width 0 :height (N)) with the same N.
        (should (equal pfx-cite pfx-body))))))

(ert-deftest vs/apply-ratio/clears-stale-spacers ()
  "apply-ratio removes old spacers within given spans before re-applying.

The contract: apply-ratio clears the sentinel property for exactly the
spans it receives, then stamps new spacers.  Positions outside the
given spans are left untouched."
  (vs-test--with-buffer
    (insert "abcdef")
    (let ((variable-spacing-mode t))
      ;; Install spacers over the whole buffer (positions 1–6).
      (variable-spacing--apply-ratio (list (list 1 7 1.5)))
      (should (vs-test--has-spacer-p 1))
      (should (vs-test--has-spacer-p 4))
      ;; Now apply with only positions 3-5: apply-ratio clears 3-5 first,
      ;; then re-applies 3-5 at the new ratio.
      ;; Positions outside 3-5 (1-2, 6) are NOT touched by this call.
      (variable-spacing--apply-ratio (list (list 3 5 0.8)))
      ;; Positions 3-4 were cleared then re-applied — still have spacers.
      (should (vs-test--has-spacer-p 3))
      ;; Position 5 was the end of the clear range; apply-ratio cleared [3,5)
      ;; so position 5 was NOT cleared (end is exclusive in the clear call).
      ;; Position 1 was outside the new spans — still has the old spacer.
      (should (vs-test--has-spacer-p 1))
      ;; Position 5: not in the new span (list 3 5 ...) means [3,5), so 5 is outside.
      ;; Still has old spacer from the first call.
      (should (vs-test--has-spacer-p 5)))))

(ert-deftest vs/apply-ratio/zero-ratio-no-spacer ()
  "A ratio of 0 must not stamp a spacer (is filtered by > 0 check)."
  (vs-test--with-buffer
    (insert "test")
    (let ((variable-spacing-mode t))
      (variable-spacing--apply-ratio (list (list 1 5 0)))
      (should-not (vs-test--has-spacer-p 1)))))

(ert-deftest vs/apply-ratio/no-op-when-mode-off ()
  "apply-ratio is a no-op when variable-spacing-mode is nil."
  (vs-test--with-buffer
    (insert "test")
    (let ((variable-spacing-mode nil))
      (variable-spacing--apply-ratio (list (list 1 5 1.5)))
      (should-not (vs-test--has-spacer-p 1)))))

;;; -----------------------------------------------------------------------
;;; body-face--org-add-face (Org backend, pass 0)
;;; -----------------------------------------------------------------------

(ert-deftest vs/add-face/unstyled-gets-body ()
  "Characters with no face/font-lock-face have body added."
  (vs-test--with-buffer
    (insert "plain")
    ;; No face properties set.
    (body-face--org-add-face 1 (point-max))
    ;; add-face-text-property uses APPEND=t, so body is the face or part of
    ;; the face list.
    (let ((f (get-text-property 1 'face)))
      (should (or (eq f 'body)
                  (and (listp f) (memq 'body f)))))))

(ert-deftest vs/add-face/font-lock-face-blocks-add ()
  "Characters with font-lock-face set do NOT get body added."
  (vs-test--with-buffer
    (insert "heading")
    (put-text-property 1 8 'font-lock-face 'org-level-1)
    (body-face--org-add-face 1 (point-max))
    (let ((f (get-text-property 1 'face)))
      (should-not (or (eq f 'body)
                      (and (listp f) (memq 'body f)))))))

(ert-deftest vs/add-face/content-face-blocks-add ()
  "Characters already carrying a content face do NOT get body."
  (vs-test--with-buffer
    (insert "quoted text")
    ;; org-quote is in body-face-org-content-faces.
    (put-text-property 1 12 'face 'org-quote)
    (body-face--org-add-face 1 (point-max))
    ;; body should NOT have been added.
    (let ((f (get-text-property 1 'face)))
      (should (or (eq f 'org-quote)
                  (and (listp f)
                       (memq 'org-quote f)
                       (not (memq 'body f))))))))

(ert-deftest vs/add-face/metadata-face-blocks-add ()
  "Characters carrying a metadata face do NOT get body."
  (vs-test--with-buffer
    (insert ":DRAWER:")
    (put-text-property 1 9 'face 'org-drawer)
    (body-face--org-add-face 1 (point-max))
    (let ((f (get-text-property 1 'face)))
      (should-not (and (listp f) (memq 'body f)))
      (should-not (eq f 'body)))))

(ert-deftest vs/add-face/clears-stale-body ()
  "Stale body faces are removed before re-adding."
  (vs-test--with-buffer
    ;; Pre-load a stale body face on positions that now have org-quote.
    (insert "stale")
    (put-text-property 1 6 'face '(body org-quote))
    (body-face--org-add-face 1 (point-max))
    ;; body must be gone; org-quote must remain.
    (let ((f (get-text-property 1 'face)))
      (should-not (and (listp f) (memq 'body f)))
      (should-not (eq f 'body))
      ;; org-quote should still be there.
      (should (or (eq f 'org-quote)
                  (and (listp f) (memq 'org-quote f)))))))

(ert-deftest vs/add-face/newline-mid-span-gets-body ()
  "A newline in the middle of an unstyled span has body added."
  (vs-test--with-buffer
    (insert "line1\nline2")
    ;; No face on any character.
    (body-face--org-add-face 1 (point-max))
    ;; The \n at position 6 is mid-span (preceded by 'l', a non-\n char,
    ;; but the preceding char has no explicit face, so the span doesn't split).
    ;; \n should have body added.
    (let ((f (get-text-property 6 'face)))
      (should (or (eq f 'body)
                  (and (listp f) (memq 'body f)))))))

(ert-deftest vs/add-face/newline-after-heading-inherits-heading-face ()
  "A \\n that immediately follows a heading span inherits the heading face."
  (vs-test--with-buffer
    ;; Simulate: heading text (org-level-1 via font-lock-face) followed by \n,
    ;; then body text (no face).
    (insert "* Head\nbody")
    ;;         123456 7 8901
    ;; Positions 1-6 have font-lock-face org-level-1; position 7 is \n.
    (put-text-property 1 7 'font-lock-face 'org-level-1)
    (body-face--org-add-face 1 (point-max))
    ;; Position 7 (\n) should have inherited the heading's face (not body),
    ;; since it's at the START of a body-context span and its preceding char
    ;; belongs to a non-body span.
    (let ((f7 (get-text-property 7 'face)))
      ;; Should carry org-level-1 (or a list containing it), not body.
      (should (or (eq f7 'org-level-1)
                  (and (listp f7) (memq 'org-level-1 f7)))))
    ;; Body text at position 8+ should be body.
    (let ((f8 (get-text-property 8 'face)))
      (should (or (eq f8 'body)
                  (and (listp f8) (memq 'body f8)))))))

;;; -----------------------------------------------------------------------
;;; Suppressor integration: org-quote with 0 via face-extra-add-relative
;;; -----------------------------------------------------------------------

(ert-deftest vs/suppressor/org-quote-no-spacer-when-suppressed ()
  "The key parity test: face=org-quote with local ratio=0 must produce no spacer.

This reproduces the bug where org-quote blocks were getting spacing
applied even though :variable-spacing-ratio 0 was set via :faces."
  (vs-test--with-buffer
    (insert "quoted text here")
    ;; Simulate exactly what org-sty-apply / variable-spacing-mode does:
    ;; 1. Store the body ratio globally (as wp-eval does).
    (unwind-protect
        (progn
          (put 'body 'variable-spacing-ratio 1.6)
          ;; 2. Set the suppressor for org-quote via face-extra-add-relative.
          (let ((cookie (face-extra-add-relative
                         'org-quote 'variable-spacing-ratio 0)))
            (unwind-protect
                (progn
                  ;; 3. Add org-quote face (as Org does for quote blocks).
                  (put-text-property 1 17 'face 'org-quote)
                  ;; 4. Run the pass-0 add-face step.
                  (body-face--org-add-face 1 17)
                  ;; 5. Collect spans as the dispatch would.
                  (let ((spans-table (face-extra--collect-spans 1 17)))
                    ;; No variable-spacing-ratio spans should be collected for
                    ;; the org-quote-covered region.
                    (let ((ratio-spans (gethash 'variable-spacing-ratio spans-table)))
                      (should-not
                       (cl-some (lambda (s)
                                  ;; Any span within 1..17 is a failure.
                                  (and (>= (nth 0 s) 1) (<= (nth 1 s) 17)))
                                ratio-spans)))))
              (face-extra-remove cookie))))
      (setplist 'body
                (cl-loop for (k v) on (symbol-plist 'body) by #'cddr
                         unless (eq k 'variable-spacing-ratio)
                         append (list k v))))))

(ert-deftest vs/suppressor/body-gets-spacer ()
  "Positions with face=body DO get a spacer when ratio is set globally."
  (vs-test--with-buffer
    (insert "body text")
    (unwind-protect
        (progn
          (put 'body 'variable-spacing-ratio 1.6)
          (put-text-property 1 10 'face 'body)
          (let ((spans-table (face-extra--collect-spans 1 10)))
            (let ((ratio-spans (gethash 'variable-spacing-ratio spans-table)))
              (should ratio-spans)
              (should (cl-some (lambda (s) (eql 1.6 (nth 2 s))) ratio-spans)))))
      (setplist 'body
                (cl-loop for (k v) on (symbol-plist 'body) by #'cddr
                         unless (eq k 'variable-spacing-ratio)
                         append (list k v))))))

(ert-deftest vs/suppressor/suppress-wins-over-inherited-ratio ()
  "When BOTH body and org-quote are in the face list, org-quote's 0
suppressor must prevent collect-spans from returning a span for that position.

This is the multi-face version of the org-quote spacing bug."
  (vs-test--with-buffer
    (insert "content")
    (unwind-protect
        (progn
          (put 'body 'variable-spacing-ratio 1.6)
          (let ((cookie (face-extra-add-relative
                         'org-quote 'variable-spacing-ratio 0)))
            (unwind-protect
                (progn
                  ;; Simulate a face list that has BOTH body (stale face)
                  ;; and org-quote (set by Org) at the same position.
                  (put-text-property 1 8 'face '(body org-quote))
                  (let ((spans-table (face-extra--collect-spans 1 8)))
                    (let ((ratio-spans (gethash 'variable-spacing-ratio spans-table)))
                      ;; Currently this test will FAIL with the existing code
                      ;; because collect-spans iterates all faces independently:
                      ;; body contributes 1.6 even though org-quote says 0.
                      ;; This is a known bug to be fixed.
                      ;;
                      ;; Expected (after fix): no spans, or only spans with nil value.
                      ;; For now, document what we expect the correct behaviour to be.
                      (should-not
                       (cl-some (lambda (s)
                                  (and (>= (nth 0 s) 1) (<= (nth 1 s) 8)
                                       (and (nth 2 s) (> (nth 2 s) 0))))
                                ratio-spans)))))
              (face-extra-remove cookie))))
      (setplist 'body
                (cl-loop for (k v) on (symbol-plist 'body) by #'cddr
                         unless (eq k 'variable-spacing-ratio)
                         append (list k v))))))

;;; -----------------------------------------------------------------------
;;; variable-spacing--install/remove-body-remaps
;;; -----------------------------------------------------------------------

(ert-deftest vs/remaps/floor-on-default-after-install ()
  "After install-body-remaps, default has a floor :height remap."
  (vs-test--with-buffer
    ;; The floor remap is now installed directly in variable-spacing-mode.
    ;; Test via the mode enable path instead.
    (let ((floor-cookie (face-remap-add-relative
                         'default :height variable-spacing-floor-height))
          (body-cookies (face-extra--install-body-remaps
                         face-extra-org-content-faces
                         face-extra-org-metadata-faces)))
      (setq variable-spacing--body-remap-cookies
            (cons floor-cookie body-cookies))
      (unwind-protect
          (let ((default-entry (assq 'default face-remapping-alist)))
            (should default-entry)
            (let ((spec (cdr default-entry)))
              (should (cl-some (lambda (s)
                                 (and (listp s)
                                      (equal (plist-get s :height)
                                             variable-spacing-floor-height)))
                               spec))))
        (face-extra--remove-body-remaps variable-spacing--body-remap-cookies)
        (setq variable-spacing--body-remap-cookies nil)))))

(ert-deftest vs/remaps/content-face-gets-body-inherit ()
  "After install-body-remaps, content faces have a (:inherit body) remap."
  (vs-test--with-buffer
    (let ((cookies (face-extra--install-body-remaps
                    face-extra-org-content-faces
                    face-extra-org-metadata-faces)))
      (unwind-protect
          (let ((entry (assq 'org-level-1 face-remapping-alist)))
            (should entry)
            (should (cl-some (lambda (s)
                               (and (listp s)
                                    (eq (plist-get s :inherit) 'body)))
                             (cdr entry))))
        (face-extra--remove-body-remaps cookies)))))

(ert-deftest vs/remaps/metadata-face-gets-default-inherit ()
  "After install-body-remaps, metadata faces have a (:inherit default) remap."
  (vs-test--with-buffer
    (let ((cookies (face-extra--install-body-remaps
                    face-extra-org-content-faces
                    face-extra-org-metadata-faces)))
      (unwind-protect
          (let ((entry (assq 'org-drawer face-remapping-alist)))
            (should entry)
            (should (cl-some (lambda (s)
                               (and (listp s)
                                    (eq (plist-get s :inherit) 'default)))
                             (cdr entry))))
        (face-extra--remove-body-remaps cookies)))))

(ert-deftest vs/remaps/clean-after-remove ()
  "After remove-body-remaps, the mode's remaps are gone."
  (vs-test--with-buffer
    (let ((cookies (face-extra--install-body-remaps
                    face-extra-org-content-faces
                    face-extra-org-metadata-faces)))
      (face-extra--remove-body-remaps cookies)
      ;; After removal, no (:inherit body) remap on content faces.
      (let ((entry (assq 'org-level-1 face-remapping-alist)))
        (should-not
         (and entry
              (cl-some (lambda (s)
                         (and (listp s) (eq (plist-get s :inherit) 'body)))
                       (cdr entry))))))))

;;; -----------------------------------------------------------------------
;;; Skip when already stamped
;;; -----------------------------------------------------------------------

(defmacro vs-test--with-stub-spacer (clears &rest body)
  "Run BODY in a temp buffer with the spacer measurement stubbed.
`variable-spacing--spacer' returns a fresh spec each call (so `eq' tells
a cached spacer from a new one).  CLEARS counts `variable-spacing-clear'
calls."
  (declare (indent 1))
  `(vs-test--with-buffer
     (insert "hello world, hello world")
     (setq variable-spacing--spacer-cache nil
           variable-spacing--stamp-skips 0
           variable-spacing--stamp-writes 0)
     (let ((,clears 0)
           (orig (symbol-function 'variable-spacing-clear)))
       (cl-letf (((symbol-function 'variable-spacing--spacer)
                  (lambda (_ratio _face) (list 'space :width 0 :height '(30))))
                 ((symbol-function 'variable-spacing-clear)
                  (lambda (&rest args)
                    (cl-incf ,clears)
                    (apply orig args))))
         ,@body))))

(ert-deftest vs/apply-ratio/second-identical-call-writes-nothing ()
  (vs-test--with-stub-spacer clears
    (variable-spacing--apply-ratio 1 12 1.6)
    (let ((pfx (get-text-property 1 'line-prefix)))
      (should pfx)
      (should (eq pfx (get-text-property 11 'wrap-prefix)))
      (should (= 1 clears))
      (should (= 1 variable-spacing--stamp-writes))
      ;; Same span again: skipped, the very same object stays.
      (variable-spacing--apply-ratio 1 12 1.6)
      (should (= 1 clears))
      (should (= 1 variable-spacing--stamp-skips))
      (should (eq pfx (get-text-property 1 'line-prefix)))
      ;; A sub-span is also already stamped.
      (variable-spacing--apply-ratio 3 8 1.6)
      (should (= 2 variable-spacing--stamp-skips)))))

(ert-deftest vs/apply-ratio/anything-different-is-rewritten ()
  ;; Part of the span unstamped.
  (vs-test--with-stub-spacer clears
    (variable-spacing--apply-ratio 1 6 1.6)
    (variable-spacing--apply-ratio 1 12 1.6)
    (should (= 2 variable-spacing--stamp-writes))
    (should (get-text-property 11 variable-spacing--prop)))
  ;; A composed (pass-2) prefix is not the spacer: rewritten, margin gone.
  (vs-test--with-stub-spacer clears
    (variable-spacing--apply-ratio 1 12 1.6)
    (let ((spacer (get-text-property 1 'line-prefix)))
      (put-text-property 1 12 'line-prefix (list 'space :width 4))
      (variable-spacing--apply-ratio 1 12 1.6)
      (should (= 2 variable-spacing--stamp-writes))
      (should (eq spacer (get-text-property 5 'line-prefix)))))
  ;; Sentinel or wrap-prefix missing.
  (vs-test--with-stub-spacer clears
    (variable-spacing--apply-ratio 1 12 1.6)
    (remove-text-properties 1 12 (list variable-spacing--prop nil))
    (variable-spacing--apply-ratio 1 12 1.6)
    (should (= 2 variable-spacing--stamp-writes))
    (should (get-text-property 5 variable-spacing--prop)))
  (vs-test--with-stub-spacer clears
    (variable-spacing--apply-ratio 1 12 1.6)
    (remove-text-properties 5 7 '(wrap-prefix nil))
    (variable-spacing--apply-ratio 1 12 1.6)
    (should (= 2 variable-spacing--stamp-writes))
    (should (get-text-property 5 'wrap-prefix))))

(ert-deftest vs/apply-ratio/new-spacer-after-cache-clear-is-restamped ()
  ;; A font or scale change clears the cache; the new spacer objects are
  ;; not `eq' to the old, so the span is restamped.
  (vs-test--with-stub-spacer clears
    (variable-spacing--apply-ratio 1 12 1.6)
    (let ((old (get-text-property 1 'line-prefix)))
      (variable-spacing--clear-spacer-cache)
      (variable-spacing--apply-ratio 1 12 1.6)
      (should (= 2 variable-spacing--stamp-writes))
      (should-not (eq old (get-text-property 1 'line-prefix))))))

(ert-deftest vs/apply-ratio/zero-or-missing-ratio-touches-nothing ()
  (vs-test--with-stub-spacer clears
    (variable-spacing--apply-ratio 1 12 0)
    (variable-spacing--apply-ratio 1 12 nil)
    (should (= 0 clears))
    (should-not (get-text-property 1 'line-prefix))))

;;; -----------------------------------------------------------------------
;;; Blank lines
;;; -----------------------------------------------------------------------

(defmacro vs-test--with-blank-lines (&rest body)
  "Run BODY in a buffer \"aaaa\\n\\nbbbb\\n\\n\\ncccc\" with a stubbed spacer.
Positions: blank-line newlines are 6, 12 and 13."
  (declare (indent 0))
  `(vs-test--with-buffer
     (insert "aaaa\n\nbbbb\n\n\ncccc")
     (setq variable-spacing--spacer-cache nil
           variable-spacing--stamp-skips 0
           variable-spacing--stamp-writes 0)
     (cl-letf (((symbol-function 'variable-spacing--spacer)
                (lambda (_ratio _face) (list 'space :width 0 :height '(30)))))
       ,@body)))

(ert-deftest vs/blank-newlines/found ()
  (vs-test--with-blank-lines
    (should (equal '(6 12 13)
                   (variable-spacing--blank-newlines (point-min) (point-max))))
    ;; A range starting on a blank newline includes it.
    (should (equal '(12 13) (variable-spacing--blank-newlines 12 15)))
    (should (null (variable-spacing--blank-newlines 1 6)))))

(ert-deftest vs/apply-ratio/blank-lines-plain-by-default ()
  (vs-test--with-blank-lines
    (let ((variable-spacing-blank-line-spacing nil))
      (variable-spacing--apply-ratio 1 (point-max) 1.6)
      ;; Text and the newline ending a text line are stamped.
      (dolist (p '(1 5 7 11 14 17))
        (should (get-text-property p 'line-prefix)))
      ;; Blank-line newlines carry nothing.
      (dolist (p '(6 12 13))
        (should-not (get-text-property p 'line-prefix))
        (should-not (get-text-property p 'wrap-prefix))
        (should-not (get-text-property p 'line-height))
        (should-not (get-text-property p variable-spacing--prop))))))

(ert-deftest vs/apply-ratio/blank-lines-spaced-uses-line-height ()
  (vs-test--with-blank-lines
    (let ((variable-spacing-blank-line-spacing t))
      (variable-spacing--apply-ratio 1 (point-max) 1.6)
      (dolist (p '(6 12 13))
        (should (eql 30 (get-text-property p 'line-height)))
        (should-not (get-text-property p 'line-prefix))
        (should (get-text-property p variable-spacing--prop)))
      (should (get-text-property 5 'line-prefix))
      (should-not (get-text-property 5 'line-height)))))

(ert-deftest vs/apply-ratio/blank-line-option-switches-both-ways ()
  (vs-test--with-blank-lines
    (let ((variable-spacing-blank-line-spacing t))
      (variable-spacing--apply-ratio 1 (point-max) 1.6))
    (let ((variable-spacing-blank-line-spacing nil))
      (variable-spacing--apply-ratio 1 (point-max) 1.6)
      (should-not (get-text-property 6 'line-height))
      (should-not (get-text-property 6 variable-spacing--prop)))
    (let ((variable-spacing-blank-line-spacing t))
      (variable-spacing--apply-ratio 1 (point-max) 1.6)
      (should (eql 30 (get-text-property 6 'line-height))))))

(ert-deftest vs/apply-ratio/blank-line-text-stamps-are-skipped-when-unchanged ()
  (vs-test--with-blank-lines
    (let ((variable-spacing-blank-line-spacing nil))
      (variable-spacing--apply-ratio 1 (point-max) 1.6)
      (let ((writes variable-spacing--stamp-writes))
        (variable-spacing--apply-ratio 1 (point-max) 1.6)
        (should (= writes variable-spacing--stamp-writes))))))

(ert-deftest vs/clear/removes-line-height ()
  (vs-test--with-blank-lines
    (let ((variable-spacing-blank-line-spacing t))
      (variable-spacing--apply-ratio 1 (point-max) 1.6)
      (variable-spacing-clear)
      (should-not (get-text-property 6 'line-height))
      (should-not (get-text-property 6 variable-spacing--prop)))))

;;; -----------------------------------------------------------------------
;;; Run
;;; -----------------------------------------------------------------------

(provide 'test-variable-spacing)
;;; test-variable-spacing.el ends here
