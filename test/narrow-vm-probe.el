;;; narrow-vm-probe.el --- throwaway probe: narrow vertical-motion from known row starts -*- lexical-binding: t; -*-

;; TEMPORARY.  Not part of any package; not committed unless asked.
;; Sibling of `narrow-measure-probe.el' (read that header first).
;;
;; `face-extra--vm1' moves point from a KNOWN visual-line start to the next
;; one with `(vertical-motion 1 nil 0)'.  CUR-COL 0 skips the scan in
;; `Fvertical_motion' itself, but `start_display' (xdisp.c) still starts the
;; iterator by scanning from the previous newline (the paragraph start, in
;; soft-wrapped prose) to point, unless point is at BEGV or after a newline.
;; That scan is O(the row's index in its paragraph).  Narrowing the buffer to
;; start at the row start makes point BEGV, so the scan does not happen.
;;
;; This mode wraps `face-extra--vm1' with :around advice that, when KNOWN is
;; non-nil, narrows to (point . point-max) around the original call.  Point
;; ends at the next row start as before; no `save-excursion' is wanted.
;;
;; Prefix caveat (as in `narrow-measure-probe.el'): a narrowed start is not a
;; continuation to Emacs (`continuation_lines_width' = 0), so the first row
;; would use `line-prefix' and not `wrap-prefix'.  Its width decides where the
;; row wraps, i.e. the returned position.  On a continuation row whose two
;; prefixes differ, the `wrap-prefix' value is copied into `line-prefix' at
;; the row start for the call and restored.
;;
;; Safety net: every `vmp-sample'th narrowed call is also run unnarrowed from
;; the same start and compared (end position and returned count).  The plain
;; result wins; a difference is counted and logged to *vmp-log*.  Set
;; `vmp-sample' to 0 to switch it off when profiling.
;;
;; Note: `face-extra--vm1' has its own sampling (`face-extra-chain-sample');
;; when that is on, its internal plain/CUR-COL comparison runs inside the
;; narrowing and compares two narrowed results, so it says nothing about
;; narrowing.  This probe's own check is the one to read.
;;
;; Use:   M-x load-file RET this file RET, then in the Org buffer
;;        M-: (narrow-vm-probe-mode 1)    (explicit; M-x may pick another mode)
;;        M-: (vmp-stats)      => plist
;;        M-x vmp-stats-reset
;;   :calls    calls with KNOWN non-nil; :narrowed the same (kept for symmetry)
;;   :skipped  calls passed through (KNOWN nil)
;;   :cont     narrowed calls that started on a continuation row
;;   :swapped  of those, calls that needed the prefix copy
;;   :narrow-ms avg ms of a narrowed call
;;   :checks   sampled calls also run plain; :narrow-ms-sampled and
;;             :plain-ms-sampled are the two averages on those
;;   :est-saved-ms  narrowed * (plain - narrowed), from the samples
;;   :diffs    sampled calls where the results differed (must stay 0)
;; ` VMP' in the mode line shows the mode is on.

(require 'cl-lib)

(defvar vmp-sample 25
  "Also run every Nth narrowed call plain and compare; 0 = never.")

(defvar vmp-log-file nil
  "File to which DIFF lines and periodic summaries are appended, or nil.")

(defvar vmp-log-every 20
  "Append a summary to `vmp-log-file' every Nth recorded check; 0 = never.")

(defvar vmp--log-session nil
  "Log file this session has already written its marker to.")

(defvar narrow-vm-probe-mode)

(defvar-local vmp--calls 0)
(defvar-local vmp--skipped 0)
(defvar-local vmp--cont 0)
(defvar-local vmp--swapped 0)
(defvar-local vmp--ms-narrow 0.0)
(defvar-local vmp--checks 0)
(defvar-local vmp--ms-narrow-sampled 0.0)
(defvar-local vmp--ms-plain-sampled 0.0)
(defvar-local vmp--diffs 0)

(defun vmp--log-file (text)
  "Append TEXT, time-stamped with the buffer name, to `vmp-log-file'.
Errors are swallowed: logging must never break a motion."
  (when vmp-log-file
    (condition-case nil
        (let ((name (buffer-name)))
          (unless (equal vmp--log-session vmp-log-file)
            (setq vmp--log-session vmp-log-file)
            (write-region (format "%s [vmp] === probe session (pid %d)\n"
                                  (format-time-string "%F %T") (emacs-pid))
                          nil vmp-log-file 'append 'silent))
          (write-region (format "%s [%s] vmp %s\n"
                                (format-time-string "%F %T") name text)
                        nil vmp-log-file 'append 'silent))
      (error nil))))

(defun vmp--maybe-log-summary ()
  "Append the counters to the log file on every `vmp-log-every'th check."
  (when (and (> vmp-log-every 0) (zerop (mod vmp--checks vmp-log-every)))
    (vmp--log-file (format "summary %S" (vmp-stats)))))

(defun vmp--log (text)
  "Append TEXT to *vmp-log* and `vmp-log-file'."
  (vmp--log-file text)
  (with-current-buffer (get-buffer-create "*vmp-log*")
    (goto-char (point-max))
    (insert (format-time-string "%H:%M:%S ") text "\n")))

(defun vmp--set-prefix (pos prop value)
  "Set text property PROP at POS to VALUE; remove it when VALUE is nil."
  (if value
      (put-text-property pos (1+ pos) prop value)
    (remove-text-properties pos (1+ pos) (list prop nil))))

(defun vmp--narrowed (orig known start)
  "Call ORIG with KNOWN in a buffer narrowed to start at START (point)."
  (let* ((cont (and (> start (point-min))
                    (not (eq (char-before start) ?\n))))
         (lp (get-text-property start 'line-prefix))
         (wp (get-text-property start 'wrap-prefix))
         (swap (and cont (not (equal lp wp)))))
    (when cont (cl-incf vmp--cont))
    (when swap (cl-incf vmp--swapped))
    ;; Point is START, inside the new restriction, so it is not clamped; the
    ;; call moves it to the next row start, which is where it must stay.
    (save-restriction
      (narrow-to-region start (point-max))
      (if swap
          (with-silent-modifications
            (unwind-protect
                (progn (vmp--set-prefix start 'line-prefix wp)
                       (funcall orig known))
              (vmp--set-prefix start 'line-prefix lp)))
        (funcall orig known)))))

(defun vmp--around-vm1 (orig known)
  "Around advice for `face-extra--vm1' (ORIG, KNOWN)."
  (if (not (and narrow-vm-probe-mode known))
      (progn (when narrow-vm-probe-mode (cl-incf vmp--skipped))
             (funcall orig known))
    (cl-incf vmp--calls)
    (let* ((start (point))
           (t0 (float-time))
           (moved (vmp--narrowed orig known start))
           (end (point))
           (dn (* 1000.0 (- (float-time) t0))))
      (cl-incf vmp--ms-narrow dn)
      (when (and (> vmp-sample 0) (zerop (mod vmp--calls vmp-sample)))
        (goto-char start)
        (let* ((t1 (float-time))
               (plain-moved (funcall orig known))
               (dp (* 1000.0 (- (float-time) t1))))
          (cl-incf vmp--checks)
          (cl-incf vmp--ms-narrow-sampled dn)
          (cl-incf vmp--ms-plain-sampled dp)
          (unless (and (= end (point)) (equal moved plain-moved))
            (cl-incf vmp--diffs)
            (vmp--log
             (format "DIFF start=%d narrowed=(end %d count %S) plain=(end %d count %S) cont=%S lp=%S wp=%S"
                     start end moved (point) plain-moved
                     (and (> start (point-min))
                          (not (eq (char-before start) ?\n)))
                     (get-text-property start 'line-prefix)
                     (get-text-property start 'wrap-prefix)))
            (setq moved plain-moved))
          ;; Plain won, or agreed: point is at the plain end either way.
          (setq end (point))
          (vmp--maybe-log-summary)))
      (goto-char end)
      moved)))

(defun vmp--avg (sum n)
  "Return SUM / N rounded to 3 decimals, or nil when N is 0."
  (and (> n 0) (/ (fround (* 1000.0 (/ sum n))) 1000.0)))

(defun vmp-stats ()
  "Return the probe's counters for this buffer as a plist."
  (let ((nm (vmp--avg vmp--ms-narrow-sampled vmp--checks))
        (pl (vmp--avg vmp--ms-plain-sampled vmp--checks)))
    (list :calls vmp--calls :skipped vmp--skipped :cont vmp--cont
          :swapped vmp--swapped
          :narrow-ms (vmp--avg vmp--ms-narrow vmp--calls)
          :checks vmp--checks
          :narrow-ms-sampled nm :plain-ms-sampled pl
          :est-saved-ms (and nm pl (round (* vmp--calls (- pl nm))))
          :diffs vmp--diffs)))

(defun vmp-stats-reset ()
  "Zero the counters of this buffer."
  (interactive)
  (setq vmp--calls 0 vmp--skipped 0 vmp--cont 0 vmp--swapped 0
        vmp--ms-narrow 0.0 vmp--checks 0 vmp--ms-narrow-sampled 0.0
        vmp--ms-plain-sampled 0.0 vmp--diffs 0))

;;;###autoload
(define-minor-mode narrow-vm-probe-mode
  "Throwaway: run `face-extra--vm1' from a narrowed row start."
  :lighter " VMP"
  (if narrow-vm-probe-mode
      (progn
        (unless (featurep 'face-extra)
          (message "vmp: face-extra is not loaded"))
        (advice-add 'face-extra--vm1 :around #'vmp--around-vm1))
    ;; Remove the advice only when no other buffer still uses the mode.
    (unless (cl-some (lambda (b)
                       (buffer-local-value 'narrow-vm-probe-mode b))
                     (buffer-list))
      (advice-remove 'face-extra--vm1 #'vmp--around-vm1))))

(provide 'narrow-vm-probe)
;;; narrow-vm-probe.el ends here
