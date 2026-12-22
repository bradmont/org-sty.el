;;; org-cite-appear.el --- Render org-cite references as (Author, Year) -*- lexical-binding: t; -*-

;; Author: Brad
;; Keywords: org, bib, convenience
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (cl-lib "0.5") (org "9.6"))
;; URL: https://github.com/bradmont/org-sty.el

;;; Commentary:

;; Hides the raw `[cite:@key]' syntax in Org buffers and replaces each
;; citation with a formatted display string such as "(Smith, 2020)" or
;; "(Smith & Jones, 2019; Brown, 2021, p. 14)".  The raw markup is
;; revealed when point enters the citation region and a non-motion
;; command is issued there (RET, C-c C-c, typing, or backspace).
;;
;; Architecture
;; ------------
;;
;; OVERLAYS own their entire lifecycle -- font-lock / jit-lock is
;; deliberately not involved.  Each `[cite:...]' span is covered by a
;; single persistent overlay carrying only a `display' property (no
;; `invisible' text property); the raw buffer text is still present
;; and point can enter the region normally.
;;
;; LIFECYCLE
;;   Mode enable   : `re-search-forward' full buffer; one overlay per
;;                   citation; every new overlay is marked as pending
;;                   (`org-cite-appear--needs-format' = t) with an
;;                   ellipsis placeholder.
;;   after-change  : delete any of our overlays touching the changed
;;                   region; re-scan the extended region; mark new
;;                   overlays pending; trigger formatter.
;;   Idle formatter: processes ONE pending overlay per timer firing,
;;                   then schedules itself again if more remain.  This
;;                   amortises the citar lookup cost across idle time
;;                   rather than blocking for the whole document.
;;   Mode disable  : cancel timer; delete all overlays; remove hooks.
;;
;; REVEAL / RE-HIDE
;;   Motion keys (arrows, mouse-1, etc.) do NOT reveal.  Reveal is
;;   triggered by specific commands only:
;;
;;   pre-command-hook  : if point is inside a citation overlay and the
;;                       incoming command is `self-insert-command' or
;;                       `delete-backward-char', reveal the overlay and
;;                       reposition point to just before the closing `]'
;;                       before the command executes.  This means typed
;;                       characters are appended before `]'; backspace
;;                       deletes the last citation character, never `]'.
;;
;;   Overlay keymap    : each overlay carries a sparse keymap active
;;                       when point is inside it:
;;                         RET, C-c C-c  -- reveal at point
;;                         mouse-2       -- edit whole [cite:...] in
;;                                          the minibuffer
;;
;;   post-command-hook : if a citation is currently revealed and point
;;                       has left its region, re-apply the display
;;                       string and clear state.
;;
;; LOCATORS (page numbers etc.)
;;   Org-cite per-reference suffixes, e.g. `[cite:@smith2020, p. 42]',
;;   are extracted from the raw overlay text by regex.  The locator
;;   appears after the key and before `;' or `]'; leading comma/space
;;   is stripped.  Formatted as "(Smith, 2020, p. 42)".
;;
;; CITAR ACTIVATION SUPPRESSION
;;   `citar-org-cite-basic-activate' stamps O(citation_length) face
;;   fragments on every jit-lock cycle.  When
;;   `org-cite-appear-suppress-citar-activation' is non-nil (default),
;;   an advice on that function skips it in buffers where this mode is
;;   active, since its output lands on non-rendered hidden text anyway.
;;   A `help-echo' on our overlay replaces the tooltip.
;;
;; Usage:
;;   (add-hook 'org-mode-hook #'org-cite-appear-mode)
;;   ;; or from an org-sty-alist :eval form:
;;   (:eval (org-cite-appear-mode 1))

;;; Code:

(require 'cl-lib)
(require 'org)
(require 'org-element)
(require 'oc)

(defgroup org-cite-appear nil
  "Render org-cite references as formatted display strings."
  :group 'org)


;;; ----------------------------------------------------------------
;;; Faces and customisation
;;; ----------------------------------------------------------------

(defface org-cite-appear
  '((t :inherit org-cite))
  "Face applied to the rendered citation display string."
  :group 'org-cite-appear)

(defcustom org-cite-appear-format-function
  #'org-cite-appear--format-default
  "Function to format a citation into a display string.

Called with one argument: a list of (KEY . LOCATOR) cons cells,
where KEY is a cite-key string and LOCATOR is the per-reference
suffix string (e.g. \"p. 42\"), or nil if absent.

Must return a propertized or plain string.  The default produces
\"(Author, Year)\" or \"(Author, Year, p. N)\" strings."
  :group 'org-cite-appear
  :type 'function)

(defcustom org-cite-appear-format-inter-cite-delay 0.2
  "Seconds between formatting individual citations during idle.
Each idle timer invocation formats one citation, then schedules
the next after this delay.  Keeps the UI responsive when a
document has many citations."
  :group 'org-cite-appear
  :type 'number)

(defcustom org-cite-appear-suppress-citar-activation t
  "When non-nil, skip `citar-org-cite-basic-activate' in buffers
where `org-cite-appear-mode' is active.

That function stamps per-key face fragments on every jit-lock
cycle; in org-cite-appear buffers those fragments land on text
that is visually replaced by our overlay and are never rendered.
Suppressing it removes nearly all remaining jit-lock cost for
cite-containing paragraphs.

Set to nil to re-enable citar activation, e.g. if you rely on
its per-key `help-echo' tooltips (though org-cite-appear sets its
own `help-echo' on the overlay)."
  :group 'org-cite-appear
  :type 'boolean)


;;; ----------------------------------------------------------------
;;; Internal constants and buffer-local state
;;; ----------------------------------------------------------------

(defconst org-cite-appear--cite-open-re
  "\\[cite"
  "Regex matching the opening of an org-cite citation.
The full span is located by `org-cite-appear--find-end', which
tracks bracket depth to handle `]' characters inside affixes.")

(defconst org-cite-appear--hidden-prop 'org-cite-appear--hidden
  "Overlay property used as sentinel for overlays placed by this mode.")

(defconst org-cite-appear--needs-format-prop 'org-cite-appear--needs-format
  "Overlay property: non-nil means display is still a placeholder.")

;; Properties used to link sub-overlays to their sentinel and vice versa.
(defconst org-cite-appear--type-prop     'org-cite-appear--type
  "Overlay property: `open', `key', or `close' on sub-overlays; nil on sentinel.")
(defconst org-cite-appear--sentinel-prop 'org-cite-appear--sentinel
  "Overlay property on sub-overlays: points back to the sentinel overlay.")
(defconst org-cite-appear--subs-prop     'org-cite-appear--subs
  "Overlay property on sentinels: ordered list (open-ov key-ov... close-ov).")
(defconst org-cite-appear--key-prop      'org-cite-appear--key
  "Overlay property on key sub-overlays: the bare key string (no `@').")

;; Forward declaration: `define-minor-mode' generates this variable, but it
;; is referenced in functions above the `define-minor-mode' form.
(defvar org-cite-appear-mode)

;; Matches @KEY followed by optional suffix up to ; or ].
;; Group 1 = bare key (no @).
;; Group 2 = raw suffix text (may be empty).
(defconst org-cite-appear--ref-re
  "@\\([^][ \t\n;,@]+\\)\\([^];]*\\)"
  "Extract (key . raw-suffix) pairs from a raw citation string.")

(defcustom org-cite-appear-new-cite-delay 1.0
  "Idle seconds before folding a newly inserted citation.
After `org-cite-insert' (or manually completing a `[cite:...]' tag),
this delay keeps the raw markup visible so the user can add a locator
\(e.g. \", p. 42\") before the citation is folded.  The timer is an
idle timer, so it fires only after the user pauses for this long."
  :group 'org-cite-appear
  :type 'number)

(defcustom org-cite-appear-format-backoff-delay 3.0
  "Idle seconds to wait before retrying when citar has not yet loaded its cache.
On a fresh Emacs session citar may not have parsed the bibliography by the
time the initial idle formatter fires (after
`org-cite-appear-format-inter-cite-delay', 0.2 s).  When citar is loaded but
`citar-get-entry' returns nil for a key, all pending sentinels are re-queued
and the formatter waits this many seconds before trying again.  Retries
continue at this interval until the bibliography cache is populated."
  :group 'org-cite-appear
  :type 'number)

(defvar-local org-cite-appear--format-timer nil
  "Pending idle format timer, or nil.")

(defvar-local org-cite-appear--backoff-timer nil
  "Pending idle backoff-retry timer, or nil.
Scheduled when citar is loaded but its bibliography cache has not yet been
populated (citar-get-entry returns nil for a key).  Fires after
`org-cite-appear-format-backoff-delay' seconds and re-runs the pending queue.")

(defvar-local org-cite-appear--new-cite-timer nil
  "Idle timer for folding newly inserted citations, or nil.")

(defvar-local org-cite-appear--new-cite-regions nil
  "List of (BEG . END) line regions that may contain new unfolded citations.
Populated by `org-cite-appear--after-change' when a new `[cite...]'
completion is detected; processed by `org-cite-appear--fold-new-cites'
after `org-cite-appear-new-cite-delay' seconds of idle time.")

(defvar-local org-cite-appear--pending nil
  "Queue of overlays awaiting idle formatting.
Overlays are pushed here when created by `org-cite-appear--make-overlay'
and popped one at a time by `org-cite-appear--format-one'.  Entries
whose `overlay-buffer' is nil (deleted by an edit) are silently
skipped when encountered.")

(defvar-local org-cite-appear--rehide-timer nil
  "Idle timer pending a re-hide of the currently revealed citation, or nil.
Scheduled when point leaves a citation region; cancelled if point
re-enters before the timer fires.")

(defvar-local org-cite-appear--revealed nil
  "Plist for the currently revealed citation, or nil.
Keys:
  :ov     the overlay temporarily without a `display' value
  :range  (BEG . END) for the cheap point-still-inside check")


;;; ----------------------------------------------------------------
;;; Keymap placed on each overlay
;;; ----------------------------------------------------------------

(defvar org-cite-appear--overlay-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET")     #'org-cite-appear-reveal-at-point)
    (define-key map (kbd "C-c C-c") #'org-cite-appear-reveal-at-point)
    map)
  "Keymap active on folded (display-set) org-cite-appear overlays.
Mouse-1 clicks are handled separately via `post-command-hook' to
avoid the overlay-keymap/display-property interaction that prevents
`[mouse-1]' bindings from firing reliably on display overlays.")


;;; ----------------------------------------------------------------
;;; Extracting keys and locators from raw cite text
;;; ----------------------------------------------------------------

(defun org-cite-appear--refs-in-string (s)
  "Return a list of (KEY . LOCATOR) pairs extracted from string S.
LOCATOR is nil when the reference has no suffix."
  (let (pairs)
    (with-temp-buffer
      (insert s)
      (goto-char (point-min))
      (while (re-search-forward org-cite-appear--ref-re nil t)
        (let* ((key    (match-string-no-properties 1))
               (raw    (match-string-no-properties 2))
               ;; Strip leading comma and whitespace from the suffix.
               (loc    (when raw
                         (let ((trimmed (string-trim
                                         (replace-regexp-in-string
                                          "\\`[, \t]+" "" raw))))
                           (unless (string-empty-p trimmed) trimmed)))))
          (push (cons key loc) pairs))))
    (nreverse pairs)))

(defun org-cite-appear--refs-in-region (beg end)
  "Return (KEY . LOCATOR) pairs for the citation at BEG..END."
  (org-cite-appear--refs-in-string
   (buffer-substring-no-properties beg end)))


;;; ----------------------------------------------------------------
;;; Structural scanning helpers (synchronous, no citar)
;;; ----------------------------------------------------------------

(defun org-cite-appear--find-open-end (beg)
  "Return the position just after the opening colon of citation at BEG.
Handles optional citation styles: `[cite:', `[cite/t:', `[cite/noauthor:', etc.
Returns nil when BEG does not look like a valid citation opener."
  (save-excursion
    (goto-char beg)
    (when (looking-at "\\[cite[^:]*:")
      (match-end 0))))

(defun org-cite-appear--find-key-spans (open-end close-beg)
  "Return a list of (KEY-BEG . KEY-END) cons cells for each @KEY token.
Spans cover the full `@key' token (@ included).  Scans only the region
OPEN-END to CLOSE-BEG (i.e. inside the brackets, after the colon)."
  (let (spans)
    (save-excursion
      (goto-char open-end)
      (while (re-search-forward "@\\([^][ \t\n;,@]+\\)" close-beg t)
        (push (cons (match-beginning 0) (match-end 0)) spans)))
    (nreverse spans)))

(defun org-cite-appear--delete-subs (sentinel-ov)
  "Delete all sub-overlays belonging to SENTINEL-OV and clear the subs list."
  (dolist (sub (overlay-get sentinel-ov org-cite-appear--subs-prop))
    (when (overlayp sub) (delete-overlay sub)))
  (overlay-put sentinel-ov org-cite-appear--subs-prop nil))

(defun org-cite-appear--sentinels-for-overlays (ovs)
  "Return the de-duplicated set of sentinel overlays containing OVS.
For each overlay in OVS that is a sub-overlay, follow its
`org-cite-appear--sentinel' back-pointer to find the parent sentinel.
Overlays that are already sentinels are included as-is."
  (let (sentinels)
    (dolist (ov ovs)
      (let ((s (or (overlay-get ov org-cite-appear--sentinel-prop) ov)))
        (cl-pushnew s sentinels :test #'eq)))
    sentinels))


;;; ----------------------------------------------------------------
;;; Default formatter
;;; ----------------------------------------------------------------

(defun org-cite-appear--year-for-key (key)
  "Return the year string for KEY from citar, or nil when not found.
Returns nil both when the citar cache has not yet been populated
and when the entry genuinely has no year/date/issued field.
Callers use `(or year \"?\")' so a cache-not-ready nil and a
true-missing nil both display as \"?\" — but only the latter is
stamped permanently; see `org-cite-appear--do-format'."
  (when (fboundp 'citar-get-value)
    (or (citar-get-value "year" key)
        (let ((d (citar-get-value "date" key)))
          (when (and d (>= (length d) 4)) (substring d 0 4)))
        (citar-get-value "issued" key))))

(defun org-cite-appear--author-for-key (key)
  "Return a shortened author/editor string for KEY, or nil."
  (when (fboundp 'citar-get-value)
    (let ((raw (or (citar-get-value "author" key)
                   (citar-get-value "editor" key))))
      (when raw
        (if (fboundp 'citar--shorten-names)
            (citar--shorten-names raw 2 "&")
          ;; Fallback: first surname only.
          (car (split-string raw "[, ]" t)))))))

(defun org-cite-appear--format-ref (key locator)
  "Format a single KEY + LOCATOR as \"Author\\N{NO-BREAK SPACE}Year[, locator]\".
Chicago author-date style: no comma between author and year; NBSP
prevents word-wrap from splitting the name from the year."
  (let ((author (org-cite-appear--author-for-key key))
        (year   (org-cite-appear--year-for-key key)))
    (concat (or author key)
            "\u00a0"
            (or year "?")
            (when locator (concat ", " locator)))))

(defun org-cite-appear--format-default (refs)
  "Format REFS (a list of (KEY . LOCATOR) pairs) as a citation string.
Produces e.g. \"(Smith, 2020)\" or \"(Smith, 2020, p. 3; Jones, 2019)\"."
  (propertize
   (concat "("
           (mapconcat (lambda (ref)
                        (org-cite-appear--format-ref (car ref) (cdr ref)))
                      refs "; ")
           ")")
   'face 'org-cite-appear))

(defcustom org-cite-appear-format-key-function
  #'org-cite-appear--format-key-default
  "Function to format a single citation key into a display string.
Called with two arguments: KEY (a string) and LOCATOR (always nil in
the split-overlay design — locator text remains visible in the buffer).
Must return a propertized or plain string.
Default produces \"Author,\\N{NO-BREAK SPACE}Year\"."
  :group 'org-cite-appear
  :type 'function)

(defun org-cite-appear--format-key-default (key _locator)
  "Format KEY as a propertized \"Author,\\N{NO-BREAK SPACE}Year\" display string."
  (propertize (org-cite-appear--format-ref key nil)
              'face 'org-cite-appear))

(defun org-cite-appear--key-placeholder (key)
  "Return a placeholder display string for KEY pending idle citar lookup.
Shows the author-name prefix of KEY (up to the first digit or the first
uppercase character that is not at position 0), followed by an ellipsis.
Falls back to the first three characters when KEY begins with a digit."
  (let* ((len (length key))
         ;; Find the first position that is a digit or an internal uppercase.
         (stop (cl-loop for i from 0 below len
                        when (let ((c (aref key i)))
                               (or (and (>= c ?0) (<= c ?9))
                                   (and (> i 0)
                                        (>= c ?A) (<= c ?Z))))
                        return i))
         (prefix (cond
                  ((and stop (> stop 0)) (substring key 0 stop))
                  ;; Key starts with a digit or stop=0: show first 3 chars.
                  (t (substring key 0 (min 3 len))))))
    (propertize (concat prefix "…") 'face 'org-cite-appear)))


;;; ----------------------------------------------------------------
;;; Overlay creation / deletion
;;; ----------------------------------------------------------------

(defun org-cite-appear--delete-overlays-in (beg end)
  "Delete all org-cite-appear overlays overlapping BEG..END."
  (dolist (ov (overlays-in beg end))
    (when (overlay-get ov org-cite-appear--hidden-prop)
      (delete-overlay ov))))

(defun org-cite-appear--find-end (limit)
  "Scan forward for the `]' that closes the already-opened `[cite'.
Point should be just after the `[cite' opener.  Tracks nested bracket
pairs so that `]' characters inside citation affixes (e.g. a link
`[[url][desc]]' in a common prefix) do not prematurely end the match.
Returns the position after the closing `]', or nil if LIMIT is reached."
  (let ((depth 1))
    (while (and (> depth 0)
                (re-search-forward "[][]" limit t))
      (if (eq (char-before) ?\[)
          (cl-incf depth)
        (cl-decf depth)))
    (when (zerop depth)
      (point))))

(defun org-cite-appear--make-sub (beg end type sentinel display)
  "Create a sub-overlay at BEG..END, record TYPE and back-pointer to SENTINEL.
DISPLAY is shown immediately, via `org-cite-appear--sub-show'.
Returns the new overlay."
  (let ((ov (make-overlay beg end nil t nil)))
    (overlay-put ov org-cite-appear--hidden-prop    t)
    (overlay-put ov org-cite-appear--type-prop      type)
    (overlay-put ov org-cite-appear--sentinel-prop  sentinel)
    (org-cite-appear--sub-show ov display)
    ov))

(defun org-cite-appear--can-start-line-p (sub)
  "Return non-nil when sub-overlay SUB may begin a wrapped line.
Lines wrap at whitespace, so that is the case when the character before
SUB is whitespace (or SUB is at the start of the buffer)."
  (let ((beg (overlay-start sub)))
    (with-current-buffer (overlay-buffer sub)
      (save-restriction
        (widen)
        (or (<= beg (point-min))
            (memq (char-before beg) '(?\s ?\t ?\n)))))))

(defconst org-cite-appear--text-prop 'org-cite-appear--text
  "Overlay property holding the string a sub-overlay stands for.
Kept apart from `display'/`before-string' because a sub may show
nothing itself while its neighbour shows its text (see
`org-cite-appear--sub-show').")

(defun org-cite-appear--adjacent-sub (pos type &optional ends-at)
  "Return the sub-overlay of TYPE that starts at POS, or ends at POS.
ENDS-AT non-nil selects the overlay that ends at POS."
  (cl-find-if
   (lambda (o)
     (and (overlay-get o org-cite-appear--hidden-prop)
          (eq (overlay-get o org-cite-appear--type-prop) type)
          (= pos (if ends-at (overlay-end o) (overlay-start o)))))
   (overlays-in (max (point-min) (1- pos)) (min (point-max) (1+ pos)))))

(defun org-cite-appear--sub-show (sub string)
  "Make sub-overlay SUB display STRING in place of its buffer text.

Emacs ignores `wrap-prefix' (the margin and hanging indent) on a
continuation line whose first character carries a `display'
replacement, and also on the continuation made inside a `display'
string (so a multi-author name could not wrap).  It keeps the prefix
when the buffer text is `invisible' and the string is a
`before-string'; the two render identically.  So a key sub always uses
`invisible' plus `before-string', and so do the open and close subs
when they can begin a wrapped line (`org-cite-appear--can-start-line-p').
The others use `display'.

When invisible overlays touch (`[cite:@key', `@key]'), Emacs shows only
the `before-string' of the last one of the run.  So a key sub that
directly follows the open sub shows the open sub's string as well
\(\"(\" and the key as one string), and the open sub then shows nothing.
Such a string can wrap at its spaces."
  (overlay-put sub org-cite-appear--text-prop string)
  (with-current-buffer (overlay-buffer sub)
    (pcase (overlay-get sub org-cite-appear--type-prop)
      ('key
       (let ((open (org-cite-appear--adjacent-sub (overlay-start sub) 'open t)))
	 (when open
           (overlay-put open 'display nil)
           (overlay-put open 'before-string nil)
           (overlay-put open 'invisible t)
           (setq string (concat (overlay-get open org-cite-appear--text-prop)
				string)))
	 (overlay-put sub 'display nil)
	 (overlay-put sub 'invisible t)
	 (overlay-put sub 'before-string string)))
      (type
       (cond
	((and (eq type 'open)
              (org-cite-appear--adjacent-sub (overlay-end sub) 'key))
	 (overlay-put sub 'display nil)
	 (overlay-put sub 'before-string nil)
	 (overlay-put sub 'invisible t))
	((org-cite-appear--can-start-line-p sub)
	 (overlay-put sub 'display nil)
	 (overlay-put sub 'invisible t)
	 (overlay-put sub 'before-string string))
	(t
	 (overlay-put sub 'invisible nil)
	 (overlay-put sub 'before-string nil)
	 (overlay-put sub 'display string)))))))

(defun org-cite-appear--sub-string (sub)
  "Return the string SUB stands for, or nil when it is revealed."
  (overlay-get sub org-cite-appear--text-prop))

(defun org-cite-appear--make-overlay (beg end)
  "Create a sentinel overlay at BEG..END and immediately build sub-overlays.

The sentinel (full span) carries the keymap, face, and state; it has no
`display' property of its own.  Sub-overlays handle the visual transformation
synchronously in this call (no citar needed):

  [cite[/style]:  →  `('   (open sub-overlay)
  @key            →  key-prefix… placeholder   (key sub-overlay, one per ref)
  ]               →  `)'   (close sub-overlay)

Visible buffer text between overlays (locators, semicolons, spaces) is left
untouched and editable inline.  The sentinel is pushed onto
`org-cite-appear--pending' so the idle formatter can resolve the key
placeholders to `Author,\\N{NO-BREAK SPACE}Year' strings via citar."
  (let ((sentinel (make-overlay beg end nil t nil)))
    (overlay-put sentinel org-cite-appear--hidden-prop       t)
    (overlay-put sentinel org-cite-appear--needs-format-prop t)
    (overlay-put sentinel 'face       'org-cite)
    (overlay-put sentinel 'keymap     org-cite-appear--overlay-map)
    (overlay-put sentinel 'mouse-face 'highlight)
    (overlay-put sentinel 'help-echo  "RET/C-c C-c: reveal  mouse-1: edit")
    ;; Build sub-overlays synchronously.
    (let* ((open-end  (org-cite-appear--find-open-end beg))
           (close-beg (1- end))
           ;; Guard: close-beg must be strictly greater than open-end for a
           ;; valid forward search bound; equal means empty cite interior (no
           ;; key possible); less means malformed span (treat as no open-end).
           (key-spans (when (and open-end (< open-end close-beg))
                        (org-cite-appear--find-key-spans open-end close-beg)))
           subs)
      (if (null open-end)
          ;; Malformed citation: a single fallback sub covering the interior.
          (push (org-cite-appear--make-sub
                 beg end 'open sentinel
                 (propertize "…" 'face 'org-cite-appear))
                subs)
        ;; Open: `[cite[/style]:' → `('
        (push (org-cite-appear--make-sub
               beg open-end 'open sentinel
               (propertize "(" 'face 'org-cite-appear))
              subs)
        ;; Keys: `@key' → author-prefix placeholder (one per ref)
        (dolist (span key-spans)
          (let* ((kbeg (car span))
                 (kend (cdr span))
                 (key  (buffer-substring-no-properties (1+ kbeg) kend))
                 (kv   (org-cite-appear--make-sub
                        kbeg kend 'key sentinel
                        (org-cite-appear--key-placeholder key))))
            (overlay-put kv org-cite-appear--key-prop key)
            (push kv subs)))
        ;; Close: `]' → `)'
        (push (org-cite-appear--make-sub
               close-beg end 'close sentinel
               (propertize ")" 'face 'org-cite-appear))
              subs))
      (overlay-put sentinel org-cite-appear--subs-prop (nreverse subs)))
    (push sentinel org-cite-appear--pending)
    sentinel))

(defun org-cite-appear--scan-and-create (beg end)
  "Scan BEG..END for `[cite:...]' patterns and create overlays.
Uses `org-cite-appear--find-end' to track bracket depth, so citations
whose affixes contain `]' characters (e.g. links) are bounded correctly.
Existing overlays in the region are deleted first."
  (org-cite-appear--delete-overlays-in beg end)
  (save-excursion
    (goto-char beg)
    (while (re-search-forward org-cite-appear--cite-open-re end t)
      (let* ((cite-beg (match-beginning 0))
             (cite-end (org-cite-appear--find-end end)))
        (when cite-end
          (org-cite-appear--make-overlay cite-beg cite-end))))))


;;; ----------------------------------------------------------------
;;; Idle formatter (one citation per timer firing)
;;; ----------------------------------------------------------------

;; Timer helpers are defined first so --do-format and --format-one can call
;; them without forward references.

(defun org-cite-appear--format-timer-callback (buf)
  "Idle timer callback for inter-cite formatting in BUF."
  (when (buffer-live-p buf)
    (with-current-buffer buf
      (org-cite-appear--format-one))))

(defun org-cite-appear--schedule-format ()
  "Schedule an idle formatting pass if one is not already pending."
  (unless org-cite-appear--format-timer
    (let ((buf (current-buffer)))
      (setq org-cite-appear--format-timer
            (run-with-idle-timer
             org-cite-appear-format-inter-cite-delay nil
             #'org-cite-appear--format-timer-callback buf)))))

(defun org-cite-appear--cancel-format-timer ()
  "Cancel any pending idle format timer."
  (when (timerp org-cite-appear--format-timer)
    (cancel-timer org-cite-appear--format-timer)
    (setq org-cite-appear--format-timer nil)))

(defun org-cite-appear--schedule-backoff ()
  "Schedule a backoff-delay retry of the pending queue.
Used when citar is loaded but its cache is not yet populated.
Cancels any existing format timer and schedules a single firing after
`org-cite-appear-format-backoff-delay' seconds of idle."
  (org-cite-appear--cancel-format-timer)
  (unless (timerp org-cite-appear--backoff-timer)
    (let ((buf (current-buffer)))
      (setq org-cite-appear--backoff-timer
            (run-with-idle-timer
             org-cite-appear-format-backoff-delay nil
             (lambda ()
               (when (buffer-live-p buf)
                 (with-current-buffer buf
                   (setq org-cite-appear--backoff-timer nil)
                   (org-cite-appear--format-one)))))))))

(defun org-cite-appear--cancel-backoff-timer ()
  "Cancel any pending idle backoff-retry timer."
  (when (timerp org-cite-appear--backoff-timer)
    (cancel-timer org-cite-appear--backoff-timer)
    (setq org-cite-appear--backoff-timer nil)))

(defvar org-cite-appear-preload-bibliography)
(declare-function face-extra--schedule-pass3-flush "face-extra")
(declare-function citar-get-entry "citar")

(defun org-cite-appear--citar-available-p ()
  "Return non-nil when citar's data functions can be called.
Loads `citar' and `citar-org' when `org-cite-appear-preload-bibliography'
is non-nil and they are not loaded yet; otherwise formatting on a fresh
session would stamp \"?\" for every year, permanently."
  (or (fboundp 'citar-get-entry)
      (and org-cite-appear-preload-bibliography
           (require 'citar nil t)
           (progn (require 'citar-org nil t)
                  (fboundp 'citar-get-entry)))))

(defun org-cite-appear--request-reflow (beg end)
  "Ask face-extra to re-measure and re-justify the paragraph at BEG..END.
Does nothing when face-extra's deferred pass-3 flush is not available.
Overlay display changes mark no text unfontified, so without this a
changed citation width is only picked up by the next edit."
  (when (fboundp 'face-extra--schedule-pass3-flush)
    (face-extra--schedule-pass3-flush (current-buffer) beg end)))

(defun org-cite-appear--do-format (sentinel)
  "Resolve citar metadata for SENTINEL's key sub-overlays and update their display.

The structural transformation (`[cite:' → `(', `@key' → placeholder,
`]' → `)') was already applied synchronously by `org-cite-appear--make-overlay'.
This function only replaces the key placeholder strings with the citar-resolved
\"Author,\\N{NO-BREAK SPACE}Year\" display strings.  The overlay string
change triggers an immediate redisplay cycle; when a display string changed,
`org-cite-appear--request-reflow' asks face-extra to re-justify the paragraph
at the next idle pass (`face-extra--pass3-flush-delay').

If SENTINEL's sub-overlay list is absent (e.g. called on a re-revealed citation
that was edited), it rebuilds the sub-overlays from scratch first."
  (let* ((beg (overlay-start sentinel))
         (end (overlay-end   sentinel)))
    (when (and beg end)
      ;; If subs were lost (e.g. deleted by an edit + rehide cycle), rebuild.
      (unless (overlay-get sentinel org-cite-appear--subs-prop)
        (let* ((open-end  (org-cite-appear--find-open-end beg))
               (close-beg (1- end))
               (key-spans (when (and open-end (< open-end close-beg))
                            (org-cite-appear--find-key-spans open-end close-beg)))
               subs)
          (when open-end
            (push (org-cite-appear--make-sub
                   beg open-end 'open sentinel
                   (propertize "(" 'face 'org-cite-appear))
                  subs)
            (dolist (span key-spans)
              (let* ((kbeg (car span))
                     (kend (cdr span))
                     (key  (buffer-substring-no-properties (1+ kbeg) kend))
                     (kv   (org-cite-appear--make-sub
                            kbeg kend 'key sentinel
                            (org-cite-appear--key-placeholder key))))
                (overlay-put kv org-cite-appear--key-prop key)
                (push kv subs)))
            (push (org-cite-appear--make-sub
                   close-beg end 'close sentinel
                   (propertize ")" 'face 'org-cite-appear))
                  subs)
            (overlay-put sentinel org-cite-appear--subs-prop (nreverse subs)))))
      ;; Before resolving, check whether citar is loaded but its bibliography
      ;; cache has not yet been populated.  When citar IS available but
      ;; citar-get-entry returns nil for every key sub-overlay, the cache is
      ;; not ready (fresh Emacs session, bib file not yet parsed).  In that
      ;; case push the sentinel back and schedule a backoff-delay retry rather
      ;; than stamping "?" permanently.
      (let* ((key-subs (cl-remove-if-not
                        (lambda (sub)
                          (eq (overlay-get sub org-cite-appear--type-prop) 'key))
                        (overlay-get sentinel org-cite-appear--subs-prop)))
             (citar-loaded (org-cite-appear--citar-available-p))
             (cache-not-ready
              (and citar-loaded
                   key-subs
                   (cl-every (lambda (sub)
                               (null (citar-get-entry
                                      (overlay-get sub org-cite-appear--key-prop))))
                             key-subs))))
        (if cache-not-ready
            ;; Citar is loaded but its bibliography cache has not yet been
            ;; populated (fresh session, bib file not yet parsed).  Force the
            ;; cache to load now — we are already inside an idle timer so the
            ;; synchronous bib-file parse is acceptable.  `citar-get-entries'
            ;; is exactly what `org-cite-insert' calls, which is why inserting
            ;; a citation fixes the display: it triggers this same load.
            ;; After forcing the load, fall through to the formatting branch
            ;; on the next --do-format call; re-queue and schedule a backoff
            ;; so the formatting attempt is separated from the (potentially
            ;; slow) parse by one more idle cycle.
            (progn
              (condition-case nil (citar-get-entries) (error nil))
              (push sentinel org-cite-appear--pending)
              (org-cite-appear--schedule-backoff))
          ;; Cache is ready (or citar is not loaded at all).  Resolve keys.
          (let (echo-parts
                (changed nil)
                (citar-error nil))
            (dolist (sub key-subs)
              (let* ((key     (overlay-get sub org-cite-appear--key-prop))
                     (display (condition-case err
                                  (funcall org-cite-appear-format-key-function key nil)
                                (error
                                 (setq citar-error err)
                                 nil))))
                (when display
                  (unless (equal-including-properties
                           display (org-cite-appear--sub-string sub))
                    (setq changed t)
                    (org-cite-appear--sub-show sub display)))
                (push (concat "@" key) echo-parts)))
            ;; A different display string is a different width: the lines
            ;; holding or preceding the citation must be re-measured and
            ;; re-justified.  Nothing else asks for that (an overlay change
            ;; marks no text unfontified).
            (when changed
              (org-cite-appear--request-reflow beg end))
            ;; If a Lisp error occurred, re-queue for retry at the normal
            ;; inter-cite interval.
            (when citar-error
              (push sentinel org-cite-appear--pending)
              (org-cite-appear--schedule-format))
            ;; Update help-echo on sentinel with resolved key list.
            (when echo-parts
              (overlay-put sentinel 'help-echo
                           (mapconcat #'identity (nreverse echo-parts) "; ")))
            ;; Only mark fully formatted when citar succeeded.
            (unless citar-error
              (overlay-put sentinel org-cite-appear--needs-format-prop nil))))))))

(defun org-cite-appear--format-one ()
  "Pop one overlay from the pending queue, format it, schedule the next.
Stale queue entries (overlays deleted by edits) are discarded silently."
  (setq org-cite-appear--format-timer nil)
  (when org-cite-appear-mode
    ;; Discard any stale entries at the head of the queue.
    (while (and org-cite-appear--pending
                (not (overlay-buffer (car org-cite-appear--pending))))
      (pop org-cite-appear--pending))
    (when-let ((ov (pop org-cite-appear--pending)))
      (org-cite-appear--do-format ov)
      ;; If more remain, discard any leading stale entries now so the
      ;; schedule decision is accurate, then schedule if queue non-empty.
      (while (and org-cite-appear--pending
                  (not (overlay-buffer (car org-cite-appear--pending))))
        (pop org-cite-appear--pending))
      (when org-cite-appear--pending
        (org-cite-appear--schedule-format)))))


;;; ----------------------------------------------------------------
;;; Deferred new-citation folding
;;; ----------------------------------------------------------------

(defun org-cite-appear--new-cite-timer-callback (buf)
  "Idle timer callback for folding new citations in BUF."
  (when (buffer-live-p buf)
    (with-current-buffer buf
      (org-cite-appear--fold-new-cites))))

(defun org-cite-appear--schedule-new-cite ()
  "Schedule an idle timer to fold any pending new citations."
  (unless org-cite-appear--new-cite-timer
    (let ((buf (current-buffer)))
      (setq org-cite-appear--new-cite-timer
            (run-with-idle-timer
             org-cite-appear-new-cite-delay nil
             #'org-cite-appear--new-cite-timer-callback buf)))))

(defun org-cite-appear--fold-new-cites ()
  "Fold any new citations in `org-cite-appear--new-cite-regions'.
Called by the idle timer.  Scans each recorded line region for a
complete `[cite:...]' span that does not yet have an overlay, and
creates one.  If point is inside the new overlay at the moment it is
created, the citation is left revealed (display nil) so the user is
not abruptly interrupted."
  (setq org-cite-appear--new-cite-timer nil)
  (when org-cite-appear-mode
    (let ((regions org-cite-appear--new-cite-regions))
      (setq org-cite-appear--new-cite-regions nil)
      (dolist (region regions)
        (let ((rbeg (max (point-min) (car region)))
              (rend (min (point-max) (cdr region))))
          (save-excursion
            (goto-char rbeg)
            (while (re-search-forward "\\[cite" rend t)
              (let* ((cite-beg (match-beginning 0))
                     (cite-end (save-excursion
                                 (goto-char (1+ cite-beg))
                                 (org-cite-appear--find-end rend))))
                (when (and cite-end
                           (not (cl-some
                                 (lambda (ov)
                                   (overlay-get ov org-cite-appear--hidden-prop))
                                 (overlays-in cite-beg cite-end))))
                  (let ((sentinel (org-cite-appear--make-overlay cite-beg cite-end)))
                    (if (and (>= (point) cite-beg) (< (point) cite-end))
                        ;; Point is still inside — reveal silently so the
                        ;; user is not interrupted; rehide fires naturally
                        ;; when they navigate away.
                        (org-cite-appear--do-reveal sentinel)
                      (org-cite-appear--schedule-format))))))))))))


;;; ----------------------------------------------------------------
;;; after-change-functions handler
;;; ----------------------------------------------------------------

(defun org-cite-appear--after-change (beg end _old-len)
  "Re-process only citations whose buffer text was directly modified.

Two cases:

1. The change overlaps an existing citation overlay: delete and
   rescan exactly the union of the affected overlay region(s).
   The scan cannot reach neighbouring citations.

2. The change is outside all existing overlays: do not disturb any
   overlay.  Only create a new overlay if the change appears to
   complete a freshly-typed citation (look for an unclosed `[cite'
   opener on the same line).

For deletions `after-change' fires with BEG = END; use (1+ BEG) as
the upper bound for `overlays-in' so that at least one buffer
position is examined."
  (let* ((check-end  (max end (1+ beg)))
         (overlapping
          (cl-remove-if-not
           (lambda (ov) (overlay-get ov org-cite-appear--hidden-prop))
           (overlays-in beg check-end))))
    (if overlapping
        ;; --- Change directly touched existing citation overlay(s) ------
        ;; Expand any sub-overlays in `overlapping' to their sentinel so the
        ;; rescan range always covers the full [cite:...] span, not just the
        ;; sub-span that was physically touched (e.g. the @key region alone).
        ;;
        ;; IMPORTANT: exclude the currently revealed sentinel.  When the user
        ;; is actively editing inside a revealed citation its overlays must
        ;; not be deleted and recreated — that destroys `revealed' state,
        ;; causes the snapshot range to become stale, and makes
        ;; post-command-hook immediately re-hide the citation.  The sentinel
        ;; stays in place with sub-overlays display=nil; --do-rehide rebuilds
        ;; them (reading the updated buffer text) when point eventually exits.
        (let* ((sentinels    (org-cite-appear--sentinels-for-overlays overlapping))
               (revealed-ov  (and org-cite-appear--revealed
                                  (plist-get org-cite-appear--revealed :ov)))
               (to-rescan    (if revealed-ov
                                 (delq revealed-ov (copy-sequence sentinels))
                               sentinels)))
          (when to-rescan
            (let ((scan-beg (apply #'min beg (mapcar #'overlay-start to-rescan)))
                  (scan-end (apply #'max end (mapcar #'overlay-end to-rescan))))
              (dolist (sentinel to-rescan)
                (setq org-cite-appear--pending
                      (delq sentinel org-cite-appear--pending)))
              (org-cite-appear--scan-and-create scan-beg scan-end)
              (org-cite-appear--schedule-format))))
      ;; --- Change is outside all existing citations -------------------
      ;; Only act if the change might complete a new citation: search
      ;; backward from END for an unclosed [cite opener on the same line.
      ;; Do NOT fold immediately — record the line region and let an idle
      ;; timer handle it after `org-cite-appear-new-cite-delay' seconds.
      ;; This gives the user time to add a locator (e.g. ", p. 42") before
      ;; the citation is folded.
      (save-excursion
        (goto-char end)
        (when (search-backward "[cite" (line-beginning-position) t)
          (push (cons (line-beginning-position)
                      (line-end-position))
                org-cite-appear--new-cite-regions)
          (org-cite-appear--schedule-new-cite))))))



;;; ----------------------------------------------------------------
;;; Reveal / re-hide
;;; ----------------------------------------------------------------

(defun org-cite-appear--overlay-at-point ()
  "Return the org-cite-appear sentinel overlay at point, or nil.
When point is inside a sub-overlay (open/key/close), follows the
`org-cite-appear--sentinel' back-pointer to return the sentinel."
  (let ((ovs (cl-remove-if-not
              (lambda (ov) (overlay-get ov org-cite-appear--hidden-prop))
              (overlays-at (point)))))
    ;; Prefer the sentinel (no back-pointer) over sub-overlays.
    (or (cl-find-if (lambda (ov)
                      (not (overlay-get ov org-cite-appear--sentinel-prop)))
                    ovs)
        ;; Failing that, follow the back-pointer from any sub-overlay.
        (when-let ((sub (car ovs)))
          (overlay-get sub org-cite-appear--sentinel-prop)))))

(defun org-cite-appear--do-reveal (sentinel)
  "Reveal the citation covered by SENTINEL by removing all sub-overlay displays.
Un-hides every sub-overlay (see `org-cite-appear--sub-show') so the raw
buffer text shows through.
Removes keymap from the sentinel so RET/C-c C-c fall through to Org bindings
while the raw markup is visible.  Positions point just before the closing `]'
— the natural editing position for appending a locator or key."
  ;; Clear display on all sub-overlays.
  (dolist (sub (overlay-get sentinel org-cite-appear--subs-prop))
    (overlay-put sub 'display nil)
    (overlay-put sub 'invisible nil)
    (overlay-put sub 'before-string nil)
    (overlay-put sub org-cite-appear--text-prop nil))
  ;; Remove keymap/mouse-face from sentinel so normal Org bindings fire.
  (overlay-put sentinel 'keymap     nil)
  (overlay-put sentinel 'mouse-face nil)
  (let ((beg (overlay-start sentinel))
        (end (overlay-end   sentinel)))
    (setq org-cite-appear--revealed
          (list :ov sentinel :range (cons beg end)))
    (goto-char (1- end))))

(defun org-cite-appear--do-rehide ()
  "Re-hide the currently revealed citation.
Deletes any stale sub-overlays (the user may have edited the citation,
invalidating key positions), then rebuilds and re-formats them synchronously
from the current buffer text.  Also marks the containing line(s) dirty for
jit-lock so face-extra re-stamps passes 1–3 with the restored display widths."
  (when org-cite-appear--revealed
    (let ((sentinel (plist-get org-cite-appear--revealed :ov)))
      (when (and (overlayp sentinel) (overlay-buffer sentinel))
        ;; Delete stale sub-overlays and clear the subs list so --do-format
        ;; rebuilds them from current buffer text (key positions may have shifted).
        (org-cite-appear--delete-subs sentinel)
        ;; --do-format rebuilds subs, resolves citar, marks lines fontified=nil.
        (overlay-put sentinel org-cite-appear--needs-format-prop t)
        (org-cite-appear--do-format sentinel)
        ;; Restore keymap and mouse-face now that the citation is folded.
        (overlay-put sentinel 'keymap     org-cite-appear--overlay-map)
        (overlay-put sentinel 'mouse-face 'highlight)))
    (setq org-cite-appear--revealed nil)))

;;;###autoload
(defun org-cite-appear-reveal-at-point ()
  "Reveal the org-cite citation at point, if any."
  (interactive)
  (when-let ((ov (org-cite-appear--overlay-at-point)))
    (org-cite-appear--do-reveal ov)))

;;;###autoload
(defun org-cite-appear-edit-in-minibuffer (&optional target-ov)
  "Edit the org-cite citation in the minibuffer.
TARGET-OV, if supplied, is the overlay to edit directly (used by the
mouse-1 path in `org-cite-appear--post-command').  When called
interactively, finds the citation from point or the current revealed
state."
  (interactive)
  (let* ((ov  (or target-ov
                  (org-cite-appear--overlay-at-point)
                  (and org-cite-appear--revealed
                       (plist-get org-cite-appear--revealed :ov))))
         (beg (and ov (overlay-start ov)))
         (end (and ov (overlay-end   ov))))
    (unless (and beg end)
      (user-error "No citation at point"))
    ;; Reveal first so the user can see the raw text in the buffer
    ;; while editing in the minibuffer.
    (org-cite-appear--do-reveal ov)
    (let* ((raw (buffer-substring-no-properties beg end))
           (new (read-string "Edit citation: " raw)))
      (unless (equal new raw)
        (delete-region beg end)
        (goto-char beg)
        (insert new)))))


;;; ----------------------------------------------------------------
;;; pre-command-hook: intercept typing / backspace inside a citation
;;; ----------------------------------------------------------------

(defun org-cite-appear--pre-command ()
  "Reveal and reposition point for typing/backspace inside a citation.
`--do-reveal' already positions point at (1- overlay-end); the
explicit goto-char here is therefore omitted."
  (when (and org-cite-appear-mode
             (derived-mode-p 'org-mode)
             (memq this-command '(self-insert-command
                                  delete-backward-char
                                  backward-delete-char
                                  backward-delete-char-untabify)))
    (when-let ((ov (org-cite-appear--overlay-at-point)))
      (org-cite-appear--do-reveal ov))))


;;; ----------------------------------------------------------------
;;; Rehide timer
;;; ----------------------------------------------------------------

(defun org-cite-appear--cancel-rehide-timer ()
  "Cancel any pending re-hide idle timer."
  (when (timerp org-cite-appear--rehide-timer)
    (cancel-timer org-cite-appear--rehide-timer)
    (setq org-cite-appear--rehide-timer nil)))

(defun org-cite-appear--rehide-timer-callback (buf)
  "Idle timer callback for rehiding citations in BUF."
  (when (buffer-live-p buf)
    (with-current-buffer buf
      (setq org-cite-appear--rehide-timer nil)
      (org-cite-appear--do-rehide))))

(defun org-cite-appear--schedule-rehide ()
  "Schedule `org-cite-appear--do-rehide' after 0.5 s of idle time.
If a timer is already pending it is left unchanged — the existing
deadline is always earlier than or equal to a freshly scheduled one."
  (unless (timerp org-cite-appear--rehide-timer)
    (let ((buf (current-buffer)))
      (setq org-cite-appear--rehide-timer
            (run-with-idle-timer
             0.5 nil
             #'org-cite-appear--rehide-timer-callback buf)))))


;;; ----------------------------------------------------------------
;;; post-command-hook: re-hide when point leaves
;;; ----------------------------------------------------------------

(defun org-cite-appear--post-command ()
  "Handle post-command duties for org-cite-appear-mode.

1. Re-hide the revealed citation if point has left its region.
   Uses live overlay positions for robustness against marker drift.

2. Fire `org-cite-appear-edit-in-minibuffer' when mouse-1 is clicked
   on a folded citation.  This is handled here rather than via the
   overlay keymap because `[mouse-1]' bindings on overlays with a
   `display' property are unreliable: the click position maps to
   `overlay-start', but `mouse-drag-region' (bound to `down-mouse-1')
   may move point elsewhere before the `mouse-1' keymap lookup fires.
   Inspecting `last-command-event' directly is position-accurate and
   version-agnostic."
  (when (and org-cite-appear-mode
             (derived-mode-p 'org-mode))
    ;; ── 1. Re-hide on exit ──────────────────────────────────────────
    (when org-cite-appear--revealed
      (let* ((ov  (plist-get org-cite-appear--revealed :ov))
             (beg (if (and (overlayp ov) (overlay-buffer ov))
                      (overlay-start ov)
                    (car (plist-get org-cite-appear--revealed :range))))
             (end (if (and (overlayp ov) (overlay-buffer ov))
                      (overlay-end ov)
                    (cdr (plist-get org-cite-appear--revealed :range)))))
        (if (and (>= (point) beg) (< (point) end))
            ;; Point is still inside — cancel any pending rehide timer.
            (org-cite-appear--cancel-rehide-timer)
          ;; Point has left — schedule a deferred rehide.
          (org-cite-appear--schedule-rehide))))
    ;; ── 2. Mouse-1 on folded citation ───────────────────────────────
    (when (and (not org-cite-appear--revealed)
               (mouse-event-p last-command-event)
               (eq (event-basic-type last-command-event) 'mouse-1))
      (let* ((pos (posn-point (event-start last-command-event)))
             ;; The click may land on a sub-overlay (open/key/close) or on
             ;; the sentinel directly.  Navigate to the sentinel either way.
             (sentinel
              (when (and pos (number-or-marker-p pos))
                (let* ((hit (cl-find-if
                              (lambda (o)
                                (and (overlay-get o org-cite-appear--hidden-prop)
                                     (or (overlay-get o 'display)
                                         (overlay-get o 'invisible))))
                              (overlays-at pos)))
                       (back (and hit (overlay-get
                                       hit org-cite-appear--sentinel-prop))))
                  (or back hit)))))
        (when sentinel
          (org-cite-appear-edit-in-minibuffer sentinel))))))


;;; ----------------------------------------------------------------
;;; Citation activation suppression (org-cite + citar)
;;; ----------------------------------------------------------------

;; Both `org-cite-activate' (oc.el) and `citar-org-cite-basic-activate'
;; (citar-org.el) stamp O(citation_length) face/font-lock-face text
;; properties on every jit-lock cycle.  With the split-overlay design the
;; raw citation markup is visually replaced by overlays, so those stamps
;; land on hidden or inline-visible text and are never rendered — but they
;; do inflate the number of face spans face-extra has to process, turning
;; an O(1) citation into an O(key_length) one.
;;
;; Both are suppressed unconditionally in buffers where this mode is active:
;; only `font-lock-multiline' is stamped (necessary for jit-lock to treat the
;; full [cite:...] span as one chunk) and all per-key face work is skipped.
;;
;; Advice is installed once at load time (with-eval-after-load), never in
;; mode enable/disable bodies — removing advice in one buffer would strip it
;; globally.

(defun org-cite-appear--suppress-org-activate (orig citation)
  "Skip `org-cite-activate' face work in org-cite-appear-mode buffers.
ORIG is `org-cite-activate'; CITATION is the org-element citation object."
  (if (bound-and-true-p org-cite-appear-mode)
      (pcase-let ((`(,beg . ,end) (org-cite-boundaries citation)))
        ;; Guard against nil positions: `org-cite-boundaries' can return nil
        ;; :begin/:end when called on a stale or malformed element, which
        ;; would cause `wrong-type-argument integer-or-marker-p nil' in
        ;; `put-text-property'.
        (when (and (integer-or-marker-p beg) (integer-or-marker-p end))
          (put-text-property beg end 'font-lock-multiline t)))
    (funcall orig citation)))

(defun org-cite-appear--suppress-citar-activate (orig citation)
  "Skip citar activation in org-cite-appear-mode buffers if configured.
ORIG is `citar-org-cite-basic-activate'; CITATION is the org-element."
  (if (and (bound-and-true-p org-cite-appear-mode)
           org-cite-appear-suppress-citar-activation)
      (pcase-let ((`(,beg . ,end) (org-cite-boundaries citation)))
        (when (and (integer-or-marker-p beg) (integer-or-marker-p end))
          (put-text-property beg end 'font-lock-multiline t)))
    (funcall orig citation)))

(with-eval-after-load 'oc
  (advice-add 'org-cite-activate :around
              #'org-cite-appear--suppress-org-activate))

(with-eval-after-load 'citar-org
  (advice-add 'citar-org-cite-basic-activate :around
              #'org-cite-appear--suppress-citar-activate))


;;; ----------------------------------------------------------------
;;; Lazy bibliography load
;;; ----------------------------------------------------------------

;; The "Updating bibliography FILE...done (N seconds)" message comes from
;; `citar-cache--update-bibliography' (citar-cache.el).  It runs the first
;; time anything calls `citar-get-entries' / `citar-get-entry' /
;; `citar-format-reference' in a buffer (via `citar--bibliographies' ->
;; `citar-cache--get-bibliographies' -> `citar-cache--get-bibliography').
;; `org-cite-insert' triggers it because it loads citar and asks for the
;; entries.  Because citar's own activation function is suppressed in
;; this mode, nothing else does.
;;
;; The load is deferred to the first citation that is actually formatted:
;; `org-cite-appear--do-format' calls `org-cite-appear--citar-available-p',
;; which requires citar, and then asks it for the entries.  A buffer with
;; no citations never gets there, so enabling the mode costs nothing for
;; it.

(declare-function citar-get-entries "citar")
(defvar face-extra-reset-paragraph-functions)

(defcustom org-cite-appear-preload-bibliography t
  "When non-nil, load citar the first time a citation is formatted.
`citar' and `citar-org' are required (and the bibliography parsed) by
the idle formatter when it meets the first citation, so that the
author and year are known instead of showing \"?\".  Nothing is loaded
while the buffer has no citation.  When nil, citar's data is only used
when something else has already loaded it."
  :group 'org-cite-appear
  :type 'boolean)

;;;###autoload
(defun org-cite-appear-refresh ()
  "Rebuild every citation overlay in the buffer and format them again.
Use it to repair citations left in a stale state, e.g. showing \"?\"
for the year because they were formatted before citar's bibliography
was loaded."
  (interactive)
  (unless org-cite-appear-mode
    (user-error "org-cite-appear-mode is not enabled in this buffer"))
  (org-cite-appear--cancel-rehide-timer)
  (setq org-cite-appear--revealed nil
        org-cite-appear--pending  nil)
  (save-restriction
    (widen)
    (org-cite-appear--scan-and-create (point-min) (point-max)))
  (org-cite-appear--schedule-format))

;;; ----------------------------------------------------------------
;;; Rebuild after `face-extra-reset-paragraph'
;;; ----------------------------------------------------------------

(defun org-cite-appear--after-paragraph-reset (beg end)
  "Rebuild citation overlays in BEG..END after a paragraph reset.
Added buffer-locally to `face-extra-reset-paragraph-functions'.
`face-extra-reset-paragraph' deletes the display overlays inside the
paragraph, which leaves citations showing as raw `[cite:...]' markup;
this rescans the region and queues the new overlays for formatting."
  (when org-cite-appear-mode
    ;; A revealed citation inside the region is about to be deleted.
    (let ((rev (plist-get org-cite-appear--revealed :ov)))
      (when (and rev (overlay-buffer rev)
                 (< (overlay-start rev) end)
                 (> (overlay-end rev) beg))
        (org-cite-appear--cancel-rehide-timer)
        (setq org-cite-appear--revealed nil)))
    (org-cite-appear--scan-and-create beg end)
    (org-cite-appear--schedule-format)))


;;; ----------------------------------------------------------------
;;; Minor mode
;;; ----------------------------------------------------------------

;;;###autoload
(define-minor-mode org-cite-appear-mode
  "Render org-cite references as formatted display strings, revealing near point.

Each `[cite:@key]' span is replaced by a formatted overlay such as
\"(Smith, 2020)\" or \"(Smith & Jones, 2019, p. 14)\".  The raw markup
is revealed when point is inside the citation and a non-motion command
is issued: RET, C-c C-c, typing, or backspace.

Requires `oc' (org-cite).  Uses citar for bibliographic data when
available; falls back to the raw key when citar is not loaded."
  :lighter " CiteA"
  (if org-cite-appear-mode
      (progn
        (unless (derived-mode-p 'org-mode)
          (user-error "org-cite-appear-mode is only for Org buffers"))
        (setq org-cite-appear--revealed nil)
        ;; Full initial scan.
        (save-restriction
          (widen)
          (org-cite-appear--scan-and-create (point-min) (point-max)))
        ;; Kick off idle formatting.
        (org-cite-appear--schedule-format)
        ;; Rebuild overlays when `face-extra-reset-paragraph' deletes them.
        (add-hook 'face-extra-reset-paragraph-functions
                  #'org-cite-appear--after-paragraph-reset nil t)
        ;; Hooks: pre-command must run before the command mutates the buffer;
        ;; post-command runs after to check whether to re-hide.
        (add-hook 'pre-command-hook  #'org-cite-appear--pre-command  nil t)
        (add-hook 'post-command-hook #'org-cite-appear--post-command nil t)
        (add-hook 'after-change-functions #'org-cite-appear--after-change nil t))
    ;; ---- disable ----
    (org-cite-appear--cancel-format-timer)
    (org-cite-appear--cancel-backoff-timer)
    (org-cite-appear--cancel-rehide-timer)
    (when (timerp org-cite-appear--new-cite-timer)
      (cancel-timer org-cite-appear--new-cite-timer))
    (setq org-cite-appear--new-cite-timer   nil
          org-cite-appear--new-cite-regions nil)
    (remove-hook 'face-extra-reset-paragraph-functions
                 #'org-cite-appear--after-paragraph-reset t)
    (remove-hook 'after-change-functions #'org-cite-appear--after-change t)
    (remove-hook 'post-command-hook #'org-cite-appear--post-command t)
    (remove-hook 'pre-command-hook  #'org-cite-appear--pre-command  t)
    ;; Re-hide anything currently revealed before tearing down overlays.
    (org-cite-appear--do-rehide)
    (setq org-cite-appear--revealed nil)
    (setq org-cite-appear--pending  nil)
    ;; Remove all our overlays.
    (save-restriction
      (widen)
      (org-cite-appear--delete-overlays-in (point-min) (point-max)))))

(provide 'org-cite-appear)
;;; org-cite-appear.el ends here
