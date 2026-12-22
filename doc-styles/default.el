;;; default.el --- org-sty default style (base layer) -*- lexical-binding: t; -*-
;;
;; Author: Brad Stewart <brad@bradstewart.ca>
;;
;; This file is not part of GNU Emacs.
;;
;;; Commentary:
;;
;; Sets `org-sty-default', the style applied to every Org buffer as a base
;; layer.  Tag-specific styles (see wp.el) stack on top of it; it is not a
;; fallback for untagged buffers only.
;;
;; Loaded from `org-sty-config.el'.  That file defines
;; `org-sty-config--inline-quote-keyword', which the :eval form below uses.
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
;; :slant override in the wp-style :faces.

;;; Code:

(defvar org-sty-default)
(defvar org-sty-config--inline-quote-keyword)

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
         ;; wp-faces (wp.el), not here.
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

(provide 'org-sty-doc-style-default)
;;; default.el ends here
