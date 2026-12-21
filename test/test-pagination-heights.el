;;; test-pagination-heights.el --- ERT tests for pagination-heights.el -*- lexical-binding: t; -*-

;;; Commentary:
;; Run with:
;;   emacs --batch -L /path/to/org-sty.el -l ert \
;;         -l test/test-pagination-heights.el -f ert-run-tests-batch-and-exit
;;
;; No display: font metrics, row ends and row skipping are replaced by
;; fakes.  Fake font: ascent 10, descent 4 (a 14 px row).  Fake layout: a
;; logical line is cut into rows of 20 characters (`ph-test--row-end').

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'pagination)
(require 'pagination-heights)

(defun ph-test--row-end (_win pos)
  "Fake row end: rows of at most 20 characters, never across a newline."
  (let ((eol (save-excursion (goto-char pos) (line-end-position))))
    (if (<= (- eol pos) 20) (min (point-max) (1+ eol)) (+ pos 20))))

(defmacro ph-test-with-doc (lines &rest body)
  "Run BODY in a temp buffer holding LINES (a list of strings), one per line.
Binds `win' to the selected window."
  (declare (indent 1))
  `(with-temp-buffer
     (dolist (l ,lines) (insert l "\n"))
     (let ((win (selected-window))
           (pagination-heights-face-ad-function (lambda (_f _w) (cons 10 4)))
           (pagination-heights-row-end-function #'ph-test--row-end)
           (pagination-heights-log nil)
           (pagination-heights-debug nil))
       (setq pagination-heights--face-cache nil pagination-heights--sigs nil
             pagination-heights--stats nil)
       (pagination-heights-enable)
       ,@body)))

(defun ph-test--lines (n &optional len)
  "N lines of LEN (default 5) characters."
  (cl-loop for i below n collect (make-string (or len 5) (+ ?a (mod i 26)))))

;;; Features and the seed model

(ert-deftest ph/features/plain-row-is-ascent-plus-descent ()
  (ph-test-with-doc '("hello")
    (should (equal (pagination-heights--features win 1 7) '(0 nil 10 4 nil)))
    (should (= (pagination-heights--seed '(0 nil 10 4 nil)) 14))))

(ert-deftest ph/features/spacer-wins-when-taller ()
  (ph-test-with-doc '("hello")
    (put-text-property 1 2 'line-prefix
                       (propertize " " 'display '(space :height (30))))
    (let ((sig (pagination-heights--features win 1 7)))
      (should (= (car sig) 30))
      (should (= (pagination-heights--seed sig) 30)))))

(ert-deftest ph/features/blank-row-ignores-spacer ()
  (ph-test-with-doc '("")
    (put-text-property 1 2 'line-prefix
                       (propertize " " 'display '(space :height (30))))
    (let ((sig (pagination-heights--features win 1 2)))
      (should (= (car sig) 0))
      (should (cadr sig))
      (should (= (pagination-heights--seed sig) 14)))))

(ert-deftest ph/features/continuation-uses-wrap-prefix ()
  (ph-test-with-doc '("aaaaaaaaaaaaaaaaaaaabbbbb")
    (put-text-property 1 2 'line-prefix (propertize " " 'display '(space :height (30))))
    (put-text-property 1 2 'wrap-prefix (propertize " " 'display '(space :height (20))))
    (put-text-property 21 22 'wrap-prefix (propertize " " 'display '(space :height (20))))
    (should (= (car (pagination-heights--features win 21 26)) 20))))

(ert-deftest ph/features/invisible-text-counts-for-nothing ()
  (ph-test-with-doc '("hello")
    (put-text-property 1 7 'invisible t)
    (should (equal (pagination-heights--features win 1 7) '(0 nil 0 0 nil)))))

(ert-deftest ph/features/raise-and-overlay-string-grow-the-row ()
  (ph-test-with-doc '("hello")
    (put-text-property 1 2 'display '(raise 0.5))
    (let ((sig (pagination-heights--features win 1 7)))
      ;; 14 * 0.5 = 7: ascent 17, descent 4 (the other runs keep 10/4)
      (should (= (nth 2 sig) 17))
      (should (memq 'display (nth 4 sig))))
    (let ((o (make-overlay 3 3)))
      (overlay-put o 'before-string (propertize "x" 'face 'bold))
      (should (memq 'overlay-string
                    (nth 4 (pagination-heights--features win 1 7)))))))

(ert-deftest ph/features/raise-keeps-descent-and-lowering-keeps-ascent ()
  ;; Emacs adds a raise to the ascent only and a lowering to the descent only.
  (ph-test-with-doc '("h")
    (put-text-property 1 2 'display '(raise 0.5))
    (let ((sig (pagination-heights--features win 1 2)))
      (should (= (nth 2 sig) 17))       ; 10 + 7
      (should (= (nth 3 sig) 4))))      ; not 4 - 7
  (ph-test-with-doc '("h")
    (put-text-property 1 2 'display '(raise -0.5))
    (let ((sig (pagination-heights--features win 1 2)))
      (should (= (nth 2 sig) 10))
      (should (= (nth 3 sig) 11)))))    ; 4 + 7

(defface ph-test-overlined '((t :overline "#888888")) "Test face with an overline.")

(ert-deftest ph/features/overline-adds-the-margin-to-the-ascent ()
  ;; xdisp.c: a face with an overline gets `overline-margin' more ascent.
  (ph-test-with-doc '("hello")
    (put-text-property 1 6 'face 'ph-test-overlined)
    (let ((sig (pagination-heights--features win 1 7))
          (margin overline-margin))
      (should (= (nth 2 sig) (+ 10 margin)))   ; the newline run has no face
      (should (= (nth 3 sig) 4))))
  (ph-test-with-doc '("hello")
    (put-text-property 1 6 'face 'bold)
    (should (= (nth 2 (pagination-heights--features win 1 7)) 10)))
  ;; a plist face and a list of faces
  (should (pagination-heights--overline-p '(:overline t)))
  (should (pagination-heights--overline-p '(bold ph-test-overlined)))
  (should-not (pagination-heights--overline-p '(bold italic))))

(ert-deftest ph/features/width-only-prefix-adds-no-height ()
  ;; Measured live: a `(space :width N)' prefix with a face does not make
  ;; its row taller (estimating its face's font gave 18 for rows of 15).
  (ph-test-with-doc '("hello")
    (setq pagination-heights-face-ad-function
          (lambda (f _w) (if (eq f 'ph-test-big) (cons 17 5) (cons 10 4))))
    (put-text-property
     1 2 'line-prefix
     (propertize " " 'display '(space :width 4) 'face 'ph-test-big))
    (should (equal (pagination-heights--features win 1 7) '(0 nil 10 4 nil)))))

(ert-deftest ph/features/prefix-is-read-at-the-first-visible-character ()
  ;; xdisp.c skips invisible text at a row start before the line-prefix
  ;; lookup, so a hidden start reads the prefix of the first visible char.
  (ph-test-with-doc '("#+title: Ch1")
    (put-text-property 1 10 'invisible t)
    (put-text-property 10 11 'line-prefix
                       (propertize " " 'display '(space :height (30))))
    (should (= (car (pagination-heights--features win 1 14)) 30))))

;;; Units

(ert-deftest ph/unit/rows-and-heights ()
  (ph-test-with-doc (list (make-string 45 ?a))
    (let ((u (pagination-heights--unit win 1)))
      (should (= (nth 0 u) 46))           ; length incl. newline
      (should (= (nth 2 u) 3))            ; rows
      (should (= (pagination-heights--hs-total (nth 3 u) 3) 42))
      (should (integerp (nth 3 u))))))

(ert-deftest ph/unit/second-read-is-a-hit ()
  (ph-test-with-doc (ph-test--lines 2)
    (pagination-heights--unit win 1)
    (should (= (pagination-heights-stat :units-computed) 1))
    (pagination-heights--unit win 1)
    (should (= (pagination-heights-stat :units-computed) 1))
    (should (= (pagination-heights-stat :units-hit) 1))))

(ert-deftest ph/unit/invisible-line-is-zero-rows ()
  (ph-test-with-doc (ph-test--lines 3)
    (put-text-property 7 13 'invisible t)  ; the whole second line
    (let ((u (pagination-heights--unit win 7)))
      (should (= (nth 2 u) 0))
      (should (= (nth 0 u) 6)))))

(ert-deftest ph/unit/edit-clears-the-stored-unit ()
  (ph-test-with-doc (ph-test--lines 3)
    (pagination-heights--unit win 7)
    (should (get-text-property 7 pagination-heights--prop))
    (goto-char 9) (insert (make-string 30 ?z))
    (should-not (get-text-property 7 pagination-heights--prop))
    (let ((u (pagination-heights--unit win 7)))
      (should (= (nth 2 u) 2)))))             ; 35 characters: two rows

(ert-deftest ph/unit/layout-generation-makes-it_stale ()
  (ph-test-with-doc (ph-test--lines 2)
    (pagination-heights--unit win 1)
    (face-extra-bump-layout-gen)
    (pagination-heights--unit win 1)
    (should (= (pagination-heights-stat :units-computed) 2))))

(ert-deftest ph/unit/unequal-rows-pack-as-first-and-rest ()
  (should (eq 14 (pagination-heights--pack '(14 14 14))))
  (should (equal (pagination-heights--pack '(30 14 14)) '(30 . 14)))
  (let ((v (pagination-heights--pack '(14 30 14))))
    (should (vectorp v))
    (should (= (pagination-heights--hs-total v 3) 58)))
  (should (= (pagination-heights--hs-total '(30 . 14) 3) 58))
  (should (= (pagination-heights--hs-ref '(30 . 14) 0) 30))
  (should (= (pagination-heights--hs-ref '(30 . 14) 2) 14)))

;;; Row starts

(ert-deftest ph/unit/learning-reprices-without-layout ()
  (ph-test-with-doc (list (make-string 45 ?a))
    (pagination-heights--unit win 1)
    (dotimes (_ 3) (pagination-heights--sig-learn '(0 nil 10 4 nil) 20))
    (let ((pagination-heights-row-end-function
           (lambda (&rest _) (error "layout asked for"))))
      (let ((u (pagination-heights--unit win 1)))
        (should (= (pagination-heights--hs-total (nth 3 u) (nth 2 u)) 60))
        (should (= (pagination-heights-stat :units-repriced) 1))))))

(ert-deftest ph/unit/stores-row-start-offsets ()
  (ph-test-with-doc (list (make-string 45 ?a))
    (let ((u (pagination-heights--unit win 1)))
      (should (equal (nth 4 u) '(20 40))))))

(ert-deftest ph/unit/one-row-has-no-offsets ()
  (ph-test-with-doc (ph-test--lines 1)
    (should-not (nth 4 (pagination-heights--unit win 1)))))

(ert-deftest ph/unit/measured-unit-keeps-offsets ()
  (ph-test-with-doc (list (make-string 45 ?a))
    (pagination-heights-learn-rows win (ph-test--rows 1 '(14 14 14)))
    (let ((u (pagination-heights--read 1 win)))
      (should (nth 1 u))
      (should (equal (nth 4 u) '(20 40))))))

(ert-deftest ph/page/needs-no-layout-once-the-units-are-stored ()
  (ph-test-with-doc (list (make-string 100 ?a) "tail")
    (pagination-heights--page-end win 1 50)
    (pagination-heights--page-end win 61 50)
    (let ((pagination-heights-row-end-function
           (lambda (&rest _) (error "layout asked for"))))
      (should (= (car (pagination-heights--page-end win 1 50)) 61))
      (should (= (nth 1 (pagination-heights--page-end win 61 50)) 3)))))

;;; Pages

(ert-deftest ph/page/fills-whole-lines-then-breaks-between-lines ()
  (ph-test-with-doc (ph-test--lines 10)     ; 10 one-row lines of 14 px
    (let ((r (pagination-heights--page-end win 1 50)))
      (should (= (nth 0 r) 19))              ; line 4 starts at 1 + 3*6
      (should (= (nth 1 r) 3))
      (should (= (nth 2 r) 42)))))

(ert-deftest ph/page/breaks-inside-a-paragraph ()
  (ph-test-with-doc (list (make-string 100 ?a) "tail")   ; 5 rows, then 1
    (let ((r (pagination-heights--page-end win 1 50)))
      (should (= (nth 0 r) 61))              ; after 3 rows of 20
      (should (= (nth 1 r) 3)))))

(ert-deftest ph/page/starts-in-the-middle-of-a-paragraph ()
  (ph-test-with-doc (list (make-string 100 ?a) "tail")
    (let ((r (pagination-heights--page-end win 61 50)))
      ;; 2 rows left in the paragraph (28), then "tail" (14) = 42 <= 50
      (should (= (nth 1 r) 3))
      (should-not (nth 0 r)))))              ; reaches the end of the buffer

(ert-deftest ph/page/a-row-taller-than-the-page-still-goes-on-it ()
  (ph-test-with-doc (ph-test--lines 3)
    (let ((r (pagination-heights--page-end win 1 5)))
      (should (= (nth 1 r) 1))
      (should (= (nth 0 r) 7)))))

(ert-deftest ph/page/empty-lines-have-height ()
  (ph-test-with-doc '("" "" "" "")
    (let ((r (pagination-heights--page-end win 1 30)))
      (should (= (nth 1 r) 2)))))

(ert-deftest ph/estimate/starts-cover-the-document ()
  (ph-test-with-doc (ph-test--lines 10)
    (let ((r (pagination-heights-estimate-starts win 1 50)))
      (should (equal (car r) '(19 37 55)))
      (should (cdr r)))))

(ert-deftest ph/estimate/max-pages-stops-early-and-is-not-complete ()
  (ph-test-with-doc (ph-test--lines 10)
    (let ((r (pagination-heights-estimate-starts win 1 50 2)))
      (should (equal (car r) '(19 37)))
      (should-not (cdr r)))))

(ert-deftest ph/estimate/second-call-uses-stored-units ()
  (ph-test-with-doc (ph-test--lines 10)
    (pagination-heights-estimate-starts win 1 50)
    (let ((n (pagination-heights-stat :units-computed)))
      (pagination-heights-estimate-starts win 1 50)
      (should (= n (pagination-heights-stat :units-computed))))))

(ert-deftest ph/estimate/time-out-is-not-complete ()
  (ph-test-with-doc (ph-test--lines 10)
    (let ((pagination-heights-estimate-seconds -1.0))
      (let ((r (pagination-heights-estimate-starts win 1 50)))
        (should-not (cdr r))
        (should (null (car r)))))))

;;; Learning

(defun ph-test--rows (start heights)
  "A fake `face-extra-rows' for the page at START with row HEIGHTS."
  (let ((acc 0))
    (face-extra--make-rows
     :start start
     :bottoms (vconcat (mapcar (lambda (h) (setq acc (+ acc h))) heights)))))

(ert-deftest ph/learn/a-measured_row_teaches_its_signature ()
  (ph-test-with-doc (ph-test--lines 3)
    (let ((sig '(0 nil 10 4 nil)))
      (should (= (pagination-heights--sig-h sig) 14))
      (pagination-heights-learn-rows win (ph-test--rows 1 '(16 16 16)))
      (should (= (pagination-heights--sig-h sig) 16)))))

(ert-deftest ph/learn/mode-wins-over-the-odd-one ()
  (ph-test-with-doc (ph-test--lines 4)
    (pagination-heights-learn-rows win (ph-test--rows 1 '(16 16 16 19)))
    (should (= (pagination-heights--sig-h '(0 nil 10 4 nil)) 16))))

(ert-deftest ph/learn/stores-measured-units ()
  (ph-test-with-doc (ph-test--lines 3)
    (pagination-heights-learn-rows win (ph-test--rows 1 '(16 17 18)))
    (let ((u (pagination-heights--read 1 win)))
      (should u)
      (should (nth 1 u))                    ; measured
      (should (= (nth 2 u) 1))
      (should (= (pagination-heights--hs-total (nth 3 u) 1) 16)))
    (should (= (pagination-heights-stat :units-written) 3))))

(ert-deftest ph/learn/relearning-stales-estimates-not-measurements ()
  (ph-test-with-doc (ph-test--lines 4)
    ;; line 4 (at 19) is estimated, lines 1-3 get measured
    (pagination-heights--unit win 19)
    (pagination-heights-learn-rows win (ph-test--rows 1 '(16 16 16)))
    (should (pagination-heights--read 1 win))          ; measured: kept
    (should-not (pagination-heights--read 19 win))))   ; estimated: stale

(ert-deftest ph/learn/does-not-store-a-unit-that-starts-above-the-page ()
  (ph-test-with-doc (list (make-string 45 ?a))
    ;; the page shows rows 2 and 3 only
    (pagination-heights-learn-rows win (ph-test--rows 21 '(14 14)))
    (should-not (get-text-property 1 pagination-heights--prop))))

(ert-deftest ph/learn/debug-logs-wrong-rows-only ()
  (ph-test-with-doc (ph-test--lines 3)
    (let ((pagination-heights-debug t))
      (pagination-heights-learn-rows win (ph-test--rows 1 '(14 16 14)) 7)
      (should (= (length pagination-heights-log) 1))
      (let ((e (car pagination-heights-log)))
        (should (eq (plist-get e :kind) 'row))
        (should (= (plist-get e :est) 14))
        (should (= (plist-get e :measured) 16))
        (should (= (plist-get e :diff) -2))
        (should (eq (plist-get e :source) 'learned)) ; row 1 of this page taught it
        (should (= (plist-get e :page) 7))
        (should (= (plist-get e :start) 7))
        (should (equal (plist-get e :text) "bbbbb\n"))))))

(ert-deftest ph/learn/miss-function-explains-a-logged-row ()
  (ph-test-with-doc (ph-test--lines 3)
    (let ((pagination-heights-debug t)
          (pagination-heights-miss-function
           (lambda (_w s e sig est h) (format "%d-%d %S %d %d" s e sig est h))))
      (pagination-heights-learn-rows win (ph-test--rows 1 '(14 16 14)) 7)
      (let ((e (car pagination-heights-log)))
        (should (equal (plist-get e :explain) "7-13 (0 nil 10 4 nil) 14 16"))
        (should (= (plist-get e :bottom) 30))))
    nil)
  ;; an erroring function is caught
  (ph-test-with-doc (ph-test--lines 3)
    (let ((pagination-heights-debug t)
          (pagination-heights-miss-function (lambda (&rest _) (error "boom"))))
      (pagination-heights-learn-rows win (ph-test--rows 1 '(14 16 14)) 7)
      (should (string-match-p "explain failed"
                              (plist-get (car pagination-heights-log) :explain))))))

(ert-deftest ph/learn/hit-function-logs-right-rows-of_chosen_signatures ()
  (ph-test-with-doc (ph-test--lines 3)
    (let ((pagination-heights-debug t)
          (pagination-heights-log-hit-p (lambda (sig) (equal (nth 2 sig) 10)))
          (pagination-heights-miss-function (lambda (&rest _) "why")))
      (pagination-heights-learn-rows win (ph-test--rows 1 '(14 14 14)) 3)
      (should (= (length pagination-heights-log) 3))
      (should (cl-every (lambda (e) (eq (plist-get e :kind) 'hit))
                        pagination-heights-log))
      (should (equal (plist-get (car pagination-heights-log) :explain) "why")))))

(ert-deftest ph/learn/debug-off-logs-nothing-but-counts ()
  (ph-test-with-doc (ph-test--lines 3)
    (pagination-heights-learn-rows win (ph-test--rows 1 '(14 16 14)))
    (should-not pagination-heights-log)
    (should (= (pagination-heights-stat :rows-off) 1))))

(ert-deftest ph/learn/debug-logs-a-unit_estimated_wrong ()
  (ph-test-with-doc (ph-test--lines 2)
    (let ((pagination-heights-debug t))
      (pagination-heights--unit win 1)          ; estimated: 14
      (pagination-heights-learn-rows win (ph-test--rows 1 '(20 14)))
      (should (cl-find 'unit pagination-heights-log
                       :key (lambda (e) (plist-get e :kind))))
      (let ((u (cl-find 'unit pagination-heights-log
                        :key (lambda (e) (plist-get e :kind)))))
        (should (= (plist-get u :est) 14))
        (should (= (plist-get u :measured) 20))))))

(ert-deftest ph/learn/log-is-capped ()
  (ph-test-with-doc (ph-test--lines 6)
    (let ((pagination-heights-debug t) (pagination-heights-log-max 2))
      (pagination-heights-learn-rows win (ph-test--rows 1 '(15 16 17 18 19 20)))
      (should (= (length pagination-heights-log) 2)))))

(ert-deftest ph/learn/log-file-gets-one-line-per-entry ()
  (let ((f (make-temp-file "ph-log")))
    (unwind-protect
        (ph-test-with-doc (ph-test--lines 3)
          (let ((pagination-heights-debug t) (pagination-heights-log-file f))
            (pagination-heights-learn-rows win (ph-test--rows 1 '(15 16 14)))
            (with-temp-buffer
              (insert-file-contents f)
              (should (= (count-lines (point-min) (point-max)) 3))
              (goto-char (point-min))
              (should (eq (plist-get (read (current-buffer)) :kind) 'row)))))
      (delete-file f))))

(ert-deftest ph/learn/report-groups-by-signature ()
  (ph-test-with-doc (ph-test--lines 3)
    (let ((pagination-heights-debug t))
      (pagination-heights-learn-rows win (ph-test--rows 1 '(16 16 16)))
      (let ((r (pagination-heights-report)))
        (should (string-match-p "x1 sig (0 nil 10 4 nil)" r))
        (should (string-match-p "mean diff -2\\.0" r))))))

;;; Caches

(ert-deftest ph/caches/clear-on-font-change ()
  (ph-test-with-doc (ph-test--lines 2)
    (pagination-heights-learn-rows win (ph-test--rows 1 '(16 16)))
    (should (= (pagination-heights--sig-h '(0 nil 10 4 nil)) 16))
    (pagination-heights-clear-caches)
    (should (= (pagination-heights--sig-h '(0 nil 10 4 nil)) 14))))

(ert-deftest ph/caches/face-metrics-are-looked-up-once-per-face ()
  (let ((calls 0))
    (ph-test-with-doc (ph-test--lines 3)
      (let ((pagination-heights-face-ad-function
             (lambda (_f _w) (cl-incf calls) (cons 10 4))))
        (pagination-heights--features win 1 7)
        (pagination-heights--features win 7 13)
        (should (= calls 1))))))

;;; Hook into the page table

(ert-deftest ph/table/extend-estimates-takes-the-estimator-first ()
  (ph-test-with-doc (ph-test--lines 10)
    (let ((table (pagination-make (current-buffer))))
      (setq pagination-estimate-function
            (lambda (_table from _pmax)
              (pagination-heights-estimate-starts win from 50)))
      (pagination-extend-estimates table)
      (should (equal (cdr (append (pagination-snapshot-starts table) nil))
                     '(19 37 55))))))

(defun pagination-snapshot-starts (table)
  (plist-get (pagination-snapshot table) :starts))

(ert-deftest ph/table/unfinished-estimate-is-completed-by-average ()
  (ph-test-with-doc (ph-test--lines 10)
    (let ((table (pagination-make (current-buffer))))
      (setq pagination-estimate-function
            (lambda (_table from _pmax)
              (pagination-heights-estimate-starts win from 50 1)))
      (pagination-extend-estimates table)
      (let ((starts (pagination-snapshot-starts table)))
        (should (> (length starts) 2))
        (should (= (nth 1 starts) 19))
        (should (cl-every #'< starts (cdr starts)))))))

(ert-deftest ph/table/no-estimator-keeps-the-old-behaviour ()
  (ph-test-with-doc (ph-test--lines 10)
    (let ((table (pagination-make (current-buffer))))
      (setq pagination-estimate-function nil)
      (pagination-extend-estimates table)
      ;; a single page fitted so far: average length 0 -> floors at 1.0
      (should (>= (length (pagination-snapshot-starts table)) 1)))))

(ert-deftest ph/table/a-failing-estimator-falls-back ()
  (ph-test-with-doc (ph-test--lines 10)
    (let ((table (pagination-make (current-buffer))))
      (setq pagination-estimate-function (lambda (&rest _) (error "boom")))
      (pagination-extend-estimates table)
      (should (>= (length (pagination-snapshot-starts table)) 1)))))

(provide 'test-pagination-heights)
;;; test-pagination-heights.el ends here
