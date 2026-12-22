;;; face-extra-render-ahead.el --- Idle render-ahead for face-extra buffers -*- lexical-binding: t; -*-

;; Author: Brad
;; Keywords: faces, display, performance
;; Version: 0.1.0
;; Package-Requires: ((emacs "27.1") (cl-lib "0.5") (face-extra "0.1.0"))
;; URL: https://github.com/bradmont/org-sty.el

;;; Commentary:

;; `face-extra-render-ahead-mode' progressively pre-fontifies content ahead
;; of the visible window on idle, driving the full face-extra pipeline
;; (passes 0–3) so that scrolling into new content is instantaneous.
;;
;; An idle timer (`face-extra-render-ahead-idle-delay') finds the first
;; unfontified position past `window-end' and calls `jit-lock-fontify-now'
;; on a fixed-size chunk (`face-extra-render-ahead-chunk-chars'), re-arming
;; until the buffer is fully fontified.  Pass 3 (justify/alignment) fires
;; automatically because `face-extra--dispatch-pass3' is a registered
;; jit-lock function and its typing-command debounce gate does not suppress
;; it when `(current-idle-time)' is non-nil.  Window-resize staleness is
;; handled by the existing `window-size-change-functions' → `font-lock-flush'
;; path; no special treatment is needed here.
;;
;; Also a prerequisite for the page-layout height accumulator (Pass 4), which
;; reads `line-prefix' spacers off-screen.
;;
;; Usage: (add-hook 'org-mode-hook #'face-extra-render-ahead-mode)

;;; Code:

(require 'cl-lib)
(require 'jit-lock)


;;;; ================================================================
;;;; Section 1 — Customisation
;;;; ================================================================

(defgroup face-extra-render-ahead nil
  "Idle render-ahead for face-extra buffers."
  :group 'faces)

(defcustom face-extra-render-ahead-idle-delay 0.6
  "Seconds of idle time before each render-ahead tick fires.
Should be less than `face-extra--pass3-flush-delay' (default 2.0 s) so
pass-3 justify on visible content settles before render-ahead begins.
Increasing this reduces the chance that render-ahead competes with the
user during bursts of rapid scrolling."
  :type 'number
  :group 'face-extra-render-ahead)

(defcustom face-extra-render-ahead-chunk-chars 3000
  "Number of characters fontified per render-ahead idle tick.
Smaller values keep individual ticks short (< ~5 ms) at the cost of
needing more ticks to cover a full page.  Larger values cover more
ground per tick but may cause brief stalls on paragraphs with many
face-extra properties.  3000 characters covers roughly 50–60 body
lines at a typical prose line width."
  :type 'integer
  :group 'face-extra-render-ahead)

(defcustom face-extra-render-ahead-lookahead 0
  "Characters of additional lookahead beyond `window-end' before starting.
Zero means start immediately after `window-end'.  A positive value
leaves a gap so that render-ahead does not immediately fire on content
that is about to enter the window via a small scroll, reducing redundant
work when the user is reading slowly."
  :type 'integer
  :group 'face-extra-render-ahead)


;;;; ================================================================
;;;; Section 2 — Buffer-local state
;;;; ================================================================

;; Forward declaration: `define-minor-mode' in Section 5 creates this
;; buffer-local variable.  Declaring it here silences byte-compiler
;; "free variable" warnings in the hook functions defined in Sections 3–4.
(defvar-local face-extra-render-ahead-mode nil)

(defvar-local face-extra-render-ahead--timer nil
  "Buffer-local idle timer for the next render-ahead tick, or nil.")

(defvar-local face-extra-render-ahead--exhausted nil
  "Non-nil when the whole buffer is fontified and no tick is needed.
Reset to nil by `face-extra-render-ahead--on-scroll' so that scrolling
into new content re-arms the timer.")


;;;; ================================================================
;;;; Section 3 — Core logic
;;;; ================================================================

(defun face-extra-render-ahead--cancel ()
  "Cancel the pending render-ahead timer for the current buffer, if any."
  (when face-extra-render-ahead--timer
    (cancel-timer face-extra-render-ahead--timer)
    (setq face-extra-render-ahead--timer nil)))

(defun face-extra-render-ahead--schedule ()
  "Schedule a render-ahead tick for the current buffer.
If the buffer is already fully fontified (`face-extra-render-ahead--exhausted'
is non-nil), this is a no-op."
  (unless face-extra-render-ahead--exhausted
    (face-extra-render-ahead--cancel)
    (setq face-extra-render-ahead--timer
          (run-with-idle-timer face-extra-render-ahead-idle-delay nil
                               #'face-extra-render-ahead--tick
                               (current-buffer)))))

(defun face-extra-render-ahead--frontier ()
  "Return the first unfontified position past `window-end', or nil if done.
Takes the maximum `window-end' across all live windows on this buffer."
  (let* ((max-wend (cl-loop for w in (get-buffer-window-list nil nil t)
                            maximize (window-end w t)))
         (start (min (+ max-wend face-extra-render-ahead-lookahead)
                     (point-max))))
    (if (get-text-property start 'fontified)
        (let ((pos (next-single-property-change start 'fontified
                                                nil (point-max))))
          (and pos (not (get-text-property pos 'fontified)) pos))
      start)))

(defun face-extra-render-ahead--tick (buf)
  "Fontify one chunk past `window-end' in BUF, then re-arm if more remains."
  (when (buffer-live-p buf)
    (with-current-buffer buf
      (when (and face-extra-render-ahead-mode
                 (bound-and-true-p jit-lock-mode))
        (let ((frontier (face-extra-render-ahead--frontier)))
          (if (null frontier)
              (setq face-extra-render-ahead--exhausted t
                    face-extra-render-ahead--timer nil)
            (let ((chunk-end (min (+ frontier face-extra-render-ahead-chunk-chars)
                                  (point-max))))
              (jit-lock-fontify-now frontier chunk-end)
              (if (< chunk-end (point-max))
                  (face-extra-render-ahead--schedule)
                (setq face-extra-render-ahead--exhausted t
                      face-extra-render-ahead--timer nil)))))))))


;;;; ================================================================
;;;; Section 4 — Scroll and change hooks
;;;; ================================================================

(defun face-extra-render-ahead--on-scroll (&rest _)
  "Re-arm the render-ahead timer after a scroll event."
  (when face-extra-render-ahead-mode
    (setq face-extra-render-ahead--exhausted nil)
    (face-extra-render-ahead--schedule)))

(defun face-extra-render-ahead--on-change (_beg _end _len)
  "Clear the exhausted flag after a buffer modification.
Does not immediately re-schedule; the next scroll or timer tick picks up."
  (when face-extra-render-ahead-mode
    (setq face-extra-render-ahead--exhausted nil)))


;;;; ================================================================
;;;; Section 5 — Minor mode
;;;; ================================================================

;;;###autoload
(define-minor-mode face-extra-render-ahead-mode
  "Pre-fontify content ahead of the visible window on idle.

Calls `jit-lock-fontify-now' in chunks past `window-end', driving the full
face-extra pipeline (passes 0–3) so scrolling into new content is
instantaneous.  Requires `jit-lock-mode' to be active."
  :lighter " RA"
  :group 'face-extra-render-ahead
  (if face-extra-render-ahead-mode
      (progn
        (unless (bound-and-true-p jit-lock-mode)
          (user-error "face-extra-render-ahead-mode requires jit-lock-mode"))
        (add-hook 'window-scroll-functions
                  #'face-extra-render-ahead--on-scroll nil t)
        (add-hook 'after-change-functions
                  #'face-extra-render-ahead--on-change nil t)
        (setq face-extra-render-ahead--exhausted nil)
        (face-extra-render-ahead--schedule))
    ;; Disable: cancel timer and remove hooks.
    (face-extra-render-ahead--cancel)
    (remove-hook 'window-scroll-functions
                 #'face-extra-render-ahead--on-scroll t)
    (remove-hook 'after-change-functions
                 #'face-extra-render-ahead--on-change t)
    (setq face-extra-render-ahead--exhausted nil)))


(provide 'face-extra-render-ahead)
;;; face-extra-render-ahead.el ends here
