;;; typing-bench.el --- A/B timing of simulated typing  -*- lexical-binding: t; -*-

;; Personal benchmark helper; not part of any org-sty package.
;;
;; Usage: in the buffer you are working in, in evil INSERT state, put point
;; in the MIDDLE of a long wrapped paragraph (several visual lines above and
;; below point), then
;;
;;   M-x load-file RET .../test/typing-bench.el RET     (once)
;;   M-x face-extra-bench-typing RET
;;
;; The text is typed and deleted again, so the buffer is unchanged at the end
;; (the buffer is marked modified, though).  Undo records are suppressed.
;;
;; Running time is (keys x (cost per key + `face-extra-bench-pause')) x
;; settings x (rounds + 1), and the cost per key is hundreds of ms.

;;; Code:

(require 'cl-lib)

(defvar face-extra-bench-phrase "the quick brown fox jumps over "
  "Text typed per series, then deleted.
It has spaces, so the live-justify ring is exercised.")

(defvar face-extra-bench-long-pause 0.4
  "Seconds waited, outside the timing, after every third space.
Long enough for the idle flush (`face-extra--pass3-flush-delay') and other
idle timers to run, like a pause in real typing.  Counted separately while
typing and while deleting.")

(defvar face-extra-bench-pause 0.02
  "Seconds waited after each key, outside the timing.
The wait lets idle timers run.  The default is shorter than
`face-extra--pass3-flush-delay' (0.05 s), so the idle flush normally does
not run between keys, as when typing fast.  Use 0.1 to let it run.")

(defvar face-extra-bench-settings '(nil t)
  "Values of `face-extra-cur-col-motion' to compare, in alternation.
Set to (t) to run the same deterministic typing under the profiler.")

(defun face-extra-bench--key (key)
  "Run the command bound to KEY like the command loop would, then redisplay.
Return (COMMAND-SECONDS . REDISPLAY-SECONDS): pre/post-command hooks and the
command, versus the forced redisplay (jit-lock included)."
  (let* ((cmd (key-binding key))
         (this-command cmd)
         (last-command-event (aref key 0))
         (t0 (float-time))
         t1)
    (unless (commandp cmd) (user-error "No command on %S" key))
    (run-hooks 'pre-command-hook)
    (call-interactively cmd)
    (run-hooks 'post-command-hook)
    (setq t1 (float-time))
    (redisplay t)
    (cons (- t1 t0) (- (float-time) t1))))

(defvar face-extra-bench--waits nil
  "Per-key time beyond the requested pause, as (SECONDS STEP CHAR).")

(defun face-extra-bench--series ()
  "Type `face-extra-bench-phrase', then delete it.
Return (COMMAND-MS REDISPLAY-MS) per key; the pause is not counted."
  (let ((cmd 0.0) (red 0.0) (over 0.0)
        (keys (* 2 (length face-extra-bench-phrase))))
    (dolist (step '(type del))
      (let ((spaces 0))
        (dolist (ch (append face-extra-bench-phrase nil))
          (let ((r (face-extra-bench--key
                    (if (eq step 'type) (vector ch) (kbd "DEL")))))
            (cl-incf cmd (car r))
            (cl-incf red (cdr r)))
          (when (eq ch ?\s) (cl-incf spaces))
          (let* ((want (if (and (eq ch ?\s) (zerop (% spaces 3)))
                           face-extra-bench-long-pause
                         face-extra-bench-pause))
                 (t0 (float-time)))
            (sit-for want)
            ;; Time beyond the requested pause: idle timers (the pass-3
            ;; flush, render-ahead) and the redisplay `sit-for' does first.
            (let ((extra (max 0.0 (- (float-time) t0 want))))
              (cl-incf over extra)
              (push (list extra step ch) face-extra-bench--waits))))))
    (list (/ (* 1000.0 cmd) keys) (/ (* 1000.0 red) keys)
          (/ (* 1000.0 over) keys))))

(defun face-extra-bench--median (xs)
  (let ((s (sort (copy-sequence xs) #'<)))
    (nth (/ (length s) 2) s)))

;;;###autoload
(defun face-extra-bench-typing (&optional rounds)
  "Compare `face-extra-cur-col-motion' nil and t on identical typing.
Alternates `face-extra-bench-settings' ROUNDS times (default 6) after one
discarded warm-up round, and reports ms per keystroke for each setting,
split into command+hooks and redisplay.  Run with point mid-paragraph in
insert state.  Sampled validation is switched off for the run so it does
not add layout calls."
  (interactive "P")
  (let* ((rounds (if rounds (prefix-numeric-value rounds) 6))
         (old-motion face-extra-cur-col-motion)
         (old-sample face-extra-chain-sample)
         (buffer-undo-list t)
         (res (list (cons nil nil) (cons t nil))))
    (setq face-extra-bench--waits nil)
    (unwind-protect
        (progn
          (setq-local face-extra-chain-sample nil)
          (dotimes (i (1+ rounds))
            (dolist (setting face-extra-bench-settings)
              (setq-local face-extra-cur-col-motion setting)
              (message "typing bench: round %d/%d, CUR-COL %s" i rounds setting)
              (let ((r (face-extra-bench--series)))
                (when (> i 0)           ; round 0 is warm-up
                  (push r (cdr (assq setting res))))))))
      (setq-local face-extra-cur-col-motion old-motion)
      (setq-local face-extra-chain-sample old-sample))
    (dolist (c res)
      (when (cdr c)
        (let ((tot (mapcar (lambda (r) (+ (nth 0 r) (nth 1 r))) (cdr c)))
              (n (float (length (cdr c)))))
          (message "CUR-COL %-3s ms/key, %d rounds: total median %.0f | command+hooks mean %.0f | redisplay mean %.0f | wait overhead mean %.0f (not in total) | per round %S"
                   (car c) (length (cdr c))
                   (face-extra-bench--median tot)
                   (/ (apply #'+ (mapcar #'car (cdr c))) n)
                   (/ (apply #'+ (mapcar #'cadr (cdr c))) n)
                   (/ (apply #'+ (mapcar #'caddr (cdr c))) n)
                   (mapcar #'round (reverse tot))))))
    (message "slowest waits beyond the pause (ms, step, char): %S"
             (mapcar (lambda (w) (list (round (* 1000 (car w))) (cadr w)
                                       (string (caddr w))))
                     (seq-take (sort (copy-sequence face-extra-bench--waits)
                                     (lambda (a b) (> (car a) (car b))))
                               8)))))

(provide 'typing-bench)
;;; typing-bench.el ends here
