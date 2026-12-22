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
;; fit.  A note is never cut in this version, and a page holding a row
;; with more notes than the page can take is not split further (the first
;; row of an empty page is always taken).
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
(require 'pagination-heights)

(defvar org-footnote-section)
(defvar pagination-end-function)
(defvar pagination-position-function)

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

(defun pagination-footnotes--note-px (win j)
  "Height in pixels of the note with definition index J, laid out in WIN."
  (let* ((idx pagination-footnotes--index)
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
                     (px 0))
                (while (< bol end)
                  (pcase-let ((`(,len ,_m ,n ,hs ,_o) (pagination-heights--unit win bol)))
                    (setq px (+ px (if (eq (char-after bol) ?\n)
                                       pagination-footnotes-blank-px
                                     (pagination-heights--hs-sum hs 0 n)))
                          bol (+ bol (max 1 len)))))
                px)))))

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
  "Position of the first reference of the note holding POS, or nil.
Suitable as `pagination-position-function': a note belongs to the page of
its first reference."
  (let ((j (pagination-footnotes-note-at pos)))
    (and j (aref (nth 5 (pagination-footnotes--ensure)) j))))

(defun pagination-footnotes-contiguous-p (notes)
  "Non-nil if NOTES, definition indexes in order, are consecutive.
A page's notes are shown as one run of the section, from the first one's
definition, so they must be consecutive: the section in the order of the
first references (what `org-footnote-normalize' writes)."
  (cl-loop for (a b) on notes while b always (= b (1+ a))))

(defun pagination-footnotes-zone (win beg end)
  "Pixels the notes first referenced in BEG..END take at a page's bottom.
Laid out in WIN; 0 when there is none, else the separator and the notes."
  (let ((notes (pagination-footnotes-notes beg end)))
    (if (null notes)
        0
      (+ pagination-footnotes-separator-px
         (cl-loop for j in notes sum (pagination-footnotes--note-px win j))))))

;;;; Switch

(defun pagination-footnotes-active-p ()
  "Non-nil if this buffer has footnote costs turned on and a footnote section."
  (and (eq pagination-heights-zone-function #'pagination-footnotes-zone)
       (pagination-footnotes-body-end)
       t))

(defun pagination-footnotes-enable ()
  "Make page fitting in this buffer reserve room for footnotes."
  (setq-local pagination-heights-zone-function #'pagination-footnotes-zone
              pagination-heights-end-function #'pagination-footnotes-body-end
              pagination-end-function #'pagination-footnotes-body-end
              pagination-position-function #'pagination-footnotes-ref-position))

(defun pagination-footnotes-disable ()
  "Stop reserving room for footnotes in this buffer."
  (when (eq pagination-heights-zone-function #'pagination-footnotes-zone)
    (kill-local-variable 'pagination-heights-zone-function)
    (kill-local-variable 'pagination-heights-end-function)
    (kill-local-variable 'pagination-end-function)
    (kill-local-variable 'pagination-position-function))
  (setq pagination-footnotes--index nil pagination-footnotes--memo nil))

(provide 'pagination-footnotes)
;;; pagination-footnotes.el ends here
