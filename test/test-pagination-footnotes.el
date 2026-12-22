;;; test-pagination-footnotes.el --- Tests for pagination-footnotes  -*- lexical-binding: t; -*-

;;; Commentary:
;; Run with:
;;   emacs --batch -L /path/to/org-sty.el -l ert \
;;         -l test/test-pagination-footnotes.el -f ert-run-tests-batch-and-exit
;;
;; Same fakes as test-pagination-heights.el: every row is 14 px and a
;; logical line of at most 20 characters is one row.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'pagination)
(require 'pagination-heights)
(require 'pagination-footnotes)
(require 'org-footnote)

(defun pf-test--row-end (_win pos)
  (let ((eol (save-excursion (goto-char pos) (line-end-position))))
    (if (<= (- eol pos) 20) (min (point-max) (1+ eol)) (+ pos 20))))

(defmacro pf-test-with-doc (lines &rest body)
  "Run BODY in a temp buffer holding LINES, one per line; `win' is selected."
  (declare (indent 1))
  `(with-temp-buffer
     (dolist (l ,lines) (insert l "\n"))
     (let ((win (selected-window))
           (org-footnote-section "Footnotes")
           (pagination-heights-face-ad-function (lambda (_f _w) (cons 10 4)))
           (pagination-heights-row-end-function #'pf-test--row-end)
           (pagination-heights-log nil)
           (pagination-heights-debug nil)
           (pagination-footnotes-separator-px 8)
           (pagination-footnotes-blank-px 0))
       (setq pagination-heights--face-cache nil pagination-heights--sigs nil
             pagination-heights--stats nil pagination-footnotes--index nil
             pagination-footnotes--memo nil)
       (pagination-heights-enable)
       ,@body)))

(defun pf-test--pos (n)
  "Start of the line N (0-based) of the buffer."
  (save-excursion (goto-char (point-min)) (forward-line n) (point)))

(defun pf-test--body ()
  "Ten body lines; lines 2 and 6 hold the first references of notes 1 and 2."
  (cl-loop for i below 10
           collect (cond ((= i 2) "body 2[fn:1]")
                         ((= i 6) "body 6[fn:2]")
                         ((= i 8) "body 8[fn:1]")
                         (t (format "body %d" i)))))

(defun pf-test--doc ()
  (append (pf-test--body)
          '("* Footnotes" "[fn:1] note one" "" "[fn:2] note two")))

(defun pf-test--starts (win bound)
  (save-restriction
    (widen)
    (car (pagination-heights-estimate-starts win 1 bound))))

(ert-deftest pf/no-section-no-change ()
  (pf-test-with-doc (pf-test--body)
    (let ((plain (pf-test--starts win 50)))
      (pagination-footnotes-enable)
      (should-not (pagination-footnotes-active-p))
      (should (equal plain (pf-test--starts win 50))))))

(ert-deftest pf/body-end-is-the-section-start ()
  (pf-test-with-doc (pf-test--doc)
    (should (= (pagination-footnotes-body-end) (pf-test--pos 10)))))

(ert-deftest pf/section-must-be-last-heading ()
  (pf-test-with-doc (append (pf-test--doc) '("* After" "text"))
    (should-not (pagination-footnotes-body-end))))

(ert-deftest pf/notes-first-reference-only ()
  (pf-test-with-doc (pf-test--doc)
    (should (equal (pagination-footnotes-notes 1 (pf-test--pos 10)) '(0 1)))
    ;; The second reference of note 1 (line 8) costs nothing.
    (should-not (pagination-footnotes-notes (pf-test--pos 7) (pf-test--pos 10)))
    (should (equal (pagination-footnotes-notes (pf-test--pos 6) (pf-test--pos 7))
                   '(1)))))

(ert-deftest pf/inline-and-bol-forms-are-not-references ()
  (pf-test-with-doc (append '("a[fn::inline] b[fn:x:inline]" "[fn:1] at bol")
                            '("* Footnotes" "[fn:1] note"))
    (should-not (pagination-footnotes-notes 1 (pf-test--pos 2)))))

(ert-deftest pf/zone-is-separator-plus-notes ()
  (pf-test-with-doc (pf-test--doc)
    (let ((win (selected-window)))
      (should (= (pagination-footnotes-zone win 1 (pf-test--pos 2)) 0))
      ;; Note 1 is one row of 14 px; the blank line counts 0.
      (should (= (pagination-footnotes-zone win 1 (pf-test--pos 3)) (+ 8 14)))
      (should (= (pagination-footnotes-zone win 1 (pf-test--pos 10)) (+ 8 14 14))))))

(ert-deftest pf/blank-lines-count-their-px ()
  (pf-test-with-doc (pf-test--doc)
    (let ((pagination-footnotes-blank-px 3))
      (should (= (pagination-footnotes-zone win 1 (pf-test--pos 3)) (+ 8 14 3))))))

(ert-deftest pf/pages-end-before-the-row-whose-notes-do-not-fit ()
  (pf-test-with-doc (pf-test--doc)
    (pagination-footnotes-enable)
    (should (equal (pf-test--starts win 50)
                   (mapcar #'pf-test--pos '(2 4 6 8))))))

(ert-deftest pf/without-the-feature-the-section-is-paginated ()
  (pf-test-with-doc (pf-test--doc)
    (let ((starts (pf-test--starts win 50)))
      (should (> (car (last starts)) (pf-test--pos 10))))))

(ert-deftest pf/page-height-excludes-the-zone ()
  (pf-test-with-doc (pf-test--doc)
    (pagination-footnotes-enable)
    (save-restriction
      (widen)
      (let ((r (pagination-heights--page-end win (pf-test--pos 2) 50)))
        (should (= (nth 0 r) (pf-test--pos 4)))
        (should (= (nth 1 r) 2))
        (should (= (nth 2 r) 28))))))

(ert-deftest pf/last-page-stops-at-the-section ()
  (pf-test-with-doc (pf-test--doc)
    (pagination-footnotes-enable)
    (save-restriction
      (widen)
      (let ((r (pagination-heights--page-end win (pf-test--pos 8) 50)))
        (should-not (nth 0 r))
        (should (= (nth 1 r) 2))))))

(ert-deftest pf/a-row-with-too-many-notes-still-goes-on-an-empty-page ()
  (pf-test-with-doc (pf-test--doc)
    (pagination-footnotes-enable)
    (save-restriction
      (widen)
      (let ((r (pagination-heights--page-end win (pf-test--pos 2) 20)))
        (should (= (nth 1 r) 1))
        (should (= (nth 0 r) (pf-test--pos 3)))))))

(ert-deftest pf/edit-rebuilds-the-index ()
  (pf-test-with-doc (pf-test--doc)
    (should (equal (pagination-footnotes-notes 1 (pf-test--pos 3)) '(0)))
    (goto-char (pf-test--pos 1))
    (insert "x[fn:2]\n")
    (should (equal (pagination-footnotes-notes 1 (pf-test--pos 2)) '(1)))))

(ert-deftest pf/note-at-finds-the-note-holding-a-position ()
  (pf-test-with-doc (pf-test--doc)
    (should-not (pagination-footnotes-note-at (pf-test--pos 3)))
    (should-not (pagination-footnotes-note-at (pf-test--pos 10)))   ; heading
    (should (eq (pagination-footnotes-note-at (pf-test--pos 11)) 0))
    (should (eq (pagination-footnotes-note-at (+ (pf-test--pos 11) 5)) 0))
    (should (eq (pagination-footnotes-note-at (pf-test--pos 12)) 0)) ; blank
    (should (eq (pagination-footnotes-note-at (pf-test--pos 13)) 1))
    (should (eq (pagination-footnotes-note-at (point-max)) 1))))

(ert-deftest pf/ref-position-is-the-first-reference ()
  (pf-test-with-doc (pf-test--doc)
    (should-not (pagination-footnotes-ref-position (pf-test--pos 3)))
    (let ((r1 (pagination-footnotes-ref-position (pf-test--pos 11)))
          (r2 (pagination-footnotes-ref-position (pf-test--pos 13))))
      (should (and (>= r1 (pf-test--pos 2)) (< r1 (pf-test--pos 3))))
      (should (and (>= r2 (pf-test--pos 6)) (< r2 (pf-test--pos 7)))))))

(ert-deftest pf/position-function-maps-a-note-to-its-page ()
  (pf-test-with-doc (pf-test--doc)
    (pagination-footnotes-enable)
    (let* ((starts (pf-test--starts win 50))
           (table (pagination-make (current-buffer))))
      (setf (pagination--t-starts table) (vconcat (list 1) starts))
      (should (eq pagination-position-function #'pagination-footnotes-ref-position))
      ;; Notes 1 and 2 are first referenced on lines 2 and 6.
      (should (= (pagination-page-at table (pf-test--pos 11))
                 (pagination-page-at table (pf-test--pos 2))))
      (should (= (pagination-page-at table (pf-test--pos 13))
                 (pagination-page-at table (pf-test--pos 6))))
      (should (< (pagination-page-at table (pf-test--pos 11))
                 (pagination-page-at table (pf-test--pos 13)))))))

;;;; Notes that continue on the next page

(defun pf-test--long-doc ()
  "Twelve body lines; notes 1..4 of 5, 1, 3 and 1 rows, referenced on lines 1, 3, 5, 7."
  (append
   (cl-loop for i below 12
            collect (pcase i
                      (1 "body 1[fn:1]") (3 "body 3[fn:2]")
                      (5 "body 5[fn:3]") (7 "body 7[fn:4]")
                      (_ (format "body %d" i))))
   (list "* Footnotes"
         (concat "[fn:1] " (make-string 93 ?a))
         "[fn:2] two"
         (concat "[fn:3] " (make-string 53 ?b))
         "[fn:4] four")))

(defun pf-test--pages (win bound)
  "Fit every page in order; return a list of (START END HEIGHT SPEC)."
  (save-restriction
    (widen)
    (let ((start (point-min)) out (go t))
      (while go
        (pcase-let ((`(,next ,_rows ,h) (pagination-heights--page-end win start bound)))
          (let ((end (or next (pagination-footnotes-body-end))))
            (push (list start end h) out)
            (if next (setq start next) (setq go nil)))))
      (setq out (nreverse out))
      (mapcar (lambda (p)
                (append p (list (pagination-footnotes-spec win (nth 0 p) (nth 1 p)))))
              out))))

(defun pf-test--shown (win spec)
  "List of (J R) rows a SPEC (WSTART ZONE) shows."
  (when (and spec (integerp (car spec)))
    (let* ((j (pagination-footnotes-note-at (car spec)))
           (starts (car (pagination-footnotes--note-rows win j)))
           (r (cl-position (car spec) starts))
           (n (/ (- (cadr spec) pagination-footnotes-separator-px) 14))
           out)
      (dotimes (_ n)
        (while (>= r (length starts))
          (setq j (1+ j) r 0
                starts (car (pagination-footnotes--note-rows win j))))
        (push (list j r) out)
        (setq r (1+ r)))
      (nreverse out))))

(ert-deftest pf/long-note-continues-on-the-next-page ()
  (pf-test-with-doc (pf-test--long-doc)
    (pagination-footnotes-enable)
    (let* ((pagination-footnotes-split t)
           (pages (pf-test--pages win 100))
           (shown (cl-mapcan (lambda (p) (pf-test--shown win (nth 3 p))) pages))
           (all (cl-loop for j below 4
                         append (cl-loop for r below
                                         (length (nth 1 (pagination-footnotes--note-rows win j)))
                                         collect (list j r)))))
      (should (> (length pages) 1))
      ;; Every row of every note is shown once, in order.
      (should (equal shown all))
      ;; Rows and zone fit every page.
      (dolist (p pages)
        (let ((spec (nth 3 p)))
          (should (<= (+ (nth 2 p) (if (integerp (car spec)) (cadr spec) 0)) 100)))))))

(ert-deftest pf/a-cut-note-leaves-its-rest-as-the-carry ()
  (pf-test-with-doc (pf-test--long-doc)
    (pagination-footnotes-enable)
    (let* ((pagination-footnotes-split t)
           (pages (pf-test--pages win 100)))
      ;; Some page passes a cursor on: the page after it starts with that row.
      (should (cl-some (lambda (p) (pagination-footnotes--page-in (nth 0 p)))
                       (cdr pages)))
      (let* ((p (cl-find-if (lambda (p) (pagination-footnotes--page-in (nth 0 p)))
                            (cdr pages)))
             (in (pagination-footnotes--page-in (nth 0 p))))
        (should (> (cdr in) 0))
        (should (= (car (nth 3 p)) (pagination-footnotes--cursor-start win in)))))))

(ert-deftest pf/a-note-stays-whole-in-the-zone ()
  (pf-test-with-doc (pf-test--long-doc)
    (pagination-footnotes-enable)
    (dolist (split '(nil t))
      (let ((pagination-footnotes-split split))
        ;; Note 1 (5 rows) is referenced in line 1: the zone holds all of it.
        (should (= (pagination-footnotes-zone win 1 (pf-test--pos 2))
                   (+ 8 (* 14 5))))))))

(ert-deftest pf/a-page-keeps-its-minimum-of-body-rows ()
  (pf-test-with-doc (pf-test--long-doc)
    (pagination-footnotes-enable)
    (let ((pagination-footnotes-split t))
      (dolist (minb '(2 3))
        (let* ((pagination-footnotes-min-body-rows minb)
               (pages (pf-test--pages win 100)))
          (should (> (length pages) 1))
          ;; Every page but the last has at least MINB rows of text, and
          ;; rows and zone still fit the page.
          (dolist (p (butlast pages))
            (should (>= (nth 2 p) (* 14 minb)))
            (let ((spec (nth 3 p)))
              (should (<= (+ (nth 2 p) (if (integerp (car spec)) (cadr spec) 0))
                          100)))))))))

(ert-deftest pf/spec-says-where-the-text-of-the-zone-ends ()
  (pf-test-with-doc (pf-test--long-doc)
    (pagination-footnotes-enable)
    ;; Note 1 (5 rows) is referenced in line 1: the zone ends where note 2
    ;; (the next definition) starts; the last note's zone ends at the end.
    (let ((spec (pagination-footnotes-spec win (pf-test--pos 0) (pf-test--pos 2))))
      (should (= (nth 2 spec) (pagination-footnotes-note-start 1))))
    (let ((spec (pagination-footnotes-spec win (pf-test--pos 6) (pf-test--pos 8))))
      (should (= (nth 2 spec) (point-max))))
    ;; A cut zone ends at the start of the first row it does not show.
    (let* ((pagination-footnotes-split t)
           (pages (pf-test--pages win 100))
           (p (cl-find-if (lambda (p) (consp (pagination-footnotes--page-out (nth 0 p))))
                          pages)))
      (should p)
      (should (= (nth 2 (nth 3 p))
                 (pagination-footnotes--cursor-start
                  win (pagination-footnotes--page-out (nth 0 p))))))))

(ert-deftest pf/min-body-rows-is-ignored-without-split ()
  (pf-test-with-doc (pf-test--long-doc)
    (pagination-footnotes-enable)
    (let ((pagination-footnotes-min-body-rows 5))
      (should (= (pagination-footnotes--min-body-rows) 0))
      (should (= (pagination-footnotes-zone win 1 (pf-test--pos 2))
                 (+ 8 (* 14 5)))))))

(ert-deftest pf/several-notes-are-pushed-out-together ()
  (pf-test-with-doc (pf-test--long-doc)
    (pagination-footnotes-enable)
    (let* ((pagination-footnotes-split t)
           (pagination-footnotes-min-body-rows 3)
           (pages (pf-test--pages win 60)))
      ;; Whatever the page size, every page shows consecutive rows: a page
      ;; never skips a note, and the carry passes on the rest.
      (let ((shown (cl-mapcan (lambda (p) (pf-test--shown win (nth 3 p))) pages))
            (all (cl-loop for j below 4
                          append (cl-loop for r below
                                          (length (nth 1 (pagination-footnotes--note-rows win j)))
                                          collect (list j r)))))
        (should (equal shown all))))))

(ert-deftest pf/a-position-in-a-cut-note-maps-to-the-page-that-shows-its-row ()
  (pf-test-with-doc (pf-test--long-doc)
    (pagination-footnotes-enable)
    (let* ((pagination-footnotes-split t)
           (pages (pf-test--pages win 100))
           (table (pagination-make (current-buffer))))
      (setf (pagination--t-starts table) (vconcat (mapcar #'car pages))
            (pagination--t-heights table) (vconcat (mapcar (lambda (p) (nth 2 p)) pages)))
      (setq pagination--table table)
      (let* ((k (cl-position-if
                 (lambda (p) (consp (pagination-footnotes--page-out (nth 0 p))))
                 pages))
             (out (pagination-footnotes--page-out (nth 0 (nth k pages))))
             (cut (pagination-footnotes--cursor-start win out))
             (first (pagination-footnotes--cursor-start win (cons (car out) 0))))
        (should k)
        ;; The row where the note is cut is on the next page; the rows
        ;; before it, with the reference, on this one.
        (should (= (pagination-footnotes-ref-position (1+ cut))
                   (nth 0 (nth (1+ k) pages))))
        (should (= (pagination-footnotes-ref-position first)
                   (nth 0 (nth k pages))))
        (should (= (pagination-page-at table (1+ cut)) (1+ k)))
        (should (= (pagination-page-at table first) k))))))

(ert-deftest pf/no-note-is-cut-by-default ()
  (pf-test-with-doc (pf-test--long-doc)
    (pagination-footnotes-enable)
    (should (null pagination-footnotes-split))
    (let ((pages (pf-test--pages win 100)))
      (dolist (p pages)
        (should-not (pagination-footnotes--page-in (nth 0 p))))
      ;; The zone of a page needs every row of its last note.
      (should (= (pagination-footnotes-zone win 1 (pf-test--pos 2)) (+ 8 (* 14 5)))))))

(ert-deftest pf/the-last-page-takes_every_row ()
  (pf-test-with-doc (pf-test--long-doc)
    (pagination-footnotes-enable)
    (let ((pagination-footnotes-split t))
    ;; At the end of the body no page follows: all of the notes are needed.
    (should (= (pagination-footnotes-zone win 1 (pagination-footnotes-body-end))
               (+ 8 (* 14 (+ 5 1 3 1))))))))

(provide 'test-pagination-footnotes)
;;; test-pagination-footnotes.el ends here
