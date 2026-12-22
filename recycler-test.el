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
;;   that stage.)  Off by default now: "Page X of N" is shown in the
;;   document's mode line instead (`rvt-modeline-page'); the code is kept.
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
(require 'pagination-heights)
(require 'pagination-footnotes)

(defgroup rvt nil "Recycler-view pagination experiment." :group 'tools)

(defcustom rvt-page-width-px nil
  "Pixel width of a page frame (the whole sheet), or nil to derive it.
Derived: the `page-metrics' paper width times the text-scale zoom when
`page-metrics-mode' is on in the document, else
`rvt-fallback-page-width-px'.  The page's left and right margins are
window fringes inside it, exact to the pixel (see `rvt--margin-px')."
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

(defcustom rvt-no-special-glyphs t
  "Non-nil: the page and measuring frames get the parameter `no-special-glyphs'.
A window with no right fringe (a page window) keeps back the width of the
continuation glyph `\\' at its right edge, about 8 px, even though none is
drawn (Emacs 30.2 `xdisp.c' `init_iterator', read; in a test frame the
same text broke differently in 58 of 200 rows with and without the
parameter).  The placeholder (which has a fringe) does not, so the two
wrapped differently and the placeholder had to be kept narrower
\(`rvt-placeholder-slack-px').  With the parameter a page wraps at its full
width and the placeholder needs no slack.  Takes effect when `rvt-mode' is
turned on."
  :type 'boolean :group 'rvt)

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

(defcustom rvt-strips nil
  "Non-nil to show the title and page-number badges over the viewer.
The title floats at the top left and the page number at the bottom left,
each only as wide as its text.  Off by default: the page number is in the
mode line instead (`rvt-modeline-page').  Takes effect at the next start."
  :type 'boolean)

(defcustom rvt-modeline-page t
  "Non-nil to show \"p.X/N\" in the document buffer's mode line.
It replaces the line number in a buffer-local copy of `mode-line-position'
\(or, when that has no line-number element, is added to
`mode-line-misc-info').  X is the page under the middle of the viewport;
N is an estimate until pagination is complete, then it is followed by a
check mark.  Takes effect at the next start."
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
(defvar rvt--modeline-string nil
  "The \"Page X of N\" text shown in the mode line, or nil.")
(defconst rvt--modeline-element '(:eval (rvt--modeline-page))
  "The `mode-line-misc-info' element that shows `rvt--modeline-string'.")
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
the window fringes (`rvt--margin-px') then leave the text area its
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

(defun rvt--margin-px (&optional _frame)
  "Return (LEFT . RIGHT) side margins of a page, in pixels.
From the `page-metrics' left and right margins scaled by the zoom, else
`rvt-fallback-margin-px'.  They are shown as window FRINGES, which are
exact to the pixel; window margins are whole columns (up to half a column
of error on each side).  Optional _FRAME is ignored (it was the frame
whose column width the old column version divided by)."
  (with-current-buffer rvt--doc
    (let* ((pm (and (bound-and-true-p page-metrics-mode)
                    (fboundp 'page-metrics-mm-to-px)))
           (z (rvt--zoom))
           (px (lambda (var)
                 (let ((mm-px (and pm (boundp var)
                                   (page-metrics-mm-to-px (symbol-value var)))))
                   (max 0 (round (* z (or mm-px rvt-fallback-margin-px))))))))
      (cons (funcall px 'page-metrics-margin-left)
            (funcall px 'page-metrics-margin-right)))))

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

(defcustom rvt-footnote-zones nil
  "Non-nil: pages keep room at the bottom for their footnotes.
Needs the footnotes in a trailing \"Footnotes\" section (`org-footnote-section')
and lazy pagination.  A page then ends before the row whose notes would not
fit (`pagination-footnotes'), the section is hidden in the last page, and
the room left at the bottom of each page is its footnote zone, where the
page's notes are shown in a child frame (the footnote window)."
  :type 'boolean :group 'rvt)

(defvar org-footnote-section)

(defvar rvt--fn-section-was nil
  "(LOCAL-P . VALUE) of `org-footnote-section' before the mode set it, or nil.")

(defvar rvt--fnh-cache nil
  "(KEY . HASH) caching `rvt--footnote-page-h' by page start.")

(defun rvt--footnotes-on-p ()
  "Non-nil if page fitting reserves footnote room in the document."
  (and rvt-footnote-zones rvt--doc (buffer-live-p rvt--doc)
       (with-current-buffer rvt--doc (pagination-footnotes-active-p))))

(defun rvt--footnote-page-h (page)
  "Height of the rows the estimate gives PAGE with footnote room kept, or nil.
Used for a page that was not displayed yet: its window is sized to the rows
the estimate chose, not to the whole budget, or it would show one more row
whose notes nothing reserved."
  (when (and rvt--table (< page (pagination-count rvt--table))
             (rvt--footnotes-on-p))
    (let ((win (rvt--heights-window)))
      (when win
        (with-current-buffer rvt--doc
          (let* ((key (list (buffer-chars-modified-tick) face-extra--layout-gen
                            pagination-heights--sig-gen rvt--page-px
                            (pagination-heights--width win)))
                 (start (pagination-start rvt--table page)))
            (unless (equal (car rvt--fnh-cache) key)
              (setq rvt--fnh-cache (cons key (make-hash-table :test #'eql))))
            (let ((h (gethash start (cdr rvt--fnh-cache) 'none)))
              (when (eq h 'none)
                (setq h (save-excursion
                          (save-restriction
                            (widen)
                            (let ((acc (nth 2 (pagination-heights--page-end
                                               win start rvt--page-px))))
                              (and acc (> acc 0) (min acc rvt--page-px))))))
                (puthash start h (cdr rvt--fnh-cache)))
              h)))))))

(defun rvt--page-h (page)
  "Pixel height of the lines on PAGE (at most `rvt--page-px')."
  (or (and rvt--table (< page (pagination-count rvt--table))
           (pagination-height rvt--table page))
      (rvt--footnote-page-h page)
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

(defvar variable-spacing--inhibit-face-refresh)

(defun rvt--make-frame (params)
  "Create a frame with PARAMS without flushing the document's stamps.
A new frame recalculates its faces through `set-face-attribute', and
`variable-spacing' reacts to `body' by clearing every stamp and flushing
font-lock (measured in a profile: about a fifth of the start, and it
undoes fontification done before the frame existed)."
  (let ((variable-spacing--inhibit-face-refresh t))
    (make-frame params)))

(defun rvt--make-page-frame ()
  "Create an invisible child frame of the viewer showing the document."
  (let* ((frame-resize-pixelwise t)
         (f (rvt--make-frame
             `((parent-frame . ,rvt--viewer)
               (minibuffer . nil)
               (visibility . nil)
               (undecorated . t)
               (no-other-frame . t)
               ;; Keep window-system focus off the page frames: a page
               ;; frame that holds focus draws a cursor in its own
               ;; window even when that window's cursor type is nil, and
               ;; its `switch-frame' events clobber point.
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
               (child-frame-border-width . 1)
               ,@(when rvt-no-special-glyphs '((no-special-glyphs . t)))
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
                              :weight 'normal :slant 'normal)))
      ;; The side margins are fringes: they must show the page colour,
      ;; not the desktop colour of the `fringe' face.
      (dolist (face '(fringe olivetti-fringe))
        (when (facep face)
          (set-face-attribute face f :background bg))))
    f))

(defvar rvt--margins nil
  "Page side margins (LEFT . RIGHT) in pixels; see `rvt--margin-px'.")

(defun rvt--apply-window-margins (win)
  "Give page window WIN the page's left and right margins (Olivetti is off).
They are fringes (pixel-exact), persistent so that `set-window-buffer'
does not reset them; any window margin is cleared."
  (let ((m (or rvt--margins (setq rvt--margins (rvt--margin-px)))))
    (unless (equal (seq-take (window-fringes win) 2) (list (car m) (cdr m)))
      (set-window-fringes win (car m) (cdr m) nil t))
    (let ((wm (window-margins win)))
      (when (or (> (or (car wm) 0) 0) (> (or (cdr wm) 0) 0))
        (set-window-margins win 0 0)))))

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
  "Pixel width of WIN's left fringe (where the text area starts)."
  (or (car (window-fringes win)) (car rvt--margins) 0))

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
    ;; Always: something else (Olivetti's text-scale hook, a window
    ;; reset) can zero the side margins without changing the key.
    (rvt--apply-window-margins win)
    (unless (equal (aref slot 5) key)
      (let ((f (window-frame win))
            (frame-resize-pixelwise t))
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
         (f (rvt--make-frame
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

;;;; Reveals change the layout

(defcustom rvt-suppress-reveal t
  "Non-nil: the reveal-near-point modes do nothing in the paginated document.
`org-block-appear' shows both delimiter lines of the block point is in,
and `org-appear' shows the emphasis markers around point: each adds
rows, so the page that holds them no longer ends where the page table
says (the observer then corrects it, and refits the pages after it).
Scrolling moves point, so the layout changed as you scrolled.  While
this is on, those reveals are skipped and the pages show the resting
layout, the one the table is fitted for.  (Read in the code and in the
traces: the corrections cluster on the pages around point.)  Turn it off
to edit with reveals and accept corrections."
  :type 'boolean :group 'rvt)

(defconst rvt--reveal-functions '(org-block-appear--post-command
                                  org-appear--post-cmd)
  "Post-command functions `rvt--no-reveal' silences while `rvt-mode' is on.")

(defun rvt--no-reveal (orig &rest args)
  "Around advice for `rvt--reveal-functions': skip them in the paginated document."
  (unless (and rvt-suppress-reveal rvt--doc
               (eq (current-buffer) rvt--doc) (bound-and-true-p rvt-mode))
    (apply orig args)))

(declare-function org-block-appear--hide-line-at "org-block-appear")
(defvar org-block-appear--revealed)

(defun rvt--unreveal ()
  "Hide the block delimiters `org-block-appear' has revealed in the document."
  (when (and rvt-suppress-reveal (fboundp 'org-block-appear--hide-line-at)
             (buffer-live-p rvt--doc))
    (with-current-buffer rvt--doc
      (when (and (boundp 'org-block-appear--revealed) org-block-appear--revealed)
        (org-block-appear--hide-line-at
         (plist-get org-block-appear--revealed :begin-pos))
        (org-block-appear--hide-line-at
         (plist-get org-block-appear--revealed :end-pos))
        (setq org-block-appear--revealed nil)))))

(defun rvt--slack ()
  "Return the pixels the placeholder is kept narrower than a page.
`rvt-placeholder-slack-px' if set, else the last measured width of a
space in the document's text (`rvt--slack-px', refreshed by
`rvt--paginate'), measuring it now if there is none yet; 8 if it cannot
be measured."
  (or rvt-placeholder-slack-px
      ;; With `no-special-glyphs' a page wraps at its full width, and the
      ;; justification leaves the 1 px the placeholder's fringe needs
      ;; (`face-extra-window-text-width'), so the widths can be equal.
      (and rvt-no-special-glyphs 0)
      rvt--slack-px
      (setq rvt--slack-px (rvt--measure-slack))
      8))

(defvar rvt--mf)
(defvar rvt-measure-frame)

(defun rvt--reference-window ()
  "Return the window whose text width the placeholder has to match.
The measuring frame's window when there is one that is shown, else the
first pool frame's.  A pool frame is invisible until a page is placed in
it, and an invisible frame's window margins are not yet in pixels: the
first frame's body was measured 741 px wide, against 757 once displayed
(26 margin columns taken at the frame font's width, then at the
remapped default font's).  Matching the placeholder to it fitted the
first fifty pages for 741 px; the real width then arrived in a
redisplay, and everything was stamped again."
  (let ((mf (and (bound-and-true-p rvt-measure-frame)
                 (frame-live-p rvt--mf)
                 (frame-visible-p rvt--mf)
                 rvt--mf)))
    (frame-root-window (or mf (aref (car rvt--pool) 0)))))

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
    (let* ((pw (rvt--reference-window))
           (target (- (window-body-width pw t) (rvt--slack))))
      (unless (= (window-body-width ph t) target)
        (rvt--tr (format "placeholder width %d -> %d (page window body %d, margins %S, fringes %S; slack %S; rvt--width %S)"
                         (window-body-width ph t) target (window-body-width pw t)
                         (window-margins pw) (seq-take (window-fringes pw) 2)
                         (rvt--slack) rvt--width)
                 t)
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

(defvar rvt--header)
(defvar rvt--footer)

(defun rvt--our-frames ()
  "Return the live frames this mode made: pages, measuring frame, viewer, strips."
  (cl-remove-if-not
   #'frame-live-p
   (append (mapcar (lambda (s) (aref s 0)) rvt--pool)
           (mapcar (lambda (s) (and (> (length s) 6) (aref s 6))) rvt--pool)
           (list rvt--mf rvt--viewer)
           (mapcar (lambda (c) (and c (aref c 0)))
                   (list rvt--header rvt--footer)))))

(defvar rvt--healing nil "Non-nil while `rvt--heal-foreign-windows' runs.")

(defun rvt--heal-foreign-windows ()
  "Remove windows that something put into a page frame.
A page frame has one window, showing the document.  Popup rules and
`display-buffer' have been seen to use the selected frame, and the
selected frame can be a page frame; side windows ignore the frame's
`unsplittable' parameter.  Such a window divides the page and changes
its text area.  Delete the others and show the document again."
  (unless rvt--healing
    (let ((rvt--healing t))
      (dolist (s rvt--pool)
        (let* ((f (aref s 0))
               (root (and (frame-live-p f) (frame-root-window f))))
          (when (and root
                     (or (cdr (window-list f 'no-minibuf))
                         (not (eq (window-buffer root) rvt--doc))))
            (rvt--tr (format "foreign window in a page frame: %S"
                             (mapcar (lambda (w) (buffer-name (window-buffer w)))
                                     (window-list f 'no-minibuf))))
            (delete-other-windows root)
            (set-window-dedicated-p root nil)
            (set-window-buffer root rvt--doc)
            (set-window-fringes root 0 0)
            (rvt--apply-window-margins root)
            ;; Placed again by the next `rvt--update'.
            (aset s 1 nil) (aset s 2 nil) (aset s 5 nil)))))))

;;;; Text scale
;;
;; `text-scale-mode' remaps `default' in the document buffer, so every
;; window of the buffer (placeholder and pages) shows bigger or smaller
;; text at once.  What it cannot do is resize the sheets: the page frames,
;; their margins and the page height are in pixels, derived from the zoom
;; (`rvt--zoom') when the viewer starts.  So a change of the zoom runs the
;; geometry again (`rvt--rescale'), as the start does, and the pagination
;; with it: the text and the sheet scale together, so the breaks should
;; stay where they were, but the table is made again from the new row
;; heights rather than assumed to.

(defvar rvt--settle-timer)
(defvar rvt--lazy-dirty)
(defvar rvt--lazy-sig-gen)
(defvar rvt--full-pass)

(defvar rvt--zoom-applied 1.0
  "The zoom (`rvt--zoom') the page geometry was last resolved for.")

(defvar rvt--zoom-timer nil "Idle timer for `rvt--rescale', or nil.")

(defun rvt--zoom-check ()
  "Schedule `rvt--rescale' if the document's text scale changed.
Run from `text-scale-mode-hook' and `post-command-hook' in the document."
  (when (and rvt--table rvt--pool (buffer-live-p rvt--doc)
             (not (timerp rvt--zoom-timer))
             (> (abs (- (rvt--zoom) rvt--zoom-applied)) 1e-6))
    ;; Idle, so a run of `text-scale-increase' presses is one rescale.
    (setq rvt--zoom-timer (run-with-idle-timer 0.25 nil #'rvt--rescale))))

(defun rvt--rescale ()
  "Resolve the page geometry and the pagination again for the new text scale.
Resizes every page frame and its margins, re-estimates (or fits again)
the page table, rebuilds the host and shows the page holding point."
  (setq rvt--zoom-timer nil)
  (when (and rvt--table rvt--pool (frame-live-p rvt--viewer)
             (buffer-live-p rvt--doc)
             (> (abs (- (rvt--zoom) rvt--zoom-applied)) 1e-6))
    (if (input-pending-p)
        (setq rvt--zoom-timer (run-with-idle-timer 0.25 nil #'rvt--rescale))
      (condition-case err
          (let* ((z (rvt--zoom))
                 (ratio (/ z rvt--zoom-applied))
                 (pt (with-current-buffer rvt--doc (point)))
                 (t0 (float-time))
                 (laps nil)
                 (last (float-time))
                 (lap (lambda (name)
                        (let ((now (float-time)))
                          (push (format "%s %.2f" name (- now last)) laps)
                          (setq last now)))))
            (setq rvt--zoom-applied z)
            (rvt--note "text scale: zoom now %.3f; geometry made again" z)
            (when (timerp rvt--timer) (cancel-timer rvt--timer))
            (setq rvt--timer nil)
            (when (timerp rvt--settle-timer) (cancel-timer rvt--settle-timer))
            (setq rvt--settle-timer nil)
            (setq rvt--margins nil
                  rvt--lazy-dirty nil
                  ;; A space is `ratio' times as wide; `rvt--prepare-geometry'
                  ;; replaces this with a measurement when it can.
                  rvt--slack-px (and rvt--slack-px (round (* ratio rvt--slack-px)))
                  rvt--width (rvt--resolve-width))
            (clrhash rvt--text-width-cache)
            ;; Every slot is placed, sized and given its margins again.
            ;; The footnote frames go too: a window still at the old width
            ;; showing the same text would have its stamps fought over with
            ;; the pages' windows at the new one.  They are shown again when
            ;; the pages are placed.
            (dolist (s rvt--pool)
              (aset s 1 nil) (aset s 2 nil) (aset s 5 nil)
              (rvt--hide-notes s))
            (rvt--prepare-geometry)
            (funcall lap "geometry")
            (rvt--relayout)
            (funcall lap "relayout")
            ;; The starts stay: the text and the sheet scale together, so a
            ;; page break does not move.  Only the pixel heights change.
            ;; Pages are laid out and read when they are displayed, and
            ;; corrected then if the break did move (rounding).
            (pagination-scale-heights rvt--table ratio)
            ;; The model's caches were cleared by the relayout; that is not
            ;; a reason to estimate the starts again.
            (with-current-buffer rvt--doc
              (setq rvt--lazy-sig-gen pagination-heights--sig-gen))
            (funcall lap "table")
            (rvt--build-host)
            (funcall lap "host")
            (rvt--show-point pt)
            (funcall lap "show")
            (face-extra-observe-request 'pagination rvt--doc)
            (rvt--note "text scale: done in %.1f s (%s), %d pages, sheet %d x %d, margins %S"
                       (- (float-time) t0)
                       (mapconcat #'identity (nreverse laps) ", ")
                       (pagination-count rvt--table)
                       rvt--width (rvt--max-h) rvt--margins))
        (error (message "rvt: text scale change failed: %S" err))))))

(defun rvt--on-window-change (&rest _)
  "Keep the nested viewer on its placeholder after window changes."
  (when (and rvt--viewer (frame-live-p rvt--viewer))
    (condition-case err
        (progn (rvt--heal-foreign-windows)
               (rvt--sync-viewer)
               (rvt--update))
      (error (message "rvt: sync failed: %S" err)))))

;; Where popups and the report buffers go.  `display-buffer' uses the
;; selected frame, which can be a page frame (`rvt-trace-show' was seen to
;; open its buffer inside one, dividing the page).  The selection is moved
;; back to the placeholder, and while it is on one of our frames a buffer
;; is shown in the user's frame instead.

(defun rvt--selected-frame-ours-p (&rest _)
  "Non-nil if the selected frame is one this mode made."
  (and (frame-live-p rvt--viewer)
       (memq (selected-frame) (rvt--our-frames))))

(defun rvt--display-buffer-main (buffer alist)
  "Display BUFFER in the frame the viewer is nested in, using ALIST.
Return the window, or nil to let `display-buffer' try its other actions."
  (let ((main (and (frame-live-p rvt--viewer) (frame-parent rvt--viewer))))
    (when (frame-live-p main)
      (rvt--tr (format "display-buffer %s redirected from a page frame"
                       (buffer-name buffer)))
      (with-selected-frame main
        (display-buffer buffer (cons nil alist))))))

(defconst rvt--display-entry
  '(rvt--selected-frame-ours-p (rvt--display-buffer-main))
  "The `display-buffer-alist' entry that keeps buffers out of our frames.")

(defvar rvt--reclaim-timer nil "Timer for `rvt--reclaim-selection'.")

(defun rvt--on-select (&rest _)
  "Schedule moving the selection off our frames (see `rvt--reclaim-selection')."
  (when (and (not (timerp rvt--reclaim-timer)) (rvt--selected-frame-ours-p))
    (setq rvt--reclaim-timer
          ;; No focus request (NO-FOCUS t): asking the window system to
          ;; move the focus sends focus events, which select a page frame
          ;; again; the selection was seen going back and forth about six
          ;; times a second that way, with point stuck.
          (run-at-time 0 nil #'rvt--reclaim-selection t))))

(defun rvt--reclaim-selection (&optional no-focus carry)
  "If a page frame (or another of ours) is selected, select the placeholder.
With NO-FOCUS the window system is not asked to move the input focus (only
Emacs's own selection changes): asking from a command hook can make the
window system send focus events, each of which runs another command.
`select-window' restores the point the placeholder was left with.  With
CARRY (a command has just run in the page window) the point of the
document is carried across instead; without it, the point is the page
window's own, which selecting its frame has just stored in the buffer: a
page window not holding point has its point parked at its page's start,
and carrying that is the snap-back to the page start."
  (setq rvt--reclaim-timer nil)
  (when (and (rvt--selected-frame-ours-p)
             (window-live-p rvt--placeholder)
             (not (active-minibuffer-window)))
    (let ((pt (and carry
                   (eq (window-buffer (selected-window)) rvt--doc)
                   (with-current-buffer rvt--doc (point)))))
      (rvt--note "reclaim: selected %S (frame %S) this-command=%S no-focus=%S pt=%S; placeholder window-point %S"
                 (selected-window) (frame-parameter (selected-frame) 'name)
                 this-command no-focus pt (window-point rvt--placeholder))
      (rvt--tr (format "selection was on frame %S window %S; back to the placeholder (point %S, placeholder had %S)"
                       (frame-parameter (selected-frame) 'name)
                       (selected-window) pt (window-point rvt--placeholder)))
      (if no-focus
          (select-frame (window-frame rvt--placeholder) t)
        (select-frame-set-input-focus (window-frame rvt--placeholder)))
      (select-window rvt--placeholder)
      (when (and pt (eq (current-buffer) rvt--doc))
        (goto-char pt)))))

(defvar rvt--on-command-times nil
  "Times of the recent reclaims from `rvt--on-command', newest first.")

(defvar rvt--switches-ignored 0
  "How many switch-frame events to one of our frames were ignored.")

(defun rvt--ignore-switch-to-ours (orig event &rest args)
  "Around advice of `handle-switch-frame': ignore a switch to one of our frames.
The window system sends a switch-frame event whenever its focus, or the
frame a key came from, is a page frame (child frames take the focus when
clicked, and `select-frame-set-input-focus' cannot take it back on
Wayland).  Selecting the page frame restores the point of its window, a
parked one, in the document, which snapped the cursor back to the page
start.  The event is dropped here rather than turned into another
command, because other commands call `handle-switch-frame' themselves:
the prefix-argument map does (a count such as `6j' ended on the page
frame), and replacing the command would lose the pending prefix."
  (if (and rvt--pool (eq (car-safe event) 'switch-frame)
           (memq (cadr event) (rvt--our-frames)))
      (cl-incf rvt--switches-ignored)
    (apply orig event args)))

(defun rvt--on-pre-command ()
  "Before every command: keep the commands in the placeholder."
  (when rvt--pool
    ;; An error in a command hook makes Emacs clear the whole hook, so
    ;; none escapes from here.
    (condition-case err
        (rvt--on-command nil)
      (error (rvt--note "rvt--on-pre-command failed: %S" err)))))

(defun rvt--on-post-command ()
  "After every command: put the selection back on the placeholder.
The point is carried over only if a command (not a frame switch) ran in
the page window."
  (condition-case err
      (rvt--on-command (not (memq this-command
                                  '(nil handle-switch-frame ignore))))
    (error (rvt--note "rvt--on-post-command failed: %S" err))))

(defvar rvt--reclaim-paused-until 0.0
  "Time until which `rvt--on-command' does nothing (after a reclaim loop).")

(defun rvt--on-command (carry)
  "Select the placeholder if one of our frames is selected; CARRY: keep point.
`window-selection-change-functions' and the timer are too late: with the
focus in a page frame, a command ran in the page window, which scrolled
itself when point left the page and then moved point back."
  (when (and rvt--pool (rvt--selected-frame-ours-p))
    ;; Circuit breaker: more than 30 reclaims in a second means a loop
    ;; (the selection keeps coming back).  Pause for two seconds, then
    ;; try again; never remove the hooks (without them the point sticks).
    (let ((now (float-time)))
      (unless (< now rvt--reclaim-paused-until)
        (setq rvt--on-command-times
              (cons now (cl-remove-if (lambda (tm) (> (- now tm) 1.0))
                                      rvt--on-command-times)))
        (if (> (length rvt--on-command-times) 30)
            (progn
              (setq rvt--reclaim-paused-until (+ now 2.0)
                    rvt--on-command-times nil)
              (rvt--note "rvt--on-command: reclaim loop, paused 2 s"))
          (rvt--reclaim-selection t carry))))))

(defun rvt--make-top-level-viewer ()
  "Create the viewer as a separate top-level frame and show the host in it."
  (let* ((frame-resize-pixelwise t)
         (f (rvt--make-frame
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
         (f (rvt--make-frame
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

(defcustom rvt-prefontify t
  "Non-nil: fontify the whole document, blocking, before the first fit.
Passes 0-3 run over all of it (pass 3 with the placeholder selected, as
for the fits), so the fits and the first display find the text
fontified and stamped, and the caches (character widths) warm.  Measured
in the owner's session: about 3 s for 195,000 characters.  The cost is
the same work the fits and the display would do anyway; it is paid at
once instead of spread over the start.  nil leaves it to them."
  :type 'boolean :group 'rvt)

(defcustom rvt-prefontify-chunk 20000
  "Characters fontified per call by the pre-pass (`rvt-prefontify')."
  :type 'integer :group 'rvt)

(defcustom rvt-start-gc-threshold (* 256 1024 1024)
  "`gc-cons-threshold' while `rvt-mode' starts, when higher than the current.
The start allocates a lot (fontification, layouts); in a profile garbage
collection was a fifth of it."
  :type 'integer :group 'rvt)

(defvar rvt--prefontify-secs 0.0
  "Seconds the last pre-pass (`rvt--prefontify') took.")

(defvar face-extra--pass3-skip)
(declare-function face-extra--dispatch-pass3 "face-extra")

(defun rvt--prefontify-sweep (fn)
  "Call FN with (BEG END) for consecutive chunks of the widened document."
  (let ((pos (point-min)) (chunk (max 1000 rvt-prefontify-chunk)))
    (while (< pos (point-max))
      (let ((end (min (point-max) (+ pos chunk))))
        (funcall fn pos end)
        (setq pos end)))))

(defun rvt--prefontify ()
  "Fontify the whole document (`rvt-prefontify'), widened, in two sweeps.
First passes 0-2 and Org's keywords, with pass 3 off
\(`face-extra--pass3-skip'); then pass 3 over the fontified text.  Done in
one go, pass 3 measures text that is not fontified yet, which fontifies it
inside the measurement, and the nested walk is refused and left as a
pending flush for an idle timer (measured: only 8,700 of 20,100 lines
stamped, the rest redone later).  Pass 3 runs with the placeholder
selected, as it does for the fits.
Run after every frame exists: creating a frame used to clear the stamps
\(see `variable-spacing--inhibit-face-refresh'), which would undo this."
  (setq rvt--prefontify-secs 0.0)
  (when rvt-prefontify
    (let ((t0 (float-time)))
      (with-current-buffer rvt--doc
        (save-restriction
          (widen)
          (let ((face-extra--pass3-skip t))
            (rvt--prefontify-sweep
             (lambda (beg end)
               (if (bound-and-true-p jit-lock-mode)
                   (jit-lock-fontify-now beg end)
                 (font-lock-ensure beg end)))))
          (rvt--tr "prefontify: sweep 1 (passes 0-2) done" t)
          (when (fboundp 'face-extra--dispatch-pass3)
            (let ((win (and rvt-stamp-in-placeholder
                            (window-live-p rvt--placeholder)
                            (eq (window-buffer rvt--placeholder) rvt--doc)
                            rvt--placeholder)))
              (rvt--prefontify-sweep
               (lambda (beg end)
                 (if win
                     (with-selected-window win
                       (face-extra--dispatch-pass3 beg end))
                   (face-extra--dispatch-pass3 beg end))))
              (rvt--tr (format "prefontify: sweep 2 (pass 3) done, placeholder selected: %s"
                               (and win t))
                       t)))))
      (setq rvt--prefontify-secs (- (float-time) t0)))))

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
  (setq rvt--margins (rvt--margin-px))
  (dolist (s rvt--pool)
    (rvt--apply-window-margins (frame-root-window (aref s 0))))
  ;; A text-scale change changes the space width; keep the old value if
  ;; the text is not fontified at the moment.
  (let ((m (rvt--measure-slack))) (when m (setq rvt--slack-px m)))
  ;; The measuring frame must be shown and displayed once, so its window
  ;; has its real text width, before the placeholder is matched to it
  ;; (see `rvt--reference-window').
  (when (and rvt-measure-frame (rvt--mf-window))
    (redisplay))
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

;;;; The measuring frame (step 5)
;;
;; The narrowed fitter (`rvt--fit-page') predicts what a page window will
;; show; measured live it is wrong on about a third of the pages, and the
;; display is the oracle (the observer corrects the table to it).  The
;; measuring frame asks the display itself: a child frame, clipped away
;; below the viewer, the size of a page's text area shows the document
;; from the page start, is redisplayed, and its whole rows are read with
;; the observer's reader.  The fit then is what a page window shows.
;; It needs a redisplay, so it is used only from the idle path; callers
;; that run inside commands (the reader returns nil there) keep the
;; narrowed fitter, which is also the fallback when the frame cannot
;; answer (the reason is counted).

(defcustom rvt-measure-frame t
  "Non-nil: fit pages in the background by displaying them in a measuring frame.
Nil: use the narrowed layout fitter (`rvt--fit-page') everywhere."
  :type 'boolean :group 'rvt)

(defvar rvt--mf nil "The measuring frame, or nil.")
(defvar rvt--mf-key nil "Geometry the measuring frame was last set up for.")
(defvar rvt--mf-stats (make-hash-table :test #'eq)
  "Outcome -> count of measuring-frame fits (`fit' or a fall-back reason).")
(defvar rvt--mf-secs 0.0 "Seconds spent in successful measuring-frame fits.")
(defvar rvt--mf-last-error nil "The last error a measuring-frame fit signalled.")

(defun rvt--mf-count (outcome)
  "Count OUTCOME of a measuring-frame fit."
  (puthash outcome (1+ (gethash outcome rvt--mf-stats 0)) rvt--mf-stats))

(defcustom rvt-mf-exact-sample 10
  "Read every Nth measuring-frame fit a second time, in an exactly sized window.
The first reading has slack below its rows, where the end of the rows is
inferred; the second is what a page window sized to the rows shows, and
wins when they differ.  It costs about three more redisplays (measured:
a fit takes about four times as long when every fit is checked), so it
is sampled.  1 checks every fit, 0 none.  `rvt-report' counts the
checks (`exact-checked') and the ends that differed (`exact-end-moved')."
  :type 'integer :group 'rvt)

(defvar rvt--mf-fit-n 0 "Number of measuring-frame fits, for the sampled check.")

(defvar rvt--mf-lines nil
  "Text height the measuring window's mode line was last set for, or nil.")

(defun rvt--mf-set-lines (win px)
  "Make the text area of measuring window WIN PX pixels tall.
As in a page window (`rvt--set-margins'), the mode line is the bottom
margin plus what is left of the page below PX, so the frame, and the
window's total height, stay the same.  A mode line below the text also
lets `window-lines-pixel-dimensions' list a last row that ends exactly
at the bottom of the text."
  (unless (eql rvt--mf-lines px)
    (let ((rvt--bg (face-background 'default (window-frame win)))
          (rvt--fg (face-foreground 'default (window-frame win))))
      (set-window-parameter
       win 'mode-line-format
       ;; An explicit ascent, or the font's descent is added to the
       ;; height (measured: 103 px for 96).
       (rvt--gap :width '(1) :ascent 50
                 :height (list (+ (- rvt--page-px px) rvt--margin-bottom)))))
    ;; Changing a window parameter does not ask for a new mode line;
    ;; without this its old height stays (measured: 103 px after a 96
    ;; px line was set).
    (with-current-buffer (window-buffer win) (force-mode-line-update))
    (setq rvt--mf-lines px)))

(defun rvt--mf-window ()
  "Return the measuring frame's window, set up and shown, or nil.
The frame is a child of the viewer placed below the viewer's bottom edge,
so it is clipped away; it has to be visible, an invisible frame is not
redisplayed.  Its window has the page window's margins and header line,
and a mode line of the bottom margin's height, so the text area is
`rvt--page-px' tall (`rvt--mf-set-lines' resizes it)."
  (when (and rvt-measure-frame rvt--pool (frame-live-p rvt--viewer)
             (frame-visible-p rvt--viewer))
    (unless (frame-live-p rvt--mf)
      (rvt--tr "measuring frame: creating" t)
      (setq rvt--mf (rvt--make-page-frame) rvt--mf-key nil)
      (rvt--tr "measuring frame: created" t))
    (let* ((f rvt--mf)
           (win (frame-root-window f))
           (frame-resize-pixelwise t)
           (rvt--bg (face-background 'default f))
           (rvt--fg (face-foreground 'default f))
           (key (list rvt--width rvt--margin-top rvt--page-px rvt--margin-bottom
                      rvt--margins
                      rvt--title rvt--bg rvt--fg)))
      ;; Park the frame below anything the viewer can ever cover.  It was
      ;; put just below the viewer's CURRENT bottom edge; a popup (the
      ;; describe-char window) shrinks the viewer, a fit then parked the
      ;; frame there, and when the popup was dismissed the viewer grew over
      ;; it: a page-sized frame of document text floating in the viewer
      ;; (screenshot, owner, 2026-12-20).  The display's height is more
      ;; than any frame's, and a child frame is clipped to its parent.
      ;; Neither the viewer's height nor a popup is part of the sizing key.
      (let ((park (+ (display-pixel-height) 20)))
        (unless (eql park (frame-parameter f 'rvt-park))
          (modify-frame-parameters
           f `((left . (+ 0)) (top . (+ ,park)) (rvt-park . ,park)))))
      (unless (equal key rvt--mf-key)
        (rvt--tr "measuring frame: resizing" t)
        (set-frame-size f rvt--width
                        (+ rvt--margin-top rvt--page-px rvt--margin-bottom) t)
        (rvt--apply-window-margins win)
        (set-window-parameter win 'header-line-format
                              (rvt--top-margin-line win))
        (setq rvt--mf-key key rvt--mf-lines nil))
      (rvt--mf-set-lines win rvt--page-px)
      (unless (frame-visible-p f) (make-frame-visible f))
      win)))

(defun rvt--mf-fit-1 (from)
  "Fit the page starting at FROM in the measuring frame.
Return (LINES END HEIGHT-PX SUM) as `rvt--fit-page' does, or a symbol
naming why the frame could not answer."
  (let ((win (rvt--mf-window)))
    (cond
     ((null win) 'no-frame)
     ;; The header line's real height is known only after a redisplay
     ;; (measured: 17 px before it, 96 px after), so a new or resized
     ;; frame is displayed once before its body height is checked.
     ((and (/= (window-body-height win t) rvt--page-px)
           (progn (redisplay)
                  (/= (window-body-height win t) rvt--page-px)))
      'geometry)
     (t
      (with-current-buffer rvt--doc
        (save-excursion
          (save-restriction
            (widen)
            ;; Fontify the page ahead of the display, so pass 3 has run
            ;; over all of it before its rows are laid out.
            (let ((to (min (point-max) (+ from (* 2 rvt--fontify-chunk)))))
              (if (bound-and-true-p jit-lock-mode)
                  (jit-lock-fontify-now from to)
                (font-lock-ensure from to)))
            (set-window-vscroll win 0 t)
            ;; The buffer's own point must not lie before FROM in the same
            ;; logical line: redisplay (`compute_window_start_on_continuation_line',
            ;; called before it sets point for a window that is not selected)
            ;; would then start the window at the row before FROM, using the
            ;; buffer's point and not the window's.  Measured.  The enclosing
            ;; `save-excursion' puts point back.
            (goto-char from)
            (set-window-start win from nil)
            (set-window-point win from)
            (cond
             ((not (redisplay)) 'interrupted)
             ((/= (window-start win) from) 'start-moved)
             (t
              (let ((rows (face-extra--observe-read-window win)))
                (if (null rows)
                    'unreadable
                  (let ((n (face-extra-rows-count rows))
                        (end (face-extra-rows-end rows))
                        (h (face-extra-rows-height rows)))
                    (cond
                     ((or (zerop n) (<= end from)) 'no-rows)
                     ;; Rows that reach the end of the document: the last
                     ;; one may be cut off by the bottom of the window.
                     ((and (>= end (point-max))
                           (not (eq t (pos-visible-in-window-p
                                       (point-max) win))))
                      'last-partial)
                     (t
                      ;; The slack reading's end is not used (it lands
                      ;; rows too early live); the end is N screen rows
                      ;; down from the start (`rvt--mf-end').
                      (setq end (rvt--mf-end win from n end))
                      (rvt--heights-learn win rows)
                      (if (and (> rvt-mf-exact-sample 0)
                               (zerop (mod (cl-incf rvt--mf-fit-n)
                                           rvt-mf-exact-sample)))
                          (progn (rvt--mf-count 'exact-checked)
                                 (rvt--mf-exact win from n end h rows))
                        (list n end h h))))))))))))))))

(defcustom rvt-estimate-from-heights nil
  "Non-nil: estimate the page starts after the frontier from row heights.
The pages not fitted yet then get starts from the heights of their rows
\(`pagination-heights-estimate-starts', in the measuring frame's window)
instead of the average page length, and every fit and every observed
page teaches the height model (`pagination-heights-learn-rows').  Off by
default: not yet checked live.  Set `pagination-heights-debug' to log the
rows whose height was estimated wrongly (`pagination-heights-report').
Takes effect when `rvt-mode' is switched on."
  :type 'boolean :group 'rvt)

(defcustom rvt-estimate-pagination t
  "Non-nil: paginate by estimate and render only the pages near point.
At start the whole table is estimated from row heights (no page is
rendered to find where it ends), and nothing is rendered ahead of the
view: no background fits, no full pass, no settling.  Pages are rendered
when they are in view (and `rvt-prefetch-pages' beside them); what the
display shows of a page is read back, and a page that ends elsewhere than
the table said replaces the next start, and the starts after it are
estimated again from there.  Errors are corrected where you look, not
before.  The footer keeps its tilde (the page count is an estimate).
Implies `rvt-estimate-from-heights'; needs `rvt-measure-frame'.
`rvt-refresh' still paginates exactly (rendering every page).  Takes
effect when `rvt-mode' is switched on."
  :type 'boolean :group 'rvt)

(defcustom rvt-lazy-estimate-seconds 1.0
  "Seconds a lazy table may spend estimating the pages after a correction.
Whatever the row heights have not covered by then is estimated from the
average page length, until the next correction.  At start there is no
limit (`rvt--paginate-estimated')."
  :type 'number :group 'rvt)

(defvar rvt--lazy-sig-gen)
(defvar rvt--lazy-timer)
(defvar rvt--lazy-dirty)
(defvar rvt--lazy-verify-timer)
(defvar rvt--lazy-verifies)
(defvar rvt--heights-budget nil
  "Seconds the height estimate may take, overriding the usual budget, or nil.")

(defun rvt--lazy-p ()
  "Non-nil if the page table is lazy: estimated, not rendered ahead."
  (and rvt--table (pagination-lazy-p rvt--table)))

(defun rvt--heights-on-p ()
  "Non-nil if the row height model is in use."
  (or rvt-estimate-from-heights rvt-estimate-pagination))

(defvar rvt--advancing)
(defvar rvt--heights-timer nil
  "Idle timer that primes the row heights ahead of the frontier, or nil.")

(defun rvt--heights-window ()
  "The window the height estimate lays rows out in, or nil."
  (let ((win (and (frame-live-p rvt--mf) (frame-root-window rvt--mf))))
    (and win (window-live-p win) (eq (window-buffer win) rvt--doc)
         (integerp rvt--page-px) win)))

(defun rvt--heights-schedule ()
  "Arrange for `rvt--heights-prime' to run when Emacs is idle."
  (unless (memq rvt--heights-timer timer-idle-list)
    (setq rvt--heights-timer
          (run-with-idle-timer 0.15 nil #'rvt--heights-prime))))

(defcustom rvt-heights-slice 0.15
  "Seconds of row-height work per slice of `rvt--heights-prime'.
A cold page costs about 60 ms (measured), so a document of 100 pages takes
about 6 s in all, spread over the background fits and idle time."
  :type 'number :group 'rvt)

(defun rvt--heights-estimate (_table from _pmax)
  "Estimate the starts of the pages after the frontier page that starts at FROM.
The `pagination-estimate-function' of the document while
`rvt-estimate-from-heights' is on.  Uses the measuring frame's window,
once it exists; nil (the average-length estimate) before.  It only uses
heights that are already stored (10 ms of cold work at most, so a fit is
not slowed down); the rest of the document's rows are laid out in slices
by `rvt--heights-prime', and what it could not estimate is left to the
average-length guess meanwhile."
  (let ((win (rvt--heights-window)))
    (when win
      (let* ((pagination-heights-estimate-seconds
              (or rvt--heights-budget
                  (if (rvt--lazy-p) rvt-lazy-estimate-seconds 0.01)))
             (r (pagination-heights-estimate-starts win from rvt--page-px)))
        (unless (or (cdr r) (rvt--lazy-p)) (rvt--heights-schedule))
        r))))

(defun rvt--heights-prime-now ()
  "Do one slice of row-height work ahead of the frontier; non-nil if more is due.
When the estimate reaches the end of the document the table's tail is
estimated again from the stored heights (fast), which is the point of all
this.  Nothing is done while a fit is under way, when the table is
complete, or when its tail is the old exact one (after an edit)."
  (when (and (rvt--heights-on-p) (buffer-live-p rvt--doc)
             (buffer-local-value 'rvt-mode rvt--doc)
             rvt--table (not rvt--advancing) (not (rvt--lazy-p))
             (not (pagination-complete-p rvt--table))
             (not (pagination-tail-exact-p rvt--table)))
    (with-current-buffer rvt--doc
      (let ((win (rvt--heights-window))
            (before (pagination-heights-stat :units-computed)))
        (when win
          (let* ((pagination-heights-estimate-seconds rvt-heights-slice)
                 (r (condition-case err
                        (pagination-heights-estimate-starts
                         win (pagination-frontier-start rvt--table) rvt--page-px)
                      (error (setq rvt--mf-last-error err) nil))))
            (cond
             ((cdr r) (pagination-extend-estimates rvt--table) nil)
             (t (> (pagination-heights-stat :units-computed) before)))))))))

(defun rvt--heights-prime ()
  "Idle-timer function: a slice of `rvt--heights-prime-now', and another if due."
  (setq rvt--heights-timer nil)
  (when (rvt--heights-prime-now) (rvt--heights-schedule)))

(defun rvt--heights-learn (win rows)
  "Teach the height model what ROWS, read from WIN, show; never signal."
  (when (rvt--heights-on-p)
    (condition-case err
        (with-current-buffer (window-buffer win)
          (pagination-heights-learn-rows
           win rows (and rvt--table
                         (pagination-page-at rvt--table
                                             (face-extra-rows-start rows)))))
      (error (setq rvt--mf-last-error err) nil))))

(defun rvt--heights-on-rows (window rows page)
  "`pagination-rows-read-functions' member: learn from a displayed page."
  (ignore page)
  (rvt--heights-learn window rows)
  (rvt--lazy-schedule))

(defvar rvt--mf-rows-secs (list 0.0 0.0)
  "Seconds spent in the narrowed and in the plain rows-down, `rvt--mf-end'.")
(defvar rvt--mf-rows-diffs nil
  "Fits where the narrowed and the plain rows-down disagreed, newest first.
Each is (FROM N NARROWED PLAIN SLACK).")

(defun rvt--mf-end (win from n slack-end)
  "Return the end of the N whole rows of WIN that start at FROM.
It is where N `vertical-motion's down from FROM end, unnarrowed (from the
paragraph start).  The same is done in a buffer narrowed to start at FROM
and the two are compared and timed: counters `rows-agree' and `rows-differ',
`rvt--mf-rows-secs' and `rvt--mf-rows-diffs'.  The plain end is returned
\(see the comment at the end); SLACK-END when it is not usable (not after
FROM, or past what the window shows)."
  (let* ((fontification-functions nil)
         (t0 (float-time))
         (narrowed (save-excursion
                     (rvt--call-narrowed
                      from (lambda () (vertical-motion n win) (point)))))
         (t1 (float-time))
         (plain (save-excursion
                  (goto-char from)
                  (vertical-motion n win)
                  (point)))
         (t2 (float-time)))
    (cl-incf (nth 0 rvt--mf-rows-secs) (- t1 t0))
    (cl-incf (nth 1 rvt--mf-rows-secs) (- t2 t1))
    (cond
     ((= narrowed plain) (rvt--mf-count 'rows-agree))
     (t (rvt--mf-count 'rows-differ)
        (push (list from n narrowed plain slack-end) rvt--mf-rows-diffs)
        (when (> (length rvt--mf-rows-diffs) 20)
          (setq rvt--mf-rows-diffs (cl-subseq rvt--mf-rows-diffs 0 20)))))
    ;; The plain (unnarrowed) result is the one used.  Measured live on 87
    ;; fits: the narrowed end differed from the plain one 15 times, and the
    ;; plain end agreed with the rows the window itself displayed
    ;; (`rhc-check-all' chain), so a narrowed end put page starts inside
    ;; rows and every later page was off.  The narrowed call is still made
    ;; for the comparison counters (`rows-differ'); it can be dropped once
    ;; the cause of the difference is known.
    (cond
     ((<= plain from) (rvt--mf-count 'rows-unusable) slack-end)
     ((> plain (window-end win)) (rvt--mf-count 'rows-past-window) slack-end)
     (t plain))))

(defvar rvt--mf-diag nil
  "Sampled comparisons of ways to find the end of a page, newest first.
Each is a plist (see `rvt--mf-probe') with :end2, the end read from the
window sized to its rows, and the candidates to compare it with.")

(defun rvt--mf-probe (win from n rows)
  "Return candidate ends of the page at FROM, read in measuring window WIN.
WIN still has slack below its N whole rows (ROWS).  Each candidate is a
way of finding where the whole rows end without resizing the window:
:end the slack reading as made (the start of the row after the one at
the sampled y, `vertical-motion' from the paragraph start), :nvm the
same from a buffer narrowed to start at FROM, :vm-n and :nvm-n N screen
rows down from FROM, unnarrowed and narrowed, :below the position
displayed at the first pixel below the last whole row.  :posn and :y
are the position and pixel the slack reading sampled."
  (let* ((tr (face-extra-rows-trace rows))
         (p (plist-get tr :posn))
         (y (plist-get tr :y))
         (below (let ((posn (posn-at-x-y
                             0 (+ (plist-get tr :top) (plist-get tr :last) 1)
                             win)))
                  (and posn (integerp (posn-point posn)) (posn-point posn))))
         (vm (lambda () (and (> (vertical-motion 1 win) 0) (point)))))
    (list :from from :n n :y y :posn p :end (plist-get tr :vm)
          :nvm (and p (save-restriction
                        (narrow-to-region from (point-max))
                        (save-excursion (goto-char p) (funcall vm))))
          :vm-n (save-excursion (goto-char from)
                                (vertical-motion n win) (point))
          :nvm-n (save-restriction
                   (narrow-to-region from (point-max))
                   (save-excursion (goto-char from)
                                   (vertical-motion n win) (point)))
          :below below)))

(defun rvt--mf-exact (win from n end h rows)
  "Return the fit of the page at FROM seen again with a text area H tall.
N, END, H and ROWS are what the first reading found, in a text area with
slack below its rows.  The end of the rows is not trusted from such a window
\(see `pagination--observe'); the window is resized to the rows, as the
page's own window will be, redisplayed and read again.  The first
reading is returned when the second cannot be made, and the reason is
counted: `exact-failed', `exact-unreadable'.  `exact-end-moved' counts
second readings whose end differs from the first, `exact-differs' those
whose rows differ.  Before resizing, `rvt--mf-probe' collects other ways
of finding the end; each that equals the second reading is counted as
`diag-NAME-ok', each that does not as `diag-NAME-bad' (NAME is
`end', `nvm', `vm-n', `nvm-n' or `below'), and the lot is kept in
`rvt--mf-diag'."
  (if (>= h rvt--page-px)
      (list n end h h)
    (let ((probe (condition-case err
                     (rvt--mf-probe win from n rows)
                   (error (setq rvt--mf-last-error err) nil))))
      (rvt--mf-set-lines win h)
      (set-window-start win from nil)
      (set-window-point win from)
      (redisplay)
      (unless (= (window-body-height win t) h)
        (redisplay))
      (cond
       ((or (/= (window-start win) from)
            (/= (window-body-height win t) h))
        (rvt--mf-count 'exact-failed)
        (list n end h h))
       (t
        (let ((rows2 (face-extra--observe-read-window win)))
          (if (or (null rows2) (<= (face-extra-rows-end rows2) from))
              (progn (rvt--mf-count 'exact-unreadable)
                     (list n end h h))
            (let ((n2 (face-extra-rows-count rows2))
                  (end2 (face-extra-rows-end rows2))
                  (h2 (face-extra-rows-height rows2)))
              (unless (= end2 end) (rvt--mf-count 'exact-end-moved))
              (unless (and (= n2 n) (= h2 h)) (rvt--mf-count 'exact-differs))
              (when probe
                (dolist (k '(end nvm vm-n nvm-n below))
                  (let ((v (plist-get probe (intern (format ":%s" k)))))
                    (rvt--mf-count
                     (intern (format "diag-%s-%s" k
                                     (if (eql v end2) "ok" "bad"))))))
                (push (append (list :end2 end2 :n2 n2 :h h :h2 h2) probe)
                      rvt--mf-diag)
                (when (> (length rvt--mf-diag) 20)
                  (setq rvt--mf-diag (cl-subseq rvt--mf-diag 0 20))))
              (list n2 end2 h2 h2)))))))))

(defun rvt--mf-fit (from)
  "Fit the page starting at FROM in the measuring frame, or return nil.
Counts the outcome in `rvt--mf-stats'; nil means use the narrowed fitter."
  (let* ((t0 (float-time))
         (r (condition-case err
                (rvt--mf-fit-1 from)
              (error (setq rvt--mf-last-error err) 'error))))
    (cond
     ((consp r)
      (cl-incf rvt--mf-secs (- (float-time) t0))
      (rvt--mf-count 'fit)
      r)
     (t (when r (rvt--mf-count r)) nil))))

(defvar-local rvt--chars-tick nil
  "`buffer-chars-modified-tick' when `rvt--after-change' last saw a text change.")
(defvar rvt--prop-changes 0
  "Changes `rvt--after-change' ignored because only text properties changed.")

(defvar rvt--advancing nil
  "Non-nil while a background fit is under way (its redisplay runs timers).
`rvt--work' does nothing then, or it would fit the same page twice.")

(defvar rvt-trace)
(defvar rvt--snap-a)

(defcustom rvt-verify-delay nil
  "Idle seconds after the first complete pagination before it is redone once.
nil (the default) never redoes it.  It was a repair for a first pagination
whose page starts were inside rows (14 of 93 pages unreadable): the cause
was the placeholder being matched to an invisible page window (741 px
instead of 757), fixed in `rvt--reference-window'.  The first table now
has the same page starts as a later `rvt-refresh' (measured at pages 10,
20 ... 90).  Set a number to get the repair back; the redo is
`rvt-refresh', which blocks for as long as the whole document takes."
  :type '(choice (const :tag "Never" nil) number) :group 'rvt)

(defvar rvt--verify-pending nil
  "Non-nil until the first complete pagination is redone (`rvt-verify-delay').")
(defvar rvt--verify-timer nil
  "Idle timer that runs `rvt--verify'.")

(defun rvt--arm-verify ()
  "After the first complete pagination, schedule the one redo."
  (when (and rvt--verify-pending (not (timerp rvt--verify-timer)))
    (setq rvt--verify-pending nil)
    (when rvt-trace
      (setq rvt--snap-a (rvt--stamp-snapshot))
      (rvt--tr "first pagination complete: stamps saved" t))
    (when rvt-verify-delay
      (setq rvt--verify-timer
            (run-with-idle-timer rvt-verify-delay nil #'rvt--verify)))))

(defun rvt-stamps-compare ()
  "Compare the justification stamps now with those of the first pagination.
Needs `rvt-trace' on when `rvt-mode' was turned on (it saves the first
snapshot).  Shows the result in a buffer."
  (interactive)
  (unless rvt--snap-a (user-error "No snapshot: set `rvt-trace' before turning rvt-mode on"))
  (let ((r (rvt--stamp-compare rvt--snap-a (rvt--stamp-snapshot))))
    (with-current-buffer (get-buffer-create "*rvt-stamps*")
      (erase-buffer)
      (insert (mapconcat #'identity r "\n") "\n")
      (goto-char (point-min)))
    (pop-to-buffer "*rvt-stamps*")))

(defun rvt--verify ()
  "Idle-timer function: repaginate the whole document once, settled."
  (setq rvt--verify-timer nil)
  (when (and rvt--doc (buffer-live-p rvt--doc) (frame-live-p rvt--viewer)
             (not (input-pending-p)))
    (when (and rvt-trace rvt--snap-a)
      ;; What the first pagination saw, against what the stamps are now
      ;; (after the idle flushes), before the repagination.
      (let ((r (rvt--stamp-compare rvt--snap-a (rvt--stamp-snapshot))))
        (rvt--tr (format "stamps before the redo, vs first pagination: %s"
                         (mapconcat #'identity r "\n"))))
      )
    (rvt-refresh)
    (rvt--tr "redo done" t)))

(defun rvt--advance (&optional _idle)
  "Fit the page that starts at the frontier and move the frontier on.
Finishes the pagination when the page reaches the end of the document or
rejoins the old pagination (see `pagination-record-fit').
The page is fitted in the measuring frame (`rvt-measure-frame'), by the
display itself, whether this is the background work or a blocking call
\(the first pages at start, a jump to a page).  The narrowed layout
\(`rvt--fit-page') is the fall-back when the frame cannot answer; its
pages were measured to end mid-row about a third of the time, so each
use is counted (`rvt--mf-stats', outcomes other than `fit').  The
argument is ignored."
  (let* ((win (frame-root-window (aref (car rvt--pool) 0)))
         (valid (pagination-valid rvt--table))
         (from (pagination-start rvt--table (1- valid)))
         (rvt--advancing (or rvt-measure-frame rvt--advancing))
         (r (or (and rvt-measure-frame (rvt--mf-fit from))
                (with-current-buffer rvt--doc
                  (save-excursion
                    (save-restriction
                      (widen)
                      (rvt--fit-page win from rvt--page-px)))))))
    ;; A redisplay lets timers run (measured: the observer's, which can
    ;; correct the table).  A fit made for a frontier that has moved
    ;; meanwhile is dropped; the next background tick fits the new one.
    (if (and (= valid (pagination-valid rvt--table))
             (= from (pagination-start rvt--table (1- valid))))
        (progn
          (pagination-record-fit rvt--table (nth 0 r) (nth 1 r) (nth 2 r)
                                 (nth 3 r))
          (when (pagination-complete-p rvt--table)
            (setq rvt--full-pass nil
                  rvt--edit-target 0)
            (rvt--arm-verify)))
      (rvt--mf-count 'stale))
    (when (and rvt-trace
               (or (< (pagination-valid rvt--table) 4)
                   (zerop (mod (pagination-valid rvt--table) 10))
                   (pagination-complete-p rvt--table)))
      (rvt--tr (format "fit: page start %d, %d pages valid%s" from
                       (pagination-valid rvt--table)
                       (if (pagination-complete-p rvt--table) ", complete" ""))
               t))))

(defun rvt--paginate-initial ()
  "Start the pagination over: fit `rvt-initial-pages' pages, estimate the rest."
  (rvt--prepare-geometry)
  (rvt--reset-pagination)
  (let ((i 0))
    (while (and (not (pagination-complete-p rvt--table)) (< i (max 1 rvt-initial-pages)))
      (rvt--advance)
      (cl-incf i))))

(defun rvt--paginate-estimated ()
  "Start the pagination over for a lazy table: estimate every page, fit none.
The starts come from the heights of the rows (`pagination-heights'), laid
out in the measuring frame's window once, without limit of time (about
60 ms a page, measured, against about 0.75 s for rendering a page).  The
pages are rendered, and corrected, only when they are shown."
  (rvt--prepare-geometry)
  (rvt--reset-pagination)
  (let ((rvt--heights-budget 600.0))
    (pagination-extend-estimates rvt--table))
  (setq rvt--lazy-sig-gen (buffer-local-value 'pagination-heights--sig-gen rvt--doc)))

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
  "Number of exact page starts that should exist now, or nil if complete.
Always nil for a lazy table: nothing is fitted ahead."
  (unless (or (pagination-complete-p rvt--table) (rvt--lazy-p))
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
        ;; `rvt--place' sets a window start only when the table's start of
        ;; its page differs from the one recorded in the slot, so a page
        ;; whose start moved is re-placed without forcing.  Forcing every
        ;; slot (this used to clear the recorded starts) made each
        ;; background fit lay out all the visible pages again and ask for
        ;; an observation of them.
        (rvt--update win)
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

(defvar rvt--starts-set 0
  "Number of window starts `rvt--place' has set.
Each makes that page window lay its text out again.")

(defvar rvt--lazy-sig-gen nil
  "Generation of the row height model when the table was last estimated whole.")

(defvar rvt--lazy-timer nil "Idle timer for `rvt--lazy-reestimate', or nil.")
(defvar rvt--lazy-dirty nil
  "Earliest page whose following estimates an edit made stale, or nil.")

(defun rvt--lazy-reestimate ()
  "Estimate a lazy table all again if the row height model has learned.
A page that is shown is corrected where it ends, but a page that was
never shown keeps the start the old model gave it, and an error there
carries on through every page after it.  When what was seen changed the
model (`pagination-heights--sig-gen'), the table is estimated again from
its frontier, with the better model; pages in view whose start moves are
placed and read again by the usual cascade.  Run from an idle timer
\(`rvt--lazy-schedule'), so not in the middle of an observation."
  (setq rvt--lazy-timer nil)
  (when (and (buffer-live-p rvt--doc) (rvt--lazy-p)
             (with-current-buffer rvt--doc
               (not (eql rvt--lazy-sig-gen pagination-heights--sig-gen))))
    (with-current-buffer rvt--doc
      (setq rvt--lazy-sig-gen pagination-heights--sig-gen)
      (let* ((rvt--heights-budget (max 3.0 rvt-lazy-estimate-seconds))
             (old-n (pagination-count rvt--table)) (old-k (rvt--k))
             ;; The last page that has been displayed and read: its end is
             ;; the start of the next page, as seen, and must not be
             ;; replaced by an estimate (that undid every correction made
             ;; so far, and the pages in view were corrected again, one
             ;; after another, each time the model changed).  Estimate
             ;; from that start on.  None read yet: from the frontier.
             (seen (cl-loop for i from (1- (pagination-count rvt--table)) downto 0
                            when (pagination-height rvt--table i) return i))
             (from (and seen (min (1+ seen) (1- (pagination-count rvt--table))))))
        (pagination-extend-estimates rvt--table from)
        (rvt--note "model changed: table estimated again from page %s, %d -> %d pages"
                   (or from "the frontier") old-n (pagination-count rvt--table))
        (rvt--sync-pages old-n old-k)))))

(defun rvt--lazy-refresh ()
  "Estimate the starts after the page an edit touched again (lazy table).
Uses the row heights, of which only the edited lines are computed anew."
  (let ((dirty rvt--lazy-dirty))
    (setq rvt--lazy-dirty nil)
    (when (and dirty (buffer-live-p rvt--doc) (rvt--lazy-p))
      (let ((idx (min (max dirty (1- (pagination-valid rvt--table)))
                      (1- (pagination-count rvt--table))))
            (old-n (pagination-count rvt--table)) (old-k (rvt--k))
            (rvt--heights-budget (max 3.0 rvt-lazy-estimate-seconds)))
        (with-current-buffer rvt--doc
          (pagination-extend-estimates rvt--table idx))
        (rvt--note "edit: starts after page %d estimated again, %d -> %d pages"
                   idx old-n (pagination-count rvt--table))
        (rvt--sync-pages old-n old-k)
        ;; The pages in view were first read right after the edit, before
        ;; its stamps settled (measured: a page end 47 characters off);
        ;; read them again now that Emacs has been idle.
        (face-extra-observe-request 'pagination rvt--doc)))))

(defvar rvt--lazy-verify-timer nil "Idle timer for `rvt--lazy-verify', or nil.")
(defvar rvt--lazy-verifies nil
  "(COUNT . TIME): verifications asked for since TIME, see `rvt--lazy-verify-later'.")

(defun rvt--lazy-verify ()
  "Idle-timer function: read the pages in view again."
  (setq rvt--lazy-verify-timer nil)
  (when (and (buffer-live-p rvt--doc) (rvt--lazy-p))
    (face-extra-observe-request 'pagination rvt--doc)))

(defun rvt--lazy-verify-later ()
  "After a correction, read the pages in view once more when Emacs is idle.
A page read just after it changed can show a transient state (measured
after an edit: its last row 47 characters short of what it showed a
moment later), and the correction made from it would leave the page
showing a row that the next page starts with too.  At most 3 readings
in 5 seconds, so that a window that never settles cannot loop."
  (let ((now (float-time)))
    (when (or (null rvt--lazy-verifies) (> (- now (cdr rvt--lazy-verifies)) 5.0))
      (setq rvt--lazy-verifies (cons 0 now)))
    (when (and (< (car rvt--lazy-verifies) 3) (not (timerp rvt--lazy-verify-timer)))
      (cl-incf (car rvt--lazy-verifies))
      (setq rvt--lazy-verify-timer
            (run-with-idle-timer 0.4 nil #'rvt--lazy-verify)))))

(defun rvt--lazy-schedule ()
  "Ask for `rvt--lazy-reestimate' when idle, if the model changed."
  (when (and (rvt--lazy-p) (not (timerp rvt--lazy-timer))
             (not (eql rvt--lazy-sig-gen
                       (buffer-local-value 'pagination-heights--sig-gen rvt--doc))))
    (setq rvt--lazy-timer (run-with-idle-timer 0 nil #'rvt--lazy-reestimate))))

(defvar rvt--clear-log nil
  "TEMPORARY: the last 40 clears of the learned heights, newest first.")

(defvar rvt--first-seen (make-hash-table :test #'eql)
  "Page start -> (PREDICTED . ACTUAL) end of its first observation.
PREDICTED is the next start the table had before the page was read (nil if
there was none), ACTUAL where the page really ended.")

(defun rvt--note-prediction (table page _lines end &rest _)
  "Record what TABLE predicted for PAGE's end against END (before the fit).
Before-advice on `pagination-observe-fit', which runs for every page
read, the frontier page (about to be fitted) included."
  (when (and (integerp end) (< page (pagination-count table)))
    (let ((s (pagination-start table page)))
      (unless (gethash s rvt--first-seen)
        (puthash s (cons (and (< (1+ page) (pagination-count table))
                              (pagination-start table (1+ page)))
                         end)
                 rvt--first-seen)))))

(defun rvt-accuracy (&optional reset)
  "Say how well the page ends and row heights were predicted.
Pages: of the pages observed so far (each counted once, at its first
observation), how many ended where the table said; a page counts as a
miss when it ended elsewhere, whatever made it (a wrong row height, or a
start that was itself an estimate).  Rows: how many rows the height
model got right when it learned from the rows read.  With prefix arg
RESET, zero both counts."
  (interactive "P")
  (if reset
      (progn (clrhash rvt--first-seen)
             (when (buffer-live-p rvt--doc)
               (with-current-buffer rvt--doc
                 (setq pagination-heights--stats nil)))
             (message "rvt accuracy: counts reset"))
    (let ((msg (rvt-accuracy-string)))
      (rvt--note "accuracy: %s" msg)
      (message "rvt accuracy: %s" msg)
      msg)))

(defun rvt-accuracy-misses ()
  "Show the pages whose first read ended elsewhere than predicted."
  (interactive)
  (let ((txt (rvt--accuracy-misses-text)))
    (rvt--note "prediction misses:\n%s" txt)
    (message "%s" txt)))

(defun rvt--accuracy-misses-text ()
  "Return the text of `rvt-accuracy-misses'."
  (let (l)
    (maphash (lambda (s r)
               (unless (eql (car r) (cdr r))
                 (let ((ex (lambda (p)
                             (if (and p (buffer-live-p rvt--doc))
                                 (with-current-buffer rvt--doc
                                   (save-restriction
                                     (widen)
                                     (let ((p (min (max p (point-min)) (point-max))))
                                       (format "%S" (buffer-substring-no-properties
                                                     (max (point-min) (- p 25))
                                                     (min (point-max) (+ p 25)))))))
                               "-"))))
                   (push (format "page start %d: predicted end %S, ended %d (%s chars)\n    predicted at: %s\n    ended at:     %s"
                                 s (car r) (cdr r)
                                 (if (car r) (- (cdr r) (car r)) "?")
                                 (funcall ex (car r)) (funcall ex (cdr r)))
                         l))))
             rvt--first-seen)
    (format "%d misses\n%s" (length l)
            (mapconcat #'identity (sort l #'string<) "\n"))))

(defun rvt-accuracy-string ()
  "The text of `rvt-accuracy'."
  (let ((hit 0) (miss 0))
    (maphash (lambda (_s r) (if (eql (car r) (cdr r)) (cl-incf hit) (cl-incf miss)))
             rvt--first-seen)
    (let* ((rows (if (buffer-live-p rvt--doc)
                     (with-current-buffer rvt--doc
                       (pagination-heights-stat :rows-learned))
                   0))
           (off (if (buffer-live-p rvt--doc)
                    (with-current-buffer rvt--doc
                      (pagination-heights-stat :rows-off))
                  0)))
      (format "pages %d/%d ended as predicted (%.1f%%), %d corrected; rows %d/%d exact (%.1f%%), %d off"
              hit (+ hit miss)
              (if (> (+ hit miss) 0) (* 100.0 (/ hit (float (+ hit miss)))) 0.0)
              miss (- rows off) rows
              (if (> rows 0) (* 100.0 (/ (- rows off) (float rows))) 0.0)
              off))))

;;;; A complete accuracy run, from scratch

(defcustom rvt-run-directory "/tmp"
  "Directory where `rvt-accuracy-run' writes its report."
  :type 'directory
  :group 'rvt)

(defun rvt--reset-learning ()
  "Forget everything the height model learned, in the current buffer.
Starting the viewer again does not do this: the learned signatures and
the font cache survive `rvt-mode' off and on."
  (pagination-heights-disable)          ; also removes the stored units
  (setq pagination-heights--face-cache nil
        pagination-heights--sigs nil
        pagination-heights--learned nil
        pagination-heights--stats nil))

(defun rvt--explain-fi (face win)
  "(HEIGHT ASCENT DESCENT) of the primary font of FACE in WIN, or nil."
  (let* ((f (ignore-errors (font-at 0 win (propertize "a" 'face face))))
         (fi (and f (font-info f))))
    (and (vectorp fi) (list (aref fi 3) (aref fi 8) (aref fi 9)))))

(defun rvt--explain-row-text (s e &optional win)
  "Break down the height the estimator gives the row S..E of the document.
Consecutive runs that count the same are merged.  Lists each run with the
ascent and descent `pagination-heights--features' counts for it, any real
font that differs from its face's primary font, the overlay strings, and
the signature with its estimate.  Read-only."
  (with-current-buffer rvt--doc
    (save-restriction
      (widen)
      (let* ((win (or win (get-buffer-window rvt--doc t)
                      (error "No window shows the document")))
             (out nil) (runs nil) (p s) (ma 0) (md 0))
        (cl-flet ((say (fmt &rest a) (push (apply #'format fmt a) out)))
          (say "row %d..%d: %S" s e
               (buffer-substring-no-properties s (min e (+ s 60))))
          (let ((p0 s))
            (while (and (< p0 e) (invisible-p p0))
              (setq p0 (next-single-char-property-change p0 'invisible nil e)))
            (when (>= p0 e) (setq p0 s))
            (say "first visible %d: line-prefix px %S, wrap-prefix px %S; line-height %S, line-spacing %S (buffer %S); at line start %S, blank %S"
                 p0
                 (pagination-heights--prefix-px (get-char-property p0 'line-prefix))
                 (pagination-heights--prefix-px (get-char-property p0 'wrap-prefix))
                 (get-char-property p0 'line-height)
                 (get-char-property p0 'line-spacing) line-spacing
                 (or (= s (point-min)) (eq (char-before s) ?\n))
                 (and (< p0 (point-max)) (eq (char-after p0) ?\n)))
            ;; The row as the display engine lays it out now, against the
            ;; row the learner was given (a stored record or a layout).
            (let* ((rs (ignore-errors
                         (save-excursion (goto-char s) (vertical-motion 0 win) (point))))
                   (re (ignore-errors
                         (save-excursion (goto-char (or rs s)) (vertical-motion 1 win) (point)))))
              (say "layout now: row %S..%S%s" rs re
                   (if (and (eql rs s) (eql re e)) " (same)" "  <== DIFFERS from the given row")))
            ;; Everything that sits on the first visible character, raw
            ;; (a prefix with no :height prints as 0 px above).
            (let ((print-length 20) (print-level 6))
              (say "raw text properties at %d: %s" p0
                   (truncate-string-to-width
                    (format "%S" (text-properties-at p0)) 600 nil nil "…"))
              (when (> p0 (point-min))
                (say "raw text properties at %d: %s" (1- p0)
                     (truncate-string-to-width
                      (format "%S" (text-properties-at (1- p0))) 400 nil nil "…")))
              (dolist (o (overlays-at p0 t))
                (say "overlay %d-%d at first visible: %s" (overlay-start o)
                     (overlay-end o)
                     (truncate-string-to-width
                      (format "%S" (overlay-properties o)) 300 nil nil "…")))))
          (while (< p e)
            (let* ((next (max (1+ p)
                              (min e
                                   (next-single-char-property-change p 'face nil e)
                                   (next-single-char-property-change p 'display nil e)
                                   (next-single-char-property-change p 'invisible nil e))))
                   (disp (get-char-property p 'display))
                   (face (get-char-property p 'face))
                   (inv (invisible-p p))
                   (a 0) (d 0) (note "") (fonts nil))
              (cond
               (inv (setq note "invisible"))
               ((and disp (not (pagination-heights--plain-space-p disp)))
                (cond
                 ((stringp disp)
                  (let ((ad (pagination-heights--string-ad disp win face)))
                    (setq a (car ad) d (cdr ad)
                          note (format "display string %S" disp))))
                 ((and (consp disp) (eq (car disp) 'raise) (numberp (cadr disp)))
                  (let* ((ad (pagination-heights--ad face win))
                         (r (truncate (* (cadr disp) (+ (car ad) (cdr ad))))))
                    (setq a (+ (car ad) (max r 0)) d (+ (cdr ad) (max (- r) 0))
                          note (format "raise %S (shift %d)" (cadr disp) r))))
                 (t (let ((ad (pagination-heights--ad face win)))
                      (setq a (car ad) d (cdr ad)
                            note (format "display %S" disp))))))
               (t (let ((ad (pagination-heights--ad face win)))
                    (setq a (car ad) d (cdr ad)
                          note (if disp "width stamp" "")))))
              (unless inv
                (setq ma (max ma a) md (max md d))
                ;; fonts Emacs really uses that differ from the face's own
                (let ((prim (rvt--explain-fi face win)) (q p))
                  (while (< q (min next (+ p 300)))
                    (let* ((f (ignore-errors (font-at q win)))
                           (fi (and f (font-info f)))
                           (had (and (vectorp fi)
                                     (list (aref fi 3) (aref fi 8) (aref fi 9)))))
                      (when (and had (not (equal had prim)))
                        (cl-pushnew (format "real font H/A/D %S at %c" had (char-after q))
                                    fonts :test #'equal)))
                    (setq q (1+ q)))))
              (let ((prev (car runs))
                    (key (list face a d note fonts)))
                (if (and prev (equal (nthcdr 2 prev) key))
                    (setcar (cdr prev) next)
                  (push (cons p (cons next key)) runs)))
              (setq p next)))
          (dolist (r (reverse runs))
            (pcase-let ((`(,b ,en ,face ,a ,d ,note ,fonts) r))
              (say "  %d-%d %-16S face=%S fi(H A D)=%S  a=%d d=%d %s%s"
                   b en (buffer-substring-no-properties b (min en (+ b 14)))
                   face (rvt--explain-fi face win) a d note
                   (if fonts (format "  [%s]" (mapconcat #'identity fonts "; ")) ""))))
          (dolist (o (overlays-in s (max e (1+ s))))
            (dolist (x (list (cons 'before (overlay-get o 'before-string))
                             (cons 'after (overlay-get o 'after-string))))
              (when (stringp (cdr x))
                (let ((ad (pagination-heights--string-ad
                           (cdr x) win (get-char-property s 'face))))
                  (setq ma (max ma (car ad)) md (max md (cdr ad)))
                  (say "  overlay %d-%d %s-string %S  a=%d d=%d"
                       (overlay-start o) (overlay-end o) (car x) (cdr x)
                       (car ad) (cdr ad))))))
          (let ((sig (pagination-heights--features win s e)))
            (say "  => max ascent %d + max descent %d = %d; signature %S, estimate %d, learned %S"
                 ma md (+ ma md) sig (pagination-heights--sig-h sig)
                 (gethash sig pagination-heights--sigs))))
        (mapconcat #'identity (nreverse out) "\n")))))

(defun rvt-explain-row (&optional pos)
  "Explain the height of the display row holding POS (default point)."
  (interactive)
  (with-current-buffer rvt--doc
    (let* ((win (or (get-buffer-window rvt--doc t) (error "No window shows the document")))
           (pos (or pos (point)))
           (s (save-excursion (goto-char pos) (vertical-motion 0 win) (point)))
           (e (save-excursion (goto-char s) (vertical-motion 1 win) (point)))
           (txt (rvt--explain-row-text s e win)))
      (with-current-buffer (get-buffer-create "*row-explain*")
        (erase-buffer) (insert txt "\n") (goto-char (point-min))
        (display-buffer (current-buffer))))))

(defun rvt--run-explained (&optional n)
  "Explain one row of each of the N (default 3) signatures with most misses.
Takes the logged mis-estimated rows, groups them by signature, and for each
of the biggest groups explains the row with the largest error."
  (with-current-buffer rvt--doc
    (let ((by (make-hash-table :test #'equal)) groups out)
      (dolist (e pagination-heights-log)
        (when (and (eq (plist-get e :kind) 'row) (plist-get e :sig))
          (push e (gethash (plist-get e :sig) by))))
      (maphash (lambda (sig es) (push (cons sig es) groups)) by)
      (setq groups (sort groups (lambda (a b) (> (length (cdr a)) (length (cdr b))))))
      (dolist (g (cl-subseq groups 0 (min (or n 3) (length groups))))
        (let ((w (car (sort (copy-sequence (cdr g))
                            (lambda (a b) (> (abs (plist-get a :diff))
                                             (abs (plist-get b :diff))))))))
          (push (format "--- signature %S: %d misses; worst: estimated %d, measured %d (page %S, bottom %S, point %S)\nat the miss:\n%s\nnow:\n%s"
                        (car g) (length (cdr g))
                        (plist-get w :est) (plist-get w :measured)
                        (plist-get w :page) (plist-get w :bottom)
                        (plist-get w :point)
                        (or (plist-get w :explain) "(not recorded)")
                        (condition-case err
                            (rvt--explain-row-text (plist-get w :start)
                                                   (plist-get w :end))
                          (error (format "(explain failed: %S)" err))))
                out)))
      (if out (mapconcat #'identity (nreverse out) "\n\n") "(no mis-estimated rows logged)"))))

(defun rvt--explain-miss (win s e _sig _est _measured)
  "`pagination-heights-miss-function': explain the row S..E as it is measured."
  (rvt--explain-row-text s e win))

(defvar rvt--align-log nil
  "Results of `rvt--page-check', newest first (strings).")

(defun rvt--page-check (win rows page starts ends)
  "`pagination-heights-page-check-function': are the rows the window's rows?
For each row I of ROWS (bottoms from the window), take the position the
window shows at the middle of that row and check that it lies in the row
the estimator gave (STARTS[I]..ENDS[I]); report the first row where it does
not, and the rows whose end differs from a fresh `vertical-motion' (a stale
stored end).  A row paired with the wrong window row has the height of
its neighbour."
  (let* ((bottoms (face-extra-rows-bottoms rows))
         (n (length bottoms))
         (top (+ (window-tab-line-height win) (window-header-line-height win)))
         (first-bad nil) (bad 0) (stale nil))
    (dotimes (i n)
      (let ((s (aref starts i)) (e (aref ends i)))
        (when (and s e)
          (let* ((y (+ top (/ (+ (if (> i 0) (aref bottoms (1- i)) 0)
                                 (aref bottoms i))
                              2)))
                 (posn (posn-at-x-y 0 y win))
                 (p (and posn (posn-point posn)))
                 (fresh (save-excursion (goto-char s) (vertical-motion 1 win)
                                        (point))))
            (unless (and (integerp p) (>= p s) (<= p e))
              (cl-incf bad)
              (unless first-bad (setq first-bad (list i s e p))))
            ;; `e' is a fresh layout now (the learner ignores records), so
            ;; compare the stored record with it.
            (when-let* ((rec (face-extra--intact-line-end s))
                        ((/= rec fresh)))
              (setq e rec)
              (push (list i s e fresh
                          (format "text between the two ends %S; justify stamps in the row %d, in the part past the fresh end %d; stored length %S, justified mark %S, overlays with a before-string in the row %d; invisible at fresh end %S"
                                  (buffer-substring-no-properties
                                   (min fresh e) (min (max fresh e) (+ (min fresh e) 40)))
                                  (cl-loop for p from s below e
                                           count (get-text-property p 'text-align--justify-space))
                                  (cl-loop for p from (min fresh e) below (max fresh e)
                                           count (get-text-property p 'text-align--justify-space))
                                  (get-text-property s 'text-align--line-length)
                                  (get-text-property s 'text-align--line-justified)
                                  (cl-count-if (lambda (o) (stringp (overlay-get o 'before-string)))
                                               (overlays-in s e))
                                  (and (invisible-p (min fresh e)) t)))
                    stale))))))
    (push (format "page %S: %d rows, window start %S, this window %d px (text width %S), windows on the buffer %S, selected %S; %d rows where the window shows another position%s; %d rows whose end differs from a fresh layout%s"
                  page n (face-extra-rows-start rows)
                  (window-body-width win t) (face-extra-window-text-width win)
                  (mapcar (lambda (w) (list (window-body-width w t)
                                            (frame-parameter (window-frame w) 'name)))
                          (get-buffer-window-list (current-buffer) nil t))
                  (window-body-width (selected-window) t)
                  bad
                  (if first-bad
                      (format " (first: row %d %d..%d, window shows %S)"
                              (nth 0 first-bad) (nth 1 first-bad)
                              (nth 2 first-bad) (nth 3 first-bad))
                    "")
                  (length stale)
                  (mapconcat
                   (lambda (r)
                     (format "\n    row %d %d..%d, fresh end %d; %s"
                             (nth 0 r) (nth 1 r) (nth 2 r) (nth 3 r) (nth 4 r)))
                   (cl-subseq (reverse stale) 0 (min 3 (length stale))) ""))
          rvt--align-log)
    (when (> (length rvt--align-log) 40)
      (setq rvt--align-log (cl-subseq rvt--align-log 0 40)))))

(defun rvt--run-footnote-tails ()
  "Explain, as recorded at the miss, rows that start a run of 3+ missed rows.
Looks for consecutive logged rows (by start position) so a pattern such as
\"last row of a footnote, next footnote, blank row\" is shown whole.  At
most 4 runs, the first ones in the document."
  (with-current-buffer rvt--doc
    (let* ((rows (sort (cl-remove-if-not
                        (lambda (e) (and (eq (plist-get e :kind) 'row)
                                         (plist-get e :explain)))
                        (copy-sequence pagination-heights-log))
                       (lambda (a b) (< (plist-get a :start) (plist-get b :start)))))
           (runs nil) (cur nil))
      (dolist (r rows)
        (if (and cur (<= (- (plist-get r :start) (plist-get (car cur) :end)) 1))
            (push r cur)
          (when (>= (length cur) 3) (push (nreverse cur) runs))
          (setq cur (list r))))
      (when (>= (length cur) 3) (push (nreverse cur) runs))
      (setq runs (cl-subseq (nreverse runs) 0 (min 4 (length runs))))
      (if (null runs) "(no run of 3 consecutive missed rows)"
        (mapconcat
         (lambda (run)
           (mapconcat
            (lambda (e)
              (format "--- row %d..%d est %d measured %d bottom %S point %S\n%s"
                      (plist-get e :start) (plist-get e :end)
                      (plist-get e :est) (plist-get e :measured)
                      (plist-get e :bottom) (plist-get e :point)
                      (plist-get e :explain)))
            run "\n"))
         runs "\n\n=====\n")))))

(defun rvt--run-section (title thunk)
  "Return \"== TITLE ==\" and the string THUNK returns (or its error)."
  (format "\n== %s ==\n%s\n" title
          (condition-case err (funcall thunk)
            (error (format "(failed: %S)" err)))))

(defun rvt--run-text (screens secs)
  "Return the whole report text of a finished run."
  (let ((doc rvt--doc))
    (concat
     (format "rvt-accuracy-run  %s\nbuffer %s (%s)\ntour: %d screens in %.0f s\n"
             (format-time-string "%Y-%m-%d %H:%M:%S")
             (buffer-name doc) (buffer-file-name doc) screens secs)
     (rvt--run-section "accuracy" #'rvt-accuracy-string)
     (rvt--run-section "page misses" #'rvt--accuracy-misses-text)
     (rvt--run-section "pagination-heights-report"
                       (lambda () (with-current-buffer doc
                                    (pagination-heights-report))))
     (rvt--run-section "explained rows (the 3 signatures with most misses)"
                       #'rvt--run-explained)
     (rvt--run-section "row alignment of the pages that had a miss (layout rows vs window rows)"
                       (lambda () (mapconcat #'identity (reverse rvt--align-log) "\n")))
     (rvt--run-section "runs of consecutive missed rows, explained at the miss"
                       #'rvt--run-footnote-tails)
     (rvt--run-section
      "learned signatures: (SIG (MODE (HEIGHT . COUNT) ...))"
      (lambda ()
        (with-current-buffer doc
          (let (r)
            (when pagination-heights--sigs
              (maphash (lambda (k v) (push (list k v) r))
                       pagination-heights--sigs))
            (pp-to-string (sort r (lambda (a b)
                                    (string< (format "%S" (car a))
                                             (format "%S" (car b))))))))))
     (rvt--run-section "learned-height clears, newest first"
                       (lambda ()
                         (mapconcat #'cdr rvt--clear-log "\n")))
     (rvt--run-section
      "rvt-report"
      (lambda ()
        (let ((display-buffer-overriding-action
               '(display-buffer-no-window (allow-no-window . t))))
          (rvt-report))
        (with-current-buffer "*rvt-report*" (buffer-string))))
     (rvt--run-section "pagination-heights-log, newest first"
                       (lambda () (pp-to-string pagination-heights-log))))))

(defun rvt--run-finish (screens t0 file)
  "Write the report of a finished run to FILE."
  (let ((txt (rvt--run-text screens (- (float-time) t0))))
    (write-region txt nil file)
    (message "rvt-accuracy-run: %s -- %s" (rvt-accuracy-string) file)))

(defun rvt--run-tour (secs t0 file)
  "Idle-timer function of `rvt-accuracy-run': tour, then write the report."
  (when (buffer-live-p rvt--doc)
    (rvt-tour secs
              (lambda (n)
                (run-with-idle-timer 2 nil #'rvt--run-finish n t0 file)))))

(defun rvt-accuracy-run (&optional secs)
  "Measure the estimators from scratch and write a report.
In the current Org buffer: stop the viewer if it runs, forget what the
height model learned, turn the debug log on and empty it, go to the top,
start `rvt-mode', reset the counts, then (after a short idle) run
`rvt-tour' with SECS (default 0.4) of idle between screens.  When the
tour ends the report goes to a new file in `rvt-run-directory': the
accuracy line, missed pages, `pagination-heights-report', the learned
signatures, the clears of the learned heights, `rvt-report' and the raw
log.  The viewer is left running."
  (interactive)
  (unless (derived-mode-p 'org-mode)
    (user-error "Run it in the Org buffer"))
  (let ((buf (current-buffer))
        (file (expand-file-name
               (format "rvt-run-%s.txt" (format-time-string "%Y%m%d-%H%M%S"))
               rvt-run-directory)))
    (rvt-tour-stop)
    (when (and rvt--doc (buffer-live-p rvt--doc)) (rvt-stop))
    (set-buffer buf)
    (rvt--reset-learning)
    (setq pagination-heights-debug t
          pagination-heights-miss-function #'rvt--explain-miss
          pagination-heights-page-check-function #'rvt--page-check
          rvt--align-log nil
          ;; also log the blank rows and the footnote text rows that were
          ;; right, to compare with the ones that were not
          pagination-heights-log-hit-p
          (lambda (sig) (or (nth 1 sig) (equal (list (nth 2 sig) (nth 3 sig)) '(12 3))))
          pagination-heights-log nil
          pagination-heights-log-max (max pagination-heights-log-max 6000)
          rvt--clear-log nil)
    (goto-char (point-min))
    (rvt-mode 1)
    (rvt-accuracy t)
    (message "rvt-accuracy-run: started, the tour begins when Emacs is idle; report: %s" file)
    (run-with-idle-timer 3 nil #'rvt--run-tour (or secs 0.4) (float-time) file)))

(defun rvt--on-observed (table page result)
  "Follow a page table change made by an observation (`pagination-observed-hook').
A fitted or corrected page moves later starts, so the page frames are
placed again; `rvt--place' sets only the windows whose start changed,
and each of those is read again after its redisplay, which carries a
correction on to the next displayed page."
  (let ((t0 (float-time)) (s0 rvt--starts-set))
    (when (and (eq result 'corrected) (rvt--lazy-p))
      (rvt--lazy-verify-later))
    (when (memq result '(fitted corrected))
      (when (>= (pagination-valid table) rvt--edit-target)
        (setq rvt--edit-target 0))
      (when (pagination-complete-p table)
        (setq rvt--full-pass nil))
      (rvt--resync))
    (rvt--note "observed page %d: %s, valid now %d, count %d, point on page %S  [resync %.0f ms, %d window starts set]"
               page result (pagination-valid table) (pagination-count table)
               (and (buffer-live-p rvt--doc)
                    (with-current-buffer rvt--doc
                      (pagination-page-at table (point))))
               (* 1000 (- (float-time) t0)) (- rvt--starts-set s0))))

(defun rvt--work ()
  "Fit one more page in the background if one is wanted, then reschedule.
Idle-timer function.  Does nothing while input is pending; the next
edit or scroll schedules it again."
  (setq rvt--timer nil)
  (when (and rvt--doc (buffer-live-p rvt--doc) (frame-live-p rvt--viewer)
             rvt--pool rvt--table)
    (cond
     (rvt--advancing (rvt--schedule 0.2))
     ((input-pending-p) (rvt--schedule 0.5))
     ((and (rvt--lazy-p) rvt--lazy-dirty)
      (condition-case err (rvt--lazy-refresh)
        (error (message "rvt: estimate after edit failed: %S" err))))
     ((rvt--more-work-p)
      (condition-case err
          (let ((old-n (pagination-count rvt--table)) (old-k (rvt--k)))
            (setq rvt--title (rvt--find-title))
            (rvt--advance t)
            (when (>= (pagination-valid rvt--table) rvt--edit-target) (setq rvt--edit-target 0))
            (rvt--sync-pages old-n old-k)
            ;; The anchored page's index moves as pages become exact: keep
            ;; the view on it while the cursor waits for the exact ones.
            (when (and (pagination-anchor rvt--table) rvt--need-pos)
              (with-current-buffer rvt--doc (rvt--follow t)))
            (rvt--heights-prime-now)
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
             (not (rvt--lazy-p))
             (not (timerp rvt--settle-timer))
             (not (rvt--more-work-p)))
    (setq rvt--settle-timer
          (run-with-idle-timer rvt-settle-delay nil #'rvt--settle))))

;;;; Placement

(defvar rvt--heals nil
  "Hash table (PAGE START WINDOW-START) -> time of the last heal, or nil.")

(defun rvt--rewind-bol (start)
  "Start of START's logical line if a window at START would be rewound, else nil.
That happens (read in `compute_window_start_on_continuation_line', and
measured) when the document's point lies in the same logical line as
START but before it: redisplay then starts the window at the row holding
point, a row or more above where it was put."
  (with-current-buffer rvt--doc
    (let ((pt (point)))
      (save-excursion
        (save-restriction
          (widen)
          (goto-char start)
          (let ((bol (line-beginning-position)))
            (and (< bol start) (>= pt bol) (< pt start) bol)))))))

(defun rvt--rewind-risk-p (start)
  "Non-nil if a window starting at START would be moved back by Emacs.
See `rvt--rewind-bol'."
  (and (rvt--rewind-bol start) t))

;; Redisplay cannot be stopped from rewinding such a window (it does it
;; whenever any window of the buffer is flagged for redisplay, and an
;; overlay move or a `force-window-update' flags them all, so that is
;; every point move).  So the rows it brings back are hidden instead: the
;; text from the start of the line up to the page's start is made
;; invisible in that window only (an overlay with a `window' property),
;; for as long as point is in that stretch.  The page's first visible row
;; is then the same whatever row the window starts at.

(defvar rvt--masks nil
  "Alist (WINDOW . OVERLAY): the overlays hiding rewound rows in page windows.")

(defvar rvt--tail-masks nil
  "Alist (WINDOW . OVERLAY): overlays hiding the footnote section in the last page.")

(defun rvt--mask-clear ()
  "Delete every mask overlay and the invisibility spec element they use."
  (dolist (m rvt--masks)
    (when (overlayp (cdr m)) (delete-overlay (cdr m))))
  (setq rvt--masks nil)
  (dolist (m rvt--tail-masks)
    (when (overlayp (cdr m)) (delete-overlay (cdr m))))
  (setq rvt--tail-masks nil)
  (when (buffer-live-p rvt--doc)
    (with-current-buffer rvt--doc
      (remove-from-invisibility-spec 'rvt-hidden))))

(defun rvt--tail-mask-sync ()
  "Hide the footnote section in the window showing the last page.
The section belongs to no page (`pagination-footnotes'); only the last
page's window would reach it."
  (let ((be (and (rvt--footnotes-on-p)
                 (with-current-buffer rvt--doc (pagination-footnotes-body-end))))
        (end (rvt--doc-end))
        (last (1- (pagination-count rvt--table))))
    (dolist (s rvt--pool)
      (let* ((f (aref s 0))
             (w (and (frame-live-p f) (frame-root-window f)))
             (cell (and w (assq w rvt--tail-masks))))
        (when w
          (if (and be (< be end) (eql (aref s 1) last))
              (let ((ov (cdr cell)))
                (if (overlayp ov)
                    (unless (and (eql (overlay-start ov) be) (eql (overlay-end ov) end))
                      (move-overlay ov be end rvt--doc))
                  (with-current-buffer rvt--doc
                    (unless (member 'rvt-hidden (and (listp buffer-invisibility-spec)
                                                     buffer-invisibility-spec))
                      (add-to-invisibility-spec 'rvt-hidden)))
                  (setq ov (make-overlay be end rvt--doc))
                  (overlay-put ov 'invisible 'rvt-hidden)
                  (overlay-put ov 'window w)
                  (overlay-put ov 'priority 10000)
                  (push (cons w ov) rvt--tail-masks)))
            (when cell
              (when (overlayp (cdr cell)) (delete-overlay (cdr cell)))
              (setq rvt--tail-masks (delq cell rvt--tail-masks)))))))
    (dolist (m (copy-sequence rvt--tail-masks))
      (unless (window-live-p (car m))
        (when (overlayp (cdr m)) (delete-overlay (cdr m)))
        (setq rvt--tail-masks (delq m rvt--tail-masks))))))

(defun rvt--mask-sync ()
  "Hide, in each page window at risk of a rewind, the rows before its page.
Called before every redisplay of the viewer, after the starts are set."
  (when (and rvt--table rvt--pool (buffer-live-p rvt--doc))
    (progn
      (dolist (s rvt--pool)
        (let ((p (aref s 1)) (st (aref s 2)) (f (aref s 0)))
          (when (and p st (frame-live-p f) (frame-visible-p f))
            (let* ((w (frame-root-window f))
                   (bol (rvt--rewind-bol st))
                   (cell (assq w rvt--masks)))
              (if (not bol)
                  (when cell
                    (when (overlayp (cdr cell)) (delete-overlay (cdr cell)))
                    (setq rvt--masks (delq cell rvt--masks))
                    (rvt--note "mask page %d: removed" p))
                (let ((ov (cdr cell)))
                  (if (overlayp ov)
                      (unless (and (eql (overlay-start ov) bol) (eql (overlay-end ov) st))
                        (move-overlay ov bol st rvt--doc))
                    (with-current-buffer rvt--doc
                      (add-to-invisibility-spec 'rvt-hidden))
                    (setq ov (make-overlay bol st rvt--doc))
                    (overlay-put ov 'invisible 'rvt-hidden)
                    (overlay-put ov 'window w)
                    (overlay-put ov 'priority 10000)
                    (push (cons w ov) rvt--masks)
                    (rvt--note "mask page %d: [%d,%d) hidden in its window" p bol st))))))))
      ;; Masks of windows that are no longer in the pool.
      (dolist (m (copy-sequence rvt--masks))
        (unless (window-live-p (car m))
          (when (overlayp (cdr m)) (delete-overlay (cdr m)))
          (setq rvt--masks (delq m rvt--masks))))
      (rvt--tail-mask-sync))))

(defun rvt--heal-start-p (win page start)
  "Non-nil if WIN, showing PAGE, should have its start set to START again.
Its start was set to START, but redisplay moved it (the rewind of
`rvt--rewind-risk-p'), and nothing puts it back: the recorded start still
equals the table's.  A window that starts a row too high pushes the
page's last row out of the sheet, and point on that row then scrolls the
window by a row, so the page content moves when point goes down onto it.
Once point is away from the line a direct set holds (measured), so the
start is set again then, but not while point is in that line (it would
revert at once), and not twice in a second with the same result."
  (let ((ws (window-start win)))
    (when (and (/= ws start) (not (rvt--rewind-risk-p start)))
      (unless rvt--heals (setq rvt--heals (make-hash-table :test #'equal)))
      (let* ((key (list page start ws))
             (last (gethash key rvt--heals))
             (now (float-time)))
        (unless (and last (< (- now last) 1.0))
          (puthash key now rvt--heals)
          (rvt--note "heal page %d: window start %d, table start %d" page ws start)
          t)))))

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
    (unless (and (eql (aref slot 1) page) (eql (aref slot 2) start)
                 (not (rvt--heal-start-p win page start)))
      (aset slot 1 page)
      (aset slot 2 start)
      (cl-incf rvt--starts-set)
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
        ;; Never the selected window: its point is the document's point,
        ;; and moving it here is a visible snap-back.
        (unless (or (and (>= pt start) (< pt end))
                    (eq win (selected-window)))
          (set-window-point win start))))
    (unless (and (eql (aref slot 3) x) (eql (aref slot 4) y))
      (let ((old-y (aref slot 4)))
        (aset slot 3 x)
        (aset slot 4 y)
        ;; `(+ N)' is the documented spelling for a possibly negative
        ;; absolute position (a bare negative means "from the far edge").
        (modify-frame-parameters f `((left . (+ ,x)) (top . (+ ,y))))
        ;; A frame that moves into the viewer from outside it may not be
        ;; painted (see `rvt-redraw-frames').
        (when (and (rvt--y-in-view-p y f) (not (rvt--y-in-view-p old-y f)))
          (rvt--redraw-frame-later f))))
    ;; Non-nil when the frame was just made visible (it may then have
    ;; been stacked above the strips).
    (prog1 (unless (frame-visible-p f)
             (make-frame-visible f)
             (rvt--redraw-frame-later f)
             t)
      (condition-case err
          (rvt--place-notes slot page)
        (error (rvt--note "footnote frame failed: %S" err))))))

;;;; Footnote windows
;;
;; A page with notes gets a second frame, a child of its page frame, laid
;; over the bottom of the text area: its window is a live view of the
;; document starting at the first note's definition in the trailing
;; section, as tall as the notes (`pagination-footnotes-zone' without the
;; separator); its header line is the separator.  The page frame is not
;; split, so its window stays the frame's root window.  The blank lines
;; between definitions are hidden by overlays (they cost 0 px in the fit).

(defcustom rvt-footnote-rule-color nil
  "Colour of the rule above a page's footnotes, or nil for the text colour."
  :type '(choice (const nil) color) :group 'rvt)

(defvar rvt--fn-blank-ovs nil "Overlays hiding the blank lines of the footnote section.")
(defvar rvt--fn-blank-key nil "Key of the last `rvt--fn-blank-sync'.")

(defvar rvt--note-extra (make-hash-table :test #'eql)
  "Page start -> pixels the footnote frame is made taller than its zone.
The zone comes from the height model, whose rows are whole pixels while the
display's are not (13.25 px rows come out 13 and 14); the notes of a page
can then need a few pixels more than the zone, and the last row would be
cut.  `rvt--observe-notes' measures the text and records the difference;
the frame grows downwards (its top stays where the fit put the zone).")

(defvar rvt--note-min-h nil
  "Least height in pixels a footnote frame was found to take, or nil.
A zone below it (one short note) cannot be given to the frame.")

(defun rvt--fn-blank-clear ()
  "Delete the overlays hiding blank lines in the footnote section."
  (mapc #'delete-overlay rvt--fn-blank-ovs)
  (setq rvt--fn-blank-ovs nil rvt--fn-blank-key nil)
  (when (buffer-live-p rvt--doc)
    (with-current-buffer rvt--doc
      (remove-overlays nil nil 'rvt-stop t)
      (remove-from-invisibility-spec 'rvt-fnstop)
      (remove-from-invisibility-spec 'rvt-fnblank))))

(defun rvt--fn-blank-sync ()
  "Hide the blank lines of the footnote section, after a change of the section."
  (when (buffer-live-p rvt--doc)
    (with-current-buffer rvt--doc
      (let* ((be (and (rvt--footnotes-on-p) (pagination-footnotes-body-end)))
             (key (and be (save-restriction
                            (widen)
                            (list (- (point-max) be)
                                  (sxhash-equal (buffer-substring-no-properties
                                                 be (point-max))))))))
        (unless (equal key rvt--fn-blank-key)
          (mapc #'delete-overlay rvt--fn-blank-ovs)
          (setq rvt--fn-blank-ovs nil rvt--fn-blank-key key)
          (if (null be)
              (remove-from-invisibility-spec 'rvt-fnblank)
            (add-to-invisibility-spec 'rvt-fnblank)
            (save-excursion
              (save-restriction
                (widen)
                (goto-char be)
                (while (< (point) (point-max))
                  (when (eolp)
                    (let ((ov (make-overlay (point) (1+ (point)) nil t nil)))
                      (overlay-put ov 'invisible 'rvt-fnblank)
                      (overlay-put ov 'rvt-fnblank t)
                      (push ov rvt--fn-blank-ovs)))
                  (forward-line 1))))))))))

(defun rvt--paint-frame-faces (f)
  "Give F's mode, header and fringe faces the page colours (on F only)."
  (let ((bg (face-background 'default f))
        (fg (face-foreground 'default f)))
    (dolist (face '(mode-line mode-line-active mode-line-inactive
                    header-line header-line-active header-line-inactive))
      (when (facep face)
        (set-face-attribute face f
                            :inherit nil :background bg :foreground fg
                            :box nil :overline nil :underline nil
                            :weight 'normal :slant 'normal)))
    (dolist (face '(fringe olivetti-fringe))
      (when (facep face)
        (set-face-attribute face f :background bg)))))

(defun rvt--make-note-frame (pf)
  "Create an invisible child frame of the page frame PF for its footnotes."
  (let* ((frame-resize-pixelwise t)
         (f (rvt--make-frame
             `((parent-frame . ,pf)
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
               ,@(when rvt-no-special-glyphs '((no-special-glyphs . t)))
               (width . (text-pixels . ,rvt--width))
               (height . (text-pixels . 40)))))
         (win (frame-root-window f)))
    (set-window-buffer win rvt--doc)
    (set-window-cursor-type win nil)
    (set-window-fringes win 0 0)
    (rvt--apply-window-margins win)
    (set-window-parameter win 'tab-line-format 'none)
    (set-window-parameter win 'mode-line-format 'none)
    (rvt--style-note-frame f)
    f))

(defun rvt--style-note-frame (f)
  "Give the note frame F the faces its separator needs, on F only.
The separator is the header line (and the tab line above it); the height of
such a line is that of its base face's font at least, and a box of that face
adds to it, so both are set here: small, no box.  Frame-local attributes
are lost when a theme is loaded or enabled (the frame's faces are
recalculated), hence `rvt--ensure-note-faces'."
  (rvt--paint-frame-faces f)
  (setq rvt--note-min-h nil)
  (dolist (face '(header-line header-line-active header-line-inactive
                  tab-line))
    (when (facep face) (set-face-attribute face f :height 20 :box nil))))

(defun rvt--ensure-note-faces (slot)
  "Repaint the note frame of SLOT if its faces were reset (a theme change).
Return non-nil if it did; the frame then has to be sized again."
  (let ((nf (aref slot 6)))
    (when (and (frame-live-p nf)
               (not (and (eql (face-attribute 'header-line :height nf) 20)
                         (null (face-attribute 'header-line :box nf)))))
      (rvt--style-note-frame nf)
      (aset slot 7 nil)
      t)))

(defcustom rvt-footnote-rule-width 0.3
  "Length of the rule above a page's footnotes, as a fraction of the text width."
  :type 'number :group 'rvt)

(defcustom rvt-footnote-rule-indent 0
  "Pixels the rule is indented from the left edge of the text."
  :type 'integer :group 'rvt)

(defcustom rvt-footnote-rule-above 6
  "Pixels of space above the rule, inside the separator.
The separator (`pagination-footnotes-separator-px') is this space, the
one pixel rule, and what is left below it."
  :type 'integer :group 'rvt)

(defun rvt--rule-above (sep)
  "Pixels of the footnote separator SEP that lie above the rule."
  (max 0 (min rvt-footnote-rule-above (- sep 2))))

(defun rvt--rule-space (sep)
  "Tab-line format of a footnote window: the space above the rule, or nil.
The separator is two rows: this one, `rvt--rule-above' px of blank, and
the header line (`rvt--rule-line') with the rule at its top.  (A stretch
glyph paints the whole row, so the rule cannot be placed lower in one row.)"
  (let ((above (rvt--rule-above sep)))
    (when (> above 0)
      (concat (rvt--gap :width (list rvt--width) :height (list above) :ascent 50)
              (rvt--gap :align-to (list rvt--width))))))

(defun rvt--rule-line (win sep)
  "Header-line format of a footnote window WIN: the rule and what is below it.
The header line is SEP less the space above (`rvt--rule-space') tall.  The
rule is the overline of a stretch glyph (one pixel row at the top of the
row), `rvt-footnote-rule-width' of the text width long and
`rvt-footnote-rule-indent' px from the left of the text."
  (let* ((l (rvt--left-margin-px win))
         (r (or (cadr (window-fringes win)) (cdr rvt--margins) 0))
         (w (max 1 (- rvt--width l r)))
         (h (- sep (rvt--rule-above sep)))
         (ind (max 0 (min rvt-footnote-rule-indent (1- w))))
         (rw (max 1 (round (* rvt-footnote-rule-width (- w ind))))))
    (concat
     ;; With an explicit :ascent: without it the glyph came out 2 px
     ;; taller than SEP (measured: 10 px for 8).
     (rvt--gap :width (list (+ l ind)) :height (list h) :ascent 50)
     (propertize " " 'display `(space :width (,rw) :height (,h) :ascent 50)
                 ;; `:box nil' etc. are explicit: the face is merged over the
                 ;; header line's own face, and a theme that gives that a box
                 ;; (it did: a 3 px box in a lighter colour round the rule)
                 ;; also makes the header line taller than SEP, which takes
                 ;; the room of the last row of the notes.
                 'face `(:overline ,(or rvt-footnote-rule-color rvt--fg)
                         :background ,rvt--bg :foreground ,rvt--fg
                         :box nil :underline nil :strike-through nil))
     (rvt--gap :align-to (list rvt--width)))))

(defun rvt--note-spec (page)
  "Return (WSTART ZONE) for the footnotes of PAGE, or nil.
WSTART is where the footnote window starts (the first row shown),
ZONE the pixel height of the footnote frame, separator included.  The notes
shown are the carry from the previous page, then the page's own; the last
may be cut (`pagination-footnotes-spec')."
  (with-current-buffer rvt--doc
    (let ((win (rvt--heights-window)))
      (when (and win rvt--table (< page (pagination-count rvt--table)))
        (save-restriction
          (widen)
          (let ((spec (pagination-footnotes-spec
                       win (pagination-start rvt--table page)
                       (pagination-end rvt--table page)
                       rvt--page-px (rvt--page-h page))))
            (if (eq (car spec) 'not-consecutive)
                (progn (rvt--note "page %d: notes %S are not consecutive; none shown"
                                  (1+ page) (cadr spec))
                       nil)
              spec)))))))

(defun rvt--hide-notes (slot)
  "Hide the footnote frame of SLOT."
  (let ((nf (and (> (length slot) 6) (aref slot 6))))
    (when (and (frame-live-p nf) (frame-visible-p nf))
      (make-frame-invisible nf))))

(defun rvt--place-notes (slot page)
  "Show the footnotes of PAGE in SLOT's footnote frame, or hide it."
  (let ((spec (and (rvt--footnotes-on-p) (rvt--note-spec page))))
    (if (null spec)
        (rvt--hide-notes slot)
      (rvt--fn-blank-sync)
      (pcase-let ((`(,wstart ,zone ,stop) spec))
        (let* ((nf (let ((f (aref slot 6)))
                     (if (frame-live-p f) f
                       (aset slot 7 nil)
                       (aset slot 6 (rvt--make-note-frame (aref slot 0))))))
               (win (progn (rvt--ensure-note-faces slot)
                           (frame-root-window nf)))
               (sep pagination-footnotes-separator-px)
               ;; Notes taller than the page (a known bug, see
               ;; AGENTS-recycler.md): the frame is never taller than the
               ;; page, so a zone that keeps changing does not resize it.
               (over (> zone rvt--page-px))
               (zone (if over rvt--page-px zone))
               (y (+ rvt--margin-top (- rvt--page-px zone)))
               (extra (if over 0
                        (gethash (pagination-start rvt--table page)
                                 rvt--note-extra 0)))
               (rvt--bg (face-background 'default nf))
               (rvt--fg (face-foreground 'default nf))
               (key (list zone extra y rvt--width rvt--margins sep rvt--bg rvt--fg
                          rvt-footnote-rule-width rvt-footnote-rule-indent
                          rvt-footnote-rule-above rvt-footnote-rule-color)))
          (rvt--apply-window-margins win)
          (unless (equal (aref slot 7) key)
            (aset slot 7 key)
            (when over
              (rvt--note "notes of page %d: zone %d is taller than the page (%d); frame kept at the page"
                         (1+ page) (cadr spec) rvt--page-px))
            ;; A frame is not made smaller than `window-min-height' lines.
            (let ((frame-resize-pixelwise t) (window-min-height 1))
              (set-frame-size nf rvt--width (+ zone extra) t))
            (rvt--note-redraw-later nf)
            ;; The frame may refuse to be that small: its window needs a
            ;; line of the frame's font besides the separator.  Remember
            ;; the least it takes (`rvt--note-min-h').
            (when (and (= extra 0) (> (frame-pixel-height nf) zone))
              (setq rvt--note-min-h (max (or rvt--note-min-h 0)
                                         (frame-pixel-height nf))))
            (modify-frame-parameters nf `((left . (+ 0)) (top . (+ ,y))))
            (set-window-parameter win 'header-line-format (rvt--rule-line win sep))
            (set-window-parameter win 'tab-line-format (or (rvt--rule-space sep) 'none))
            (face-extra-observe-request 'rvt-notes rvt--doc))
          (unless (eq (window-buffer win) rvt--doc)
            (set-window-buffer win rvt--doc))
          ;; Only a frame taller than its zone shows other pages' text.  (Not
          ;; always: with the text hidden, a note whose last row the model
          ;; underestimated lost 2 px of that row in the harness.)
          (rvt--hide-after-notes win (and (> (frame-pixel-height nf) zone) stop))
          ;; The point of the window is `rvt--sync-cursor''s: the cursor,
          ;; or parked at the start.
          (unless (eql (window-start win) wstart)
            (set-window-point win wstart)
            (set-window-start win wstart t)
            (face-extra-observe-request 'rvt-notes rvt--doc)
            (rvt--note-redraw-later nf))
          (unless (frame-visible-p nf)
            (make-frame-visible nf)
            (rvt--note-redraw-later nf)))))))

(defcustom rvt-redraw-frames t
  "Non-nil: redraw a page or footnote frame a moment after it came into view.
Both were seen blank (a page just scrolled to; a note frame with a blank
space below the page text) until text in them was selected.  Not verified:
the causes are assumed to be (footnote frames) the surface being recreated
by `set-frame-size' without a redraw, and (page frames) a frame that was
placed outside the viewer, clipped, and so never painted, being moved in."
  :type 'boolean :group 'rvt)

(defun rvt--y-in-view-p (y f)
  "Non-nil if page frame F, its top at Y in the viewer, overlaps the viewer body."
  (and y (frame-live-p rvt--viewer)
       (pcase-let ((`(,_l ,top ,_r ,b)
                    (window-body-pixel-edges (frame-root-window rvt--viewer))))
         (and (< y b) (> (+ y (frame-pixel-height f)) top)))))

(defun rvt-redraw ()
  "Redraw every page and footnote frame at once.
For a page that shows blank until text in it is selected: if this brings
it back, the cause is painting (see `rvt-redraw-frames'); if not, look at
the colours (`rvt-report' prints the frame's default foreground and
background)."
  (interactive)
  (dolist (s rvt--pool)
    (dolist (f (list (aref s 0) (and (> (length s) 6) (aref s 6))))
      (when (and (frame-live-p f) (frame-visible-p f))
        (redraw-frame f)))))

(defun rvt--redraw-frame-later (f)
  "Redraw the frame F once Emacs has been idle a moment (see `rvt-redraw-frames')."
  (rvt--note-redraw-later f))

(defun rvt--note-redraw-later (nf)
  "Redraw the frame NF once Emacs has been idle a moment.
One pending redraw per frame (a frame parameter holds its timer)."
  (when (and rvt-redraw-frames (frame-live-p nf))
    (let ((tm (frame-parameter nf 'rvt-redraw)))
      (unless (and (timerp tm) (memq tm timer-idle-list))
        (set-frame-parameter
         nf 'rvt-redraw
         (run-with-idle-timer
          0.1 nil
          (lambda (f)
            (when (frame-live-p f)
              (set-frame-parameter f 'rvt-redraw nil)
              (when (frame-visible-p f)
                (condition-case nil (redraw-frame f) (error nil)))))
          nf))))))

(defcustom rvt-hide-after-notes t
  "Non-nil: hide the text after the notes in a frame taller than its zone.
A frame has a least height (`rvt--note-min-h'), so the zone of a short note
is smaller than the frame, and the window would show the next note."
  :type 'boolean :group 'rvt)

(defun rvt--hide-after-notes (win stop)
  "In the footnote window WIN, hide the document text from STOP on.
What follows the notes of the page belongs to other pages; a frame that is
taller than its zone (see `rvt--note-min-h') would show it.  The overlay
is for WIN only (its `window' property, which `invisible' honours)."
  (let ((ov (window-parameter win 'rvt-stop-ov)))
    (cond
     ((or (null stop) (not rvt-hide-after-notes) (>= stop (with-current-buffer rvt--doc (point-max))))
      (when (overlayp ov) (delete-overlay ov)))
     ((and (overlayp ov) (eq (overlay-buffer ov) rvt--doc))
      (unless (and (= (overlay-start ov) stop)
                   (= (overlay-end ov) (with-current-buffer rvt--doc (point-max))))
        (move-overlay ov stop (with-current-buffer rvt--doc (point-max)) rvt--doc)))
     (t
      (setq ov (with-current-buffer rvt--doc
                 (make-overlay stop (point-max) rvt--doc)))
      (overlay-put ov 'window win)
      ;; `invisible', not `display': a display overlay ignores `window'.
      (overlay-put ov 'invisible 'rvt-fnstop)
      (overlay-put ov 'rvt-stop t)
      (with-current-buffer rvt--doc
        (add-to-invisibility-spec 'rvt-fnstop))
      (set-window-parameter win 'rvt-stop-ov ov)))))

(defun rvt--note-windows ()
  "Return (PAGE . WINDOW) for each shown footnote frame."
  (cl-loop for s in rvt--pool
           for nf = (and (> (length s) 6) (aref s 6))
           when (and (aref s 1) (frame-live-p nf) (frame-visible-p nf))
           collect (cons (aref s 1) (frame-root-window nf))))

(defvar rvt--notes-retries (make-hash-table :test #'eql)
  "Page -> (TIMES . ZONE): fitted again TIMES for ZONE since it last agreed.
Per page: one counter for all of them was reset by every page that agreed,
so two pages that took turns (one whose frame cannot be as small as its
zone) kept each other going for ever.")

(defun rvt--note-measure-extra (page window)
  "Make the frame of WINDOW (the notes of PAGE) as tall as its text needs.
Measure the text of the zone (`window-text-pixel-size', whole rows or not)
and compare it with what the zone plans for it; a text that is taller is
recorded in `rvt--note-extra' and the frame is placed again.  Never signal."
  (condition-case err
      (let* ((spec (rvt--note-spec page))
             (stop (nth 2 spec))
             (start (pagination-start rvt--table page))
             (old (gethash start rvt--note-extra 0)))
        (when (and spec stop (window-live-p window)
                   (<= (cadr spec) rvt--page-px))
          (let* ((planned (- (cadr spec) pagination-footnotes-separator-px))
                 (need (with-current-buffer rvt--doc
                         (cdr (window-text-pixel-size
                               window (car spec) (max (car spec) (1- stop))
                               nil nil 100000))))
                 (new (if need (max 0 (- need planned)) old)))
            (unless (= new old)
              (if (> new 0)
                  (puthash start new rvt--note-extra)
                (remhash start rvt--note-extra))
              (rvt--note "notes of page %d: text needs %d px, zone plans %d; frame +%d"
                         (1+ page) need planned new)
              (let ((slot (cl-find page rvt--pool :key (lambda (s) (aref s 1)))))
                (when slot (rvt--place-notes slot page)))))))
    (error (setq rvt--mf-last-error err) nil)))

(defun rvt--observe-notes (page window rows)
  "Observer function: learn from the footnote WINDOW of PAGE (ROWS read).
The rows of a note edited a moment ago can have been laid out before their
stamps settled, so the height the fit gave the note can differ from what
the window shows.  The window's rows teach the model (as page windows do);
if the zone then differs from the frame's height, the page is fitted again
\(the pages after it estimated from it), at most 3 times in a row."
  (when (and rvt--table (< page (pagination-count rvt--table)))
    (rvt--heights-learn window rows)
    (setq pagination-footnotes--memo nil)
    (rvt--note-measure-extra page window)
    (let* ((spec (rvt--note-spec page))
           (have (- (frame-pixel-height (window-frame window))
                    (gethash (pagination-start rvt--table page)
                             rvt--note-extra 0)))
           (rec (gethash page rvt--notes-retries))
           ;; A new zone (an edit) starts the count again.
           (tries (if (and rec spec (eql (cdr rec) (cadr spec))) (car rec) 0)))
      (cond
       ((or (null spec) (= (cadr spec) have)
            ;; Taller than the page: the frame is not resized (known bug).
            (> (cadr spec) rvt--page-px)
            ;; A frame cannot be smaller than `rvt--note-min-h'.
            (and rvt--note-min-h (< (cadr spec) rvt--note-min-h)
                 (= have rvt--note-min-h)))
        (remhash page rvt--notes-retries))
       ((< tries 3)
        (puthash page (cons (1+ tries) (cadr spec)) rvt--notes-retries)
        (rvt--note "notes of page %d: zone %d, frame %d; page fitted again"
                   (1+ page) (cadr spec) have)
        (pagination-forget-metrics rvt--table page)
        (setq rvt--lazy-dirty (min page (or rvt--lazy-dirty page)))
        (rvt--schedule 0.05)
        (run-with-idle-timer 0.5 nil #'face-extra-observe-request
                             'rvt-notes rvt--doc))))))

(face-extra-define-observer
 'rvt-notes :mode 'pagination-mode
 :windows (lambda () (rvt--note-windows))
 :function #'rvt--observe-notes)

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

(defun rvt--page-label (page &optional short)
  "Return the \"Page PAGE of N\" text for the current table.
The total is not marked while it is an estimate (it nearly always is); a
check mark says it is exact.  For an eager table the number in
parentheses is the frontier page (1-based): the first page not fitted yet.
With SHORT, return the compact \"p.PAGE/N\" form for the mode line (the
check mark only)."
  (if short
      (format "p.%d/%d%s" page (pagination-count rvt--table)
              (if (pagination-complete-p rvt--table) "✓" ""))
    (format "Page %d of %d%s" page
            (pagination-count rvt--table)
            (cond ((pagination-complete-p rvt--table) " ✓")
                  ((and (not (rvt--lazy-p))
                        (< (pagination-valid rvt--table)
                           (pagination-count rvt--table)))
                   (format " (%d)" (pagination-valid rvt--table)))
                  (t "")))))

(defun rvt--modeline-page ()
  "Return the mode-line text for the page indicator, or nil."
  (and rvt--modeline-string
       (concat " " (propertize rvt--modeline-string
                               'help-echo "Page under the middle of the view"))))

(defun rvt--update-modeline (page)
  "Show \"p.PAGE/N\" in the document's mode line.
Asks for a mode-line update only when the text changes."
  (when (and rvt-modeline-page (buffer-live-p rvt--doc))
    (let ((s (rvt--page-label page t)))
      (unless (equal s rvt--modeline-string)
        (setq rvt--modeline-string s)
        (force-mode-line-update t)))))

(defun rvt--modeline-install ()
  "Show the page indicator in the document's mode line.
It replaces the line-number element of `mode-line-position' (a buffer-local
copy).  If that element is not found, the indicator is added to the end of
`mode-line-misc-info' instead."
  (when (and rvt-modeline-page (buffer-live-p rvt--doc))
    (with-current-buffer rvt--doc
      (let ((pos (cl-position-if
                  (lambda (e) (eq (car-safe e) 'line-number-mode))
                  (default-value 'mode-line-position))))
        (if pos
            (let ((copy (copy-sequence (default-value 'mode-line-position))))
              (setf (nth pos copy) rvt--modeline-element)
              (setq-local mode-line-position copy))
          (unless (member rvt--modeline-element mode-line-misc-info)
            (setq-local mode-line-misc-info
                        (append mode-line-misc-info
                                (list rvt--modeline-element)))))))))

(defun rvt--modeline-remove ()
  "Remove the page indicator from the document's mode line."
  (setq rvt--modeline-string nil)
  (when (buffer-live-p rvt--doc)
    (with-current-buffer rvt--doc
      ;; `mode-line-position' is our own copy with the element substituted
      ;; for the line number: drop the copy.
      (when (and (local-variable-p 'mode-line-position)
                 (member rvt--modeline-element mode-line-position))
        (kill-local-variable 'mode-line-position))
      (when (local-variable-p 'mode-line-misc-info)
        (setq mode-line-misc-info
              (delete rvt--modeline-element mode-line-misc-info))
        (when (equal mode-line-misc-info (default-value 'mode-line-misc-info))
          (kill-local-variable 'mode-line-misc-info)))
      (force-mode-line-update t))))

(defvar rvt--cursor-was nil
  "(LOCAL-P . VALUE) of `cursor-in-non-selected-windows' in the document.")

(defcustom rvt-solid-box-cursor t
  "Non-nil means draw a filled box cursor solid in the holder page window.
Emacs draws a filled box as a hollow box in a window that is not selected,
and the page windows never are.  The cursor is drawn instead as the
character at point in the cursor colours, by an overlay that shows in the
holder window only (the character stays readable, as with a real box).
Where there is no visible character to colour (end of line, invisible or
display text) a bar cursor `(bar . 1000)' is used: its width is clamped to
the glyph under it, so it is a solid rectangle one character wide, as tall
as the row like the insert-state bar."
  :type 'boolean
  :group 'rvt)

(defvar rvt--cursor-ov nil
  "Overlay that draws the solid box cursor in the holder window, or nil.")

(defun rvt--cursor-ov-delete ()
  "Remove the solid box cursor overlay."
  (when (overlayp rvt--cursor-ov)
    (delete-overlay rvt--cursor-ov))
  (setq rvt--cursor-ov nil))

(defun rvt--holder-cursor-type (w pt)
  "The window cursor type for page window W, which holds point PT.
Current buffer is the document.  Returns t (use the buffer's
`cursor-type'), nil (the solid box overlay draws the cursor) or a wide
bar, and keeps the overlay in step: a filled box becomes solid when
`rvt-solid-box-cursor' is set."
  (let* ((bct cursor-type)
         ;; t in the buffer means the frame's cursor type.
         (ct (if (eq bct t) (frame-parameter nil 'cursor-type) bct))
         (box (and rvt-solid-box-cursor
                   bct
                   (or (memq ct '(box t))
                       (and (consp ct) (eq (car ct) 'box))))))
    (cond
     ((not box)
      (rvt--cursor-ov-delete)
      t)
     ((and (< pt (point-max))
           (not (eq (char-after pt) ?\n))
           (not (invisible-p pt))
           (not (get-text-property pt 'display)))
      (let* ((f (window-frame w))
             (bg (or (frame-parameter f 'cursor-color)
                     (face-background 'cursor nil t)))
             (fg (frame-parameter f 'background-color)))
        (if (overlayp rvt--cursor-ov)
            (move-overlay rvt--cursor-ov pt (1+ pt) (current-buffer))
          (setq rvt--cursor-ov (make-overlay pt (1+ pt) (current-buffer)))
          (overlay-put rvt--cursor-ov 'rvt-cursor t)
          (overlay-put rvt--cursor-ov 'priority 10000))
        (overlay-put rvt--cursor-ov 'window w)
        (overlay-put rvt--cursor-ov 'face `(:background ,bg :foreground ,fg)))
      nil)
     (t
      (rvt--cursor-ov-delete)
      '(bar . 1000)))))

(defun rvt--sync-cursor ()
  "Draw the cursor in the page window that holds point, and in no other.
The selected window is normally the placeholder, hidden under the viewer,
so a page window is a non-selected window and shows a cursor only if the
buffer's `cursor-in-non-selected-windows' allows it (Doom sets it to nil
globally).  It is set here, buffer-locally, to t.  Read in xdisp.c
(`get_window_cursor_type'): for a non-selected window, any value other
than t is returned as the cursor type and the window's own cursor type is
never consulted, so a `box' there drew a cursor in every page window (the
phantom cursor at the first character of the page below the holder).  With
t the window's own type decides: nil hides the cursor in the pages that do
not hold point, t (use the buffer's `cursor-type', evil's state cursors
included) shows it in the holder, with a filled box drawn hollow (t
\"modifies\" the normal type).  A page window gets point set to the
document's point."
  (when (buffer-live-p rvt--doc)
    (with-current-buffer rvt--doc
      (let* ((pt (point))
             (page (pagination-page-at rvt--table pt))
             (sel (selected-window))
             (holder nil)
             ;; Point in a footnote: the cursor goes to the footnote window
             ;; of its page, if that shows the note.
             ;; (`page' is already the page that shows the note: see
             ;; `pagination-footnotes-ref-position'.)
             (note-j (and (rvt--footnotes-on-p)
                          (pagination-footnotes-note-at pt))))
        (setq-local cursor-in-non-selected-windows t)
        (dolist (s rvt--pool)
          (let* ((w (frame-root-window (aref s 0)))
                 (p (aref s 1))
                 (nf (and (> (length s) 6) (aref s 6)))
                 (nw (and (frame-live-p nf) (frame-visible-p nf)
                          (frame-root-window nf)))
                 (note-holder (and nw (eql p page) note-j)))
            (when nw
              (if note-holder
                  (progn
                    (setq holder t)
                    (let ((want (rvt--holder-cursor-type nw pt)))
                      (unless (equal (window-cursor-type nw) want)
                        (set-window-cursor-type nw want)
                        (force-window-update nw)))
                    (unless (eql (window-point nw) pt)
                      (set-window-point nw pt)))
                (when (window-cursor-type nw)
                  (set-window-cursor-type nw nil)
                  (force-window-update nw))
                (let ((ns (window-start nw)))
                  (unless (eql (window-point nw) ns)
                    (set-window-point nw ns)))))
            (cond ((eq w sel) (set-window-cursor-type w t))
                  ((and (eql p page) (not note-holder))
                   (setq holder t)
                   ;; Turning the cursor on does not redraw the window
                   ;; either, when its point is already where it was.
                   (let ((want (rvt--holder-cursor-type w pt)))
                     (unless (equal (window-cursor-type w) want)
                       (set-window-cursor-type w want)
                       (force-window-update w)))
                   (unless (eql (window-point w) pt)
                     (rvt--note "sync-cursor: page %S window point %S -> %S (selected %S)"
                                p (window-point w) pt
                                (if (eq sel rvt--placeholder) "placeholder" sel))
                     (set-window-point w pt)))
                  (t
                   ;; A cursor at the page's first character is not moved
                   ;; by parking point there: redraw the window.
                   (when (window-cursor-type w)
                     (set-window-cursor-type w nil)
                     (force-window-update w))
                   (set-window-cursor-type w nil)
                   ;; Changing the cursor type does not make Emacs redraw
                   ;; the window, so the cursor point has just left stayed
                   ;; on screen.  Moving the window's point does: park it
                   ;; at the page's start, where no cursor is drawn.
                   (let ((start (aref s 2)))
                     (when (and start (not (eql (window-point w) start)))
                       (set-window-point w start)))))))
        ;; No page window holds point (or a page window is selected and
        ;; draws its own cursor): no overlay cursor.
        (unless holder
          (rvt--cursor-ov-delete))))))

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
                   ;; The page under the middle of the viewport.
                   (page (max 1 (min (pagination-count rvt--table)
                                     (1+ (rvt--page-at-y
                                          (+ v0 (/ (- b top) 2)))))))
                   (shown nil))
        (setq rvt--vis-hi hi)
        (rvt--update-modeline page)
        ;; Release frames whose page is neither in view nor prefetched.
        (let* ((n (max 0 rvt-prefetch-pages))
               (plo (max 0 (- lo n)))
               (phi (min (1- (pagination-count rvt--table)) (+ hi n))))
          (dolist (s rvt--pool)
            (let ((p (aref s 1)))
              (when (and p (or (< p plo) (> p phi)))
                (aset s 1 nil)
                (aset s 2 nil)
                (rvt--hide-notes s)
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
          (let* ((inset rvt-badge-inset-px)
                 (maxw (max 1 (- r l (* 2 inset))))
                 (title (buffer-name rvt--doc))
                 (num (rvt--page-label page)))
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

(defvar rvt-debug-page-points t
  "Non-nil: note page windows found displaced just before a redisplay.
TEMPORARY, for finding what moves a page window's start (a page that
shows the previous page's rows at its top).")

(defvar rvt--debug-last-note nil
  "The last line `rvt--debug-page-points' noted, to avoid repeating it.")

(defun rvt--debug-page-points (arg)
  "Note any page window whose point or start is not what the table says.
Called at the start of `rvt--pre-redisplay' (ARG is its argument), before
anything here moves a window.  Only the page after point's page and the
one holding point are looked at."
  (when (and rvt-debug-page-points rvt--table rvt--pool (buffer-live-p rvt--doc))
    (let* ((pt (with-current-buffer rvt--doc (point)))
           (page (pagination-page-at rvt--table pt))
           (lines nil))
      (dolist (s rvt--pool)
        (let ((p (aref s 1)))
          (when (and p (memq p (list page (1+ page))) (aref s 2)
                     (frame-live-p (aref s 0)))
            (let* ((w (frame-root-window (aref s 0)))
                   (end (if (< (1+ p) (pagination-count rvt--table))
                            (pagination-start rvt--table (1+ p))
                          (rvt--doc-end)))
                   (wpt (window-point w)) (ws (window-start w)))
              (when (or (/= ws (aref s 2))
                        (and (not (eql p page)) (or (< wpt (aref s 2)) (>= wpt end))))
                (push (format "p%d ws=%d rec=%d wpt=%d [%d,%d)" p ws (aref s 2)
                              wpt (aref s 2) end)
                      lines))))))
      (when lines
        (let ((msg (format "pre-redisplay(%s): pt=%d page=%d sel=%s | %s"
                           (cond ((eq arg t) "t") ((windowp arg) "win") (t "list"))
                           pt page
                           (if (eq (selected-window) rvt--placeholder)
                               "placeholder" (selected-window))
                           (mapconcat #'identity (nreverse lines) " | "))))
          (unless (equal msg rvt--debug-last-note)
            (setq rvt--debug-last-note msg)
            (rvt--note "%s" msg)))))))

(defun rvt--pre-redisplay (win)
  "Reposition page frames just before the host window WIN is redisplayed."
  (condition-case err
      (rvt--debug-page-points win)
    (error (rvt--note "rvt--debug-page-points failed: %S" err)))
  (when (and (frame-live-p rvt--viewer) (buffer-live-p rvt--doc))
    (let ((root (frame-root-window rvt--viewer))
          (ph rvt--placeholder))
      (when (or (eq win root) (and ph (eq win ph))
                ;; t: all windows are to be redisplayed.
                (eq win t)
                (and (consp win) (or (memq root win)
                                     (and ph (memq ph win)))))
        (condition-case err
            (progn (rvt--sync-viewer)
                   (rvt--update root)
                   (rvt--mask-sync))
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

(defconst rvt--reveal-slack-px 32
  "How far past the follow margin a cursor row may be before the view moves.
At least the tallest row (30 px in the test document).")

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
    (if (and (rvt--footnotes-on-p) (pagination-footnotes-note-at pt))
        (rvt--note-cursor-geometry pt page)
      (when pv
      ;; Y of `pos-visible-in-window-p' counts from the window's top,
      ;; header line included (checked); the window is one border pixel
      ;; inside its frame.
        (list (nth 0 pv)
              (- (+ (rvt--page-top page) (nth 1 (window-pixel-edges w))
                    (nth 1 pv))
                 (nth 2 (rvt--viewer-geometry)))
              (rvt--row-px page))))))

(defun rvt--note-cursor-geometry (pt page)
  "Return (X Y ROWH) of PT, a position in a note shown on PAGE, or nil.
Like `rvt--cursor-geometry', for the footnote frame of PAGE's window: the
frame is a child of the page frame at its `top' parameter."
  (let* ((s (cl-find page rvt--pool :key (lambda (s) (aref s 1))))
         (nf (and s (> (length s) 6) (aref s 6)))
         (nw (and (frame-live-p nf) (frame-visible-p nf) (frame-root-window nf)))
         (pv (and nw (pos-visible-in-window-p pt nw t)))
         (top (and nw (frame-parameter nf 'top))))
    (when (and pv (consp top)) (setq top (cadr top)))
    (when (and pv (integerp top))
      (list (nth 0 pv)
            (- (+ (rvt--page-top page) top (nth 1 (window-pixel-edges nw))
                  (nth 1 pv))
               (nth 2 (rvt--viewer-geometry)))
            (rvt--row-px page)))))

(defun rvt--body-point (pt)
  "Return PT, or if it is in a footnote the last body position of its page.
The page is the one that shows the note.  Screen scrolling is relative to
the document's pages, not to the notes (which sit at the end of the buffer)."
  (if (and (rvt--footnotes-on-p) rvt--table
           (pagination-footnotes-note-at pt))
      (let* ((page (pagination-page-at rvt--table pt))
             (be (or (pagination-footnotes-body-end) (point-max)))
             (e (min (1- (pagination-end rvt--table page)) (1- be))))
        (max (point-min) (pagination-start rvt--table page) e))
    pt))

(defvar rvt--trace nil
  "The last `rvt--trace-max' events of the viewer, newest first (debugging).
Shown by `rvt-report'; for finding out why point or the view moved.")

(defconst rvt--trace-max 80 "Number of events `rvt--trace' keeps.")

(defun rvt--note (fmt &rest args)
  "Record an event formatted from FMT and ARGS in `rvt--trace'."
  (push (cons (float-time) (apply #'format fmt args)) rvt--trace)
  (when (> (length rvt--trace) rvt--trace-max)
    (setq rvt--trace (cl-subseq rvt--trace 0 rvt--trace-max))))

(defun rvt--note-cache-clear (&rest _)
  "TEMPORARY: record who clears the learned heights (before-advice).
Notes the buffer, the learned-table size and the calling functions, in
`rvt--clear-log' (shown by `rvt-report') and in the trace."
  (let ((callers nil) (i 0))
    (cl-loop for fr in (backtrace-frames 3)
             for fn = (nth 1 fr)
             while (< i 8)
             when (symbolp fn) do (push fn callers) and do (cl-incf i))
    (let ((msg (format "heights cleared in %s: %d learned, gen %s, via %s"
                       (buffer-name)
                       (if pagination-heights--sigs
                           (hash-table-count pagination-heights--sigs) 0)
                       pagination-heights--sig-gen
                       (mapconcat #'symbol-name (nreverse callers) " < "))))
      (rvt--note "%s" msg)
      (push (cons (float-time) msg) rvt--clear-log)
      (when (> (length rvt--clear-log) 40)
        (setq rvt--clear-log (cl-subseq rvt--clear-log 0 40))))))

(defvar rvt--tour-timer nil "Timer of the running `rvt-tour', or nil.")

(defvar rvt--tour-done nil
  "Function called with the number of screens when `rvt-tour' ends, or nil.")

(defun rvt--tour-step (last n secs)
  "One step of `rvt-tour': scroll a screen, then come back when idle.
LAST is point before the previous step, N the screens so far, SECS the
idle time to wait between screens."
  (setq rvt--tour-timer nil)
  (when (buffer-live-p rvt--doc)
    (with-current-buffer rvt--doc
      (if (or (eobp) (eql (point) last) (>= n 500))
          (let ((done rvt--tour-done))
            (setq rvt--tour-done nil)
            (message "rvt-tour: %d screens, stopped at %d of %d"
                     n (point) (point-max))
            (when done (funcall done n)))
        (let ((here (point)))
          (rvt-scroll-forward)
          (setq rvt--tour-timer
                (run-with-idle-timer secs nil #'rvt--tour-step
                                     here (1+ n) secs)))))))

(defun rvt-tour (&optional secs done)
  "Scroll the viewer a screen at a time to the end of the document.
Between screens Emacs goes idle for SECS (default 0.4), so the idle
observers (which read the rows and teach the height estimator) run, as
they do when you scroll by hand.  A loop with `sit-for' does not do
this: idle timers do not run inside a command.  DONE, if given, is
called with the number of screens when the tour ends.  Cancel with
`rvt-tour-stop'."
  (interactive)
  (rvt-tour-stop)
  (setq rvt--tour-done done)
  (rvt--tour-step nil 0 (or secs 0.4)))

(defun rvt-tour-stop ()
  "Stop a running `rvt-tour'."
  (interactive)
  (when (timerp rvt--tour-timer) (cancel-timer rvt--tour-timer))
  (setq rvt--tour-timer nil))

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
                    (tried nil)
                    ;; Nil happens (measured: y near the bottom of a
                    ;; sheet): try the same row at x 0 and a little
                    ;; higher before giving up.
                    (pos (cl-some
                          (lambda (xy)
                            (let* ((p (posn-at-x-y (car xy) (cdr xy) w))
                                   (pt (and p (posn-point p))))
                              (push (list xy pt) tried)
                              (and (integerp pt) pt)))
                          (list (cons (max 0 x) wy) (cons 0 wy)
                                (cons 0 (max hdr (- wy 8)))
                                (cons 0 (max hdr (- wy 30)))))))
               (when (and (null pos) rvt--trace)
                 (rvt--note "pos-at-screen-y: no position; tried (x y)->pos %S; hdr=%d page-h=%d"
                            (nreverse tried) hdr (rvt--page-h page)))
               ;; A position outside the page means the window was not
               ;; showing it (stale display, or a window start moved by
               ;; Emacs).  Returning it would send point to another
               ;; page, thousands of characters away; stay in the page.
               (let ((end (if (< (1+ page) (pagination-count rvt--table))
                              (pagination-start rvt--table (1+ page))
                            (1+ (rvt--doc-end)))))
                 (if (and pos (>= pos start) (< pos end))
                     pos
                   ;; The nearest end of the page: past it, or nil in
                   ;; its lower half, is its last row; otherwise its start.
                   ;; (The start for a nil near the bottom made the view
                   ;; jump back a page to show point, and scroll forward
                   ;; into the same case again: a loop.)
                   (let ((last (or (and pos (>= pos end))
                                   (and (null pos)
                                        (> wy (+ hdr (/ (rvt--page-h page) 2)))))))
                     (rvt--note "pos-at-screen-y: y=%d page=%d pos=%S outside [%d,%d) wstart=%d; using the page's %s"
                                y page pos start end (window-start w)
                                (if last "last row" "start"))
                     (if last (max start (1- end)) start))))))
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
             (not (rvt--lazy-p))        ; estimates are displayed as they are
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
             (not (rvt--lazy-p))
             (>= (point) (pagination-frontier-start rvt--table)))
    (setq rvt--need-pos (point))
    (rvt--schedule-soon 0.1)
    (rvt--anchor-here)))

(defun rvt--show-page (win page note)
  "Scroll the viewer WIN to show PAGE: its top at the top of the view, or
with NOTE (point is in a footnote, at the bottom of the page) its bottom
at the bottom of the view, so that the notes are on the screen."
  (rvt--set-scroll-px
   win (if note
           (- (+ (rvt--page-top page) (rvt--max-h) (rvt--hdr) (rvt--ftr))
              (window-body-height win t))
         (rvt--page-top page)))
  (rvt--update win))

(defun rvt--reveal (pt)
  "Scroll the viewer the least amount that shows the cursor row at PT."
  (let* ((win (frame-root-window rvt--viewer))
         (page (pagination-page-at rvt--table pt))
         (note (and (rvt--footnotes-on-p) (pagination-footnotes-note-at pt))))
    (unless (rvt--slot-window page)
      (rvt--show-page win page note))
    (let ((cg (or (rvt--cursor-geometry pt)
                  (and (rvt--cursor-unseen)
                       (progn (setq page (pagination-page-at rvt--table pt))
                              (unless (rvt--slot-window page)
                                (rvt--show-page win page note))
                              (rvt--cursor-geometry pt))))))
      (when cg
        (let* ((hv (nth 1 (rvt--viewer-geometry)))
               (m (min rvt-follow-margin-px (/ hv 4)))
               (y (nth 1 cg)) (rh (nth 2 cg))
               ;; Scrolling puts point on the row that CONTAINS the margin
               ;; line, whose top is up to a row above it.  Reacting to
               ;; that at once pulled the view back, so the wheel moved
               ;; it forward and back by the same amount (measured:
               ;; scroll 30714 <-> 30738 with point flipping between two
               ;; rows).  Only a cursor row clearly past the margin
               ;; scrolls the view; then it is brought to the margin.
               (slack rvt--reveal-slack-px)
               (dy (cond ((< y (- m slack)) (- y m))
                         ((> (+ y rh) (+ (- hv m) slack))
                          (- (+ y rh) (- hv m)))
                         (t 0))))
          (unless (zerop dy)
            (rvt--set-scroll-px win (+ (rvt--scroll-px win) dy))
            (rvt--update win)))))))

(defvar rvt--follow-page nil
  "Page holding point at the last `rvt--follow', for the crossing trace.")

(defun rvt--page-state (page)
  "Describe the window showing PAGE (start, recorded start, vscroll, ...)."
  (let* ((s (cl-find page rvt--pool :key (lambda (s) (aref s 1))))
         (w (and s (frame-live-p (aref s 0)) (frame-root-window (aref s 0)))))
    (if (not w)
        (format "p%d none" page)
      (format "p%d ws=%d rec=%S vs=%d wpt=%d we=%d cursor=%S sel=%S"
              page (window-start w) (aref s 2) (window-vscroll w t)
              (window-point w) (window-end w) (window-cursor-type w)
              (eq w (selected-window))))))

(defun rvt--trace-crossing (from to)
  "Record in the trace the state of pages FROM and TO after point crossed.
Once now (the command is done, nothing redisplayed yet) and once from an
idle-0 timer (after the redisplay).  For finding out why a page window
scrolls when point leaves it."
  (rvt--note "cross %d->%d pt=%d selected=%s | %s | %s" from to (point)
             (if (eq (selected-window) rvt--placeholder)
                 "placeholder" (selected-window))
             (rvt--page-state from) (rvt--page-state to))
  (run-with-idle-timer
   0 nil
   (lambda ()
     (when (and rvt--table rvt--pool)
       (rvt--note "  redisplayed %d->%d | %s | %s" from to
                  (rvt--page-state from) (rvt--page-state to))))))

(defcustom rvt-grow-notes-while-typing nil
  "Non-nil: resize the footnote frame at once when the note at point changes.
Nil: the frame follows when Emacs is idle, as the pages are fitted again.
Resizing a child frame during a command crashed Emacs 30.2 (pgtk) in a
test harness (see AGENTS-recycler.md), so this stays off."
  :type 'boolean :group 'rvt)

(defun rvt--place-notes-at-point ()
  "Size the footnote frame of the note holding point to the text just typed.
The pages are fitted again only when Emacs is idle, and the frame follows
then; until that point a row the edit added to the note would be below the
frame's edge, and the cursor with it.  Only with `rvt-grow-notes-while-typing'."
  (when (and rvt-grow-notes-while-typing
             (rvt--footnotes-on-p) rvt--table
             (pagination-footnotes-note-at (point)))
    (let* ((page (pagination-page-at rvt--table (point)))
           (slot (cl-find page rvt--pool :key (lambda (s) (aref s 1)))))
      (when slot (rvt--place-notes slot page)))))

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
            (let ((tp (pagination-page-at rvt--table pt)))
              (when (and rvt--follow-page (/= tp rvt--follow-page))
                (rvt--trace-crossing rvt--follow-page tp))
              (setq rvt--follow-page tp))
            (when (and old (not (eql tick (cdr old))))
              (rvt--place-notes-at-point))
            (when (frame-visible-p rvt--viewer)
              (rvt--ensure-exact pt (and old (not (eql tick (cdr old)))))
              (rvt--reveal (point)))))
      (error (message "rvt: follow failed: %S" err)))))

;;;; Screen scrolling

(defvar rvt--step-ms nil
  "Timings of the current `rvt--scroll-view' step, for its trace line.")

(defun rvt--scroll-view (dy keep-y)
  "Scroll the viewer by DY pixels and move point with it.
With KEEP-Y non-nil point goes to the row at the same screen height as
before (screen scrolling); otherwise it stays where it is unless that
leaves the viewer, and then goes to the nearest row.  At either end of
the document point goes to the end (or signals if it is there)."
  (let* ((win (frame-root-window rvt--viewer))
         ;; Point in a footnote: scroll relative to the page's body text.
         (pt (let ((b (rvt--body-point (point))))
               (unless (= b (point)) (goto-char b))
               b))
         (t0 (float-time))
         (s0 rvt--starts-set)
         (cg (rvt--cursor-geometry pt))
         (t1 (float-time))
         (old (rvt--scroll-px win)))
    (rvt--set-scroll-px win (+ old dy))
    (let ((moved (- (rvt--scroll-px win) old)))
      (rvt--update win)
      (setq rvt--step-ms (list (* 1000 (- t1 t0)) (* 1000 (- (float-time) t1))
                               (- rvt--starts-set s0)))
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
          (let ((t2 (float-time)))
            (when (or keep-y (/= y yc))
              (goto-char (rvt--pos-at-screen-y yc x)))
            (setq rvt--step-ms (append rvt--step-ms
                                       (list (* 1000 (- (float-time) t2))))))
          (rvt--note "scroll-view dy=%d moved=%d: pt %d -> %d (page %d -> %d) scroll=%d valid=%d/%d  [ms: cursor-geometry %.0f, set-scroll+update %.0f (starts set %d), pos-at-y %.0f]"
                     dy moved pt (point)
                     (pagination-page-at rvt--table pt)
                     (pagination-page-at rvt--table (point))
                     (rvt--scroll-px win)
                     (pagination-valid rvt--table)
                     (pagination-count rvt--table)
                     (nth 0 rvt--step-ms) (nth 1 rvt--step-ms)
                     (nth 2 rvt--step-ms) (or (nth 3 rvt--step-ms) 0.0)))))))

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
               (not (rvt--lazy-p))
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
  "Non-nil if WIN is one of the page windows or a footnote window."
  (cl-some (lambda (s)
             (or (eq win (frame-root-window (aref s 0)))
                 (let ((nf (and (> (length s) 6) (aref s 6))))
                   (and (frame-live-p nf) (eq win (frame-root-window nf))))))
           rvt--pool))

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

(defun rvt--diag-window (w)
  "Return report lines comparing three ways of finding the last rows of W.
For the last six entries of `window-lines-pixel-dimensions' (bottom y of a
row): the position `posn-at-x-y' finds 2 px above that bottom (inside the
row), and the start of that row as `vertical-motion' counts rows from the
window start.  They should agree row by row; where they stop agreeing
the row heights and the row counts differ.  Also the pixel size of the
whole text from window start to window end, and the visibility of
the window end."
  (condition-case err
      (let* ((dims (window-lines-pixel-dimensions w))
             (skip (+ (if (> (window-tab-line-height w) 0) 1 0)
                      (if (> (window-header-line-height w) 0) 1 0)))
             (rows (nthcdr skip dims))
             (n (length rows))
             (start (window-start w))
             (buf (window-buffer w))
             (out nil))
        (cl-loop for i from (max 0 (- n 6)) below n
                 for d = (nth i rows)
                 do (push (format "row %d: bottom-y=%d posn-in-row=%S vm-start-of-row=%S"
                                  (1+ i) (cdr d)
                                  (let ((p (posn-at-x-y 0 (- (cdr d) 2) w)))
                                    (and p (posn-point p)))
                                  (with-current-buffer buf
                                    (save-excursion
                                      (goto-char start)
                                      (vertical-motion i w)
                                      (point))))
                          out))
        (format "         diag: rows listed=%d body=%d hdr=%d window-end=%S pos-visible(end)=%S\n%s"
                n (window-body-height w t) (window-header-line-height w)
                (window-end w) (pos-visible-in-window-p (window-end w) w t)
                (mapconcat (lambda (s) (concat "           " s "\n"))
                           (nreverse out) "")))
    (error (format "         diag: error %S\n" err))))

(defun rvt--diag-run (page)
  "Write every row of PAGE's window to the buffer *rvt-diag*, and show it.
Runs from an idle timer, when `window-lines-pixel-dimensions' works.  For
each row the pixel top and bottom, the position `posn-at-x-y' finds in its
middle, and the position where `vertical-motion' says the row starts."
  (let* ((w (rvt--slot-window page))
         (buf (get-buffer-create "*rvt-diag*")))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (if (not (window-live-p w))
            (insert (format "page %S has no window\n" page))
          (let* ((dims (window-lines-pixel-dimensions w))
                 (hdr (window-header-line-height w))
                 (skip (+ (if (> (window-tab-line-height w) 0) 1 0)
                          (if (> hdr 0) 1 0)))
                 (rows (nthcdr skip dims))
                 (start (window-start w))
                 (doc (window-buffer w))
                 (prev hdr)
                 (i 0))
            (insert (format "page %S table start=%S next=%S rows=%S | window start=%S end=%S body=%S hdr=%S total=%S vscroll=%S\n"
                            page (pagination-start rvt--table page)
                            (and (< (1+ page) (pagination-count rvt--table))
                                 (pagination-start rvt--table (1+ page)))
                            (pagination-rows rvt--table page)
                            start (window-end w) (window-body-height w t) hdr
                            (window-pixel-height w) (window-vscroll w t)))
            (insert (format "dims (all %d entries): %S\n" (length dims)
                            (mapcar #'cdr dims)))
            (insert "row  top  bottom  height  posn-at-mid  vm-row-start  char-count-to-next\n")
            (let ((prev-vm nil))
              (dolist (d rows)
                (let* ((bot (cdr d))
                       (mid (/ (+ prev bot) 2))
                       (p (let ((x (posn-at-x-y 0 mid w))) (and x (posn-point x))))
                       (vm (with-current-buffer doc
                             (save-excursion
                               (goto-char start)
                               (vertical-motion i w)
                               (point)))))
                  (insert (format "%3d %5d %6d %6d %10S %12S %8S%s\n"
                                  (1+ i) prev bot (- bot prev) p vm
                                  (and prev-vm (- vm prev-vm))
                                  (if (eql p vm) "" "   <-- differ")))
                  (setq prev bot prev-vm vm i (1+ i)))))
            ;; What is attached where one row of text is listed twice (or a
            ;; blank line next to the doubled one, for comparison).
            (insert "\nAt positions that two rows share, and the ones just before them:\n")
            (let ((seen nil) (last nil) (prev nil) (k 0))
              (dolist (d rows)
                (let* ((mid (/ (+ (or prev hdr) (cdr d)) 2))
                       (x (posn-at-x-y 0 mid w))
                       (p (and x (posn-point x))))
                  (when (and p last (eql p last) (not (memq p seen)))
                    (push p seen)
                    (dolist (q (list (1- p) p (1+ p)))
                      (insert
                       (with-current-buffer doc
                         (format "  row %d, pos %d char %S\n    text props: %S\n    overlays: %S\n"
                                 (1+ k) q
                                 (and (<= (point-min) q) (< q (point-max))
                                      (char-to-string (char-after q)))
                                 (cl-loop for (a b) on (text-properties-at q) by #'cddr
                                          unless (eq a 'fontified)
                                          append (list a b))
                                 (mapcar (lambda (o)
                                           (list (overlay-start o) (overlay-end o)
                                                 (overlay-properties o)))
                                         (overlays-in q (1+ q))))))))
                  (setq last p prev (cdr d) k (1+ k)))))))
        (goto-char (point-min))
        (special-mode)))
    (pop-to-buffer buf)))

(defun rvt-diag ()
  "Show, in *rvt-diag*, every row of the window of the page at point.
The rows are read from an idle timer, so the buffer appears after a
moment.  For finding out why `posn-at-x-y' and `vertical-motion' disagree."
  (interactive)
  (let ((page (pagination-page-at rvt--table
                                  (with-current-buffer rvt--doc (point)))))
    (run-with-idle-timer 0.4 nil #'rvt--diag-run page)
    (message "rvt-diag: page %d, wait a moment" page)))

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
                (format "accuracy: %s\n" (rvt-accuracy-string))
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
                        (plist-get (pagination-snapshot rvt--table) :starts))
                ;; TEMPORARY: the learned row heights, read in the document
                ;; buffer (M-: in the viewer may run in another buffer).
                (if (buffer-live-p rvt--doc)
                    (with-current-buffer rvt--doc
                      (format "learned heights (in %s): %d signatures, gen %d, stats %S\n"
                              (buffer-name)
                              (if pagination-heights--sigs
                                  (hash-table-count pagination-heights--sigs) 0)
                              pagination-heights--sig-gen
                              pagination-heights--stats))
                  ""))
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
              (let* ((p (aref s 1))
                     (rows (ignore-errors (face-extra--observe-read-window w))))
                (insert
                 (format "         table start=%S next=%S | window start=%S end=%S point=%S vscroll=%S cursor-type=%S | whole rows read=%S end=%S bottom=%S\n"
                         (pagination-start rvt--table p)
                         (and (< (1+ p) (pagination-count rvt--table))
                              (pagination-start rvt--table (1+ p)))
                         (window-start w) (window-end w) (window-point w)
                         (window-vscroll w t) (window-cursor-type w)
                         (and rows (face-extra-rows-count rows))
                         (and rows (face-extra-rows-end rows))
                         (and rows (face-extra-rows-height rows)))))
              (insert (rvt--diag-window w))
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
        (insert (format "\nproperty-only changes ignored by the page table: %d\n"
                        rvt--prop-changes))
        (insert (format "\nmeasuring frame: on=%S live=%S; outcomes %s; %.0f ms per fit; last error %S\n"
                        rvt-measure-frame (frame-live-p rvt--mf)
                        (let (l)
                          (maphash (lambda (k v) (push (format "%s=%d" k v) l))
                                   rvt--mf-stats)
                          (if l (mapconcat #'identity (sort l #'string<) " ")
                            "none"))
                        (let ((n (gethash 'fit rvt--mf-stats 0)))
                          (if (zerop n) 0 (/ (* 1000 rvt--mf-secs) n)))
                        rvt--mf-last-error))
        (let ((n (gethash 'fit rvt--mf-stats 0)))
          (insert (format "\nrows-down end: %.1f ms per fit narrowed, %.1f ms plain (both run every fit); agree %d, differ %d%s\n"
                          (if (zerop n) 0 (/ (* 1000 (nth 0 rvt--mf-rows-secs)) n))
                          (if (zerop n) 0 (/ (* 1000 (nth 1 rvt--mf-rows-secs)) n))
                          (gethash 'rows-agree rvt--mf-stats 0)
                          (gethash 'rows-differ rvt--mf-stats 0)
                          (if rvt--mf-rows-diffs
                              (format "; differences (from n narrowed plain slack): %S"
                                      rvt--mf-rows-diffs)
                            ""))))
        (insert "\nend candidates vs the exact reading (sampled; newest first):\n")
        (dolist (d rvt--mf-diag)
          (insert (format "  from=%S n=%S/%S h=%S/%S exact-end=%S | slack=%S narrowed=%S rows-down=%S narrowed-rows-down=%S below-last-row=%S | y=%S posn=%S\n"
                          (plist-get d :from) (plist-get d :n) (plist-get d :n2)
                          (plist-get d :h) (plist-get d :h2) (plist-get d :end2)
                          (plist-get d :end) (plist-get d :nvm)
                          (plist-get d :vm-n) (plist-get d :nvm-n)
                          (plist-get d :below)
                          (plist-get d :y) (plist-get d :posn))))
        (insert (format "\nreads refused (end of the whole rows not established): %d; last ones:\n"
                        face-extra--observe-refusal-count))
        (let ((now (float-time)))
          (dolist (e face-extra--observe-refusals)
            (insert (format "%7.2f  n=%S y=%S window-start=%S window-end=%S position-at-y=%S vertical-motion=%S\n"
                            (- now (plist-get e :time)) (plist-get e :n)
                            (plist-get e :y) (plist-get e :start)
                            (plist-get e :we) (plist-get e :posn)
                            (plist-get e :vm)))))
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
                            (plist-get e :body) (plist-get e :valid)))
            (when (plist-get e :slack)
              (insert (format "         slack read: %S\n" (plist-get e :slack))))))
        (insert (format "\nheight-cache clears (newest first, seconds ago):\n"))
        (let ((now (float-time)))
          (dolist (e rvt--clear-log)
            (insert (format "%7.2f  %s\n" (- now (car e)) (cdr e)))))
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

;;;; Trace of the start (why the first fits are off)

(defcustom rvt-trace nil
  "Non-nil: record what happens to the stamps while `rvt-mode' starts.
Logged in `rvt--trace-log' (show it with `M-x rvt-trace-show'): the
number of justified spaces in the document at key points, and every
call of the functions that discard or schedule stamps
\(`rvt--trace-functions') with the functions that called them.  Takes effect
when `rvt-mode' is turned on."
  :type 'boolean :group 'rvt)

(defconst rvt--trace-functions
  '(font-lock-flush face-extra--invalidate-cache face-extra-bump-layout-gen
    face-extra-vline-invalidate face-extra--schedule-pass3-flush rvt--relayout)
  "Functions logged by the trace.")

(defvar rvt--trace-log nil "Trace entries, newest first (see `rvt-trace').")
(defvar rvt--trace-t0 0.0 "Time of the start of the trace.")

(defun rvt--stamp-count ()
  "Return the number of justified spaces in the document."
  (if (buffer-live-p rvt--doc)
      (with-current-buffer rvt--doc
        (save-restriction
          (widen)
          (let ((n 0) (pos (point-min)))
            (while (< pos (point-max))
              (when (get-text-property pos 'text-align--justify-space)
                (cl-incf n))
              (setq pos (next-single-property-change
                         pos 'text-align--justify-space nil (point-max))))
            n)))
    0))

(defvar rvt--snap-a nil
  "Snapshot of the justification stamps (see `rvt--stamp-snapshot') taken
when the first pagination completed with `rvt-trace' on.")

(defun rvt--stamp-snapshot ()
  "Return a hash table: position of each justified space -> (EXTRA . DISPLAY)."
  (let ((h (make-hash-table)))
    (when (buffer-live-p rvt--doc)
      (with-current-buffer rvt--doc
        (save-restriction
          (widen)
          (let ((pos (point-min)))
            (while (< pos (point-max))
              (let ((v (get-text-property pos 'text-align--justify-space)))
                (when v
                  (puthash pos (cons v (get-text-property pos 'display)) h)))
              (setq pos (next-single-property-change
                         pos 'text-align--justify-space nil (point-max))))))))
    h))

(defun rvt--stamp-compare (a b)
  "Return a list of strings describing how stamp snapshots A and B differ."
  (let ((only-a 0) (only-b 0) (diff 0) (same 0) samples pages)
    (maphash
     (lambda (pos va)
       (let ((vb (gethash pos b 'none)))
         (cond ((eq vb 'none) (cl-incf only-a)
                (when (< (length samples) 10) (push (list pos 'only-first va) samples)))
               ((equal va vb) (cl-incf same))
               (t (cl-incf diff)
                  (when (< (length samples) 10) (push (list pos va vb) samples))))
         (when (and (not (equal va vb)) rvt--table)
           (cl-pushnew (pagination-page-at rvt--table pos) pages))))
     a)
    (maphash (lambda (pos _) (unless (gethash pos a) (cl-incf only-b))) b)
    (cons (format "stamps: first %d, later %d; same %d, value differs %d, only in first %d, only in later %d; pages with a difference: %d %S"
                  (hash-table-count a) (hash-table-count b) same diff only-a only-b
                  (length pages) (seq-take (sort (copy-sequence pages) #'<) 25))
          (mapcar (lambda (s)
                    (format "  at %d (page %S) %S  text %S" (car s)
                            (and rvt--table (pagination-page-at rvt--table (car s)))
                            (cdr s)
                            (with-current-buffer rvt--doc
                              (buffer-substring-no-properties
                               (max (point-min) (- (car s) 15))
                               (min (point-max) (+ (car s) 15))))))
                  (nreverse samples)))))

(defun rvt--tr (label &optional count)
  "Log LABEL in the trace when `rvt-trace' is on; with COUNT also the stamps."
  (when rvt-trace
    (push (format "%6.2f  %s%s" (- (float-time) rvt--trace-t0) label
                  (if count (format "  [justified spaces: %d]" (rvt--stamp-count)) ""))
          rvt--trace-log)))

(defvar rvt--trace-advices nil
  "Alist (FUNCTION . ADVICE) of the advice `rvt--trace-install' added.")

(defun rvt--trace-callers ()
  "Return the names of up to 8 Lisp functions on the stack, innermost first."
  (let ((names nil) (i 6) fr)
    (while (and (< (length names) 8) (< i 60)
                (setq fr (backtrace-frame i)))
      (let ((f (nth 1 fr)))
        (when (and (symbolp f) f
                   (not (memq f '(apply funcall funcall-interactively
                                  call-interactively format rvt--tr progn if
                                  let let* when unless cond and or
                                  save-current-buffer save-excursion
                                  with-current-buffer prog1 condition-case
                                  dolist dotimes while
                                  rvt--trace-callers)))
                   (not (eq f (car names))))
          (push f names)))
      (cl-incf i))
    (nreverse names)))

(defun rvt--trace-install ()
  "Advise `rvt--trace-functions' to log their calls, when `rvt-trace' is on."
  (rvt--trace-remove)
  (when rvt-trace
    (dolist (fn rvt--trace-functions)
      (when (fboundp fn)
        (let ((name fn))
          (let ((adv (lambda (orig &rest args)
                       (when rvt-trace
                         (rvt--tr (format "%s <- %S" name (rvt--trace-callers))))
                       (apply orig args))))
            (advice-add fn :around adv)
            (push (cons fn adv) rvt--trace-advices)))))))

(defun rvt--trace-remove ()
  "Remove the trace advice."
  (dolist (a rvt--trace-advices) (advice-remove (car a) (cdr a)))
  (setq rvt--trace-advices nil))

(defun rvt-trace-show ()
  "Show the trace of the last start in a buffer."
  (interactive)
  (with-current-buffer (get-buffer-create "*rvt-trace*")
    (erase-buffer)
    (insert (mapconcat #'identity (reverse rvt--trace-log) "\n") "\n")
    (goto-char (point-min)))
  (pop-to-buffer "*rvt-trace*"))

(defun rvt-compare-windows ()
  "Compare the placeholder, a page window and the measuring window; show a buffer.
Prints each one's text-area width in pixels, fringes, margins and scroll
bars, and the slack the placeholder is kept narrower by.  Then, for every
page of the table, lays out its rows with `vertical-motion' in the
placeholder and in the measuring window and counts the pages where
the row ends differ, with the first few.  Read-only."
  (interactive)
  (unless (and rvt--doc (buffer-live-p rvt--doc) rvt--table)
    (user-error "rvt-mode is not running"))
  (let* ((mf (rvt--mf-window))
         (pg (and rvt--pool (frame-root-window (aref (car rvt--pool) 0))))
         (ph rvt--placeholder)
         (out nil))
    (cl-flet ((say (fmt &rest args) (push (apply #'format fmt args) out))
              (desc (name w)
                (if (window-live-p w)
                    (format "%-11s body %d px (%d cols), total %d px, fringes %S, margins %S, scroll bar %S, frame text width %d"
                            name (window-body-width w t) (window-body-width w)
                            (window-pixel-width w) (seq-take (window-fringes w) 2)
                            (window-margins w)
                            (seq-subseq (window-scroll-bars w) 1 3)
                            (frame-text-width (window-frame w)))
                  (format "%-11s none" name))))
      (say "%s" (desc "placeholder" ph))
      (say "%s" (desc "page 0 win" pg))
      (say "%s" (desc "measuring" mf))
      (say "slack %S px (rvt--slack-px %S, rvt-placeholder-slack-px %S); rvt--width %S"
           (rvt--slack) rvt--slack-px rvt-placeholder-slack-px rvt--width)
      (when (and (window-live-p ph) (window-live-p mf))
        (with-current-buffer rvt--doc
          (let ((bad nil) (npages (pagination-valid rvt--table)))
            (save-excursion
              (dotimes (i npages)
                (let* ((beg (pagination-start rvt--table i))
                       (n (max 1 (pagination-rows rvt--table i)))
                       (ends (lambda (win)
                               (goto-char beg)
                               (cl-loop repeat n
                                        collect (progn (vertical-motion 1 win)
                                                       (point))))))
                  (let ((a (funcall ends ph)) (b (funcall ends mf)))
                    (unless (equal a b)
                      (push (list i beg (cl-loop for x in a for y in b for k from 0
                                                 when (/= x y) return (list k x y)))
                            bad))))))
            (say "pages whose rows break differently in the placeholder and the measuring window: %d of %d"
                 (length bad) npages)
            (dolist (b (seq-take (nreverse bad) 10))
              (say "  page %d start %d first difference (row placeholder measuring) %S"
                   (nth 0 b) (nth 1 b) (nth 2 b)))))))
    (with-current-buffer (get-buffer-create "*rvt-compare*")
      (erase-buffer)
      (insert (mapconcat #'identity (nreverse out) "\n") "\n")
      (goto-char (point-min)))
    (pop-to-buffer "*rvt-compare*")))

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
  (let ((tick (buffer-chars-modified-tick)))
    (if (eql tick rvt--chars-tick)
        ;; Only text properties changed (stamps, reveals, folds): the
        ;; characters, and so the pages, are as they were.
        (cl-incf rvt--prop-changes)
      (setq rvt--chars-tick tick)
      (when (rvt--footnotes-on-p)
        (face-extra-observe-request 'rvt-notes rvt--doc))
      (when (and rvt--table rvt--pool)
        (let* ((v (pagination-valid rvt--table))
               (p (pagination-after-change rvt--table beg end len))
               (l rvt-lookahead-pages))
          (rvt--note "text change %d..%d (%d replaced): edit page %S, valid %d -> %d"
                     beg end len p v (pagination-valid rvt--table))
          (when (rvt--lazy-p)
            ;; The starts after the edit moved with the text, which is right
            ;; only if no row count changed; they are estimated again, from
            ;; the page the edit is in (or the one before it, for text
            ;; that can flow back), when Emacs is idle (`rvt--lazy-refresh').
            (let* ((ep (pagination-page-at rvt--table beg))
                   ;; Its window is sized to the page's old height: it
                   ;; could not show a row the edit made room for.
                   (_ (pagination-forget-metrics rvt--table ep))
                   (ep (if (and (> ep 0)
                                (< (- beg (pagination-start rvt--table ep))
                                   pagination--backflow-chars))
                           (1- ep)
                         ep)))
              (setq rvt--lazy-dirty (min ep (or rvt--lazy-dirty ep)))))
          (when p
            (setq rvt--edit-target
                  (max rvt--edit-target
                       (if (eq l t) most-positive-fixnum (+ p 2 l)))))))
      (when (timerp rvt--timer) (cancel-timer rvt--timer))
      (setq rvt--timer nil)
      (when (timerp rvt--settle-timer) (cancel-timer rvt--settle-timer))
      (setq rvt--settle-timer nil)
      (rvt--schedule rvt-repaginate-delay))))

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
  "Start the recycler-view prototype on the current (Org) buffer.
Runs with `gc-cons-threshold' raised to `rvt-start-gc-threshold'."
  (let ((gc-cons-threshold (max gc-cons-threshold rvt-start-gc-threshold)))
    (rvt--start-1)))

(defun rvt--start-1 ()
  "Do the work of `rvt--start'."
  (rvt--stop)
  (setq rvt--trace-log nil rvt--trace-t0 (float-time))
  (rvt--trace-install)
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
                 collect (vector (rvt--make-page-frame) nil nil nil nil nil nil nil)))
  ;; Strips are created after the pages so they start out above them.
  (when rvt-strips
    (setq rvt--header (rvt--make-chrome " *rvt-header*")
          rvt--footer (rvt--make-chrome " *rvt-footer*")))
  (rvt--modeline-install)
  (setq rvt--narrow-calls 0 rvt--narrow-checks 0 rvt--narrow-diffs 0
        rvt--vis-hi 0)
  (clrhash rvt--mf-stats)
  (setq rvt--mf-secs 0.0 rvt--mf-key nil rvt--mf-last-error nil
        rvt--mf-fit-n 0 rvt--mf-diag nil rvt--mf-rows-diffs nil
        rvt--mf-rows-secs (list 0.0 0.0)
        rvt--prop-changes 0)
  (clrhash rvt--first-seen)
  (with-current-buffer rvt--doc
    (setq rvt--chars-tick (buffer-chars-modified-tick)))
  (with-current-buffer rvt--doc
    (pagination-mode 1)
    (setq pagination-windows-function #'rvt--page-windows)
    (add-hook 'pagination-observed-hook #'rvt--on-observed nil t)
    (when (rvt--heights-on-p)
      (pagination-heights-enable)
      (when rvt-footnote-zones
        ;; `org-footnote-extra''s "*paragraph*" strategy puts new
        ;; definitions after their paragraph; the notes of a page come from
        ;; the trailing section, so Org's own strategy is used meanwhile.
        (when (equal org-footnote-section "*paragraph*")
          (setq rvt--fn-section-was (cons (local-variable-p 'org-footnote-section)
                                          org-footnote-section))
          (setq-local org-footnote-section "Footnotes")))
      (when (and rvt-footnote-zones rvt-estimate-pagination rvt-measure-frame)
        (pagination-footnotes-enable))
      (setq pagination-estimate-function #'rvt--heights-estimate)
      (add-hook 'pagination-rows-read-functions #'rvt--heights-on-rows nil t)))
  (setq rvt--table (pagination-table rvt--doc))
  (pagination-set-lazy rvt--table (and rvt-estimate-pagination
                                       rvt-measure-frame t))
  (dolist (f rvt--reveal-functions)
    (when (fboundp f) (advice-add f :around #'rvt--no-reveal)))
  (let ((t0 (float-time)))
    (rvt--unreveal)
    ;; The placeholder must have its final width BEFORE the pre-pass:
    ;; `rvt--match-placeholder' (here) narrows it and, on a change, discards
    ;; all justification.  Done after the pre-pass (as it was) the whole
    ;; document was stamped for the placeholder's old, wider text area and
    ;; then thrown away, the pre-pass's seconds were wasted, and the first
    ;; fits ran on text being restamped (read in the code; the start's
    ;; table was measured to be bad where a later `rvt-refresh' was good).
    (rvt--tr "before prepare-geometry" t)
    (rvt--prepare-geometry)
    (rvt--tr "after prepare-geometry" t)
    (rvt--prefontify)
    (rvt--tr "after prefontify" t)
    (if (rvt--lazy-p)
        (progn
          (rvt--paginate-estimated)
          (rvt--tr "after estimated pagination" t))
      (rvt--paginate-initial)
      (rvt--tr "after initial pages" t)
      ;; The page holding point must be exact before it is shown.
      (rvt--paginate-to rvt--start-pos)
      (rvt--tr "after paginate-to" t))
    (setq rvt--initial-secs (- (float-time) t0)))
  (setq rvt--full-pass (and rvt-paginate-all-on-start
                            (not (rvt--lazy-p))
                            (not (pagination-complete-p rvt--table)))
        rvt--verify-pending t)
  (rvt--build-host)
  (setq rvt--emulation-alist `((rvt-doc-mode . ,(rvt--make-doc-map))))
  (with-current-buffer rvt--doc
    (rvt-doc-mode 1)
    (setq rvt-mode t)
    (add-hook 'kill-buffer-hook #'rvt--on-kill-buffer nil t)
    (add-hook 'after-change-functions #'rvt--after-change nil t)
    (add-hook 'post-command-hook #'rvt--follow nil t)
    (add-hook 'post-command-hook #'rvt--zoom-check nil t)
    (add-hook 'text-scale-mode-hook #'rvt--zoom-check nil t))
  (setq rvt--zoom-applied (rvt--zoom))
  (setq rvt--follow-state nil rvt--follow-page nil rvt--heals nil
        rvt--need-pos nil rvt--swallow-up nil)
  (dolist (f rvt--evil-goto-commands)
    (when (fboundp f) (advice-add f :around #'rvt--evil-goto)))
  (add-to-list 'emulation-mode-map-alists 'rvt--emulation-alist)
  (dolist (f rvt--pass3-entry-points)
    (when (fboundp f) (advice-add f :around #'rvt--in-placeholder)))
  (advice-add 'pagination-observe-fit :before #'rvt--note-prediction)
  (advice-add 'pagination-heights-clear-caches :before #'rvt--note-cache-clear)
  (add-hook 'pre-redisplay-functions #'rvt--pre-redisplay)
  (add-hook 'delete-frame-functions #'rvt--on-delete-frame)
  (add-hook 'window-size-change-functions #'rvt--on-window-change)
  (add-hook 'window-configuration-change-hook #'rvt--on-window-change)
  (add-hook 'window-selection-change-functions #'rvt--on-select)
  ;; First in the lists: before `rvt--follow' reads the selection.
  (setq rvt--switches-ignored 0 rvt--on-command-times nil
        rvt--reclaim-paused-until 0.0)
  (advice-add 'handle-switch-frame :around #'rvt--ignore-switch-to-ours)
  (add-hook 'pre-command-hook #'rvt--on-pre-command -90)
  (add-hook 'post-command-hook #'rvt--on-post-command -90)
  (with-current-buffer rvt--doc
    (add-hook 'post-command-hook #'rvt--on-post-command -90 t))
  (add-to-list 'display-buffer-alist rvt--display-entry)
  (make-frame-visible rvt--viewer)
  (rvt--show-point rvt--start-pos)
  (let ((fitted (cl-remove 0 (plist-get (pagination-snapshot rvt--table)
                                        :lines))))
    (message "rvt: %s%d pages (%d exact, %.1f s, of which %.1f s fontifying); sheet %d x %d px (margins %d top, %d bottom; text %d; zoom %.2f; rvt-page-height-px=%S); lines per page %d..%d; pitch %d px (%d host lines of %d px)"
             (if (pagination-complete-p rvt--table) "" "~")
             (pagination-count rvt--table)
             (cond ((pagination-complete-p rvt--table)
                    (pagination-count rvt--table))
                   ((rvt--lazy-p) 0)
                   (t (1- (pagination-valid rvt--table))))
             rvt--initial-secs rvt--prefontify-secs
             rvt--width (rvt--max-h)
             rvt--margin-top rvt--margin-bottom rvt--page-px (rvt--zoom)
             rvt-page-height-px
             (apply #'min (or fitted '(0)))
             (apply #'max (or fitted '(0)))
             (rvt--pitch) (rvt--k) rvt-host-line-px)))

(defun rvt--stop ()
  "Tear down the prototype: frames, host buffer, hooks."
  (rvt--trace-remove)
  (dolist (f rvt--reveal-functions)
    (when (fboundp f) (advice-remove f #'rvt--no-reveal)))
  (dolist (f rvt--pass3-entry-points)
    (when (fboundp f) (advice-remove f #'rvt--in-placeholder)))
  (dolist (f rvt--evil-goto-commands)
    (when (fboundp f) (advice-remove f #'rvt--evil-goto)))
  (advice-remove 'pagination-observe-fit #'rvt--note-prediction)
  (advice-remove 'pagination-heights-clear-caches #'rvt--note-cache-clear)
  (remove-hook 'pre-redisplay-functions #'rvt--pre-redisplay)
  (remove-hook 'delete-frame-functions #'rvt--on-delete-frame)
  (remove-hook 'window-size-change-functions #'rvt--on-window-change)
  (remove-hook 'window-configuration-change-hook #'rvt--on-window-change)
  (remove-hook 'window-selection-change-functions #'rvt--on-select)
  (advice-remove 'handle-switch-frame #'rvt--ignore-switch-to-ours)
  (remove-hook 'pre-command-hook #'rvt--on-pre-command)
  (remove-hook 'post-command-hook #'rvt--on-post-command)
  (setq display-buffer-alist (delete rvt--display-entry display-buffer-alist))
  (when (timerp rvt--reclaim-timer) (cancel-timer rvt--reclaim-timer))
  (setq rvt--reclaim-timer nil)
  (when (timerp rvt--zoom-timer) (cancel-timer rvt--zoom-timer))
  (setq rvt--zoom-timer nil)
  (setq emulation-mode-map-alists
        (delq 'rvt--emulation-alist emulation-mode-map-alists))
  (when (timerp rvt--timer) (cancel-timer rvt--timer))
  (setq rvt--timer nil)
  (when (timerp rvt--settle-timer) (cancel-timer rvt--settle-timer))
  (setq rvt--settle-timer nil)
  (when (timerp rvt--verify-timer) (cancel-timer rvt--verify-timer))
  (setq rvt--verify-timer nil)
  (when (timerp rvt--heights-timer) (cancel-timer rvt--heights-timer))
  (setq rvt--heights-timer nil)
  (when (timerp rvt--lazy-timer) (cancel-timer rvt--lazy-timer))
  (setq rvt--lazy-timer nil)
  (when (timerp rvt--lazy-verify-timer) (cancel-timer rvt--lazy-verify-timer))
  (setq rvt--lazy-verify-timer nil rvt--lazy-verifies nil)
  (when rvt--table (pagination-set-anchor rvt--table nil))
  (rvt--modeline-remove)
  (when (buffer-live-p rvt--doc)
    (with-current-buffer rvt--doc
      (remove-hook 'pagination-observed-hook #'rvt--on-observed t)
      (remove-hook 'pagination-rows-read-functions #'rvt--heights-on-rows t)
      (pagination-footnotes-disable)
      (when rvt--fn-section-was
        (if (car rvt--fn-section-was)
            (setq-local org-footnote-section (cdr rvt--fn-section-was))
          (kill-local-variable 'org-footnote-section))
        (setq rvt--fn-section-was nil))
      (when pagination-estimate-function
        (setq pagination-estimate-function nil)
        (pagination-heights-disable))
      (setq pagination-windows-function nil)
      (pagination-mode -1)
      (remove-hook 'after-change-functions #'rvt--after-change t)
      (remove-hook 'kill-buffer-hook #'rvt--on-kill-buffer t)
      (remove-hook 'post-command-hook #'rvt--follow t)
      (remove-hook 'post-command-hook #'rvt--zoom-check t)
      (remove-hook 'text-scale-mode-hook #'rvt--zoom-check t)
      (remove-hook 'post-command-hook #'rvt--on-post-command t)
      (when rvt--cursor-was
        (if (car rvt--cursor-was)
            (setq-local cursor-in-non-selected-windows (cdr rvt--cursor-was))
          (kill-local-variable 'cursor-in-non-selected-windows)))
      (setq rvt--cursor-was nil)
      (rvt--cursor-ov-delete)
      (rvt--mask-clear)
      (rvt--fn-blank-clear)
      (setq rvt-mode nil)
      (rvt-doc-mode -1)))
  (dolist (s rvt--pool)
    (when (and (> (length s) 6) (frame-live-p (aref s 6)))
      (delete-frame (aref s 6) t))
    (when (frame-live-p (aref s 0)) (delete-frame (aref s 0) t)))
  (when (frame-live-p rvt--mf) (delete-frame rvt--mf t))
  (setq rvt--mf nil rvt--mf-key nil)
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
  ;; The frames that had the input focus are gone; give it to the user's
  ;; window, now and once more when the window system has settled (without
  ;; this Emacs was seen to ignore keys until a motion key was pressed).
  (when (window-live-p rvt--placeholder)
    (let ((main (window-frame rvt--placeholder)))
      (select-frame-set-input-focus main)
      (select-window rvt--placeholder)
      (run-with-timer 0.1 nil
                      (lambda ()
                        (when (frame-live-p main)
                          (select-frame-set-input-focus main))))))
  (setq rvt--pool nil rvt--viewer nil rvt--host nil
        rvt--header nil rvt--footer nil
        rvt--placeholder nil rvt--viewer-geom nil rvt--margins nil
        rvt--doc nil rvt--table nil
        rvt--edit-target 0 rvt--full-pass nil rvt--lazy-dirty nil))

(provide 'recycler-test)
;;; recycler-test.el ends here
