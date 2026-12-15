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

(provide 'test-pagination)

;;; test-pagination.el ends here
