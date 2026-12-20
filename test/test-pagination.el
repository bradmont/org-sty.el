;;; test-pagination.el --- ERT tests for pagination.el -*- lexical-binding: t; -*-

;;; Commentary:
;; Run with:
;;   emacs --batch -L /path/to/org-sty.el -l ert \
;;         -l test/test-pagination.el -f ert-run-tests-batch-and-exit
;;
;; The table is pure data plus buffer reads (line starts, buffer end), so
;; every test runs in a temp buffer; nothing here needs a window.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'pagination)

;;; Helpers

(defmacro pg-test-with-doc (nchars &rest body)
  "Run BODY in a temp buffer of NCHARS characters, lines of 10 characters.
Binds `table' to a fresh page table of the buffer."
  (declare (indent 1))
  `(with-temp-buffer
     (dotimes (i (/ ,nchars 10))
       (insert (format "line %04d\n" i)))
     (let ((table (pagination-make (current-buffer))))
       ,@body)))

(defun pg-test-set (table starts &rest keys)
  "Put TABLE into a state with STARTS.  KEYS: :valid :complete :tail-exact
:dirty-hi :anchor.  Heights, lines and sums are filled for the first VALID."
  (let* ((valid (or (plist-get keys :valid) (length starts)))
         (n (length starts)))
    (pagination-restore
     table
     (list :starts starts
           :heights (cl-loop for i below n collect (and (< i valid) 100))
           :lines (cl-loop for i below n collect (if (< i valid) 5 0))
           :sums (cl-loop for i below n collect (if (< i valid) 90 0))
           :valid valid
           :complete (plist-get keys :complete)
           :tail-exact (plist-get keys :tail-exact)
           :dirty-hi (or (plist-get keys :dirty-hi) 0)
           :anchor (plist-get keys :anchor)))))

(defun pg-test-starts (table)
  "Return TABLE's page starts as a list."
  (plist-get (pagination-snapshot table) :starts))

;;; Construction

(ert-deftest pg/make/one-unfitted-page ()
  (pg-test-with-doc 100
    (should (= (pagination-count table) 1))
    (should (= (pagination-start table 0) 1))
    (should (= (pagination-valid table) 1))
    (should-not (pagination-complete-p table))
    (should-not (pagination-height table 0))
    (should (= (pagination-rows table 0) 0))
    (should (= (pagination-end table 0) 101))))

(ert-deftest pg/make/respects-narrowing ()
  (pg-test-with-doc 100
    (narrow-to-region 20 40)
    (pagination-reset table)
    (should (= (pagination-start table 0) 1))
    (should (= (pagination-end table 0) 101))))

(ert-deftest pg/reset/clears-everything ()
  (pg-test-with-doc 300
    (pg-test-set table '(1 101 201) :complete t :tail-exact t :dirty-hi 50
                 :anchor 150)
    (pagination-reset table)
    (should (equal (pagination-snapshot table)
                   '(:starts (1) :heights (nil) :lines (0) :sums (0)
                     :valid 1 :complete nil :tail-exact nil :dirty-hi 0
                     :anchor nil)))))

;;; Reading

(ert-deftest pg/page-at/boundaries ()
  (pg-test-with-doc 400
    (pg-test-set table '(1 101 201 301))
    (should (= (pagination-page-at table 1) 0))
    (should (= (pagination-page-at table 100) 0))
    (should (= (pagination-page-at table 101) 1))
    (should (= (pagination-page-at table 300) 2))
    (should (= (pagination-page-at table 301) 3))
    (should (= (pagination-page-at table 9999) 3))
    (should (= (pagination-page-at table 0) 0))))

(ert-deftest pg/page-at/single-page ()
  (pg-test-with-doc 100
    (should (= (pagination-page-at table 50) 0))))

(ert-deftest pg/end/last-page-ends-at-buffer-end ()
  (pg-test-with-doc 300
    (pg-test-set table '(1 101 201))
    (should (= (pagination-end table 1) 201))
    (should (= (pagination-end table 2) 301))))

(ert-deftest pg/exact-p/follows-valid ()
  (pg-test-with-doc 300
    (pg-test-set table '(1 101 201) :valid 2)
    (should (pagination-exact-p table 0))
    (should (pagination-exact-p table 1))
    (should-not (pagination-exact-p table 2))))

(ert-deftest pg/frontier-start/is-last-exact-start ()
  (pg-test-with-doc 300
    (should (= (pagination-frontier-start table) 1))
    (pg-test-set table '(1 101 201) :valid 2)
    (should (= (pagination-frontier-start table) 101))
    (pg-test-set table '(1 101 201) :valid 3)
    (should (= (pagination-frontier-start table) 201))))

(ert-deftest pg/style-and-areas-are-constants ()
  (pg-test-with-doc 100
    (should (eq (pagination-style table 0) 'default))
    (should-not (pagination-areas table 0))))

;;; Tops

(ert-deftest pg/top/multiples-of-pitch ()
  (pg-test-with-doc 400
    (pg-test-set table '(1 101 201 301))
    (pagination-set-pitch table 50)
    (should (equal (cl-loop for i below 4 collect (pagination-top table i))
                   '(0 50 100 150)))))

(ert-deftest pg/page-at-top/inverse-and-edges ()
  (pg-test-with-doc 400
    (pg-test-set table '(1 101 201 301))
    (pagination-set-pitch table 50)
    (should (= (pagination-page-at-top table -1) -1))
    (should (= (pagination-page-at-top table -500) -1))
    (should (= (pagination-page-at-top table 0) 0))
    (should (= (pagination-page-at-top table 49) 0))
    (should (= (pagination-page-at-top table 50) 1))
    (should (= (pagination-page-at-top table 1000) 3))
    (dotimes (i 4)
      (should (= (pagination-page-at-top table (pagination-top table i)) i))
      (should (= (pagination-page-at-top table (1- (+ 50 (pagination-top
                                                          table i))))
                 i)))))

(ert-deftest pg/tops/rebuilt-when-count-or-pitch-change ()
  (pg-test-with-doc 400
    (pg-test-set table '(1 101))
    (pagination-set-pitch table 10)
    (should (= (pagination-top table 1) 10))
    (pagination-set-pitch table 20)
    (should (= (pagination-top table 1) 20))
    (pg-test-set table '(1 101 201 301))
    (should (= (pagination-top table 3) 60))))

;;; Extending the estimates

(ert-deftest pg/extend-estimates/line-starts-increasing ()
  (pg-test-with-doc 1000
    (pg-test-set table '(1 101) :valid 2)
    (pagination-extend-estimates table)
    (let ((starts (pg-test-starts table)))
      (should (> (length starts) 5))
      (should (equal (cl-subseq starts 0 2) '(1 101)))
      (should (apply #'< starts))
      ;; Lines are 10 characters starting at 1, so line starts are 1 mod 10.
      (dolist (s starts) (should (= (mod s 10) 1)))
      (should (< (car (last starts)) (pagination--doc-end table))))
    (should (= (pagination-valid table) 2))
    (let ((snap (pagination-snapshot table)))
      (should (= (length (plist-get snap :heights)) (pagination-count table)))
      (should (= (length (plist-get snap :lines)) (pagination-count table)))
      (should (= (length (plist-get snap :sums)) (pagination-count table))))
    (should-not (pagination-height table 2))
    (should (= (pagination-rows table 2) 0))))

(ert-deftest pg/extend-estimates/nothing-to-extend-on-short-doc ()
  (pg-test-with-doc 150
    (pg-test-set table '(1 101) :valid 2)
    (pagination-extend-estimates table)
    (should (equal (pg-test-starts table) '(1 101)))))

(ert-deftest pg/extend-estimates/anchor-kept-and-neighbours-dropped ()
  (pg-test-with-doc 2000
    (pg-test-set table '(1 101) :valid 2)
    (pagination-extend-estimates table)
    (let ((plain (pg-test-starts table)))
      (pg-test-set table '(1 101) :valid 2 :anchor 1005)
      (pagination-extend-estimates table)
      (let ((starts (pg-test-starts table)))
        (should (memq 1005 starts))
        (should (apply #'< starts))
        (should (= (pagination-anchor table) 1005))
        ;; No other start within half a page (50) of the anchor.
        (dolist (s starts)
          (unless (= s 1005) (should (>= (abs (- s 1005)) 50))))
        ;; Starts far from the anchor are the plain estimates.
        (should (memq 1 starts))
        (should (equal (cl-subseq starts 0 2) (cl-subseq plain 0 2)))))))

(ert-deftest pg/extend-estimates/anchor-dropped-when-behind-or-beyond ()
  (pg-test-with-doc 2000
    (pg-test-set table '(1 101 201) :valid 3 :anchor 150)
    (pagination-extend-estimates table)
    (should-not (pagination-anchor table))
    (pg-test-set table '(1 101) :valid 2 :anchor 5000)
    (pagination-extend-estimates table)
    (should-not (pagination-anchor table))))

(ert-deftest pg/set-anchor/stored ()
  (pg-test-with-doc 100
    (pagination-set-anchor table 42)
    (should (= (pagination-anchor table) 42))
    (pagination-set-anchor table nil)
    (should-not (pagination-anchor table))))

;;; Recording fits

(ert-deftest pg/record-fit/advances-frontier-with-estimates ()
  (pg-test-with-doc 1000
    (pagination-record-fit table 5 101 100 90)
    (should (= (pagination-valid table) 2))
    (should (= (pagination-start table 1) 101))
    (should (= (pagination-height table 0) 100))
    (should (= (pagination-rows table 0) 5))
    (should (= (pagination-row-sum table 0) 90))
    (should-not (pagination-height table 1))
    (should-not (pagination-complete-p table))
    (should (> (pagination-count table) 2))))

(ert-deftest pg/record-fit/last-page-completes ()
  (pg-test-with-doc 300
    (pg-test-set table '(1 101 201) :valid 3)
    (pagination-record-fit table 4 301 80 70)
    (should (pagination-complete-p table))
    (should (= (pagination-count table) 3))
    (should (= (pagination-valid table) 3))
    (should (= (pagination-height table 2) 80))
    (should-not (pagination-tail-exact-p table))))

(ert-deftest pg/record-fit/page-that-does-not-advance-is-last ()
  (pg-test-with-doc 300
    (pagination-record-fit table 0 1 10 0)
    (should (pagination-complete-p table))
    (should (= (pagination-count table) 1))))

(ert-deftest pg/record-fit/fresh-fit-drops-old-tail ()
  (pg-test-with-doc 1000
    (pg-test-set table '(1 101 777 888) :valid 2)
    (pagination-record-fit table 5 150 100 90)
    (should (= (pagination-valid table) 3))
    (should (equal (cl-subseq (pg-test-starts table) 0 3) '(1 101 150)))
    (should-not (memq 777 (pg-test-starts table)))))

(ert-deftest pg/record-fit/changed-hook-gets-fitted-page ()
  (pg-test-with-doc 1000
    (let (calls)
      (let ((pagination-changed-hook
             (list (lambda (tbl first) (push (cons tbl first) calls)))))
        (pagination-record-fit table 5 101 100 90))
      (should (cl-every (lambda (c) (eq (car c) table)) calls))
      ;; The last call reports the fitted page, 0.
      (should (= (cdr (car calls)) 0)))))

;;; Edits

(ert-deftest pg/after-change/shifts-later-starts-and-moves-frontier ()
  (pg-test-with-doc 500
    (pg-test-set table '(1 101 201 301 401) :complete t)
    (let ((page (pagination-after-change table 150 153 0)))
      (should (= page 1)))
    (should (equal (pg-test-starts table) '(1 101 204 304 404)))
    (should (= (pagination-valid table) 1))
    (should-not (pagination-complete-p table))
    (should (pagination-tail-exact-p table))
    (should (= (plist-get (pagination-snapshot table) :dirty-hi) 153))))

(ert-deftest pg/after-change/far-from-page-start-keeps-previous-pages ()
  (pg-test-with-doc 5000
    (pg-test-set table '(1 1001 2001 3001) :complete t)
    (let ((page (pagination-after-change table 2800 2801 0)))
      (should (= page 2)))
    (should (= (pagination-valid table) 2))
    (should (equal (pg-test-starts table) '(1 1001 2001 3002)))))

(ert-deftest pg/after-change/near-page-start-redoes-previous-page ()
  (pg-test-with-doc 5000
    (pg-test-set table '(1 1001 2001 3001) :complete t)
    ;; In page 2, 99 characters from its start: page 1 is redone as well.
    (pagination-after-change table 2100 2101 0)
    (should (= (pagination-valid table) 1))
    (pg-test-set table '(1 1001 2001 3001) :complete t)
    ;; 699 characters from the start: only page 2's frontier is redone.
    (pagination-after-change table 2700 2701 0)
    (should (= (pagination-valid table) 2))))

(ert-deftest pg/after-change/never-below-one-exact-page ()
  (pg-test-with-doc 500
    (pg-test-set table '(1 101 201) :complete t)
    (pagination-after-change table 5 6 0)
    (should (= (pagination-valid table) 1))))

(ert-deftest pg/after-change/edit-in-estimated-pages-returns-nil ()
  (pg-test-with-doc 3000
    (pg-test-set table '(1 1001 2001) :valid 2)
    (should-not (pagination-after-change table 2900 2901 0))
    (should (= (pagination-valid table) 2))
    (should (equal (pg-test-starts table) '(1 1001 2001)))
    (pg-test-set table '(1 1001 2001) :valid 2)
    ;; Edit before the estimated start shifts it.
    (should (= (pagination-after-change table 1500 1503 0) 1))
    (should (equal (pg-test-starts table) '(1 1001 2004)))
    (should (= (pagination-valid table) 1))))

(ert-deftest pg/after-change/deletion-moves-starts-inside-to-beg ()
  (pg-test-with-doc 3000
    (pg-test-set table '(1 1001 2001 2500) :complete t)
    ;; Delete 2400..2600: LEN 200, END = BEG.
    (pagination-after-change table 2400 2400 200)
    (should (equal (pg-test-starts table) '(1 1001 2001 2400)))
    (should (= (pagination-valid table) 1))))

(ert-deftest pg/after-change/incomplete-table-gets-no-exact-tail ()
  (pg-test-with-doc 3000
    (pg-test-set table '(1 1001 2001) :valid 2)
    (pagination-after-change table 1500 1501 0)
    (should-not (pagination-tail-exact-p table))))

(ert-deftest pg/after-change/changed-hook-gets-new-frontier ()
  (pg-test-with-doc 500
    (pg-test-set table '(1 101 201 301) :complete t)
    (let (calls)
      (let ((pagination-changed-hook
             (list (lambda (_tbl first) (push first calls)))))
        (pagination-after-change table 250 251 0))
      (should (equal calls '(1))))))

;;; Rejoining after an edit

(ert-deftest pg/record-fit/rejoins-old-tail-after-edit ()
  (pg-test-with-doc 500
    (pg-test-set table '(1 101 201 301 401) :complete t)
    (pagination-after-change table 150 153 0)
    ;; Page 0 is unchanged: ends at 101, an old start before the edit.
    (pagination-record-fit table 6 101 111 99)
    (should (= (pagination-valid table) 2))
    (should-not (pagination-complete-p table))
    ;; Page 1 now ends where the shifted old page 2 starts, beyond the edit.
    (pagination-record-fit table 7 204 122 88)
    (should (pagination-complete-p table))
    (should (equal (pg-test-starts table) '(1 101 204 304 404)))
    (should (= (pagination-valid table) 5))
    (should (= (pagination-height table 0) 111))
    (should (= (pagination-height table 1) 122))
    ;; The tail keeps its old measurements.
    (should (= (pagination-height table 2) 100))
    (should (= (pagination-rows table 4) 5))
    (should-not (pagination-tail-exact-p table))
    (should (= (plist-get (pagination-snapshot table) :dirty-hi) 0))))

(ert-deftest pg/record-fit/no-rejoin-inside-edited-text ()
  (pg-test-with-doc 600
    (pg-test-set table '(1 101 201 301 401) :complete t)
    ;; A large edit: dirty-hi well beyond the old start 204.
    (pagination-after-change table 150 250 0)
    (should (= (plist-get (pagination-snapshot table) :dirty-hi) 250))
    (pagination-record-fit table 6 101 111 99)
    ;; Ends at 301 (old 201 shifted by 100), but 301 > dirty-hi: rejoin ok.
    (pagination-record-fit table 7 301 122 88)
    (should (pagination-complete-p table))
    ;; A fit that ends inside the edited text, short of every old start:
    ;; no rejoin, the exact tail is kept.
    (pg-test-set table '(1 101 201 301 401) :complete t)
    (pagination-after-change table 150 250 0)
    (pagination-record-fit table 6 101 111 99)
    (pagination-record-fit table 7 230 122 88)
    (should-not (pagination-complete-p table))
    (should (= (pagination-valid table) 3))
    (should (pagination-tail-exact-p table))
    ;; A fit that ends past every old start without hitting one drops
    ;; the tail for fresh estimates (the shifted old starts are 301..501).
    (pg-test-set table '(1 101 201 301 401) :complete t)
    (pagination-after-change table 150 250 0)
    (pagination-record-fit table 6 101 111 99)
    (pagination-record-fit table 7 510 122 88)
    (should-not (pagination-complete-p table))
    (should-not (pagination-tail-exact-p table))
    (should (equal (cl-subseq (pg-test-starts table) 0 3) '(1 101 510)))))

(ert-deftest pg/record-fit/keeps-exact-tail-between-fits ()
  (pg-test-with-doc 500
    (pg-test-set table '(1 101 201 301 401) :complete t)
    (pagination-after-change table 150 153 0)
    ;; A fit ending short of every old start keeps the tail from the first
    ;; old start beyond it.
    (pagination-record-fit table 6 80 111 99)
    (should (= (pagination-valid table) 2))
    (should (equal (pg-test-starts table) '(1 80 101 204 304 404)))
    (should (pagination-tail-exact-p table))
    (should-not (pagination-complete-p table))))

;;; Snapshots

(ert-deftest pg/snapshot/round-trips ()
  (pg-test-with-doc 500
    (pg-test-set table '(1 101 201 301) :valid 3 :tail-exact t :dirty-hi 130
                 :anchor 250)
    (let ((snap (pagination-snapshot table)))
      (pagination-reset table)
      (pagination-restore table snap)
      (should (equal (pagination-snapshot table) snap)))))

;;; Applying observations

(ert-deftest pg/observe-fit/estimated-page-is-skipped ()
  (pg-test-with-doc 1000
    (pg-test-set table '(1 101 201) :valid 2)
    (should (eq (pagination-observe-fit table 2 5 301 100 90) 'skipped))
    (should (equal (pg-test-starts table) '(1 101 201)))))

;;; Lazy tables: displayed estimates are observed and corrected

(defun pg-test-estimator (page-len)
  "An estimator whose pages are PAGE-LEN characters long."
  (lambda (_table from pmax)
    (cons (cl-loop for s = (+ from page-len) then (+ s page-len)
                   while (< s pmax) collect s)
          t)))

(defmacro pg-test-with-lazy-table (&rest body)
  "Run BODY with a lazy table `table' over 1000 characters, 100 per page."
  `(pg-test-with-doc 1000
     (setq pagination-estimate-function (pg-test-estimator 100))
     (pagination-set-lazy table t)
     (pagination-extend-estimates table)
     ,@body))

(ert-deftest pg/lazy/estimates-fill-the-table-and-valid-stays-1 ()
  (pg-test-with-lazy-table
    (should (pagination-lazy-p table))
    (should (equal (pg-test-starts table)
                   '(1 101 201 301 401 501 601 701 801 901)))
    (should (= (pagination-valid table) 1))))

(ert-deftest pg/lazy/extend-from-keeps-earlier-starts-and-metrics ()
  (pg-test-with-lazy-table
    (pagination-observe-fit table 5 4 601 90 90)
    (pagination-observe-fit table 6 4 701 91 91)
    (pagination-extend-estimates table 4)
    ;; same starts again: what was seen of those pages is kept
    (should (= (pagination-height table 5) 90))
    (should (= (pagination-height table 6) 91))
    (setq pagination-estimate-function (pg-test-estimator 120))
    (pagination-extend-estimates table 4)
    (should (equal (pg-test-starts table)
                   '(1 101 201 301 401 521 641 761 881)))
    ;; page 5 starts at 521 now: no old data there
    (should-not (pagination-height table 5))))

(ert-deftest pg/lazy/average-from-the-first-page-uses-the-old-starts ()
  "An estimator that gives nothing must not leave pages of one character."
  (pg-test-with-lazy-table
    (setq pagination-estimate-function (lambda (&rest _) nil))
    (pagination-extend-estimates table)
    (should (<= (pagination-count table) 12))
    (should (>= (pagination-count table) 8))))

(ert-deftest pg/lazy/page-ending-at-the-next-start-is-same-then-metrics ()
  (pg-test-with-lazy-table
    (should (eq (pagination-observe-fit table 5 4 601 90 90) 'metrics))
    (should (= (pagination-rows table 5) 4))
    (should (eq (pagination-observe-fit table 5 4 601 90 90) 'same))
    (should (= (pagination-valid table) 1))))

(ert-deftest pg/lazy/a-wrong-next-start-is-corrected-and-the-tail-estimated-again ()
  (pg-test-with-lazy-table
    (should (eq (pagination-observe-fit table 5 4 590 90 90) 'corrected))
    (should (equal (pg-test-starts table)
                   '(1 101 201 301 401 501 590 690 790 890 990)))
    (should (= (pagination-valid table) 1))
    (should (= (pagination-rows table 5) 4))
    (should (= (pagination-rows table 6) 0))))

(ert-deftest pg/lazy/the-last-page-may-need-a-new-start ()
  (pg-test-with-lazy-table
    (should (eq (pagination-observe-fit table 9 4 950 90 90) 'corrected))
    (should (= (pagination-start table 10) 950))
    (should (= (pagination-count table) 11))))

(ert-deftest pg/lazy/a-page-that-reaches-the-end-drops-the-later-ones ()
  (pg-test-with-lazy-table
    (should (eq (pagination-observe-fit table 7 4 1001 90 90) 'corrected))
    (should (= (pagination-count table) 8))))

(ert-deftest pg/lazy/an-end-before-the-start-is-no-use ()
  (pg-test-with-lazy-table
    (should (eq (pagination-observe-fit table 5 0 501 0 0) 'skipped))
    (should (= (pagination-count table) 10))))

(ert-deftest pg/lazy/non-lazy-tables-still-skip ()
  (pg-test-with-doc 1000
    (pg-test-set table '(1 101 201) :valid 2)
    (should-not (pagination-lazy-p table))
    (should (eq (pagination-observe-fit table 2 5 301 100 90) 'skipped))))

(ert-deftest pg/observe-fit/frontier-is-fitted ()
  (pg-test-with-doc 1000
    (pg-test-set table '(1 101 201) :valid 2)
    (should (eq (pagination-observe-fit table 1 7 190 120 120) 'fitted))
    (should (= (pagination-valid table) 3))
    (should (= (pagination-start table 2) 190))
    (should (= (pagination-rows table 1) 7))
    (should (= (pagination-height table 1) 120))))

(ert-deftest pg/observe-fit/same-end-same-size-changes-nothing ()
  (pg-test-with-doc 300
    (pg-test-set table '(1 101 201) :complete t)
    (let ((calls 0) (snap (pagination-snapshot table)))
      (let ((pagination-changed-hook (list (lambda (&rest _) (cl-incf calls)))))
        (should (eq (pagination-observe-fit table 0 5 101 100 90) 'same)))
      (should (= calls 0))
      (should (equal (pagination-snapshot table) snap)))))

(ert-deftest pg/observe-fit/same-end-new-size-updates-metrics ()
  (pg-test-with-doc 300
    (pg-test-set table '(1 101 201) :complete t)
    (let (pages)
      (let ((pagination-changed-hook
             (list (lambda (_tbl first) (push first pages)))))
        (should (eq (pagination-observe-fit table 0 6 101 118 118) 'metrics)))
      (should (equal pages '(0))))
    (should (= (pagination-rows table 0) 6))
    (should (= (pagination-height table 0) 118))
    (should (= (pagination-row-sum table 0) 118))
    (should (equal (pg-test-starts table) '(1 101 201)))
    (should (pagination-complete-p table))))

(ert-deftest pg/observe-fit/different-end-moves-the-next-start-and-keeps-the-tail ()
  (pg-test-with-doc 1000
    (pg-test-set table '(1 101 201 301) :complete t)
    (should (eq (pagination-observe-fit table 1 7 190 120 120) 'corrected))
    ;; Starts 0..2 are exact, page 2 is the frontier, the tail is kept.
    (should (= (pagination-valid table) 3))
    (should-not (pagination-complete-p table))
    (should (pagination-tail-exact-p table))
    (should (equal (pg-test-starts table) '(1 101 190 301)))
    (should (= (pagination-count table) 4))
    (should (= (pagination-rows table 1) 7))
    (should (= (pagination-height table 1) 120))))

(ert-deftest pg/observe-fit/estimated-tail-stays-estimated-after-a-correction ()
  (pg-test-with-doc 1000
    (pg-test-set table '(1 101 201 301) :valid 3)
    (should (eq (pagination-observe-fit table 1 7 190 120 120) 'corrected))
    (should (= (pagination-valid table) 3))
    (should-not (pagination-tail-exact-p table))
    (should (equal (pg-test-starts table) '(1 101 190 301)))))

(ert-deftest pg/observe-fit/a-frontier-page-ending-on-an-old-start-completes-again ()
  (pg-test-with-doc 1000
    (pg-test-set table '(1 101 201 301) :complete t)
    (pagination-observe-fit table 1 7 190 120 120)
    ;; Page 2 starts at 190 and ends where the old page 3 started.
    (should (eq (pagination-observe-fit table 2 6 301 110 110) 'fitted))
    (should (pagination-complete-p table))
    (should (equal (pg-test-starts table) '(1 101 190 301)))))

(ert-deftest pg/observe-fit/end-past-the-following-start-drops-the-tail ()
  (pg-test-with-doc 1000
    (pg-test-set table '(1 101 201 301) :complete t)
    (should (eq (pagination-observe-fit table 1 7 350 120 120) 'corrected))
    (should (= (pagination-valid table) 3))
    (should-not (pagination-tail-exact-p table))
    (should (equal (cl-subseq (pg-test-starts table) 0 3) '(1 101 350)))
    (should-not (memq 301 (pg-test-starts table)))))

(ert-deftest pg/observe-fit/last-page-seen-to-end-stays-complete ()
  (pg-test-with-doc 300
    (pg-test-set table '(1 101 201) :complete t)
    (should (eq (pagination-observe-fit table 2 4 301 80 80) 'fitted))
    (should (pagination-complete-p table))
    (should (= (pagination-count table) 3))
    (should (= (pagination-height table 2) 80))))

(ert-deftest pg/observe-fit/last-page-seen-again-unchanged-is-same ()
  (pg-test-with-doc 300
    (pg-test-set table '(1 101 201) :complete t)
    (should (eq (pagination-observe-fit table 2 4 301 80 80) 'fitted))
    (let ((calls 0) (snap (pagination-snapshot table)))
      (let ((pagination-changed-hook (list (lambda (&rest _) (cl-incf calls)))))
        (should (eq (pagination-observe-fit table 2 4 301 80 79) 'same)))
      (should (= calls 0))
      (should (equal (pagination-snapshot table) snap)))))

(ert-deftest pg/observe-fit/row-sum-alone-is-not-a-difference ()
  (pg-test-with-doc 300
    (pg-test-set table '(1 101 201) :complete t)
    (pagination-observe-fit table 0 5 101 100 100)
    (should (eq (pagination-observe-fit table 0 5 101 100 90) 'same))))

(ert-deftest pg/observe-fit/last-page-seen-ending-early-adds-a-page ()
  (pg-test-with-doc 600
    (pg-test-set table '(1 101 201) :complete t)
    (should (eq (pagination-observe-fit table 2 4 250 80 80) 'fitted))
    (should-not (pagination-complete-p table))
    (should (= (pagination-start table 3) 250))
    (should (= (pagination-valid table) 4))))

;;; The mode and the observer

(defmacro pg-test-with-mode (nchars &rest body)
  "Run BODY in a document of NCHARS with `pagination-mode' on.
No timer is left running; counters are zeroed."
  (declare (indent 1))
  `(let ((face-extra--observe-buffers nil)
         (face-extra--observe-timer nil)
         (face-extra--observe-stats (make-hash-table :test #'equal)))
     (pagination-stats-reset)
     (unwind-protect
         (with-temp-buffer
           (dotimes (i (/ ,nchars 10)) (insert (format "line %04d\n" i)))
           (pagination-mode 1)
           (let ((table (pagination-table)))
             (ignore table)
             ,@body))
       (when (timerp face-extra--observe-timer)
         (cancel-timer face-extra--observe-timer)))))

(ert-deftest pg/mode/creates-table-and-hooks ()
  (pg-test-with-mode 300
    (should (pagination-table-p table))
    (should (eq (pagination-buffer table) (current-buffer)))
    (should (memq 'pagination face-extra--observe-attached))
    (should (memq #'pagination--on-after-change after-change-functions))
    (pagination-mode -1)
    (should-not (pagination-table))
    (should-not (memq 'pagination face-extra--observe-attached))
    (should-not (memq #'pagination--on-after-change after-change-functions))))

(ert-deftest pg/mode/change-requests-an-observation ()
  (pg-test-with-mode 300
    (should-not face-extra--observe-pending)
    (insert "x")
    (should (equal face-extra--observe-pending '(pagination)))
    (should (timerp face-extra--observe-timer))))

(ert-deftest pg/mode/wrap-event-requests-an-observation ()
  (pg-test-with-mode 300
    (run-hook-with-args 'face-extra-post-change-functions nil nil)
    (should-not face-extra--observe-pending)
    (run-hook-with-args 'face-extra-post-change-functions nil 'overflow)
    (should (equal face-extra--observe-pending '(pagination)))))

(ert-deftest pg/observer/applies-rows-of-the-displayed-page ()
  (pg-test-with-mode 1000
    (pg-test-set table '(1 101 201) :valid 2)
    (let* ((w (selected-window)) results
           (pagination-windows-function (lambda () (list (cons 1 w))))
           (pagination-observed-hook
            (list (lambda (_tbl page res) (push (cons page res) results))))
           (face-extra-observe-read-function
            (lambda (win)
              (face-extra--make-rows :window win :start 101 :end 190
                                     :bottoms [20 40 60] :exact-last t))))
      (face-extra-observe-run-now 'pagination)
      (should (equal results '((1 . fitted))))
      (should (= (pagination-valid table) 3))
      (should (= (pagination-start table 2) 190))
      (should (= (pagination-rows table 1) 3))
      (should (= (pagination-height table 1) 60))
      (should (= (pagination-stat 'fitted) 1)))))

(ert-deftest pg/observer/window-not-at-the-recorded-start-is-stale ()
  (pg-test-with-mode 1000
    (pg-test-set table '(1 101 201) :valid 2)
    (let* ((w (selected-window))
           (pagination-windows-function (lambda () (list (cons 1 w))))
           (face-extra-observe-read-function
            (lambda (win)
              (face-extra--make-rows :window win :start 99 :end 190
                                     :bottoms [20] :exact-last t))))
      (face-extra-observe-run-now 'pagination)
      (should (= (pagination-valid table) 2))
      (should (= (pagination-stat 'stale) 1)))))

(defvar pg-test--n 0 "Number of reads made by the cascade test's reader.")

(ert-deftest pg/observer/cascades-in-page-order-over-matching-windows ()
  ;; Page 1 is the frontier and its window matches; once fitted, page 2's
  ;; recorded start is the one page 1 reported, so page 2 is read too.
  (pg-test-with-mode 1000
    (pg-test-set table '(1 101 201 301) :valid 2)
    (let* ((w (selected-window))
           (pagination-windows-function
            (lambda () (list (cons 2 w) (cons 1 w))))
           (face-extra-observe-read-function
            (lambda (win)
              (let ((s (window-start win)))
                (ignore s)
                (face-extra--make-rows
                 :window win :start (if (eq (cl-incf pg-test--n) 1) 101 190)
                 :end (if (eq pg-test--n 1) 190 280)
                 :bottoms [20 40] :exact-last t)))))
      (let ((pg-test--n 0))
        (face-extra-observe-run-now 'pagination))
      (should (= (pagination-valid table) 4))
      (should (equal (cl-subseq (pg-test-starts table) 0 4) '(1 101 190 280)))
      (should (= (pagination-stat 'fitted) 2)))))

(provide 'test-pagination)

;;; test-pagination.el ends here
