;;; height-estimate-probe.el --- feasibility probe: pages from row heights  -*- lexical-binding: t; -*-

;; Throw-away probe, not part of any package.  Question it answers: if we
;; know where a page starts, can we predict where it ends from the row
;; start chain (face-extra line records, else `vertical-motion') and
;; per-row heights from a model, without fitting the page in a window?
;;
;; Needs `row-height-check.el' (row features and the model) and the
;; recycler view (`rvt-mode', for the measuring window and the page
;; budget).  Typical use, live:
;;
;;   (load "test/row-height-check.el") (load "test/height-estimate-probe.el")
;;   M-x hep-check            ; after the recycler has paginated everything
;;
;; The harness calls `hep--run' directly.  The report goes to
;; `hep-report-file'.

;;; Code:

(require 'cl-lib)
(require 'row-height-check nil t)

(defvar hep-report-file "/tmp/hep-report.txt")
(defvar rvt--table)
(defvar rvt--page-px)
(defvar rvt--doc)
(defvar rvt--advancing)
(declare-function rvt--mf-window "recycler-test")
(declare-function rhc--all-collect "row-height-check")
(declare-function rhc--features "row-height-check")
(declare-function rhc--model "row-height-check")
(declare-function rhc--asc-frac "row-height-check")
(declare-function rhc--face-key "row-height-check")
(declare-function face-extra--intact-line-end "face-extra")

(defvar hep--stats nil
  "Plist of counters for the current run: :record, :layout, :bad-record.")

(defun hep--bump (k)
  (setq hep--stats (plist-put hep--stats k (1+ (or (plist-get hep--stats k) 0)))))

(defvar hep-validate-records t
  "Non-nil: also lay each row out with `vertical-motion' to check a record.")

(defun hep--row-end (win s)
  "End of the visual row starting at S in WIN, from a record or a layout."
  (let ((rec (face-extra--intact-line-end s)))
    (cond
     ((and rec (not hep-validate-records))
      (hep--bump :record) rec)
     (t
      (let ((true (save-excursion (goto-char s) (vertical-motion 1 win) (point))))
        (cond (rec (hep--bump :record)
                   (unless (= rec true) (hep--bump :bad-record)))
              (t (hep--bump :layout)))
        (if rec rec true))))))

(defun hep--row-end-fast (win s)
  "Like `hep--row-end', but never validates a record (the timed path)."
  (let* ((t0 (float-time))
         (rec (face-extra--intact-line-end s))
         (t1 (float-time)))
    (setq hep--stats (plist-put hep--stats :t-rec (+ (or (plist-get hep--stats :t-rec) 0) (- t1 t0))))
    (if rec
        (progn (hep--bump :record) rec)
      (hep--bump :layout)
      (prog1 (save-excursion (goto-char s) (vertical-motion 1 win) (point))
        (setq hep--stats (plist-put hep--stats :t-vm (+ (or (plist-get hep--stats :t-vm) 0)
                                                        (- (float-time) t1))))))))

(defun hep--sig (f)
  "Signature of the features F of a row: what decides its height."
  (list (if (plist-get f :blank) 0 (plist-get f :sp))
        (and (plist-get f :blank) t)
        (plist-get f :asc) (plist-get f :desc)
        (plist-get f :special)))

(defun hep--estimate (win start bound cache &optional fast)
  "Estimate the page starting at START.  Return (NEXT-START N ACC ROWS).
Rows are taken from the row chain; each costs its seed height, or the
CACHE's value for its signature (a hash table, or nil).  ROWS is the list of
(START END H SIG) for the rows that fit."
  (let ((s start) (acc 0) (n 0) rows (go t) (fa (rhc--asc-frac win)))
    (while (and go (< s (point-max)))
      (let* ((t0 (float-time))
             (e (if fast (hep--row-end-fast win s) (hep--row-end win s)))
             (t1 (float-time))
             (f (rhc--features win s e))
             (t2 (float-time))
             (seed (plist-get (rhc--model f fa) :h1))
             (_ (setq hep--stats
                      (plist-put (plist-put hep--stats :t-end
                                            (+ (or (plist-get hep--stats :t-end) 0) (- t1 t0)))
                                 :t-feat (+ (or (plist-get hep--stats :t-feat) 0) (- t2 t1)))))
             (sig (hep--sig f))
             (h (or (and cache (gethash sig cache)) seed)))
        (if (or (<= e s) (> (+ acc h) bound))
            (setq go nil)
          (setq acc (+ acc h) n (1+ n) s e)
          (push (list s e h sig) rows))))
    (list s n acc (nreverse rows))))

(defun hep--rows-between (win a b)
  "Number of visual rows from A to B in WIN (A <= B), by layout."
  (let ((n 0))
    (save-excursion
      (goto-char a)
      (while (and (< (point) b) (> (vertical-motion 1 win) 0) (< n 200))
        (cl-incf n)))
    n))

(defun hep--learn (pages pred)
  "A signature cache from the measured rows of the PAGES that satisfy PRED.
A signature seen with two heights keeps the larger and counts as ambiguous."
  (let ((cache (make-hash-table :test #'equal))
        (amb (make-hash-table :test #'equal)))
    (dolist (p pages)
      (when (and (plist-get p :rows) (funcall pred p))
        (let ((n (face-extra-rows-count (plist-get p :rows))))
          (cl-loop for r in (plist-get p :list) for k below n
                   do (let ((sig (hep--sig r)) (h (plist-get r :h)))
                        (when h
                          (let* ((al (gethash sig cache))
                                 (c (assq h al)))
                            (if c (cl-incf (cdr c))
                              (puthash sig (cons (cons h 1) al) cache))
                            (when (cdr (gethash sig cache))
                              (puthash sig t amb)))
                          ;; examples per (signature . height)
                          (let* ((key (cons sig h)) (cur (gethash key hep--examples)))
                            (puthash key
                                     (cons (1+ (or (car cur) 0))
                                           (if (< (length (cdr cur)) 3)
                                               (cons (list (plist-get p :page) (plist-get r :start)
                                                           (plist-get r :cont)
                                                           (plist-get r :text))
                                                     (cdr cur))
                                             (cdr cur)))
                                     hep--examples))))))))
    ;; each signature takes its most frequent height (`hep-learn-policy' mode)
    ;; or its largest one (max)
    (maphash (lambda (k al)
               (puthash k (if (eq hep-learn-policy 'max)
                              (apply #'max (mapcar #'car al))
                            (car (car (sort (copy-sequence al)
                                            (lambda (a b) (> (cdr a) (cdr b)))))))
                        cache))
             (let ((c2 (copy-hash-table cache))) c2))
    (cons cache amb)))

(defvar hep-learn-policy 'mode "`mode' or `max': which measured height an ambiguous signature takes.")

(defvar hep--examples (make-hash-table :test #'equal)
  "(SIG . H) -> (COUNT . EXAMPLES), filled by `hep--learn'.")

(defun hep--ambiguity-report (amb)
  "Text listing each ambiguous signature of AMB with its heights and examples."
  (let (out)
    (maphash
     (lambda (sig _)
       (let (hs)
         (maphash (lambda (k v) (when (equal (car k) sig) (push (cons (cdr k) v) hs)))
                  hep--examples)
         (push (format "  sig %S\n%s" sig
                       (mapconcat
                        (lambda (e)
                          (format "    h=%d x%d  e.g. %S" (car e) (cadr e) (cddr e)))
                        (sort hs (lambda (a b) (< (car a) (car b)))) "\n"))
               out)))
     amb)
    (mapconcat #'identity (nreverse out) "\n")))

(defun hep--run-1 (win pages bound label learn-fn)
  "Estimate every page of PAGES; return a plist of results.
LEARN-FN is called with a page and returns the cache to use (or nil)."
  (let ((exact 0) (off1 0) (offn 0) (high 0) (low 0) (total 0)
        (clip 0) misses (t0 (float-time)))
    (setq hep--stats nil)
    (dolist (p pages)
      (when (and (plist-get p :rows) (plist-get p :next))
        (let* ((est (hep--estimate win (plist-get p :start) bound
                                   (funcall learn-fn p) t))
               (next (plist-get p :next)) (got (car est)))
          (cl-incf total)
          (cond
           ((= got next) (cl-incf exact))
           (t
            (let* ((lo (min got next)) (hi (max got next))
                   (d (hep--rows-between win lo hi)))
              (if (> got next) (cl-incf high) (cl-incf low))
              (if (<= d 1) (cl-incf off1) (cl-incf offn))
              (push (list (plist-get p :page) (plist-get p :start) got next d
                          (if (> got next) 'too-many 'too-few))
                    misses)))))))
    (list :label label :total total :exact exact :off1 off1 :offn offn
          :too-many high :too-few low :clip clip
          :secs (- (float-time) t0) :stats hep--stats
          :misses (nreverse misses))))

(defun hep--explain-miss (win p learn-fn)
  "Why page P missed: the first row where the model and the table disagree.
Returns a string with the rows around the divergence, measured against the
estimated height."
  (let* ((est (hep--estimate win (plist-get p :start) (hep--bound win)
                             (funcall learn-fn p) t))
         (n (face-extra-rows-count (plist-get p :rows)))
         (rl (cl-subseq (plist-get p :list) 0 (min n (length (plist-get p :list)))))
         (sum-est 0) (sum-meas 0) (worst nil))
    (cl-loop for r in rl for e in (nth 3 est)
             do (let ((d (- (nth 2 e) (plist-get r :h))))
                  (cl-incf sum-est (nth 2 e)) (cl-incf sum-meas (plist-get r :h))
                  (when (and (/= d 0) (or (null worst) (> (abs d) (abs (car worst)))))
                    (setq worst (list d (plist-get r :start) (plist-get r :h)
                                      (nth 2 e) (plist-get r :special)
                                      (rhc--face-key (plist-get r :face))
                                      (plist-get r :text))))))
    (format "est rows %d (sum %d) / table rows %d (sum measured %d); worst row %S"
            (nth 1 est) (nth 2 est) n sum-meas worst)))

(defun hep--bound (win)
  (if (and (boundp 'rvt--page-px) (integerp rvt--page-px)) rvt--page-px
    (window-body-height win t)))

(defun hep--fmt (r)
  (format "%-34s pages %d: exact %d (%.1f%%), within 1 row %d, further %d (too many rows %d, too few %d); %.2f s; row sources %S"
          (plist-get r :label) (plist-get r :total) (plist-get r :exact)
          (* 100.0 (/ (plist-get r :exact) (max 1.0 (plist-get r :total))))
          (plist-get r :off1) (plist-get r :offn)
          (plist-get r :too-many) (plist-get r :too-few)
          (plist-get r :secs) (plist-get r :stats)))

(defun hep--run (buf)
  "Run the probe on BUF (the recycler's document buffer); write the report."
  (condition-case err
      (with-current-buffer buf
        (let* ((rvt--advancing t)
               (win (rvt--mf-window))
               (bound (hep--bound win))
               (pages (rhc--all-collect buf win))
               (out nil))
          (cl-flet ((say (fmt &rest a) (push (apply #'format fmt a) out)))
            (say "height-estimate-probe: %d pages in the table, B = %d px"
                 (length pages) bound)
            (with-current-buffer buf
              (save-restriction
                (widen)
                ;; 1: seed model only
                (let ((r (hep--run-1 win pages bound "seed model, records+layout"
                                     (lambda (_p) nil))))
                  (say "%s" (hep--fmt r))
                  (dolist (m (cl-subseq (plist-get r :misses) 0
                                        (min 12 (length (plist-get r :misses)))))
                    (let ((p (cl-find (car m) pages :key (lambda (x) (plist-get x :page)))))
                      (say "  miss page %d start %d est-next %d table-next %d (%d rows %s)\n      %s"
                           (nth 0 m) (nth 1 m) (nth 2 m) (nth 3 m) (nth 4 m) (nth 5 m)
                           (hep--explain-miss win p (lambda (_p) nil))))))
                ;; 2: records only for rows (validate nothing) vs layout only
                (let ((hep-validate-records nil))
                  (let* ((r (hep--run-1 win pages bound "seed model, timed (no checks)"
                                        (lambda (_p) nil))))
                    (say "%s" (hep--fmt r))))
                (let ((orig (symbol-function 'face-extra--intact-line-end)))
                  (unwind-protect
                      (progn
                        (fset 'face-extra--intact-line-end (lambda (_l) nil))
                        (let ((r (hep--run-1 win pages bound "seed model, layout only (timed)"
                                             (lambda (_p) nil))))
                          (say "%s" (hep--fmt r))))
                    (fset 'face-extra--intact-line-end orig)))
                ;; 3: learned signatures, two folds
                (dolist (hep-learn-policy '(mode max))
                 (let* ((even (hep--learn pages (lambda (p) (cl-evenp (plist-get p :page)))))
                       (odd (hep--learn pages (lambda (p) (cl-oddp (plist-get p :page)))))
                       (fn (lambda (p) (if (cl-evenp (plist-get p :page))
                                           (car odd) (car even))))
                       (r (hep--run-1 win pages bound (format "other half, policy %s" hep-learn-policy) fn)))
                  (say "%s" (hep--fmt r))
                  (say "signatures learned: even half %d (ambiguous %d), odd half %d (ambiguous %d)"
                       (hash-table-count (car even)) (hash-table-count (cdr even))
                       (hash-table-count (car odd)) (hash-table-count (cdr odd)))
                  (dolist (m (cl-subseq (plist-get r :misses) 0
                                        (min 12 (length (plist-get r :misses)))))
                    (let ((p (cl-find (car m) pages :key (lambda (x) (plist-get x :page)))))
                      (say "  miss page %d start %d est-next %d table-next %d (%d rows %s)\n      %s"
                           (nth 0 m) (nth 1 m) (nth 2 m) (nth 3 m) (nth 4 m) (nth 5 m)
                           (hep--explain-miss win p fn))))))
                ;; 4: learned from everything (upper bound)
                (clrhash hep--examples)
                (let* ((all (hep--learn pages (lambda (_p) t)))
                       (r (hep--run-1 win pages bound "learned from all pages (ceiling)"
                                      (lambda (_p) (car all)))))
                  (say "%s" (hep--fmt r))
                  (say "signatures %d, ambiguous %d:\n%s"
                       (hash-table-count (car all)) (hash-table-count (cdr all))
                       (hep--ambiguity-report (cdr all)))))
              (rhc--all-write-rows pages)))
          (with-temp-file hep-report-file
            (insert (mapconcat #'identity (nreverse out) "\n") "\n"))
          (message "hep: report in %s" hep-report-file)))
    (error (with-temp-file hep-report-file (insert (format "hep failed: %S\n" err)))
           (message "hep failed: %S" err))))

;;;###autoload
(defun hep-check ()
  "Run the probe on the recycler's document and write `hep-report-file'.
Needs `rvt-mode' and a finished pagination.  Runs at the next idle moment."
  (interactive)
  (unless (bound-and-true-p rvt-mode) (user-error "hep-check needs rvt-mode"))
  (run-with-idle-timer 0 nil #'hep--run (or (bound-and-true-p rvt--doc) (current-buffer))))

(provide 'height-estimate-probe)
;;; height-estimate-probe.el ends here
