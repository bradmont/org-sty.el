;;; pagination.el --- Page table for paginated views of a buffer  -*- lexical-binding: t; -*-

;; Author: Brad
;; Keywords: wp, text
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (cl-lib "0.5") (face-extra "0.1.0"))

;;; Commentary:

;; The page table of a buffer: where each page starts, how tall it is, how
;; many rows it holds, and how much of the table is exact.  Views (the
;; recycler view, a page counter, an exporter) read the table through the
;; `pagination-' API; nothing else owns this state.
;;
;; What the table knows
;; --------------------
;; Pages are numbered from 0.  `starts' holds a buffer position per page.
;; The first `valid' starts are exact: the page before each was fitted by
;; a measurement.  The last of them is the FRONTIER: its own page has not
;; been fitted yet.  Starts after it are the TAIL, either estimates from
;; the average page length (`pagination-extend-estimates') or, after an
;; edit in a complete pagination, the old exact starts shifted with the
;; text (`tail-exact'), which an exact fit can rejoin.
;;
;; How pages get measured
;; ----------------------
;; The table does not measure.  Two things feed it:
;;
;; - A caller that fits the frontier page itself and hands the result to
;;   `pagination-record-fit' (the recycler view's narrowed fitter).
;; - OBSERVATION: `pagination-mode' registers an observer with face-extra
;;   (Section 8c there).  After a redisplay it reads the rows of the page
;;   windows the owner lists (`pagination-windows-function') and applies
;;   them with `pagination-observe-fit': a displayed frontier page becomes
;;   exact, a displayed exact page whose end differs from the next recorded
;;   start corrects that start and moves the frontier back.  The corrected
;;   page's neighbour redisplays and is read in turn: a cascade of one
;;   page per cycle, over displayed pages only.
;;
;; Fitting off screen, scheduling of fits and display stay with the owner;
;; this file has no windows of its own.  Its only timer is face-extra's
;; idle-0 observation timer.
;;
;; Planned (not here yet): break events (form feed, break hints), a
;; measuring frame, page styles and areas.  `pagination-style' and
;; `pagination-areas' exist so callers need not change when those arrive;
;; they return constants for now.

;;; Code:

(require 'cl-lib)
(require 'face-extra)

(defconst pagination--backflow-chars 600
  "Characters before a page start within which an edit also redoes the page before.
A word edited near the top of a page can flow back onto the previous
page, so the frontier moves back one more page.")

(defvar pagination-changed-hook nil
  "Abnormal hook run when pages change.
Called with two arguments: the table and the index of the first page
whose start, height or row count changed.")

(cl-defstruct (pagination-table
               (:constructor pagination--make-table)
               (:copier nil)
               (:conc-name pagination--t-))
  "Page table of a buffer; use the `pagination-' functions."
  buffer                                ; the buffer paginated
  starts heights rows row-sums          ; parallel vectors, equal length
  (valid 0)                             ; number of exact leading starts
  complete                              ; non-nil if every page is exact
  tail-exact                            ; tail is the old exact tail, shifted
  (dirty-hi 0)                          ; end of the edited text, for rejoin
  anchor                                ; an estimated start to keep, or nil
  (pitch 0)                             ; pixel distance between page tops
  tops tops-key                         ; prefix sums, rebuilt on demand
  (style 'default) areas                ; constants until styles exist
  lazy)                                 ; non-nil: estimates are displayed and
                                        ; corrected by observation

;;;; Construction and reading

(defun pagination-make (buffer)
  "Return a new page table for BUFFER, with a single unfitted page."
  (let ((table (pagination--make-table :buffer buffer)))
    (pagination-reset table)
    table))

(defun pagination-buffer (table)
  "Return the buffer TABLE paginates."
  (pagination--t-buffer table))

(defvar-local pagination-end-function nil
  "Function returning where the paginated text ends, or nil for the buffer's end.
Called with no arguments in the paginated buffer, widened.  Text after
that position belongs to no page (a trailing footnote section, say).")

(defun pagination--doc-end (table)
  "Return the end of the paginated text of TABLE's buffer, narrowed or not."
  (with-current-buffer (pagination--t-buffer table)
    (save-restriction
      (widen)
      (or (and pagination-end-function (funcall pagination-end-function))
          (point-max)))))

(defun pagination-count (table)
  "Return the number of pages in TABLE, exact or estimated."
  (length (pagination--t-starts table)))

(defun pagination-start (table page)
  "Return the start position of PAGE in TABLE."
  (aref (pagination--t-starts table) page))

(defun pagination-end (table page)
  "Return the end of PAGE in TABLE: the next start, or the end of the buffer."
  (if (< (1+ page) (pagination-count table))
      (aref (pagination--t-starts table) (1+ page))
    (pagination--doc-end table)))

(defun pagination-height (table page)
  "Return the pixel height of the lines on PAGE, or nil if not fitted."
  (aref (pagination--t-heights table) page))

(defun pagination-scale-heights (table ratio)
  "Multiply the pixel heights recorded in TABLE by RATIO (a text scale change).
Starts and row counts are kept: scaling the text and the page alike
does not move a page break, so only the pixel figures change.  They are
read again when a page is next displayed and observed."
  (let ((h (pagination--t-heights table))
        (s (pagination--t-row-sums table)))
    (dotimes (i (length h))
      (when (aref h i) (aset h i (round (* ratio (aref h i))))))
    (dotimes (i (length s))
      (when (and (numberp (aref s i)) (> (aref s i) 0))
        (aset s i (round (* ratio (aref s i))))))))

(defun pagination-rows (table page)
  "Return the number of visual lines on PAGE, 0 if not fitted."
  (aref (pagination--t-rows table) page))

(defun pagination-row-sum (table page)
  "Return the summed heights of PAGE's lines, 0 if not fitted."
  (aref (pagination--t-row-sums table) page))

(defun pagination-valid (table)
  "Return the number of exact leading page starts in TABLE."
  (pagination--t-valid table))

(defun pagination-frontier-start (table)
  "Return the start of TABLE's frontier page, the first one not fitted."
  (aref (pagination--t-starts table) (1- (pagination--t-valid table))))

(defun pagination-complete-p (table)
  "Return non-nil if every page of TABLE is exact."
  (pagination--t-complete table))

(defun pagination-tail-exact-p (table)
  "Return non-nil if TABLE's tail is the old exact tail, shifted by edits."
  (pagination--t-tail-exact table))

(defun pagination-exact-p (table page)
  "Return non-nil if the start of PAGE in TABLE is exact."
  (< page (pagination--t-valid table)))

(defun pagination-style (_table _page)
  "Return the page style of PAGE (a constant for now)."
  'default)

(defun pagination-areas (_table _page)
  "Return the text areas of PAGE (none described yet)."
  nil)

(defun pagination-anchor (table)
  "Return the estimated start TABLE keeps among its estimates, or nil."
  (pagination--t-anchor table))

(defun pagination-lazy-p (table)
  "Return non-nil if TABLE is lazy: its estimated starts are displayed.
In a lazy table the starts after the frontier come from an estimate of
the row heights (`pagination-estimate-function') and are not fitted in
advance.  A displayed page past the frontier is observed all the same:
when it ends elsewhere than the next start says, that start is replaced
by where it ended and the estimates after it are made again from there
\(`pagination-observe-fit').  `pagination-valid' then only counts the
starts checked in order from the first page."
  (pagination--t-lazy table))

(defun pagination-set-lazy (table flag)
  "Make TABLE lazy (see `pagination-lazy-p') if FLAG is non-nil, else not."
  (setf (pagination--t-lazy table) (and flag t)))

(defun pagination-forget-metrics (table page)
  "Forget the row count and height of PAGE in TABLE, which are now unknown.
For a page whose text changed: a view that sizes its window to the page's
height would otherwise show it a row short and never see the row that
the change made room for."
  (when (< -1 page (pagination-count table))
    (aset (pagination--t-rows table) page 0)
    (aset (pagination--t-heights table) page nil)
    (aset (pagination--t-row-sums table) page 0)
    (run-hook-with-args 'pagination-changed-hook table page)))

(defun pagination-set-anchor (table pos)
  "Ask TABLE to keep an estimated page start at POS, or nil for none.
It takes effect at the next `pagination-extend-estimates'."
  (setf (pagination--t-anchor table) pos))

(defvar-local pagination-position-function nil
  "Function mapping a position outside the pages to one on a page, or nil.
Called by `pagination-page-at' in the paginated buffer with POS; returns the
position whose page POS belongs to, or nil (then POS is used as it is).  For
text that no page holds but a page shows, such as a footnote in the
trailing section, which belongs to the page of its first reference.")

(defun pagination-page-at (table pos)
  "Return the index of the last page of TABLE whose start is at or before POS.
A POS that `pagination-position-function' maps is replaced by its image."
  (let* ((starts (pagination--t-starts table))
         (fn (buffer-local-value 'pagination-position-function
                                 (pagination--t-buffer table)))
         (pos (or (and fn (with-current-buffer (pagination--t-buffer table)
                            (funcall fn pos)))
                  pos))
         (lo 0) (hi (1- (length starts))))
    (while (< lo hi)
      (let ((mid (/ (+ lo hi 1) 2)))
        (if (<= (aref starts mid) pos)
            (setq lo mid)
          (setq hi (1- mid)))))
    lo))

;;;; Page tops

(defun pagination-set-pitch (table pitch)
  "Set the pixel distance between the tops of consecutive pages to PITCH."
  (setf (pagination--t-pitch table) pitch))

(defun pagination--tops (table)
  "Return TABLE's vector of page tops, rebuilding it if it is stale."
  (let ((key (cons (pagination-count table) (pagination--t-pitch table))))
    (unless (equal key (pagination--t-tops-key table))
      (let* ((n (car key)) (pitch (cdr key)) (v (make-vector n 0)))
        (dotimes (i n) (aset v i (* i pitch)))
        (setf (pagination--t-tops table) v
              (pagination--t-tops-key table) key)))
    (pagination--t-tops table)))

(defun pagination-top (table page)
  "Return the pixel offset of the top of PAGE from the top of the pages."
  (aref (pagination--tops table) page))

(defun pagination-page-at-top (table y)
  "Return the last page whose top is at or above pixel offset Y, or -1.
-1 means Y is above the first page."
  (let* ((tops (pagination--tops table))
         (lo -1) (hi (1- (length tops))))
    (while (< lo hi)
      (let ((mid (/ (+ lo hi 1) 2)))
        (if (<= (aref tops mid) y)
            (setq lo mid)
          (setq hi (1- mid)))))
    lo))

;;;; Changing the table

(defun pagination-reset (table)
  "Forget all pages of TABLE but the first, which is not fitted yet."
  (let ((s0 (with-current-buffer (pagination--t-buffer table)
              (save-restriction (widen) (point-min)))))
    (setf (pagination--t-starts table) (vector s0)
          (pagination--t-heights table) (vector nil)
          (pagination--t-rows table) (vector 0)
          (pagination--t-row-sums table) (vector 0)
          (pagination--t-valid table) 1
          (pagination--t-complete table) nil
          (pagination--t-tail-exact table) nil
          (pagination--t-dirty-hi table) 0
          (pagination--t-anchor table) nil)
    (run-hook-with-args 'pagination-changed-hook table 0)))

(defun pagination--install (table v lines h sum end tidx)
  "Record the fit of page V-1 (index) in TABLE and rebuild its vectors.
LINES, H and SUM are its line count, height and summed line heights.
END, if non-nil, is the exact start of the next page.  The tail kept is
the old entries from index TIDX on (none if nil)."
  (let* ((starts (pagination--t-starts table))
         (n (length starts)))
    (cl-flet ((build (vec value next-value)
                (vconcat (cl-subseq vec 0 (1- v))
                         (vector value)
                         (and end (vector next-value))
                         (and tidx (< tidx n) (cl-subseq vec tidx)))))
      (setf (pagination--t-heights table)
            (build (pagination--t-heights table) h nil)
            (pagination--t-rows table)
            (build (pagination--t-rows table) lines 0)
            (pagination--t-row-sums table)
            (build (pagination--t-row-sums table) sum 0)
            (pagination--t-starts table)
            (vconcat (cl-subseq starts 0 v)
                     (and end (vector end))
                     (and tidx (< tidx n) (cl-subseq starts tidx)))))))

(defvar-local pagination-estimate-function nil
  "Function that estimates page starts from row heights, or nil.
Called by `pagination-extend-estimates' in the paginated buffer with the
table, the start of the frontier page and the end of the buffer.  Returns
\(STARTS . COMPLETE): STARTS is a list of increasing positions, the starts
of the pages after the frontier page, as far as it could estimate them (it
may stop early, when out of time); COMPLETE is non-nil if it reached the
end of the buffer.  What it leaves is estimated from the average page
length, starting from its last position.  The owner of the views sets it
\(see `pagination-heights-estimate-starts').")

(defun pagination-extend-estimates (table &optional from)
  "Replace everything after TABLE's frontier with estimated page starts.
The first estimates are those of `pagination-estimate-function', if set.
The rest is the average length of the pages fitted so far, each start
moved back to the start of its logical line.  The anchor, if set and
still ahead of the frontier, is kept as one of the starts, replacing the
estimates within half an average page of it; otherwise it is dropped.
FROM, a page index, replaces the frontier: the starts up to FROM are
kept and those after it estimated from its start (used by a lazy table,
see `pagination-lazy-p', which keeps the row count and height of a page
whose start did not change)."
  (let* ((starts (pagination--t-starts table))
         (v (if from (1+ from) (pagination--t-valid table)))
         (s0 (aref starts 0))
         (frontier (aref starts (1- v)))
         (pmax (pagination--doc-end table))
         ;; The average page length: of the pages before the frontier, or,
         ;; when they are too few to say (a lazy table estimated from its
         ;; first page), of the starts the table had.
         (avg (max 1.0 (if (and (pagination--t-lazy table) (< v 4)
                                (> (length starts) 2))
                           (/ (float (- (aref starts (1- (length starts))) s0))
                              (1- (length starts)))
                         (/ (float (- frontier s0)) (max 1 (1- v))))))
         (old (and (pagination--t-lazy table)
                   (let ((h (make-hash-table :test #'eql)))
                     (cl-loop for i from v below (length starts)
                              do (puthash (aref starts i)
                                          (list (aref (pagination--t-heights table) i)
                                                (aref (pagination--t-rows table) i)
                                                (aref (pagination--t-row-sums table) i))
                                          h))
                     h)))
         (anchor (pagination--t-anchor table))
         (est nil)
         (complete nil)
         (base frontier))
    (with-current-buffer (pagination--t-buffer table)
      (when pagination-estimate-function
        (let ((r (ignore-errors
                   (funcall pagination-estimate-function table frontier pmax))))
          (setq complete (cdr-safe r))
          ;; Keep only increasing starts inside the buffer.
          (let ((prev frontier) ok)
            (dolist (s (car-safe r))
              (when (and (> s prev) (< s pmax)) (push s ok) (setq prev s)))
            (setq est (nreverse ok))))
        (when est (setq base (car (last est)))))
      (let* ((k (if complete 0 (max 0 (1- (ceiling (- pmax base) avg)))))
             (prev base)
             (more nil))
        (save-excursion
          (save-restriction
            (widen)
            (dotimes (i k)
              (goto-char (min pmax (round (+ base (* (1+ i) avg)))))
              (let ((b (line-beginning-position)))
                (when (and (> b prev) (< b pmax))
                  (push b more)
                  (setq prev b))))))
        (setq est (append est (nreverse more)))))
    (when anchor
      (if (and (> anchor frontier) (< anchor pmax))
          (setq est (sort (cons anchor
                                (cl-remove-if
                                 (lambda (s) (< (abs (- s anchor)) (/ avg 2)))
                                 est))
                          #'<))
        (setf (pagination--t-anchor table) nil)))
    (let* ((m (length est))
           (kept (mapcar (lambda (s) (and old (gethash s old))) est)))
      (setf (pagination--t-starts table)
            (vconcat (cl-subseq starts 0 v) est)
            (pagination--t-heights table)
            (vconcat (cl-subseq (pagination--t-heights table) 0 v)
                     (if old (mapcar #'car kept) (make-vector m nil)))
            (pagination--t-rows table)
            (vconcat (cl-subseq (pagination--t-rows table) 0 v)
                     (if old (mapcar (lambda (k) (or (nth 1 k) 0)) kept)
                       (make-vector m 0)))
            (pagination--t-row-sums table)
            (vconcat (cl-subseq (pagination--t-row-sums table) 0 v)
                     (if old (mapcar (lambda (k) (or (nth 2 k) 0)) kept)
                       (make-vector m 0)))))
    (run-hook-with-args 'pagination-changed-hook table v)))

(defun pagination--complete (table v)
  "Mark TABLE complete with V exact starts."
  (setf (pagination--t-valid table) v
        (pagination--t-complete table) t
        (pagination--t-tail-exact table) nil
        (pagination--t-dirty-hi table) 0))

(defun pagination-record-fit (table lines end h sum)
  "Record the fit of TABLE's frontier page and move the frontier on.
LINES, H and SUM are the page's line count, height and summed line
heights; END is where the next page starts.  Completes the table when
the page reaches the end of the buffer, or when it ends exactly at one of
the old exact starts beyond everything edited, so that the rest is as it
was (see `pagination-after-change').  Otherwise the starts after the new
frontier are the old tail's, if it is exact and END is within it, else
fresh estimates."
  (let* ((v (pagination--t-valid table))
         (starts (pagination--t-starts table))
         (n (length starts))
         (from (aref starts (1- v)))
         (pmax (pagination--doc-end table)))
    ;; A table that was complete stops being so unless this fit makes it
    ;; so again (an observation can refit its last page).
    (setf (pagination--t-complete table) nil)
    (if (or (>= end pmax) (<= end from))
        ;; The last page.
        (progn (pagination--install table v lines h sum nil nil)
               (pagination--complete table v))
      ;; The old tail starts at index V.  A page that ends at one of its
      ;; starts, beyond the edits, means the rest is unchanged.
      (let ((join nil) (keep nil))
        (when (pagination--t-tail-exact table)
          (cl-loop for i from v below n
                   for s = (aref starts i)
                   while (<= s end)
                   when (= s end) do (setq join i))
          (setq keep (cl-loop for i from v below n
                              when (> (aref starts i) end) return i)))
        (cond
         ((and join (> end (pagination--t-dirty-hi table)))
          (pagination--install table v lines h sum nil join)
          (pagination--complete table (length (pagination--t-starts table))))
         (keep
          (pagination--install table v lines h sum end keep)
          (setf (pagination--t-valid table) (1+ v)))
         (t
          (pagination--install table v lines h sum end nil)
          (setf (pagination--t-valid table) (1+ v)
                (pagination--t-tail-exact table) nil)
          (pagination-extend-estimates table)))))
    (run-hook-with-args 'pagination-changed-hook table (1- v))))

(defun pagination--shift (pos beg len delta)
  "Return POS moved for an edit that replaced LEN characters at BEG by new
text DELTA longer.  A position inside the replaced text goes to BEG."
  (cond ((>= pos (+ beg len)) (+ pos delta))
        ((> pos beg) beg)
        (t pos)))

(defun pagination-after-change (table beg end len)
  "Update TABLE for the text BEG..END that replaced LEN characters.
Page starts after the edit move with the text, and the frontier moves
back to the page the edit is in (or the page before it, when the edit is
within `pagination--backflow-chars' of its start).  A complete table
keeps its old tail to rejoin (`pagination-record-fit').
Return the index of the page the edit is in if it is among the exact
pages, else nil."
  (let ((v (pagination--t-valid table)))
    (when (> v 0)
      (let* ((starts (pagination--t-starts table))
             (delta (- end beg len))
             (n (length starts))
             (p (pagination-page-at table beg))
             (back (if (and (> p 0)
                            (< (- beg (aref starts p))
                               pagination--backflow-chars))
                       (1- p)
                     p))
             (newv (min v (max 1 back))))
        (cl-loop for i from newv below n
                 do (aset starts i (pagination--shift (aref starts i)
                                                      beg len delta)))
        ;; A complete pagination leaves an exact tail to rejoin.
        (when (and (pagination--t-complete table) (< newv v))
          (setf (pagination--t-tail-exact table) t))
        (setf (pagination--t-valid table) newv
              (pagination--t-complete table) nil
              (pagination--t-dirty-hi table)
              (max end (pagination--shift (pagination--t-dirty-hi table)
                                          beg len delta)))
        (run-hook-with-args 'pagination-changed-hook table newv)
        (and (< p v) p)))))

;;;; Applying an observation

(defvar pagination--stats (make-hash-table :test #'eq)
  "Counters of observation results, by result symbol.")

(defun pagination-stat (key)
  "Return the number of observations with result KEY.
KEY is `fitted', `corrected', `metrics', `same', `skipped' or `stale'."
  (gethash key pagination--stats 0))

(defun pagination-stats-reset ()
  "Zero the observation counters."
  (clrhash pagination--stats))

(defun pagination--count (key)
  "Add one to the counter KEY."
  (puthash key (1+ (pagination-stat key)) pagination--stats))

(defun pagination--observe-estimated (table page lines end h sum)
  "Apply what was seen of PAGE of the lazy TABLE, whose start is an estimate.
PAGE is past the frontier.  Results: `same' and `metrics' as in
`pagination-observe-fit' when the page ends at the next start; `corrected'
when it ends elsewhere (the next start becomes END, the starts after it
are estimated again from there, `valid' is unchanged); `skipped' when END
is no use (not after the page's start)."
  (let* ((starts (pagination--t-starts table))
         (n (length starts))
         (pmax (pagination--doc-end table))
         (next (and (< (1+ page) n) (aref starts (1+ page)))))
    (cond
     ((or (>= page n) (<= end (aref starts page))) 'skipped)
     ((if next (= end next) (>= end pmax))
      (if (and (eql lines (aref (pagination--t-rows table) page))
               (eql h (aref (pagination--t-heights table) page)))
          'same
        (aset (pagination--t-rows table) page lines)
        (aset (pagination--t-heights table) page h)
        (aset (pagination--t-row-sums table) page sum)
        (run-hook-with-args 'pagination-changed-hook table page)
        'metrics))
     (t
      (aset (pagination--t-rows table) page lines)
      (aset (pagination--t-heights table) page h)
      (aset (pagination--t-row-sums table) page sum)
      (cond
       ((>= end pmax)
        ;; The page reaches the end of the buffer: there are no more.
        (let ((k (1+ page)))
          (setf (pagination--t-starts table) (cl-subseq starts 0 k)
                (pagination--t-heights table) (cl-subseq (pagination--t-heights table) 0 k)
                (pagination--t-rows table) (cl-subseq (pagination--t-rows table) 0 k)
                (pagination--t-row-sums table) (cl-subseq (pagination--t-row-sums table) 0 k))
          (run-hook-with-args 'pagination-changed-hook table page)))
       (t
        (if next
            (aset starts (1+ page) end)
          (setf (pagination--t-starts table) (vconcat starts (vector end))
                (pagination--t-heights table) (vconcat (pagination--t-heights table) (vector nil))
                (pagination--t-rows table) (vconcat (pagination--t-rows table) (vector 0))
                (pagination--t-row-sums table) (vconcat (pagination--t-row-sums table) (vector 0))))
        (aset (pagination--t-rows table) (1+ page) 0)
        (aset (pagination--t-heights table) (1+ page) nil)
        (aset (pagination--t-row-sums table) (1+ page) 0)
        (pagination-extend-estimates table (1+ page))))
      'corrected))))

(defun pagination-observe-fit (table page lines end h sum)
  "Apply what was seen of PAGE in TABLE; return what it meant.
LINES, H and SUM are its row count, height and summed row heights, END
the end of its last whole row.  The page must have been displayed from
its recorded start.  Results:
`skipped'   the start of PAGE is an estimate, nothing can be said (in a lazy
            table the page is taken as it is displayed instead, see
            `pagination--observe-estimated');
`fitted'    PAGE is the frontier: it is fitted now (`pagination-record-fit');
`same'      PAGE ends where the next page starts, with the same size;
`metrics'   it ends there but its row count or height differ: updated;
`corrected' it ends elsewhere: the next start was wrong.  It is replaced
            by END, which becomes the frontier; the starts after it are
            kept as an old tail, so a later page ending at one of them
            completes the table again.  Only when END is not between
            the neighbouring starts are they dropped for fresh estimates."
  (let ((v (pagination--t-valid table)))
    (cond
     ((>= page v) (if (pagination--t-lazy table)
                      (pagination--observe-estimated table page lines end h sum)
                    'skipped))
     ((= page (1- v))
      (if (and (pagination--t-complete table)
               (>= end (pagination--doc-end table))
               (eql lines (aref (pagination--t-rows table) page))
               (eql h (aref (pagination--t-heights table) page)))
          ;; The last page of a complete table, seen again unchanged.
          'same
        (pagination-record-fit table lines end h sum)
        'fitted))
     ((= end (aref (pagination--t-starts table) (1+ page)))
      ;; SUM is the fitter's own diagnostic; it is not compared.
      (if (and (eql lines (aref (pagination--t-rows table) page))
               (eql h (aref (pagination--t-heights table) page)))
          'same
        (aset (pagination--t-rows table) page lines)
        (aset (pagination--t-heights table) page h)
        (aset (pagination--t-row-sums table) page sum)
        (run-hook-with-args 'pagination-changed-hook table page)
        'metrics))
     (t
      (let* ((starts (pagination--t-starts table))
             (n (length starts))
             (limit (if (< (+ page 2) n)
                        (aref starts (+ page 2))
                      (1+ (pagination--doc-end table)))))
        (if (and (> end (aref starts page)) (< end limit))
            ;; The next start moves, but stays between its neighbours:
            ;; keep the pages after it as they are.  They count as an
            ;; old tail (exact if the table was), so that a page which
            ;; ends at one of their starts completes the table again.
            ;; Nothing is dropped, and the page count does not change.
            (let ((was-exact (or (pagination--t-complete table)
                                 (pagination--t-tail-exact table))))
              (aset starts (1+ page) end)
              (aset (pagination--t-rows table) page lines)
              (aset (pagination--t-heights table) page h)
              (aset (pagination--t-row-sums table) page sum)
              (aset (pagination--t-rows table) (1+ page) 0)
              (aset (pagination--t-heights table) (1+ page) nil)
              (aset (pagination--t-row-sums table) (1+ page) 0)
              (setf (pagination--t-valid table) (+ page 2)
                    (pagination--t-complete table) nil
                    (pagination--t-tail-exact table) was-exact
                    (pagination--t-dirty-hi table) 0)
              (run-hook-with-args 'pagination-changed-hook table page))
          ;; Out of order (the page now ends past the one after): what
          ;; follows is no longer usable; estimate it afresh.
          (setf (pagination--t-valid table) (1+ page)
                (pagination--t-complete table) nil
                (pagination--t-tail-exact table) nil
                (pagination--t-dirty-hi table) 0)
          (pagination-record-fit table lines end h sum)))
      'corrected))))

;;;; The observer

(defvar-local pagination--table nil
  "The page table of this buffer while `pagination-mode' is on.")

(defvar-local pagination-windows-function nil
  "Function returning the windows that display pages of this buffer.
Called with no arguments in the paginated buffer; returns an alist
\(PAGE . WINDOW).  The owner of the views sets it.  Nil: nothing is read.")

(defvar pagination-observed-hook nil
  "Abnormal hook run when an observation changed the table.
Called with the table, the page and the result (`fitted', `corrected' or
`metrics', see `pagination-observe-fit').  The owner of the views uses it
to bring them in line (rebuild a host, move frames).")

(defvar pagination-rows-read-functions nil
  "Abnormal hook run for each page window an observation read.
Called with the window, the `face-extra-rows' read of it and the page
index, in the paginated buffer, before the table is updated.  For
listeners that learn from displayed pages (the row height model of
`pagination-heights').  An error in a function is reported and ignored.")

(defun pagination-table (&optional buffer)
  "Return the page table of BUFFER (default current), or nil."
  (buffer-local-value 'pagination--table (or buffer (current-buffer))))

(defun pagination--windows ()
  "Return the page windows to read, as (PAGE . WINDOW) in page order."
  (and pagination-windows-function
       (sort (copy-sequence (funcall pagination-windows-function))
             (lambda (a b) (< (car a) (car b))))))

(defconst pagination-log-max 60 "Number of observations `pagination-log' keeps.")

(defvar pagination-log nil
  "The last `pagination-log-max' observations, newest first (debugging).
Each entry is a plist: :time :page :result :wstart (the window's start) :end
\(its `window-end') :rows :h (its whole rows' height) :body (the window's
body height in pixels) :tstart (the table's start of the page) :tnext (its
next start) :trows :th (the table's row count and height) :valid.")

(defun pagination--log (entry)
  "Record ENTRY, a plist, in `pagination-log'."
  (push entry pagination-log)
  (when (> (length pagination-log) pagination-log-max)
    (setq pagination-log (cl-subseq pagination-log 0 pagination-log-max))))

(defun pagination--observe (page window rows)
  "Observer function: apply ROWS, the rows of WINDOW showing PAGE."
  (let ((table pagination--table))
    (if (not (and table page (< page (pagination-count table))
                  (eql (face-extra-rows-start rows)
                       (pagination-start table page))))
        (progn
          (pagination--count 'stale)
          (pagination--log
           (list :time (float-time) :page page :result 'stale
                 :wstart (face-extra-rows-start rows)
                 :tstart (and table page (< page (pagination-count table))
                              (pagination-start table page)))))
      (with-demoted-errors "pagination-rows-read-functions: %S"
        (run-hook-with-args 'pagination-rows-read-functions window rows page))
      (let* ((h (face-extra-rows-height rows))
             (entry (list :time (float-time) :page page
                          :wstart (face-extra-rows-start rows)
                          :end (face-extra-rows-end rows)
                          :rows (face-extra-rows-count rows) :h h
                          :body (and (window-live-p window)
                                     (window-body-height window t))
                          :tstart (pagination-start table page)
                          :tnext (and (< (1+ page) (pagination-count table))
                                      (pagination-start table (1+ page)))
                          :trows (pagination-rows table page)
                          :th (pagination-height table page)
                          :valid (pagination-valid table)))
             (body (plist-get entry :body))
             ;; A window taller than its rows (the page's margins are
             ;; not set yet, or the table's height was wrong) has slack
             ;; below them; its `end' is then read from the partly
             ;; visible row after them, and measured live it came out
             ;; about a row earlier than the end of the same window
             ;; sized to its rows.  Such a read gives the page's size,
             ;; never its end: the page's own window is resized to the
             ;; size and read again, which is the end that counts.
             (slack (and body (> body h)
                         (< (face-extra-rows-end rows)
                            (pagination--doc-end table))))
             (res (cond
                   ;; The frontier has no end to keep: leave it to the
                   ;; fitter, whose own window is sized to the rows.
                   ((and slack (= page (1- (pagination-valid table))))
                    'skipped)
                   (slack
                    (pagination-observe-fit
                     table page (face-extra-rows-count rows)
                     (or (plist-get entry :tnext) (face-extra-rows-end rows))
                     h h))
                   (t
                    (pagination-observe-fit
                     table page (face-extra-rows-count rows)
                     (face-extra-rows-end rows) h h)))))
        (when slack
          (setq entry (append entry (list :slack (or (face-extra-rows-trace rows)
                                                     t)))))
        (pagination--log (append entry (list :result res)))
        (pagination--count res)
        (when (memq res '(fitted corrected metrics))
          (run-hook-with-args 'pagination-observed-hook table page res))))))

(face-extra-define-observer
 'pagination :mode 'pagination-mode
 :windows #'pagination--windows :function #'pagination--observe)

(defun pagination--on-post-change (_ctx wrap)
  "Ask for an observation when typing made a line wrap or unwrap (WRAP)."
  (when wrap (face-extra-observe-request 'pagination)))

(defvar-local pagination--chars-tick nil
  "`buffer-chars-modified-tick' when `pagination--on-after-change' last ran.")

(defun pagination--on-after-change (&rest _)
  "Ask for an observation after a change of the buffer's text.
A change of text properties only (stamps, folds, reveals) leaves the
characters, and so the pages, as they were: no observation is asked for."
  (let ((tick (buffer-chars-modified-tick)))
    (unless (eql tick pagination--chars-tick)
      (setq pagination--chars-tick tick)
      (face-extra-observe-request 'pagination))))

;;;###autoload
(define-minor-mode pagination-mode
  "Keep a page table of this buffer, checked against what is displayed.
Creates the table (`pagination-table') and registers the observer that
reads the page windows listed by `pagination-windows-function' after
redisplay.  The owner of the views feeds the table (`pagination-record-fit',
`pagination-after-change') and asks for observations after placing pages
\(`face-extra-observe-request' with `pagination')."
  :lighter nil
  :interactive nil
  (if pagination-mode
      (progn
        (unless pagination--table
          (setq pagination--table (pagination-make (current-buffer))))
        (face-extra-observe-attach 'pagination)
        (setq pagination--chars-tick (buffer-chars-modified-tick))
        (add-hook 'face-extra-post-change-functions
                  #'pagination--on-post-change nil t)
        (add-hook 'after-change-functions #'pagination--on-after-change nil t))
    (face-extra-observe-detach 'pagination)
    (remove-hook 'face-extra-post-change-functions
                 #'pagination--on-post-change t)
    (remove-hook 'after-change-functions #'pagination--on-after-change t)
    (setq pagination--table nil)))

;;;; Snapshots (tests and debugging)

(defun pagination-snapshot (table)
  "Return TABLE's state as a plist of lists and flags, for tests and logs."
  (list :starts (append (pagination--t-starts table) nil)
        :heights (append (pagination--t-heights table) nil)
        :lines (append (pagination--t-rows table) nil)
        :sums (append (pagination--t-row-sums table) nil)
        :valid (pagination--t-valid table)
        :complete (pagination--t-complete table)
        :tail-exact (pagination--t-tail-exact table)
        :dirty-hi (pagination--t-dirty-hi table)
        :anchor (pagination--t-anchor table)))

(defun pagination-restore (table snapshot)
  "Put TABLE back into the state SNAPSHOT (from `pagination-snapshot')."
  (cl-destructuring-bind (&key starts heights lines sums valid complete
                               tail-exact dirty-hi anchor)
      snapshot
    (setf (pagination--t-starts table) (vconcat starts)
          (pagination--t-heights table) (vconcat heights)
          (pagination--t-rows table) (vconcat lines)
          (pagination--t-row-sums table) (vconcat sums)
          (pagination--t-valid table) valid
          (pagination--t-complete table) complete
          (pagination--t-tail-exact table) tail-exact
          (pagination--t-dirty-hi table) dirty-hi
          (pagination--t-anchor table) anchor)))

(provide 'pagination)

;;; pagination.el ends here
