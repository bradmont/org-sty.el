;;; recycler-test.el --- Recycler-view pagination prototype -*- lexical-binding: t; -*-

;;; Commentary:

;; Throw-away experiment for the "recycler view" pagination design recorded
;; in AGENTS.md ("Recycler-view pagination — recalled design sketch").
;; Not a package; nothing here is wired into org-sty.
;;
;; Architecture under test
;; ───────────────────────
;; * VIEWER frame: a top-level frame whose only window shows the HOST
;;   buffer.  Being the child frames' parent, it is what clips them (a
;;   child frame is clipped by its parent FRAME, not by a window).
;; * LAYOUT `nested' (default, `rvt-layout'): the VIEWER is a child frame
;;   laid exactly over the BODY of a PLACEHOLDER window (the window that was
;;   selected at `rvt-start') of the user's own frame, and the page frames
;;   are children of that viewer, so they are clipped to it.  The frame's
;;   tab bar, tab-line, header-line, mode line and minibuffer stay native
;;   and are never covered.  `rvt--sync-viewer' keeps the viewer on the
;;   placeholder's body as windows are resized.  Layout `frame' is the
;;   earlier variant: the viewer is a separate top-level frame.
;; * HOST buffer: read-only, anonymous, N-pages × K lines, every line
;;   exactly `rvt-host-line-px' tall (a one-pixel-wide `space' display spec
;;   of that height).  Its scroll bar and scrolling therefore have uniform
;;   pixel geometry, and the position of any page is arithmetic:
;;       y(page) = page·pitch − (start-line·h + vscroll)
;;   with no `posn-at-point' (which fails for off-screen anchors).
;; * PAGE frames: a pool of `rvt-pool-size' child frames of the viewer,
;;   each with one window on the DOCUMENT buffer itself — NOT narrowed and
;;   NOT an indirect buffer.  A frame shows page P by having its window's
;;   `window-start' at the page's first visual line and being exactly one
;;   page tall, so the rest of the text is clipped by the frame edge.
;;   Overlays, buffer-local state and face-extra caches are shared.
;; * Title and page-number BADGES (`rvt-strips'): small opaque child frames
;;   floating over the viewer's top-left and bottom-left corners, each only
;;   as wide as its text, kept above the page frames with `raise-frame'.
;;   (They started as full-width strips; the notes below were written for
;;   that stage.)
;;   A child frame is always painted above its parent's own content, so
;;   pages cannot be put "under" the parent's chrome; making the chrome
;;   child frames too (siblings of the pages) lets pages scroll under it.
;;   (Observed: page frames ARE clipped to the viewer frame itself.)
;; * Pagination is by pixel height: a page is as many whole visual lines as
;;   fit in the page's text-area height (page height minus top and bottom
;;   margins, from `page-metrics', or `rvt-page-height-px').  The line
;;   count per page is a result, not a setting.
;;
;; Usage
;; ─────
;; In the document buffer: M-x rvt-start.  Scroll with the wheel (over the
;; page frames or the desktop; forwarded to the host), the viewer's scroll
;; bar, or `rvt-scroll-by-px'.  `rvt-refresh' repaginates (it also runs on
;; idle after edits).  M-x rvt-stop tears everything down.
;;
;; Things this is meant to answer
;; ──────────────────────────────
;; 1. Do page frames track the host's scrolling without tearing/lag on
;;    this build (pgtk/Wayland vs X)?  (`modify-frame-parameters' per
;;    redisplay of the host window, from `pre-redisplay-functions'.)
;; 2. Does a child frame positioned partly above the host's top edge work
;;    (negative `top', written `(+ N)')?  Is it clipped at the viewer edge?
;; 3. Does `set-window-vscroll' survive `set-window-start' and redisplay
;;    on the host (sub-line scrolling)?
;; 4. Does the host scroll bar thumb match the document position?
;; 5. Does `vertical-motion' work in a window of an invisible child frame
;;    (used for pagination)?
;; 6. Do overlays/margins/justification (face-extra) render the same in a
;;    child-frame window as in a normal one?
;;
;; Known gaps (intentional): no editing support across pages (point
;; leaving a page's window is not handled), no focus routing, no footnotes
;; or page chrome, no incremental repagination.

;;; Code:

(require 'cl-lib)
(require 'pcase)
(require 'pagination)

(defgroup rvt nil "Recycler-view pagination experiment." :group 'tools)

(defcustom rvt-page-width-px nil
  "Pixel width of a page frame (the whole sheet), or nil to derive it.
Derived: the `page-metrics' paper width times the text-scale zoom when
`page-metrics-mode' is on in the document, else
`rvt-fallback-page-width-px'.  The page's left and right margins are
window margins inside it (see `rvt--margin-cols')."
  :type '(choice (const :tag "From page-metrics" nil) integer))

(defcustom rvt-fallback-page-width-px 816
  "Sheet width when there is no page model and no explicit value."
  :type 'integer)

(defcustom rvt-page-height-px nil
  "Pixel height of a page's text area, or nil to derive it.
Derived: the `page-metrics' page height minus the top and bottom
margins when `page-metrics-mode' is on in the document, else
`rvt-fallback-page-height-px'.  Pagination fits whole visual lines into
this height.  A page frame is the whole sheet: the top margin (a blank
header line), the lines, and the bottom margin (a mode line holding the
page number, plus the pixels the lines left over)."
  :type '(choice (const :tag "From page-metrics" nil) integer))

(defcustom rvt-fallback-page-height-px 900
  "Page text-area height when there is no page model and no explicit value."
  :type 'integer)

(defcustom rvt-fallback-margin-px 64
  "Top and bottom margin height when there is no page model."
  :type 'integer)

(defcustom rvt-placeholder-slack-px nil
  "Pixels by which the placeholder's text area is narrower than a page's.
Justification is stamped from the placeholder's geometry.  A line
justified to exactly fill the placeholder is too wide for a page window:
the page pushes its trailing break space (or the last word) onto the next
line, and every later line shifts.  Measured in a test: slack of 1, 2 and
4 px changed nothing, 8 px (about one space) made the page break exactly
like the placeholder.  nil means one space of the document's text, an
integer is used as is."
  :type '(choice (const :tag "One space width" nil) integer))

(defvar rvt--slack-px nil
  "Cached automatic placeholder slack in pixels, or nil if not measured.")

(defcustom rvt-gap-px 24
  "Minimum desktop gap between pages, in pixels.
The actual gap is rounded up to a whole number of host lines."
  :type 'integer)

(defcustom rvt-host-line-px 8
  "Pixel height of one host line (the scroll granularity)."
  :type 'integer)

(defcustom rvt-pool-size 5
  "Number of recycled page frames.
Enough for the pages in view plus `rvt-prefetch-pages' on each side; a
frame that is spare when nothing needs prefetching stays hidden."
  :type 'integer)

(defcustom rvt-prefetch-pages 1
  "Pages kept ready on each side of the viewport.
A page just outside the viewer gets a frame placed beyond the viewer's
edge, where it is clipped but still redisplayed (checked in the harness),
so its text is already drawn when it scrolls in.  Without this a page
entering the view is shown with its frame's previous content for a
moment.  0 disables it.  Frames are only used while the pool has a free
one after the visible pages are placed."
  :type 'integer)

(defcustom rvt-wheel-px 48
  "Pixels scrolled per wheel event."
  :type 'integer)

(defcustom rvt-scroll-style 'emacs
  "What scrolling with the wheel or trackpad does to point.
`emacs': point stays where it is while it is in view and goes to the
nearest row when scrolling would take it out of view, as in a normal
Emacs window (like the row scrolling commands).
`wp': point never moves and may end up off screen, as in a word
processor.  UNFINISHED: a cursor shows at the start of each page that
scrolls into view until the next command (cause not found), so this is
not the default."
  :type '(choice (const :tag "Emacs: point stays in view" emacs)
                 (const :tag "Word processor: point never moves (unfinished)" wp))
  :group 'rvt)

(defcustom rvt-desktop-color nil
  "Background of the host buffer (the desktop between pages).
nil means follow Olivetti: the background of its `olivetti-fringe' face
(which inherits `fringe'), the colour it paints around the text, taken
when the viewer starts."
  :type '(choice (const :tag "Like Olivetti's fringe" nil) string))

(defcustom rvt-chrome-color "#2d3b55"
  "Background of the header and footer strips (distinct from the desktop)."
  :type 'string)

(defcustom rvt-layout 'nested
  "Where the viewer lives.
`nested': a child frame over the selected window's body, in the current
frame (native tab bar, mode line and minibuffer stay usable).
`frame': a separate top-level frame."
  :type '(choice (const nested) (const frame)))

(defcustom rvt-strips t
  "Non-nil to show the title and page-number badges over the viewer.
The title floats at the top left and the page number at the bottom left,
each only as wide as its text."
  :type 'boolean)

(defcustom rvt-header-px 22
  "Height of the title badge, in pixels."
  :type 'integer)

(defcustom rvt-footer-px 22
  "Height of the page-number badge, in pixels."
  :type 'integer)

(defcustom rvt-badge-inset-px 8
  "Distance of the badges from the viewer's left, top and bottom edges."
  :type 'integer)

(defcustom rvt-edge-px 16
  "Desktop padding above the first page and below the last page."
  :type 'integer)

(defvar rvt--doc nil "The document buffer being paginated.")
(defvar rvt--host nil "The host buffer.")
(defvar rvt--viewer nil "The viewer frame.")
(defvar rvt--placeholder nil
  "Window of the user's frame that the nested viewer is laid over.")
(defvar rvt--viewer-geom nil
  "Last (X Y W H) applied to the nested viewer, to skip no-op updates.")
(defvar rvt--pool nil
  "List of slot vectors [FRAME PAGE START X Y HEIGHT].
PAGE is the page shown or nil when free; START the window-start last
set; X and Y the last frame position applied; HEIGHT the last frame
text height applied.")
(defvar rvt--table nil
  "The page table of the document (see pagination.el), or nil when stopped.")
(defvar rvt--page-px 900
  "Page text-area height in pixels, resolved at start.")
(defvar rvt--olivetti-was nil
  "Non-nil if Olivetti was on in the document when the viewer started.")
(defvar rvt--vlm-was nil
  "Whether `visual-line-mode' was on in the document at start.")
(defvar rvt--title nil "Document title shown in the top margin.")
(defvar rvt--bg nil "Page background colour while building margin strings.")
(defvar rvt--fg nil "Page foreground colour while building margin strings.")
(defvar rvt--margin-top 64 "Top page margin in pixels, resolved at start.")
(defvar rvt--margin-bottom 64 "Bottom page margin in pixels, resolved at start.")
(defvar rvt--width 1000 "Page frame width in pixels, resolved at start.")
(defvar rvt--header nil "Header strip: vector [FRAME X Y W H TEXT].")
(defvar rvt--footer nil "Footer strip: vector [FRAME X Y W H TEXT].")
(defvar rvt--timer nil
  "Idle timer for the background pagination (`rvt--work').")
(defvar rvt--initial-secs 0.0 "Seconds the initial pagination took.")

;;;; Geometry

(defvar olivetti-body-width)
(defvar olivetti-margin-width)
(defvar page-metrics-mode)
(defvar page-metrics-margin-left)
(defvar page-metrics-margin-right)
(declare-function page-metrics-mm-to-px "page-metrics")
(declare-function page-metrics-page-width-px "page-metrics")
(declare-function olivetti-set-buffer-windows "olivetti")

(declare-function olivetti-mode "olivetti")

(defun rvt--resolve-width ()
  "Return the sheet width in pixels (see `rvt-page-width-px').
With a page model it is the paper width scaled by the text-scale zoom;
the window margins (`rvt--margin-cols') then leave the text area its
width, so nothing else has to be reserved."
  (or rvt-page-width-px
      (with-current-buffer rvt--doc
        (let ((paper (and (bound-and-true-p page-metrics-mode)
                          (fboundp 'page-metrics-page-width-px)
                          (let ((px (page-metrics-page-width-px)))
                            (and px (round (* (rvt--zoom) px)))))))
          (message "rvt width: paper=%S fallback=%S" paper
                   rvt-fallback-page-width-px)
          (or paper rvt-fallback-page-width-px)))))

(defun rvt--margin-cols (frame)
  "Return (LEFT . RIGHT) window margins in columns of FRAME's default font.
From the `page-metrics' left and right margins scaled by the zoom, else
`rvt-fallback-margin-px'.  Window margins are whole columns, so each is
off by up to half a column; fringes would be pixel-exact."
  (with-current-buffer rvt--doc
    (let* ((pm (and (bound-and-true-p page-metrics-mode)
                    (fboundp 'page-metrics-mm-to-px)))
           (z (rvt--zoom))
           (cw (max 1 (frame-char-width frame)))
           (cols (lambda (var)
                   (let ((mm-px (and pm (boundp var)
                                     (page-metrics-mm-to-px (symbol-value var)))))
                     (round (/ (* z (or mm-px rvt-fallback-margin-px)) cw))))))
      (cons (funcall cols 'page-metrics-margin-left)
            (funcall cols 'page-metrics-margin-right)))))

(defun rvt--hdr ()
  "Pixel padding above page 0 (the badges float over the pages)."
  rvt-edge-px)

(defun rvt--ftr ()
  "Pixel padding below the last page."
  rvt-edge-px)

(defvar rvt--text-width-cache (make-hash-table :test #'equal)
  "Pixel widths of badge texts, keyed by string; cleared at start.")

(defun rvt--text-width (text)
  "Return the pixel width of \" TEXT \" in the default face (cached).
Badge buffers only remap the default face's colours, so the plain
measurement is right for them."
  (or (gethash text rvt--text-width-cache)
      (puthash text (string-pixel-width (concat " " text " "))
               rvt--text-width-cache)))

(defvar page-metrics-margin-top)
(defvar page-metrics-margin-bottom)
(declare-function page-metrics-page-height-px "page-metrics")

(defun rvt--zoom ()
  "Return the document's text-scale factor (1.0 when there is none).
The document is shown zoomed by `text-scale-mode', so the sheet and its
margins, which `page-metrics' gives at scale 1, are scaled to match."
  (with-current-buffer rvt--doc
    (if (and (bound-and-true-p text-scale-mode)
             (boundp 'text-scale-mode-amount)
             (boundp 'text-scale-mode-step))
        (expt text-scale-mode-step text-scale-mode-amount)
      1.0)))

(defun rvt--resolve-geometry ()
  "Set `rvt--page-px' and the top and bottom margins, in pixels."
  (with-current-buffer rvt--doc
    (let* ((pm (and (bound-and-true-p page-metrics-mode)
                    (fboundp 'page-metrics-mm-to-px)
                    (fboundp 'page-metrics-page-height-px)))
           (z (rvt--zoom))
           (px (lambda (var)
                 (let ((v (and pm (boundp var)
                               (page-metrics-mm-to-px (symbol-value var)))))
                   (and v (round (* z v))))))
           (top (or (funcall px 'page-metrics-margin-top)
                    rvt-fallback-margin-px))
           (bot (or (funcall px 'page-metrics-margin-bottom)
                    rvt-fallback-margin-px))
           (page (and pm (let ((v (page-metrics-page-height-px)))
                           (and v (round (* z v))))))
           (text (or rvt-page-height-px
                     (and page (- page top bot))
                     rvt-fallback-page-height-px)))
      (setq rvt--margin-top top
            rvt--margin-bottom bot
            rvt--page-px (max 1 text)))))

(defun rvt--max-h ()
  "Sheet height in pixels: top margin, text area, bottom margin."
  (+ rvt--margin-top rvt--page-px rvt--margin-bottom))

(defun rvt--page-h (page)
  "Pixel height of the lines on PAGE (at most `rvt--page-px')."
  (or (and rvt--table (< page (pagination-count rvt--table))
           (pagination-height rvt--table page))
      rvt--page-px))

(defun rvt--k ()
  "Host lines per page pitch."
  (ceiling (+ (rvt--max-h) rvt-gap-px) rvt-host-line-px))

(defun rvt--pitch ()
  "Pixel distance between the tops of consecutive pages."
  (* (rvt--k) rvt-host-line-px))

(defun rvt--page-top (page)
  "Pixel offset of the top of PAGE from the top of the pages."
  (pagination-set-pitch rvt--table (rvt--pitch))
  (pagination-top rvt--table page))

(defun rvt--page-at-y (y)
  "Last page whose top is at or above pixel offset Y, or -1 above them all."
  (pagination-set-pitch rvt--table (rvt--pitch))
  (pagination-page-at-top rvt--table y))

(defun rvt--scroll-px (win)
  "Return the host scroll offset of WIN in pixels from the top of the host."
  (+ (* (/ (1- (window-start win)) 2) rvt-host-line-px)
     (window-vscroll win t)))

(defun rvt--set-scroll-px (win px)
  "Scroll host window WIN so that PX pixels of host are above its top.
PX is clamped.  Host lines are two characters (a space and a newline),
so line L starts at position 2L+1."
  ;; Scroll 0 puts page 0 just below the header; the maximum puts the
  ;; last page's bottom just above the footer.
  (let* ((max-px (max 0 (- (+ (rvt--page-top (1- (pagination-count rvt--table)))
                              (rvt--max-h) (rvt--hdr) (rvt--ftr))
                           (window-body-height win t))))
         (px (max 0 (min max-px px)))
         (line (/ px rvt-host-line-px))
         (vs (% px rvt-host-line-px)))
    (with-current-buffer rvt--host
      (set-window-start win (1+ (* 2 line)) t)
      ;; Keep point on a fully visible line, or redisplay scrolls back.
      (set-window-point win (min (point-max)
                                 (1+ (* 2 (+ line (if (> vs 0) 1 0))))))
      (set-window-vscroll win vs t))))

;;;; Frames

(defun rvt--make-page-frame ()
  "Create an invisible child frame of the viewer showing the document."
  (let* ((frame-resize-pixelwise t)
         (f (make-frame
             `((parent-frame . ,rvt--viewer)
               (minibuffer . nil)
               (visibility . nil)
               (undecorated . t)
               (no-other-frame . t)
               (skip-taskbar . t)
               (unsplittable . t)
               (menu-bar-lines . 0)
               (tool-bar-lines . 0)
               (tab-bar-lines . 0)
               (vertical-scroll-bars . nil)
               (horizontal-scroll-bars . nil)
               (left-fringe . 0)
               (right-fringe . 0)
               (internal-border-width . 0)
               (child-frame-border-width . 1)
               (width . (text-pixels . ,rvt--width))
               (height . (text-pixels . ,(rvt--max-h))))))
         (win (frame-root-window f)))
    (set-window-buffer win rvt--doc)
    ;; No cursor until `rvt--sync-cursor' gives one to the page holding
    ;; point: a cursor drawn at the window's first display is not erased
    ;; by a later change of the cursor type (see `rvt--place').
    (set-window-cursor-type win nil)
    (set-window-fringes win 0 0)
    (rvt--apply-window-margins win)
    (set-window-parameter win 'tab-line-format 'none)
    ;; The margins are this window's header line and mode line (see
    ;; `rvt--set-margins').  Paint those faces in the page colours, on
    ;; this frame only.  The margin strings also carry the colours
    ;; themselves (themes and per-buffer remaps can override the faces).
    (let ((bg (face-background 'default f))
          (fg (face-foreground 'default f)))
      (dolist (face '(mode-line mode-line-active mode-line-inactive
                      header-line header-line-active header-line-inactive))
        (when (facep face)
          (set-face-attribute face f
                              :inherit nil :background bg :foreground fg
                              :box nil :overline nil :underline nil
                              :weight 'normal :slant 'normal))))
    f))

(defvar rvt--margins nil
  "Page window margins (LEFT . RIGHT) in columns; see `rvt--margin-cols'.")

(defun rvt--apply-window-margins (win)
  "Give page window WIN the page's left and right margins (Olivetti is off)."
  (let ((m (or rvt--margins (setq rvt--margins (rvt--margin-cols (window-frame win))))))
    (unless (equal (window-margins win) m)
      (set-window-margins win (car m) (cdr m)))))

(defun rvt--string-px (string)
  "Return the pixel width of STRING as shown in the document buffer.
Measured in a work buffer that shares the document's face remaps, so
the sizes of remapped faces such as `body' are right."
  (let ((remap (buffer-local-value 'face-remapping-alist rvt--doc)))
    (with-current-buffer (get-buffer-create " *rvt-measure*")
      (setq-local face-remapping-alist remap
                  display-line-numbers nil
                  line-prefix nil
                  wrap-prefix nil)
      (erase-buffer)
      (insert string)
      (car (buffer-text-pixel-size nil nil t)))))

(defun rvt--margin-face ()
  "Face for text in the margins: the document's body face, a bit smaller.
Colours are explicit (`rvt--bg', `rvt--fg') so nothing else can win."
  `(:inherit ,(if (facep 'body) 'body 'default) :height 0.8
    :background ,rvt--bg :foreground ,rvt--fg
    :box nil :overline nil :underline nil))

(defun rvt--gap (&rest spec)
  "Return a one-character string displayed as a space with SPEC.
It is painted in the page colours."
  (propertize " " 'display `(space ,@spec)
              'face `(:background ,rvt--bg :foreground ,rvt--fg
                      :box nil :overline nil :underline nil)))

(defun rvt--find-title ()
  "Return the document title: its #+TITLE value, else the buffer name."
  (with-current-buffer rvt--doc
    (or (save-excursion
          (save-restriction
            (widen)
            (goto-char (point-min))
            (let ((case-fold-search t))
              (when (re-search-forward "^#\\+title:[ \t]*\\(.*\\)$" nil t)
                (let ((s (string-trim (match-string-no-properties 1))))
                  (and (not (string-empty-p s)) s))))))
        (buffer-name))))

(defun rvt--left-margin-px (win)
  "Pixel width of WIN's left window margin (where the text area starts)."
  (* (or (car (window-margins win)) 0) (frame-char-width (window-frame win))))

(defun rvt--top-margin-line (win)
  "Header-line format for the top margin of WIN: the document title.
The line is the top margin tall; the title starts at the text area's
left edge, its baseline a little below the middle of the margin."
  (concat
   (rvt--gap :width '(1) :height (list rvt--margin-top) :ascent 58)
   (rvt--gap :align-to (list (rvt--left-margin-px win)))
   (propertize (replace-regexp-in-string "%" "%%" (or rvt--title ""))
               'face (rvt--margin-face))
   (rvt--gap :align-to (list rvt--width))))

(defun rvt--bottom-margin-line (page lines-px)
  "Mode-line format for the bottom margin of PAGE (zero-based).
The line is the bottom margin plus the pixels left over below the
page's LINES-PX of text, so the sheet keeps its full height.  The page
number is centred, its baseline half a margin above the sheet's edge."
  (let* ((total (+ (- rvt--page-px lines-px) rvt--margin-bottom))
         ;; The page number is digits only, so no `%' to escape.
         (num (propertize (number-to-string (1+ page))
                          'face (rvt--margin-face)))
         (x (max 0 (/ (- rvt--width (rvt--string-px num)) 2)))
         ;; Percentage of the line above the baseline: the baseline sits
         ;; half a margin above the bottom of the sheet.
         (ascent (max 30 (min 95 (round (/ (* 100.0 (- total (/ rvt--margin-bottom 2.0)))
                                           total))))))
    (concat
     (rvt--gap :width '(1) :height (list total) :ascent ascent)
     (rvt--gap :align-to (list x))
     num
     (rvt--gap :align-to (list rvt--width)))))

(defun rvt--set-margins (win slot page)
  "Set WIN's header and mode lines to be PAGE's margins; remember it in SLOT."
  (let* ((lines-px (rvt--page-h page))
         (rvt--bg (face-background 'default (window-frame win)))
         (rvt--fg (face-foreground 'default (window-frame win)))
         (key (list (rvt--max-h) rvt--margin-top rvt--margin-bottom
                    lines-px page rvt--width rvt--title rvt--bg rvt--fg
                    rvt--margins)))
    (unless (equal (aref slot 5) key)
      (let ((f (window-frame win))
            (frame-resize-pixelwise t))
        (rvt--apply-window-margins win)
        (unless (eql (car (aref slot 5)) (car key))
          (set-frame-size f rvt--width (car key) t))
        (set-window-parameter win 'header-line-format
                              (rvt--top-margin-line win))
        (set-window-parameter win 'mode-line-format
                              (rvt--bottom-margin-line page lines-px))
        (aset slot 5 key)))))

(defun rvt--make-viewer ()
  "Create the viewer frame according to `rvt-layout'."
  (if (eq rvt-layout 'nested)
      (rvt--make-nested-viewer)
    (rvt--make-top-level-viewer)))

(defun rvt--make-nested-viewer ()
  "Create an invisible viewer child frame of the placeholder's frame.
It shows the host buffer; `rvt--sync-viewer' sizes and places it."
  (let* ((frame-resize-pixelwise t)
         (f (make-frame
             `((parent-frame . ,(window-frame rvt--placeholder))
               (minibuffer . nil)
               (visibility . nil)
               (undecorated . t)
               (no-other-frame . t)
               (skip-taskbar . t)
               (unsplittable . t)
               (menu-bar-lines . 0)
               (tool-bar-lines . 0)
               (tab-bar-lines . 0)
               (vertical-scroll-bars . right)
               (horizontal-scroll-bars . nil)
               (left-fringe . 0)
               (right-fringe . 0)
               (internal-border-width . 0)
               (child-frame-border-width . 0)
               (width . (text-pixels . 100))
               (height . (text-pixels . 100))))))
    (set-window-buffer (frame-root-window f) rvt--host)
    (set-window-fringes (frame-root-window f) 0 0)
    (dolist (p '(mode-line-format header-line-format tab-line-format))
      (set-window-parameter (frame-root-window f) p 'none))
    f))

(declare-function face-extra-char-pixel-width "face-extra")

(defun rvt--measure-slack ()
  "Measure a space of the document's body text in pixels, or return nil.
The space is the first one between two letters.  Nil when there is none,
when the text there is not fontified yet (`face-extra-char-pixel-width'
refuses to measure then), or when `face-extra' is not loaded."
  (and (fboundp 'face-extra-char-pixel-width)
       (buffer-live-p rvt--doc) (window-live-p rvt--placeholder)
       (with-current-buffer rvt--doc
         (save-excursion
           (save-restriction
             (widen)
             (goto-char (point-min))
             (and (re-search-forward "[[:alpha:]] [[:alpha:]]" nil t)
                  (face-extra-char-pixel-width
                   (1- (match-end 0)) rvt--placeholder)))))))

(defcustom rvt-stamp-in-placeholder t
  "Non-nil: run pass 3 (justification) with the placeholder selected.
Justification measures with `get-buffer-window' and `vertical-motion',
which use the selected frame's window.  Clicking a page selects that
page's window, and every page recycle schedules a flush
(`face-extra--window-scroll'), so lines would be restamped for the
page's full width rather than the placeholder's (narrower by one space,
see `rvt-placeholder-slack-px') and overflow."
  :type 'boolean)

(defconst rvt--pass3-entry-points
  '(face-extra--dispatch-pass3 text-align--post-command-reflow)
  "Functions advised by `rvt--in-placeholder' while `rvt-mode' is on.")

(defun rvt--in-placeholder (orig &rest args)
  "Call ORIG with ARGS with the placeholder selected, in the document buffer.
Around advice for `rvt--pass3-entry-points'."
  (if (and rvt-stamp-in-placeholder
           (eq (current-buffer) rvt--doc)
           (window-live-p rvt--placeholder)
           (eq (window-buffer rvt--placeholder) rvt--doc)
           (not (eq (selected-window) rvt--placeholder)))
      (with-selected-window rvt--placeholder
        (apply orig args))
    (apply orig args)))

(defun rvt--slack ()
  "Return the pixels the placeholder is kept narrower than a page.
`rvt-placeholder-slack-px' if set, else the last measured width of a
space in the document's text (`rvt--slack-px', refreshed by
`rvt--paginate'), measuring it now if there is none yet; 8 if it cannot
be measured."
  (or rvt-placeholder-slack-px
      rvt--slack-px
      (setq rvt--slack-px (rvt--measure-slack))
      8))

(defun rvt--match-placeholder (ph)
  "Give the placeholder window PH the same text width as a page window.
Justification (and `vertical-motion' while typing) measure with the
window `get-buffer-window' finds in the selected frame, which is the
placeholder, not a page window.  With Olivetti off the placeholder is the
full width of the user's window, so lines would be justified to that
width and then wrapped narrower in the pages.  The placeholder is hidden
under the viewer, so its text area is narrowed with fringes, which are
exact to the pixel (window margins are whole columns).
Return non-nil if the width changed (the justification was then
discarded with `rvt--relayout')."
  (when (and ph (window-live-p ph) rvt--pool
             (frame-live-p (aref (car rvt--pool) 0)))
    (let* ((pw (frame-root-window (aref (car rvt--pool) 0)))
           (target (- (window-body-width pw t) (rvt--slack))))
      (unless (= (window-body-width ph t) target)
        (set-window-margins ph 0 0)
        (set-window-fringes ph 0 0 nil)
        (let ((extra (- (window-body-width ph t) target)))
          (when (> extra 0)
            (let ((left (/ extra 2)))
              (set-window-fringes ph left (- extra left) nil))))
        (rvt--relayout)
        t))))

(defun rvt--relayout ()
  "Discard justification computed for another text width, in the document.
Fringes and margins changing do not change a window's total size, so
`window-size-change-functions' (and with it
`horizontal-layout--window-size-change') never hear of the new text
width, and stamps made for the old one (Olivetti's narrow body, or the
full-width placeholder) would stay.  This does what that hook does on a
resize -- drop the cached line and the line records, bump the layout
generation -- and then marks the buffer unfontified so the next
fontification (pagination's, or redisplay's) restamps every line."
  (when (buffer-live-p rvt--doc)
    (with-current-buffer rvt--doc
      (when (fboundp 'face-extra-vline-invalidate)
        (face-extra-vline-invalidate 'resize))
      (when (fboundp 'face-extra-bump-layout-gen)
        (face-extra-bump-layout-gen))
      (when (fboundp 'face-extra--invalidate-cache)
        (face-extra--invalidate-cache))
      (font-lock-flush))))

(defun rvt--sync-viewer ()
  "Fit the nested viewer over the placeholder window's body.
The viewer covers the window's full width (including the window's own
scroll bar, which the viewer's scroll bar replaces) and its body height,
leaving the tab bar, tab-line, header-line and mode line uncovered."
  (when (and (eq rvt-layout 'nested)
             (frame-live-p rvt--viewer)
             (buffer-live-p rvt--doc))
    ;; The placeholder can die: switching tabs or changing the window
    ;; layout replaces the window.  Re-find it by the document buffer in
    ;; the main frame (`get-buffer-window' with a frame argument looks at
    ;; that frame only, so it never matches the page frames).  No such
    ;; window (another tab, or the buffer was replaced) hides the viewer.
    (let* ((main (frame-parent rvt--viewer))
           (ph (if (and (window-live-p rvt--placeholder)
                        (eq (window-frame rvt--placeholder) main)
                        (eq (window-buffer rvt--placeholder) rvt--doc))
                   rvt--placeholder
                 (get-buffer-window rvt--doc main))))
      (setq rvt--placeholder ph)
      (rvt--match-placeholder ph)
      (if (not ph)
          (when (frame-visible-p rvt--viewer)
            (make-frame-invisible rvt--viewer))
        (let* ((e (window-pixel-edges ph))
               (b (window-body-pixel-edges ph))
               (x (nth 0 e))
               (y (nth 1 b))
               (w (- (nth 2 e) (nth 0 e)))
               (h (- (nth 3 b) (nth 1 b)))
               (key (list x y w h)))
          (unless (equal key rvt--viewer-geom)
            (setq rvt--viewer-geom key)
            (let ((frame-resize-pixelwise t))
              (modify-frame-parameters
               rvt--viewer
               `((left . (+ ,x)) (top . (+ ,y))
                 (width . (text-pixels . ,(max 1 (- w (frame-scroll-bar-width
                                                        rvt--viewer)))))
                 (height . (text-pixels . ,h))))))
          (unless (frame-visible-p rvt--viewer)
            (make-frame-visible rvt--viewer)))))))

(defun rvt--on-window-change (&rest _)
  "Keep the nested viewer on its placeholder after window changes."
  (when (and rvt--viewer (frame-live-p rvt--viewer))
    (condition-case err
        (progn (rvt--sync-viewer)
               (rvt--update))
      (error (message "rvt: sync failed: %S" err)))))

(defun rvt--make-top-level-viewer ()
  "Create the viewer as a separate top-level frame and show the host in it."
  (let* ((frame-resize-pixelwise t)
         (f (make-frame
             `((name . "rvt-viewer")
               (minibuffer . nil)
               (menu-bar-lines . 0)
               (tool-bar-lines . 0)
               (tab-bar-lines . 0)
               (vertical-scroll-bars . right)
               ;; Room for a page, the scroll bar and some desktop.
               (width . (text-pixels . ,(+ rvt--width 160)))
               (height . 45)))))
    (set-window-buffer (frame-root-window f) rvt--host)
    (set-window-fringes (frame-root-window f) 0 0)
    f))

(defun rvt--make-chrome (bufname)
  "Create a header/footer strip: an invisible opaque child frame on BUFNAME.
Return a vector [FRAME X Y W H TEXT]."
  (let* ((buf (get-buffer-create bufname))
         (frame-resize-pixelwise t)
         (f (make-frame
             `((parent-frame . ,rvt--viewer)
               (minibuffer . nil)
               (visibility . nil)
               (undecorated . t)
               (no-other-frame . t)
               (no-accept-focus . t)
               (skip-taskbar . t)
               (unsplittable . t)
               (menu-bar-lines . 0)
               (tool-bar-lines . 0)
               (tab-bar-lines . 0)
               (vertical-scroll-bars . nil)
               (horizontal-scroll-bars . nil)
               (left-fringe . 0)
               (right-fringe . 0)
               (internal-border-width . 0)
               (child-frame-border-width . 0)
               ;; Frame colours, so the whole strip is painted, not just
               ;; the text background.
               (background-color . ,rvt-chrome-color)
               (foreground-color . "#eeeeee")
               (width . (text-pixels . 100))
               (height . (text-pixels . 20))))))
    (with-current-buffer buf
      (setq-local buffer-read-only t
                  cursor-type nil
                  mode-line-format nil
                  header-line-format nil
                  truncate-lines t)
      (face-remap-add-relative 'default
                               :background rvt-chrome-color
                               :foreground "#eeeeee"))
    (let ((win (frame-root-window f)))
      (set-window-buffer win buf)
      (set-window-fringes win 0 0)
      (dolist (p '(mode-line-format header-line-format tab-line-format))
        (set-window-parameter win p 'none)))
    (vector f nil nil nil nil nil)))

;;;; Host buffer

(defun rvt--desktop-color ()
  "Return the desktop colour: `rvt-desktop-color', else Olivetti's fringe.
Falls back through `fringe' and `default' when the faces are missing or
have no background, and to a mid grey as a last resort."
  (or rvt-desktop-color
      (cl-loop for face in '(olivetti-fringe fringe default)
               for c = (and (facep face)
                            (face-attribute face :background nil t))
               when (and (stringp c) (not (string-prefix-p "unspecified" c)))
               return c)
      "#6b6b6b"))

(defun rvt--setup-host ()
  "Create and configure the host buffer."
  (setq rvt--host (get-buffer-create "*rvt-host*"))
  (with-current-buffer rvt--host
    (setq-local buffer-read-only t
                cursor-type nil
                mode-line-format nil
                header-line-format nil
                truncate-lines t
                line-spacing 0
                scroll-margin 0
                scroll-conservatively 0
                left-margin-width 0
                right-margin-width 0)
    ;; Small default font so the display spec, not the font, sets the
    ;; line height.
    (face-remap-add-relative 'default :height 20
                             :background (rvt--desktop-color))))

(defvar rvt--host-n 0 "Page count the host was last built for.")
(defvar rvt--host-k 0 "Lines per page the host was last built for.")

(defun rvt--build-host ()
  "Fill the host buffer: pages × K identical lines of height `rvt-host-line-px'."
  (let ((line (concat (propertize " " 'display
                                  `(space :width (1)
                                          :height (,rvt-host-line-px)))
                      "\n"))
        (inhibit-read-only t))
    (with-current-buffer rvt--host
      (erase-buffer)
      ;; Extra lines at the end so the host can scroll far enough for the
      ;; last page to clear the footer.
      (dotimes (_ (+ (* (pagination-count rvt--table) (rvt--k))
                     (ceiling (+ (rvt--hdr) (rvt--ftr))
                              rvt-host-line-px)))
        (insert line))
      (goto-char (point-min)))
    (setq rvt--host-n (pagination-count rvt--table)
          rvt--host-k (rvt--k))))

;;;; Pagination (by pixel height)

(defconst rvt--fontify-chunk 4000
  "Characters fontified ahead of the pagination walk at a time.")

(defcustom rvt-narrow-measure t
  "Non-nil means lay out and measure pages from a narrowed buffer.
`vertical-motion' and `window-text-pixel-size' start their layout at the
beginning of the logical line (the paragraph, in soft-wrapped prose)
that contains the position they are given, so a row deep in a long
paragraph costs the whole paragraph above it, and a page costs
quadratically in the rows of its paragraphs.  Narrowing the buffer to
start at the row makes the row the start of the layout.  The
continuation-line prefix is swapped in for the row's first line (see
`rvt--call-narrowed').  `rvt-narrow-sample' checks it."
  :type 'boolean :group 'rvt)

(defcustom rvt-narrow-sample 25
  "Check every Nth narrowed layout call against a plain one; 0 means never.
A difference is counted in `rvt--narrow-diffs', reported with a message,
and the plain result is used."
  :type 'integer :group 'rvt)

(defcustom rvt-lookahead-pages 5
  "How many pages ahead of the need the background repagination goes.
The need is the pages in view and the pages an edit has made stale.
0 paginates only what is needed (the least work, for a battery); t
paginates the whole document in the background (for the mains)."
  :type '(choice (const :tag "Whole document" t) integer) :group 'rvt)

(defcustom rvt-repaginate-delay 1.0
  "Seconds of idle time after an edit before pages are fitted again."
  :type 'number :group 'rvt)

(defcustom rvt-paginate-all-on-start t
  "Non-nil means paginate the whole document in the background after start.
The estimate of the page count made from the first pages is off by some
percent; a full pass, a page per idle tick, makes it exact and the footer
loses its tilde.  It ignores `rvt-lookahead-pages'; nil leaves the
document to be paginated as it is viewed and edited (for a battery)."
  :type 'boolean :group 'rvt)

(defcustom rvt-initial-pages 8
  "Pages paginated exactly (and synchronously) when the view starts.
The rest of the document gets estimated page starts, made exact in the
background as they come into view (see `rvt-lookahead-pages')."
  :type 'integer :group 'rvt)

(defconst rvt--backflow-chars 600
  "An edit this close after a page start also repaginates the page before.
Shortening the first word of a page's first row can pull it up onto the
last row of the previous page.")

(defvar rvt--narrow-calls 0 "Narrowed layout calls made.")
(defvar rvt--narrow-checks 0 "Narrowed calls compared with a plain one.")
(defvar rvt--narrow-diffs 0 "Compared calls whose results differed.")

(defun rvt--set-prefix (pos value)
  "Set text property `line-prefix' at POS to VALUE; remove it when nil."
  (if value
      (put-text-property pos (1+ pos) 'line-prefix value)
    (remove-text-properties pos (1+ pos) '(line-prefix nil))))

(defun rvt--call-narrowed (from fn)
  "Call FN with point at FROM in the buffer narrowed to start at FROM.
When FROM is a continuation row (not after a newline) the layout would
use the `line-prefix' of its first row, where the real layout uses the
`wrap-prefix'; the two are swapped for the call (silently, and put back)
when they differ.  The technique of `narrow-vm-probe'."
  (let* ((cont (and (> from (point-min))
                    (not (eq (char-before from) ?\n))))
         (lp (get-text-property from 'line-prefix))
         (wp (get-text-property from 'wrap-prefix)))
    (goto-char from)
    (save-restriction
      (narrow-to-region from (point-max))
      (if (and cont (not (equal lp wp)))
          (with-silent-modifications
            (unwind-protect
                (progn (rvt--set-prefix from wp)
                       (funcall fn))
              (rvt--set-prefix from lp)))
        (funcall fn)))))

(defun rvt--measure (from fn)
  "Call FN with point at FROM, narrowed if `rvt-narrow-measure'; return its value.
FN's value must be comparable with `equal'; it should include point when
that is a result.  Every `rvt-narrow-sample'th call is repeated without
narrowing; if the two differ the plain result wins (and point is left
where the plain call put it).  Otherwise point is where FN left it."
  (if (not rvt-narrow-measure)
      (progn (goto-char from) (funcall fn))
    (cl-incf rvt--narrow-calls)
    (let ((res (rvt--call-narrowed from fn)))
      (if (not (and (> rvt-narrow-sample 0)
                    (zerop (mod rvt--narrow-calls rvt-narrow-sample))))
          res
        (let ((end (point)))
          (goto-char from)
          (let ((plain (funcall fn)))
            (cl-incf rvt--narrow-checks)
            (unless (equal plain res)
              (cl-incf rvt--narrow-diffs)
              (message "rvt: narrowed layout differs at %d: narrowed %S, plain %S (point %d vs %d)"
                       from res plain end (point)))
            plain))))))

(defun rvt--next-line (win)
  "Move point from a visual line start to the next one in WIN; return the count.
The technique of `face-extra--vm1': CUR-COL 0 tells `vertical-motion'
that point is at a line start, which skips one scan from the logical
line start; `fontification-functions' is off, so the text must already be
fontified (`rvt--ensure-fontified').  `face-extra--vm1' itself always
uses the selected window, which a page window is not.  The layout is
done from a narrowed buffer (`rvt-narrow-measure')."
  (let ((fontification-functions nil))
    (car (rvt--measure (point)
                       (lambda ()
                         (let ((n (vertical-motion 1 win 0)))
                           (cons n (point))))))))

(defun rvt--ensure-fontified (pos)
  "Fontify a chunk of the document from POS if POS is not fontified yet."
  (unless (get-text-property pos 'fontified)
    (let ((end (min (point-max) (+ pos rvt--fontify-chunk))))
      (if (bound-and-true-p jit-lock-mode)
          (jit-lock-fontify-now pos end)
        (font-lock-ensure pos end)))))

(defun rvt--px (win from to &optional one-line)
  "Return the pixel height of the text from FROM to TO as laid out in WIN.
ONE-LINE non-nil means FROM..TO is a single visual line: it is measured
with a limit a quarter wider than the window so it cannot wrap.  A
justified line fills the window exactly and its trailing break space,
which the real layout lets hang past the edge, would otherwise push the
measured copy onto a second line and double its height.
The text is already fontified (`rvt--ensure-fontified'), so
`fontification-functions' is off for the measurement.  The layout starts
at FROM in a narrowed buffer (`rvt-narrow-measure'); point is kept."
  (let ((fontification-functions nil))
    (save-excursion
      (rvt--measure
       from
       (lambda ()
         (max 1 (cdr (window-text-pixel-size
                      win from to
                      (and one-line
                           (let ((w (window-body-width win t)))
                             (+ w (max 48 (/ w 4)))))
                      100000 nil
                      ;; By default the height of the screen line that
                      ;; contains TO is added, and TO is the start of the
                      ;; next line: one line too many.  At the end of a
                      ;; buffer with no final newline TO is the end of the
                      ;; last line itself, which must count.  (`point-max'
                      ;; here is the end of the buffer, narrowed or not.)
                      (or (< to (point-max))
                          (eq (char-before to) ?\n))))))))))

(defun rvt--fit-page (win from limit)
  "Fit whole visual lines from FROM into LIMIT pixels of height in WIN.
Return (LINES END HEIGHT-PX).  A single line taller than LIMIT still
makes a page.  Linear cost: each line is walked once with
`rvt--next-line' and measured on its own, and the page is measured as a
whole once at the end (shortened if that disagrees)."
  (let ((pos from) (sum 0) (ends nil) (done nil))
    (while (not done)
      (rvt--ensure-fontified pos)
      (goto-char pos)
      (rvt--next-line win)
      (let ((next (point)))
        (if (<= next pos)
            (setq done t)               ; end of the buffer
          (let ((h (rvt--px win pos next t)))
            (if (and ends (> (+ sum h) limit))
                (setq done t)           ; this line starts the next page
              (setq sum (+ sum h)
                    ends (cons next ends)
                    pos next)
              (when (>= next (point-max)) (setq done t)))))))
    (if (null ends)
        (list 0 from 1 0)
      (let* ((n (length ends))
             (end (car ends))
             (h (rvt--px win from end)))
        ;; The per-line sum can undercount; verify the whole page.  When
        ;; it does, binary-search the number of lines that fit (one
        ;; whole-page measurement each: about 10 ms, and dropping lines
        ;; one at a time cost dozens of them per page).
        (when (and (> h limit) (> n 1))
          (let ((v (vconcat (nreverse ends)))
                (lo 1) (hi n) (lo-h nil))
            (while (> (- hi lo) 1)
              (let* ((mid (/ (+ lo hi) 2))
                     (mh (rvt--px win from (aref v (1- mid)))))
                (if (> mh limit)
                    (setq hi mid)
                  (setq lo mid lo-h mh))))
            (setq n lo
                  end (aref v (1- lo))
                  h (or lo-h (rvt--px win from end)))))
        (list n end h sum)))))

(defun rvt--prepare-geometry ()
  "Resolve the geometry and set up the windows pagination measures in.
Sizes the pool frames, their window margins and the placeholder (see
`rvt--match-placeholder')."
  (rvt--resolve-geometry)
  ;; Every pool frame gets its final size now.  `rvt--set-margins' only
  ;; sizes a frame when it first places a page in it, and a frame still at
  ;; its creation size has been seen 16 px narrower (741 against 757 px of
  ;; text area), which both skews the measurements below (they use the
  ;; first frame's window) and leaves an unplaced slot wrapping the text
  ;; differently from the others.
  (let ((frame-resize-pixelwise t))
    (dolist (s rvt--pool)
      (let ((f (aref s 0)))
        (when (and (frame-live-p f)
                   (or (/= (frame-text-width f) rvt--width)
                       (/= (frame-text-height f) (rvt--max-h))))
          (set-frame-size f rvt--width (rvt--max-h) t)))))
  (setq rvt--margins (rvt--margin-cols (aref (car rvt--pool) 0)))
  (dolist (s rvt--pool)
    (rvt--apply-window-margins (frame-root-window (aref s 0))))
  ;; A text-scale change changes the space width; keep the old value if
  ;; the text is not fontified at the moment.
  (let ((m (rvt--measure-slack))) (when m (setq rvt--slack-px m)))
  ;; Before any fontification: pass 3 measures in the placeholder.
  (rvt--match-placeholder rvt--placeholder))

;;;; Incremental pagination
;;
;; Paginating the whole document costs seconds (about 22 s for 100 pages),
;; far too much to do after every edit.  So the pages are exact only as far
;; as they are needed:
;;
;; - The first `pagination-valid' starts of the page table are exact.
;;   The last of them (the frontier) starts a page that has not been
;;   fitted yet; the pages before it have their height and line count.
;; - What follows the frontier is a tail: estimates from the average page
;;   length, or, after an edit in a fully paginated document, the old exact
;;   starts shifted by the edit (`pagination-tail-exact-p').
;; - An edit moves the frontier back to the page it touched and shifts the
;;   tail.  Background work (`rvt--work') then fits pages one at a time,
;;   when Emacs is idle.  If a page ends exactly where an old page started,
;;   beyond everything edited, every later page is as it was: done.
;;
;; The table (pagination.el) keeps the state and the arithmetic; this file
;; measures a page (`rvt--fit-page') and decides when to do so.

(defvar rvt--edit-target 0
  "Number of exact starts the pending edits ask for (see `rvt--wanted').")
(defvar rvt--vis-hi 0 "Last page index in view, set by `rvt--update'.")
(defvar rvt--full-pass nil
  "Non-nil while a full background pagination is under way (see
`rvt-paginate-all-on-start'); cleared when the pagination is complete.")
(defvar rvt--start-pos 1 "Point in the document when the mode was started.")
(defvar rvt--settle-timer nil
  "Idle timer that continues an unfinished pagination (`rvt-settle-delay').")
(defvar rvt--need-pos nil
  "Document position the view needs exact pages up to (see `rvt--follow').
The background work paginates up to it, then follows point again.")
(defvar rvt--follow-state nil
  "(POINT . TICK) when `rvt--follow' last ran; it skips if both are unchanged.")

(defun rvt--doc-end ()
  "End of the document buffer, narrowed or not."
  (with-current-buffer rvt--doc (save-restriction (widen) (point-max))))

(defun rvt--reset-pagination ()
  "Forget all pages but the first, which is not fitted yet."
  (pagination-reset rvt--table)
  (setq rvt--edit-target 0))

(defun rvt--advance ()
  "Fit the page that starts at the frontier and move the frontier on.
Finishes the pagination when the page reaches the end of the document or
rejoins the old pagination (see `pagination-record-fit')."
  (let* ((win (frame-root-window (aref (car rvt--pool) 0)))
         (from (pagination-start rvt--table
                                 (1- (pagination-valid rvt--table))))
         (r (with-current-buffer rvt--doc
              (save-excursion
                (save-restriction
                  (widen)
                  (rvt--fit-page win from rvt--page-px))))))
    (pagination-record-fit rvt--table (nth 0 r) (nth 1 r) (nth 2 r) (nth 3 r))
    (when (pagination-complete-p rvt--table)
      (setq rvt--full-pass nil
            rvt--edit-target 0))))

(defun rvt--paginate-initial ()
  "Start the pagination over: fit `rvt-initial-pages' pages, estimate the rest."
  (rvt--prepare-geometry)
  (rvt--reset-pagination)
  (let ((i 0))
    (while (and (not (pagination-complete-p rvt--table)) (< i (max 1 rvt-initial-pages)))
      (rvt--advance)
      (cl-incf i))))

(defun rvt--paginate-to (pos)
  "Fit pages, blocking, until the page holding POS is exact."
  (when (and (not (pagination-complete-p rvt--table))
             (<= (pagination-frontier-start rvt--table) pos))
    (message "rvt: paginating up to point...")
    (while (and (not (pagination-complete-p rvt--table))
                (<= (pagination-frontier-start rvt--table) pos))
      (rvt--advance))))

(defun rvt--show-point (pos)
  "Scroll the viewer to the page holding POS and put that page's point there."
  (let* ((win (frame-root-window rvt--viewer))
         (page (pagination-page-at rvt--table pos)))
    (rvt--set-scroll-px win (rvt--page-top page))
    (rvt--update win)
    (let ((s (cl-find page rvt--pool :key (lambda (s) (aref s 1)))))
      (when s
        (set-window-point (frame-root-window (aref s 0)) pos)))))

(defun rvt--paginate-all ()
  "Start the pagination over and fit every page (blocks for seconds)."
  (rvt--prepare-geometry)
  (rvt--reset-pagination)
  (while (not (pagination-complete-p rvt--table))
    (rvt--advance)))

(defun rvt--wanted ()
  "Number of exact page starts that should exist now, or nil if complete."
  (unless (pagination-complete-p rvt--table)
    (let ((l rvt-lookahead-pages))
      (if (or (eq l t) rvt--full-pass)
          most-positive-fixnum
        (max rvt--edit-target
             (if (and rvt--need-pos
                      (<= (pagination-frontier-start rvt--table) rvt--need-pos))
                 (1+ (pagination-valid rvt--table))
               0)
             ;; The viewport is chased only when it is near the frontier:
             ;; further on, the starts are approximations (the footer says
             ;; so), and `rvt-refresh' makes them exact.
             (if (<= rvt--vis-hi (+ (pagination-valid rvt--table) -1 l))
                 (+ rvt--vis-hi 2 l)
               0))))))

(defun rvt--more-work-p ()
  "Non-nil if background pagination has something to do."
  (let ((w (rvt--wanted)))
    (and w (< (pagination-valid rvt--table) w))))

(defun rvt--schedule (secs)
  "Run `rvt--work' after SECS of idle time unless it is already scheduled."
  (unless rvt--timer
    (setq rvt--timer (run-with-idle-timer secs nil #'rvt--work))))

(defun rvt--sync-pages (old-n old-k)
  "Rebuild the host if the page count or pitch changed from OLD-N and OLD-K.
Keeps the viewer's scroll position, and places the page frames."
  (let ((win (frame-root-window rvt--viewer)))
    (if (and (= old-n (pagination-count rvt--table)) (= old-k (rvt--k)))
        (progn (dolist (s rvt--pool) (aset s 2 nil)) ; re-set window-start
               (rvt--update win))
      (let ((px (rvt--scroll-px win)))
        (rvt--build-host)
        (dolist (s rvt--pool) (aset s 2 nil))
        (rvt--set-scroll-px win px)
        (rvt--update win)))))

(defun rvt--page-windows ()
  "Return (PAGE . WINDOW) for each page frame that is shown."
  (cl-loop for s in rvt--pool
           when (and (aref s 1) (frame-live-p (aref s 0))
                     (frame-visible-p (aref s 0)))
           collect (cons (aref s 1) (frame-root-window (aref s 0)))))

(defun rvt--resync ()
  "Bring the host and the page frames in line with the page table."
  (when (and rvt--table rvt--pool (frame-live-p rvt--viewer))
    (if (and (= rvt--host-n (pagination-count rvt--table))
             (= rvt--host-k (rvt--k)))
        (rvt--update (frame-root-window rvt--viewer))
      (rvt--sync-pages rvt--host-n rvt--host-k))))

(defun rvt--on-observed (table page result)
  "Follow a page table change made by an observation (`pagination-observed-hook').
A fitted or corrected page moves later starts, so the page frames are
placed again; `rvt--place' sets only the windows whose start changed,
and each of those is read again after its redisplay, which carries a
correction on to the next displayed page."
  (rvt--note "observed page %d: %s, valid now %d, count %d"
             page result (pagination-valid table) (pagination-count table))
  (when (memq result '(fitted corrected))
    (when (>= (pagination-valid table) rvt--edit-target)
      (setq rvt--edit-target 0))
    (when (pagination-complete-p table)
      (setq rvt--full-pass nil))
    (rvt--resync)))

(defun rvt--work ()
  "Fit one more page in the background if one is wanted, then reschedule.
Idle-timer function.  Does nothing while input is pending; the next
edit or scroll schedules it again."
  (setq rvt--timer nil)
  (when (and rvt--doc (buffer-live-p rvt--doc) (frame-live-p rvt--viewer)
             rvt--pool rvt--table)
    (cond
     ((input-pending-p) (rvt--schedule 0.5))
     ((rvt--more-work-p)
      (condition-case err
          (let ((old-n (pagination-count rvt--table)) (old-k (rvt--k)))
            (setq rvt--title (rvt--find-title))
            (rvt--advance)
            (when (>= (pagination-valid rvt--table) rvt--edit-target) (setq rvt--edit-target 0))
            (rvt--sync-pages old-n old-k)
            ;; The anchored page's index moves as pages become exact: keep
            ;; the view on it while the cursor waits for the exact ones.
            (when (and (pagination-anchor rvt--table) rvt--need-pos)
              (with-current-buffer rvt--doc (rvt--follow t)))
            (when (rvt--more-work-p) (rvt--schedule 0.05)))
        (error (message "rvt: background pagination failed: %S" err)))))
    ;; The view was waiting for exact pages up to a position: now it has
    ;; them, so show point there.
    (when (and rvt--need-pos
               (or (pagination-complete-p rvt--table)
                   (> (pagination-frontier-start rvt--table) rvt--need-pos)))
      (setq rvt--need-pos nil)
      (pagination-set-anchor rvt--table nil)
      (condition-case err
          (with-current-buffer rvt--doc (rvt--follow t))
        (error (message "rvt: follow failed: %S" err))))
    (rvt--arm-settle)))

(defcustom rvt-settle-delay 10.0
  "Idle seconds after which an unfinished pagination is carried on to the end.
After an edit that changes a row count every later page start is off by
a row and only `rvt-lookahead-pages' pages are redone; if you then stay
idle this long, the rest follows in the background, one page per idle
tick, until the pagination is complete.  Typing stops it.  nil never does
this (for a battery)."
  :type '(choice (const :tag "Never" nil) number) :group 'rvt)

(defun rvt--settle ()
  "Idle-timer function: carry the pagination on to the end."
  (setq rvt--settle-timer nil)
  (when (and rvt--doc (buffer-live-p rvt--doc) (not (pagination-complete-p rvt--table))
             (not (input-pending-p)))
    (setq rvt--full-pass t)
    (rvt--schedule 0.05)))

(defun rvt--arm-settle ()
  "Start the `rvt-settle-delay' timer if pagination is unfinished and idle."
  (when (and rvt-settle-delay (not (pagination-complete-p rvt--table)) (not rvt--full-pass)
             (not (timerp rvt--settle-timer))
             (not (rvt--more-work-p)))
    (setq rvt--settle-timer
          (run-with-idle-timer rvt-settle-delay nil #'rvt--settle))))

;;;; Placement

(defun rvt--place (slot page x y)
  "Show PAGE in SLOT with its frame's outer top-left at (X, Y) in the viewer."
  (let* ((f (aref slot 0))
         (win (frame-root-window f))
         (start (pagination-start rvt--table page)))
    ;; A page that does not hold point gets no cursor BEFORE it is shown or
    ;; moved: making the frame visible can display it at once, with the
    ;; cursor at the window's point, and changing the cursor type later
    ;; does not redraw it, so the cursor would stay until the next redraw.
    (unless (eql page (with-current-buffer rvt--doc
                        (pagination-page-at rvt--table (point))))
      (when (window-cursor-type win)
        (set-window-cursor-type win nil)))
    ;; Margins first: they size the frame, which can disturb the window start.
    (rvt--set-margins win slot page)
    (unless (and (eql (aref slot 1) page) (eql (aref slot 2) start))
      (aset slot 1 page)
      (aset slot 2 start)
      (set-window-start win start t)
      ;; Once this window is redisplayed, what it shows can be read back.
      (face-extra-observe-request 'pagination rvt--doc)
      ;; Point must stay in view or redisplay scrolls back, but in the
      ;; window the user is typing in it is the cursor: move it only if it
      ;; is outside the page (starts shift when pagination is refined).
      (let ((end (if (< (1+ page) (pagination-count rvt--table))
                     (pagination-start rvt--table (1+ page))
                   (rvt--doc-end)))
            (pt (window-point win)))
        (unless (and (>= pt start) (< pt end))
          (set-window-point win start))))
    (unless (and (eql (aref slot 3) x) (eql (aref slot 4) y))
      (aset slot 3 x)
      (aset slot 4 y)
      ;; `(+ N)' is the documented spelling for a possibly negative
      ;; absolute position (a bare negative means "from the far edge").
      (modify-frame-parameters f `((left . (+ ,x)) (top . (+ ,y)))))
    ;; Non-nil when the frame was just made visible (it may then have
    ;; been stacked above the strips).
    (unless (frame-visible-p f)
      (make-frame-visible f)
      t)))

(defun rvt--chrome-place (c x y w h text &optional pad)
  "Position strip C at (X, Y) with size W × H and show TEXT in it.
PAD, if positive, is the height in pixels of a blank first line (the
part of the strip that covers the viewer's padding).
Return non-nil if its frame was just made visible."
  (let ((f (aref c 0))
        (frame-resize-pixelwise t))
    (unless (and (eql (aref c 1) x) (eql (aref c 2) y)
                 (eql (aref c 3) w) (eql (aref c 4) h))
      (aset c 1 x) (aset c 2 y) (aset c 3 w) (aset c 4 h)
      (modify-frame-parameters
       f `((left . (+ ,x)) (top . (+ ,y))
           (width . (text-pixels . ,w)) (height . (text-pixels . ,h)))))
    (unless (equal (aref c 5) (cons pad text))
      (aset c 5 (cons pad text))
      (with-current-buffer (window-buffer (frame-root-window f))
        (let ((inhibit-read-only t))
          (erase-buffer)
          (when (and pad (> pad 0))
            (insert (propertize " " 'display `(space :width (1) :height (,pad)))
                    "\n"))
          (insert " " text))))
    (unless (frame-visible-p f)
      (make-frame-visible f)
      t)))

(defun rvt--raise-chrome ()
  "Stack the header and footer strips above the page frames."
  (dolist (c (list rvt--header rvt--footer))
    (when (and c (frame-live-p (aref c 0)))
      (raise-frame (aref c 0)))))

(defvar rvt--cursor-was nil
  "(LOCAL-P . VALUE) of `cursor-in-non-selected-windows' in the document.")

(defun rvt--sync-cursor ()
  "Draw the cursor in the page window that holds point, and in no other.
The selected window is normally the placeholder, hidden under the viewer,
so a page window is a non-selected window and shows a cursor only if the
buffer's `cursor-in-non-selected-windows' allows it (Doom sets it to nil
globally).  It is set here, buffer-locally, to the buffer's `cursor-type'
so the cursor looks as it would in the selected window (evil's state
cursors included); a window's own cursor type of nil hides it in the
pages that do not hold point (checked: the window setting overrides the
buffer's).  A page window gets point set to the document's point."
  (when (buffer-live-p rvt--doc)
    (with-current-buffer rvt--doc
      (let* ((pt (point))
             (page (pagination-page-at rvt--table pt))
             (sel (selected-window)))
        (setq-local cursor-in-non-selected-windows
                    (cond ((null cursor-type) nil)
                          ((eq cursor-type t) 'box)
                          (t cursor-type)))
        (dolist (s rvt--pool)
          (let ((w (frame-root-window (aref s 0)))
                (p (aref s 1)))
            (cond ((eq w sel) (set-window-cursor-type w t))
                  ((eql p page)
                   ;; Turning the cursor on does not redraw the window
                   ;; either, when its point is already where it was.
                   (unless (eq (window-cursor-type w) t)
                     (set-window-cursor-type w t)
                     (force-window-update w))
                   (unless (eql (window-point w) pt)
                     (set-window-point w pt)))
                  (t
                   (set-window-cursor-type w nil)
                   ;; Changing the cursor type does not make Emacs redraw
                   ;; the window, so the cursor point has just left stayed
                   ;; on screen.  Moving the window's point does: park it
                   ;; at the page's start, where no cursor is drawn.
                   (let ((start (aref s 2)))
                     (when (and start (not (eql (window-point w) start)))
                       (set-window-point w start)))))))))))

(defun rvt--update (&optional win)
  "Recycle and position page frames for the host window WIN's scroll state.
Page P's top is at host-window y = P·pitch − V0, where V0 is the content
coordinate of the window top: the scroll offset less the header height."
  (let ((win (or win (and (frame-live-p rvt--viewer)
                          (frame-root-window rvt--viewer)))))
    (when (and win rvt--table rvt--pool (window-live-p win)
               ;; A hidden viewer (nested layout, document not shown in the
               ;; current tab) needs no placement work.
               (frame-visible-p rvt--viewer))
      (pcase-let* ((`(,l ,top ,r ,b) (window-body-pixel-edges win))
                   (v0 (- (rvt--scroll-px win) (rvt--hdr)))
                   (lo (max 0 (1+ (rvt--page-at-y (- v0 (rvt--max-h))))))
                   (hi (rvt--page-at-y (+ v0 (- b top) -1)))
                   (x (+ l (max 0 (/ (- r l rvt--width) 2))))
                   (shown nil))
        (setq rvt--vis-hi hi)
        ;; Release frames whose page is neither in view nor prefetched.
        (let* ((n (max 0 rvt-prefetch-pages))
               (plo (max 0 (- lo n)))
               (phi (min (1- (pagination-count rvt--table)) (+ hi n))))
          (dolist (s rvt--pool)
            (let ((p (aref s 1)))
              (when (and p (or (< p plo) (> p phi)))
                (aset s 1 nil)
                (aset s 2 nil)
                (make-frame-invisible (aref s 0)))))
          ;; Visible pages first: their own slot, else a free one, else
          ;; one holding a page that is only prefetched (the farthest).
          (cl-flet ((slot-of (p) (cl-find p rvt--pool
                                          :key (lambda (s) (aref s 1))))
                    (place (s p)
                      (when (rvt--place s p x (+ top (- (rvt--page-top p) v0)))
                        (setq shown t))))
            (cl-loop
             for p from lo to hi
             for s = (or (slot-of p) (slot-of nil)
                         (let (best)
                           (dolist (c rvt--pool best)
                             (let ((q (aref c 1)))
                               (when (and q (or (< q lo) (> q hi))
                                          (or (null best)
                                              (> (abs (- q p))
                                                 (abs (- (aref best 1) p)))))
                                 (setq best c))))))
             when s do (place s p))
            ;; Then the prefetched pages, nearest first, free slots only.
            (cl-loop
             for d from 1 to n
             do (dolist (p (list (- lo d) (+ hi d)))
                  (when (and (>= p plo) (<= p phi) (>= p 0)
                             (< p (pagination-count rvt--table)))
                    (let ((s (or (slot-of p) (slot-of nil))))
                      (when s (place s p))))))))
        ;; Small badges floating over the viewer: the title at the top
        ;; left, "Page X of N" (the page under the middle of the viewport)
        ;; at the bottom left.  Each is only as wide as its text.
        (when (and rvt--header rvt--footer)
          (let* ((page (max 1 (min (pagination-count rvt--table)
                                   (1+ (rvt--page-at-y (+ v0 (/ (- b top) 2)))))))
                 (inset rvt-badge-inset-px)
                 (maxw (max 1 (- r l (* 2 inset))))
                 (title (buffer-name rvt--doc))
                 (num (format "Page %d of %s%d" page
                              (if (pagination-complete-p rvt--table) "" "~")
                              (pagination-count rvt--table))))
            (when (rvt--chrome-place rvt--header
                                     (+ l inset) (+ top inset)
                                     (min maxw (rvt--text-width title))
                                     rvt-header-px title)
              (setq shown t))
            (when (rvt--chrome-place rvt--footer
                                     (+ l inset)
                                     (- b rvt-footer-px inset)
                                     (min maxw (rvt--text-width num))
                                     rvt-footer-px num)
              (setq shown t))))
        (when shown (rvt--raise-chrome))
        (rvt--sync-cursor)
        ;; Scrolling towards the frontier asks for more exact pages.
        (when (rvt--more-work-p) (rvt--schedule 0.3))))))

(defun rvt--pre-redisplay (win)
  "Reposition page frames just before the host window WIN is redisplayed."
  (when (and (frame-live-p rvt--viewer) (buffer-live-p rvt--doc))
    (let ((root (frame-root-window rvt--viewer))
          (ph rvt--placeholder))
      (when (or (eq win root) (and ph (eq win ph))
                (and (consp win) (or (memq root win)
                                     (and ph (memq ph win)))))
        (condition-case err
            (progn (rvt--sync-viewer)
                   (rvt--update root))
          (error (message "rvt: update failed: %S" err)))))))

;;;; Input

(defun rvt-scroll-by-px (px)
  "Scroll the host (and so the pages) by PX pixels; negative is toward the start."
  (interactive "nPixels: ")
  (when (frame-live-p rvt--viewer)
    (setq rvt--need-pos nil)            ; the user moved the view: leave it
    (let ((win (frame-root-window rvt--viewer)))
      (rvt--set-scroll-px win (+ (rvt--scroll-px win) px))
      (rvt--update win))))

(defun rvt-wheel (event)
  "Forward wheel EVENT to the host scroll."
  (interactive "e")
  (let ((px (* rvt-wheel-px
               (if (memq (event-basic-type event) '(wheel-up mouse-4))
                   -1 1))))
    (if (and (eq rvt-scroll-style 'emacs) (rvt--here-p))
        ;; Point stays while it is in view, else goes to the nearest row;
        ;; at either end of the document there is nothing more to do.
        (condition-case nil
            (rvt--scroll-view px nil)
          ((beginning-of-buffer end-of-buffer) nil))
      (rvt-scroll-by-px px))))

;;;; Following point, and keyboard movement across pages
;;
;; Point is the document buffer's point; the window the keys go through is
;; normally the placeholder, whose text width matches a page's, so row
;; motion already works as a position change.  What this section adds is
;; the view following point, and the commands that use a window's size.

(defcustom rvt-follow-margin-px 56
  "Pixels kept between the cursor row and the viewer's top and bottom edges."
  :type 'integer :group 'rvt)

(defconst rvt--follow-block-pages 3
  "A move to at most this many (estimated) pages past the exact ones waits.")

(defun rvt--here-p ()
  "Non-nil if the current buffer is the paginated document."
  (and rvt--doc (eq (current-buffer) rvt--doc) rvt--table rvt--pool
       (frame-live-p rvt--viewer)))

(defun rvt--viewer-geometry ()
  "Return (TOP HEIGHT V0) of the viewer's body.
TOP is its top edge in pixels, HEIGHT its height, V0 the content
coordinate of its top (see `rvt--update'): a page's top is at content y
page × pitch."
  (let ((win (frame-root-window rvt--viewer)))
    (pcase-let ((`(,_l ,top ,_r ,b) (window-body-pixel-edges win)))
      (list top (- b top) (- (rvt--scroll-px win) (rvt--hdr))))))

(defun rvt--slot-window (page)
  "Return the page window showing PAGE, or nil."
  (let ((s (cl-find page rvt--pool :key (lambda (s) (aref s 1)))))
    (and s (frame-live-p (aref s 0)) (frame-root-window (aref s 0)))))

(defun rvt--row-px (page)
  "Estimated pixel height of a visual row on PAGE."
  (let ((n (and rvt--table (< page (pagination-count rvt--table))
                (pagination-rows rvt--table page)))
        (h (and rvt--table (< page (pagination-count rvt--table))
                (pagination-height rvt--table page))))
    (if (and n h (> n 0)) (max 8 (round (/ (float h) n))) 24)))

(defun rvt--cursor-geometry (pt)
  "Return (X Y ROWH) of document position PT, or nil if it is not shown.
Y is relative to the top of the viewer's body.  PT must be on a page that
is in a page window; nil also when it lies below that window's text."
  (let* ((page (pagination-page-at rvt--table pt))
         (w (rvt--slot-window page))
         (pv (and w (pos-visible-in-window-p pt w t))))
    (when pv
      ;; Y of `pos-visible-in-window-p' counts from the window's top,
      ;; header line included (checked); the window is one border pixel
      ;; inside its frame.
      (list (nth 0 pv)
            (- (+ (rvt--page-top page) (nth 1 (window-pixel-edges w))
                  (nth 1 pv))
               (nth 2 (rvt--viewer-geometry)))
            (rvt--row-px page)))))

(defvar rvt--trace nil
  "The last `rvt--trace-max' events of the viewer, newest first (debugging).
Shown by `rvt-report'; for finding out why point or the view moved.")

(defconst rvt--trace-max 80 "Number of events `rvt--trace' keeps.")

(defun rvt--note (fmt &rest args)
  "Record an event formatted from FMT and ARGS in `rvt--trace'."
  (push (cons (float-time) (apply #'format fmt args)) rvt--trace)
  (when (> (length rvt--trace) rvt--trace-max)
    (setq rvt--trace (cl-subseq rvt--trace 0 rvt--trace-max))))

(defun rvt--pos-at-screen-y (y x)
  "Return the document position at viewer-body pixel Y and window pixel X.
Needs the page there to be in a page window (call `rvt--update' after
scrolling).  A Y in a margin or in the gap between sheets gives the
nearest row of the page."
  (let* ((cy (+ y (nth 2 (rvt--viewer-geometry))))
         (page (max 0 (rvt--page-at-y cy)))
         (w (rvt--slot-window page))
         (start (pagination-start rvt--table page)))
    (or (and w
             (let* ((hdr (window-header-line-height w))
                    (wy (- cy (rvt--page-top page) (nth 1 (window-pixel-edges w))))
                    (wy (max hdr (min wy (+ hdr (rvt--page-h page) -1))))
                    (posn (posn-at-x-y (max 0 x) wy w))
                    (pos (and posn (integerp (posn-point posn))
                              (posn-point posn))))
               ;; A position outside the page means the window was not
               ;; showing it yet (stale display).
               (unless (and pos (>= pos start)
                            (or (>= (1+ page) (pagination-count rvt--table))
                                (< pos (pagination-start rvt--table
                                                         (1+ page)))))
                 (rvt--note "pos-at-screen-y: y=%d page=%d pos=%S outside [%d,..) wstart=%d"
                            y page pos start (window-start w)))
               pos))
        (progn (rvt--note "pos-at-screen-y: fell back to page %d start %d (window %S)"
                          page start (and w t))
               start))))

(defun rvt--schedule-soon (secs)
  "Run `rvt--work' after SECS of idle time, replacing a later schedule."
  (when (timerp rvt--timer) (cancel-timer rvt--timer))
  (setq rvt--timer nil)
  (rvt--schedule secs))

(defun rvt--ensure-exact (pt editing)
  "Make the page holding PT exact if that is cheap; else ask for it.
EDITING non-nil (the text just changed) never paginates here: the
background work does, after the idle delay."
  (when (and (not (pagination-complete-p rvt--table))
             (>= pt (pagination-frontier-start rvt--table)))
    (cond
     (editing nil)
     ((<= (- (pagination-page-at rvt--table pt)
             (1- (pagination-valid rvt--table)))
          rvt--follow-block-pages)
      (let ((old-n (pagination-count rvt--table)) (old-k (rvt--k))
            (inhibit-message t))
        (rvt--paginate-to pt)
        (rvt--sync-pages old-n old-k)))
     (t (setq rvt--need-pos pt)
        (rvt--schedule-soon 0.05)))))

(defun rvt--anchor-here ()
  "Make an estimated page start a few rows above point; return non-nil if done.
Not with an exact stale tail (`pagination-tail-exact-p'): an extra entry
there would survive the rejoin of the old pagination as a bogus page."
  (unless (pagination-tail-exact-p rvt--table)
    (let* ((w (frame-root-window (aref (car rvt--pool) 0)))
           (row (save-excursion (vertical-motion -3 w) (point)))
           (old-n (pagination-count rvt--table)) (old-k (rvt--k)))
      (when (> row (pagination-frontier-start rvt--table))
        (pagination-set-anchor rvt--table row)
        (pagination-extend-estimates rvt--table)
        (rvt--sync-pages old-n old-k)
        t))))

(defun rvt--cursor-unseen ()
  "Point is not shown (its row is below the sheet): let pagination catch up.
Return non-nil if the view was changed to show it meanwhile."
  (when (and (not (pagination-complete-p rvt--table))
             (>= (point) (pagination-frontier-start rvt--table)))
    (setq rvt--need-pos (point))
    (rvt--schedule-soon 0.1)
    (rvt--anchor-here)))

(defun rvt--reveal (pt)
  "Scroll the viewer the least amount that shows the cursor row at PT."
  (let* ((win (frame-root-window rvt--viewer))
         (page (pagination-page-at rvt--table pt)))
    (unless (rvt--slot-window page)
      (rvt--set-scroll-px win (rvt--page-top page))
      (rvt--update win))
    (let ((cg (or (rvt--cursor-geometry pt)
                  (and (rvt--cursor-unseen)
                       (progn (setq page (pagination-page-at rvt--table pt))
                              (unless (rvt--slot-window page)
                                (rvt--set-scroll-px win (rvt--page-top page))
                                (rvt--update win))
                              (rvt--cursor-geometry pt))))))
      (when cg
        (let* ((hv (nth 1 (rvt--viewer-geometry)))
               (m (min rvt-follow-margin-px (/ hv 4)))
               (y (nth 1 cg)) (rh (nth 2 cg))
               (dy (cond ((< y m) (- y m))
                         ((> (+ y rh) (- hv m)) (- (+ y rh) (- hv m)))
                         (t 0))))
          (unless (zerop dy)
            (rvt--set-scroll-px win (+ (rvt--scroll-px win) dy))
            (rvt--update win)))))))

(defun rvt--follow (&optional force)
  "Make the viewer show point; `post-command-hook' function of the document.
Does nothing if neither point nor the text changed since the last call
\(so a wheel scroll is not undone), unless FORCE."
  (when (rvt--here-p)
    (condition-case err
        (let* ((pt (point)) (tick (buffer-chars-modified-tick))
               (old rvt--follow-state))
          (unless (and (not force) (equal old (cons pt tick)))
            (setq rvt--follow-state (cons pt tick))
            (when (frame-visible-p rvt--viewer)
              (rvt--ensure-exact pt (and old (not (eql tick (cdr old)))))
              (rvt--reveal (point)))))
      (error (message "rvt: follow failed: %S" err)))))

;;;; Screen scrolling

(defun rvt--scroll-view (dy keep-y)
  "Scroll the viewer by DY pixels and move point with it.
With KEEP-Y non-nil point goes to the row at the same screen height as
before (screen scrolling); otherwise it stays where it is unless that
leaves the viewer, and then goes to the nearest row.  At either end of
the document point goes to the end (or signals if it is there)."
  (let* ((win (frame-root-window rvt--viewer))
         (pt (point))
         (cg (rvt--cursor-geometry pt))
         (old (rvt--scroll-px win)))
    (rvt--set-scroll-px win (+ old dy))
    (let ((moved (- (rvt--scroll-px win) old)))
      (rvt--update win)
      (if (zerop moved)
          (cond ((and (> dy 0) (= pt (rvt--doc-end)))
                 (signal 'end-of-buffer nil))
                ((and (< dy 0) (= pt (point-min)))
                 (signal 'beginning-of-buffer nil))
                ((> dy 0) (goto-char (rvt--doc-end)))
                (t (goto-char (point-min))))
        (let* ((hv (nth 1 (rvt--viewer-geometry)))
               (m (min rvt-follow-margin-px (/ hv 4)))
               (rh (if cg (nth 2 cg) (rvt--row-px (pagination-page-at rvt--table pt))))
               (x (if cg (nth 0 cg) 0))
               (y0 (if cg (nth 1 cg) (/ hv 2)))
               (y (if keep-y y0 (- y0 moved)))
               ;; The whole row must fit between the margins, or
               ;; `rvt--follow' scrolls again.
               (yc (max m (min (- hv m rh) y))))
          (when (or keep-y (/= y yc))
            (goto-char (rvt--pos-at-screen-y yc x)))
          (rvt--note "scroll-view dy=%d moved=%d: pt %d -> %d (page %d -> %d) scroll=%d valid=%d/%d"
                     dy moved pt (point)
                     (pagination-page-at rvt--table pt)
                     (pagination-page-at rvt--table (point))
                     (rvt--scroll-px win)
                     (pagination-valid rvt--table)
                     (pagination-count rvt--table)))))))

(defun rvt--screen-px ()
  "Pixels of one screen: the viewer's body height less a few rows of context."
  (max 1 (- (nth 1 (rvt--viewer-geometry))
            (* next-screen-context-lines
               (rvt--row-px (pagination-page-at rvt--table (point)))))))

(defun rvt-scroll-forward (&optional arg)
  "Scroll forward one screen (the viewer's height), or ARG rows."
  (interactive "^P")
  (if arg
      (rvt--scroll-view (* (prefix-numeric-value arg)
                           (rvt--row-px (pagination-page-at rvt--table (point))))
                        nil)
    (rvt--scroll-view (rvt--screen-px) t)))

(defun rvt-scroll-backward (&optional arg)
  "Scroll back one screen (the viewer's height), or ARG rows."
  (interactive "^P")
  (if arg
      (rvt--scroll-view (- (* (prefix-numeric-value arg)
                              (rvt--row-px (pagination-page-at rvt--table (point)))))
                        nil)
    (rvt--scroll-view (- (rvt--screen-px)) t)))

(defun rvt-scroll-half-forward ()
  "Scroll forward half a screen."
  (interactive "^")
  (rvt--scroll-view (/ (rvt--screen-px) 2) t))

(defun rvt-scroll-half-backward ()
  "Scroll back half a screen."
  (interactive "^")
  (rvt--scroll-view (- (/ (rvt--screen-px) 2)) t))

(defun rvt-scroll-line-forward (&optional n)
  "Scroll forward N rows (default 1), keeping point unless it leaves."
  (interactive "p")
  (rvt--scroll-view (* (or n 1) (rvt--row-px (pagination-page-at rvt--table (point)))) nil))

(defun rvt-scroll-line-backward (&optional n)
  "Scroll back N rows (default 1), keeping point unless it leaves."
  (interactive "p")
  (rvt--scroll-view (- (* (or n 1) (rvt--row-px (pagination-page-at rvt--table (point))))) nil))

(defun rvt--recenter (where)
  "Scroll so that point's row is at WHERE: `top', `center' or `bottom'."
  (let ((cg (rvt--cursor-geometry (point))))
    (when cg
      (let* ((hv (nth 1 (rvt--viewer-geometry)))
             (m (min rvt-follow-margin-px (/ hv 4)))
             (target (pcase where
                       ('top m)
                       ('bottom (- hv m (nth 2 cg)))
                       (_ (/ (- hv (nth 2 cg)) 2))))
             (win (frame-root-window rvt--viewer)))
        (rvt--set-scroll-px win (+ (rvt--scroll-px win) (- (nth 1 cg) target)))
        (rvt--update win)))))

(defun rvt-recenter-top () "Scroll so point's row is at the top." (interactive)
       (rvt--recenter 'top))
(defun rvt-recenter-center () "Scroll so point's row is centred." (interactive)
       (rvt--recenter 'center))
(defun rvt-recenter-bottom () "Scroll so point's row is at the bottom."
       (interactive) (rvt--recenter 'bottom))

;;;; Going to a page

(defun rvt-goto-page (n)
  "Move point to the start of page N (clamped to the last page).
Paginates up to the page first if it is not exact yet, which can take a
while; nothing to wait for once the background pass has finished."
  (interactive "nGo to page: ")
  (unless (rvt--here-p) (user-error "Not in the paginated document"))
  (let ((n (max 1 n)) (old-n (pagination-count rvt--table)) (old-k (rvt--k)))
    (when (and (not (pagination-complete-p rvt--table))
               (< (pagination-valid rvt--table) n))
      (message "rvt: paginating to page %d..." n)
      (while (and (not (pagination-complete-p rvt--table))
                  (< (pagination-valid rvt--table) n))
        (rvt--advance))
      (rvt--sync-pages old-n old-k))
    (goto-char (pagination-start
                rvt--table (1- (min n (pagination-count rvt--table)))))))

(defun rvt--evil-goto (orig &optional count &rest args)
  "Around advice: `#G' and `#gg' go to page # in the paginated document."
  (if (and count (rvt--here-p))
      (rvt-goto-page (prefix-numeric-value count))
    (apply orig count args)))

(defconst rvt--evil-goto-commands '(evil-goto-line evil-goto-first-line)
  "Evil commands whose counted forms go to a page.")

;;;; Mouse

(defvar rvt--swallow-up nil
  "Non-nil after `rvt-click' took a down event: the up event is ignored.")

(defun rvt--pool-window-p (win)
  "Non-nil if WIN is one of the page windows."
  (cl-some (lambda (s) (eq win (frame-root-window (aref s 0)))) rvt--pool))

(defun rvt-click (event)
  "Click in a page window: put point there but keep the keys on the placeholder.
A selected page window would scroll itself (and so the page) when point
leaves it; the placeholder's layout is the same, and it is hidden.
Elsewhere this is `mouse-drag-region'."
  (interactive "e")
  (let* ((posn (event-start event))
         (win (posn-window posn))
         (pos (posn-point posn)))
    (if (and (windowp win) (rvt--pool-window-p win) (integerp pos)
             (window-live-p rvt--placeholder))
        (progn (setq rvt--swallow-up t)
               (select-frame-set-input-focus (window-frame rvt--placeholder))
               (select-window rvt--placeholder)
               (goto-char pos)
               (deactivate-mark))
      (mouse-drag-region event))))

(defun rvt-click-up (event)
  "Ignore the up event of a click `rvt-click' handled; else `mouse-set-point'."
  (interactive "e")
  (if rvt--swallow-up
      (setq rvt--swallow-up nil)
    (mouse-set-point event)))

(defun rvt-report ()
  "Describe the prototype's frames in `*rvt-report*' (for debugging)."
  (interactive)
  (let ((fmt-frame
         (lambda (label f)
           (if (not (frame-live-p f))
               (format "%-8s DEAD\n" label)
             (format "%-8s visible=%s pos=%S size=%dx%d parent=%s z-group=%S\n"
                     label (frame-visible-p f) (frame-position f)
                     (frame-pixel-width f) (frame-pixel-height f)
                     (and (frame-parent f) (frame-parameter (frame-parent f) 'name))
                     (frame-parameter f 'z-group))))))
    (with-current-buffer (get-buffer-create "*rvt-report*")
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (format "pagination: valid=%d of %d complete=%S tail-exact=%S dirty-hi=%d edit-target=%d vis-hi=%d lookahead=%S\n"
                        (pagination-valid rvt--table)
                        (pagination-count rvt--table)
                        (pagination-complete-p rvt--table)
                        (pagination-tail-exact-p rvt--table)
                        (plist-get (pagination-snapshot rvt--table) :dirty-hi)
                        rvt--edit-target
                        rvt--vis-hi rvt-lookahead-pages)
                (format "narrowing: on=%S calls=%d checks=%d diffs=%d\n"
                        rvt-narrow-measure rvt--narrow-calls
                        rvt--narrow-checks rvt--narrow-diffs)
                (format "observer: requests=%d runs=%d reads=%d nil-reads=%d errors=%d | %s\n"
                        (face-extra-observe-count 'pagination 'requests)
                        (face-extra-observe-count 'pagination 'runs)
                        (face-extra-observe-count 'pagination 'reads)
                        (face-extra-observe-count 'pagination 'nil-reads)
                        (face-extra-observe-count 'pagination 'errors)
                        (mapconcat (lambda (k)
                                     (format "%s=%d" k (pagination-stat k)))
                                   '(fitted corrected metrics same skipped stale)
                                   " "))
                (format "starts=%S\n"
                        (plist-get (pagination-snapshot rvt--table) :starts)))
        (when (frame-live-p rvt--viewer)
          (let ((w (frame-root-window rvt--viewer)))
            (insert (funcall fmt-frame "viewer" rvt--viewer)
                    (format "         body-edges=%S scroll-px=%S vscroll=%S\n"
                            (window-body-pixel-edges w)
                            (ignore-errors (rvt--scroll-px w))
                            (window-vscroll w t)))))
        (insert (funcall fmt-frame "header"
                         (and rvt--header (aref rvt--header 0)))
                (format "         slot=%S\n"
                        (and rvt--header (cl-subseq rvt--header 1)))
                (funcall fmt-frame "footer"
                         (and rvt--footer (aref rvt--footer 0)))
                (format "         slot=%S\n"
                        (and rvt--footer (cl-subseq rvt--footer 1))))
        (dolist (s rvt--pool)
          (insert (funcall fmt-frame (format "page %s" (aref s 1)) (aref s 0))
                  (format "         slot=%S\n" (cl-subseq s 1)))
          (when (and (aref s 1) (frame-live-p (aref s 0)))
            (let ((w (frame-root-window (aref s 0))))
              (insert
               (format "         limit=%S lines=%S line-sum=%S page-measure=%S margins-px top=%S bottom=%S\n"
                       rvt--page-px
                       (pagination-rows rvt--table (aref s 1))
                       (pagination-row-sum rvt--table (aref s 1))
                       (pagination-height rvt--table (aref s 1))
                       rvt--margin-top rvt--margin-bottom)
               (format "         sheet=%S frame-text=%dx%d window-total=%d body=%d header=%d mode=%d expected-body=%S margins=(L %S)\n"
                       (rvt--max-h)
                       (frame-text-width (aref s 0)) (frame-text-height (aref s 0))
                       (window-pixel-height w) (window-body-height w t)
                       (window-header-line-height w) (window-mode-line-height w)
                       (rvt--page-h (aref s 1))
                       (window-margins w)))
              (let ((f (aref s 0)))
                (insert
                 (format "         default bg=%S fg=%S; frame mode-line bg=%S header-line bg=%S; remaps in doc: %S\n"
                         (face-background 'default f) (face-foreground 'default f)
                         (face-background 'mode-line f)
                         (face-background 'header-line f)
                         (cl-remove-if-not
                          (lambda (e) (memq (car-safe e)
                                            '(default mode-line header-line
                                              mode-line-active mode-line-inactive
                                              header-line-active)))
                          (buffer-local-value 'face-remapping-alist rvt--doc))))))))
        (insert (format "frames (front-to-back not available): %S\n"
                        (mapcar (lambda (f) (frame-parameter f 'name))
                                (frame-list))))
        (insert (format "\nobservations (newest first, seconds ago):\n"))
        (let ((now (float-time)))
          (dolist (e pagination-log)
            (insert (format "%7.2f  p%d %-9s wstart=%S tstart=%S end=%S tnext=%S rows=%S trows=%S h=%S th=%S body=%S valid=%S\n"
                            (- now (plist-get e :time))
                            (plist-get e :page) (plist-get e :result)
                            (plist-get e :wstart) (plist-get e :tstart)
                            (plist-get e :end) (plist-get e :tnext)
                            (plist-get e :rows) (plist-get e :trows)
                            (plist-get e :h) (plist-get e :th)
                            (plist-get e :body) (plist-get e :valid)))))
        (insert (format "\ntrace (newest first, seconds ago):\n"))
        (let ((now (float-time)))
          (dolist (e rvt--trace)
            (insert (format "%7.2f  %s\n" (- now (car e)) (cdr e))))))
      (special-mode))
    (display-buffer "*rvt-report*")))

(defun rvt-test-vscroll (px)
  "Set the pixel vscroll of every shown page window to PX.
Experiment for clipping a page partly above the viewer: if a vscroll
larger than one line holds, the top of a page can be clipped by shrinking
its frame and scrolling the page window by the hidden pixels.  Run it
repeatedly with different PX (0 resets); the report is also a message."
  (interactive "nvscroll px: ")
  (let (report)
    (dolist (s rvt--pool)
      (when (and (aref s 1) (frame-live-p (aref s 0)))
        (let ((win (frame-root-window (aref s 0))))
          (set-window-vscroll win px t)
          (push (format "page %d: asked %d, got %s"
                        (aref s 1) px (window-vscroll win t))
                report))))
    (message "rvt vscroll: %s" (if report (string-join (nreverse report) "; ")
                                 "no shown pages"))))

(defun rvt--make-doc-map ()
  "Return a keymap forwarding wheel events in the document buffer to the host.
Also over the margin lines (header/mode line) and the window margins,
where events carry an area prefix and would otherwise fall through to
the page window's own scrolling."
  (let ((m (make-sparse-keymap)))
    (dolist (area '(nil header-line mode-line left-margin right-margin
                    left-fringe right-fringe))
      (dolist (k '(wheel-up wheel-down mouse-4 mouse-5))
        (define-key m (if area (vector area k) (vector k)) #'rvt-wheel)))
    ;; Scrolling is by the viewer's screen, not by the (hidden) placeholder
    ;; window's height.  Evil commands are remapped by name; they need not
    ;; exist.  (`#G' and `#gg' are handled by advice, see `rvt--start': they
    ;; are motions that operators use.)
    (dolist (b '((scroll-up-command . rvt-scroll-forward)
                 (scroll-down-command . rvt-scroll-backward)
                 (evil-scroll-page-down . rvt-scroll-forward)
                 (evil-scroll-page-up . rvt-scroll-backward)
                 (evil-scroll-down . rvt-scroll-half-forward)
                 (evil-scroll-up . rvt-scroll-half-backward)
                 (evil-scroll-line-down . rvt-scroll-line-forward)
                 (evil-scroll-line-up . rvt-scroll-line-backward)
                 (evil-scroll-line-to-top . rvt-recenter-top)
                 (evil-scroll-line-to-center . rvt-recenter-center)
                 (evil-scroll-line-to-bottom . rvt-recenter-bottom)
                 (recenter-top-bottom . rvt-recenter-center)))
      (define-key m (vector 'remap (car b)) (cdr b)))
    (define-key m [down-mouse-1] #'rvt-click)
    (define-key m [mouse-1] #'rvt-click-up)
    m))

(define-minor-mode rvt-doc-mode
  "Internal: forward mouse-wheel scrolling in the document buffer to the host.
Its keymap is the emulation map `rvt--emulation-alist', rebuilt by each
start, so redefining the keys takes effect without restarting Emacs."
  :lighter nil)

;; Minor-mode maps are searched in definition order, so a later-loaded
;; `pixel-scroll-precision-mode' would shadow ours; emulation maps win.
;; (A `defvar' would keep a stale map across re-evaluation; see `rvt--start'.)
(defvar rvt--emulation-alist nil)

;;;; Lifecycle

(defun rvt--on-delete-frame (frame)
  "Tear the prototype down when the viewer or a page FRAME is deleted.
Closing the viewer from the window manager deletes the page frames with
it and would otherwise leave dead frames in `rvt--pool'."
  (when (or (eq frame rvt--viewer)
            (cl-some (lambda (s) (and s (eq frame (aref s 0))))
                     (append rvt--pool (list rvt--header rvt--footer))))
    (run-at-time 0 nil #'rvt-stop)))

(defvar face-extra--pass3-force-full)

(defun rvt--count-stamped (beg end)
  "Count visual lines in BEG..END that carry a justification line record."
  (let ((n 0) (pos beg))
    (while (and pos (< pos end))
      (when (get-text-property pos 'face-extra--line-natural) (cl-incf n))
      (setq pos (next-single-property-change pos 'face-extra--line-natural
                                             nil end)))
    n))

(defun rvt-diagnose ()
  "Explain why justification may not be applied; show the result in a buffer.
Lists every window on the document (placeholder, pages, others) with its
size, then evaluates the inputs of the multi-window guard in
`face-extra--dispatch-pass3', and finally runs pass 3 by hand over a page
with the placeholder selected, counting justified lines before and after.
The page is the numeric prefix argument (1-based), else the lowest page
shown in the pool.  Read-only apart from that forced pass 3."
  (interactive "P")
  (unless (and rvt--doc (buffer-live-p rvt--doc) rvt--table)
    (user-error "rvt-mode is not running"))
  (let* ((out nil)
         (sel (selected-window))
         (page (cond (current-prefix-arg
                      (max 0 (min (1- (pagination-count rvt--table))
                                  (1- (prefix-numeric-value
                                       current-prefix-arg)))))
                     (t (or (apply #'min
                                   (or (delq nil (mapcar (lambda (s) (aref s 1))
                                                         rvt--pool))
                                       '(0)))
                            0))))
         (beg (pagination-start rvt--table page))
         (end (if (< (1+ page) (pagination-count rvt--table))
                  (pagination-start rvt--table (1+ page))
                (point-max)))
         (pages (mapcar (lambda (s) (and (frame-live-p (aref s 0))
                                         (frame-root-window (aref s 0))))
                        rvt--pool)))
    (cl-flet ((say (fmt &rest args) (push (apply #'format fmt args) out)))
      (with-current-buffer rvt--doc
        (say "selected window: %s, frame %S; selected-frame %S"
             (cond ((eq sel rvt--placeholder) "the placeholder")
                   ((memq sel pages) "a PAGE window")
                   (t "some other window"))
             (frame-parameter (window-frame sel) 'name)
             (frame-parameter (selected-frame) 'name))
        (say "modes: text-align-mode=%S horizontal-layout-mode=%S jit-lock=%S"
             (bound-and-true-p text-align-mode)
             (bound-and-true-p horizontal-layout-mode)
             (bound-and-true-p jit-lock-mode))
        (dolist (w (get-buffer-window-list rvt--doc nil t))
          (say "window: %-11s frame=%S body=%dc/%dpx fringes=%S margins=%S"
               (cond ((eq w rvt--placeholder) "placeholder")
                     ((memq w pages) "page")
                     (t "other"))
               (frame-parameter (window-frame w) 'name)
               (window-body-width w) (window-body-width w t)
               (seq-take (window-fringes w) 2) (window-margins w)))
        (let* ((wins (get-buffer-window-list rvt--doc nil t))
               (maxc (apply #'max (mapcar #'window-body-width wins)))
               (selc (window-body-width sel)))
          (say "guard: selected window shows the doc=%S; widest %dc - selected %dc = %d (must be <= 2)"
               (eq (window-buffer sel) rvt--doc) maxc selc (- maxc selc)))
        (say "page %d [%d,%d): fontified at start=%S, justified lines=%d of %d"
             (1+ page) beg end (get-text-property beg 'fontified)
             (rvt--count-stamped beg end) (pagination-rows rvt--table page))
        ;; Do the placeholder and a page window break the same text at the
        ;; same places?  Stamps are made from the placeholder's breaks; the
        ;; page draws with its own.  Done BEFORE the forced pass 3 below,
        ;; which restamps.
        (let ((pw (or (cl-loop for s in rvt--pool
                               when (and (eql (aref s 1) page)
                                         (frame-live-p (aref s 0)))
                               return (frame-root-window (aref s 0)))
                      (car (delq nil pages)))))
          (when (and pw (window-live-p rvt--placeholder))
            (cl-flet ((ends (win)
                        (save-excursion
                          (goto-char beg)
                          (cl-loop repeat 40
                                   collect (progn (vertical-motion 1 win)
                                                  (point))))))
              (let* ((a (ends rvt--placeholder))
                     (b (ends pw))
                     (n (cl-loop for x in a for y in b count (/= x y)))
                     (first (cl-loop for x in a for y in b for i from 0
                                     when (/= x y) return (list i x y))))
                (say "line ends, placeholder vs a page window (first 40 lines of page %d): %d differ; first difference (line end-in-placeholder end-in-page) = %S"
                     (1+ page) n first)))))
        (when (and (window-live-p rvt--placeholder)
                   (fboundp 'face-extra--dispatch-pass3))
          (condition-case err
              (with-selected-window rvt--placeholder
                (setq face-extra--pass3-force-full t)
                (face-extra--dispatch-pass3 beg end))
            (error (say "forced pass 3 signalled: %S" err)))
          (say "after forced pass 3 with the placeholder selected: justified lines=%d"
               (rvt--count-stamped beg end)))))
    (with-current-buffer (get-buffer-create "*rvt-diagnose*")
      (erase-buffer)
      (insert (mapconcat #'identity (nreverse out) "\n") "\n")
      (goto-char (point-min)))
    (pop-to-buffer "*rvt-diagnose*")))

(defun rvt--after-change (beg end len)
  "Update the pagination after the document text BEG..END replaced LEN chars.
The page table moves the page starts after the edit with the text and the
frontier back to the page the edit is in (`pagination-after-change').
The pages are fitted again in the background, once Emacs has been idle
for `rvt-repaginate-delay' seconds."
  (when (and rvt--table rvt--pool)
    (let ((p (pagination-after-change rvt--table beg end len))
          (l rvt-lookahead-pages))
      (when p
        (setq rvt--edit-target
              (max rvt--edit-target
                   (if (eq l t) most-positive-fixnum (+ p 2 l)))))))
  (when (timerp rvt--timer) (cancel-timer rvt--timer))
  (setq rvt--timer nil)
  (when (timerp rvt--settle-timer) (cancel-timer rvt--settle-timer))
  (setq rvt--settle-timer nil)
  (rvt--schedule rvt-repaginate-delay))

(defun rvt-refresh ()
  "Repaginate the whole document exactly, then re-place the page frames.
This is what the background work does a page at a time; it blocks Emacs
for as long as the whole document takes (seconds for a long one)."
  (interactive)
  (when (and rvt--doc (buffer-live-p rvt--doc) (frame-live-p rvt--viewer))
    (let* ((win (frame-root-window rvt--viewer))
           (px (rvt--scroll-px win))
           (old (pagination-count rvt--table))
           (old-k (rvt--k))
           (t0 (float-time)))
      (setq rvt--title (rvt--find-title))
      (rvt--paginate-all)
      (unless (and (= old (pagination-count rvt--table)) (= old-k (rvt--k)))
        (rvt--build-host))
      (dolist (s rvt--pool) (aset s 2 nil)) ; force window-start re-set
      (rvt--set-scroll-px win px)
      (rvt--update win)
      (message "rvt: %d pages, exact, in %.1f s" (pagination-count rvt--table)
               (- (float-time) t0)))))

;;;###autoload
(define-minor-mode rvt-mode
  "Show this Org buffer as pages in recycled child frames (prototype).
Turning the mode on starts the viewer over the selected window; turning
it off tears everything down.  Only one buffer can be shown at a time:
enabling the mode in another buffer disables it in the first."
  :lighter " Pages"
  (if rvt-mode
      (condition-case err
          (rvt--start)
        (error (setq rvt-mode nil)
               (rvt--stop)
               (signal (car err) (cdr err))))
    (rvt--stop)))

(defun rvt-start ()
  "Start the recycler view on the current buffer (turn on `rvt-mode')."
  (interactive)
  (rvt-mode 1))

(defun rvt-stop ()
  "Tear the recycler view down (turn off `rvt-mode')."
  (interactive)
  (if (buffer-live-p rvt--doc)
      (with-current-buffer rvt--doc (rvt-mode -1))
    (rvt--stop)))

(defun rvt--on-kill-buffer ()
  "Tear the viewer down when the document buffer is killed."
  (when (eq (current-buffer) rvt--doc)
    (setq rvt--olivetti-was nil)        ; the buffer is going away
    (rvt--stop)))

(defun rvt--disable-olivetti ()
  "Turn Olivetti off in the document; the page windows get their own margins.
Olivetti centres a body of its own width in every window showing the
buffer, with a minimum margin it will not go below, which fights a page
that has to be a fixed sheet.  The document's own window is hidden under
the viewer, so nothing is lost there.  Turning Olivetti off can also
turn `visual-line-mode' off (it recalls the state from before it was
enabled), and the pages need word wrap, so that is put back.
`rvt--restore-olivetti' undoes it."
  (with-current-buffer rvt--doc
    (setq rvt--olivetti-was (bound-and-true-p olivetti-mode)
          rvt--vlm-was (bound-and-true-p visual-line-mode))
    (when (and rvt--olivetti-was (fboundp 'olivetti-mode))
      (olivetti-mode -1)
      (when (and rvt--vlm-was (not visual-line-mode))
        (visual-line-mode 1)))))

(defun rvt--restore-olivetti ()
  "Turn Olivetti back on in the document if `rvt--disable-olivetti' turned it off."
  (when (and rvt--olivetti-was (buffer-live-p rvt--doc)
             (fboundp 'olivetti-mode))
    (with-current-buffer rvt--doc
      (olivetti-mode 1)
      (if rvt--vlm-was
          (unless visual-line-mode (visual-line-mode 1))
        (when visual-line-mode (visual-line-mode -1)))))
  (setq rvt--olivetti-was nil))

(defun rvt--start ()
  "Start the recycler-view prototype on the current (Org) buffer."
  (rvt--stop)
  (setq rvt--doc (current-buffer)
        rvt--start-pos (point)
        rvt--cursor-was (cons (local-variable-p 'cursor-in-non-selected-windows)
                              cursor-in-non-selected-windows)
        rvt--margins nil)
  (rvt--disable-olivetti)
  (rvt--resolve-geometry)
  (setq rvt--title (rvt--find-title))
  (setq rvt--width (rvt--resolve-width))
  (clrhash rvt--text-width-cache)
  (setq rvt--placeholder (selected-window)
        rvt--viewer-geom nil
        rvt--slack-px nil)
  (rvt--slack)                          ; measure while the text is fontified
  (rvt--setup-host)
  (setq rvt--viewer (rvt--make-viewer))
  (rvt--sync-viewer)
  (setq rvt--pool
        (cl-loop repeat rvt-pool-size
                 collect (vector (rvt--make-page-frame) nil nil nil nil nil)))
  ;; Strips are created after the pages so they start out above them.
  (when rvt-strips
    (setq rvt--header (rvt--make-chrome " *rvt-header*")
          rvt--footer (rvt--make-chrome " *rvt-footer*")))
  (setq rvt--narrow-calls 0 rvt--narrow-checks 0 rvt--narrow-diffs 0
        rvt--vis-hi 0)
  (with-current-buffer rvt--doc
    (pagination-mode 1)
    (setq pagination-windows-function #'rvt--page-windows)
    (add-hook 'pagination-observed-hook #'rvt--on-observed nil t))
  (setq rvt--table (pagination-table rvt--doc))
  (let ((t0 (float-time)))
    (rvt--paginate-initial)
    ;; The page holding point must be exact before it is shown.
    (rvt--paginate-to rvt--start-pos)
    (setq rvt--initial-secs (- (float-time) t0)))
  (setq rvt--full-pass (and rvt-paginate-all-on-start
                            (not (pagination-complete-p rvt--table))))
  (rvt--build-host)
  (setq rvt--emulation-alist `((rvt-doc-mode . ,(rvt--make-doc-map))))
  (with-current-buffer rvt--doc
    (rvt-doc-mode 1)
    (setq rvt-mode t)
    (add-hook 'kill-buffer-hook #'rvt--on-kill-buffer nil t)
    (add-hook 'after-change-functions #'rvt--after-change nil t)
    (add-hook 'post-command-hook #'rvt--follow nil t))
  (setq rvt--follow-state nil rvt--need-pos nil rvt--swallow-up nil)
  (dolist (f rvt--evil-goto-commands)
    (when (fboundp f) (advice-add f :around #'rvt--evil-goto)))
  (add-to-list 'emulation-mode-map-alists 'rvt--emulation-alist)
  (dolist (f rvt--pass3-entry-points)
    (when (fboundp f) (advice-add f :around #'rvt--in-placeholder)))
  (add-hook 'pre-redisplay-functions #'rvt--pre-redisplay)
  (add-hook 'delete-frame-functions #'rvt--on-delete-frame)
  (add-hook 'window-size-change-functions #'rvt--on-window-change)
  (add-hook 'window-configuration-change-hook #'rvt--on-window-change)
  (make-frame-visible rvt--viewer)
  (rvt--show-point rvt--start-pos)
  (let ((fitted (cl-remove 0 (plist-get (pagination-snapshot rvt--table)
                                        :lines))))
    (message "rvt: %s%d pages (%d exact, %.1f s); sheet %d x %d px (margins %d top, %d bottom; text %d; zoom %.2f; rvt-page-height-px=%S); lines per page %d..%d; pitch %d px (%d host lines of %d px)"
             (if (pagination-complete-p rvt--table) "" "~")
             (pagination-count rvt--table)
             (if (pagination-complete-p rvt--table)
                 (pagination-count rvt--table)
               (1- (pagination-valid rvt--table)))
             rvt--initial-secs
             rvt--width (rvt--max-h)
             rvt--margin-top rvt--margin-bottom rvt--page-px (rvt--zoom)
             rvt-page-height-px
             (apply #'min (or fitted '(0)))
             (apply #'max (or fitted '(0)))
             (rvt--pitch) (rvt--k) rvt-host-line-px)))

(defun rvt--stop ()
  "Tear down the prototype: frames, host buffer, hooks."
  (dolist (f rvt--pass3-entry-points)
    (when (fboundp f) (advice-remove f #'rvt--in-placeholder)))
  (dolist (f rvt--evil-goto-commands)
    (when (fboundp f) (advice-remove f #'rvt--evil-goto)))
  (remove-hook 'pre-redisplay-functions #'rvt--pre-redisplay)
  (remove-hook 'delete-frame-functions #'rvt--on-delete-frame)
  (remove-hook 'window-size-change-functions #'rvt--on-window-change)
  (remove-hook 'window-configuration-change-hook #'rvt--on-window-change)
  (setq emulation-mode-map-alists
        (delq 'rvt--emulation-alist emulation-mode-map-alists))
  (when (timerp rvt--timer) (cancel-timer rvt--timer))
  (setq rvt--timer nil)
  (when (timerp rvt--settle-timer) (cancel-timer rvt--settle-timer))
  (setq rvt--settle-timer nil)
  (when rvt--table (pagination-set-anchor rvt--table nil))
  (when (buffer-live-p rvt--doc)
    (with-current-buffer rvt--doc
      (remove-hook 'pagination-observed-hook #'rvt--on-observed t)
      (setq pagination-windows-function nil)
      (pagination-mode -1)
      (remove-hook 'after-change-functions #'rvt--after-change t)
      (remove-hook 'kill-buffer-hook #'rvt--on-kill-buffer t)
      (remove-hook 'post-command-hook #'rvt--follow t)
      (when rvt--cursor-was
        (if (car rvt--cursor-was)
            (setq-local cursor-in-non-selected-windows (cdr rvt--cursor-was))
          (kill-local-variable 'cursor-in-non-selected-windows)))
      (setq rvt--cursor-was nil)
      (setq rvt-mode nil)
      (rvt-doc-mode -1)))
  (dolist (s rvt--pool)
    (when (frame-live-p (aref s 0)) (delete-frame (aref s 0) t)))
  (dolist (c (list rvt--header rvt--footer))
    (when (and c (frame-live-p (aref c 0))) (delete-frame (aref c 0) t)))
  (when (frame-live-p rvt--viewer) (delete-frame rvt--viewer t))
  (dolist (b (list rvt--host (get-buffer " *rvt-header*")
                   (get-buffer " *rvt-footer*")))
    (when (buffer-live-p b) (kill-buffer b)))
  ;; Undo `rvt--match-placeholder' before Olivetti sets its own margins.
  (when (window-live-p rvt--placeholder)
    (set-window-fringes rvt--placeholder nil nil)
    (set-window-margins rvt--placeholder nil nil))
  (rvt--restore-olivetti)
  (setq rvt--pool nil rvt--viewer nil rvt--host nil
        rvt--header nil rvt--footer nil
        rvt--placeholder nil rvt--viewer-geom nil rvt--margins nil
        rvt--doc nil rvt--table nil
        rvt--edit-target 0 rvt--full-pass nil))

(provide 'recycler-test)
;;; recycler-test.el ends here
