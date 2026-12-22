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

(provide 'test-pagination-footnotes)
;;; test-pagination-footnotes.el ends here
