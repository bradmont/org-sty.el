;;; justify-probe.el --- Per-keystroke cost probe for org-sty justify -*- lexical-binding: t; -*-

;;; Commentary:

;; Measurement harness for the justify short-circuit work (chunk 0).
;; It changes no behaviour: it only counts and times calls.
;;
;; Usage
;; ─────
;;   (load-file "/path/to/test/justify-probe.el")
;;   M-x justify-probe-mode        in the Org buffer under test
;;   M-x justify-probe-label RET start   tag following keystrokes
;;   ... type ...
;;   M-x justify-probe-label RET end
;;   ... type ...
;;   M-x justify-probe-report
;;
;; What is recorded, per typing command (commands listed in
;; `face-extra--typing-commands'):
;;
;;   cmd-ms        first pre-command-hook → last post-command-hook
;;   redisplay-ms  end of post-command → an idle-0 timer firing, i.e.
;;                 redisplay plus jit-lock work.  nil if the next key
;;                 arrived before that timer ran (counts are still valid).
;;   counts/ms     for each function in `justify-probe-functions':
;;                 calls and inclusive wall time, command + redisplay.
;;
;; Idle flushes (`face-extra--pass3-flush-callback') are recorded as
;; separate events and are EXCLUDED from the per-keystroke counts.
;;
;; Times are inclusive: `face-extra--dispatch-pass3' time contains the
;; `vertical-motion' and `window-text-pixel-size' time spent inside it.
;; Nested re-entrant calls are counted but only the outermost is timed.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'seq)
(require 'profiler)

(defvar face-extra--typing-commands)
(defvar justify-probe-mode)

(defcustom justify-probe-trend-bucket 10
  "Number of keystrokes per row in the report's trend table."
  :type 'integer
  :group 'face-extra)

(defcustom justify-probe-functions
  '(vertical-motion window-text-pixel-size
    face-extra--dispatch face-extra--dispatch-pass3
    font-lock-fontify-region)
  "Functions whose calls and inclusive time are recorded."
  :type '(repeat symbol)
  :group 'face-extra)

(defvar justify-probe--stats nil
  "List of (FN N SECS), mutated in place by the advice.")
(defvar justify-probe--advices nil
  "Alist (FN . ADVICE-FUNCTION) of installed advice, for removal.")
(defvar justify-probe--label "unlabelled")
(defvar justify-probe--log nil "Finished keystroke records, newest first.")
(defvar justify-probe--flushes nil "Flush event records, newest first.")
(defvar justify-probe--t-pre nil)
(defvar justify-probe--snap-pre nil)
(defvar justify-probe--seq 0 "Monotonic id for `face-extra--dispatch-pass3' call entries.")
(defvar justify-probe--seq-pre 0)
(defvar justify-probe--p3-log nil
  "Recent `face-extra--dispatch-pass3' calls, newest first (plists).")
(defvar justify-probe--in-flush nil "Non-nil while the idle flush callback runs.")
(defvar justify-probe--gc-pre 0 "Value of `gc-elapsed' at the start of the command.")
(defvar justify-probe--gap nil "Seconds between the previous typing command and this one.")
(defvar justify-probe--t-last-post nil "Time the previous typing command finished.")
(defvar justify-probe--flushes-before 0
  "Idle flushes that ran between the previous typing command and this one.")
(defvar justify-probe--flush-count 0 "Number of idle flushes seen so far.")
(defvar justify-probe--flush-count-pre 0
  "Value of `justify-probe--flush-count' at the previous typing command.")
(defvar justify-probe--rec nil "Keystroke record awaiting its redisplay figures.")
(defvar justify-probe--timer nil)

;;;; Counting ----------------------------------------------------------

(defun justify-probe--reset-stats ()
  "Zero all counters."
  (setq justify-probe--stats
        (mapcar (lambda (f) (list f 0 0.0)) justify-probe-functions)))

(defun justify-probe--snapshot ()
  "Return a copy of the counters."
  (mapcar #'copy-sequence justify-probe--stats))

(defun justify-probe--delta (old new)
  "Return the per-function difference NEW − OLD."
  (cl-loop for a in new
           for b = (assq (car a) old)
           collect (list (car a)
                         (- (nth 1 a) (if b (nth 1 b) 0))
                         (- (nth 2 a) (if b (nth 2 b) 0.0)))))

(defun justify-probe--sum (d1 d2)
  "Return the per-function sum of deltas D1 and D2."
  (cl-loop for a in d1
           for b = (assq (car a) d2)
           collect (list (car a)
                         (+ (nth 1 a) (if b (nth 1 b) 0))
                         (+ (nth 2 a) (if b (nth 2 b) 0.0)))))

(defun justify-probe--n (delta fn)
  "Call count of FN in DELTA."
  (or (nth 1 (assq fn delta)) 0))

(defun justify-probe--ms (delta fn)
  "Inclusive milliseconds of FN in DELTA."
  (* 1000.0 (or (nth 2 (assq fn delta)) 0.0)))

(defvar justify-probe--call-log nil
  "Recent attributed calls (plists :seq :fn :chain :ms :flush), newest first.")

(defconst justify-probe--attributed '(vertical-motion window-text-pixel-size)
  "Functions whose individual calls are logged with a caller chain.")

(defun justify-probe--callers (&optional limit keep-p3)
  "Return a string naming up to LIMIT (default 3) callers on the stack.
Nearest caller first.  Pass-3 itself is omitted unless KEEP-P3."
  (let ((i 0) (limit (or limit 3)) frame names)
    (while (and (setq frame (backtrace-frame i)) (< (length names) limit))
      (let ((f (nth 1 frame)))
        (when (and (car frame) f (symbolp f) (fboundp f)
                   (not (special-form-p f)) (not (macrop f))
                   (or keep-p3 (not (eq f 'face-extra--dispatch-pass3)))
                   (not (string-match-p
                         "\\`\\(justify-probe\\|apply\\|funcall\\|run-hook\\|byte-code\\|ad-\\|advice\\|backtrace\\)"
                         (symbol-name f)))
                   (not (memq f names)))
          (push f names)))
      (cl-incf i))
    (mapconcat (lambda (s)
                 (replace-regexp-in-string
                  "\\`\\(text-align\\|face-extra\\)--" "" (symbol-name s)))
               (nreverse names) "<")))

(defun justify-probe--around (fn orig &rest args)
  "Around advice for FN: count every call, time the outermost one.
For `justify-probe--attributed' functions also log each call with its callers."
  (let* ((e (assq fn justify-probe--stats))
         (outer (not (get fn 'justify-probe-active)))
         (attrib (memq fn justify-probe--attributed))
         (chain (and attrib
                     (ignore-errors
                       (replace-regexp-in-string
                        (concat "\\`" (regexp-quote (symbol-name fn)) "<?") ""
                        (justify-probe--callers 5 t)))))
         (t0 (float-time)))
    (when e (cl-incf (nth 1 e)))
    (when outer (put fn 'justify-probe-active t))
    (unwind-protect (apply orig args)
      (let ((dt (- (float-time) t0)))
        (when outer
          (put fn 'justify-probe-active nil)
          (let ((e2 (assq fn justify-probe--stats)))
            (when e2 (cl-incf (nth 2 e2) dt))))
        (when attrib
          (push (list :seq (cl-incf justify-probe--seq) :fn fn :chain chain
                      :ms (* 1000.0 dt) :flush justify-probe--in-flush)
                justify-probe--call-log)
          (when (> (length justify-probe--call-log) 4000)
            (setcdr (nthcdr 2999 justify-probe--call-log) nil)))))))

(defun justify-probe--p3-around (orig &rest args)
  "Around advice for pass 3: log who called it and what it cost."
  (let ((chain (ignore-errors (justify-probe--callers)))
        (vm0 (justify-probe--n justify-probe--stats 'vertical-motion))
        (t0 (float-time)))
    (unwind-protect (apply orig args)
      (push (list :seq (cl-incf justify-probe--seq)
                  :chain chain
                  :chars (and (numberp (nth 0 args)) (numberp (nth 1 args))
                              (- (nth 1 args) (nth 0 args)))
                  :ms (* 1000.0 (- (float-time) t0))
                  :vm (- (justify-probe--n justify-probe--stats 'vertical-motion) vm0)
                  :flush justify-probe--in-flush)
            justify-probe--p3-log)
      (when (> (length justify-probe--p3-log) 600)
        (setcdr (nthcdr 499 justify-probe--p3-log) nil)))))

(defun justify-probe--flush-around (orig &rest args)
  "Around advice for the idle flush: log it and keep its cost out of the counters."
  (let ((before (justify-probe--snapshot))
        (t0 (float-time))
        (justify-probe--in-flush t))
    (unwind-protect (apply orig args)
      (let ((after (justify-probe--snapshot)))
        (cl-incf justify-probe--flush-count)
        (push (list :label justify-probe--label
                    :ms (* 1000.0 (- (float-time) t0))
                    :delta (justify-probe--delta before after))
              justify-probe--flushes)
        (setq justify-probe--stats (mapcar #'copy-sequence before))))))

(defvar justify-probe--ff-log nil
  "Recent `font-lock-flush' calls, newest first.
Plists with :t :chain :beg :end :whole.")

(defun justify-probe--ff-around (orig &optional beg end &rest rest)
  "Around advice for `font-lock-flush': log who asked and how much."
  (ignore-errors
    (push (list :t (float-time)
                :chain (justify-probe--callers 6 t)
                :beg beg :end end
                :whole (or (null beg)
                           (and (<= beg (point-min)) end (>= end (point-max))))
                :buf (buffer-name))
          justify-probe--ff-log)
    (when (> (length justify-probe--ff-log) 600)
      (setcdr (nthcdr 499 justify-probe--ff-log) nil)))
  (apply orig beg end rest))

(defun justify-probe--install-advice ()
  "Install counting advice (idempotent)."
  (unless justify-probe--stats (justify-probe--reset-stats))
  (advice-add 'font-lock-flush :around #'justify-probe--ff-around)
  (dolist (fn justify-probe-functions)
    (unless (assq fn justify-probe--advices)
      (let ((adv (apply-partially #'justify-probe--around fn)))
        (advice-add fn :around adv)
        (push (cons fn adv) justify-probe--advices))))
  (when (fboundp 'face-extra--pass3-flush-callback)
    (advice-add 'face-extra--pass3-flush-callback
                :around #'justify-probe--flush-around))
  (when (fboundp 'face-extra--dispatch-pass3)
    (advice-add 'face-extra--dispatch-pass3
                :around #'justify-probe--p3-around)))

(defun justify-probe--remove-advice ()
  "Remove all advice installed by `justify-probe--install-advice'."
  (dolist (cell justify-probe--advices)
    (advice-remove (car cell) (cdr cell)))
  (setq justify-probe--advices nil)
  (advice-remove 'font-lock-flush #'justify-probe--ff-around)
  (advice-remove 'face-extra--pass3-flush-callback
                 #'justify-probe--flush-around)
  (advice-remove 'face-extra--dispatch-pass3 #'justify-probe--p3-around))

;;;; Per-keystroke recording -------------------------------------------

(defun justify-probe--typing-p ()
  "Non-nil when `this-command' is a face-extra typing command."
  (and (boundp 'face-extra--typing-commands)
       (memq this-command face-extra--typing-commands)))

(defun justify-probe--finalize (&optional timed)
  "Move the pending record to the log.  TIMED non-nil means the idle timer fired."
  (when justify-probe--timer
    (cancel-timer justify-probe--timer)
    (setq justify-probe--timer nil))
  (when justify-probe--rec
    (let* ((rec justify-probe--rec)
           (now (float-time))
           (total (justify-probe--delta (plist-get rec :snap-pre)
                                        (justify-probe--snapshot))))
      (setq rec (plist-put rec :redisplay-ms
                           (and timed (* 1000.0 (- now (plist-get rec :t-post))))))
      (setq rec (plist-put rec :total total))
      (setq rec (plist-put rec :p3
                           (reverse
                            (cl-remove-if-not
                             (lambda (e) (and (> (plist-get e :seq) (plist-get rec :seq0))
                                              (not (plist-get e :flush))))
                             justify-probe--p3-log))))
      (setq rec (plist-put rec :calls
                           (reverse
                            (cl-remove-if-not
                             (lambda (e) (and (> (plist-get e :seq) (plist-get rec :seq0))
                                              (not (plist-get e :flush))))
                             justify-probe--call-log))))
      (setq rec (plist-put rec :snap-pre nil))
      ;; Health figures, taken after redisplay so they don't add to the
      ;; measured command time.
      (setq rec (plist-put rec :gc-ms
                           (* 1000.0 (- gc-elapsed (or (plist-get rec :gc0) gc-elapsed)))))
      (setq rec (plist-put rec :overlays
                           (length (overlays-in (point-min) (point-max)))))
      (setq rec (plist-put rec :undo (if (listp buffer-undo-list)
                                         (length buffer-undo-list)
                                       0)))
      (setq rec (plist-put rec :timers (length timer-list)))
      (setq rec (plist-put rec :idle-timers (length timer-idle-list)))
      (push rec justify-probe--log)
      (when (> (length justify-probe--log) 3000)
        (setcdr (nthcdr 2499 justify-probe--log) nil))
      (setq justify-probe--rec nil))))

(defun justify-probe--idle ()
  "Idle-0 timer: redisplay for the last keystroke has completed."
  (setq justify-probe--timer nil)
  (justify-probe--finalize t))

(defun justify-probe--pre ()
  "First `pre-command-hook' function: start timing a typing command."
  (condition-case err
      (progn
        (justify-probe--finalize nil)
        (if (justify-probe--typing-p)
            (setq justify-probe--t-pre (float-time)
                  justify-probe--gap (and justify-probe--t-last-post
                                          (- (float-time) justify-probe--t-last-post))
                  justify-probe--gc-pre gc-elapsed
                  justify-probe--seq-pre justify-probe--seq
                  justify-probe--flushes-before (- justify-probe--flush-count
                                                   justify-probe--flush-count-pre)
                  justify-probe--flush-count-pre justify-probe--flush-count
                  justify-probe--snap-pre (justify-probe--snapshot))
          (setq justify-probe--t-pre nil)))
    (error (message "justify-probe pre: %S" err))))

(defun justify-probe--post ()
  "Last `post-command-hook' function: record command time, arm idle timer."
  (condition-case err
      (when justify-probe--t-pre
        (let ((now (float-time)))
          (setq justify-probe--rec
                (list :label justify-probe--label
                      :cmd this-command
                      :space (eql last-command-event ?\s)
                      :cmd-ms (* 1000.0 (- now justify-probe--t-pre))
                      :t-post now
                      :seq0 justify-probe--seq-pre
                      :gc0 justify-probe--gc-pre
                      :gap justify-probe--gap
                      :flushes-before justify-probe--flushes-before
                      :snap-pre justify-probe--snap-pre))
          (setq justify-probe--timer
                (run-with-idle-timer 0 nil #'justify-probe--idle))
          (setq justify-probe--t-last-post now)
          (setq justify-probe--t-pre nil)))
    (error (message "justify-probe post: %S" err))))

;;;###autoload
(define-minor-mode justify-probe-mode
  "Buffer-local per-keystroke cost probe for justify (see file commentary)."
  :lighter " JProbe"
  (if justify-probe-mode
      (progn
        (justify-probe--install-advice)
        (add-hook 'pre-command-hook #'justify-probe--pre -90 t)
        (add-hook 'post-command-hook #'justify-probe--post 90 t))
    (remove-hook 'pre-command-hook #'justify-probe--pre t)
    (remove-hook 'post-command-hook #'justify-probe--post t)
    (unless (cl-some (lambda (b) (buffer-local-value 'justify-probe-mode b))
                     (buffer-list))
      (justify-probe--remove-advice))))

;;;; Commands ----------------------------------------------------------

(defun justify-probe-label (label)
  "Tag subsequent records with LABEL (e.g. \"start\" or \"end\")."
  (interactive "sLabel: ")
  (justify-probe--finalize nil)
  (setq justify-probe--label label)
  (message "justify-probe label: %s" label))

(defun justify-probe-clear ()
  "Discard all records and zero the counters."
  (interactive)
  (setq justify-probe--log nil
        justify-probe--flushes nil
        justify-probe--p3-log nil
        justify-probe--call-log nil
        justify-probe--ff-log nil
        justify-probe--rec nil)
  (justify-probe--reset-stats)
  (message "justify-probe cleared"))

(defun justify-probe-type (string &optional interval)
  "Type STRING at point, one character per INTERVAL seconds (default 0.15).
Characters are fed through `unread-command-events' from a timer so each
goes through the normal command loop, with redisplay between keys.
DEL (character 127) deletes backward.  Best effort: if Emacs does not
pick the events up, type by hand instead."
  (interactive "sType string: ")
  (let ((chars (append string nil))
        (interval (or interval 0.15))
        timer)
    (setq timer
          (run-with-timer
           0.3 interval
           (lambda ()
             (if chars
                 (push (pop chars) unread-command-events)
               (cancel-timer timer)))))))

;;;; Health snapshot ---------------------------------------------------

(defun justify-probe--count-runs (prop)
  "Number of maximal runs in the buffer where PROP is non-nil."
  (let ((pos (point-min)) (n 0))
    (while (< pos (point-max))
      (let ((next (or (next-single-property-change pos prop) (point-max))))
        (when (get-text-property pos prop) (cl-incf n))
        (setq pos next)))
    n))

(defun justify-probe--count-by (items keyfn)
  "Return an alist (KEY . COUNT) of ITEMS grouped by KEYFN, largest first."
  (let (alist)
    (dolist (it items)
      (let* ((k (funcall keyfn it)) (c (assoc k alist)))
        (if c (cl-incf (cdr c)) (push (cons k 1) alist))))
    (sort alist (lambda (a b) (> (cdr a) (cdr b))))))

;;;###autoload
(defun justify-probe-health ()
  "Show a snapshot of state that could accumulate and slow typing down.
Run it early and again after a long session, and compare."
  (interactive)
  (let ((buf (current-buffer))
        (out (get-buffer-create "*justify-probe-health*")))
    (with-current-buffer out
      (let ((inhibit-read-only t)) (erase-buffer)))
    (cl-flet ((say (fmt &rest args)
                (with-current-buffer out
                  (let ((inhibit-read-only t))
                    (goto-char (point-max))
                    (insert (apply #'format fmt args) "\n")))))
      (with-current-buffer buf
        (say "justify-probe health — %s  (%s)" (buffer-name) (format-time-string "%F %T"))
        (say "emacs uptime: %s" (emacs-uptime))
        (say "GC: %d collections, %.2f s total, gc-cons-threshold %s"
             gcs-done gc-elapsed gc-cons-threshold)
        (say "buffer size %d chars, undo list %d entries" (buffer-size)
             (if (listp buffer-undo-list) (length buffer-undo-list) 0))
        (let ((ovs (overlays-in (point-min) (point-max))))
          (say "overlays: %d" (length ovs))
          (dolist (c (seq-take (justify-probe--count-by
                                ovs (lambda (o) (mapconcat #'symbol-name
                                                           (sort (cl-loop for (k _) on (overlay-properties o) by #'cddr
                                                                          collect k)
                                                                 (lambda (a b) (string< (symbol-name a) (symbol-name b))))
                                                           " ")))
                               8))
            (say "    %5d  %s" (cdr c) (truncate-string-to-width (car c) 90))))
        (say "text-property runs: display %d, line-prefix %d, wrap-prefix %d, face %d, invisible %d"
             (justify-probe--count-runs 'display)
             (justify-probe--count-runs 'line-prefix)
             (justify-probe--count-runs 'wrap-prefix)
             (justify-probe--count-runs 'face)
             (justify-probe--count-runs 'invisible))
        (say "timers: %d regular, %d idle" (length timer-list) (length timer-idle-list))
        (dolist (c (seq-take (justify-probe--count-by
                              (append timer-list timer-idle-list)
                              (lambda (tm) (let ((f (timer--function tm)))
                                             (if (symbolp f) (symbol-name f) "<closure>"))))
                             10))
          (say "    %5d  %s" (cdr c) (car c)))
        (dolist (h '(pre-command-hook post-command-hook after-change-functions
                     before-change-functions jit-lock-functions
                     window-scroll-functions window-size-change-functions
                     font-lock-extend-region-functions
                     fontification-functions))
          (when (boundp h)
            (say "%s (local+global): %S" h
                 (cl-remove-if-not (lambda (x) (and x (symbolp x) (not (eq x t))))
                                   (append (symbol-value h)
                                           (and (local-variable-p h) (default-value h)))))))
        (dolist (f '(font-lock-fontify-keywords-region font-lock-ensure
                     vertical-motion window-text-pixel-size
                     face-extra--dispatch-pass3 face-extra--pass3-flush-callback))
          (when (fboundp f)
            (let (n)
              (setq n 0)
              (advice-mapc (lambda (&rest _) (cl-incf n)) f)
              (say "advice on %s: %d" f n))))
        (dolist (v '(text-align--char-width-cache face-extra--line-spans-table))
          (when (and (boundp v) (hash-table-p (symbol-value v)))
            (say "%s: %d entries" v (hash-table-count (symbol-value v)))))))
    (pop-to-buffer out)
    (special-mode)))

;;;; Report ------------------------------------------------------------

(defun justify-probe--short-cmd (cmd)
  "Short display name for command symbol CMD."
  (truncate-string-to-width
   (replace-regexp-in-string "\\`\\(org-\\|evil-\\|self-\\)" ""
                             (if cmd (symbol-name cmd) "?"))
   12))

(defun justify-probe--median (xs)
  "Median of the numbers XS, or nil."
  (when xs
    (nth (/ (length xs) 2) (sort (copy-sequence xs) #'<))))

(defun justify-probe--max (xs)
  "Maximum of XS, or nil."
  (when xs (apply #'max xs)))

(defun justify-probe--fmt (x &optional fmt)
  "Format X with FMT (default \"%.1f\"), or \"-\" when nil."
  (if x (format (or fmt "%.1f") x) "-"))

(defun justify-probe--group-rows (records keyfn)
  "Group RECORDS by KEYFN, preserving first-seen order of keys."
  (let (keys groups)
    (dolist (r (reverse records))
      (let ((k (funcall keyfn r)))
        (unless (member k keys) (setq keys (append keys (list k))))
        (push r (alist-get k groups nil nil #'equal))))
    (mapcar (lambda (k) (cons k (nreverse (cdr (assoc k groups))))) keys)))

(defun justify-probe-report ()
  "Show a summary of the recorded keystrokes and flushes."
  (interactive)
  (justify-probe--finalize nil)
  (let ((buf (get-buffer-create "*justify-probe*"))
        (log (reverse justify-probe--log)))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "justify-probe report\n====================\n\n")
        (insert "Per keystroke (medians; max in brackets).  vm = vertical-motion, "
                "wtps = window-text-pixel-size, p3 = face-extra--dispatch-pass3.\n"
                "Counts and ms cover command + redisplay, excluding idle flushes.\n\n")
        (insert (format "%-12s %-6s %4s | %-13s | %-13s | %-11s %-7s | %-11s %-7s | %-9s\n"
                        "label" "kind" "n" "cmd ms" "redisplay ms"
                        "vm n" "vm ms" "wtps n" "wtps ms" "p3 n"))
        (dolist (g (justify-probe--group-rows
                    log (lambda (r) (cons (plist-get r :label)
                                          (if (plist-get r :space) "space" "other")))))
          (let* ((rs (cdr g))
                 (cmd (mapcar (lambda (r) (plist-get r :cmd-ms)) rs))
                 (red (delq nil (mapcar (lambda (r) (plist-get r :redisplay-ms)) rs)))
                 (tot (lambda (fn) (mapcar (lambda (r) (justify-probe--n (plist-get r :total) fn)) rs)))
                 (totms (lambda (fn) (mapcar (lambda (r) (justify-probe--ms (plist-get r :total) fn)) rs)))
                 (mm (lambda (xs &optional fmt)
                       (format "%s [%s]"
                               (justify-probe--fmt (justify-probe--median xs) fmt)
                               (justify-probe--fmt (justify-probe--max xs) fmt)))))
            (insert (format "%-12s %-6s %4d | %-13s | %-13s | %-11s %-7s | %-11s %-7s | %-9s\n"
                            (car (car g)) (cdr (car g)) (length rs)
                            (funcall mm cmd)
                            (funcall mm red)
                            (funcall mm (funcall tot 'vertical-motion) "%d")
                            (justify-probe--fmt (justify-probe--median (funcall totms 'vertical-motion)))
                            (funcall mm (funcall tot 'window-text-pixel-size) "%d")
                            (justify-probe--fmt (justify-probe--median (funcall totms 'window-text-pixel-size)))
                            (justify-probe--fmt
                             (justify-probe--median (funcall tot 'face-extra--dispatch-pass3)) "%d")))))
        (insert "\nInclusive ms per keystroke by function (median [max]); not additive\n")
        (insert (format "%-12s %-6s %4s | %-14s | %-14s | %-14s | %-14s\n"
                        "label" "kind" "n" "vertical-motion" "p3" "dispatch(0-2)" "fontify-region"))
        (dolist (g (justify-probe--group-rows
                    log (lambda (r) (cons (plist-get r :label)
                                          (if (plist-get r :space) "space" "other")))))
          (let* ((rs (cdr g))
                 (col (lambda (fn)
                        (let ((xs (mapcar (lambda (r) (justify-probe--ms (plist-get r :total) fn)) rs)))
                          (format "%s [%s]"
                                  (justify-probe--fmt (justify-probe--median xs))
                                  (justify-probe--fmt (justify-probe--max xs)))))))
            (insert (format "%-12s %-6s %4d | %-14s | %-14s | %-14s | %-14s\n"
                            (car (car g)) (cdr (car g)) (length rs)
                            (funcall col 'vertical-motion)
                            (funcall col 'face-extra--dispatch-pass3)
                            (funcall col 'face-extra--dispatch)
                            (funcall col 'font-lock-fontify-region)))))
        (insert "\nPass-3 calls (non-flush) by caller chain, nearest caller first\n")
        (insert (format "%-12s %-44s %4s %8s %8s %8s\n"
                        "label" "caller chain" "n" "ms med" "vm med" "chars med"))
        (let (all)
          (dolist (r log)
            (dolist (c (plist-get r :p3))
              (push (cons (plist-get r :label) c) all)))
          (dolist (g (justify-probe--group-rows
                      (nreverse all)
                      (lambda (lc) (cons (car lc) (or (plist-get (cdr lc) :chain) "?")))))
            (let ((cs (mapcar #'cdr (cdr g))))
              (insert (format "%-12s %-44s %4d %8s %8s %8s\n"
                              (car (car g)) (cdr (car g)) (length cs)
                              (justify-probe--fmt
                               (justify-probe--median (mapcar (lambda (c) (plist-get c :ms)) cs)))
                              (justify-probe--fmt
                               (justify-probe--median (mapcar (lambda (c) (plist-get c :vm)) cs)) "%d")
                              (justify-probe--fmt
                               (justify-probe--median
                                (delq nil (mapcar (lambda (c) (plist-get c :chars)) cs)))
                               "%d"))))))
        (insert "\nvertical-motion / window-text-pixel-size by caller chain\n"
                "(per-keystroke averages over all keystrokes with that label; "
                "chain = nearest caller first; sorted by ms)\n")
        (insert (format "%-12s %-6s %-52s %7s %8s\n"
                        "label" "fn" "caller chain" "calls/k" "ms/k"))
        (dolist (lg (justify-probe--group-rows log (lambda (r) (plist-get r :label))))
          (let ((nkeys (length (cdr lg))) (rows nil))
            (dolist (g (justify-probe--group-rows
                        (apply #'append (mapcar (lambda (r) (plist-get r :calls)) (cdr lg)))
                        (lambda (c) (cons (plist-get c :fn) (or (plist-get c :chain) "?")))))
              (push (list (car g) (length (cdr g))
                          (apply #'+ (mapcar (lambda (c) (plist-get c :ms)) (cdr g))))
                    rows))
            (dolist (row (seq-take (sort rows (lambda (a b) (> (nth 2 a) (nth 2 b)))) 8))
              (insert (format "%-12s %-6s %-52s %7.1f %8.1f\n"
                              (car lg)
                              (if (eq (car (car row)) 'vertical-motion) "vm" "wtps")
                              (truncate-string-to-width (cdr (car row)) 52)
                              (/ (float (nth 1 row)) nkeys)
                              (/ (nth 2 row) nkeys))))))
        (insert (format "\nTrend: %d-keystroke buckets in time order, all labels\n"
                        justify-probe-trend-bucket))
        (insert (format "%3s %-14s %6s | %7s %6s %6s | %8s %6s %6s %6s\n"
                        "#" "label(s)" "min" "cmd med" "vm med" "gc max"
                        "overlays" "undo" "timers" "idle-t"))
        (let ((i 0) (t-first (and log (plist-get (car log) :t-post))))
          (dolist (chunk (seq-partition log justify-probe-trend-bucket))
            (let ((labels (delete-dups (mapcar (lambda (r) (plist-get r :label)) chunk)))
                  (last (car (last chunk))))
              (insert (format "%3d %-14s %6.1f | %7s %6s %6s | %8d %6d %6d %6d\n"
                              (cl-incf i)
                              (truncate-string-to-width (mapconcat #'identity labels ",") 14)
                              (/ (- (plist-get (car chunk) :t-post) t-first) 60.0)
                              (justify-probe--fmt
                               (justify-probe--median (mapcar (lambda (r) (plist-get r :cmd-ms)) chunk)))
                              (justify-probe--fmt
                               (justify-probe--median
                                (mapcar (lambda (r) (justify-probe--n (plist-get r :total) 'vertical-motion))
                                        chunk))
                               "%d")
                              (justify-probe--fmt
                               (justify-probe--max (mapcar (lambda (r) (or (plist-get r :gc-ms) 0.0)) chunk)))
                              (or (plist-get last :overlays) 0)
                              (or (plist-get last :undo) 0)
                              (or (plist-get last :timers) 0)
                              (or (plist-get last :idle-timers) 0))))))
        (insert "\nIdle flushes\n------------\n")
        (insert (format "%-12s %4s | %-9s %-9s | %-9s %-9s\n"
                        "label" "n" "ms med" "ms total" "vm n med" "wtps n med"))
        (dolist (g (justify-probe--group-rows
                    (reverse justify-probe--flushes)
                    (lambda (r) (plist-get r :label))))
          (let* ((rs (cdr g))
                 (ms (mapcar (lambda (r) (plist-get r :ms)) rs)))
            (insert (format "%-12s %4d | %-9s %-9s | %-9s %-9s\n"
                            (car g) (length rs)
                            (justify-probe--fmt (justify-probe--median ms))
                            (justify-probe--fmt (apply #'+ ms))
                            (justify-probe--fmt
                             (justify-probe--median
                              (mapcar (lambda (r) (justify-probe--n (plist-get r :delta) 'vertical-motion)) rs))
                             "%d")
                            (justify-probe--fmt
                             (justify-probe--median
                              (mapcar (lambda (r) (justify-probe--n (plist-get r :delta) 'window-text-pixel-size)) rs))
                             "%d")))))
        (insert "\nSlow keystrokes (command > 300 ms)\n---------------------------------\n")
        (insert (format "%-10s %-14s %7s %8s %7s %7s %7s %7s %3s\n"
                        "label" "command" "gap s" "cmd ms" "gc ms" "vm ms" "p3 ms" "red ms" "F"))
        (dolist (r log)
          (when (> (plist-get r :cmd-ms) 300)
            (let ((tot (plist-get r :total)))
              (insert (format "%-10s %-14s %7s %8s %7s %7s %7s %7s %3d\n"
                              (plist-get r :label)
                              (justify-probe--short-cmd (plist-get r :cmd))
                              (justify-probe--fmt (plist-get r :gap))
                              (justify-probe--fmt (plist-get r :cmd-ms))
                              (justify-probe--fmt (plist-get r :gc-ms))
                              (justify-probe--fmt (justify-probe--ms tot 'vertical-motion))
                              (justify-probe--fmt (justify-probe--ms tot 'face-extra--dispatch-pass3))
                              (justify-probe--fmt (plist-get r :redisplay-ms))
                              (or (plist-get r :flushes-before) 0))))))
        ;; Who calls font-lock-flush?  Whole-buffer flushes make redisplay
        ;; refontify (and re-run pass 3 on) the entire visible window.
        (insert "\nfont-lock-flush calls by caller chain (all keystrokes)\n")
        (insert "-----------------------------------------------------\n")
        (insert (format "%5s %5s  %s\n" "n" "whole" "chain (nearest caller first)"))
        (dolist (g (sort (justify-probe--group-rows
                          (reverse justify-probe--ff-log)
                          (lambda (e) (plist-get e :chain)))
                         (lambda (a b) (> (length (cdr a)) (length (cdr b))))))
          (insert (format "%5d %5d  %s\n" (length (cdr g))
                          (cl-count-if (lambda (e) (plist-get e :whole)) (cdr g))
                          (car g))))
        (insert "\nflushes preceding each slow keystroke (since the previous one finished)\n")
        (insert "-----------------------------------------------------------------------\n")
        (let ((prev-t nil))
          (dolist (r log)
            (let ((tp (plist-get r :t-post)))
              (when (and (> (plist-get r :cmd-ms) 300) prev-t)
                (let ((es (cl-remove-if-not
                           (lambda (e) (and (> (plist-get e :t) prev-t)
                                            (<= (plist-get e :t) tp)))
                           (reverse justify-probe--ff-log))))
                  (insert (format "key cmd %.0f ms: %d flush call(s)\n"
                                  (plist-get r :cmd-ms) (length es)))
                  (dolist (e (seq-take es 12))
                    (insert (format "   %s %s-%s  %s\n"
                                    (if (plist-get e :whole) "WHOLE" "part ")
                                    (or (plist-get e :beg) "nil")
                                    (or (plist-get e :end) "nil")
                                    (plist-get e :chain))))))
              (setq prev-t tp))))
        (insert "\nLast 40 keystrokes\n------------------\n")
        (insert (format "%-10s %-6s %-12s %6s %7s %7s %4s %7s %4s %7s %6s  %s\n"
                        "label" "key" "command" "gap s" "cmd ms" "red ms" "vm" "vm ms" "wtps"
                        "p3 ms" "gc ms" "pass-3 calls: chain(chars,vm,ms)"))
        (dolist (r (last log 40))
          (let ((tot (plist-get r :total)))
            (insert (format "%-10s %-6s %-12s %6s %7s %7s %4d %7s %4d %7s %6s  %s\n"
                            (plist-get r :label)
                            (concat (if (plist-get r :space) "SPC" "-")
                                    (if (> (or (plist-get r :flushes-before) 0) 0) "+F" ""))
                            (justify-probe--short-cmd (plist-get r :cmd))
                            (justify-probe--fmt (plist-get r :gap))
                            (justify-probe--fmt (plist-get r :cmd-ms))
                            (justify-probe--fmt (plist-get r :redisplay-ms))
                            (justify-probe--n tot 'vertical-motion)
                            (justify-probe--fmt (justify-probe--ms tot 'vertical-motion))
                            (justify-probe--n tot 'window-text-pixel-size)
                            (justify-probe--fmt (justify-probe--ms tot 'face-extra--dispatch-pass3))
                            (justify-probe--fmt (plist-get r :gc-ms))
                            (mapconcat
                             (lambda (c)
                               (format "%s(%s,%d,%.0f)" (or (plist-get c :chain) "?")
                                       (or (plist-get c :chars) "?")
                                       (or (plist-get c :vm) 0) (plist-get c :ms)))
                             (plist-get r :p3) " "))))))
      (special-mode)
      (goto-char (point-min)))
    (pop-to-buffer buf)))

;;;; CPU profile summary -----------------------------------------------

(defun justify-probe--frame-name (f)
  "Printable name for profiler backtrace element F."
  (cond ((symbolp f) (symbol-name f))
        ((subrp f) (subr-name f))
        ((stringp f) f)
        (t "<anonymous>")))

;;;###autoload
(defun justify-probe-profile-start ()
  "Start the CPU profiler (default sampling interval, 1 ms) for a typing run."
  (interactive)
  (require 'profiler)
  (when (profiler-running-p) (profiler-stop))
  (profiler-reset)
  (profiler-start 'cpu)
  (message "CPU profiler running; type, then M-x justify-probe-profile-stop"))

;;;###autoload
(defun justify-probe-profile-stop (&optional top)
  "Stop the CPU profiler and show a flat summary of the top TOP (30) functions.
`Inclusive' counts each function once per sample in which it is anywhere on
the stack; `self' counts only the innermost frame."
  (interactive "P")
  (require 'profiler)
  (let* ((top (if (integerp top) top 30))
         ;; Copy the log BEFORE stopping: `profiler-stop' empties the live table.
         (log (prog1 (copy-hash-table (profiler-cpu-log)) (profiler-stop)))
         (incl (make-hash-table :test #'equal))
         (self (make-hash-table :test #'equal))
         (total 0))
    (maphash
     (lambda (bt count)
       (cl-incf total count)
       ;; Backtraces are stored innermost-first and padded with nil.
       (let ((names (delete-dups
                     (mapcar #'justify-probe--frame-name (delq nil (append bt nil))))))
         (dolist (n names) (cl-incf (gethash n incl 0) count))
         (when names
           (cl-incf (gethash (car names) self 0) count))))
     log)
    (let ((buf (get-buffer-create "*justify-probe-profile*"))
          (ms-per (/ profiler-sampling-interval 1e6)))
      (with-current-buffer buf
        (let ((inhibit-read-only t))
          (erase-buffer)
          (insert (format "justify-probe CPU profile: %d samples (%.2f ms each, ≈ %.0f ms CPU)\n"
                          total ms-per (* total ms-per)))
          (dolist (spec `(("Inclusive (function anywhere on stack)" . ,incl)
                          ("Self (innermost frame)" . ,self)))
            (let (rows)
              (maphash (lambda (k v) (push (cons k v) rows)) (cdr spec))
              (setq rows (sort rows (lambda (a b) (> (cdr a) (cdr b)))))
              (insert (format "\n%s\n%7s %7s %9s  %s\n" (car spec) "samples" "%" "≈ms" "function"))
              (dolist (r (seq-take rows top))
                (insert (format "%7d %6.1f%% %9.0f  %s\n"
                                (cdr r) (* 100.0 (/ (float (cdr r)) (max total 1)))
                                (* ms-per (cdr r)) (car r))))))
          (goto-char (point-min)))
        (special-mode))
      (pop-to-buffer buf))))

;; Reloading this file while the mode is already on must re-install the
;; advice (the mode body only runs on enable).
(when (cl-some (lambda (b) (buffer-local-value 'justify-probe-mode b))
               (buffer-list))
  (justify-probe--install-advice))

(provide 'justify-probe)
;;; justify-probe.el ends here
