;;; pagination-heights.el --- Estimate page starts from row heights  -*- lexical-binding: t; -*-

;; Author: Brad
;; Keywords: wp, text
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (cl-lib "0.5") (face-extra "0.1.0"))

;;; Commentary:

;; Where does a page end?  `pagination.el' knows only by fitting the page
;; in a window.  This file predicts it without a window, from the heights
;; of the rows the page holds, so the pages after the last fitted one get
;; real starts rather than average-length guesses.  The estimates are
;; replaced by exact starts as pages are fitted or displayed.
;;
;; How it works
;; ------------
;; A page is a run of whole rows whose heights add up to at most the page
;; budget B (the greedy rule; measured exact on every page of the test
;; document).  Two things are needed:
;;
;; - Row starts.  Face-extra's stored line records give a row's end for
;;   free when they are intact (`face-extra--intact-line-end', about half
;;   of the rows of a justified document); otherwise one `vertical-motion'
;;   in a layout window.
;; - Row heights.  A row's height is max (spacer, ascent + descent), with
;;   ascent and descent the largest over the row's runs, overlay strings
;;   and raised glyphs (`pagination-heights--features').  That is the SEED
;;   model.  Rows are classed by SIGNATURE (spacer, blank, ascent, descent,
;;   special tags); a measured row teaches its signature (the most frequent
;;   measured height wins).
;;
;; Storage, cheapest first
;; -----------------------
;; 1. A text property `pagination-heights' on the first character of each
;;    logical line (a UNIT: the rows from a line start to the next row that
;;    ends at a line start; normally one logical line):
;;      (GEN WIDTH SIGGEN INV LEN MEASURED ROWS HS OFFS)
;;    GEN is `face-extra--layout-gen', WIDTH the layout window's body width,
;;    SIGGEN the signature-cache generation (an estimate is stale when a
;;    signature was relearned; a measurement is not), INV whether the line
;;    start was invisible, LEN the unit's length in characters, MEASURED
;;    whether the heights were read from a display, ROWS the row count, HS
;;    the heights: an integer (all rows), (FIRST . REST), or a vector, and
;;    OFFS the offsets of the starts of rows 1, 2, ... from the unit's start,
;;    so that neither the row where a page breaks nor the row a page starts
;;    in needs a layout once the unit is stored.
;;    An after-change hook clears the edited line and its neighbours.  A
;;    page that holds a whole unit adds ROWS * height without looking at
;;    rows; only the unit the page ends in is walked.
;; 2. The signature cache (`pagination-heights--sigs'): signature -> height,
;;    cleared on font and scale changes, kept across width changes.
;; 3. The seed model.
;;
;; Learning and the debug log
;; --------------------------
;; `pagination-heights-learn-rows' reads a displayed page row by row
;; (measured height against the height the model would have given), teaches
;; the signature cache and writes measured unit properties.  With
;; `pagination-heights-debug' non-nil every row whose estimated height was
;; wrong is also logged (`pagination-heights-log', and
;; `pagination-heights-log-file' if set) with its signature, text and
;; both heights, so the misses can be analysed and compensated later; see
;; `pagination-heights-report'.
;;
;; Known gaps: a display-only change that leaves the text alone (a block
;; revealed, a face resized by a remap not seen by `face-extra') leaves
;; stale unit properties until the line is edited or measured; forced
;; breaks and widow/orphan rules are not modelled.

;;; Code:

(require 'cl-lib)
(require 'face-extra)

(defgroup pagination-heights nil
  "Estimating page starts from row heights."
  :group 'convenience)

(defcustom pagination-heights-debug nil
  "Non-nil: log every row whose estimated height was wrong.
When a displayed page is read (`pagination-heights-learn-rows'), each row
whose measured height differs from the height the model gave is added to
`pagination-heights-log' (and appended to `pagination-heights-log-file').
Units whose estimated total differed from the measured one are logged too.
`pagination-heights-report' summarises the log."
  :type 'boolean)

(defvar pagination-heights-miss-function nil
  "If non-nil, called for each logged mis-estimated row, to describe it.
Called with (WIN START END SIG ESTIMATE MEASURED) while the row is still
displayed as it was measured, in the document buffer widened.  A string
it returns is stored in the log entry as `:explain'; errors are caught.
Only used with `pagination-heights-debug'.")

(defvar pagination-heights-log-hit-p nil
  "If non-nil, a function of a row signature.
With `pagination-heights-debug', rows of signatures for which it returns
non-nil are logged (kind `hit') also when their estimate was right, with the
same `:explain', so that they can be compared with the misses.")

(defvar pagination-heights-page-check-function nil
  "If non-nil, called once for each read of rows that had a mis-estimate.
Called with (WIN ROWS PAGE STARTS ENDS): ROWS is the `face-extra-rows'
read, STARTS and ENDS vectors with the start and the end this module
gave each row (the Nth is paired with the Nth bottom of ROWS).  For
checking that the rows of the layout and the rows of the window are the
same rows.  Only used with `pagination-heights-debug'; errors are caught.")

(defcustom pagination-heights-log-max 300
  "Number of log entries `pagination-heights-log' keeps."
  :type 'integer)

(defcustom pagination-heights-log-file nil
  "If a file name, each logged mis-estimate is appended to it as one line."
  :type '(choice (const nil) file))

(defcustom pagination-heights-estimate-seconds 0.04
  "Time one call of `pagination-heights-estimate-starts' may take.
A tail not finished by then is completed by the caller's own guess, and the
lines computed so far are kept for the next call."
  :type 'number)

(defconst pagination-heights--prop 'pagination-heights
  "Text property holding a unit's row heights, at the unit's first character.")

;;;; State

(defvar pagination-heights-log nil
  "Logged mis-estimates, newest first; plists.  See `pagination-heights-debug'.
Keys: :time :kind (`row' or `unit') :page :start :end :text :sig :est
:measured :diff :source (`learned' or `seed'), :point (point when read),
for rows :bottom (the row's measured bottom, px) and :explain (see
`pagination-heights-miss-function'), and for units :rows (estimated and
measured).")

(defvar-local pagination-heights--face-cache nil
  "Hash table: `face' value -> (ASCENT . DESCENT) of its font, in this buffer.")

(defvar-local pagination-heights--sigs nil
  "Hash table: signature -> (MODE . ALIST) with ALIST ((HEIGHT . COUNT) ...).
MODE is the most frequent measured height.")

(defvar-local pagination-heights--sig-gen 0
  "Bumped when a signature's MODE changes (stales estimated units).")

(defvar-local pagination-heights--stats nil
  "Plist of counters: :units-hit :units-computed :rows-learned :rows-off
:units-written :units-off.")

(defvar pagination-heights-face-ad-function #'pagination-heights--face-ad
  "Function (FACE WIN) returning (ASCENT . DESCENT) of FACE's font, or nil.
Replaced by tests, which have no display.")

(defvar pagination-heights-row-end-function #'pagination-heights--row-end
  "Function (WIN POS) returning the end of the row starting at POS.")

(defun pagination-heights--bump (key &optional n)
  "Add N (default 1) to the counter KEY."
  (setq pagination-heights--stats
        (plist-put pagination-heights--stats key
                   (+ (or n 1) (or (plist-get pagination-heights--stats key) 0)))))

(defun pagination-heights-stat (key)
  "Return the counter KEY of the current buffer."
  (or (plist-get pagination-heights--stats key) 0))

(defun pagination-heights--tables ()
  "Make the per-buffer tables if they do not exist."
  (unless pagination-heights--face-cache
    (setq pagination-heights--face-cache (make-hash-table :test #'equal)))
  (unless pagination-heights--sigs
    (setq pagination-heights--sigs (make-hash-table :test #'equal))))

(defun pagination-heights-clear-caches ()
  "Forget fonts and learned heights of the current buffer.
Run on `face-extra-invalidate-cache-functions' (font or scale changed);
unit properties go stale by themselves through `face-extra--layout-gen'."
  (when pagination-heights--face-cache (clrhash pagination-heights--face-cache))
  (when pagination-heights--sigs (clrhash pagination-heights--sigs))
  (setq pagination-heights--sig-gen (1+ pagination-heights--sig-gen)))

;;;; Row features

(defun pagination-heights--spec-px (spec)
  "Pixel height of a (space ... :height (PX)) display SPEC, or nil."
  (when (and (consp spec) (eq (car spec) 'space))
    (let ((h (plist-get (cdr spec) :height)))
      (and (consp h) (integerp (car h)) (car h)))))

(defun pagination-heights--prefix-px (v)
  "Pixel height of a `line-prefix' or `wrap-prefix' value V (0 if none)."
  (cond
   ((null v) 0)
   ((stringp v)
    (let ((m 0) (i 0) (n (length v)))
      (while (< i n)
        (let ((j (next-single-property-change i 'display v n))
              (h (pagination-heights--spec-px (get-text-property i 'display v))))
          (when h (setq m (max m h)))
          (setq i j)))
      m))
   (t (or (pagination-heights--spec-px v) 0))))

(defun pagination-heights--plain-space-p (disp)
  "Non-nil if DISP is a (space ...) spec without :height (a width stamp)."
  (and (consp disp) (eq (car disp) 'space)
       (not (plist-member (cdr disp) :height))))

(defun pagination-heights--face-ad (face win)
  "Return (ASCENT . DESCENT) of the font of FACE in WIN, or nil.
`font-at' on a string goes through the display engine's face merge, which
honours the buffer's face remaps (`face-font' does not)."
  (let* ((font (ignore-errors (font-at 0 win (propertize "a" 'face face))))
         (fi (and font (font-info font))))
    (and (vectorp fi) (aref fi 8) (aref fi 9)
         (cons (aref fi 8) (aref fi 9)))))

(defun pagination-heights--overline-p (face &optional seen)
  "Non-nil if FACE (a face, a list of faces or a plist face) has an overline.
Looks through inheritance and the buffer's `face-remapping-alist'.  SEEN
guards against remap cycles."
  (cond
   ((null face) nil)
   ((and (consp face) (keywordp (car face)))
    (let ((o (plist-get face :overline)))
      (or (and o (not (eq o 'unspecified)))
          (let ((inh (plist-get face :inherit)))
            (and inh (pagination-heights--overline-p inh seen))))))
   ((consp face)
    (cl-some (lambda (f) (pagination-heights--overline-p f seen)) face))
   ((symbolp face)
    (unless (memq face seen)
      (let ((seen (cons face seen)))
        (or (let ((v (ignore-errors (face-attribute face :overline nil t))))
              (and v (not (eq v 'unspecified))))
            (cl-some (lambda (f) (pagination-heights--overline-p f seen))
                     (cdr (assq face face-remapping-alist)))))))))

(defun pagination-heights--ad (face win)
  "Cached (ASCENT . DESCENT) for FACE in WIN; (0 . 0) if unknown.
A face with an overline gets `overline-margin' more ascent, as in
`gui_produce_glyphs' (xdisp.c)."
  (pagination-heights--tables)
  (let ((hit (gethash face pagination-heights--face-cache 'none)))
    (when (eq hit 'none)
      (setq hit (funcall pagination-heights-face-ad-function face win))
      (when (and hit (pagination-heights--overline-p face))
        (setq hit (cons (+ (car hit) (max 0 (if (integerp overline-margin)
                                                overline-margin 2)))
                        (cdr hit))))
      (puthash face hit pagination-heights--face-cache))
    (or hit '(0 . 0))))

(defun pagination-heights--string-ad (str win base-face)
  "Return (A . D), the largest ascent and descent of the runs of STR in WIN.
A run without `face' uses BASE-FACE; a run displayed as \"\" counts for nothing."
  (let ((i 0) (n (length str)) (a 0) (d 0))
    (while (< i n)
      (let* ((j (next-property-change i str n))
             (disp (get-text-property i 'display str))
             (face (or (get-text-property i 'face str) base-face)))
        (unless (equal disp "")
          (let ((ad (pagination-heights--ad face win)))
            (setq a (max a (car ad)) d (max d (cdr ad)))))
        (setq i j)))
    (cons a d)))

(defun pagination-heights--features (win s e)
  "Return the signature (SP BLANK ASCENT DESCENT SPECIAL) of the row S..E.
SP is the spacer height (`line-prefix' for a first row, `wrap-prefix' for a
continuation), 0 for a blank row, which ignores it.  SPECIAL lists the
kinds of display strings, raised glyphs and heights that fed ASCENT and
DESCENT.  Must run with the buffer widened."
  (when (and (< s (point-max)) (bound-and-true-p jit-lock-mode)
             (not (get-text-property s 'fontified)))
    (jit-lock-fontify-now s (min (point-max) (max e (1+ s)))))
  (let* ((cont (and (> s (point-min)) (not (eq (char-before s) ?\n))))
         (limit (min (point-max) (max e (1+ s))))
         ;; The display engine skips invisible text at the start of a row
         ;; before it looks up the prefix (`handle_line_prefix' in
         ;; xdisp.c), so the prefix and the blank test belong to the first
         ;; visible character, not to S.
         (p0 (let ((p s))
               (while (and (< p limit) (invisible-p p))
                 (setq p (next-single-char-property-change p 'invisible nil limit)))
               (if (< p limit) p s)))
         (prefix (and (< p0 (point-max))
                      (get-char-property p0 (if cont 'wrap-prefix 'line-prefix))))
         (sp (pagination-heights--prefix-px prefix))
         (blank (and (< p0 (point-max)) (eq (char-after p0) ?\n)))
         (pos s) (a 0) (d 0) (special nil))
    (while (< pos limit)
      (let* ((next (min limit
                        (next-single-char-property-change pos 'face nil limit)
                        (next-single-char-property-change pos 'display nil limit)
                        (next-single-char-property-change pos 'invisible nil limit)))
             (disp (get-char-property pos 'display)))
        (cond
         ((invisible-p pos) nil)
         ((and disp (not (pagination-heights--plain-space-p disp)))
          (cl-pushnew 'display special)
          (let ((base (get-char-property pos 'face)))
            (cond
             ((stringp disp)
              (let ((ad (pagination-heights--string-ad disp win base)))
                (setq a (max a (car ad)) d (max d (cdr ad)))))
             ((and (consp disp) (eq (car disp) 'raise) (numberp (cadr disp)))
              ;; xdisp.c (`take_vertical_position_into_account'): the
              ;; shift is N times the glyph's font height, truncated; a
              ;; raise adds to the ascent and leaves the descent alone, a
              ;; lowering adds to the descent and leaves the ascent.
              (let* ((ad (pagination-heights--ad base win))
                     (r (truncate (* (cadr disp) (+ (car ad) (cdr ad))))))
                (setq a (max a (+ (car ad) (max r 0)))
                      d (max d (+ (cdr ad) (max (- r) 0))))))
             (t (let ((ad (pagination-heights--ad base win)))
                  (setq a (max a (car ad)) d (max d (cdr ad))))))))
         (t (let ((ad (pagination-heights--ad (get-char-property pos 'face) win)))
              (setq a (max a (car ad)) d (max d (cdr ad))))))
        (setq pos (max next (1+ pos)))))
    (dolist (o (overlays-in s limit))
      (let ((bs (overlay-get o 'before-string))
            (as (overlay-get o 'after-string))
            (base (get-char-property s 'face)))
        (when (or bs as) (cl-pushnew 'overlay-string special))
        (when (and (stringp bs) (>= (overlay-start o) s) (< (overlay-start o) limit))
          (let ((ad (pagination-heights--string-ad bs win base)))
            (setq a (max a (car ad)) d (max d (cdr ad)))))
        (when (and (stringp as) (> (overlay-end o) s) (<= (overlay-end o) limit))
          (let ((ad (pagination-heights--string-ad as win base)))
            (setq a (max a (car ad)) d (max d (cdr ad)))))))
    (when (get-text-property s 'line-height) (cl-pushnew 'line-height special))
    (list (if blank 0 sp) (and blank t) a d (sort special #'string<))))

(defun pagination-heights--seed (sig)
  "Height the seed model gives a row of signature SIG."
  (pcase-let ((`(,sp ,_blank ,a ,d ,_special) sig))
    (max sp (+ a d))))

(defun pagination-heights--sig-h (sig)
  "Estimated height of a row of signature SIG: learned if known, else seed."
  (pagination-heights--tables)
  (let ((e (gethash sig pagination-heights--sigs)))
    (if e (car e) (pagination-heights--seed sig))))

(defun pagination-heights--sig-learn (sig h)
  "Record a row of signature SIG measured at H px."
  (pagination-heights--tables)
  (let* ((e (gethash sig pagination-heights--sigs))
         (al (cdr e))
         (c (assq h al)))
    (if c (cl-incf (cdr c)) (push (cons h 1) al))
    ;; The most frequent height; a tie keeps the current one, so that two
    ;; heights seen once each do not take turns.
    (let* ((top (apply #'max (mapcar #'cdr al)))
           (mode (if (and e (eql (cdr (assq (car e) al)) top))
                     (car e)
                   (car (rassq top al)))))
      ;; Estimates change only when the height they use does: a signature
      ;; learned at the height the seed model gave it changes nothing.
      (unless (eql mode (if e (car e) (pagination-heights--seed sig)))
        (setq pagination-heights--sig-gen (1+ pagination-heights--sig-gen)))
      (puthash sig (cons mode al) pagination-heights--sigs))))

;;;; Rows of a layout window

(defvar pagination-heights--fresh-ends nil
  "Non-nil: `pagination-heights--row-end' ignores stored line records.")

(defun pagination-heights--row-end (win pos)
  "End of the row starting at POS in WIN: a stored record, else a layout.
With `pagination-heights--fresh-ends' always a layout."
  (or (and (not pagination-heights--fresh-ends)
           (face-extra--intact-line-end pos))
      (save-excursion (goto-char pos) (vertical-motion 1 win) (point))))

(defun pagination-heights--unit-end-p (pos)
  "Non-nil if a row ending at POS ends a unit (at a line start or the end)."
  (or (>= pos (point-max)) (eq (char-before pos) ?\n)))

;;;; Heights storage (HS)

(defun pagination-heights--pack (heights)
  "Pack the list HEIGHTS: an integer, (FIRST . REST) or a vector."
  (cond ((null heights) 0)
        ((cl-every (lambda (h) (= h (car heights))) (cdr heights)) (car heights))
        ((cl-every (lambda (h) (= h (cadr heights))) (cddr heights))
         (cons (car heights) (cadr heights)))
        (t (vconcat heights))))

(defun pagination-heights--hs-ref (hs i)
  "Height of row I (from 0) in the packed heights HS."
  (cond ((integerp hs) hs)
        ((consp hs) (if (= i 0) (car hs) (cdr hs)))
        (t (aref hs i))))

(defun pagination-heights--hs-total (hs rows)
  "Total height of the first ROWS rows in HS."
  (cond ((integerp hs) (* hs rows))
        ((consp hs) (if (= rows 0) 0 (+ (car hs) (* (cdr hs) (1- rows)))))
        (t (cl-loop for i below rows sum (aref hs i)))))

(defun pagination-heights--hs-sum (hs from to)
  "Total height of rows FROM (inclusive) to TO (exclusive) in HS."
  (- (pagination-heights--hs-total hs to) (pagination-heights--hs-total hs from)))

;;;; Units

(defun pagination-heights--width (win)
  "The layout width stored in unit properties for WIN."
  (window-body-width win t))

;; A unit is (LEN MEASURED ROWS HS OFFS): OFFS lists the start of rows 1, 2,
;; ... (not row 0) as offsets from the unit's first character.

(defun pagination-heights--read (bol win &optional any-sig-gen)
  "Return the valid stored unit at BOL as (LEN MEASURED ROWS HS OFFS), or nil.
An estimated unit made under another generation of the signature cache
\(`pagination-heights--sig-gen') is not valid unless ANY-SIG-GEN."
  (let ((v (get-text-property bol pagination-heights--prop)))
    (when (and (consp v)
               (eql (nth 0 v) face-extra--layout-gen)
               (eql (nth 1 v) (pagination-heights--width win))
               (or any-sig-gen (nth 5 v)
                   (eql (nth 2 v) pagination-heights--sig-gen))
               (eq (nth 3 v) (and (invisible-p bol) t))
               (or (= bol (point-min)) (eq (char-before bol) ?\n)))
      (let ((end (+ bol (nth 4 v))))
        (and (<= end (point-max))
             (pagination-heights--unit-end-p end)
             (list (nth 4 v) (nth 5 v) (nth 6 v) (nth 7 v) (nth 8 v)))))))

(defun pagination-heights--write (bol win len measured rows hs offs)
  "Store a unit at BOL."
  (with-silent-modifications
    (put-text-property bol (1+ bol) pagination-heights--prop
                       (list face-extra--layout-gen (pagination-heights--width win)
                             pagination-heights--sig-gen
                             (and (invisible-p bol) t)
                             len measured rows hs offs))))

(defun pagination-heights--rows-from (win pos stop-p)
  "Walk the rows from POS; return a list of (START END SIG), in order.
Stops after the first row for which STOP-P (called with its end) is true,
or at the end of the buffer."
  (let (out (go t))
    (while (and go (< pos (point-max)))
      (let ((e (funcall pagination-heights-row-end-function win pos)))
        (if (<= e pos)
            (setq go nil)
          (push (list pos e (pagination-heights--features win pos e)) out)
          (setq pos e go (not (funcall stop-p e))))))
    (nreverse out)))

(defun pagination-heights--compute (win bol)
  "Compute the unit at BOL by walking its rows; return (LEN ROWS SIGS OFFS)."
  (let* ((eol (save-excursion (goto-char bol) (line-end-position)))
         (end (min (point-max) (1+ eol))))
    ;; Text that was never displayed (just typed, or never reached) has
    ;; neither its faces nor its spacing stamps yet; rows laid out before
    ;; they exist have the wrong heights.
    (when (and (bound-and-true-p jit-lock-mode) (< bol end)
               (text-property-not-all bol end 'fontified t))
      (jit-lock-fontify-now bol end))
    (if (and (invisible-p bol)
             (>= (next-single-char-property-change bol 'invisible nil end) end))
        (list (- end bol) 0 nil nil)
      (let ((rows (pagination-heights--rows-from
                   win bol #'pagination-heights--unit-end-p)))
        (list (if rows (- (nth 1 (car (last rows))) bol) (- end bol))
              (length rows)
              (mapcar (lambda (r) (nth 2 r)) rows)
              (mapcar (lambda (r) (- (nth 0 r) bol)) (cdr rows)))))))

(defun pagination-heights--reprice (win bol)
  "Return the unit at BOL priced again with the current signature cache, or nil.
For an estimated unit that went stale only because the cache learned
something: its rows have not moved, their boundaries are stored, so
only their heights are looked up again (no layout)."
  (let ((u (pagination-heights--read bol win t)))
    (when (and u (not (nth 1 u)) (> (nth 2 u) 0)
               (= (1+ (length (nth 4 u))) (nth 2 u)))
      (pcase-let ((`(,len ,_m ,rows ,_hs ,offs) u))
        (let ((bounds (append (list 0) offs (list len))) sigs)
          (while (cdr bounds)
            (push (pagination-heights--features
                   win (+ bol (car bounds)) (+ bol (cadr bounds)))
                  sigs)
            (setq bounds (cdr bounds)))
          (let ((hs (pagination-heights--pack
                     (mapcar #'pagination-heights--sig-h (nreverse sigs)))))
            (pagination-heights--bump :units-repriced)
            (pagination-heights--write bol win len nil rows hs offs)
            (list len nil rows hs offs)))))))

(defun pagination-heights--unit (win bol)
  "Return the unit at BOL as (LEN MEASURED ROWS HS OFFS), computing it if needed."
  (or (let ((u (pagination-heights--read bol win)))
        (when u (pagination-heights--bump :units-hit))
        u)
      (pagination-heights--reprice win bol)
      (pcase-let ((`(,len ,rows ,sigs ,offs) (pagination-heights--compute win bol)))
        (let ((hs (pagination-heights--pack
                   (mapcar #'pagination-heights--sig-h sigs))))
          (pagination-heights--bump :units-computed)
          (pagination-heights--write bol win len nil rows hs offs)
          (list len nil rows hs offs)))))

(defun pagination-heights--row-start (bol offs i)
  "Start of row I of the unit at BOL whose row offsets are OFFS."
  (if (= i 0) bol (+ bol (nth (1- i) offs))))

;;;; Estimating

(defun pagination-heights--locate (win start)
  "Return (BOL . INDEX): the unit holding START and START's row in it, or nil.
START must be a row start of the unit.  The unit is computed if needed."
  (let* ((bol (if (or (= start (point-min)) (eq (char-before start) ?\n))
                  start
                (save-excursion (goto-char start) (line-beginning-position))))
         (u (pagination-heights--unit win bol)))
    (cond
     ((= bol start) (cons bol 0))
     (t (let ((i (cl-position (- start bol) (nth 4 u))))
          (and i (cons bol (1+ i))))))))

(defvar-local pagination-heights-end-function nil
  "Function returning where the paginated text ends, or nil for `point-max'.
Called with no arguments in the buffer, widened.  Text after it belongs to
no page (the footnote section of `pagination-footnotes').")

(defvar-local pagination-heights-zone-function nil
  "Function giving the pixels a page reserves besides its rows, or nil.
Called with (WIN BEG END): the layout window, the start of the page and the
end of the rows taken so far.  Returns the height of what the page must
also hold for those rows (the least room the footnotes first referenced in
BEG..END need; see `pagination-footnotes-zone').  The rows and this height
together must fit the page budget.  Must be cheap and must not move point.")

(defvar-local pagination-heights-min-body-rows 0
  "Rows a page keeps whatever its zone needs: a number, or a function.
A function is called with no arguments and returns the number.  The first
rows of a page are taken without asking the zone; after them the zone is
limited to what is left of the budget, so a zone that wants more than that
\(footnotes that fill the page) cannot push the rows off it.  The last page
\(no page follows to take what does not fit) is not limited.")

(defvar-local pagination-heights-after-page-function nil
  "Function called when `pagination-heights--page-end' has fitted a page, or nil.
Called with (WIN START NEXT HEIGHT BOUND): the page's start, where the
next one starts (nil for the last page), the height of its rows and the
budget.  For what a page passes on to the next (see `pagination-footnotes':
the part of a note that did not fit).  Must be cheap and must not move
point.")

(defun pagination-heights--limit ()
  "End of the paginated text: `pagination-heights-end-function' or `point-max'."
  (or (and pagination-heights-end-function
           (funcall pagination-heights-end-function))
      (point-max)))

(defun pagination-heights--page-end (win start bound &optional deadline)
  "Estimate the page that starts at START in WIN with budget BOUND px.
Return (NEXT ROWS HEIGHT): where the next page starts (nil if this page
reaches the end of the buffer, or DEADLINE passed first), the rows on the
page and their height (without the zone of `pagination-heights-zone-function'
which, added, also fits BOUND).  The symbol `timeout' replaces ROWS when
DEADLINE passed.  The first `pagination-heights-min-body-rows' rows are taken
without asking the zone, which is then limited to what they leave of BOUND
\(except on the last page).  Needs no layout once the units are stored: the
row starts are in them.  Must run with the buffer widened."
  (let* ((loc (pagination-heights--locate win start))
         (bol (or (car loc) start)) (i (or (cdr loc) 0))
         (limit (pagination-heights--limit))
         (zf pagination-heights-zone-function)
         (minb (let ((m pagination-heights-min-body-rows))
                 (max 0 (or (if (functionp m) (funcall m) m) 0))))
         ;; Height of the first MINB rows, nil until they are taken.
         (hn (and (= minb 0) 0))
         (acc 0) (rows 0) next (done nil) (timeout nil))
    (cl-flet ((zone (end)
                (if zf
                    (let ((z (funcall zf win start end)))
                      (if (>= end limit) z (min z (max 0 (- bound hn)))))
                  0)))
      (unless loc
        ;; START is not a row start the unit knows (an estimate that fell
        ;; inside a row): take the rows from the unit's start as they are.
        (setq bol (save-excursion (goto-char start) (line-beginning-position))
              i 0))
      (while (and (not done) (< bol limit))
        (if (and deadline (> (float-time) deadline))
            (setq done t next nil timeout t)
          (pcase-let ((`(,len ,_measured ,n ,hs ,offs) (pagination-heights--unit win bol)))
            (let ((total (pagination-heights--hs-sum hs i n)))
              (cond
               ((null hn)
                ;; The first rows of the page: the zone is not asked.
                (let ((k 0) (h 0))
                  (while (and (< (+ i k) n) (< (+ rows k) minb)
                              (<= (+ acc h (pagination-heights--hs-ref hs (+ i k)))
                                  bound))
                    (setq h (+ h (pagination-heights--hs-ref hs (+ i k))) k (1+ k)))
                  (when (and (= k 0) (= acc 0) (< i n))
                    (setq k 1 h (pagination-heights--hs-ref hs i)))
                  (setq acc (+ acc h) rows (+ rows k))
                  (when (>= rows minb) (setq hn acc))
                  (cond ((>= (+ i k) n) (setq bol (+ bol len) i 0))
                        (hn (setq i (+ i k)))
                        (t (setq next (pagination-heights--row-start bol offs (+ i k))
                                 done t)))))
               ((<= (+ acc total (zone (+ bol len))) bound)
                (setq acc (+ acc total) rows (+ rows (- n i)) bol (+ bol len) i 0))
               (t
                ;; The page ends inside this unit: take the rows that fit
                ;; (at least one on an empty page).
                (let ((k 0) (h 0))
                  (while (and (< (+ i k) n)
                              (<= (+ acc h (pagination-heights--hs-ref hs (+ i k))
                                     (zone (if (>= (+ i k 1) n)
                                               (+ bol len)
                                             (pagination-heights--row-start
                                              bol offs (+ i k 1)))))
                                  bound))
                    (setq h (+ h (pagination-heights--hs-ref hs (+ i k))) k (1+ k)))
                  (when (and (= k 0) (= acc 0) (< i n))
                    (setq k 1 h (pagination-heights--hs-ref hs i)))
                  (setq acc (+ acc h) rows (+ rows k)
                        next (if (>= (+ i k) n)
                                 (+ bol len)
                               (pagination-heights--row-start bol offs (+ i k)))
                        done t)))))))))
    (let ((final (and done next (> next start) (< next limit) next)))
      (when (and pagination-heights-after-page-function (not timeout))
        (funcall pagination-heights-after-page-function win start final acc bound))
      (list final (if timeout 'timeout rows) acc))))

(defun pagination-heights-estimate-starts (win from bound &optional max-pages)
  "Estimate the page starts after the page that starts at FROM.
WIN is a layout window showing the buffer, BOUND the page budget in
pixels.  Return (STARTS . COMPLETE): STARTS lists at most MAX-PAGES starts;
COMPLETE is non-nil if the estimate reached the end of the buffer, nil if
it stopped for MAX-PAGES or because `pagination-heights-estimate-seconds'
ran out.  The buffer is the current one."
  (let ((deadline (+ (float-time) pagination-heights-estimate-seconds))
        (pos from) out (n 0) (complete nil))
    (save-excursion
      (save-restriction
        (widen)
        (catch 'stop
          (while (or (null max-pages) (< n max-pages))
            (pcase-let ((`(,next ,rows ,_h)
                         (pagination-heights--page-end win pos bound deadline)))
              (unless next
                (setq complete (not (eq rows 'timeout)))
                (throw 'stop nil))
              (push next out)
              (setq pos next n (1+ n)))))))
    (cons (nreverse out) complete)))

;;;; Learning

(defun pagination-heights--log (entry)
  "Add ENTRY (a plist) to the log, and to the log file if set."
  (setq entry (append (list :time (float-time)) entry))
  (push entry pagination-heights-log)
  (when (> (length pagination-heights-log) pagination-heights-log-max)
    (setq pagination-heights-log
          (cl-subseq pagination-heights-log 0 pagination-heights-log-max)))
  (when pagination-heights-log-file
    (ignore-errors
      (let ((print-length nil) (print-level nil) (print-escape-newlines t))
        (with-temp-buffer
          (insert (prin1-to-string entry) "\n")
          (append-to-file (point-min) (point-max) pagination-heights-log-file))))))

(defun pagination-heights--excerpt (s e)
  "The text S..E shortened for the log."
  (buffer-substring-no-properties s (min e (+ s 40) (point-max))))

(defvar-local pagination-heights--learned nil
  "Hash table: page start -> key of the last read learned from, to skip repeats.")

(defun pagination-heights-learn-rows (win rows &optional page)
  "Learn from ROWS, a `face-extra-rows' read of WIN showing the buffer.
Measure each whole row (its height from ROWS, its start by layout), compare
with the height the model gave, teach the signature cache, and store the
units that lie wholly on the page as measured.  With
`pagination-heights-debug', log every mis-estimate.  Return the number of
rows that were estimated wrongly.  The same page read again with the text,
layout and signatures unchanged is skipped.  The buffer is WIN's."
  (pagination-heights--tables)
  (let* ((bottoms (face-extra-rows-bottoms rows))
         (n (length bottoms))
         (key (list (buffer-chars-modified-tick) face-extra--layout-gen
                    (pagination-heights--width win) pagination-heights--sig-gen
                    (and (> n 0) (aref bottoms (1- n))) n))
         (start (face-extra-rows-start rows)))
    (unless pagination-heights--learned
      (setq pagination-heights--learned (make-hash-table :test #'eql)))
    (if (equal (gethash start pagination-heights--learned) key)
        0
      (puthash start key pagination-heights--learned)
      (pagination-heights--learn-rows-1 win rows page bottoms n))))

(defun pagination-heights--learn-rows-1 (win rows page bottoms n)
  "Do the work of `pagination-heights-learn-rows' for N rows with BOTTOMS."
  ;; The row ends must be the window's own: a stored record can be stale
  ;; (a citation overlay changes where a row wraps and the record does not
  ;; know), and a measured height paired with the wrong row teaches the
  ;; wrong signature and, for every row after it, a neighbour's height.
  (let ((wrong 0) (pt (point)) (pagination-heights--fresh-ends t)
        (starts (make-vector n nil)) (ends (make-vector n nil)))
    (save-excursion
      (save-restriction
        (widen)
        (let ((pos (face-extra-rows-start rows))
              (unit-bol nil) (unit-sigs nil) (unit-starts nil)
              (i 0))
          (while (and (< i n) (< pos (point-max)))
            (let* ((e (funcall pagination-heights-row-end-function win pos))
                   (_ (progn (aset starts i pos) (aset ends i e)))
                   (h (- (aref bottoms i) (if (> i 0) (aref bottoms (1- i)) 0)))
                   (sig (and (> e pos) (pagination-heights--features win pos e))))
              (when (<= e pos) (setq i n))
              (when sig
                (let* ((known (gethash sig pagination-heights--sigs))
                       (est (pagination-heights--sig-h sig)))
                  (pagination-heights--bump :rows-learned)
                  (when (/= est h)
                    (cl-incf wrong)
                    (pagination-heights--bump :rows-off)
                    (when pagination-heights-debug
                      (pagination-heights--log
                       (list :kind 'row :page page :start pos :end e
                             :text (pagination-heights--excerpt pos e)
                             :sig sig :est est :measured h :diff (- est h)
                             :point pt
                             :bottom (aref bottoms i)
                             :explain (and pagination-heights-miss-function
                                           (condition-case err
                                               (funcall pagination-heights-miss-function
                                                        win pos e sig est h)
                                             (error (format "(explain failed: %S)" err))))
                             :source (if known 'learned 'seed)))))
                  ;; Rows of a chosen signature that were estimated right,
                  ;; logged (kind `hit') for comparison with the misses.
                  (when (and (= est h) pagination-heights-debug
                             pagination-heights-log-hit-p
                             (funcall pagination-heights-log-hit-p sig))
                    (pagination-heights--log
                     (list :kind 'hit :page page :start pos :end e
                           :text (pagination-heights--excerpt pos e)
                           :sig sig :est est :measured h :point pt
                           :bottom (aref bottoms i)
                           :explain (and pagination-heights-miss-function
                                         (condition-case err
                                             (funcall pagination-heights-miss-function
                                                      win pos e sig est h)
                                           (error (format "(explain failed: %S)" err)))))))
                  (pagination-heights--sig-learn sig h))
                ;; Group the rows into units; one that starts above the
                ;; page's first row, or has not ended, is not stored.
                (when (and (null unit-bol)
                           (or (= pos (point-min)) (eq (char-before pos) ?\n)))
                  (setq unit-bol pos unit-sigs nil unit-starts nil))
                (when unit-bol
                  (push (cons sig h) unit-sigs)
                  (push pos unit-starts)
                  (when (pagination-heights--unit-end-p e)
                    (pagination-heights--store-measured
                     win unit-bol (- e unit-bol) (nreverse unit-sigs)
                     (mapcar (lambda (p) (- p unit-bol)) (cdr (nreverse unit-starts)))
                     page)
                    (setq unit-bol nil))))
              (setq pos e i (1+ i))))
          (when (and (> wrong 0) pagination-heights-debug
                     pagination-heights-page-check-function)
            (condition-case err
                (funcall pagination-heights-page-check-function
                         win rows page starts ends)
              (error (message "pagination-heights: page check failed: %S" err)))))))
    wrong))

(defun pagination-heights--store-measured (win bol len sigs-hs offs page)
  "Store the measured unit at BOL; SIGS-HS is a list of (SIG . HEIGHT).
OFFS are the offsets of its rows after the first.
Logs the unit when an estimate stored earlier gave another total."
  (let* ((hs-list (mapcar #'cdr sigs-hs))
         (hs (pagination-heights--pack hs-list))
         (rows (length hs-list))
         (old (let ((v (get-text-property bol pagination-heights--prop)))
                (and (consp v) (null (nth 5 v))
                     (eql (nth 0 v) face-extra--layout-gen)
                     (list (nth 6 v) (nth 7 v))))))
    (when (and old pagination-heights-debug
               (/= (pagination-heights--hs-total (cadr old) (car old))
                   (pagination-heights--hs-total hs rows)))
      (pagination-heights--bump :units-off)
      (pagination-heights--log
       (list :kind 'unit :page page :start bol :end (+ bol len)
             :text (pagination-heights--excerpt bol (+ bol len))
             :est (pagination-heights--hs-total (cadr old) (car old))
             :measured (pagination-heights--hs-total hs rows)
             :diff (- (pagination-heights--hs-total (cadr old) (car old))
                      (pagination-heights--hs-total hs rows))
             :rows (cons (car old) rows) :point (point) :source 'unit)))
    (pagination-heights--bump :units-written)
    (pagination-heights--write bol win len t rows hs offs)))

;;;; Reporting

(defun pagination-heights-report ()
  "Return a string summarising `pagination-heights-log' and the counters.
Mis-estimated rows are grouped by signature: count, mean and extreme
difference (estimated minus measured), and an example text.  Signatures
measured at more than one height are listed as ambiguous."
  (interactive)
  (let ((by (make-hash-table :test #'equal)) lines)
    (dolist (e pagination-heights-log)
      (when (eq (plist-get e :kind) 'row)
        (push e (gethash (plist-get e :sig) by))))
    (maphash
     (lambda (sig es)
       (let ((ds (mapcar (lambda (e) (plist-get e :diff)) es)))
         (push (list (length es) sig (/ (apply #'+ ds) (float (length ds)))
                     (apply #'min ds) (apply #'max ds)
                     (plist-get (car es) :text))
               lines)))
     by)
    (setq lines (sort lines (lambda (a b) (> (car a) (car b)))))
    (let ((s (concat
              (format "pagination-heights: %S\n" pagination-heights--stats)
              (format "%d rows and %d units in the log\n"
                      (cl-count 'row pagination-heights-log :key (lambda (e) (plist-get e :kind)))
                      (cl-count 'unit pagination-heights-log :key (lambda (e) (plist-get e :kind))))
              (mapconcat
               (lambda (l)
                 (format "  x%d sig %S  mean diff %.1f (%d..%d)  e.g. %S"
                         (nth 0 l) (nth 1 l) (nth 2 l) (nth 3 l) (nth 4 l) (nth 5 l)))
               lines "\n")
              "\nambiguous signatures:\n"
              (let (amb)
                (when pagination-heights--sigs
                  (maphash (lambda (sig e)
                             (when (cdr (cdr e))
                               (push (format "  %S -> %S" sig (cdr e)) amb)))
                           pagination-heights--sigs))
                (mapconcat #'identity amb "\n")))))
      (when (called-interactively-p 'interactive)
        (with-current-buffer (get-buffer-create "*pagination-heights*")
          (erase-buffer) (insert s) (goto-char (point-min))
          (display-buffer (current-buffer))))
      s)))

;;;; Edits and enabling

(defun pagination-heights--after-change (beg end _len)
  "Clear the stored units around the change BEG..END."
  (save-restriction
    (widen)
    (let ((b (save-excursion
               (goto-char beg) (forward-line -1) (line-beginning-position)))
          (e (save-excursion
               (goto-char end) (forward-line 2) (point))))
      (with-silent-modifications
        (remove-text-properties b (min e (point-max))
                                (list pagination-heights--prop nil))))))

(defun pagination-heights-enable ()
  "Keep the units of the current buffer valid across edits and font changes."
  (pagination-heights--tables)
  (add-hook 'after-change-functions #'pagination-heights--after-change nil t)
  (add-hook 'face-extra-invalidate-cache-functions
            #'pagination-heights-clear-caches nil t))

(defun pagination-heights-disable ()
  "Stop tracking edits and remove the stored units of the current buffer."
  (remove-hook 'after-change-functions #'pagination-heights--after-change t)
  (remove-hook 'face-extra-invalidate-cache-functions
               #'pagination-heights-clear-caches t)
  (save-restriction
    (widen)
    (with-silent-modifications
      (remove-text-properties (point-min) (point-max)
                              (list pagination-heights--prop nil)))))

(provide 'pagination-heights)

;;; pagination-heights.el ends here
