;;; org-sty-config.el --- Personal org-sty configuration -*- lexical-binding: t; -*-
;;
;; Author: Brad Stewart <brad@bradstewart.ca>
;; Created: September 10, 2026
;;
;; This file is not part of GNU Emacs.
;;
;;; Commentary:
;;
;; Personal configuration for org-sty, variable-spacing-mode, and
;; related minor modes.  Kept in the org-sty repo so it can be updated
;; alongside library changes.
;;
;; Face attributes are declared via the `:faces' key so they are
;; buffer-local and cleaned up automatically on re-apply.  Computed
;; values (e.g. background colours derived from the current theme) use
;; `org-sty-remap' from within `:eval'.
;;
;; The styles themselves live one per file in `doc-styles/' (default.el and
;; wp.el), loaded from here.  The default style :eval handles only mode
;; toggles; the wp-style :eval handles only mode enables and the body
;; spacing ratio.

;;; Code:

(require 'page-metrics)
(require 'org-footnote-extra)
(require 'variable-spacing)
;; The recycler-view prototype.  The `wp-vibe' style (doc-styles/wp-vibe.el)
;; starts it, with footnote zones, once the style is applied; for other
;; styles it is started by hand (`M-x rvt-mode', or `M-x rvt-accuracy-run'
;; for a measured run).
(require 'recycler-test)

;; TEMPORARY (step 8 line-record check): where `face-extra-chain-sample'
;; appends its mismatches and counter summaries.  Remove this, the two
;; lines in `wp-eval' that use it, and `test/chain-log.txt' in .gitignore
;; once no mismatch has shown up for long enough, or step 8 is done.
(defconst org-sty-config--chain-log
  (expand-file-name
   "test/chain-log.txt"
   (file-name-directory (or load-file-name buffer-file-name
                            default-directory))))

;; TEMPORARY (narrow-fontify probe): `test/fontify-narrow-probe.el' makes
;; font-lock refontify only the word around plain typing instead of the
;; whole paragraph (measured: font-lock 39% -> 2% of profile samples while
;; typing in a long paragraph).  Loaded here if present (it is an untracked
;; throwaway) and enabled in `wp-eval'.  Replace by a real implementation
;; in `face-extra' (AGENTS.md, "Performance status and outstanding work"),
;; then remove this, the `wp-eval' lines, and its entry in
;; `org-sty--known-eval-modes'.
(defconst org-sty-config--fnp-file
  (expand-file-name
   "test/fontify-narrow-probe.el"
   (file-name-directory (or load-file-name buffer-file-name
                            default-directory))))
(when (and (not (featurep 'fontify-narrow-probe))
           (file-exists-p org-sty-config--fnp-file))
  (load org-sty-config--fnp-file nil t))

;; TEMPORARY (narrow-measure probe): `test/narrow-measure-probe.el' narrows
;; the buffer to the row being measured for the pixel measurements in
;; `text-align--stamp' and `text-align--store-final-natural', so
;; `window-text-pixel-size' no longer scans back to the paragraph start
;; (measured: `text-align--stamp' ~15% -> ~2% of profile samples; ~0.25 ms
;; vs ~15 ms per call).  Loaded and enabled like the fontify probe above;
;; every `nmp-sample'th call is also measured plain and compared (set it
;; to 0 when profiling).  Replace by a real implementation in `face-extra'
;; (AGENTS.md), then remove this, the `wp-eval' lines, and its entry in
;; `org-sty--known-eval-modes'.
(defconst org-sty-config--nmp-file
  (expand-file-name
   "test/narrow-measure-probe.el"
   (file-name-directory (or load-file-name buffer-file-name
                            default-directory))))
(when (and (not (featurep 'narrow-measure-probe))
           (file-exists-p org-sty-config--nmp-file))
  (load org-sty-config--nmp-file nil t))

;; TEMPORARY (narrow-vm probe): `test/narrow-vm-probe.el' runs
;; `face-extra--vm1' from a narrowed row start, so `start_display' does not
;; scan back to the paragraph start (sampled: ~0.4 ms vs ~3.5 ms per call).
;; Same lifecycle as the two probes above.
(defconst org-sty-config--vmp-file
  (expand-file-name
   "test/narrow-vm-probe.el"
   (file-name-directory (or load-file-name buffer-file-name
                            default-directory))))
(when (and (not (featurep 'narrow-vm-probe))
           (file-exists-p org-sty-config--vmp-file))
  (load org-sty-config--vmp-file nil t))

;; TEMPORARY: the three probes append their DIFF lines, and a counter
;; summary every 20 recorded checks, to the same file as the chain log
;; (`org-sty-config--chain-log'), tagged fnp / nmp / vmp.  With the
;; sampled checks off (`org-sty-config-profile-setup') nothing is written.
(dolist (v '(fnp-log-file nmp-log-file vmp-log-file))
  (when (boundp v) (set v org-sty-config--chain-log)))

;; Forward declarations for the throwaway probes and debug switches that
;; `org-sty-config-profile-setup' touches (all guarded with `boundp').
(defvar fnp-sample)
(defvar nmp-sample)
(defvar vmp-sample)
(defvar text-align--debug)
(defvar text-align--debug-delete)
(defvar face-extra-chain-sample)
(defvar face-extra-chain-log-file)
(defvar face-extra-chain-debug)
(defvar face-extra-vline-debug)
(defvar corfu-auto)

(defun org-sty-config-profile-setup ()
  "Put this buffer in a known state for a profiler run, then say what it did.
Run it in the Org buffer you are going to type in, before
`profiler-start'.  It:
- turns the three throwaway probes (fontify, measure, vertical-motion)
  ON if they are off, without re-enabling one that is on (the fontify
  probe turns itself off if enabled twice);
- turns their sampled plain-vs-narrowed checks OFF (`fnp-sample',
  `nmp-sample' and `vmp-sample' = 0), which are slow by design;
- turns the face-extra chain sampling, chain log file and debug switches
  OFF in this buffer;
- turns flyspell, emojify, corfu (and its auto timer) and similar
  background noise OFF in this buffer;
- zeroes the probe and chain counters and runs a garbage collection.
It leaves `face-extra-reset-on-return-mode' as the style set it.  The
sample variables are global: to go back to checking, set them again
\(e.g. `(setq fnp-sample 10 nmp-sample 25 vmp-sample 25)') or restart."
  (interactive)
  (let (on missing off)
    ;; Probes on (never re-enable one that is already on).
    (dolist (m '(fontify-narrow-probe-mode narrow-measure-probe-mode
                 narrow-vm-probe-mode))
      (cond ((not (fboundp m)) (push m missing))
            ((and (boundp m) (symbol-value m)) (push m on))
            (t (funcall m 1) (push m on))))
    ;; Their slow checks off.
    (dolist (v '(fnp-sample nmp-sample vmp-sample))
      (when (boundp v) (set v 0)))
    ;; face-extra sampling, logging, debug off.
    (dolist (v '(face-extra-chain-sample face-extra-chain-log-file
                 face-extra-chain-debug face-extra-vline-debug))
      (when (boundp v) (set (make-local-variable v) nil)))
    (dolist (v '(text-align--debug text-align--debug-delete))
      (when (boundp v) (set v nil)))
    (when (and (boundp 'text-align-justify-debug-mode)
               text-align-justify-debug-mode)
      (text-align-justify-debug-mode -1))
    ;; Background noise off.
    (dolist (m '(flyspell-mode emojify-mode corfu-mode spell-fu-mode
                 jinx-mode))
      (when (and (fboundp m) (boundp m) (symbol-value m))
        (funcall m -1)
        (push m off)))
    (when (boundp 'corfu-auto)
      (setq-local corfu-auto nil))
    ;; Fresh counters, quiet heap.
    (dolist (f '(fnp-stats-reset nmp-stats-reset vmp-stats-reset
                 face-extra-chain-stats-reset))
      (when (fboundp f) (funcall f)))
    (garbage-collect)
    (message "profile setup: probes on %S; checks off; sampling/logs/debug off; turned off %S%s%s"
             (nreverse on) (nreverse off)
             (if missing (format "; NOT LOADED %S" missing) "")
             ;; A profile taken inside a recursive edit (e.g. a debugger
             ;; entered by accident) is not comparable: measured, the
             ;; redisplay share rises from ~16,500 to ~24,000 samples.
             (if (> (recursion-depth) 0)
                 (format "; WARNING: recursive edit depth %d, exit it (C-]) before profiling"
                         (recursion-depth))
               ""))))

;; Tracks the currently installed inline-quote font-lock keyword so that
;; re-applying the style (e.g. after a theme change) can remove the old
;; keyword before installing a fresh one with the updated background colour.
(defvar-local org-sty-config--inline-quote-keyword nil)

;; ---------------------------------------------------------------------------
;; Typographic display (prettify-symbols)
;; ---------------------------------------------------------------------------
;; Display-only: typed ASCII sequences are composed into typographic glyphs;
;; buffer text is unchanged and the raw text reappears at point.  Org's
;; export turns `---', `--' etc. into the same characters.  No ellipsis rule
;; by choice.

(require 'prog-mode)

(defconst org-sty-config-typographic-alist
  '(("---" . ?—) ("--" . ?–)
    ("``"  . ?“) ("''" . ?”)
    ("<->" . ?↔) ("->" . ?→) ("<-" . ?←) ("=>" . ?⇒)
    ("<="  . ?≤) (">=" . ?≥) ("!=" . ?≠) ("+-" . ?±)
    ("(c)" . ?©) ("(r)" . ?®) ("(tm)" . ?™))
  "Alist of (SEQUENCE . CHAR) shown by `org-sty-config-typography'.")

(defun org-sty-config--compose-p (start end match)
  "Return non-nil if MATCH between START and END should be composed.
The default `prettify-symbols' predicate is unusable in Org: the
double-quote character has string syntax (dashes inside quoted text
are refused) and the apostrophe has word syntax (a closing TeX quote
after a word is refused).  Rules: not part of a longer run of the same
character (`-----'); a pure-hyphen sequence must be surrounded by
whitespace (spaced-dash style; protects `--verbose'); never on an Org
table row."
  (let ((before (or (char-before start) ?\n))
        (after  (or (char-after end) ?\n)))
    (and (not (eq before (aref match 0)))
         (not (eq after (aref match (1- (length match)))))
         (or (not (string-match-p "\\`-+\\'" match))
             (and (memq before '(?\s ?\t ?\n ?\u00A0 ?\u202F))
                  (memq after  '(?\s ?\t ?\n ?\u00A0 ?\u202F))))
         (not (save-excursion
                (goto-char start)
                (beginning-of-line)
                (looking-at-p "[ \t]*|"))))))

(defun org-sty-config-typography ()
  "Enable typographic `prettify-symbols-mode' in the current buffer."
  (setq-local prettify-symbols-alist org-sty-config-typographic-alist
              prettify-symbols-compose-predicate #'org-sty-config--compose-p
              ;; Must be set before the mode is activated.
              prettify-symbols-unprettify-at-point 'right-edge)
  (prettify-symbols-mode 1))

;; ---------------------------------------------------------------------------
;; Theme-change refresh
;; ---------------------------------------------------------------------------
;; The `org-sty-remap' calls for block/quote/verse backgrounds and the
;; inline-quote font-lock keyword all derive colours from the current theme
;; via `face-background' / `color-darken-name'.  When the theme changes those
;; values become stale.  The advice below re-applies the full org-sty style
;; in every live buffer where `org-sty-mode' is active so that the `:eval'
;; block re-runs with fresh theme colours.
;;
;; `load-theme' is advised rather than `enable-theme' because it performs the
;; actual face recalculation; `enable-theme' may be called on an already-loaded
;; theme and would fire before faces are updated.  The advice is idempotent
;; (advice-add with the same symbol is a no-op if already installed).

(defun org-sty-config--on-theme-change (&rest _)
  "Refresh `org-sty-mode' in all live buffers after a theme load.
Called as after-advice on `load-theme'.  Iterates all buffers and calls
`org-sty-refresh' in each one where `org-sty-mode' is active, so that
theme-derived colours in `:eval' (block/quote/verse backgrounds, inline
quote font-lock keyword) are recalculated with the new theme."
  (dolist (buf (buffer-list))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (when (bound-and-true-p org-sty-mode)
          (org-sty-refresh))))))

(advice-add 'load-theme :after #'org-sty-config--on-theme-change)

;; ---------------------------------------------------------------------------
;; Document styles
;; ---------------------------------------------------------------------------
;; One style per file in `doc-styles/'.  Order matters: default.el sets
;; `org-sty-default', the base layer applied to every Org buffer; wp.el sets
;; `org-sty-alist' (tag-specific styles stacked on top of it); wp-vibe.el adds
;; the `wp-vibe' entry to it, so it loads after wp.el.  All refer to
;; definitions above (`org-sty-config--inline-quote-keyword',
;; `org-sty-config--chain-log', the probe files, `org-sty-config-typography').

(defconst org-sty-config-doc-styles-dir
  (expand-file-name
   "doc-styles/"
   (file-name-directory (or load-file-name buffer-file-name
                            default-directory)))
  "Directory holding one org-sty style per source file.")

(dolist (style '("default" "wp" "wp-vibe"))
  (load (expand-file-name style org-sty-config-doc-styles-dir) nil t))

;; SPC m RET (Doom localleader) — wipe and rebuild the paragraph at point.
;; Guarded so the file still loads outside Doom, where `map!' is absent.
(when (fboundp 'map!)
  (with-eval-after-load 'org
    (map! :map org-mode-map
          :localleader
          "RET" #'face-extra-reset-paragraph)))

(provide 'org-sty-config)
;;; org-sty-config.el ends here
