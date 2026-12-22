;;; wp.el --- org-sty word-processor style -*- lexical-binding: t; -*-
;;
;; Author: Brad Stewart <brad@bradstewart.ca>
;;
;; This file is not part of GNU Emacs.
;;
;;; Commentary:
;;
;; The word-processor style: page geometry, variable spacing, justified
;; text, footnotes and so on.  Maps one shared style plist over the list of
;; WP document tags (`#+FILETAGS') and stores the result in `org-sty-alist'.
;;
;; Loaded from `org-sty-config.el', after default.el.  That file defines
;; `org-sty-config--chain-log', `org-sty-config--fnp-file' and friends, and
;; `org-sty-config-typography', which the :eval form below refers to.
;;
;; The :eval form handles only mode enables and the body spacing ratio;
;; face attributes live in :faces.

;;; Code:

(defvar org-sty-alist)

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
                   (vi-tilde-fringe-mode -1)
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
                   ;; (see `org-sty-config--fnp-file').  Needs emojify
                   ;; off, or its extender re-widens the region.
                   (when (fboundp 'fontify-narrow-probe-mode)
                     (fontify-narrow-probe-mode 1))
                   ;; TEMPORARY: narrowed pixel measurements (see
                   ;; `org-sty-config--nmp-file').
                   (when (fboundp 'narrow-measure-probe-mode)
                     (narrow-measure-probe-mode 1))
                   ;; TEMPORARY: `face-extra--vm1' from a narrowed row start
                   ;; (see `org-sty-config--vmp-file').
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

(provide 'org-sty-doc-style-wp)
;;; wp.el ends here
