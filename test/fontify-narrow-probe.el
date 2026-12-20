;;; fontify-narrow-probe.el --- throwaway probe: narrow the refontify while typing -*- lexical-binding: t; -*-

;; TEMPORARY.  Not part of any package.  Lives only on the branch
;; `vline-markers-fnp' until it is formalised in `face-extra' (see
;; AGENTS.md, "Performance status and outstanding work"); then it is
;; deleted.  Loaded and enabled from `wp-eval' in `org-sty-config.el'.
;;
;; Emacs refontifies the whole logical line around an edit
;; (`font-lock-extend-region-wholelines'), and in a soft-wrapped buffer a
;; logical line is a whole paragraph.  This probe swaps that function, in
;; ONE buffer, for one that extends only to the enclosing word when the edit
;; is plain text typed in plain text, and falls back to the real function
;; otherwise.  Idle later, every Nth narrowed edit is checked: the paragraph
;; is fully refontified and its `face' runs compared with what the narrowed
;; fontify left; any difference is logged to *fnp-log* and counted.
;;
;; Use:   M-x load-file RET this file RET, then in the Org buffer
;;        M-x fontify-narrow-probe-mode   (toggle; off restores everything)
;;        M-: (fnp-stats)  => (NARROWED FALLBACK CHECKS DIFFS)
;;        M-x fnp-stats-reset
;; A DIFFS count above 0 means the narrowed fontify left a face that a full
;; refontify changes; see *fnp-log* for where.  The check itself repairs the
;; paragraph, so it never accumulates.

(require 'cl-lib)
(require 'font-lock)

(defvar fnp-require-typing t
  "Non-nil: narrow only during a face-extra typing command (not when idle).")

(defvar fnp-max-region 40
  "Narrow only when font-lock's region is at most this many characters.")

(defvar fnp-margin 1
  "Characters on each side of the edit that must be plain text.")

(defvar fnp-sample 10
  "Check every Nth narrowed edit against a full refontify, at idle.
0 never checks (use that when profiling).")

(defvar fnp-log-file nil
  "File to which DIFF lines and periodic summaries are appended, or nil.")

(defvar fnp-log-every 20
  "Append a summary to `fnp-log-file' every Nth check; 0 = never.")

(defvar fnp--log-session nil
  "Log file this session has already written its marker to.")

(defvar-local fnp--summary-at 0
  "Check count at which the last summary was written.")

(defvar fnp-check-delay 0.3
  "Idle seconds before a check runs (before `jit-lock-context-time').")

(defconst fnp--markup "[][*/_=~+<>{}@:^\\#|$%]"
  "Characters that can start, end or change Org markup.")

(defconst fnp--bol-re "[ \t]*\\(?:[-+*#:|]\\|[0-9]+[.)]\\|\\[fn:\\)"
  "A logical line start that is itself Org markup (list, heading, ...).")

(defvar-local fnp--narrowed 0)
(defvar-local fnp--fallback 0)
(defvar-local fnp--checks 0)
(defvar-local fnp--diffs 0)
(defvar-local fnp--tick 0)
(defvar-local fnp--timer nil)
(defvar-local fnp--saved nil "Cons (LOCAL-P . VALUE) of the original list.")

(defvar font-lock-beg)
(defvar font-lock-end)

(defun fnp--plain-char-p (pos)
  "Non-nil if the character at POS is unmarked plain text."
  (let ((ch (char-after pos))
        (disp (get-text-property pos 'display)))
    (and ch
         (not (string-match-p fnp--markup (char-to-string ch)))
         (memq (get-text-property pos 'face) '(nil body))
         (null (get-text-property pos 'invisible))
         (or (null disp) (get-text-property pos 'text-align--justify-space)))))

(defvar-local fnp--why nil
  "Alist (REASON . COUNT) of why the probe fell back, and its last detail.")
(defvar-local fnp--last nil "Detail of the most recent fallback.")
(defvar-local fnp--recent nil "The last 15 fallbacks: (REASON POINT BEG END).")
(defvar-local fnp--stacks nil "Call stacks of the first few fallbacks.")

(defun fnp--no (reason &optional detail)
  "Record REASON (and DETAIL) for a fallback; return nil."
  (let ((cell (assq reason fnp--why)))
    (if cell (setcdr cell (1+ (cdr cell)))
      (push (cons reason 1) fnp--why)))
  (setf (alist-get reason fnp--last)
        (list detail this-command last-command
              (and (boundp 'font-lock-beg)
                   (cons font-lock-beg font-lock-end))))
  ;; Recent calls, newest first: (REASON POINT BEG END).
  (push (list reason
              (let ((w (get-buffer-window (current-buffer))))
                (if w (window-point w) (point)))
              font-lock-beg font-lock-end)
        fnp--recent)
  (when (nthcdr 15 fnp--recent) (setcdr (nthcdr 14 fnp--recent) nil))
  ;; Who is asking?  Keep call stacks (function names only) for the first
  ;; few region-too-big / markup-nearby calls after a reset.
  (when (and (memq reason '(region-too-big markup-nearby))
             (< (length fnp--stacks) 6))
    (push (cons reason
                (cl-loop for fr in (backtrace-frames 'fnp--no)
                         for f = (nth 1 fr)
                         when (symbolp f) collect f
                         repeat 40))
          fnp--stacks))
  nil)

(defun fnp-why ()
  "Return the fallback tally, last detail per reason, and recent calls."
  (list fnp--why fnp--last fnp--recent))

(defun fnp-stacks ()
  "Return the call stacks recorded for the first few fallbacks."
  (reverse fnp--stacks))

(defun fnp--eligible-p ()
  "Non-nil if the region in `font-lock-beg'/`-end' may be fontified alone."
  (let ((b font-lock-beg) (e font-lock-end))
    (cond
     ((and fnp-require-typing (current-idle-time))
      (fnp--no 'idle))
     ((and fnp-require-typing
           (not (and (fboundp 'face-extra--current-typing-command-p)
                     (face-extra--current-typing-command-p))))
      (fnp--no 'not-typing-command))
     ((> (- e b) fnp-max-region) (fnp--no 'region-too-big (- e b)))
     (t
      (save-excursion
        (goto-char b)
        (let ((bol (line-beginning-position))
              (eol (line-end-position)))
          (cond
           ((> e eol) (fnp--no 'crosses-eol))
           ((< (- b bol) 3) (fnp--no 'near-bol (- b bol)))
           ((progn (goto-char bol) (looking-at fnp--bol-re))
            (fnp--no 'markup-line-start))
           (t
            (let ((bad (cl-loop for p from (max bol (- b fnp-margin))
                                to (min (1- eol) (+ e fnp-margin))
                                unless (or (eq (char-after p) ?\s)
                                           (fnp--plain-char-p p))
                                return p)))
              (if bad
                  (fnp--no 'markup-nearby
                           (list bad (char-after bad)
                                 (get-text-property bad 'face)
                                 (get-text-property bad 'display)
                                 (get-text-property bad 'invisible)))
                t))))))))))

(defun fnp--extend-region ()
  "Stand-in for `font-lock-extend-region-wholelines'."
  (if (fnp--eligible-p)
      (let ((b font-lock-beg) (e font-lock-end))
        (setq fnp--narrowed (1+ fnp--narrowed))
        (save-excursion
          (goto-char b)
          (skip-chars-backward "^ \t\n")
          (setq font-lock-beg (point))
          (goto-char e)
          (skip-chars-forward "^ \t\n")
          (setq font-lock-end (point)))
        (fnp--maybe-check)
        (or (/= b font-lock-beg) (/= e font-lock-end)))
    (setq fnp--fallback (1+ fnp--fallback))
    (font-lock-extend-region-wholelines)))

(defun fnp--face-runs (b e)
  "Return the `face' runs of [B, E) as (LENGTH . FACE), coalesced."
  (let ((p b) runs)
    (while (< p e)
      (let* ((n (next-single-property-change p 'face nil e))
             (f (get-text-property p 'face)))
        (if (and runs (equal (cdar runs) f))
            (setcar runs (cons (+ (caar runs) (- n p)) f))
          (push (cons (- n p) f) runs))
        (setq p n)))
    (nreverse runs)))

(defun fnp--paragraph ()
  "Return the (BEG . END) of the paragraph at point, at most 8000 chars."
  (let* ((p (if (fboundp 'face-extra--paragraph-bounds)
                (face-extra--paragraph-bounds (point) (point))
              (cons (line-beginning-position) (line-end-position))))
         (b (max (car p) (- (point) 4000)))
         (e (min (cdr p) (+ (point) 4000))))
    (cons b e)))

(defun fnp--log-file (text)
  "Append TEXT, time-stamped with the buffer name, to `fnp-log-file'.
Errors are swallowed: logging must never break a check."
  (when fnp-log-file
    (condition-case nil
        (let ((name (buffer-name)))
          (unless (equal fnp--log-session fnp-log-file)
            (setq fnp--log-session fnp-log-file)
            (write-region (format "%s [fnp] === probe session (pid %d)\n"
                                  (format-time-string "%F %T") (emacs-pid))
                          nil fnp-log-file 'append 'silent))
          (write-region (format "%s [%s] fnp %s\n"
                                (format-time-string "%F %T") name text)
                        nil fnp-log-file 'append 'silent))
      (error nil))))

(defun fnp--maybe-log-summary ()
  "Append the counters to the log file when `fnp-log-every' checks have passed.
Called at the start of a check, so it reports the checks before it."
  (when (and (> fnp-log-every 0)
             (> fnp--checks fnp--summary-at)
             (zerop (mod fnp--checks fnp-log-every)))
    (setq fnp--summary-at fnp--checks)
    (fnp--log-file (format "summary %S (narrowed fallback checks diffs) why=%S"
                           (fnp-stats) fnp--why))))

(defun fnp--log (text)
  "Append TEXT to *fnp-log* and `fnp-log-file'."
  (fnp--log-file text)
  (with-current-buffer (get-buffer-create "*fnp-log*")
    (goto-char (point-max))
    (insert (format-time-string "%H:%M:%S ") text "\n")))

(defun fnp--check (buf)
  "Full-refontify the paragraph at point in BUF and compare its faces."
  (when (buffer-live-p buf)
    (with-current-buffer buf
      (setq fnp--timer nil)
      (fnp--maybe-log-summary)
      (let* ((par (fnp--paragraph))
             (b (car par)) (e (cdr par))
             (before (fnp--face-runs b e)))
        (let ((fnp-require-typing t))   ; idle: falls back to wholelines
          (save-excursion (font-lock-fontify-region b e)))
        (let ((after (fnp--face-runs b e)))
          (setq fnp--checks (1+ fnp--checks))
          (unless (equal before after)
            (setq fnp--diffs (1+ fnp--diffs))
            (let ((pos b) (i 0) (bl before) (al after))
              (while (and bl al (equal (car bl) (car al)))
                (setq pos (+ pos (caar bl)) bl (cdr bl) al (cdr al) i (1+ i)))
              (fnp--log
               (format "DIFF pos=%d run=%d before=%S after=%S text=%S"
                       pos i (car bl) (car al)
                       (buffer-substring-no-properties
                        (max b (- pos 20)) (min e (+ pos 30))))))))))))

(defun fnp--maybe-check ()
  (setq fnp--tick (1+ fnp--tick))
  (when (and (> fnp-sample 0)
             (zerop (mod fnp--tick fnp-sample))
             (null fnp--timer))
    (setq fnp--timer
          (run-with-idle-timer fnp-check-delay nil #'fnp--check
                               (current-buffer)))))

(defun fnp-stats ()
  "Return (NARROWED FALLBACK CHECKS DIFFS) for this buffer."
  (list fnp--narrowed fnp--fallback fnp--checks fnp--diffs))

(defun fnp-stats-reset ()
  "Zero the counters of this buffer."
  (interactive)
  (setq fnp--narrowed 0 fnp--fallback 0 fnp--checks 0 fnp--diffs 0
        fnp--tick 0 fnp--summary-at 0 fnp--why nil fnp--last nil
        fnp--recent nil
        fnp--stacks nil))

;;;###autoload
(define-minor-mode fontify-narrow-probe-mode
  "Throwaway: refontify only the word around plain typing in this buffer."
  :lighter " FNP"
  (if fontify-narrow-probe-mode
      (if (not (memq #'font-lock-extend-region-wholelines
                     font-lock-extend-region-functions))
          (progn (setq fontify-narrow-probe-mode nil)
                 (message "fnp: wholelines is not in the extend list"))
        (setq fnp--saved (cons (local-variable-p 'font-lock-extend-region-functions)
                               font-lock-extend-region-functions))
        (setq-local font-lock-extend-region-functions
                    (cl-substitute #'fnp--extend-region
                                   #'font-lock-extend-region-wholelines
                                   font-lock-extend-region-functions)))
    (when fnp--saved
      (if (car fnp--saved)
          (setq-local font-lock-extend-region-functions (cdr fnp--saved))
        (kill-local-variable 'font-lock-extend-region-functions))
      (setq fnp--saved nil))
    (when fnp--timer (cancel-timer fnp--timer) (setq fnp--timer nil))))

(provide 'fontify-narrow-probe)
;;; fontify-narrow-probe.el ends here
