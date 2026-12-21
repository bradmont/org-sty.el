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
;; The default style :eval handles only mode toggles; the wp-style :eval
;; handles only mode enables and the body spacing ratio.

;;; Code:

(require 'page-metrics)
(require 'org-footnote-extra)
(require 'variable-spacing)
;; The recycler-view prototype.  Only loaded: `rvt-mode' is started by hand
;; (`M-x rvt-mode', or `M-x rvt-accuracy-run' for a measured run).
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
;; Default style (applies to all Org buffers as a base layer)
;; ---------------------------------------------------------------------------
;; `org-sty-default' is always applied first; tag-specific styles stack on
;; top.  It is not a fallback for untagged buffers only.
;;
;; Note on heading heights: the float values (2.4, 2.2 …) are relative to
;; each face's effective parent at display time.  In WP buffers where
;; variable-spacing-mode is active, org-level faces inherit body via a
;; buffer-local remap; the interaction between that inherited height and the
;; float multiplier here may need tuning.  Verify heading sizes interactively.
;;
;; Note on org-quote/org-verse: :slant italic is set here as a default.  In
;; WP buffers the (:inherit body) remap may bring in :slant normal from
;; the default chain and override it.  If that happens, add an explicit
;; :slant override in the wp-style :faces below.

(setq org-sty-default
      `(:font "Iosevka Aile"
        :faces
        (;; Headings: weight and scale only.  Font family is handled by
         ;; `--apply-font' via heading-remap-cookies so that tag-specific
         ;; :font overrides (e.g. "Times New Roman" for WP buffers) are
         ;; respected.  Never specify :family/:font here.
         ;; :text-align 0 suppresses justify/center/right inherited from
         ;; body through the face-extra resolver.  Headings must
         ;; never be justified.
         (org-level-1         . (:weight bold :height 1.4 :text-align 0))
         (org-level-2         . (:weight bold :height 1.3 :text-align 0))
         (org-level-3         . (:weight bold :height 1.2 :text-align 0))
         (org-level-4         . (:weight bold :height 1.1 :text-align 0))
         (org-level-5         . (:weight bold :height 1.0 :text-align 0))
         (org-level-6         . (:weight bold :height 1.0 :text-align 0))
         (org-level-7         . (:weight bold :height 1.0 :text-align 0))
         (org-level-8         . (:weight bold :height 1.0 :text-align 0))
         ;; org-document-title: no :text-align suppressor here.  WP styles
         ;; add 'center via their own :faces layer (runs after :eval, so it
         ;; wins over the face-extra-add-relative calls in :eval).  Non-WP
         ;; buffers get no text-align at all, which is correct.
         (org-document-title  . (:weight bold :height 1.6))
         ;; Structural / metadata: fixed-pitch.  Floor-size entries
         ;; (:height 60) only make sense in WP buffers where
         ;; variable-spacing-mode shrinks `default' to 6pt; they live in
         ;; wp-faces below, not here.
         (org-drawer          . (:inherit fixed-pitch :height 1.0))
         (org-property-value  . (:inherit fixed-pitch))
         (org-special-keyword . (:inherit fixed-pitch))
         ;; Code / data: fixed-pitch.
         (org-table           . (:inherit fixed-pitch))
         (org-formula         . (:inherit fixed-pitch))
         (org-code            . (:inherit (shadow fixed-pitch)))
         (org-verbatim        . (:inherit (shadow fixed-pitch)))
         ;; Prose blocks: italic.  Background is theme-relative so it is
         ;; set via `org-sty-remap' in :eval below.
         ;(org-quote           . (:slant italic))
         ;; (org-verse           . (:slant italic))
         )
        :eval
        ((org-sty-remap
          'org-block
          :inherit 'fixed-pitch
          :background (color-darken-name (face-background 'default) 15)
          :extend t)
         (org-sty-remap
          'org-quote
          :background (color-darken-name (face-background 'default) 5)
          :extend t)
         (org-sty-remap
          'org-verse
          :background (color-darken-name (face-background 'default) 5)
          :extend t)
         ;; Inline quoted spans — same background as org-quote blocks.
         ;; Covers guillemets «»,  typographic double "…", typographic single '…'.
         ;; Content group (1) excludes newlines so unmatched quotes don't run on.
         ;; `prepend' means Org's own faces (links, emphasis) win on foreground
         ;; while the background still shows through.
         (when org-sty-config--inline-quote-keyword
           (font-lock-remove-keywords nil org-sty-config--inline-quote-keyword))
         (let* ((bg (color-darken-name (face-background 'default) 5))
                (kw `(("[«\u201C\u2018]\\([^»\u201D\u2019\n]*\\)[»\u201D\u2019]"
                       (1 '(:background ,bg) prepend)))))
           (setq-local org-sty-config--inline-quote-keyword kw)
           (font-lock-add-keywords nil kw 'append)
           (font-lock-flush))
         (hl-line-mode -1))))

;; ---------------------------------------------------------------------------
;; Tag-specific styles
;; ---------------------------------------------------------------------------
;; All WP document tags share the same base style.  Define it once and map
;; it over the tag list.

(let* ((wp-eval '(progn
                   ;; ── Page geometry ───────────────────────────────────────
                   ;; Sets page-metrics-page-size and all four margin vars
                   ;; atomically from page-metrics-size-margins.  Must come
                   ;; before page-metrics-mode is enabled below.
                   (set-window-scroll-bars (selected-window) 4 'right)
                   (page-metrics-set-page 'letter)
                   ;; Fancy olivetti: fringes for the desktop area,
                   ;; margins for the in-page left/right gutter.
                   (setq-local olivetti-style 'fancy)
                   ;; ── Mode enables ────────────────────────────────────────
                   (hl-line-mode 0)
                   ;(lsp-ltex-plus-mode 1)
                   (org-block-appear-mode 1)
                   (org-cite-appear-mode 1)
                   (valign-mode)
                   ;; Suppress inherited body ratio on block/quote faces
                   ;; BEFORE variable-spacing-mode enables.  variable-spacing-mode
                   ;; may trigger a fontification cycle; if the suppressors arrive
                   ;; later (via :faces) the cache is built without them and spacers
                   ;; are stamped on these faces before the suppressor can block it.
                   ;; Those stale spacers are never cleared by the span-only clear
                   ;; loop in variable-spacing--apply-ratio.
                   (org-sty-remap 'org-quote :variable-spacing-ratio 0)
                   (org-sty-remap 'org-verse :variable-spacing-ratio 0)
                   (org-sty-remap 'org-block :variable-spacing-ratio 0)
                   (variable-spacing-mode 1)
                   ;; org-footnote-extra-mode must come AFTER variable-spacing-mode
                   ;; so that install-styling sees variable-spacing-mode active and
                   ;; installs the (:inherit body) remap on org-footnote.
                   (org-footnote-extra-mode 1)

                   ;; Superscripts & subscripts: 0.8x the height of the face
                   ;; on the character.  A plain-number (height N) display spec
                   ;; is a multiple of `default', so it gives the same absolute
                   ;; size in body and in smaller contexts like footnotes.  The
                   ;; expression form is evaluated with `height' bound to the
                   ;; current face's height, so it scales with the context.
                   (setq-local org-script-display
                               '(((raise -0.3) (height (* 0.8 height)))
                                 ((raise 0.3) (height (* 0.8 height)))
                                 ((raise -0.5)) ((raise 0.5))))
                   
                   (horizontal-layout-mode 1)
                   ;; ── Pass 3 test: midpoint marker ─────────────────────────
                   ;; text-align-mode wires face-extra--dispatch-pass3 via
                   ;; jit-lock-register.  The test stub highlights the char at
                   ;; the midpoint of each visual line in hot pink to confirm
                   ;; the linewise pass fires.  Remove once centering is real.
                   (text-align-mode 1)
                   ;(face-extra-add-relative 'body 'text-align 'right)
                   (face-extra-add-relative 'body 'text-align 'justify)
                   ;; TEMPORARY: validate every 20th line-record hop,
                   ;; typing narrowing and CUR-COL call against a real
                   ;; layout and log mismatches (with context) and
                   ;; counter summaries to test/chain-log.txt.
                   (setq face-extra-chain-log-file org-sty-config--chain-log)
                   (setq-local face-extra-chain-sample 20)
                   ;; Stop-gap: wipe and refontify the paragraph(s) around
                   ;; point after RET, to clear stale display artefacts.
                   (face-extra-reset-on-return-mode 1)
                   ;; emojify KILLS TYPING PERFORMANCE here.  Its
                   ;; `emojify-after-change-extend-region-function' sits on
                   ;; `jit-lock-after-change-extend-region-functions' and
                   ;; widens the refontify after every edit to the whole
                   ;; logical line, i.e. the whole paragraph in soft-wrapped
                   ;; prose (measured with an after-change logger: a
                   ;; one-character edit left 82847..84816 unfontified; with
                   ;; emojify off and the probe on, 2 characters).  Keep it
                   ;; off in WP buffers.  If a hook enables it after this
                   ;; form runs, it will win; check `emojify-mode'.
                   (when (fboundp 'emojify-mode)
                     (emojify-mode -1))
                   ;; TEMPORARY: refontify only the word around plain typing
                   ;; (see `org-sty-config--fnp-file' above).  Needs emojify
                   ;; off, or its extender re-widens the region.
                   (when (fboundp 'fontify-narrow-probe-mode)
                     (fontify-narrow-probe-mode 1))
                   ;; TEMPORARY: narrowed pixel measurements (see
                   ;; `org-sty-config--nmp-file' above).
                   (when (fboundp 'narrow-measure-probe-mode)
                     (narrow-measure-probe-mode 1))
                   ;; TEMPORARY: `face-extra--vm1' from a narrowed row start
                   ;; (see `org-sty-config--vmp-file' above).
                   (when (fboundp 'narrow-vm-probe-mode)
                     (narrow-vm-probe-mode 1))
                   (org-sty-config-typography)
                   ;; org-document-title centering is declared in :faces below
                   ;; so it runs in the :faces phase (after :eval) and wins
                   ;; cleanly over any base-style suppressor.
                   (org-title-fold-mode 1)
                   (auto-save-mode)
                   (guillemet-nbsp-mode 1)
                   ;; page-metrics-mode enables olivetti-mode and calls
                   ;; page-metrics-apply, which derives olivetti-body-width
                   ;; and olivetti-margin-width from the physical page model
                   ;; above.  Must come after variable-spacing-mode so the
                   ;; font remap is in place and frame-char-width is correct.
                   (page-metrics-mode 1)
                   ;; ── Frame width guard ───────────────────────────────────
                   ;; If the frame is narrower than the olivetti body width
                   ;; (plus a small margin for fringes/borders), widen it to
                   ;; 104 columns so the page is fully visible on first open.
                   (when (and (boundp 'olivetti-body-width)
                              olivetti-body-width
                              (< (frame-width) 100))
                     (set-frame-width (selected-frame) 104))
                   ;; ── Heading numbers ─────────────────────────────────────
                   (setq-local org-num-format-function
                               (lambda (numbering)
                                 (propertize
                                  (concat (mapconcat #'number-to-string numbering ".") " ")
                                  'face (intern (format "org-level-%d"
                                                        (min (length numbering) 8))))))
                   (when (bound-and-true-p org-num-mode)
                     (org-num-mode -1)
                     (org-num-mode 1))
                   (flyspell-mode -1)
                   (jinx-mode 1)
                   (setq org-pretty-entities t)
                   ;(org-toggle-pretty-entities)
                   ;; ── Typographic quote chars in emphasis pre/post ─────────
                   ;; Org's emphasis regexp only allows ASCII pre-characters by
                   ;; default.  Typographic apostrophes and quotes (e.g. l'Ancien)
                   ;; must be added explicitly so /italic/ etc. fontify correctly
                   ;; after them.  org-set-font-lock-defaults re-bakes the
                   ;; keyword with the updated org-emph-re; font-lock-flush
                   ;; re-fontifies the buffer.
                   (let ((pre (car org-emphasis-regexp-components)))
                     (unless (string-match-p "\u2019" pre)
                       (setf (car org-emphasis-regexp-components)
                             (concat pre "\u2018\u2019\u201C\u201D\u00AB\u00BB"))
                       (org-set-emph-re 'org-emphasis-regexp-components
                                        org-emphasis-regexp-components)
                       (org-element-update-syntax)
                       (org-set-font-lock-defaults)
                       (font-lock-flush)))
                   (setq-local org-footnote-section "*paragraph*")
                   (setq-local org-footnote-auto-adjust 'renumber))
               )
       (wp-faces '(;; ── Variable spacing ────────────────────────────────────
                   ;; body ratio and block suppressors live here, not in
                   ;; org-sty-default :faces, because the shallow plist merge
                   ;; in org-sty--merge replaces :faces wholesale — anything
                   ;; in org-sty-default :faces is clobbered by the WP :faces.
                   ;; Setting the ratio here also makes it buffer-local (via
                   ;; face-extra-add-relative) rather than global (put), so it
                   ;; is cleaned up correctly on re-apply or mode disable.
                   (body           . (:height 2.0 :variable-spacing-ratio 1.6))
                   ;; Slant for quote/verse.  Each wp-faces entry must carry
                   ;; ALL standard-face attrs for that face because the shallow
                   ;; :faces merge means this entry replaces the org-sty-default
                   ;; entry entirely.  The :variable-spacing-ratio 0 suppressor
                   ;; is installed in :eval (before variable-spacing-mode) to
                   ;; avoid a premature-cache timing bug; it is not repeated here.
                   ;(org-quote           . (:slant italic))
                   ;(org-verse           . (:slant italic))
                   ;; ── Text alignment ──────────────────────────────────────
                   ;; :text-align left on headings suppresses justify/center/right
                   ;; inherited from body via the face-extra resolver.
                   ;; Must live here (after :eval) not in org-sty-default :faces,
                   ;; because horizontal-layout.el — which registers 'text-align
                   ;; with face-extra — is only loaded when text-align-mode is
                   ;; enabled in :eval above.  If placed in org-sty-default :faces,
                   ;; face-extra-registered-p('text-align) returns nil and
                   ;; org-sty-remap silently drops the key.
                   (org-level-1         . (:text-align left))
                   (org-level-2         . (:text-align left))
                   (org-level-3         . (:text-align left))
                   (org-level-4         . (:text-align left))
                   (org-level-5         . (:text-align left))
                   (org-level-6         . (:text-align left))
                   (org-level-7         . (:text-align left))
                   (org-level-8         . (:text-align left))
                   ;; Metadata faces at floor size — only correct in WP buffers
                   ;; where variable-spacing-mode remaps `default' to 6pt.
                   (org-property-value  . (:height 60))
                   (org-special-keyword . (:height 60))
                   ;; Footnote definitions: ~8pt (0.67 × 12pt body).
                   ;; The (:inherit body) remap is installed by
                   ;; org-footnote-extra-mode; this height sits on top of
                   ;; it as a relative multiplier.  :underline nil suppresses
                   ;; the link-style underline org-footnote carries by default.
                   (org-footnote        . (:height 0.67
                                           :variable-spacing-ratio 0
                                           :underline nil))
                   ;; Center the document title.  Declared here (in :faces)
                   ;; rather than via face-extra-add-relative in :eval so
                   ;; that it runs in the :faces phase — after :eval — and
                   ;; cannot be clobbered by a base-style suppressor.
                   (org-document-title . (:text-align center))
                   ;; Quote / verse blocks: left indent.  Must live here
                   ;; (after :eval) for the same reason as :text-align on
                   ;; headings — horizontal-layout.el registers
                   ;; horizontal-layout-margin-left with face-extra only
                   ;; when horizontal-layout-mode is enabled in :eval above.
                   ;; Placing this in org-sty-default :faces causes
                   ;; org-sty-remap to silently drop the key.
                   (org-quote . (;; :slant italic
                                 :horizontal-layout-margin-left 4 ;; :horizontal-layout-margin-right 4
                                        ))
                   (org-verse . (:horizontal-layout-margin-left 4 ;; :horizontal-layout-margin-right 4
                                                                ))
                   ;; Footnote definition indent: all continuation lines get a
                   ;; full left margin of 4 canonical char-widths.  The label
                   ;; line suppresses line-prefix via
                   ;; `horizontal-layout-suppress-line-prefix' (stamped by
                   ;; `org-footnote-extra--fontify-definitions') so the
                   ;; superscript label sits at column 0 while wrap-prefix
                   ;; still aligns any wrapped label-line text with the body.
                   (org-footnote . (:horizontal-layout-margin-left 4))))
       (wp-style `(
                :font "Times New Roman"
                   ;:font "Times Sans Serif"
                   :num-level 3 :indent nil
                   :faces ,wp-faces
                   :eval ,wp-eval)))
  (setq org-sty-alist
        (mapcar (lambda (tag) (cons tag wp-style))
                '("thesis" "book" "article" "sermon" "test" "chapter"))))

;; SPC m RET (Doom localleader) — wipe and rebuild the paragraph at point.
;; Guarded so the file still loads outside Doom, where `map!' is absent.
(when (fboundp 'map!)
  (with-eval-after-load 'org
    (map! :map org-mode-map
          :localleader
          "RET" #'face-extra-reset-paragraph)))

(provide 'org-sty-config)
;;; org-sty-config.el ends here
