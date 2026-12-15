;;; pagination.el --- Page table for paginated views of a buffer  -*- lexical-binding: t; -*-

;; Author: Brad
;; Keywords: wp, text
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))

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
;; What it does not do
;; -------------------
;; It does not measure.  A caller fits the frontier page and hands the
;; result to `pagination-record-fit'.  Fitting, scheduling and display are
;; the caller's business; this file has no timers, no windows and no
;; global side effects at load time.
;;
;; Planned (not here yet): break events (form feed, break hints), the
;; observation of displayed rows, a measuring frame, page styles and
;; areas.  `pagination-style' and `pagination-areas' exist so callers need
;; not change when those arrive; they return constants for now.

;;; Code:

(require 'cl-lib)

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
  (style 'default) areas)               ; constants until styles exist

;;;; Construction and reading

(defun pagination-make (buffer)
  "Return a new page table for BUFFER, with a single unfitted page."
  (let ((table (pagination--make-table :buffer buffer)))
    (pagination-reset table)
    table))

(defun pagination-buffer (table)
  "Return the buffer TABLE paginates."
  (pagination--t-buffer table))

(defun pagination--doc-end (table)
  "Return the end of TABLE's buffer, narrowed or not."
  (with-current-buffer (pagination--t-buffer table)
    (save-restriction (widen) (point-max))))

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

(defun pagination-set-anchor (table pos)
  "Ask TABLE to keep an estimated page start at POS, or nil for none.
It takes effect at the next `pagination-extend-estimates'."
  (setf (pagination--t-anchor table) pos))

(defun pagination-page-at (table pos)
  "Return the index of the last page of TABLE whose start is at or before POS."
  (let* ((starts (pagination--t-starts table))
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

(defun pagination-extend-estimates (table)
  "Replace everything after TABLE's frontier with estimated page starts.
The estimate is the average length of the pages fitted so far, each
start moved back to the start of its logical line.  The anchor, if set
and still ahead of the frontier, is kept as one of the starts, replacing
the estimates within half an average page of it; otherwise it is
dropped."
  (let* ((starts (pagination--t-starts table))
         (v (pagination--t-valid table))
         (s0 (aref starts 0))
         (frontier (aref starts (1- v)))
         (pmax (pagination--doc-end table))
         (avg (max 1.0 (/ (float (- frontier s0)) (max 1 (1- v)))))
         (k (max 0 (1- (ceiling (- pmax frontier) avg))))
         (prev frontier)
         (anchor (pagination--t-anchor table))
         (est nil))
    (with-current-buffer (pagination--t-buffer table)
      (save-excursion
        (save-restriction
          (widen)
          (dotimes (i k)
            (goto-char (min pmax (round (+ frontier (* (1+ i) avg)))))
            (let ((b (line-beginning-position)))
              (when (and (> b prev) (< b pmax))
                (push b est)
                (setq prev b)))))))
    (setq est (nreverse est))
    (when anchor
      (if (and (> anchor frontier) (< anchor pmax))
          (setq est (sort (cons anchor
                                (cl-remove-if
                                 (lambda (s) (< (abs (- s anchor)) (/ avg 2)))
                                 est))
                          #'<))
        (setf (pagination--t-anchor table) nil)))
    (let ((m (length est)))
      (setf (pagination--t-starts table)
            (vconcat (cl-subseq starts 0 v) est)
            (pagination--t-heights table)
            (vconcat (cl-subseq (pagination--t-heights table) 0 v)
                     (make-vector m nil))
            (pagination--t-rows table)
            (vconcat (cl-subseq (pagination--t-rows table) 0 v)
                     (make-vector m 0))
            (pagination--t-row-sums table)
            (vconcat (cl-subseq (pagination--t-row-sums table) 0 v)
                     (make-vector m 0))))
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
