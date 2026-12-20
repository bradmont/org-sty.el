;;; row-height-check.el --- row and page heights: text properties vs measured  -*- lexical-binding: t -*-

;; Throw-away probe, not part of any package.  Load it, then in the Org
;; buffer (with or without `rvt-mode') run  M-x rhc-check.  It waits for the
;; next idle moment (the glyph matrix is only readable after a completed
;; redisplay, outside a command), reads every window showing the buffer, and
;; writes a report to /tmp/rhc-report.txt and the buffer *rhc*.
;;
;; Check 1 (rows): for each whole row of each window, the measured height
;; (`window-lines-pixel-dimensions', through `face-extra--observe-read-window')
;; against two predictions from the text:
;;   H1 = max (SP, A + D)          the pass-4 note's model: SP is the pixel
;;                                  height in the row's line-prefix (first row
;;                                  of a logical line) or wrap-prefix
;;                                  (continuation row); A and D are the largest
;;                                  font ascent and descent of the row's text.
;;   H2 = max (SP*F, A) + max (SP*(1-F), D), F the ascent fraction of the
;;                                  default face's font: a guess for how the
;;                                  display engine combines a spacer's ascent
;;                                  and descent with the text's.
;; Rows with something the model does not cover (display strings, images,
;; overlay strings, `line-height') are listed apart as "special".
;;
;; Check 2 (pages): per window, the measured total height of its whole rows
;; against the text area height B, the slack B - H, the height of the row
;; that did not fit (the first row of the next page), and whether the greedy
;; fit of the predicted heights (rows added while their sum stays <= B)
;; reproduces the page's row count.  Then the range of H and of the slack.

;;; Code:

(require 'cl-lib)
(require 'face-extra)

(defvar rhc-extra-rows 3
  "Rows laid out past the end of each window, to see what did not fit.")

(defvar rhc-report-file "/tmp/rhc-report.txt")

;;;; Features of a row

(defun rhc--spec-px (spec)
  "Pixel height of a (space ... :height (PX)) display SPEC, or nil."
  (when (and (consp spec) (eq (car spec) 'space))
    (let ((h (plist-get (cdr spec) :height)))
      (cond ((and (consp h) (integerp (car h))) (car h))
            (t nil)))))

(defun rhc--prefix-px (v)
  "Pixel height of a `line-prefix' / `wrap-prefix' value V (0 if none)."
  (cond
   ((null v) 0)
   ((stringp v)
    (let ((m 0) (i 0) (n (length v)))
      (while (< i n)
        (let ((j (next-single-property-change i 'display v n))
              (h (rhc--spec-px (get-text-property i 'display v))))
          (when h (setq m (max m h)))
          (setq i j)))
      m))
   (t (or (rhc--spec-px v) 0))))

(defun rhc--plain-space-p (disp)
  "Non-nil if DISP is a (space ...) spec with no :height (a width-only stamp)."
  (and (consp disp) (eq (car disp) 'space)
       (not (plist-member (cdr disp) :height))))

(defvar rhc-model-strings t
  "Non-nil: the model counts the fonts of overlay strings and `display'
strings, and `(raise N)' displays (the row's ascent is the largest ascent,
its descent the largest descent, over all of them).  Nil: those rows are
only tagged special, as in the first version of this probe.")

(defun rhc--face-ad (face win)
  "Return (ASCENT . DESCENT) of the font of FACE (a symbol or list) in WIN, or nil."
  ;; `face-font' ignores the buffer's face remaps (a measured 22 against 24
  ;; for `org-level-2', whose :height 2.2 is a remap); `font-at' on a
  ;; string goes through the display engine's face merge, which uses the
  ;; current buffer's remaps.
  (let* ((s (propertize "a" 'face face))
         (font (ignore-errors (font-at 0 win s)))
         (fi (and font (font-info font))))
    (and (vectorp fi) (aref fi 8) (aref fi 9)
         (cons (aref fi 8) (aref fi 9)))))

(defun rhc-explain-line ()
  "Show in *rhc-explain* what makes up the logical line at point.
For every run of the line: the text, its `face' and `display', the
font's ascent and descent as `font-at' reports them, and the overlay
strings that start or end on the line.  Run it in the document buffer
(with `rvt-mode' on) with point on a row the check marked as measured
/= H1."
  (interactive)
  (let* ((buf (current-buffer))
         (win (or (cl-find-if #'window-live-p
                              (get-buffer-window-list buf nil t))
                  (selected-window)))
         (s (line-beginning-position)) (e (line-end-position))
         (out nil))
    (push (format "line %d..%d, window %S, line-prefix %S, wrap-prefix %S"
                  s e win (get-text-property s 'line-prefix)
                  (get-text-property s 'wrap-prefix))
          out)
    (let ((pos s))
      (while (< pos (min (point-max) (1+ e)))
        (let* ((next (min (1+ e) (next-char-property-change pos (1+ e))))
               (disp (get-char-property pos 'display))
               (font (font-at pos win))
               (fi (and font (font-info font))))
          (push (format "  %d-%d %S  face %S  display %S  invisible %S  A/D %S/%S"
                        pos next (buffer-substring-no-properties pos next)
                        (get-text-property pos 'face) disp
                        (invisible-p pos)
                        (and (vectorp fi) (aref fi 8)) (and (vectorp fi) (aref fi 9)))
                out)
          (when (stringp disp)
            (push (format "      display string %S -> A.D %S" disp
                          (rhc--string-ad disp win (get-text-property pos 'face)))
                  out))
          (setq pos (max next (1+ pos))))))
    (dolist (o (overlays-in s (1+ e)))
      (dolist (k '(before-string after-string display invisible))
        (when (overlay-get o k)
          (push (format "  overlay %d-%d %S %S -> A.D %S" (overlay-start o)
                        (overlay-end o) k (overlay-get o k)
                        (and (stringp (overlay-get o k))
                             (rhc--string-ad (overlay-get o k) win
                                             (get-text-property s 'face))))
                out))))
    (with-current-buffer (get-buffer-create "*rhc-explain*")
      (erase-buffer)
      (insert (mapconcat #'identity (nreverse out) "\n") "\n")
      (goto-char (point-min)))
    (display-buffer "*rhc-explain*")))

(defun rhc--string-ad (str win base-face)
  "Return (A . D), the largest ascent and descent of the runs of STR in WIN.
A run without a `face' property uses BASE-FACE.  A run displayed as the
empty string counts for nothing."
  (let ((i 0) (n (length str)) (a 0) (d 0))
    (while (< i n)
      (let* ((j (next-property-change i str n))
             (disp (get-text-property i 'display str))
             (face (or (get-text-property i 'face str) base-face))
             (ad (and (not (equal disp "")) (rhc--face-ad face win))))
        (when ad (setq a (max a (car ad)) d (max d (cdr ad))))
        (setq i j)))
    (cons a d)))

(defun rhc--features (win s e)
  "Features of the row S..E of WIN (the current buffer is WIN's)."
  (let* ((cont (and (> s (point-min)) (not (eq (char-before s) ?\n))))
         (lp (rhc--prefix-px (get-text-property s 'line-prefix)))
         (wp (rhc--prefix-px (get-text-property s 'wrap-prefix)))
         (limit (min (point-max) (max e (1+ s))))
         (pos s) (a 0) (d 0) (special nil))
    (while (< pos limit)
      (let ((next (min limit (next-char-property-change pos limit)))
            (disp (get-char-property pos 'display)))
        (cond
         ((invisible-p pos) nil)
         ((and disp (not (rhc--plain-space-p disp)))
          (cl-pushnew 'display special)
          (when rhc-model-strings
            (let ((base (get-text-property pos 'face)))
              (cond
               ((stringp disp)
                (let ((ad (rhc--string-ad disp win base)))
                  (setq a (max a (car ad)) d (max d (cdr ad)))))
               ((and (consp disp) (eq (car disp) 'raise)
                     (numberp (cadr disp)))
                ;; The glyph's own font, moved up by N times its height:
                ;; its ascent grows and its descent shrinks by that much.
                (let ((ad (rhc--face-ad base win)))
                  (when ad
                    (let ((r (round (* (cadr disp) (+ (car ad) (cdr ad))))))
                      (setq a (max a (+ (car ad) r))
                            d (max d (- (cdr ad) r)))))))))))
         (t (let* ((font (font-at pos win))
                   (fi (and font (font-info font))))
              (when (vectorp fi)
                (setq a (max a (or (aref fi 8) 0))
                      d (max d (or (aref fi 9) 0)))))))
        (setq pos (max next (1+ pos)))))
    (dolist (o (overlays-in s limit))
      (let ((bs (overlay-get o 'before-string))
            (as (overlay-get o 'after-string)))
        (when (or bs as) (cl-pushnew 'overlay-string special))
        (when rhc-model-strings
          (let ((base (get-text-property s 'face)))
            (when (and (stringp bs) (>= (overlay-start o) s)
                       (< (overlay-start o) limit))
              (let ((ad (rhc--string-ad bs win base)))
                (setq a (max a (car ad)) d (max d (cdr ad)))))
            (when (and (stringp as) (> (overlay-end o) s)
                       (<= (overlay-end o) limit))
              (let ((ad (rhc--string-ad as win base)))
                (setq a (max a (car ad)) d (max d (cdr ad)))))))))
    (when (get-text-property s 'line-height) (cl-pushnew 'line-height special))
    (list :cont cont :lp lp :wp wp :sp (if cont wp lp)
          ;; A row holding only a newline (a blank line).  Measured in the
          ;; harness: it ignores the prefix spacer (19 px with a 26 px
          ;; spacer on it), so the models take SP as 0 for it.
          :blank (and (< s (point-max)) (eq (char-after s) ?\n))
          :asc a :desc d
          :ls (or (get-text-property s 'line-spacing)
                  (buffer-local-value 'line-spacing (current-buffer)))
          :special special
          :face (get-text-property s 'face))))

(defun rhc--asc-frac (win)
  "Ascent fraction of the default face's font in WIN's buffer (a guess)."
  (let* ((font (ignore-errors (face-font 'default (window-frame win))))
         (fi (and font (font-info font))))
    (if (and (vectorp fi) (aref fi 8) (aref fi 9)
             (> (+ (aref fi 8) (aref fi 9)) 0))
        (/ (float (aref fi 8)) (+ (aref fi 8) (aref fi 9)))
      0.8)))

(defun rhc--model (f fa)
  "Predicted heights for the features F, with ascent fraction FA."
  (let ((sp (if (plist-get f :blank) 0 (plist-get f :sp)))
        (a (plist-get f :asc)) (d (plist-get f :desc)))
    (list :h1 (max sp (+ a d))
          :h2 (+ (round (max (* sp fa) a)) (round (max (* sp (- 1 fa)) d))))))

;;;; Rows of a window

(defun rhc--window-rows (win)
  "Return (ROWS . LIST) for WIN, or nil if its rows cannot be read now.
ROWS is the `face-extra-rows' read; LIST has one plist per row, the whole
rows first (with :h, the measured height), then `rhc-extra-rows' more."
  (let ((rows (face-extra--observe-read-window win)))
    (when rows
      (let* ((buf (window-buffer win))
             (bottoms (face-extra-rows-bottoms rows))
             (n (length bottoms))
             (i 0) (go t) out)
        (with-current-buffer buf
          (save-excursion
            (save-restriction
              (widen)
              (goto-char (window-start win))
              (let ((fa (rhc--asc-frac win)))
                (while (and go (< i (+ n rhc-extra-rows)))
                  (let* ((s (point))
                         (moved (vertical-motion 1 win))
                         (e (point))
                         (f (rhc--features win s e)))
                    (push (append
                           (list :i i :start s :end e
                                 :h (and (< i n)
                                         (- (aref bottoms i)
                                            (if (> i 0) (aref bottoms (1- i)) 0)))
                                 :text (buffer-substring-no-properties
                                        s (min e (+ s 28))))
                           f (rhc--model f fa))
                          out)
                    (setq go (> moved 0))
                    (cl-incf i)))))))
        (cons rows (nreverse out))))))

;;;; Report

(defun rhc--hist (items &optional key)
  "Alist (VALUE . COUNT) of ITEMS (or of KEY applied to them), sorted by value."
  (let ((h (make-hash-table :test #'equal)) l)
    (dolist (x items)
      (cl-incf (gethash (if key (funcall key x) x) h 0)))
    (maphash (lambda (k v) (push (cons k v) l)) h)
    (sort l (lambda (a b) (< (car a) (car b))))))

(defun rhc--fmt-hist (h)
  (mapconcat (lambda (c) (format "%s:%d" (car c) (cdr c))) h " "))

(defun rhc--page-greedy (rowlist key bound)
  "Rows of ROWLIST whose KEY heights fit in BOUND px, greedily; the count."
  (let ((acc 0) (k 0))
    (catch 'done
      (dolist (r rowlist)
        (let ((h (plist-get r key)))
          (if (<= (+ acc h) bound)
              (setq acc (+ acc h) k (1+ k))
            (throw 'done nil)))))
    k))

(defvar rvt--page-px)

(defun rhc--bound (win)
  "Height B the rows of a page must fit in.
`rvt--page-px' when the recycler view is on (its page windows are sized to
their rows, so their own body height says nothing); else WIN's body."
  (if (and (boundp 'rvt--page-px) (integerp rvt--page-px) (bound-and-true-p rvt-mode))
      rvt--page-px
    (window-body-height win t)))

(defvar rvt--table)
(declare-function pagination-page-at "pagination")
(declare-function pagination-valid "pagination")
(declare-function pagination-count "pagination")
(declare-function pagination-start "pagination")

(defun rhc--table-info (start)
  "\"PAGE EXACT TABLE-NEXT\" for the page starting at START, from the page table.
EXACT says whether the page's start is below `pagination-valid' (a fitted
start, not an estimate); TABLE-NEXT is the table's start of the next page."
  (if (and (bound-and-true-p rvt-mode) (boundp 'rvt--table) rvt--table)
      (let* ((pg (pagination-page-at rvt--table start))
             (ex (< pg (pagination-valid rvt--table))))
        (format "%4d %5s %d%s" pg (if ex "yes" "NO")
                (if (< (1+ pg) (pagination-count rvt--table))
                    (pagination-start rvt--table (1+ pg)) -1)
                (if (= (pagination-start rvt--table pg) start) "" " (start differs)")))
    "   -     -"))

(defvar rvt--pool)
(declare-function pagination-complete-p "pagination")

(defun rhc--pool-info (buf)
  "Text: the recycler's page slots and the table around point, for BUF."
  (if (not (and (bound-and-true-p rvt-mode) (boundp 'rvt--table) rvt--table
                (boundp 'rvt--pool) rvt--pool))
      ""
    (with-output-to-string
      (princ (format "table: count %d, valid (fitted starts) %d, complete %S\n"
                     (pagination-count rvt--table) (pagination-valid rvt--table)
                     (pagination-complete-p rvt--table)))
      (let* ((pt (with-current-buffer buf (point)))
             (pg (pagination-page-at rvt--table pt)))
        (princ (format "point %d is on page %d (0-based); table starts of pages %d..%d:"
                       pt pg (max 0 (- pg 2)) (min (1- (pagination-count rvt--table)) (+ pg 3))))
        (cl-loop for i from (max 0 (- pg 2))
                 to (min (1- (pagination-count rvt--table)) (+ pg 3))
                 do (princ (format " %d:%d%s" i (pagination-start rvt--table i)
                                   (if (< i (pagination-valid rvt--table)) "" "~"))))
        (princ "  (~ = estimate)\n"))
      (princ "pool slots (page assigned, frame visible, window-start, table start of that page):\n")
      (dolist (sl rvt--pool)
        (let* ((pg (aref sl 1)) (f (aref sl 0)))
          (when (and (frame-live-p f) (integerp pg))
            (let ((w (frame-root-window f)))
              (princ (format "  page %3s  visible %-3s  window-start %7d  table-start %7d%s\n"
                             pg (if (frame-visible-p f) "yes" "no")
                             (window-start w)
                             (if (< pg (pagination-count rvt--table))
                                 (pagination-start rvt--table pg) -1)
                             (if (and (< pg (pagination-count rvt--table))
                                      (/= (window-start w)
                                          (pagination-start rvt--table pg)))
                                 "  <-- differs" ""))))))))))

(defvar rvt--mf)

(defun rhc--who (win)
  "Which kind of window WIN is: pool (a page slot), mf (measuring frame), other."
  (let ((f (window-frame win)))
    (cond ((and (boundp 'rvt--mf) (eq f rvt--mf)) "mf")
          ((and (boundp 'rvt--pool)
                (cl-find f rvt--pool :key (lambda (sl) (aref sl 0)))) "pool")
          (t "other"))))

(defun rhc--report (buf)
  "Read every window of BUF and return the report text."
  (let* ((wins (cl-remove-duplicates
                (cl-remove-if-not
                 (lambda (w) (frame-visible-p (window-frame w)))
                 (get-buffer-window-list buf nil t))
                :key #'window-start))
         (data nil) (skipped 0) (unread nil))
    (dolist (w (sort (copy-sequence wins)
                     (lambda (a b) (< (window-start a) (window-start b)))))
      (let ((r (rhc--window-rows w)))
        (if r (push (list w (car r) (cdr r)) data)
          (cl-incf skipped)
          (push (list :start (window-start w)
                      :frame-visible (frame-visible-p (window-frame w))
                      :dims-nil (null (window-lines-pixel-dimensions w))
                      :body-px (window-body-height w t))
                unread))))
    (setq data (nreverse data))
    (with-output-to-string
      (princ (format "rhc: %d windows considered, %d read, %d not readable\n"
                     (length wins) (length data) skipped))
      (dolist (u unread) (princ (format "  not readable: %S\n" u)))
      (princ (rhc--pool-info buf))
      (unless data
        (princ "nothing to report: no window could be read (is the buffer displayed, the frame visible, and was a redisplay just completed?)\n"))
      ;; ---- check 1
      (when data
      (let* ((all (cl-loop for d in data
                           append (cl-remove-if-not
                                   (lambda (r) (plist-get r :h)) (nth 2 d))))
             (plain (cl-remove-if (lambda (r) (plist-get r :special)) all))
             (spec (cl-remove-if-not (lambda (r) (plist-get r :special)) all)))
        (princ (format "\n== Check 1: rows.  %d whole rows, %d plain, %d special\n"
                       (length all) (length plain) (length spec)))
        (dolist (m '(:h1 :h2))
          (let ((ex 0) (w1 0) (bad 0))
            (dolist (r plain)
              (let ((diff (abs (- (plist-get r :h) (plist-get r m)))))
                (cond ((= diff 0) (cl-incf ex))
                      ((<= diff 1) (cl-incf w1))
                      (t (cl-incf bad)))))
            (princ (format "model %s on plain rows: exact %d, off by 1 %d, worse %d\n"
                           m ex w1 bad))))
        (princ "\nplain row classes (measured | SP in the prefix | asc+desc = A+D | H1 H2 | line-spacing | kind | count)\n")
        (let ((h (make-hash-table :test #'equal)) l)
          (dolist (r plain)
            (cl-incf (gethash (list (plist-get r :h) (plist-get r :sp)
                                    (plist-get r :asc) (plist-get r :desc)
                                    (plist-get r :h1) (plist-get r :h2)
                                    (plist-get r :ls) (plist-get r :cont) (plist-get r :blank))
                              h 0)))
          (maphash (lambda (k v) (push (cons k v) l)) h)
          (dolist (c (cl-subseq (sort l (lambda (a b) (> (cdr a) (cdr b))))
                                0 (min 25 (length l))))
            (pcase-let ((`(,m ,sp ,a ,d ,h1 ,h2 ,ls ,cont ,blank) (car c)))
              (princ (format "  %3d | SP %3d | %2d+%2d=%3d | %3d %3d | ls %S | %s | %d\n"
                             m sp a d (+ a d) h1 h2 ls
                             (cond (blank "blank") (cont "wrap") (t "line"))
                             (cdr c))))))
        (princ "\nfirst 12 plain rows where H1 is off by more than 1 (start, measured, H1, SP, A+D, text)\n")
        (let ((n 0))
          (dolist (r plain)
            (when (and (< n 12)
                       (> (abs (- (plist-get r :h) (plist-get r :h1))) 1))
              (cl-incf n)
              (princ (format "  %7d  %3d  %3d  SP %3d  %2d+%2d  %S\n"
                             (plist-get r :start) (plist-get r :h)
                             (plist-get r :h1) (plist-get r :sp)
                             (plist-get r :asc) (plist-get r :desc)
                             (plist-get r :text))))))
        (princ "\nspecial rows by reason (count, measured heights seen)\n")
        (let ((h (make-hash-table :test #'equal)) l)
          (dolist (r spec)
            (push (plist-get r :h) (gethash (plist-get r :special) h)))
          (maphash (lambda (k v) (push (cons k v) l)) h)
          (dolist (c l)
            (princ (format "  %S: %d rows, heights %s\n" (car c) (length (cdr c))
                           (rhc--fmt-hist (rhc--hist (cdr c)))))))))
      ;; ---- check 2
      (when data
      (princ "\n== Check 2: pages (one per window)\n")
      (let ((starts (make-hash-table)) hs slacks bad-n1 bad-n2 viol rows-all)
        (dolist (d data) (puthash (window-start (nth 0 d)) d starts))
        (princ "start    n   B    H  slack  next-row  H1sum H2sum  fit(H1) fit(H2)  end-ok  window  page exact table-next\n")
        (dolist (d data)
          (let* ((w (nth 0 d)) (rows (nth 1 d)) (rl (nth 2 d))
                 (n (face-extra-rows-count rows))
                 (b (rhc--bound w))
                 (h (face-extra-rows-height rows))
                 (slack (- b h))
                 (whole (cl-subseq rl 0 (min n (length rl))))
                 (nxt (nth n rl))
                 (nd (gethash (face-extra-rows-end rows) starts))
                 (nh (or (and nd (plist-get (car (nth 2 nd)) :h))
                         (and nxt (plist-get nxt :h1))))
                 (s1 (apply #'+ (mapcar (lambda (r) (plist-get r :h1)) whole)))
                 (s2 (apply #'+ (mapcar (lambda (r) (plist-get r :h2)) whole)))
                 (f1 (rhc--page-greedy rl :h1 b))
                 (f2 (rhc--page-greedy rl :h2 b))
                 (endok (and nxt (= (plist-get nxt :start)
                                    (face-extra-rows-end rows)))))
            ;; Page-level statistics only from page-pool windows: the
            ;; measuring frame's window keeps whatever the last fit left.
            (when (member (rhc--who w) '("pool" "other"))
              (push h hs) (push slack slacks)
              (setq rows-all (append whole rows-all))
              ;; The last page has no row that did not fit.
              (when (< (face-extra-rows-end rows) (point-max))
                (unless (= f1 n) (push (window-start w) bad-n1))
                (unless (= f2 n) (push (window-start w) bad-n2)))
              (when (and nh (>= slack nh)) (push (window-start w) viol)))
            (princ (format "%7d %3d %4d %4d %5d  %8s  %5d %5d  %5d%s %5d%s  %s  %s %s\n"
                           (window-start w) n b h slack (or nh "?") s1 s2
                           f1 (if (= f1 n) " " "!") f2 (if (= f2 n) " " "!")
                           (if endok "yes" "NO")
                           (format "%-6s" (rhc--who w))
                           (rhc--table-info (window-start w))))))
        (princ (format "\nH (measured total of whole rows): min %S max %S\n"
                       (apply #'min hs) (apply #'max hs)))
        (princ (format "slack B-H: min %S max %S; histogram %s\n"
                       (apply #'min slacks) (apply #'max slacks)
                       (rhc--fmt-hist (rhc--hist slacks))))
        (let* ((rh (rhc--hist (mapcar (lambda (r) (plist-get r :h)) rows-all)))
               (modal (car (car (sort (copy-sequence rh)
                                      (lambda (a b) (> (cdr a) (cdr b)))))))
               (b (rhc--bound (nth 0 (car data)))))
          (princ (format "row heights seen: %s\n" (rhc--fmt-hist rh)))
          (princ (format "B = %d px; modal row height %d; if every row were that height the slack would be B mod h = %d\n"
                         b modal (mod b modal)))
          (princ (format "tallest row %d: so the slack of any page ends below that, and H lies in (B - tallest, B]\n"
                         (car (car (last rh))))))
        (princ (format "pages where H1 greedy fit gives a different row count: %d %S\n"
                       (length bad-n1) bad-n1))
        (princ (format "pages where H2 greedy fit gives a different row count: %d %S\n"
                       (length bad-n2) bad-n2))
        (princ (format "pages whose slack is not smaller than the next row (a break the fill rule does not explain): %d %S\n"
                       (length viol) viol)))))))

(defun rhc--run (buf &optional tries)
  "Idle callback: write the report for BUF.
When no window can be read the glyph matrix is probably not current: try
again after a short idle, up to TRIES times (default 5)."
  (let ((tries (or tries 5)))
    (condition-case err
        (let ((text (rhc--report buf)))
          (if (and (> tries 0) (string-match-p "nothing to report" text))
              (run-with-idle-timer 0.3 nil #'rhc--run buf (1- tries))
            (with-temp-file rhc-report-file (insert text))
            (with-current-buffer (get-buffer-create "*rhc*")
              (let ((inhibit-read-only t))
                (erase-buffer) (insert text)))
            (message "rhc: report in %s and buffer *rhc*" rhc-report-file)))
      (error (message "rhc: failed: %S" err)))))

;;;###autoload
(defun rhc-check ()
  "Compare row and page heights from text properties with the measured ones.
Runs at the next idle moment; see the commentary of this file."
  (interactive)
  (run-with-idle-timer 0 nil #'rhc--run (current-buffer))
  (message "rhc: running at the next idle moment..."))

;;;; Whole document: every page of the page table through the measuring frame

;; M-x rhc-check-all, with `rvt-mode' on and the page table complete (or as
;; far as it goes).  Each page is displayed in the measuring frame at its
;; table start, read like any window, and the rows (measured and predicted)
;; are collected.  Writes /tmp/rhc-all-report.txt (summary) and
;; /tmp/rhc-all-rows.tsv (one line per whole row: page, start, end, measured
;; height, H1, SP, A, D, kind, special, face, text) and the buffer
;; *rhc-all*.  No pass-3 comparison here: this is only heights and fits.

(defvar rhc-all-report-file "/tmp/rhc-all-report.txt")
(defvar rhc-all-rows-file "/tmp/rhc-all-rows.tsv")
(defvar rvt--doc)
(defvar rvt--advancing)
(defvar rvt--fontify-chunk)
(declare-function rvt--mf-window "recycler-test")

(defun rhc--face-key (f)
  "A short symbol or nil standing for the `face' value F."
  (cond ((null f) nil)
        ((symbolp f) f)
        ((and (consp f) (symbolp (car f)) (not (keywordp (car f)))) (car f))
        (t 'complex)))

(defun rhc--all-collect (buf win)
  "Display each fitted page of BUF in WIN and return a list of page plists."
  (let ((valid (pagination-valid rvt--table)) pages)
    (with-current-buffer buf
      (save-restriction
        (widen)
        (dotimes (i valid)
          (let* ((s (pagination-start rvt--table i))
                 (to (min (point-max) (+ s (* 2 rvt--fontify-chunk)))))
            (save-excursion
              (jit-lock-fontify-now s to)
              (set-window-vscroll win 0 t)
              ;; The buffer's point must not lie before S in the same
              ;; logical line, or redisplay starts the window a row early.
              (goto-char s)
              (set-window-start win s nil)
              (set-window-point win s)
              (redisplay)
              (let* ((r (and (= (window-start win) s) (rhc--window-rows win))))
                (push (list :page i :start s
                            :next (and (< (1+ i) (pagination-count rvt--table))
                                       (pagination-start rvt--table (1+ i)))
                            :moved (/= (window-start win) s)
                            :rows (car r) :list (cdr r))
                      pages)))
            (when (zerop (mod (1+ i) 10))
              (message "rhc-check-all: page %d of %d" (1+ i) valid))))))
    (nreverse pages)))

(defun rhc--all-report (pages b)
  "Return the summary text for PAGES (from `rhc--all-collect'); B is the bound."
  (let* ((unread (cl-remove-if (lambda (p) (plist-get p :rows)) pages))
         (ok (cl-remove-if-not (lambda (p) (plist-get p :rows)) pages))
         (all nil) (tops nil)
         (viol nil) (badfit nil) (badend nil) (slacks nil) (npages 0))
    (dolist (p ok)
      (let* ((rows (plist-get p :rows)) (rl (plist-get p :list))
             (n (face-extra-rows-count rows))
             (whole (cl-subseq rl 0 (min n (length rl))))
             (nxt (nth n rl))
             (h (face-extra-rows-height rows))
             (slack (- b h))
             (last-p (>= (face-extra-rows-end rows) (point-max))))
        (cl-incf npages)
        (dolist (r whole) (push (cons (plist-get p :page) r) all))
        (when whole (push (cons (plist-get p :page) (car whole)) tops))
        (push slack slacks)
        (unless last-p
          (unless (= (rhc--page-greedy rl :h1 b) n)
            (push (plist-get p :page) badfit))
          (when (and (plist-get p :next)
                     (/= (face-extra-rows-end rows) (plist-get p :next)))
            (push (list (plist-get p :page) (face-extra-rows-end rows)
                        (plist-get p :next))
                  badend))
          (when (and nxt (>= slack (plist-get nxt :h1)))
            (push (list (plist-get p :page) slack (plist-get nxt :h1)) viol)))))
    (setq all (nreverse all) tops (nreverse tops))
    (let* ((plain (cl-remove-if (lambda (e) (plist-get (cdr e) :special)) all))
           (spec (cl-remove-if-not (lambda (e) (plist-get (cdr e) :special)) all))
           (bad (cl-remove-if-not
                 (lambda (e) (> (abs (- (plist-get (cdr e) :h) (plist-get (cdr e) :h1))) 1))
                 plain)))
      (with-output-to-string
        (princ (format "rhc-check-all: %d pages in the table (valid %d, complete %S); read %d, unreadable %d\n"
                       (pagination-count rvt--table) (pagination-valid rvt--table)
                       (pagination-complete-p rvt--table) npages (length unread)))
        (dolist (p unread)
          (princ (format "  not read: page %d start %d%s\n" (plist-get p :page)
                         (plist-get p :start)
                         (if (plist-get p :moved) " (window start moved)" ""))))
        (princ (format "B = %d px\n" b))
        (princ (format "\n== Rows: %d whole rows, %d plain, %d special\n"
                       (length all) (length plain) (length spec)))
        (let ((ex 0) (w1 0) (w 0))
          (dolist (e plain)
            (let ((d (abs (- (plist-get (cdr e) :h) (plist-get (cdr e) :h1)))))
              (cond ((= d 0) (cl-incf ex)) ((<= d 1) (cl-incf w1)) (t (cl-incf w)))))
          (princ (format "H1 on plain rows: exact %d, off by 1 %d, worse %d\n" ex w1 w)))
        (let ((ex 0) (w1 0) (w 0))
          (dolist (e tops)
            (let ((d (abs (- (plist-get (cdr e) :h) (plist-get (cdr e) :h1)))))
              (cond ((= d 0) (cl-incf ex)) ((<= d 1) (cl-incf w1)) (t (cl-incf w)))))
          (princ (format "H1 on the first row of each page (%d): exact %d, off by 1 %d, worse %d\n"
                         (length tops) ex w1 w)))
        ;; row classes over all rows
        (princ "\nrow classes (count | measured | H1 | SP | A+D | kind | face | special)\n")
        (let ((h (make-hash-table :test #'equal)) l)
          (dolist (e all)
            (let ((r (cdr e)))
              (cl-incf (gethash (list (plist-get r :h) (plist-get r :h1)
                                      (if (plist-get r :blank) 0 (plist-get r :sp))
                                      (+ (plist-get r :asc) (plist-get r :desc))
                                      (cond ((plist-get r :blank) "blank")
                                            ((plist-get r :cont) "wrap") (t "line"))
                                      (rhc--face-key (plist-get r :face))
                                      (plist-get r :special))
                                h 0))))
          (maphash (lambda (k v) (push (cons k v) l)) h)
          (setq l (sort l (lambda (a b) (> (cdr a) (cdr b)))))
          (dolist (c (cl-subseq l 0 (min 60 (length l))))
            (pcase-let ((`(,m ,h1 ,sp ,ad ,kind ,face ,special) (car c)))
              (princ (format "  %5d | %3d | %3d | SP %3d | %3d | %-5s | %-28S | %S%s\n"
                             (cdr c) m h1 sp ad kind face special
                             (if (/= m h1) "   <-- measured /= H1" ""))))))
        (princ (format "\nfirst 40 plain rows where H1 is off by more than 1 (page, start, measured, H1, SP, A+D, face, text)\n"))
        (cl-loop for e in bad for k below 40
                 do (let ((r (cdr e)))
                      (princ (format "  p%-3d %7d  %3d  %3d  SP %3d  %2d+%2d  %S  %S\n"
                                     (car e) (plist-get r :start) (plist-get r :h)
                                     (plist-get r :h1) (plist-get r :sp)
                                     (plist-get r :asc) (plist-get r :desc)
                                     (rhc--face-key (plist-get r :face))
                                     (plist-get r :text)))))
        (princ (format "total plain rows off by more than 1: %d\n" (length bad)))
        (princ "\nfirst 40 special rows (page, start, measured, H1, reasons, face, text)\n")
        (cl-loop for e in spec for k below 40
                 do (let ((r (cdr e)))
                      (princ (format "  p%-3d %7d  %3d  %3d  %S  %S  %S\n"
                                     (car e) (plist-get r :start) (plist-get r :h)
                                     (plist-get r :h1) (plist-get r :special)
                                     (rhc--face-key (plist-get r :face))
                                     (plist-get r :text)))))
        ;; pages
        (princ "\n== Pages\n")
        (princ (format "slack B-H: min %S max %S; histogram %s\n"
                       (apply #'min slacks) (apply #'max slacks)
                       (rhc--fmt-hist (rhc--hist slacks))))
        (princ (format "pages where the greedy fit of H1 gives a different row count: %d %S\n"
                       (length badfit) (nreverse badfit)))
        (princ (format "pages whose rows end somewhere other than the table's next start: %d %S\n"
                       (length badend) (nreverse badend)))
        (princ (format "pages with slack >= the next row's H1 (break not explained by the fill rule): %d %S\n"
                       (length viol) (nreverse viol)))))))

(defun rhc--all-chain (buf win)
  "Paginate BUF again in WIN from the first page's start; return a list.
Each page is displayed at the end of the previous one's whole rows and read.
Elements are plists (:i :want :got :n :end :plain-end :h): WANT is where the
page was asked to start, GOT the window's start after redisplay."
  (let ((s (pagination-start rvt--table 0)) out (i 0))
    (with-current-buffer buf
      (save-restriction
        (widen)
        (while (and s (< s (point-max)) (< i 400))
          (save-excursion
            (jit-lock-fontify-now s (min (point-max) (+ s (* 2 rvt--fontify-chunk))))
            (set-window-vscroll win 0 t)
            (goto-char s)               ; see `rhc--all-collect'
            (set-window-start win s nil)
            (set-window-point win s)
            (redisplay)
            (let* ((rows (face-extra--observe-read-window win))
                   (n (and rows (face-extra-rows-count rows)))
                   (end (and rows (face-extra-rows-end rows)))
                   (plain (and n (> n 0)
                               (save-excursion (goto-char (window-start win))
                                               (vertical-motion n win) (point)))))
              (push (list :i i :want s :got (window-start win) :n n :end end
                          :plain-end plain
                          :h (and rows (face-extra-rows-height rows)))
                    out)
              ;; The next page starts where N rows down ends (the table's
              ;; rule); the rows' own end is a slack reading that lands a
              ;; row early now and then (measured live, page 2).
              (let ((e (or plain end)))
                (setq s (and e (> e s) (< e (point-max)) e)))))
          (cl-incf i))))
    (nreverse out)))

(defun rhc--all-chain-report (chain)
  "Text comparing CHAIN (from `rhc--all-chain') with the page table."
  (let* ((n (length chain)) (cnt (pagination-count rvt--table))
         (moved (cl-remove-if (lambda (c) (= (plist-get c :want) (plist-get c :got))) chain))
         (endsdiff (cl-remove-if (lambda (c) (eql (plist-get c :end) (plist-get c :plain-end))) chain))
         diffs)
    (cl-loop for c in chain for i from 0
             do (let ((tab (and (< i cnt) (pagination-start rvt--table i))))
                  (unless (eql tab (plist-get c :want))
                    (push (list i (plist-get c :want) tab) diffs))))
    (setq diffs (nreverse diffs))
    (with-output-to-string
      (princ (format "\n== Chain: paginate again from page 0, each page starting where the previous one's rows end\n"))
      (princ (format "chain pages %d, table pages %d (valid %d)\n" n cnt
                     (pagination-valid rvt--table)))
      (when (boundp 'rvt--mf-stats)
        (princ (format "fit outcomes so far (rvt--mf-stats): %S\n"
                       (let (l) (maphash (lambda (k v) (push (cons k v) l))
                                         (symbol-value 'rvt--mf-stats))
                            l))))
      (when (boundp 'rvt--mf-rows-diffs)
        (princ (format "narrowed vs plain rows-down differences kept (from n narrowed plain slack-end), newest first: %S\n"
                       (cl-subseq (symbol-value 'rvt--mf-rows-diffs) 0
                                  (min 8 (length (symbol-value 'rvt--mf-rows-diffs)))))))
      (princ (format "chain starts that differ from the table's start of the same page: %d\n"
                     (length diffs)))
      (cl-loop for d in diffs for k below 25
               do (princ (format "  page %3d  chain start %7s  table start %7s  (diff %S)\n"
                                 (nth 0 d) (nth 1 d) (nth 2 d)
                                 (and (nth 1 d) (nth 2 d) (- (nth 1 d) (nth 2 d))))))
      (princ (format "pages where the window start moved off the asked start: %d\n"
                     (length moved)))
      (cl-loop for c in moved for k below 15
               do (princ (format "  page %3d  asked %7d  got %7d\n"
                                 (plist-get c :i) (plist-get c :want) (plist-get c :got))))
      (princ (format "pages where the rows' end and N vertical-motions down differ: %d\n"
                     (length endsdiff)))
      (cl-loop for c in endsdiff for k below 15
               do (princ (format "  page %3d  start %7d  rows-end %S  vertical-motion %S  n %S\n"
                                 (plist-get c :i) (plist-get c :want)
                                 (plist-get c :end) (plist-get c :plain-end)
                                 (plist-get c :n)))))))

(defun rhc--all-write-rows (pages)
  "Write one tab-separated line per whole row of PAGES to `rhc-all-rows-file'."
  (with-temp-file rhc-all-rows-file
    (insert "page\tstart\tend\th\th1\tsp\ta\td\tkind\tspecial\tface\ttext\n")
    (dolist (p pages)
      (when (plist-get p :rows)
        (let ((n (face-extra-rows-count (plist-get p :rows))))
          (cl-loop for r in (plist-get p :list) for k below n
                   do (insert (format "%d\t%d\t%d\t%S\t%d\t%d\t%d\t%d\t%s\t%S\t%S\t%S\n"
                                      (plist-get p :page) (plist-get r :start)
                                      (plist-get r :end) (plist-get r :h)
                                      (plist-get r :h1)
                                      (if (plist-get r :blank) 0 (plist-get r :sp))
                                      (plist-get r :asc) (plist-get r :desc)
                                      (cond ((plist-get r :blank) "blank")
                                            ((plist-get r :cont) "wrap") (t "line"))
                                      (plist-get r :special)
                                      (rhc--face-key (plist-get r :face))
                                      (plist-get r :text)))))))))

(defun rhc--all-run (buf)
  "Idle callback for `rhc-check-all'."
  (condition-case err
      (with-current-buffer buf
        (let* ((rvt--advancing t)
               (win (rvt--mf-window))
               (t0 (float-time)))
          (unless win (user-error "rhc-check-all: no measuring frame"))
          (redisplay)
          (let* ((pages (rhc--all-collect buf win))
                 (text (rhc--all-report pages rvt--page-px)))
            (let* ((c1 (rhc--all-chain buf win))
                   (c2 (rhc--all-chain buf win))
                   (s1 (mapcar (lambda (c) (plist-get c :want)) c1))
                   (s2 (mapcar (lambda (c) (plist-get c :want)) c2))
                   (d12 (cl-loop for a in s1 for b in s2 for i from 0
                                 unless (eql a b) collect (list i a b))))
              (setq text (concat text (rhc--all-chain-report c1)))
              (setq text (concat text
                                 (format "\nsecond chain, right after the first: %d pages (first %d); starts that differ from the first chain: %d %S\n"
                                         (length c2) (length c1) (length d12)
                                         (cl-subseq d12 0 (min 12 (length d12)))))))
            (setq text (concat text (format "\nelapsed %.1f s\n" (- (float-time) t0))))
            (rhc--all-write-rows pages)
            (with-temp-file rhc-all-report-file (insert text))
            (with-current-buffer (get-buffer-create "*rhc-all*")
              (let ((inhibit-read-only t)) (erase-buffer) (insert text)))
            (message "rhc-check-all: report in %s, rows in %s (%.1f s)"
                     rhc-all-report-file rhc-all-rows-file (- (float-time) t0)))))
    (error (message "rhc-check-all: failed: %S" err))))

;;;###autoload
(defun rhc-check-all ()
  "Read every fitted page of the page table in the measuring frame.
Needs `rvt-mode'.  Takes a while (about a redisplay per page); see the
commentary above.  Runs at the next idle moment."
  (interactive)
  (unless (bound-and-true-p rvt-mode) (user-error "rhc-check-all needs rvt-mode"))
  (run-with-idle-timer 0 nil #'rhc--all-run (or (bound-and-true-p rvt--doc) (current-buffer)))
  (message "rhc-check-all: running at the next idle moment..."))

(provide 'row-height-check)
;;; row-height-check.el ends here
