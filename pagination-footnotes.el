;;; pagination-footnotes.el --- Footnote cost for page fitting  -*- lexical-binding: t; -*-

;; Author: Brad
;; Keywords: wp, text
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (org "9.6") (pagination-heights "0.1.0"))

;;; Commentary:

;; Page-bottom footnotes, first part: how much room a page must keep
;; for them.  The footnotes of a document sit in a trailing section
;; (`org-footnote-section', "Footnotes" by default) which no page reaches:
;; the paginated text ends where the section starts.  A note is shown on
;; the page of its first reference, so a page's rows cost their own height
;; plus the zone of the notes first referenced in them:
;;
;;     zone = separator + sum of the notes' heights   (0 with no note)
;;
;; The page fit (`pagination-heights--page-end') asks `pagination-footnotes-zone'
;; as it takes rows, so a page ends before the row whose notes would not
;; fit.  A note stays whole unless `pagination-footnotes-split' is on: then
;; a page keeps `pagination-footnotes-min-body-rows' rows of text whatever
;; its notes need, and the notes that do not fit the rest are cut at a row
;; and continue on the next page (see "Notes that continue" below).  With it
;; off, a page holding a row with more notes than the page can take is not
;; split further (the first row of an empty page is always taken).
;;
;; A note's height is that of its definition's rows in the layout window
;; (the units of `pagination-heights'), the blank lines between definitions
;; counting `pagination-footnotes-blank-px' each (they are meant to be
;; hidden or shrunk in the footnote window).  The index (section, definition
;; and first-reference positions) is rebuilt after a change of the text.
;;
;; Turn the feature on in a buffer with `pagination-footnotes-enable', which
;; sets the hooks of `pagination' and `pagination-heights'.  Without a
;; trailing section nothing changes.

;;; Code:

(require 'cl-lib)
(require 'pagination)
(require 'pagination-heights)

(defvar org-footnote-section)
(defvar pagination-end-function)
(defvar pagination-position-function)
(defvar pagination-footnotes--win)

(defcustom pagination-footnotes-separator-px 12
  "Height in pixels of the separator above a page's footnotes.
The footnote window's header line: some space, a one pixel rule, and a
little space before the first note.  Its minimum is that of the
`header-line' face's font, so keep it at 6 or more."
  :type 'integer :group 'pagination-heights)

(defcustom pagination-footnotes-blank-px 0
  "Height in pixels counted for each blank line between footnote definitions."
  :type 'integer :group 'pagination-heights)

;;;; Index

(defvar-local pagination-footnotes--index nil
  "(TICK BODY-END POSV DEFV NDEFS REFV) of the buffer, or nil.
POSV is the vector of the positions of first references, in order;
DEFV the vector of the same length of definition indexes; NDEFS the
number of definitions; BODY-END where the footnote section starts; REFV
the vector, by definition index, of the position of its first reference
\(nil for a note that is not referenced).")

(defvar-local pagination-footnotes--defs nil
  "Vector of the definitions' start positions, valid with the index.")

(defvar-local pagination-footnotes--memo nil
  "(KEY . VECTOR): the notes' heights for KEY (tick, width, signature gen).")

(defun pagination-footnotes--section-start ()
  "Start of the trailing footnote section, or nil.  The buffer is widened."
  (when (and (boundp 'org-footnote-section) (stringp org-footnote-section))
    (save-excursion
      (let ((case-fold-search nil)
            (re (format "^\\*+ %s[ \t]*$" (regexp-quote org-footnote-section))))
        (goto-char (point-max))
        (when (re-search-backward re nil t)
          (let ((s (match-beginning 0)))
            ;; It must be the last heading.
            (goto-char (match-end 0))
            (and (not (re-search-forward "^\\*+ " nil t)) s)))))))

(defun pagination-footnotes--build ()
  "Build the index of the widened buffer; return it (nil without a section)."
  (save-excursion
    (let ((sec (pagination-footnotes--section-start)))
      (when sec
        (let ((case-fold-search nil) (labels (make-hash-table :test #'equal))
              (defs nil) (n 0) posl defl)
          (goto-char sec)
          (while (re-search-forward "^\\[fn:\\([^]:\n]+\\)\\]" nil t)
            (unless (gethash (match-string 1) labels)
              (puthash (match-string 1) n labels)
              (push (match-beginning 0) defs)
              (setq n (1+ n))))
          (when (> n 0)
            (let ((seen (make-hash-table :test #'equal)))
              (goto-char (point-min))
              (while (re-search-forward "\\[fn:\\([^]:\n]+\\)\\]" sec t)
                (let ((lab (match-string 1)) (b (match-beginning 0)))
                  (when (and (not (eq b (line-beginning-position)))
                             (gethash lab labels) (not (gethash lab seen)))
                    (puthash lab t seen)
                    (push b posl)
                    (push (gethash lab labels) defl)))))
            (setq pagination-footnotes--defs (vconcat (nreverse defs)))
            (let ((posv (vconcat (nreverse posl)))
                  (defv (vconcat (nreverse defl)))
                  (refv (make-vector n nil)))
              (dotimes (i (length posv))
                (aset refv (aref defv i) (aref posv i)))
              (list (buffer-chars-modified-tick) sec posv defv n refv))))))))

(defun pagination-footnotes--ensure ()
  "Return the index of the current buffer, rebuilt if the text changed."
  (save-restriction
    (widen)
    (unless (and pagination-footnotes--index
                 (eql (car pagination-footnotes--index)
                      (buffer-chars-modified-tick)))
      (setq pagination-footnotes--index
            (or (pagination-footnotes--build)
                (list (buffer-chars-modified-tick) nil [] [] 0 []))))
    pagination-footnotes--index))

(defun pagination-footnotes-body-end ()
  "End of the paginated text: the start of the footnote section, or nil."
  (nth 1 (pagination-footnotes--ensure)))

;;;; Heights

(defun pagination-footnotes--note-rows (win j)
  "Rows of the note with definition index J, laid out in WIN: (STARTS PXS TOTAL).
STARTS and PXS are vectors: the start position and the height of each row;
TOTAL is their sum.  Blank lines between notes have no row; their
`pagination-footnotes-blank-px' (if any) is added to the row before."
  (let* ((idx (pagination-footnotes--ensure))
         (key (list (car idx) (pagination-heights--width win)
                    pagination-heights--sig-gen))
         (memo (if (equal (car pagination-footnotes--memo) key)
                   (cdr pagination-footnotes--memo)
                 (let ((v (make-vector (nth 4 idx) nil)))
                   (setq pagination-footnotes--memo (cons key v))
                   v))))
    (or (aref memo j)
        (aset memo j
              (let* ((bol (aref pagination-footnotes--defs j))
                     (end (if (< (1+ j) (nth 4 idx))
                              (aref pagination-footnotes--defs (1+ j))
                            (point-max)))
                     starts pxs)
                (while (< bol end)
                  (pcase-let ((`(,len ,_m ,n ,hs ,offs)
                               (pagination-heights--unit win bol)))
                    (if (eq (char-after bol) ?\n)
                        (when pxs (cl-incf (car pxs) pagination-footnotes-blank-px))
                      (dotimes (i n)
                        (push (pagination-heights--row-start bol offs i) starts)
                        (push (pagination-heights--hs-ref hs i) pxs)))
                    (setq bol (+ bol (max 1 len)))))
                (let ((pv (vconcat (nreverse pxs))))
                  (list (vconcat (nreverse starts)) pv (cl-reduce #'+ pv))))))))

(defun pagination-footnotes--note-px (win j)
  "Height in pixels of the note with definition index J, laid out in WIN."
  (nth 2 (pagination-footnotes--note-rows win j)))

(defun pagination-footnotes--first (posv beg)
  "Index of the first element of the vector POSV that is >= BEG."
  (let ((lo 0) (hi (length posv)))
    (while (< lo hi)
      (let ((mid (/ (+ lo hi) 2)))
        (if (< (aref posv mid) beg) (setq lo (1+ mid)) (setq hi mid))))
    lo))

(defun pagination-footnotes-notes (beg end)
  "Definition indexes of the notes first referenced in BEG..END, in order."
  (let* ((idx (pagination-footnotes--ensure))
         (posv (nth 2 idx)) (defv (nth 3 idx))
         (i (pagination-footnotes--first posv beg)) out)
    (while (and (< i (length posv)) (< (aref posv i) end))
      (push (aref defv i) out)
      (setq i (1+ i)))
    (nreverse out)))

(defun pagination-footnotes-note-start (j)
  "Start of the definition with index J (see `pagination-footnotes-notes')."
  (pagination-footnotes--ensure)
  (aref pagination-footnotes--defs j))

(defun pagination-footnotes-note-at (pos)
  "Index of the definition whose text holds POS, or nil.
nil before the first definition (the section heading) and in the body."
  (let* ((idx (pagination-footnotes--ensure))
         (be (nth 1 idx)))
    (when (and be (>= pos be) (> (nth 4 idx) 0)
               (>= pos (aref pagination-footnotes--defs 0)))
      (let ((lo 0) (hi (1- (nth 4 idx))))
        (while (< lo hi)
          (let ((mid (/ (+ lo hi 1) 2)))
            (if (<= (aref pagination-footnotes--defs mid) pos)
                (setq lo mid)
              (setq hi (1- mid)))))
        lo))))

(defun pagination-footnotes-ref-position (pos)
  "Position on the page that shows POS, a place in a note, or nil.
Suitable as `pagination-position-function'.  A note is shown on the page
of its first reference, and on the pages after it as far as it continues
\(see `pagination-footnotes--page-out'); the position returned is the
start of that page."
  (let ((j (pagination-footnotes-note-at pos)))
    (when j
      (let ((ref (aref (nth 5 (pagination-footnotes--ensure)) j))
            (table (pagination-table (current-buffer))))
        (if (not (and ref table (window-live-p pagination-footnotes--win)))
            ref
          (let ((p (pagination-page-at table ref)) (more t))
            (while (and more (< (1+ p) (pagination-count table)))
              (let ((out (pagination-footnotes--page-out (pagination-start table p))))
                (if (and (consp out)
                         (>= pos (pagination-footnotes--cursor-start
                                  pagination-footnotes--win out)))
                    (setq p (1+ p))
                  (setq more nil))))
            (pagination-start table p)))))))

(defun pagination-footnotes-contiguous-p (notes)
  "Non-nil if NOTES, definition indexes in order, are consecutive.
A page's notes are shown as one run of the section, from the first one's
definition, so they must be consecutive: the section in the order of the
first references (what `org-footnote-normalize' writes)."
  (cl-loop for (a b) on notes while b always (= b (1+ a))))

;;;; Notes that continue on the next page
;;
;; A page's zone shows, in section order, the part of a note that the
;; previous page could not hold (the CARRY), then the notes first referenced
;; on the page; the last of them can be cut at a row, and the rest is the
;; carry of the next page.  A cursor (J . R) names a place: row R of note J.
;;
;; What a page passes on is decided when the page is fitted
;; (`pagination-footnotes--after-page'), and kept by page start: CARRY-IN
;; (what enters the page) and CARRY-OUT (what leaves it).  The tables are
;; dropped when the text changes; they are then derived again, page by page
;; from the page table (`pagination-footnotes--derive-in'), or made again
;; as the pages are fitted in order.

(define-obsolete-variable-alias 'pagination-footnotes-min-rows
  'pagination-footnotes-split "2026-12-22")

(defcustom pagination-footnotes-split nil
  "Non-nil: a note that does not fit its page continues on the next one.
A note stays whole on the page of its reference as long as the page keeps
`pagination-footnotes-min-body-rows' rows of text; only a note (or the
notes of a page) that would take more than the rest is cut, at a row, and
its remaining rows lead the notes of the next page.  Nil: a note is never
cut, a page makes room for all of it.

Off by default: editing a note whose rows are on two pages, and scrolling,
crashed Emacs 30.2 (pgtk) in a test harness and in live use (see
AGENTS-recycler.md, \"Notes that continue on the next page\")."
  :type 'boolean :group 'pagination-heights)

(defcustom pagination-footnotes-min-body-rows 3
  "Rows of text a page keeps, whatever its footnotes need.
Only with `pagination-footnotes-split'.  A page whose notes take more than
the rest of it shows what fits of them; the rest goes on the next page.
Pages that are mostly notes (a dissertation) want a small number, 2 or 3."
  :type 'integer :group 'pagination-heights)

(defun pagination-footnotes--min-body-rows ()
  "The rows a page keeps for its text (`pagination-heights-min-body-rows')."
  (if pagination-footnotes-split pagination-footnotes-min-body-rows 0))

(defvar-local pagination-footnotes--win nil
  "The layout window last used, for deriving what the table does not hold.")

(defvar-local pagination-footnotes--bound nil
  "The page budget in pixels the last page was fitted with.")

(defvar-local pagination-footnotes--carry nil
  "(KEY INS OUTS): hash tables page start -> carry in, and -> carry out.")

(defun pagination-footnotes--tables ()
  "Return (KEY INS OUTS), dropped if the text or the layout changed."
  (let ((key (list (buffer-chars-modified-tick) face-extra--layout-gen
                   (and (window-live-p pagination-footnotes--win)
                        (pagination-heights--width pagination-footnotes--win)))))
    (unless (equal (car pagination-footnotes--carry) key)
      (setq pagination-footnotes--carry
            (list key (make-hash-table :test #'eql) (make-hash-table :test #'eql))))
    pagination-footnotes--carry))

(defun pagination-footnotes--cursor-start (win cursor)
  "Start position of the row CURSOR (J . R) names, laid out in WIN."
  (aref (car (pagination-footnotes--note-rows win (car cursor))) (cdr cursor)))

(defun pagination-footnotes--carry-notes (carry notes end)
  "Definition indexes of the notes the carry stands for, in order.
The carry cursor (J . R) names the first row not shown yet; the notes after
J that no earlier page showed (all the notes referenced before the page's
own NOTES, or before END if it has none) follow it whole.  Nil without CARRY."
  (when carry
    (let* ((idx (pagination-footnotes--ensure))
           (last (if notes
                     (1- (car notes))
                   (let ((k (pagination-footnotes--first (nth 2 idx) end)))
                     (if (> k 0) (aref (nth 3 idx) (1- k)) (car carry))))))
      (number-sequence (car carry) (max (car carry) last)))))

(defun pagination-footnotes--rows (win carry notes end)
  "List the rows of a zone: (J R START PX), from CARRY, then NOTES, in order.
END is the end of the page (see `pagination-footnotes--carry-notes')."
  (let (out)
    (dolist (j (delete-dups
                (append (pagination-footnotes--carry-notes carry notes end)
                        notes)))
      (pcase-let ((`(,starts ,pxs ,_t) (pagination-footnotes--note-rows win j)))
        (cl-loop for r from (if (and carry (eql j (car carry))) (cdr carry) 0)
                 below (length pxs)
                 do (push (list j r (aref starts r) (aref pxs r)) out))))
    (nreverse out)))

(defun pagination-footnotes--layout (win carry notes room until end)
  "Return (WSTART ZONE CUT STOP) for a zone made of CARRY and NOTES, in WIN.
The rows are taken in order.  With UNTIL (a cursor), they stop there; else
when the next one would not fit ROOM pixels (the separator counts), but
the first row is always taken.  WSTART is the first row's start, ZONE the
separator and the rows' height (nil with no row).  CUT is where the next
page continues, or nil; a cut at the start of a note first referenced at or
after END is not a cut (that note is its page's own).  STOP is the position
where the zone's text ends: the start of the first row not taken, else the
start of the definition after the last note taken, else the end of the
buffer.  Not a nil WSTART without rows."
  (let ((rows (pagination-footnotes--rows win carry notes end))
        (sep pagination-footnotes-separator-px)
        (acc 0) (n 0) wstart cut stop last)
    (catch 'stop
      (dolist (r rows)
        (pcase-let ((`(,j ,ri ,start ,px) r))
          (when (and until (eql j (car until)) (eql ri (cdr until)))
            (setq cut until stop start) (throw 'stop nil))
          (when (and (null until) (> n 0) room pagination-footnotes-split
                     (> (+ sep acc px) room))
            (setq cut (cons j ri) stop start) (throw 'stop nil))
          (unless wstart (setq wstart start))
          (setq acc (+ acc px) n (1+ n) last j))))
    (unless stop
      (setq stop (let ((idx (pagination-footnotes--ensure)))
                   (if (and last (< (1+ last) (nth 4 idx)))
                       (aref pagination-footnotes--defs (1+ last))
                     (point-max)))))
    (when (and cut end (eql (cdr cut) 0)
               (let ((ref (aref (nth 5 (pagination-footnotes--ensure)) (car cut))))
                 (and ref (>= ref end))))
      (setq cut nil))
    (and (> n 0) (list wstart (+ sep acc) cut stop))))

(defun pagination-footnotes--page-in (start)
  "Cursor where the notes shown on the page starting at START begin, or nil.
That is what the previous page passed on."
  (pcase-let ((`(,_k ,ins ,_o) (pagination-footnotes--tables)))
    (let ((v (gethash start ins 'unset)))
      (if (not (eq v 'unset))
          v
        (let ((d (pagination-footnotes--derive-in start)))
          (unless (eq d 'unknown) (puthash start d ins))
          (and (not (eq d 'unknown)) d))))))

(defun pagination-footnotes--page-out (start)
  "Cursor where the notes shown on the page starting at START leave off.
`unknown' when it cannot be told (the table has no height for the page)."
  (pcase-let ((`(,_k ,_i ,outs) (pagination-footnotes--tables)))
    (let ((v (gethash start outs 'unset)))
      (if (not (eq v 'unset))
          v
        (let* ((table (pagination-table (current-buffer)))
               (k (and table (pagination-page-at table start))))
          (if (and k (< (1+ k) (pagination-count table))
                   (= (pagination-start table k) start))
              (progn (pagination-footnotes--derive-in (pagination-start table (1+ k)))
                     (gethash start outs 'unknown))
            'unknown))))))

(defun pagination-footnotes--derive-in (start)
  "Work out the carry into the page of the table that starts at START.
Walks the pages before it, from the nearest one whose carry out is known,
with the table's heights.  Returns `unknown' if a height is missing.  The
carries found on the way are kept."
  (pcase-let* ((`(,_k ,ins ,outs) (pagination-footnotes--tables))
               (table (pagination-table (current-buffer)))
               (win pagination-footnotes--win)
               (bound pagination-footnotes--bound)
               (k (and table (pagination-page-at table start))))
    (cond
     ((not (and table (window-live-p win) bound
                (= (pagination-start table k) start)))
      (if (and table k (= k 0)) nil 'unknown))
     ((= k 0) nil)
     (t
      (let ((m (1- k)) (in nil) (ok t))
        (while (and (>= m 0)
                    (eq (gethash (pagination-start table m) outs 'unset) 'unset))
          (setq m (1- m)))
        (setq in (and (>= m 0) (gethash (pagination-start table m) outs)))
        (cl-loop
         for i from (1+ m) below k
         while ok
         do (let* ((s (pagination-start table i))
                   (h (pagination-height table i)))
              (if (null h)
                  (setq ok nil)
                (let* ((e (pagination-end table i))
                       (notes (pagination-footnotes-notes s e))
                       (lay (pagination-footnotes--layout
                             win in notes (- bound h) nil e))
                       (out (nth 2 lay)))
                  (puthash s in ins)
                  (puthash s out outs)
                  (setq in out)))))
        (if ok in 'unknown))))))

(defun pagination-footnotes--after-page (win start next height bound)
  "`pagination-heights-after-page-function': record the carry of a fitted page.
The page starting at START took HEIGHT px of its BOUND for rows and ends
at NEXT (nil: the last page).  What its zone could not hold becomes the
carry into NEXT."
  (setq pagination-footnotes--win win pagination-footnotes--bound bound)
  (pcase-let ((`(,_k ,ins ,outs) (pagination-footnotes--tables)))
    (let* ((end (or next (pagination-footnotes-body-end) (point-max)))
           (in (pagination-footnotes--page-in start))
           (notes (pagination-footnotes-notes start end))
           (lay (pagination-footnotes--layout win in notes (- bound height) nil end))
           (out (and next (nth 2 lay))))
      (puthash start out outs)
      (when next (puthash next out ins)))))

(defun pagination-footnotes-zone (win beg end)
  "Least pixels the notes of the page BEG..END need at its bottom.
For fitting: the separator, what the previous page passed on, and the
notes first referenced in BEG..END, all of them whole (the fit limits this
to what the page can spare, `pagination-heights-min-body-rows'; the rows
that do not fit become the carry of the next page).  0 with nothing to
show.  Laid out in WIN."
  (setq pagination-footnotes--win win)
  (let* ((carry (pagination-footnotes--page-in beg))
         (notes (pagination-footnotes-notes beg end)))
    (if (and (null carry) (null notes))
        0
      (let ((acc 0))
        (dolist (j (pagination-footnotes--carry-notes carry notes end))
          (if (eql j (car carry))
              (let ((pxs (nth 1 (pagination-footnotes--note-rows win j))))
                (cl-loop for r from (cdr carry) below (length pxs)
                         do (cl-incf acc (aref pxs r))))
            (cl-incf acc (pagination-footnotes--note-px win j))))
        (dolist (j notes)
          (cl-incf acc (pagination-footnotes--note-px win j)))
        (+ pagination-footnotes-separator-px acc)))))

(defun pagination-footnotes-spec (win start end &optional bound height)
  "Return (WSTART ZONE STOP) for the footnote window of the page START..END.
Nil if the page has no notes.
WSTART is where the window starts (the carry's row, or the first note's
definition), ZONE the pixel height of the zone, separator included, STOP
where the text of the zone ends (what follows belongs to other pages).  The
rows are those up to the carry out of the page as the fit recorded it;
if that is not known, as many as fit what the page's budget BOUND leaves
besides its rows' HEIGHT (all of them if those are nil).
Returns (`not-consecutive' NOTES) when the notes are not consecutive in
the section."
  (setq pagination-footnotes--win win)
  (when bound (setq pagination-footnotes--bound bound))
  (let ((room (and bound height (- bound height))))
    (pagination-footnotes--spec win start end room)))

(defun pagination-footnotes--spec (win start end room)
  "Do the work of `pagination-footnotes-spec' (ROOM: px left by the rows)."
  (let* ((in (pagination-footnotes--page-in start))
         (notes (pagination-footnotes-notes start end)))
    (when (or in notes)
      (if (not (pagination-footnotes-contiguous-p
                (append (pagination-footnotes--carry-notes in notes end) notes)))
          (list 'not-consecutive
                (append (pagination-footnotes--carry-notes in notes end) notes))
        (let* ((out (pagination-footnotes--page-out start))
               (lay (if (eq out 'unknown)
                        (pagination-footnotes--layout win in notes room nil end)
                      (pagination-footnotes--layout win in notes nil out end))))
          (and lay (list (nth 0 lay) (nth 1 lay) (nth 3 lay))))))))

;;;; Switch

(defun pagination-footnotes-active-p ()
  "Non-nil if this buffer has footnote costs turned on and a footnote section."
  (and (eq pagination-heights-zone-function #'pagination-footnotes-zone)
       (pagination-footnotes-body-end)
       t))

(defun pagination-footnotes-enable ()
  "Make page fitting in this buffer reserve room for footnotes."
  (setq-local pagination-heights-zone-function #'pagination-footnotes-zone
              pagination-heights-after-page-function #'pagination-footnotes--after-page
              pagination-heights-min-body-rows #'pagination-footnotes--min-body-rows
              pagination-heights-end-function #'pagination-footnotes-body-end
              pagination-end-function #'pagination-footnotes-body-end
              pagination-position-function #'pagination-footnotes-ref-position))

(defun pagination-footnotes-disable ()
  "Stop reserving room for footnotes in this buffer."
  (when (eq pagination-heights-zone-function #'pagination-footnotes-zone)
    (kill-local-variable 'pagination-heights-zone-function)
    (kill-local-variable 'pagination-heights-after-page-function)
    (kill-local-variable 'pagination-heights-min-body-rows)
    (kill-local-variable 'pagination-heights-end-function)
    (kill-local-variable 'pagination-end-function)
    (kill-local-variable 'pagination-position-function))
  (setq pagination-footnotes--index nil pagination-footnotes--memo nil
        pagination-footnotes--carry nil))

(provide 'pagination-footnotes)
;;; pagination-footnotes.el ends here
