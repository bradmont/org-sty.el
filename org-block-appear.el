;;; org-block-appear.el --- Hide Org block delimiters, reveal near point -*- lexical-binding: t; -*-

;; Author: Brad
;; Keywords: org, convenience
;; Version: 0.1.0
;; Package-Requires: ((emacs "27.1") (cl-lib "0.5") (org "9.5"))
;; URL: https://github.com/bradmont/org-sty.el

;;; Commentary:

;; Hides #+begin_/#+end_ block delimiter lines in Org buffers, the way
;; `org-hide-emphasis-markers'/org-appear hide and reveal emphasis
;; markers -- except here the "markers" are whole lines, and "reveal"
;; means "point is somewhere inside this block", not "point is on the
;; marker character".
;;
;; Architecture
;; ------------
;;
;; HIDING rides on font-lock/jit-lock, the same way
;; a `font-lock-add-keywords' entry matches a
;; "^[ \t]*#+begin_...\n" / "^[ \t]*#+end_...\n" line (including its
;; trailing newline, so the whole line collapses to zero height) and
;; puts an `invisible' text property (symbol `org-block-appear') on it.
;; Because this is just a font-lock keyword, re-hiding after an edit is
;; free -- font-lock already re-fontifies (and therefore re-hides)
;; whatever region changed. No custom buffer-wide cache of block
;; positions is needed for this half.
;;
;; This is safe against false positives (e.g. a "#+begin_src" mentioned
;; literally inside an example block) because Org itself requires such
;; literal occurrences to be comma-escaped (",#+begin_src") -- an
;; unescaped "#+begin_/#+end_" line is always a real block delimiter.
;;
;; REVEALING is driven by `post-command-hook'. On each command, if
;; point is still within the range of the block we last revealed, we
;; do nothing -- a plain numeric comparison. Only once point has left
;; that range do we call `org-element-at-point', which is backed by
;; Org's own incremental `org-element-cache' rather than a full-buffer
;; reparse. If point has moved into a (possibly different, possibly no)
;; managed block, the previous block's delimiters are re-hidden and the
;; new one's are revealed.
;;
;; Known limitation: the `invisible' property is overwritten outright
;; rather than layered into a list, so a delimiter line that is *also*
;; inside a heading Org has folded (which uses `invisible' with value
;; `outline') could in principle collide with this mode's own value.
;; jit-lock mostly skips fontifying already-invisible regions, so this
;; should rarely bite in practice, but it isn't specifically handled.
;;
;; Usage:
;;
;;   (add-hook 'org-mode-hook #'org-block-appear-mode)
;;
;; or, from an `org-sty-alist' entry's :eval:
;;
;;   (:eval (org-block-appear-mode 1))

;;; Code:

(require 'cl-lib)
(require 'org)
(require 'org-element)

(defgroup org-block-appear nil
  "Hide Org block delimiter lines, revealing them near point."
  :group 'org)


(defconst org-block-appear--element-types
  '(src-block example-block export-block quote-block verse-block
    center-block comment-block special-block)
  "Org element types whose #+begin_/#+end_ delimiters this mode manages.

Deliberately excludes `dynamic-block' (\"#+BEGIN: NAME ...\"/\"#+END:\"),
which uses a different, colon-terminated header syntax that the
regexps below don't match.")

(defconst org-block-appear--begin-re
  "^[ \t]*#\\+begin_[a-zA-Z_-]+.*\n"
  "Matches a #+begin_ delimiter line, including its trailing newline.")

(defconst org-block-appear--end-re
  "^[ \t]*#\\+end_[a-zA-Z_-]+.*\n?"
  "Matches a #+end_ delimiter line, including its trailing newline if any
\(the last line in the buffer may not have one\).")

(defconst org-block-appear--hidden-prop 'org-block-appear--hidden
  "Marks spans hidden by this mode, distinct from `invisible' itself so
we can find/clear exactly our own spans -- and only our own spans --
without assuming every `invisible' property in the buffer is ours.")

(defvar-local org-block-appear--revealed nil
  "Plist describing the currently revealed block, or nil. Keys:

  :id         (BEG . END) from `org-element' :begin/:end -- used only
              to detect when point has moved to a different block.
  :range      (BEG . END) tight bounds for the cheap \"still inside?\"
              check: BEG is the #+begin_ line start, END is the first
              position after the #+end_ line's trailing newline.  Does
              NOT include trailing blank lines after #+end_, so that
              j/k across the end tag triggers re-evaluation immediately.
  :begin-pos  Buffer position of the #+begin_ line's first character.
  :end-pos    Buffer position of the #+end_ line's first character, or
              nil if none was found in range (shouldn't normally
              happen for a well-formed block).")

;; ------------------------------------------------------------------
;; Hiding (font-lock side)
;; ------------------------------------------------------------------

(defun org-block-appear--find-matching-end (begin-pos)
  "Return the buffer position of the #+end_ line that directly closes
BEGIN-POS, or nil.  Searches forward for the first occurrence of
either #+begin_KEYWORD or #+end_KEYWORD: if #+end_KEYWORD comes first
it is the match; if another #+begin_KEYWORD comes first, the block is
unmatched and nil is returned."
  (save-match-data
    (save-excursion
      (goto-char begin-pos)
      (when (looking-at "^[ \t]*#\\+begin_\\([a-zA-Z_-]+\\)")
        (let* ((keyword  (downcase (match-string-no-properties 1)))
               (combined (concat "^[ \t]*#\\+\\(begin\\|end\\)_"
                                 (regexp-quote keyword) "\\b")))
          (forward-line 1)
          (when (re-search-forward combined nil t)
            (let ((hit-begin (string= (downcase (match-string-no-properties 1))
                                      "begin")))
              (unless hit-begin
                (match-beginning 0)))))))))

(defun org-block-appear--find-matching-begin (end-pos)
  "Return the buffer position of the #+begin_ line that directly opens
END-POS, or nil.  Searches backward for the first occurrence of
either #+begin_KEYWORD or #+end_KEYWORD: if #+begin_KEYWORD comes
first (i.e. is found first searching backwards) it is the match; if
another #+end_KEYWORD comes first, the block is unmatched and nil is
returned."
  (save-match-data
    (save-excursion
      (goto-char end-pos)
      (when (looking-at "^[ \t]*#\\+end_\\([a-zA-Z_-]+\\)")
        (let* ((keyword  (downcase (match-string-no-properties 1)))
               (combined (concat "^[ \t]*#\\+\\(begin\\|end\\)_"
                                 (regexp-quote keyword) "\\b")))
          (when (re-search-backward combined nil t)
            (let ((hit-begin (string= (downcase (match-string-no-properties 1))
                                      "begin")))
              (when hit-begin
                (match-beginning 0)))))))))

(defun org-block-appear--maybe-hide-begin (limit)
  "Font-lock search function: match #+begin_ lines that have a paired #+end_."
  (let (found)
    (while (and (not found)
                (re-search-forward org-block-appear--begin-re limit t))
      (let ((mbeg (match-beginning 0))
            (mend (match-end 0)))
        (when (org-block-appear--find-matching-end mbeg)
          (put-text-property mbeg mend 'invisible 'org-block-appear)
          (put-text-property mbeg mend org-block-appear--hidden-prop t)
          (put-text-property mbeg mend 'font-lock-multiline t)
          (setq found t))))
    found))

(defun org-block-appear--maybe-hide-end (limit)
  "Font-lock search function: match #+end_ lines that have a paired #+begin_."
  (let (found)
    (while (and (not found)
                (re-search-forward org-block-appear--end-re limit t))
      (let ((mbeg (match-beginning 0))
            (mend (match-end 0)))
        (when (org-block-appear--find-matching-begin mbeg)
          (put-text-property mbeg mend 'invisible 'org-block-appear)
          (put-text-property mbeg mend org-block-appear--hidden-prop t)
          (put-text-property mbeg mend 'font-lock-multiline t)
          (setq found t))))
    found))

(defun org-block-appear--install-font-lock ()
  (font-lock-add-keywords
   nil
   '((org-block-appear--maybe-hide-begin (0 nil))
     (org-block-appear--maybe-hide-end   (0 nil)))
   'append)
  (font-lock-flush))

(defun org-block-appear--remove-font-lock ()
  (font-lock-remove-keywords
   nil
   '((org-block-appear--maybe-hide-begin (0 nil))
     (org-block-appear--maybe-hide-end   (0 nil))))
  (org-block-appear--clear (point-min) (point-max))
  (font-lock-flush))

(defun org-block-appear--clear (beg end)
  "Remove this mode's own invisible/marker properties from BEG..END,
without touching any unrelated use of the `invisible' property (e.g.
Org's own heading-folding, which uses that same property name with a
different value) -- scoped via `org-block-appear--hidden-prop', the
same pattern used by `variable-spacing-clear' for spacing properties."
  (with-silent-modifications
    (let ((pos beg))
      (while (< pos end)
        (let ((next (or (next-single-property-change
                          pos org-block-appear--hidden-prop nil end)
                         end)))
          (when (get-text-property pos org-block-appear--hidden-prop)
            (remove-text-properties
             pos next (list org-block-appear--hidden-prop nil 'invisible nil)))
          (setq pos next))))))

;; ------------------------------------------------------------------
;; Revealing (post-command-hook side)
;; ------------------------------------------------------------------


(defun org-block-appear--hide-line-at (pos)
  "Re-hide the delimiter line starting at POS."
  (when pos
    (with-silent-modifications
      (save-excursion
        (goto-char pos)
        (when (or (looking-at org-block-appear--begin-re)
                  (looking-at org-block-appear--end-re))
          (put-text-property (match-beginning 0) (match-end 0)
                              'invisible 'org-block-appear)
          (put-text-property (match-beginning 0) (match-end 0)
                              org-block-appear--hidden-prop t))
))))

(defun org-block-appear--reveal-block (block)
  "Reveal BLOCK's own #+begin_/#+end_ lines.

Searches only within BLOCK's own :begin..:end span. This is safe
against nesting (e.g. a src-block inside a quote-block): the outer
block's own #+end_ line is always the textually *last* delimiter line
in that span, since nothing can follow it and still belong to this
block, so taking the last match here always finds the right one. Any
nested block reveals itself independently once point actually enters
it.

Returns (BEGIN-POS . END-POS), the two lines' starting positions --
END-POS may be nil if no #+end_ line was found, which shouldn't
normally happen for a well-formed block."
  (let* ((beg (org-element-property :begin block))
         (end (org-element-property :end block))
         (post-affiliated (or (org-element-property :post-affiliated block) beg))
         begin-pos end-pos)
    (with-silent-modifications
      (save-excursion
        (goto-char post-affiliated)
        (when (looking-at org-block-appear--begin-re)
          (setq begin-pos (match-beginning 0))
          (remove-text-properties begin-pos (match-end 0)
                                   (list 'invisible nil org-block-appear--hidden-prop nil)))
        (goto-char beg)
        (let (last-beg last-end)
          (while (re-search-forward org-block-appear--end-re end t)
            (setq last-beg (match-beginning 0) last-end (match-end 0)))
          (when last-beg
            (setq end-pos last-beg)
            (remove-text-properties last-beg last-end
                                     (list 'invisible nil org-block-appear--hidden-prop nil))))))
    (cons begin-pos end-pos)))

(defun org-block-appear--find-block-at-point ()
  "Return the innermost managed block element at point, or nil."
  (org-element-lineage (org-element-at-point)
                        org-block-appear--element-types t))

(defun org-block-appear--post-command ()
  (when (derived-mode-p 'org-mode)
    (let ((range (plist-get org-block-appear--revealed :range)))
      (unless (and range
                   (>= (point) (car range))
                   (<  (point) (cdr range)))  ; < not <=: cdr is first pos AFTER block
        ;; Point left the tight cached range (or there wasn't one) --
        ;; only now do we pay for `org-element-at-point'.
        (let* ((block  (org-block-appear--find-block-at-point))
               (new-id (when block
                         (cons (org-element-property :begin block)
                               (org-element-property :end block)))))
          (unless (equal new-id (plist-get org-block-appear--revealed :id))
            (when org-block-appear--revealed
              (org-block-appear--hide-line-at
               (plist-get org-block-appear--revealed :begin-pos))
              (org-block-appear--hide-line-at
               (plist-get org-block-appear--revealed :end-pos)))
            (setq org-block-appear--revealed
                  (when block
                    (let* ((positions  (org-block-appear--reveal-block block))
                           (bpos       (car positions))
                           (epos       (cdr positions))
                           ;; Tight range end: first position after #+end_ newline.
                           ;; Falls back to org-element :end if epos is nil (malformed).
                           (tight-end  (if epos
                                           (save-excursion
                                             (goto-char epos)
                                             (forward-line 1)
                                             (point))
                                         (org-element-property :end block))))
                      (list :id        new-id
                            :range     (cons (or bpos
                                                 (org-element-property :begin block))
                                             tight-end)
                            :begin-pos bpos
                            :end-pos   epos))))))))))

;; ------------------------------------------------------------------
;; Minor mode
;; ------------------------------------------------------------------

;;;###autoload
(define-minor-mode org-block-appear-mode
  "Hide #+begin_/#+end_ block delimiter lines, revealing them near point."
  :lighter " BlkA"
  (if org-block-appear-mode
      (progn
        (unless (derived-mode-p 'org-mode)
          (user-error "org-block-appear-mode is only for Org buffers"))
        (add-to-invisibility-spec 'org-block-appear)
        (org-block-appear--install-font-lock)
        (setq org-block-appear--revealed nil)
        (add-hook 'post-command-hook #'org-block-appear--post-command nil t))
    (remove-hook 'post-command-hook #'org-block-appear--post-command t)
    (when org-block-appear--revealed
      (org-block-appear--hide-line-at (plist-get org-block-appear--revealed :begin-pos))
      (org-block-appear--hide-line-at (plist-get org-block-appear--revealed :end-pos)))
    (remove-from-invisibility-spec 'org-block-appear)
    (org-block-appear--remove-font-lock)
    (setq org-block-appear--revealed nil)))

(provide 'org-block-appear)
;;; org-block-appear.el ends here
