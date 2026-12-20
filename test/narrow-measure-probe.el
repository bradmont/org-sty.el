;;; narrow-measure-probe.el --- throwaway probe: narrow pixel measurements -*- lexical-binding: t; -*-

;; TEMPORARY.  Not part of any package; not committed unless asked.
;;
;; `window-text-pixel-size' starts by scanning back to the previous newline
;; (the paragraph start, in soft-wrapped prose) and laying out forward from
;; there, so its cost grows with the row's index in the paragraph (measured:
;; 0.4 ms on row 0, 20 ms on row 20).  Narrowing the buffer to start at the
;; row being measured makes that scan free (measured: flat 0.2-0.6 ms).
;;
;; This mode wraps `window-text-pixel-size' with :around advice that does
;; exactly that, but ONLY for calls whose FROM is a visual-line start that
;; the caller has declared: `text-align--stamp' declares (LBEG),
;; `text-align--store-final-natural' declares (LBEG).  Any other call goes
;; straight through.
;;
;; Prefix caveat (read, xdisp.c `handle_line_prefix'): Emacs uses the
;; `wrap-prefix' only when it knows the row continues a line
;; (`continuation_lines_width' > 0), which it learns by laying out from the
;; previous newline.  Starting a narrowed region at a continuation row it
;; would use `line-prefix' instead.  When FROM is a continuation row whose two
;; prefixes differ, the probe copies the `wrap-prefix' value into
;; `line-prefix' at FROM for the duration of the call and restores it.
;;
;; Safety net: every `nmp-sample'th narrowed call is also measured the plain
;; way.  The plain result always wins; a difference is counted and logged to
;; *nmp-log*.  Set `nmp-sample' to 0 to switch the check off (do that when
;; profiling, the plain calls are slow).
;;
;; Use:   M-x load-file RET this file RET, then in the Org buffer
;;        M-x narrow-measure-probe-mode   (toggle; off removes the advice)
;;        M-: (nmp-stats)      => plist, see below
;;        M-x nmp-stats-reset
;;   :calls    calls that reached the advice from a declared scope
;;   :narrowed calls measured narrowed  (:cont of them on a continuation row,
;;             :swapped of those needed the prefix copy)
;;   :narrow-ms avg ms of a narrowed call
;;   :checks   sampled calls also measured plain
;;   :narrow-ms-sampled / :plain-ms-sampled  avg ms of the two on those
;;   :est-saved-ms  narrowed * (plain - narrowed), from the samples
;;   :diffs    sampled calls where the results differed (must stay 0)
;; ` NMP' in the mode line shows the mode is on.

(require 'cl-lib)

(defvar nmp-sample 25
  "Also measure every Nth narrowed call the plain way and compare; 0 = never.")

(defvar nmp-log-file nil
  "File to which DIFF lines and periodic summaries are appended, or nil.")

(defvar nmp-log-every 20
  "Append a summary to `nmp-log-file' every Nth recorded check; 0 = never.")

(defvar nmp--log-session nil
  "Log file this session has already written its marker to.")

(defvar nmp--row-starts nil
  "Dynamically bound list of positions the caller declares as row starts.")

(defvar narrow-measure-probe-mode)

(defvar-local nmp--calls 0)
(defvar-local nmp--n 0)
(defvar-local nmp--cont 0)
(defvar-local nmp--swapped 0)
(defvar-local nmp--ms-narrow 0.0)
(defvar-local nmp--checks 0)
(defvar-local nmp--ms-narrow-sampled 0.0)
(defvar-local nmp--ms-plain-sampled 0.0)
(defvar-local nmp--diffs 0)

(defun nmp--log-file (text)
  "Append TEXT, time-stamped with the buffer name, to `nmp-log-file'.
Errors are swallowed: logging must never break a measurement."
  (when nmp-log-file
    (condition-case nil
        (let ((name (buffer-name)))
          (unless (equal nmp--log-session nmp-log-file)
            (setq nmp--log-session nmp-log-file)
            (write-region (format "%s [nmp] === probe session (pid %d)\n"
                                  (format-time-string "%F %T") (emacs-pid))
                          nil nmp-log-file 'append 'silent))
          (write-region (format "%s [%s] nmp %s\n"
                                (format-time-string "%F %T") name text)
                        nil nmp-log-file 'append 'silent))
      (error nil))))

(defun nmp--maybe-log-summary ()
  "Append the counters to the log file on every `nmp-log-every'th check."
  (when (and (> nmp-log-every 0) (zerop (mod nmp--checks nmp-log-every)))
    (nmp--log-file (format "summary %S" (nmp-stats)))))

(defun nmp--log (text)
  "Append TEXT to *nmp-log* and `nmp-log-file'."
  (nmp--log-file text)
  (with-current-buffer (get-buffer-create "*nmp-log*")
    (goto-char (point-max))
    (insert (format-time-string "%H:%M:%S ") text "\n")))

(defun nmp--set-prefix (pos prop value)
  "Set text property PROP at POS to VALUE; remove it when VALUE is nil."
  (if value
      (put-text-property pos (1+ pos) prop value)
    (remove-text-properties pos (1+ pos) (list prop nil))))

(defun nmp--narrowed (orig args from)
  "Call ORIG with ARGS inside a buffer narrowed to start at FROM.
Return (RESULT . SWAPPED-P)."
  (let* ((cont (and (> from (point-min)) (not (eq (char-before from) ?\n))))
         (lp (get-text-property from 'line-prefix))
         (wp (get-text-property from 'wrap-prefix))
         (swap (and cont (not (equal lp wp)))))
    (when cont (cl-incf nmp--cont))
    (when swap (cl-incf nmp--swapped))
    ;; `narrow-to-region' clamps point into the restriction and
    ;; `save-restriction' does not put it back, so keep point in a marker
    ;; (`save-excursion', outside the restriction).
    (save-excursion
      (save-restriction
        (narrow-to-region from (point-max))
        (if swap
            (with-silent-modifications
              (unwind-protect
                  (progn (nmp--set-prefix from 'line-prefix wp)
                         (apply orig args))
                (nmp--set-prefix from 'line-prefix lp)))
          (apply orig args))))))

(defun nmp--measure (orig args from)
  "Measure with narrowing, sampling a plain call to validate."
  (let* ((t0 (float-time))
         (res (nmp--narrowed orig args from))
         (dn (* 1000.0 (- (float-time) t0))))
    (cl-incf nmp--n)
    (cl-incf nmp--ms-narrow dn)
    (when (and (> nmp-sample 0) (zerop (mod nmp--n nmp-sample)))
      (let* ((t1 (float-time))
             (plain (apply orig args))
             (dp (* 1000.0 (- (float-time) t1))))
        (cl-incf nmp--checks)
        (cl-incf nmp--ms-narrow-sampled dn)
        (cl-incf nmp--ms-plain-sampled dp)
        (unless (equal res plain)
          (cl-incf nmp--diffs)
          (nmp--log (format "DIFF from=%d narrowed=%S plain=%S args=%S cont=%S lp=%S wp=%S"
                            from res plain (cdr args)
                            (and (> from (point-min))
                                 (not (eq (char-before from) ?\n)))
                            (get-text-property from 'line-prefix)
                            (get-text-property from 'wrap-prefix)))
          (setq res plain))
        (nmp--maybe-log-summary)))
    res))

(defun nmp--around-measure (orig &rest args)
  "Around advice for `window-text-pixel-size' (ORIG, ARGS)."
  (let ((win (or (nth 0 args) (selected-window)))
        (from (nth 1 args)))
    (if (and nmp--row-starts
             narrow-measure-probe-mode
             (integerp from)
             (memq from nmp--row-starts)
             (window-live-p win)
             (eq (window-buffer win) (current-buffer))
             (<= (point-min) from (point-max)))
        (progn (cl-incf nmp--calls)
               (nmp--measure orig args from))
      (apply orig args))))

(defun nmp--around-scope (orig lbeg &rest rest)
  "Around advice: declare LBEG a row start while ORIG runs."
  (if narrow-measure-probe-mode
      (let ((nmp--row-starts (list lbeg)))
        (apply orig lbeg rest))
    (apply orig lbeg rest)))

(defconst nmp--advice
  '((window-text-pixel-size . nmp--around-measure)
    (text-align--stamp . nmp--around-scope)
    (text-align--store-final-natural . nmp--around-scope)))

(defun nmp--avg (sum n)
  "Return SUM / N rounded to 3 decimals, or nil when N is 0."
  (and (> n 0) (/ (fround (* 1000.0 (/ sum n))) 1000.0)))

(defun nmp-stats ()
  "Return the probe's counters for this buffer as a plist."
  (let ((nm (nmp--avg nmp--ms-narrow-sampled nmp--checks))
        (pl (nmp--avg nmp--ms-plain-sampled nmp--checks)))
    (list :calls nmp--calls :narrowed nmp--n :cont nmp--cont
          :swapped nmp--swapped
          :narrow-ms (nmp--avg nmp--ms-narrow nmp--n)
          :checks nmp--checks
          :narrow-ms-sampled nm :plain-ms-sampled pl
          :est-saved-ms (and nm pl (round (* nmp--n (- pl nm))))
          :diffs nmp--diffs)))

(defun nmp-stats-reset ()
  "Zero the counters of this buffer."
  (interactive)
  (setq nmp--calls 0 nmp--n 0 nmp--cont 0 nmp--swapped 0 nmp--ms-narrow 0.0
        nmp--checks 0 nmp--ms-narrow-sampled 0.0 nmp--ms-plain-sampled 0.0
        nmp--diffs 0))

;;;###autoload
(define-minor-mode narrow-measure-probe-mode
  "Throwaway: measure declared row starts with a narrowed buffer."
  :lighter " NMP"
  (if narrow-measure-probe-mode
      (progn
        (unless (featurep 'horizontal-layout)
          (message "nmp: horizontal-layout is not loaded"))
        (pcase-dolist (`(,fn . ,adv) nmp--advice)
          (advice-add fn :around adv)))
    ;; Remove the advice only when no other buffer still uses the mode.
    (unless (cl-some (lambda (b)
                       (buffer-local-value 'narrow-measure-probe-mode b))
                     (buffer-list))
      (pcase-dolist (`(,fn . ,adv) nmp--advice)
        (advice-remove fn adv)))))

(provide 'narrow-measure-probe)
;;; narrow-measure-probe.el ends here
