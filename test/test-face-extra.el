;;; test-face-extra.el --- ERT tests for face-extra.el -*- lexical-binding: t; -*-

;;; Commentary:
;; Run with:
;;   emacs --batch -L /path/to/org-sty.el -l ert \
;;         -l test/test-face-extra.el -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'face-remap)
(require 'face-extra)

;;; -----------------------------------------------------------------------
;;; Helpers
;;; -----------------------------------------------------------------------

;; A scratch face for tests that need a real (but unimportant) face symbol.
(defface fe-test-face-a '((t)) "Scratch face A for face-extra tests.")
(defface fe-test-face-b '((t)) "Scratch face B for face-extra tests.")
(defface fe-test-face-c '((t)) "Scratch face C for face-extra tests.")

;; A scratch property that we register fresh in each registry test.
;; We define a function to (re)register it so it can be called in setup.
(defvar fe-test--apply-calls nil
  "Accumulates (spans) lists received by the test :apply function.")
(defun fe-test--apply (spans)
  (push spans fe-test--apply-calls))
(defun fe-test--clear (_cookie) nil)

(defvar fe-test-mode t
  "Stand-in for the minor mode that owns the test properties.")

(defun fe-test--apply-span (beg end value)
  "Record a pass-1/2 :apply call as (BEG END VALUE)."
  (push (list beg end value) fe-test--apply-calls))

(defun fe-test--register-prop (sym pass &optional apply-fn)
  "Register SYM as a test property at PASS, clobbering any prior entry.
The registry is keyed by (PROPERTY . PASS) and every entry names its
owning mode (here `fe-test-mode').  APPLY-FN defaults to
`fe-test--apply'."
  (puthash (cons sym pass)
           (list :pass pass :mode 'fe-test-mode :after nil
                 :apply (or apply-fn #'fe-test--apply)
                 :clear #'fe-test--clear)
           face-extra--registry)
  (face-extra--sort-pass pass)
  (face-extra--invalidate-all-caches))

(defmacro with-clean-registry (&rest body)
  "Run BODY with a fresh face-extra registry and pass-order tables.
Restores original values on exit."
  (declare (indent 0))
  `(let ((face-extra--registry  (make-hash-table :test #'equal))
         (face-extra--pass-order (make-hash-table :test #'eql)))
     ,@body))

(defmacro with-test-buffer (&rest body)
  "Run BODY in a fresh temporary buffer with clean face-extra buffer-locals."
  (declare (indent 0))
  `(with-temp-buffer
     (setq face-extra--local-properties nil
           face-extra--face-cache       nil)
     ,@body))

;;; -----------------------------------------------------------------------
;;; Section 3: Public install API
;;; -----------------------------------------------------------------------

(ert-deftest fe-add-relative/stores-and-resolves ()
  "face-extra-add-relative stores the value; resolve-property finds it."
  (with-test-buffer
    (let ((cookie (face-extra-add-relative 'fe-test-face-a 'fe-test-prop 42)))
      (should (equal 42 (face-extra--resolve-property 'fe-test-face-a 'fe-test-prop)))
      ;; Sanity: another face does not see it.
      (should (null (face-extra--resolve-property 'fe-test-face-b 'fe-test-prop)))
      ;; Clean up.
      (face-extra-remove cookie)
      (should (null (face-extra--resolve-property 'fe-test-face-a 'fe-test-prop))))))

(ert-deftest fe-add-relative/removes-restores-old ()
  "Remove restores the prior local value, including :face-extra-unset."
  (with-test-buffer
    ;; Set an initial value, then override, then remove — should return to initial.
    (let ((c1 (face-extra-add-relative 'fe-test-face-a 'fe-test-prop 10)))
      (let ((c2 (face-extra-add-relative 'fe-test-face-a 'fe-test-prop 20)))
        (should (equal 20 (face-extra--resolve-property 'fe-test-face-a 'fe-test-prop)))
        (face-extra-remove c2))
      (should (equal 10 (face-extra--resolve-property 'fe-test-face-a 'fe-test-prop)))
      (face-extra-remove c1)
      ;; Now unset.
      (should (null (face-extra--resolve-property 'fe-test-face-a 'fe-test-prop))))))

(ert-deftest fe-add-relative/is-buffer-local ()
  "face-extra-add-relative does not affect other buffers."
  (let (cookie)
    (with-test-buffer
      (setq cookie (face-extra-add-relative 'fe-test-face-a 'fe-test-prop 99))
      (should (equal 99 (face-extra--resolve-property 'fe-test-face-a 'fe-test-prop))))
    ;; Different buffer — should not see the value.
    (with-test-buffer
      (should (null (face-extra--resolve-property 'fe-test-face-a 'fe-test-prop))))
    ;; Remove from the original buffer's cookie (buffer is gone but buffer-live-p
    ;; will be nil, so remove is a no-op; just ensure no error).
    (face-extra-remove cookie)))

(ert-deftest fe-add-global/stores-globally ()
  "face-extra-add sets the symbol property globally and resolves in any buffer."
  ;; Ensure no prior value.
  (let ((old (get 'fe-test-face-a 'fe-test-global-prop)))
    (unwind-protect
        (progn
          (let ((cookie (face-extra-add 'fe-test-face-a 'fe-test-global-prop 77)))
            (should (equal 77 (get 'fe-test-face-a 'fe-test-global-prop)))
            (with-test-buffer
              (should (equal 77 (face-extra--resolve-property
                                 'fe-test-face-a 'fe-test-global-prop))))
            (face-extra-remove cookie)
            (should (null (get 'fe-test-face-a 'fe-test-global-prop)))))
      ;; Restore whatever was there before (probably nil).
      (if old
          (put 'fe-test-face-a 'fe-test-global-prop old)
        (setplist 'fe-test-face-a
                  (cl-loop for (k v) on (symbol-plist 'fe-test-face-a) by #'cddr
                           unless (eq k 'fe-test-global-prop)
                           append (list k v)))))))

;;; -----------------------------------------------------------------------
;;; Suppression with value 0
;;; -----------------------------------------------------------------------

(ert-deftest fe-suppression/local-zero-returns-nil ()
  "A local value of 0 suppresses and returns nil."
  (with-test-buffer
    (let ((c (face-extra-add-relative 'fe-test-face-a 'fe-test-prop 0)))
      (should (null (face-extra--resolve-property 'fe-test-face-a 'fe-test-prop)))
      (face-extra-remove c))))

(ert-deftest fe-suppression/global-zero-returns-nil ()
  "A global symbol property of 0 suppresses and returns nil."
  (unwind-protect
      (progn
        (put 'fe-test-face-a 'fe-test-supp-prop 0)
        (with-test-buffer
          (should (null (face-extra--resolve-property 'fe-test-face-a 'fe-test-supp-prop)))))
    (setplist 'fe-test-face-a
              (cl-loop for (k v) on (symbol-plist 'fe-test-face-a) by #'cddr
                       unless (eq k 'fe-test-supp-prop)
                       append (list k v)))))

(ert-deftest fe-suppression/local-zero-overrides-global ()
  "Local 0 suppresses even when there is a positive global value."
  (unwind-protect
      (progn
        (put 'fe-test-face-a 'fe-test-supp2-prop 1.5)
        (with-test-buffer
          (let ((c (face-extra-add-relative 'fe-test-face-a 'fe-test-supp2-prop 0)))
            (should (null (face-extra--resolve-property
                           'fe-test-face-a 'fe-test-supp2-prop)))
            (face-extra-remove c)
            ;; After removing the suppressor the global value should be visible.
            (should (equal 1.5 (face-extra--resolve-property
                                'fe-test-face-a 'fe-test-supp2-prop))))))
    (setplist 'fe-test-face-a
              (cl-loop for (k v) on (symbol-plist 'fe-test-face-a) by #'cddr
                       unless (eq k 'fe-test-supp2-prop)
                       append (list k v)))))

;;; -----------------------------------------------------------------------
;;; Section 5: resolver — inheritance
;;; -----------------------------------------------------------------------

(ert-deftest fe-resolve/finds-global-symbol-property ()
  "Resolver finds a value set via (put face property value)."
  (unwind-protect
      (progn
        (put 'fe-test-face-a 'fe-test-inh-prop 2.5)
        (with-test-buffer
          (should (equal 2.5 (face-extra--resolve-property
                              'fe-test-face-a 'fe-test-inh-prop)))))
    (setplist 'fe-test-face-a
              (cl-loop for (k v) on (symbol-plist 'fe-test-face-a) by #'cddr
                       unless (eq k 'fe-test-inh-prop) append (list k v)))))

(ert-deftest fe-resolve/local-shadows-global ()
  "A buffer-local value shadows a global symbol property."
  (unwind-protect
      (progn
        (put 'fe-test-face-a 'fe-test-shadow-prop 1.0)
        (with-test-buffer
          (let ((c (face-extra-add-relative 'fe-test-face-a 'fe-test-shadow-prop 3.0)))
            (should (equal 3.0 (face-extra--resolve-property
                                'fe-test-face-a 'fe-test-shadow-prop)))
            (face-extra-remove c))))
    (setplist 'fe-test-face-a
              (cl-loop for (k v) on (symbol-plist 'fe-test-face-a) by #'cddr
                       unless (eq k 'fe-test-shadow-prop) append (list k v)))))

(ert-deftest fe-resolve/remap-inherit-chain ()
  "Resolver walks face-remapping-alist :inherit entries."
  (unwind-protect
      (progn
        (put 'fe-test-face-b 'fe-test-remap-prop 1.6)
        (with-test-buffer
          ;; Set up a buffer-local remap: face-a inherits face-b via remapping.
          (let ((cookie (face-remap-add-relative 'fe-test-face-a :inherit 'fe-test-face-b)))
            (unwind-protect
                ;; face-a has no direct value; should resolve via face-b's global property.
                (should (equal 1.6 (face-extra--resolve-property
                                    'fe-test-face-a 'fe-test-remap-prop)))
              (face-remap-remove-relative cookie)))))
    (setplist 'fe-test-face-b
              (cl-loop for (k v) on (symbol-plist 'fe-test-face-b) by #'cddr
                       unless (eq k 'fe-test-remap-prop) append (list k v)))))

(ert-deftest fe-resolve/global-inherit-chain ()
  "Resolver walks the global face :inherit attribute."
  (unwind-protect
      (progn
        (put 'fe-test-face-c 'fe-test-ginh-prop 0.8)
        ;; Make face-b globally inherit face-c.
        (let ((orig-inherit (face-attribute 'fe-test-face-b :inherit t)))
          (set-face-attribute 'fe-test-face-b nil :inherit 'fe-test-face-c)
          (unwind-protect
              (with-test-buffer
                (should (equal 0.8 (face-extra--resolve-property
                                    'fe-test-face-b 'fe-test-ginh-prop))))
            (set-face-attribute 'fe-test-face-b nil
                                :inherit (if (eq orig-inherit 'unspecified)
                                             'unspecified
                                           orig-inherit)))))
    (setplist 'fe-test-face-c
              (cl-loop for (k v) on (symbol-plist 'fe-test-face-c) by #'cddr
                       unless (eq k 'fe-test-ginh-prop) append (list k v)))))

(ert-deftest fe-resolve/cycle-guard ()
  "Resolver does not loop on cyclic :inherit."
  ;; Create a cycle: face-a inherits face-b, face-b inherits face-a (via global).
  (let ((orig-a (face-attribute 'fe-test-face-a :inherit t))
        (orig-b (face-attribute 'fe-test-face-b :inherit t)))
    (set-face-attribute 'fe-test-face-a nil :inherit 'fe-test-face-b)
    (set-face-attribute 'fe-test-face-b nil :inherit 'fe-test-face-a)
    (unwind-protect
        (with-test-buffer
          ;; Should return nil without looping.
          (should (null (face-extra--resolve-property 'fe-test-face-a 'fe-test-cycle-prop))))
      (set-face-attribute 'fe-test-face-a nil
                          :inherit (if (eq orig-a 'unspecified) 'unspecified orig-a))
      (set-face-attribute 'fe-test-face-b nil
                          :inherit (if (eq orig-b 'unspecified) 'unspecified orig-b)))))

;;; -----------------------------------------------------------------------
;;; Section 1: Registry
;;; -----------------------------------------------------------------------

(ert-deftest fe-registry/define-property-basic ()
  "face-extra-define-property registers the entry correctly."
  (with-clean-registry
    (face-extra-define-property 'test-prop :pass 1 :mode 'fe-test-mode
                                :apply #'fe-test--apply
                                :clear #'fe-test--clear)
    (let ((entry (gethash '(test-prop . 1) face-extra--registry)))
      (should entry)
      (should (eql 1 (plist-get entry :pass)))
      (should (eq 'fe-test-mode (plist-get entry :mode)))
      (should (eq #'fe-test--apply (plist-get entry :apply))))))

(ert-deftest fe-registry/invalid-pass-errors ()
  "face-extra-define-property signals on invalid :pass."
  (with-clean-registry
    (should-error
     (face-extra-define-property 'test-bad :pass 4 :mode 'fe-test-mode
                                 :apply #'fe-test--apply
                                 :clear #'fe-test--clear))))

(ert-deftest fe-registry/mode-is-required ()
  "face-extra-define-property signals when :mode is missing."
  (with-clean-registry
    (should-error
     (face-extra-define-property 'test-nomode :pass 1
                                 :apply #'fe-test--apply
                                 :clear #'fe-test--clear))))

(ert-deftest fe-registry/cross-pass-after-rejected ()
  "face-extra-define-property rejects :after referencing a different pass."
  (with-clean-registry
    ;; Register prop-a at pass 1.
    (face-extra-define-property 'test-prop-a :pass 1 :mode 'fe-test-mode
                                :apply #'fe-test--apply :clear #'fe-test--clear)
    ;; prop-b at pass 2 with :after test-prop-a (pass 1) — must error.
    (should-error
     (face-extra-define-property 'test-prop-b :pass 2 :mode 'fe-test-mode
                                 :after '(test-prop-a)
                                 :apply #'fe-test--apply :clear #'fe-test--clear))))

(ert-deftest fe-registry/topo-sort-respects-after ()
  "Pass order after registration respects :after constraints."
  (with-clean-registry
    ;; prop-b must run after prop-a (both pass 1).
    (face-extra-define-property 'prop-a :pass 1 :mode 'fe-test-mode
                                :apply #'fe-test--apply :clear #'fe-test--clear)
    (face-extra-define-property 'prop-b :pass 1 :mode 'fe-test-mode
                                :after '(prop-a)
                                :apply #'fe-test--apply :clear #'fe-test--clear)
    (let ((order (gethash 1 face-extra--pass-order)))
      (should (< (cl-position 'prop-a order)
                 (cl-position 'prop-b order))))))

;;; -----------------------------------------------------------------------
;;; Section 2: Cache
;;; -----------------------------------------------------------------------

(ert-deftest fe-cache/miss-builds-entry ()
  "Cache miss calls build-cache-entry; second lookup hits cache."
  (with-clean-registry
    (fe-test--register-prop 'cache-prop 1)
    (unwind-protect
        (progn
          (put 'fe-test-face-a 'cache-prop 1.0))
      (with-test-buffer
        (should (null face-extra--face-cache))
        (face-extra--get-cache-entry 'fe-test-face-a)
        (should face-extra--face-cache)
        (should (gethash 'fe-test-face-a face-extra--face-cache))
        ;; Second call must reuse cache (entry still present).
        (face-extra--get-cache-entry 'fe-test-face-a)
        (should (gethash 'fe-test-face-a face-extra--face-cache)))
      (setplist 'fe-test-face-a
                (cl-loop for (k v) on (symbol-plist 'fe-test-face-a) by #'cddr
                         unless (eq k 'cache-prop) append (list k v))))))

(ert-deftest fe-cache/invalidate-face-clears-one-entry ()
  "face-extra--invalidate-face removes only the target face."
  (with-clean-registry
    (fe-test--register-prop 'inv-prop 1)
    (unwind-protect
        (progn
          (put 'fe-test-face-a 'inv-prop 1.0)
          (put 'fe-test-face-b 'inv-prop 2.0))
      (with-test-buffer
        (face-extra--get-cache-entry 'fe-test-face-a)
        (face-extra--get-cache-entry 'fe-test-face-b)
        (should (gethash 'fe-test-face-a face-extra--face-cache))
        (should (gethash 'fe-test-face-b face-extra--face-cache))
        (face-extra--invalidate-face 'fe-test-face-a)
        (should (null (gethash 'fe-test-face-a face-extra--face-cache)))
        (should (gethash 'fe-test-face-b face-extra--face-cache)))
      (setplist 'fe-test-face-a
                (cl-loop for (k v) on (symbol-plist 'fe-test-face-a) by #'cddr
                         unless (eq k 'inv-prop) append (list k v)))
      (setplist 'fe-test-face-b
                (cl-loop for (k v) on (symbol-plist 'fe-test-face-b) by #'cddr
                         unless (eq k 'inv-prop) append (list k v))))))

;;; -----------------------------------------------------------------------
;;; Dispatch: collect-spans
;;; -----------------------------------------------------------------------

(defmacro fe-test--with-dispatch (&rest body)
  "Run BODY in a test buffer where `face-extra--dispatch' is active.
`face-extra-mode' is set directly (no hooks installed) and the test mode
variable is on, outside any typing command."
  (declare (indent 0))
  `(with-test-buffer
     (let ((face-extra-mode t)
           (face-extra--backend-alist nil)
           (this-command nil)
           (fe-test--apply-calls nil))
       ,@body)))

(ert-deftest fe-dispatch/pass1-applies-per-span-with-the-resolved-value ()
  "Passes 1-2 call :apply with (BEG END VALUE) for each face span."
  (with-clean-registry
    (fe-test--register-prop 'span-prop 1 #'fe-test--apply-span)
    (unwind-protect
        (progn
          (put 'fe-test-face-a 'span-prop 1.5)
          (fe-test--with-dispatch
            (insert "hello world")
            ;; Stamp font-lock-face over positions 1-6 ("hello ").
            (put-text-property 1 6 'font-lock-face 'fe-test-face-a)
            (face-extra--dispatch 1 (point-max))
            (should (equal '((1 6 1.5)) fe-test--apply-calls))))
      (setplist 'fe-test-face-a
                (cl-loop for (k v) on (symbol-plist 'fe-test-face-a) by #'cddr
                         unless (eq k 'span-prop) append (list k v))))))

(ert-deftest fe-dispatch/no-face-no-apply ()
  "Positions with no face produce no :apply call."
  (with-clean-registry
    (fe-test--register-prop 'nospan-prop 1 #'fe-test--apply-span)
    (fe-test--with-dispatch
      (insert "plain text")
      (face-extra--dispatch 1 (point-max))
      (should (null fe-test--apply-calls)))))

(ert-deftest fe-dispatch/spans-split-at-face-and-font-lock-face-changes ()
  "The walk ends a span at the nearer of the next `face' or
`font-lock-face' change, with the `font-lock-face' change searched for
only when the walk reaches it (no scan from every `face' run)."
  (with-clean-registry
    (fe-test--register-prop 'mix-prop 1 #'fe-test--apply-span)
    (unwind-protect
        (progn
          (put 'fe-test-face-a 'mix-prop 1)
          (put 'fe-test-face-b 'mix-prop 2)
          (fe-test--with-dispatch
            (insert "0123456789ABCDEFGHIJ")
            (put-text-property 1 6 'font-lock-face 'fe-test-face-a)
            (put-text-property 6 9 'face 'fe-test-face-b)
            (put-text-property 12 15 'face 'fe-test-face-a)
            (put-text-property 15 18 'font-lock-face 'fe-test-face-b)
            (face-extra--dispatch 1 (point-max))
            (should (equal '((15 18 2) (12 15 1) (6 9 2) (1 6 1))
                           fe-test--apply-calls))))
      (setplist 'fe-test-face-a
                (cl-loop for (k v) on (symbol-plist 'fe-test-face-a) by #'cddr
                         unless (eq k 'mix-prop) append (list k v)))
      (setplist 'fe-test-face-b
                (cl-loop for (k v) on (symbol-plist 'fe-test-face-b) by #'cddr
                         unless (eq k 'mix-prop) append (list k v))))))

(ert-deftest fe-body/pass-0-stamps-only-bare-runs ()
  "`body-face--org-add-face' stamps `body' on runs with no `face' and no
`font-lock-face', and on runs whose face is not an Org content or
metadata face, across interleaved `face' and `font-lock-face' runs."
  (require 'body-face)
  (with-test-buffer
    (insert "0123456789ABCDEFGHIJ")
    (put-text-property 6 9 'font-lock-face 'fe-test-face-a)
    (put-text-property 12 15 'face 'org-level-1)
    (put-text-property 15 18 'face 'bold)
    (body-face--org-add-face 1 (point-max))
    (should (eq 'body (get-text-property 1 'face)))
    (should (eq 'body (get-text-property 5 'face)))
    (should (null (get-text-property 6 'face)))      ; font-lock-face run
    (should (null (get-text-property 8 'face)))
    (should (eq 'body (get-text-property 9 'face)))
    (should (eq 'body (get-text-property 11 'face)))
    (should (eq 'org-level-1 (get-text-property 12 'face)))  ; content face
    (should (eq 'org-level-1 (get-text-property 14 'face)))
    (should (equal '(bold body) (get-text-property 15 'face))) ; other face
    (should (equal '(bold body) (get-text-property 17 'face)))
    (should (eq 'body (get-text-property 18 'face)))
    (should (eq 'body (get-text-property 20 'face)))
    ;; Idempotent: a second pass leaves the same stamps.
    (body-face--org-add-face 1 (point-max))
    (should (equal '(bold body) (get-text-property 16 'face)))
    (should (eq 'body (get-text-property 3 'face)))))

;;; -----------------------------------------------------------------------
;;; Dispatch guard
;;; -----------------------------------------------------------------------

(ert-deftest fe-dispatch/guard-mode-off-is-a-no-op ()
  "`face-extra--dispatch' does nothing while `face-extra-mode' is off."
  (with-clean-registry
    (fe-test--register-prop 'guard-prop 1 #'fe-test--apply-span)
    (unwind-protect
        (progn
          (put 'fe-test-face-a 'guard-prop 1.0)
          (fe-test--with-dispatch
            (let ((face-extra-mode nil))
              (insert "hi")
              (put-text-property 1 3 'font-lock-face 'fe-test-face-a)
              (face-extra--dispatch 1 3)
              (should (null fe-test--apply-calls)))))
      (setplist 'fe-test-face-a
                (cl-loop for (k v) on (symbol-plist 'fe-test-face-a) by #'cddr
                         unless (eq k 'guard-prop) append (list k v))))))

(ert-deftest fe-dispatch/guard-owning-mode-off-skips-the-property ()
  "A property whose :mode variable is nil is not applied in this buffer."
  (with-clean-registry
    (fe-test--register-prop 'run-prop 1 #'fe-test--apply-span)
    (unwind-protect
        (progn
          (put 'fe-test-face-a 'run-prop 1.0)
          (fe-test--with-dispatch
            (insert "hi")
            (put-text-property 1 3 'font-lock-face 'fe-test-face-a)
            (let ((fe-test-mode nil))
              (face-extra--dispatch 1 3)
              (should (null fe-test--apply-calls)))
            (face-extra--dispatch 1 3)
            (should (equal '((1 3 1.0)) fe-test--apply-calls))))
      (setplist 'fe-test-face-a
                (cl-loop for (k v) on (symbol-plist 'fe-test-face-a) by #'cddr
                         unless (eq k 'run-prop) append (list k v))))))

;;; -----------------------------------------------------------------------
;;; Visual-line cache (markers + after-change coherence)
;;; -----------------------------------------------------------------------
;;
;; `vertical-motion' needs a real window, so these tests exercise only the
;; marker and `face-extra--vline-after-change' logic.  The sample text is
;; "I am a fish /and so are you": line 1 is [1,13), its next-BOL is 13 (the
;; "a" of "and"), line 2 is [13,20).

(defmacro fe-test--with-vline (beg next &rest body)
  "Run BODY in a temp buffer with the vline cache set to [BEG, NEXT)."
  (declare (indent 2))
  `(with-temp-buffer
     (insert "I am a fish and so are you")
     (add-hook 'after-change-functions #'face-extra--vline-after-change nil t)
     (face-extra--vline-set ,beg ,next)
     ,@body))

(ert-deftest fe-vline-insert-mid-line-shifts-next ()
  (fe-test--with-vline 1 13
    (goto-char 5) (insert "x")
    (should (= (face-extra-vline-beg) 1))
    (should (= (face-extra-vline-next-beg) 14))))

(ert-deftest fe-vline-nonspace-at-next-boundary-stays-before-char ()
  (fe-test--with-vline 1 13
    (goto-char 13) (insert "x")
    (should (= (face-extra-vline-beg) 1))
    (should (= (face-extra-vline-next-beg) 13))))

(ert-deftest fe-vline-space-at-boundary-invalidates ()
  (fe-test--with-vline 1 13
    (goto-char 13) (insert " ")
    (should-not (face-extra-vline-beg)))
  (fe-test--with-vline 13 20
    (goto-char 13) (insert " ")
    (should-not (face-extra-vline-beg))))

(ert-deftest fe-vline-newline-invalidates ()
  (fe-test--with-vline 1 13
    (goto-char 5) (insert "\n")
    (should-not (face-extra-vline-beg))))

(ert-deftest fe-vline-any-deletion-invalidates ()
  ;; A shorter line can pull a word up from the next line, or move its own
  ;; first word up onto the previous line; the cache cannot tell, so every
  ;; deletion drops it (observed live as validator mismatches on backspace).
  ;; Mid-line, away from either boundary:
  (fe-test--with-vline 1 13
    (delete-region 4 5)
    (should-not (face-extra-vline-beg)))
  ;; Inside the first word of the line:
  (fe-test--with-vline 13 20
    (delete-region 14 15)
    (should-not (face-extra-vline-beg)))
  ;; Last character of the line (collapses the next marker):
  (fe-test--with-vline 1 13
    (delete-region 12 13)
    (should-not (face-extra-vline-beg)))
  ;; Backspace at BOL: the deleted char belonged to the previous line:
  (fe-test--with-vline 13 20
    (delete-region 12 13)
    (should-not (face-extra-vline-beg))))

(ert-deftest fe-vline-deletion-reason-is-attributed ()
  (fe-test--with-vline 1 13
    (setq face-extra-vline-debug t)
    (face-extra-vline-stats-reset)
    (delete-region 4 5)
    (should (eq 1 (cdr (assq 'inv:after-change-delete
                             face-extra--vline-stats))))))

(ert-deftest fe-vline-multi-char-change-invalidates ()
  (fe-test--with-vline 1 13
    (delete-region 3 6)
    (should-not (face-extra-vline-beg)))
  (fe-test--with-vline 1 13
    (goto-char 5) (insert "abc")
    (should-not (face-extra-vline-beg))))

(ert-deftest fe-vline-invalidate-is-safe ()
  (with-temp-buffer
    (face-extra-vline-invalidate)       ; never set: no-op
    (should-not (face-extra-vline-beg)))
  (fe-test--with-vline 1 13
    (face-extra-vline-invalidate)
    (face-extra-vline-invalidate)       ; idempotent
    (should-not (face-extra-vline-beg))
    (should-not (face-extra-vline-next-beg))))

;;; -----------------------------------------------------------------------
;;; Pass-3 :pre-change / :post-change dispatch and the line context
;;; -----------------------------------------------------------------------

(defvar fe-test-ctx-mode nil "Owning mode variable for the dispatch tests.")
(defvar fe-test--pre-calls nil "List of (CTX-COPY WRAP) from the pre handler.")
(defvar fe-test--post-calls nil "List of (CTX WRAP PHASE BEG NEXT) per post call.")

(defun fe-test--pre-handler (ctx wrap)
  (push (list (face-extra-line-beg ctx) (face-extra-line-next-beg ctx)
              (face-extra-line-kind ctx) (face-extra-line-final-p ctx)
              (face-extra-line-edit-pos ctx) (face-extra-line-start-beg ctx)
              (face-extra-line-phase ctx) wrap)
        fe-test--pre-calls))

(defun fe-test--post-handler (ctx wrap)
  ;; Record what the handler could see: the context (pre-edit positions)
  ;; and what the global cache says right now.
  (push (list ctx wrap (face-extra-line-phase ctx)
              (face-extra-line-beg ctx) (face-extra-line-next-beg ctx)
              (face-extra-vline-beg))
        fe-test--post-calls))

(defmacro fe-test--with-handlers (pre post &rest body)
  "Run BODY with a scratch pass-3 property using handlers PRE and POST.
The registry is rebound so the real one is untouched."
  (declare (indent 2))
  `(let ((face-extra--registry   (copy-hash-table face-extra--registry))
         (face-extra--pass-order (copy-hash-table face-extra--pass-order))
         (fe-test--pre-calls nil)
         (fe-test--post-calls nil))
     (face-extra-define-property 'fe-test-ctx
       :pass 3 :mode 'fe-test-ctx-mode :apply #'ignore
       :pre-change ,pre :post-change ,post)
     (fe-test--with-vline 1 13
       (setq-local fe-test-ctx-mode t)
       ,@body)))

(ert-deftest fe-ctx-filled-and-passed-on-pre-change ()
  (fe-test--with-handlers #'fe-test--pre-handler nil
    (goto-char 5)
    (let ((this-command 'self-insert-command))
      (face-extra--pre-command))
    (should (equal fe-test--pre-calls
                   ;; beg next kind final-p edit-pos start-beg phase wrap
                   '((1 13 first nil 5 1 pre nil))))
    (should face-extra--post-change-pending)))

(ert-deftest fe-ctx-edit-pos-for-backward-delete-is-previous-char ()
  (fe-test--with-handlers #'fe-test--pre-handler nil
    (goto-char 5)
    (let ((this-command 'delete-backward-char))
      (face-extra--pre-command))
    (should (= (nth 4 (car fe-test--pre-calls)) 4))))

(ert-deftest fe-ctx-post-change-runs-once-with-same-struct ()
  (fe-test--with-handlers #'fe-test--pre-handler #'fe-test--post-handler
    (goto-char 5)
    (let ((this-command 'self-insert-command))
      (face-extra--pre-command))
    (face-extra--post-command)
    (should (= (length fe-test--post-calls) 1))
    (should (eq (car (car fe-test--post-calls)) face-extra--line-ctx))
    (should (eq (nth 2 (car fe-test--post-calls)) 'post))
    (should-not (nth 1 (car fe-test--post-calls)))
    (should-not face-extra--post-change-pending)
    ;; A second post-command without a typing pre-command does nothing.
    (face-extra--post-command)
    (should (= (length fe-test--post-calls) 1))))

(ert-deftest fe-ctx-non-typing-command-dispatches-nothing ()
  (fe-test--with-handlers #'fe-test--pre-handler #'fe-test--post-handler
    (goto-char 5)
    (let ((this-command 'forward-char))
      (face-extra--pre-command))
    (face-extra--post-command)
    (should-not fe-test--pre-calls)
    (should-not fe-test--post-calls)
    (should-not face-extra--post-change-pending)))

(ert-deftest fe-ctx-post-change-sees-pre-edit-line-after-cache-dropped ()
  ;; The regression this design fixes: a deletion drops the global cache
  ;; between pre-command and post-command, and post handlers that read the
  ;; cache then silently did nothing.  The context keeps the pre-edit line.
  (fe-test--with-handlers #'fe-test--pre-handler #'fe-test--post-handler
    (goto-char 6)
    (let ((this-command 'delete-backward-char))
      (face-extra--pre-command)
      (delete-region 5 6))
    (should-not (face-extra-vline-beg))              ; cache is gone ...
    (face-extra--post-command)
    (let ((call (car fe-test--post-calls)))
      (should (= (nth 3 call) 1))                    ; ... context is not
      (should (= (nth 4 call) 13))
      (should-not (nth 5 call)))))                   ; global cache nil

(ert-deftest fe-ctx-handler-error-does-not-escape ()
  (fe-test--with-handlers (lambda (_c _w) (error "boom")) #'fe-test--post-handler
    (goto-char 5)
    (let ((this-command 'self-insert-command)
          (inhibit-message t))
      (should (progn (face-extra--pre-command) t))
      ;; The failing pre handler must not stop the post phase.
      (face-extra--post-command))
    (should (= (length fe-test--post-calls) 1))))

(ert-deftest fe-ctx-prev-beg-is-nil-at-buffer-start-and-cached ()
  (fe-test--with-handlers #'fe-test--pre-handler nil
    (goto-char 5)
    (let ((this-command 'self-insert-command))
      (face-extra--pre-command))
    (should-not (face-extra-line-prev-beg face-extra--line-ctx))))

;;; -----------------------------------------------------------------------
;;; Wrap prediction and natural-width bookkeeping (step 3c)
;;; -----------------------------------------------------------------------

(defun fe-test--ctx (&rest slots)
  "Return a line context with SLOTS (a plist: :natural 100 :avail 110 ...)."
  (let ((ctx (face-extra--make-line)))
    (setf (face-extra-line-beg ctx) 1
          (face-extra-line-start-beg ctx) (or (plist-get slots :start-beg) 1)
          (face-extra-line-natural ctx) (plist-get slots :natural)
          (face-extra-line-avail ctx) (plist-get slots :avail)
          (face-extra-line-edit-px ctx) (plist-get slots :px)
          (face-extra-line-edit-px-bound ctx) (plist-get slots :bound)
          (face-extra-line-next-word ctx) (plist-get slots :nw)
          (face-extra-line-break-px ctx) (plist-get slots :sp)
          (face-extra-line-first-word ctx) (plist-get slots :fw)
          (face-extra-line-first-word-break ctx) (plist-get slots :fb)
          (face-extra-line-first-word-edit ctx) (plist-get slots :fwe)
          (face-extra-line-edit-pos ctx) (plist-get slots :pos)
          (face-extra-line-prev-slack ctx) (plist-get slots :ps))
    ctx))

(ert-deftest fe-wrap/delete-in-first-word-backflows-when-it-fits-up ()
  (let ((this-command 'delete-backward-char))
    ;; A word ending at a newline (:fb 0): 40 - 8 = 32 <= 32 fits.
    (should (eq 'backflow (face-extra--predict-wrap
                           (fe-test--ctx :fw 40 :fb 0 :px 8 :ps 35))))
    (should (eq 'backflow (face-extra--predict-wrap
                           (fe-test--ctx :fw 40 :fb 0 :px 8 :ps 32))))
    (should-not (face-extra--predict-wrap
                 (fe-test--ctx :fw 40 :fb 0 :px 8 :ps 31)))
    ;; Ending in a space (:fb 5) the space has to fit too: 32 + 5 = 37.
    (should (eq 'backflow (face-extra--predict-wrap
                           (fe-test--ctx :fw 40 :fb 5 :px 8 :ps 37))))
    (should-not (face-extra--predict-wrap
                 (fe-test--ctx :fw 40 :fb 5 :px 8 :ps 36)))
    ;; Unknown inputs (including an unmeasurable space): nothing.
    (should-not (face-extra--predict-wrap (fe-test--ctx :fb 0 :px 8 :ps 99)))
    (should-not (face-extra--predict-wrap (fe-test--ctx :fw 40 :px 8 :ps 99)))
    (should-not (face-extra--predict-wrap (fe-test--ctx :fw 40 :fb 0 :ps 99)))
    (should-not (face-extra--predict-wrap (fe-test--ctx :fw 40 :fb 0 :px 8)))
    ;; Wins over underflow when both hold.
    (should (eq 'backflow (face-extra--predict-wrap
                           (fe-test--ctx :natural 750 :avail 764 :px 8
                                         :nw 12 :sp 5 :fw 40 :fb 0 :ps 35))))
    ;; Insertion never backflows.
    (let ((this-command 'self-insert-command))
      (should-not (face-extra--predict-wrap
                   (fe-test--ctx :fw 40 :fb 0 :px 8 :ps 35))))))

(ert-deftest fe-wrap/fill-measures-first-word-only-for-edits-inside-it ()
  (with-temp-buffer
    (insert "xx wordle yy")
    (setq face-extra--char-width-cache nil)
    (dolist (c '(?w ?o ?r ?d ?l ?e ?\s))
      (puthash (cons (cons nil c) nil) 10 (face-extra--char-cache)))
    (put-text-property 4 5 face-extra-line-prev-slack-prop 65)
    (let ((this-command 'delete-backward-char))
      (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) nil)))
        ;; The buffer has no newline, so a line starting at 4 is a
        ;; continuation.  Line [4,13) starts at `wordle'; point is after
        ;; the `d', so the deleted character (pos 7) is inside the word.
        (let ((ctx (face-extra--make-line)))
          (goto-char 8)
          (face-extra--fill-line-context ctx 4 13)
          (should (eq 'continuation (face-extra-line-kind ctx)))
          (should (= 65 (face-extra-line-prev-slack ctx)))
          ;; `wordle' (60) in characters; the space after it (10) apart.
          (should (= 60 (face-extra-line-first-word ctx)))
          (should (= 10 (face-extra-line-first-word-break ctx)))
          ;; 60 - 10 + 10 = 60 <= 65, but not <= 59: the space counts.
          (should (eq 'backflow (face-extra--predict-wrap ctx)))
          (setf (face-extra-line-prev-slack ctx) 59)
          (should-not (face-extra--predict-wrap ctx)))
        ;; Deleting the space after the word (pos 10): not the first word.
        (let ((ctx (face-extra--make-line)))
          (goto-char 11)
          (face-extra--fill-line-context ctx 4 13)
          (should-not (face-extra-line-first-word ctx)))
        ;; A first word that ends the buffer needs no break room.
        (erase-buffer)
        (insert "xx wordle")
        (let ((ctx (face-extra--make-line)))
          (goto-char 8)
          (face-extra--fill-line-context ctx 4 10)
          (should (= 60 (face-extra-line-first-word ctx)))
          (should (= 0 (face-extra-line-first-word-break ctx))))))))

(ert-deftest fe-wrap/insert-overflows-only-when-it-does-not-fit ()
  (let ((this-command 'self-insert-command))
    (should (eq 'overflow (face-extra--predict-wrap
                           (fe-test--ctx :natural 750 :avail 764 :px 15))))
    (should-not (face-extra--predict-wrap
                 (fe-test--ctx :natural 750 :avail 764 :px 14)))
    ;; Uncached key: the conservative bound stands in.
    (should (eq 'overflow (face-extra--predict-wrap
                           (fe-test--ctx :natural 750 :avail 764 :bound 20))))
    (should-not (face-extra--predict-wrap
                 (fe-test--ctx :natural 750 :avail 764)))))

(ert-deftest fe-wrap/unknown-inputs-predict-nothing ()
  (let ((this-command 'self-insert-command))
    (should-not (face-extra--predict-wrap (fe-test--ctx :avail 764 :px 99)))
    (should-not (face-extra--predict-wrap (fe-test--ctx :natural 750 :px 99)))
    ;; An edit that belongs to the previous line says nothing about this one.
    (should-not (face-extra--predict-wrap
                 (fe-test--ctx :natural 750 :avail 764 :px 99 :start-beg 0)))))

(ert-deftest fe-wrap/delete-underflows-when-next-word-and-space-fit ()
  (let ((this-command 'delete-backward-char))
    ;; 764 - (750 - 8) = 22 >= 12 + 5
    (should (eq 'underflow (face-extra--predict-wrap
                            (fe-test--ctx :natural 750 :avail 764 :px 8
                                          :nw 12 :sp 5))))
    ;; 22 < 18 + 5
    (should-not (face-extra--predict-wrap
                 (fe-test--ctx :natural 750 :avail 764 :px 8 :nw 18 :sp 5)))
    ;; Next-word width or break space unknown: no prediction.
    (should-not (face-extra--predict-wrap
                 (fe-test--ctx :natural 750 :avail 764 :px 8 :sp 5)))
    (should-not (face-extra--predict-wrap
                 (fe-test--ctx :natural 750 :avail 764 :px 8 :nw 12)))))

(ert-deftest fe-wrap/commands-outside-the-lists-predict-nothing ()
  (let ((this-command 'evil-change))
    (should-not (face-extra--predict-wrap
                 (fe-test--ctx :natural 750 :avail 764 :px 99 :nw 1 :sp 1)))))

(ert-deftest fe-wrap/update-natural-after-insertion ()
  (with-temp-buffer
    (insert "abc")
    (setq face-extra--char-width-cache nil)
    (puthash (cons (cons nil ?c) nil) 8 (face-extra--char-cache))
    (goto-char 4)                       ; just typed the `c'
    (let ((this-command 'self-insert-command))
      ;; Fits: stored width 100 -> 108, no wrap.
      (should-not (face-extra--update-natural
                   (fe-test--ctx :natural 100.0 :avail 110)))
      (should (= 108.0 (get-text-property 1 face-extra-line-natural-prop)))
      ;; Does not fit: reported as overflow.
      (should (eq 'overflow (face-extra--update-natural
                             (fe-test--ctx :natural 100.0 :avail 105))))
      (should (= 108.0 (get-text-property 1 face-extra-line-natural-prop))))))

(ert-deftest fe-wrap/update-natural-after-deletion-discovers-underflow ()
  (with-temp-buffer
    (insert "ab")
    (let ((this-command 'delete-backward-char))
      (should (eq 'underflow
                  (face-extra--update-natural
                   (fe-test--ctx :natural 100.0 :avail 110 :px 8 :nw 10 :sp 5))))
      (should (= 92.0 (get-text-property 1 face-extra-line-natural-prop))))))

(ert-deftest fe-wrap/update-natural-leaves-other-lines-and-unknowns-alone ()
  (with-temp-buffer
    (insert "ab")
    (put-text-property 1 2 face-extra-line-natural-prop 100.0)
    (let ((this-command 'delete-backward-char))
      ;; Edit belongs to the previous line: stored width untouched.
      (should-not (face-extra--update-natural
                   (fe-test--ctx :natural 100.0 :avail 110 :px 8 :start-beg 0)))
      (should (= 100.0 (get-text-property 1 face-extra-line-natural-prop)))
      ;; Width of the deleted character unknown: the stored value is dropped
      ;; rather than left stale.
      (should-not (face-extra--update-natural
                   (fe-test--ctx :natural 100.0 :avail 110)))
      (should-not (get-text-property 1 face-extra-line-natural-prop)))))

(ert-deftest fe-wrap/fill-reads-stored-metadata-and-deleted-width ()
  (with-temp-buffer
    (insert "ab cd")
    (setq face-extra--char-width-cache nil)
    (puthash (cons (cons nil ?b) nil) 7 (face-extra--char-cache))
    (puthash (cons (cons nil ?\s) nil) 5 (face-extra--char-cache))
    (put-text-property 1 2 face-extra-line-natural-prop 123.0)
    (put-text-property 1 2 face-extra-line-next-word-prop 31)
    (goto-char 3)                       ; after `b'
    (let ((ctx (face-extra--make-line))
          (this-command 'delete-backward-char))
      ;; Line [1,4): `ab ' with a break space.
      (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) nil)))
        (face-extra--fill-line-context ctx 1 4))
      (should (= 123.0 (face-extra-line-natural ctx)))
      (should (= 31 (face-extra-line-next-word ctx)))
      (should (= 7 (face-extra-line-edit-px ctx)))
      (should (= 5 (face-extra-line-break-px ctx)))
      (should-not (face-extra-line-avail ctx)))))

(ert-deftest fe-wrap/wrap-reaches-pre-and-post-handlers ()
  (fe-test--with-handlers #'fe-test--pre-handler #'fe-test--post-handler
    (goto-char 5)
    (cl-letf (((symbol-function 'face-extra--predict-wrap)
               (lambda (_ctx) 'overflow)))
      (let ((this-command 'self-insert-command))
        (face-extra--pre-command)))
    (should (eq 'overflow (nth 7 (car fe-test--pre-calls))))
    (face-extra--post-command)
    ;; The post handler gets the predicted wrap.
    (should (eq 'overflow (nth 1 (car fe-test--post-calls))))))

(ert-deftest fe-wrap/wrap-drops-the-cache-before-the-handlers-run ()
  (let (seen)
    (fe-test--with-handlers #'fe-test--pre-handler
                            (lambda (_ctx _wrap)
                              (setq seen (list (face-extra-vline-beg)
                                               (face-extra-vline-next-beg))))
      (face-extra--vline-set 1 12)
      (goto-char 5)
      (cl-letf (((symbol-function 'face-extra--predict-wrap)
                 (lambda (_ctx) 'overflow)))
        (let ((this-command 'self-insert-command))
          (face-extra--pre-command)))
      ;; Predicting does not drop it (the pre-change handlers read CTX), ...
      (should (= 1 (face-extra-vline-beg)))
      (face-extra--post-command)
      ;; ... the post-command does, before the handlers run (a reflow's
      ;; forced jit-lock would otherwise narrow with the stale end).
      (should (equal '(nil nil) seen))
      (should (eq 'overflow face-extra--last-wrap)))))

(ert-deftest fe-wrap/no-wrap-keeps-the-cache ()
  (let (seen)
    (fe-test--with-handlers #'fe-test--pre-handler
                            (lambda (_ctx _wrap)
                              (setq seen (face-extra-vline-beg)))
      (face-extra--vline-set 1 12)
      (goto-char 5)
      (cl-letf (((symbol-function 'face-extra--predict-wrap)
                 (lambda (_ctx) nil)))
        (let ((this-command 'self-insert-command))
          (face-extra--pre-command)))
      (face-extra--post-command)
      (should (= 1 seen))
      (should-not face-extra--last-wrap))))

(defmacro fe-test--with-fake-prev-line (prev calls &rest body)
  "Run BODY with `vertical-motion' -1 stubbed to land on PREV.
CALLS is a symbol counting the calls."
  (declare (indent 2))
  `(let ((,calls 0))
     (cl-letf (((symbol-function 'vertical-motion)
                (lambda (fe--k &rest _)
                  (cl-incf ,calls)
                  (when (= fe--k -1) (goto-char ,prev))
                  fe--k)))
       ,@body)))

(ert-deftest fe-wrap/backflow-moves-start-beg-to-previous-line ()
  (fe-test--with-handlers #'fe-test--pre-handler #'fe-test--post-handler
    (face-extra--vline-set 13 20)
    (goto-char 15)
    (cl-letf (((symbol-function 'face-extra--predict-wrap)
               (lambda (_ctx) 'backflow)))
      (fe-test--with-fake-prev-line 6 n
        (let ((this-command 'delete-backward-char))
          (face-extra--pre-command))
        (should (= 1 n))))
    ;; The handler already sees re-work starting on the previous line, and
    ;; the context still describes the edited line.
    (should (= 6 (nth 5 (car fe-test--pre-calls))))
    (should (= 13 (nth 0 (car fe-test--pre-calls))))
    (should (eq 'backflow (nth 7 (car fe-test--pre-calls))))
    (face-extra--post-command)
    (should (eq 'backflow (nth 1 (car fe-test--post-calls))))))

;;; -----------------------------------------------------------------------
;;; Safe deletions keep the visual-line cache (step 3d)
;;; -----------------------------------------------------------------------

(ert-deftest fe-safe/verdict-needs-every-input ()
  (with-temp-buffer
    (insert "I am a fish and so are you")
    (let ((this-command 'delete-backward-char)
          (full '(:natural 700 :avail 764 :px 8 :nw 40 :sp 5 :pos 3)))
      ;; Everything known, no wrap, a letter: safe.
      (should (face-extra--boundary-safe-p (apply #'fe-test--ctx full) nil))
      ;; A predicted wrap is never safe.
      (should-not (face-extra--boundary-safe-p (apply #'fe-test--ctx full)
                                               'underflow))
      ;; Any unknown input: cannot tell.
      (dolist (k '(:natural :avail :px :nw :sp :pos))
        (let ((slots (copy-sequence full)))
          (setq slots (cl-loop for (key val) on slots by #'cddr
                               unless (eq key k) append (list key val)))
          (should-not (face-extra--boundary-safe-p
                       (apply #'fe-test--ctx slots) nil))))
      ;; Whitespace can glue words: never safe.
      (should-not (face-extra--boundary-safe-p
                   (apply #'fe-test--ctx :pos 2 (cl-loop for (k v) on full
                                                         by #'cddr
                                                         unless (eq k :pos)
                                                         append (list k v)))
                   nil))
      ;; The edit belongs to the previous line.
      (should-not (face-extra--boundary-safe-p
                   (apply #'fe-test--ctx :start-beg 0 full) nil))
      ;; Insertions are not covered.
      (let ((this-command 'self-insert-command))
        (should-not (face-extra--boundary-safe-p (apply #'fe-test--ctx full)
                                                 nil))))))

(ert-deftest fe-safe/first-word-edit-also-needs-backflow-inputs ()
  (with-temp-buffer
    (insert "I am a fish and so are you")
    (let ((this-command 'delete-backward-char)
          (base '(:natural 700 :avail 764 :px 8 :nw 40 :sp 5 :pos 3 :fwe t)))
      (should-not (face-extra--boundary-safe-p (apply #'fe-test--ctx base) nil))
      (should-not (face-extra--boundary-safe-p
                   (apply #'fe-test--ctx :fw 40 :fb 5 base) nil))
      (should (face-extra--boundary-safe-p
               (apply #'fe-test--ctx :fw 40 :fb 5 :ps 30 base) nil)))))

(ert-deftest fe-restamp/fontifies-before-it-measures ()
  ;; Measuring an unfontified line re-enters the pass-3 walk, which stamps
  ;; the line; a second stamp over that would store the justified width as
  ;; the natural one.  The restamp therefore fontifies first and stamps
  ;; itself only a line the walk did not stamp.
  (skip-unless (require 'horizontal-layout nil t))
  (dolist (walk-stamps '(t nil))
    (with-temp-buffer
      (insert "I am a fish and so are you")
      (let ((ctx (face-extra--make-line))
            (events nil))
        (setf (face-extra-line-beg ctx) 1
              (face-extra-line-start-beg ctx) 1)
        (cl-letf (((symbol-function 'vertical-motion)
                   (lambda (&rest _) (goto-char 13) 1))
                  ((symbol-function 'jit-lock-fontify-now)
                   (lambda (&rest _)
                     (push 'fontify events)
                     (when walk-stamps
                       (put-text-property 1 2 text-align--line-justified-prop
                                          t))))
                  ((symbol-function 'text-align--stamp)
                   (lambda (&rest _) (push 'stamp events))))
          (text-align--post-command-delete-restamp ctx))
        (should (equal (nreverse events)
                       (if walk-stamps '(fontify) '(fontify stamp))))))))

(defmacro fe-test--with-verdict (verdict &rest body)
  "Run BODY in the handler scratch buffer with `boundary-safe' set to VERDICT."
  (declare (indent 1))
  `(fe-test--with-handlers #'fe-test--pre-handler #'fe-test--post-handler
     (cl-letf (((symbol-function 'face-extra--boundary-safe-p)
                (lambda (&rest _) ,verdict)))
       ,@body)))

(ert-deftest fe-safe/judged-deletion-keeps-the-cache ()
  (fe-test--with-verdict t
    (goto-char 6)
    (let ((this-command 'delete-backward-char))
      (face-extra--pre-command)
      (delete-region 5 6))
    ;; Markers moved with the deletion: line [1,12).
    (should (= 1 (face-extra-vline-beg)))
    (should (= 12 (face-extra-vline-next-beg)))))

(ert-deftest fe-safe/other-deletions-still-invalidate ()
  ;; Not judged safe.
  (fe-test--with-verdict nil
    (goto-char 6)
    (let ((this-command 'delete-backward-char))
      (face-extra--pre-command)
      (delete-region 5 6))
    (should-not (face-extra-vline-beg)))
  ;; Judged safe, but a different deletion than the one judged.
  (fe-test--with-verdict t
    (goto-char 6)
    (let ((this-command 'delete-backward-char))
      (face-extra--pre-command)
      (delete-region 8 9))
    (should-not (face-extra-vline-beg)))
  ;; Judged safe, but more than one character went.
  (fe-test--with-verdict t
    (goto-char 6)
    (let ((this-command 'delete-backward-char))
      (face-extra--pre-command)
      (delete-region 4 6))
    (should-not (face-extra-vline-beg)))
  ;; A verdict does not outlive its command.
  (fe-test--with-verdict t
    (goto-char 6)
    (let ((this-command 'delete-backward-char))
      (face-extra--pre-command))
    (face-extra--post-command)
    (delete-region 5 6)
    (should-not (face-extra-vline-beg))))

(ert-deftest fe-ctx-start-beg-is-prev-line-for-backspace-at-bol ()
  (with-temp-buffer
    (insert (make-string 40 ?x))
    (let ((ctx (face-extra--make-line))
          (this-command 'delete-backward-char))
      (goto-char 21)
      (fe-test--with-fake-prev-line 11 n
        (face-extra--fill-line-context ctx 21 31)
        (should (= 1 n)))
      (should (= (face-extra-line-beg ctx) 21))
      (should (= (face-extra-line-edit-pos ctx) 20))
      (should (= (face-extra-line-start-beg ctx) 11)))))

(ert-deftest fe-ctx-start-beg-is-beg-for-edits-inside-the-line ()
  (with-temp-buffer
    (insert (make-string 40 ?x))
    (let ((ctx (face-extra--make-line)))
      (dolist (cmd '(delete-backward-char delete-forward-char
                     self-insert-command))
        (let ((this-command cmd))
          (goto-char 25)
          (fe-test--with-fake-prev-line 11 n
            (face-extra--fill-line-context ctx 21 31)
            ;; No `vertical-motion' unless the edit belongs to the line above.
            (should (= 0 n)))
          (should (= (face-extra-line-start-beg ctx) 21))))
      ;; Forward delete and insertion at BOL itself stay on this line.
      (dolist (cmd '(delete-forward-char self-insert-command))
        (let ((this-command cmd))
          (goto-char 21)
          (fe-test--with-fake-prev-line 11 n
            (face-extra--fill-line-context ctx 21 31)
            (should (= 0 n)))
          (should (= (face-extra-line-start-beg ctx) 21)))))))

(ert-deftest fe-ctx-start-beg-falls-back-to-beg-without-a-previous-line ()
  (with-temp-buffer
    (insert (make-string 40 ?x))
    (let ((ctx (face-extra--make-line))
          (this-command 'delete-backward-char))
      (goto-char 21)
      ;; Stub lands on BEG itself: no previous visual line.
      (fe-test--with-fake-prev-line 21 n
        (face-extra--fill-line-context ctx 21 31))
      (should (= (face-extra-line-start-beg ctx) 21)))))

(ert-deftest fe-registry-rejects-retired-and-misplaced-change-keys ()
  (let ((face-extra--registry   (copy-hash-table face-extra--registry))
        (face-extra--pass-order (copy-hash-table face-extra--pass-order)))
    (should-error (face-extra-define-property 'fe-test-ctx
                    :pass 3 :mode 'fe-test-ctx-mode :apply #'ignore
                    :before-keystroke #'ignore))
    (should-error (face-extra-define-property 'fe-test-ctx
                    :pass 2 :mode 'fe-test-ctx-mode :apply #'ignore
                    :pre-change #'ignore))))

(ert-deftest fe-vline-property-only-change-keeps-cache ()
  ;; Stamping text properties calls `after-change-functions' with the same
  ;; arguments as a one-character replacement; it must not drop the cache.
  (fe-test--with-vline 1 13
    (put-text-property 5 6 'display '(space :width 3))
    (put-text-property 1 13 'face 'bold)
    (should (= (face-extra-vline-beg) 1))
    (should (= (face-extra-vline-next-beg) 13))
    ;; Real character changes are still seen: a deletion drops it.
    (delete-region 3 6)
    (should-not (face-extra-vline-beg))))

(ert-deftest fe-vline-insertion-mid-line-still-keeps-cache ()
  ;; Insertions can only wrap a word DOWN, which the overflow prediction
  ;; and the reflow refresh handle, so ordinary typing must stay a hit.
  (fe-test--with-vline 1 13
    (goto-char 5) (insert "a")
    (goto-char 6) (insert "b")
    (should (= (face-extra-vline-beg) 1))
    (should (= (face-extra-vline-next-beg) 15))))

(ert-deftest fe-vline-debug-stats-attribute-invalidations ()
  (fe-test--with-vline 1 13
    (setq face-extra-vline-debug t)
    (face-extra-vline-stats-reset)
    (goto-char 5) (insert "\n")         ; after-change: newline
    (should (eq 1 (cdr (assq 'inv:after-change-newline face-extra--vline-stats))))
    ;; Already invalid: a second invalidation is not counted.
    (face-extra-vline-invalidate 'reflow)
    (should-not (assq 'inv:reflow face-extra--vline-stats))
    (face-extra--vline-set 1 13)
    (face-extra-vline-invalidate 'reflow)
    (should (eq 1 (cdr (assq 'inv:reflow face-extra--vline-stats))))))

(ert-deftest fe-vline-invalidate-cache-drops-line ()
  (fe-test--with-vline 1 13
    (face-extra--invalidate-cache)
    (should-not (face-extra-vline-beg))))

;;; -----------------------------------------------------------------------
;;; Character and word widths (step 3a)
;;; -----------------------------------------------------------------------

(defmacro fe-test--with-measure (text calls &rest body)
  "Run BODY in a temp buffer holding TEXT with measurement stubbed.
`window-text-pixel-size' returns 7 px per character in the measured range
and increments the symbol CALLS; a window is faked."
  (declare (indent 2))
  `(with-temp-buffer
     (insert ,text)
     (setq face-extra--char-width-cache nil)
     (let ((,calls 0))
       (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) 'fake-win))
                 ((symbol-function 'window-body-width) (lambda (&rest _) 800))
                 ((symbol-function 'window-text-pixel-size)
                  (lambda (_w from to &rest _)
                    (cl-incf ,calls)
                    (list (* 7 (- to from)) 20))))
         ,@body))))

(ert-deftest fe-width/full-cache-sums-without-measuring ()
  (fe-test--with-measure " abc " n
    (dolist (c '(?a ?b ?c))
      (puthash (cons (cons nil c) nil) 5 (face-extra--char-cache)))
    (should (= 15 (face-extra-word-pixel-width 2 5)))
    (should (= 0 n))))

(ert-deftest fe-width/miss-measures-chars-and-fills-cache ()
  (fe-test--with-measure " abc " n
    ;; Each missing character is measured on its own (7 px each) and cached.
    (should (= 21 (face-extra-word-pixel-width 2 5)))
    (should (= 3 n))
    (should (= 3 (hash-table-count (face-extra--char-cache))))
    ;; Now fully cached: a second call sums and does not measure.
    (should (= 21 (face-extra-word-pixel-width 2 5)))
    (should (= 3 n))))

(ert-deftest fe-width/only-missing-chars-are-measured ()
  (fe-test--with-measure " abc " n
    (puthash (cons (cons nil ?a) nil) 5 (face-extra--char-cache))
    ;; a is cached (5 px); b and c are measured (7 px each).
    (should (= 19 (face-extra-word-pixel-width 2 5)))
    (should (= 2 n))))

(ert-deftest fe-width/never-returns-a-partial-sum ()
  (with-temp-buffer
    (insert " abc ")
    (setq face-extra--char-width-cache nil)
    (puthash (cons (cons nil ?a) nil) 5 (face-extra--char-cache))
    ;; b and c are missing and no window is available: nil, not 5.
    (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) nil)))
      (should-not (face-extra-word-pixel-width 2 5)))))

(ert-deftest fe-width/invisible-and-empty-ranges-are-nil ()
  (fe-test--with-measure " abc " n
    (put-text-property 2 5 'invisible t)
    (should-not (face-extra-word-pixel-width 2 5))
    (should-not (face-extra-word-pixel-width 3 3))
    (should-not (face-extra-char-pixel-width 2))
    (should (= 0 n))
    (should (= 0 (hash-table-count (face-extra--char-cache))))))

(ert-deftest fe-width/unfontified-faceless-text-is-not-measured ()
  ;; Under jit-lock, text with no `fontified' and no face will be given its
  ;; face by the fontification a measurement triggers: not measured, not
  ;; cached (the key would name no face), and a word through it is unknown.
  (fe-test--with-measure " abc " n
    (setq-local jit-lock-mode t)
    (should-not (face-extra-char-pixel-width 2))
    (should-not (face-extra-word-pixel-width 2 5))
    (should (= 0 n))
    (should (= 0 (hash-table-count (face-extra--char-cache))))))

(ert-deftest fe-width/unfontified-text-with-a-face-is-measured ()
  ;; Just-typed text is marked unfontified by jit-lock but inherits the
  ;; neighbour's face, so its key is right and live justify needs its width.
  (fe-test--with-measure " abc " n
    (setq-local jit-lock-mode t)
    (put-text-property 2 3 'face 'body)
    (should (= 7 (face-extra-char-pixel-width 2)))
    (should (= 1 n))
    (should (gethash (cons (cons 'body ?a) nil) (face-extra--char-cache))))
  ;; Fontified text without a face is ordinary text and is measured.
  (fe-test--with-measure " abc " n
    (setq-local jit-lock-mode t)
    (put-text-property 2 3 'fontified t)
    (should (= 7 (face-extra-char-pixel-width 2)))
    (should (= 1 n)))
  ;; Without jit-lock the guard does not apply.
  (fe-test--with-measure " abc " n
    (should (= 7 (face-extra-char-pixel-width 2)))
    (should (= 1 n))))

(ert-deftest fe-width/measurement-excludes-line-and-wrap-prefix ()
  ;; Live: the same character measured 44 px at a wrapped line start and
  ;; 8 px mid-line, the difference being the wrap-prefix.  The measurement
  ;; must see the character without either prefix and leave them in place.
  (with-temp-buffer
    (insert "x\nabc ")
    (setq face-extra--char-width-cache nil)
    (let ((lp '(space :width 9 :height 30))
          (wp '(space :width 36))
          (seen nil))
      (put-text-property 3 4 'line-prefix lp)
      (put-text-property 3 4 'wrap-prefix wp)
      (set-buffer-modified-p nil)
      (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) 'fake-win))
                ((symbol-function 'window-body-width) (lambda (&rest _) 800))
                ((symbol-function 'window-text-pixel-size)
                 (lambda (_w from to &rest _)
                   (push (list (get-text-property from 'line-prefix)
                               (get-text-property from 'wrap-prefix))
                         seen)
                   (list (* 7 (- to from)) 20))))
        (should (= 21 (face-extra-word-pixel-width 3 6))))
      (should (equal seen '((nil nil) (nil nil) (nil nil))))
      (should (equal (get-text-property 3 'line-prefix) lp))
      (should (equal (get-text-property 3 'wrap-prefix) wp))
      (should-not (buffer-modified-p))
      (should (= 3 (hash-table-count (face-extra--char-cache)))))))

(ert-deftest fe-width/cache-is-buffer-local-and-cleared-by-invalidate ()
  (let ((other (generate-new-buffer " *fe-width-other*")))
    (unwind-protect
        (with-temp-buffer
          (puthash 'k 1 (face-extra--char-cache))
          (should (= 1 (hash-table-count face-extra--char-width-cache)))
          (with-current-buffer other
            (should-not face-extra--char-width-cache))
          (face-extra--invalidate-cache)
          (should-not face-extra--char-width-cache))
      (kill-buffer other))))

;;; -----------------------------------------------------------------------
;;; Reservations (step 4a)
;;; -----------------------------------------------------------------------

(defvar fe-test-res-mode nil "Mode variable guarding the test reservations.")

(defmacro fe-test--with-reserves (providers &rest body)
  "Run BODY in a temp buffer with PROVIDERS registered as reservations.
PROVIDERS is a list of (NAME . FN), FN as for `:reserve'.  One pixel per
`:width' unit is 9, as measured live.  `fe-test-res-mode' is on."
  (declare (indent 1))
  `(with-temp-buffer
     (let ((face-extra--registry (copy-hash-table face-extra--registry))
           (fe-test-res-mode t))
       (dolist (p ,providers)
         (puthash (cons (car p) 2)
                  (list :pass 2 :mode 'fe-test-res-mode :apply #'ignore
                        :reserve (cdr p))
                  face-extra--registry))
       (cl-letf (((symbol-function 'face-extra-space-unit-px)
                  (lambda (&rest _) 9)))
         ,@body))))

(defun fe-test--res-left (face _kind) (and (eq face 'fe-res-face) '(4)))
(defun fe-test--res-right (face _kind) (and (eq face 'fe-res-face) '(nil . 2)))
(defun fe-test--res-hang (face kind)
  (and (eq face 'fe-res-face) (eq kind 'continuation) '(3)))

(ert-deftest fe-reserve/define-property-rejects-non-function ()
  (let ((face-extra--registry   (copy-hash-table face-extra--registry))
        (face-extra--pass-order (copy-hash-table face-extra--pass-order)))
    (should-error (face-extra-define-property 'fe-test-res
                    :pass 2 :mode 'fe-test-res-mode :apply #'ignore
                    :reserve 'not-a-function-at-all-1))
    (face-extra-define-property 'fe-test-res
      :pass 2 :mode 'fe-test-res-mode :apply #'ignore
      :reserve #'fe-test--res-left)
    (should (eq #'fe-test--res-left
                (plist-get (gethash '(fe-test-res . 2) face-extra--registry)
                           :reserve)))))

(ert-deftest fe-reserve/sums-all-providers-in-pixels ()
  (fe-test--with-reserves '((a . fe-test--res-left) (b . fe-test--res-right)
                            (c . fe-test--res-hang))
    (insert (propertize "text" 'face 'fe-res-face))
    ;; 4 units left, 2 right: 36 and 18 px.  The hang is continuation only.
    (should (equal '(36 . 18) (face-extra-line-reserve 1 'first)))
    (should (equal '(63 . 18) (face-extra-line-reserve 1 'continuation)))))

(ert-deftest fe-reserve/mode-off-and-no-face-reserve-nothing ()
  (fe-test--with-reserves '((a . fe-test--res-left))
    (insert (propertize "text" 'face 'fe-res-face) "plain")
    (should (equal '(0 . 0) (face-extra-line-reserve 5 'first))) ; no face
    (let ((fe-test-res-mode nil))
      (should (equal '(0 . 0) (face-extra-line-reserve 1 'first))))
    (should (equal '(36 . 0) (face-extra-line-reserve 1 'first)))))

(ert-deftest fe-reserve/finds-the-value-on-any-face-at-the-position ()
  ;; (org-link-id org-quote): the first face has nothing, the second does.
  (fe-test--with-reserves '((a . fe-test--res-left))
    (insert (propertize "text" 'face '(fe-other-face fe-res-face)))
    (should (equal '(36 . 0) (face-extra-line-reserve 1 'first)))
    (put-text-property 1 5 'face nil)
    (put-text-property 1 5 'font-lock-face '(fe-other-face fe-res-face))
    (should (equal '(36 . 0) (face-extra-line-reserve 1 'first)))))

(ert-deftest fe-reserve/unit-is-the-frame-column-width ()
  (should (= (frame-char-width) (face-extra-space-unit-px))))

(ert-deftest fe-reserve/context-avail-is-net-of-the-reservation ()
  (fe-test--with-reserves '((a . fe-test--res-left) (b . fe-test--res-right)
                            (c . fe-test--res-hang))
    (insert (propertize "aa bb cc dd ee" 'face 'fe-res-face))
    (let ((ctx (face-extra--make-line))
          (this-command 'ignore))
      (cl-letf (((symbol-function 'get-buffer-window)
                 (lambda (&rest _) 'fake-win))
                ((symbol-function 'window-body-width)
                 (lambda (&rest _) 800)))
        ;; A first line: left 36, right 18.
        (face-extra--fill-line-context ctx 1 8)
        (should (eq 'first (face-extra-line-kind ctx)))
        (should (= 36 (face-extra-line-left ctx)))
        (should (= 18 (face-extra-line-right ctx)))
        (should (= (- 800 36 18) (face-extra-line-avail ctx)))
        ;; A continuation line adds the hang (27 px) on the left.
        (face-extra--fill-line-context ctx 4 8)
        (should (eq 'continuation (face-extra-line-kind ctx)))
        (should (= 63 (face-extra-line-left ctx)))
        (should (= (- 800 63 18) (face-extra-line-avail ctx)))))))

(ert-deftest fe-reserve/context-without-a-window-has-no-avail ()
  (fe-test--with-reserves '((a . fe-test--res-left))
    (insert (propertize "aa bb cc" 'face 'fe-res-face))
    (let ((ctx (face-extra--make-line))
          (this-command 'ignore))
      (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) nil)))
        (face-extra--fill-line-context ctx 1 5))
      (should-not (face-extra-line-avail ctx))
      (should-not (face-extra-line-left ctx)))))

;;; -----------------------------------------------------------------------
;;; Run
;;; -----------------------------------------------------------------------

;;; Typing gate between commands (step 6)

(ert-deftest fe-gate/running-typing-command ()
  (let ((this-command 'self-insert-command) (last-command 'next-line))
    (should (face-extra--current-typing-command-p))))

(ert-deftest fe-gate/running-other-command-ignores-last-typing ()
  ;; A command that is running decides, whatever came before it.
  (let ((this-command 'next-line) (last-command 'self-insert-command))
    (should-not (face-extra--current-typing-command-p))))

(ert-deftest fe-gate/between-commands-uses-last-command ()
  ;; Redisplay after a keystroke: this-command is nil, last-command is the
  ;; keystroke that just finished.
  (let ((this-command nil) (last-command 'self-insert-command))
    (should (face-extra--current-typing-command-p)))
  (let ((this-command nil) (last-command 'next-line))
    (should-not (face-extra--current-typing-command-p)))
  (let ((this-command nil) (last-command nil))
    (should-not (face-extra--current-typing-command-p))))

;;; Typing gate only for the edited chunk (step 7)

(defmacro fe-gate--with-ctx (sb nb &rest body)
  "Run BODY in a temp buffer whose line context is [SB, NB)."
  (declare (indent 2))
  `(with-temp-buffer
     (insert (make-string 200 ?x))
     (goto-char 1)                      ; jit-lock runs with point at chunk start
     (setq face-extra--line-ctx (face-extra--make-line))
     (setf (face-extra-line-start-beg face-extra--line-ctx) ,sb
           (face-extra-line-next-beg face-extra--line-ctx) ,nb)
     ,@body))

(ert-deftest fe-gate/edit-pos-in-chunk ()
  (fe-gate--with-ctx 100 150
    (should (= 100 (face-extra--typing-edit-pos 50 120)))
    (should (= 110 (face-extra--typing-edit-pos 110 200)))))

(ert-deftest fe-gate/edit-pos-chunk-ahead-of-edit-is-nil ()
  ;; point is 1 = the chunk start; a point test would say "in chunk".
  (fe-gate--with-ctx 100 150
    (should-not (face-extra--typing-edit-pos 150 200))
    (should-not (face-extra--typing-edit-pos 1 100))))

(ert-deftest fe-gate/edit-pos-without-context-uses-point ()
  (with-temp-buffer
    (insert (make-string 200 ?x))
    (setq face-extra--line-ctx nil)
    (goto-char 120)
    (should (= 120 (face-extra--typing-edit-pos 100 150)))
    (should-not (face-extra--typing-edit-pos 150 200))))

(ert-deftest fe-gate/record-flushed-merges-overlap-replaces-disjoint ()
  (with-temp-buffer
    (setq face-extra--pass3-last-flushed-beg 100
          face-extra--pass3-last-flushed-end 500)
    ;; Inside: keeps the larger region.
    (face-extra--record-flushed 200 300)
    (should (equal '(100 . 500) (cons face-extra--pass3-last-flushed-beg
                                      face-extra--pass3-last-flushed-end)))
    ;; Touching: merged.
    (face-extra--record-flushed 500 600)
    (should (equal '(100 . 600) (cons face-extra--pass3-last-flushed-beg
                                      face-extra--pass3-last-flushed-end)))
    ;; Disjoint: replaced, the gap is not claimed.
    (face-extra--record-flushed 900 1000)
    (should (equal '(900 . 1000) (cons face-extra--pass3-last-flushed-beg
                                       face-extra--pass3-last-flushed-end)))))

;;; Hopping over stored line records (step 8)

(defvar fe-chain-mode-a t "Mode guarding the first test record provider.")
(defvar fe-chain-mode-b t "Mode guarding the second test record provider.")

(defmacro fe-chain--with-providers (providers &rest body)
  "Run BODY in a temp buffer with PROVIDERS registered for pass 3.
PROVIDERS is a list of (NAME MODE-VAR FN); FN is the `:intact-end'
callback.  Tables are copies, so the global registry is untouched."
  (declare (indent 1))
  `(with-temp-buffer
     (insert (make-string 100 ?x))
     (let ((face-extra--registry   (copy-hash-table face-extra--registry))
           (face-extra--pass-order (copy-hash-table face-extra--pass-order))
           (fe-chain-mode-a t) (fe-chain-mode-b t))
       (cl-letf (((symbol-function 'face-extra--sort-pass) #'ignore)
                 ((symbol-function 'face-extra--invalidate-all-caches) #'ignore))
         (puthash 3 nil face-extra--pass-order)
         (dolist (p ,providers)
           (puthash (cons (nth 0 p) 3)
                    (list :pass 3 :mode (nth 1 p) :apply #'ignore
                          :intact-end (nth 2 p))
                    face-extra--registry)
           (puthash 3 (append (gethash 3 face-extra--pass-order)
                              (list (nth 0 p)))
                    face-extra--pass-order))
         ,@body))))

(ert-deftest fe-chain/define-property-validates-intact-end ()
  (let ((face-extra--registry   (copy-hash-table face-extra--registry))
        (face-extra--pass-order (copy-hash-table face-extra--pass-order)))
    (should-error (face-extra-define-property 'fe-chain-x
                    :pass 3 :mode 'fe-chain-mode-a :apply #'ignore
                    :intact-end 'no-such-function-anywhere-1))
    (should-error (face-extra-define-property 'fe-chain-x
                    :pass 2 :mode 'fe-chain-mode-a :apply #'ignore
                    :intact-end #'ignore))))

(ert-deftest fe-chain/intact-end-needs-every-provider-to-agree ()
  (fe-chain--with-providers '((a fe-chain-mode-a (lambda (_) 11))
                              (b fe-chain-mode-b (lambda (_) 11)))
    (should (= 11 (face-extra--intact-line-end 1))))
  (fe-chain--with-providers '((a fe-chain-mode-a (lambda (_) 11))
                              (b fe-chain-mode-b (lambda (_) 12)))
    (should-not (face-extra--intact-line-end 1)))
  (fe-chain--with-providers '((a fe-chain-mode-a (lambda (_) 11))
                              (b fe-chain-mode-b (lambda (_) nil)))
    (should-not (face-extra--intact-line-end 1))))

(ert-deftest fe-chain/intact-end-ignores-disabled-and-absent-providers ()
  (fe-chain--with-providers '((a fe-chain-mode-a (lambda (_) 11))
                              (b fe-chain-mode-b (lambda (_) 99)))
    (setq fe-chain-mode-b nil)
    (should (= 11 (face-extra--intact-line-end 1))))
  ;; A pass-3 property without records neither helps nor blocks.
  (fe-chain--with-providers '((a fe-chain-mode-a (lambda (_) 11))
                              (b fe-chain-mode-b nil))
    (should (= 11 (face-extra--intact-line-end 1))))
  ;; No provider at all: no answer.
  (fe-chain--with-providers '((b fe-chain-mode-b nil))
    (should-not (face-extra--intact-line-end 1))))

(defmacro fe-chain--with-layout-counter (var &rest body)
  "Run BODY with `vertical-motion' stubbed to move 10 chars, counting in VAR."
  (declare (indent 1))
  `(let ((,var 0))
     (cl-letf (((symbol-function 'vertical-motion)
                (lambda (&rest _)
                  (setq ,var (1+ ,var))
                  (goto-char (min (point-max) (+ (point) 10)))
                  1)))
       ,@body)))

(ert-deftest fe-chain/hop-skips-the-layout ()
  (fe-chain--with-providers '((a fe-chain-mode-a (lambda (p) (+ p 7))))
    (fe-chain--with-layout-counter n
      (face-extra-chain-stats-reset)
      (should (= 1 (face-extra--line-end-from 5 t)))
      (should (= 12 (point)))
      (should (= 0 n))
      (should (= 1 face-extra--chain-hops))
      (should (= 0 face-extra--chain-layouts)))))

(ert-deftest fe-chain/no-chain-or-no-record-lays-out ()
  ;; Not a known line start: the record is not trusted.
  (fe-chain--with-providers '((a fe-chain-mode-a (lambda (p) (+ p 7))))
    (fe-chain--with-layout-counter n
      (face-extra-chain-stats-reset)
      (face-extra--line-end-from 5 nil)
      (should (= 15 (point)))
      (should (= 1 n))
      (should (= 1 face-extra--chain-layouts))))
  ;; A known start without a record.
  (fe-chain--with-providers '((a fe-chain-mode-a (lambda (_) nil)))
    (fe-chain--with-layout-counter n
      (face-extra-chain-stats-reset)
      (face-extra--line-end-from 5 t)
      (should (= 15 (point)))
      (should (= 1 n)))))

(ert-deftest fe-chain/switch-off-always-lays-out ()
  (fe-chain--with-providers '((a fe-chain-mode-a (lambda (p) (+ p 7))))
    (fe-chain--with-layout-counter n
      (face-extra-chain-stats-reset)
      (setq face-extra-chain-enabled nil)
      (face-extra--line-end-from 5 t)
      (should (= 15 (point)))
      (should (= 1 n))
      (should (= 0 face-extra--chain-hops)))))

;;; Lines crossing the end of the walked range (step 8c item 4)

(defmacro fe-chain--with-ends (ends &rest body)
  "Run BODY with `vertical-motion' moving to successive ENDS, in a temp buffer.
Each call goes to the next end in ENDS (the last one repeats) and returns
1.  `face-extra--run-before-walk' is stubbed to record its arguments in
`calls', newest first."
  (declare (indent 1))
  `(let ((calls nil) (queue (copy-sequence ,ends)) (n 0))
     (ignore n)
     (cl-letf (((symbol-function 'vertical-motion)
                (lambda (&rest _)
                  (setq n (1+ n))
                  (goto-char (if (cdr queue) (pop queue) (car queue)))
                  1))
               ((symbol-function 'face-extra--run-before-walk)
                (lambda (b e) (push (list b e) calls))))
       ,@body)))

(ert-deftest fe-chain/crossing-line-is-laid-out-again-with-tail-cleared ()
  (fe-chain--with-providers '()
    (fe-chain--with-ends '(15 15)
      (face-extra-chain-stats-reset)
      (face-extra--line-end-from 5 t 10)
      ;; Laid out (15 > rend 10), tail [10, 15) cleared, laid out again.
      (should (= 15 (point)))
      (should (equal '((10 15)) calls))
      (should (= 2 n))
      (should (= 1 face-extra--chain-crossings)))))

(ert-deftest fe-chain/crossing-repeats-while-the-end-moves-later ()
  (fe-chain--with-providers '()
    ;; Stamped layout 15; unstamped tail gives 18; text newly covered by
    ;; the line is cleared too and the line ends at 18 again.
    (fe-chain--with-ends '(15 18 18)
      (face-extra-chain-stats-reset)
      (face-extra--line-end-from 5 t 10)
      (should (= 18 (point)))
      (should (equal '((15 18) (10 15)) calls))
      (should (= 3 n))
      (should (= 1 face-extra--chain-crossings)))))

(ert-deftest fe-chain/crossing-refuses-a-record-end-past-the-range ()
  (fe-chain--with-providers '((a fe-chain-mode-a (lambda (p) (+ p 7))))
    (fe-chain--with-ends '(15 15)
      (face-extra-chain-stats-reset)
      ;; The record says 12, past rend 10: not taken.
      (face-extra--line-end-from 5 t 10)
      (should (= 15 (point)))
      (should (= 0 face-extra--chain-hops))
      (should (= 1 face-extra--chain-crossings)))))

(ert-deftest fe-chain/no-crossing-means-no-extra-work ()
  ;; Ends inside the range: one layout, nothing cleared.
  (fe-chain--with-providers '()
    (fe-chain--with-ends '(15)
      (face-extra-chain-stats-reset)
      (face-extra--line-end-from 5 t 20)
      (should (= 15 (point)))
      (should (= 1 n))
      (should-not calls)
      (should (= 0 face-extra--chain-crossings))))
  ;; A record end inside the range is still hopped.
  (fe-chain--with-providers '((a fe-chain-mode-a (lambda (p) (+ p 7))))
    (fe-chain--with-ends '(99)
      (face-extra-chain-stats-reset)
      (face-extra--line-end-from 5 t 20)
      (should (= 12 (point)))
      (should (= 0 n))
      (should (= 1 face-extra--chain-hops))))
  ;; No range given, or a line that starts at or after its end: no check.
  (fe-chain--with-providers '()
    (fe-chain--with-ends '(15)
      (face-extra-chain-stats-reset)
      (face-extra--line-end-from 5 t)
      (face-extra--line-end-from 20 t 20)
      (should-not calls)
      (should (= 0 face-extra--chain-crossings)))))

(ert-deftest fe-chain/run-before-walk-calls-enabled-providers-only ()
  (fe-chain--with-providers '((a fe-chain-mode-a nil)
                              (b fe-chain-mode-b nil))
    (let (seen)
      (puthash '(a . 3) (list :pass 3 :mode 'fe-chain-mode-a :apply #'ignore
                              :before-pass3-walk
                              (lambda (b e) (push (list 'a b e) seen)))
               face-extra--registry)
      (puthash '(b . 3) (list :pass 3 :mode 'fe-chain-mode-b :apply #'ignore
                              :before-pass3-walk
                              (lambda (b e) (push (list 'b b e) seen)))
               face-extra--registry)
      (setq fe-chain-mode-b nil)
      (face-extra--run-before-walk 3 9)
      (should (equal '((a 3 9)) seen)))))

;;; One scan per layout call: CUR-COL 0 from a known start (step 12)

(defmacro fe-chain--with-motion (end-fast end-plain &rest body)
  "Run BODY with `vertical-motion' stubbed, recording its arguments.
A call given CUR-COL goes to END-FAST, any other to END-PLAIN.  The calls
are in `vm-calls' (newest first), each as (LINES WINDOW CUR-COL)."
  (declare (indent 2))
  `(let ((vm-calls nil))
     (cl-letf (((symbol-function 'vertical-motion)
                (lambda (lines &optional win col)
                  (push (list lines win col) vm-calls)
                  (goto-char (if col ,end-fast ,end-plain))
                  1)))
       ,@body)))

(ert-deftest fe-chain/vm1-passes-cur-col-only-from-a-known-start ()
  (fe-chain--with-providers '()
    (fe-chain--with-motion 15 15
      (goto-char 5)
      (face-extra--vm1 t)
      (face-extra--vm1 nil)
      (should (equal '((1 nil nil) (1 nil 0)) vm-calls)))))

(ert-deftest fe-chain/vm1-switch-off-is-the-plain-call ()
  (fe-chain--with-providers '()
    (fe-chain--with-motion 15 15
      (setq face-extra-cur-col-motion nil)
      (goto-char 5)
      (face-extra--vm1 t)
      (should (equal '((1 nil nil)) vm-calls)))))

(ert-deftest fe-chain/vm1-sample-agrees-or-the-plain-end-wins ()
  ;; Agreement: both calls made, nothing counted as a mismatch.
  (fe-chain--with-providers '()
    (fe-chain--with-motion 15 15
      (face-extra-chain-stats-reset)
      (setq face-extra-chain-sample 1)
      (goto-char 5)
      (face-extra--vm1 t)
      (should (= 15 (point)))
      (should (= 2 (length vm-calls)))
      (should (= 1 face-extra--curcol-checks))
      (should (= 0 face-extra--curcol-mismatches))))
  ;; Disagreement: the plain end wins and is counted.
  (fe-chain--with-providers '()
    (fe-chain--with-motion 15 12
      (face-extra-chain-stats-reset)
      (setq face-extra-chain-sample 1)
      (goto-char 5)
      (cl-letf (((symbol-function 'message) #'ignore))
        (face-extra--vm1 t))
      (should (= 12 (point)))
      (should (= 1 face-extra--curcol-checks))
      (should (= 1 face-extra--curcol-mismatches))))
  ;; Sampling off: a single call, no check.
  (fe-chain--with-providers '()
    (fe-chain--with-motion 15 12
      (face-extra-chain-stats-reset)
      (setq face-extra-chain-sample nil)
      (goto-char 5)
      (face-extra--vm1 t)
      (should (= 15 (point)))
      (should (= 1 (length vm-calls)))
      (should (= 0 face-extra--curcol-checks)))))

(ert-deftest fe-chain/walk-layout-uses-cur-col-only-from-a-known-start ()
  (fe-chain--with-providers '()
    (fe-chain--with-motion 15 15
      (face-extra--line-end-from 5 t)
      (should (equal '((1 nil 0)) vm-calls))))
  (fe-chain--with-providers '()
    (fe-chain--with-motion 15 15
      (face-extra--line-end-from 5 nil)
      (should (equal '((1 nil nil)) vm-calls)))))

(ert-deftest fe-chain/narrow-end-uses-cur-col ()
  (fe-chain--with-providers '()
    (fe-chain--with-motion 15 15
      (should (= 15 (face-extra--narrow-end 5)))
      (should (equal '((1 nil 0)) vm-calls)))))

(ert-deftest fe-chain/mismatch-message-says-where-the-line-stands ()
  (fe-chain--with-providers '()
    (let ((s (face-extra--chain-describe 5 30 20 25)))
      (should (string-match-p "lbeg=5 record-end=30 true-end=20 rend=25" s))
      (should (string-match-p "crosses-rend=t" s)))
    (let ((s (face-extra--chain-describe 5 30 20 100)))
      (should (string-match-p "crosses-rend=nil" s)))))

(ert-deftest fe-chain/debug-counts-and-uses-the-true-end ()
  (fe-chain--with-providers '((a fe-chain-mode-a (lambda (p) (+ p 10))))
    (fe-chain--with-layout-counter n
      (face-extra-chain-stats-reset)
      (setq face-extra-chain-debug t)
      ;; Record and layout agree.
      (face-extra--line-end-from 5 t)
      (should (= 15 (point)))
      (should (= 1 face-extra--chain-checks))
      (should (= 0 face-extra--chain-mismatches))))
  (fe-chain--with-providers '((a fe-chain-mode-a (lambda (p) (+ p 4))))
    (fe-chain--with-layout-counter n
      (face-extra-chain-stats-reset)
      (setq face-extra-chain-debug t)
      ;; Record disagrees: the layout wins and the mismatch is counted.
      (cl-letf (((symbol-function 'message) #'ignore))
        (face-extra--line-end-from 5 t))
      (should (= 15 (point)))
      (should (= 1 face-extra--chain-mismatches)))))

(ert-deftest fe-chain/sample-validates-every-nth-hop-only ()
  (fe-chain--with-providers '((a fe-chain-mode-a (lambda (p) (+ p 10))))
    (fe-chain--with-layout-counter n
      (face-extra-chain-stats-reset)
      (setq face-extra-chain-sample 3
            ;; The CUR-COL check has its own tick and would add layouts.
            face-extra-cur-col-motion nil)
      (dotimes (_ 9) (face-extra--line-end-from 5 t))
      (should (= 9 face-extra--chain-hops))
      (should (= 3 face-extra--chain-checks))
      (should (= 3 n))
      (should (= 0 face-extra--chain-mismatches))))
  ;; Off (nil, zero): never validates.
  (fe-chain--with-providers '((a fe-chain-mode-a (lambda (p) (+ p 10))))
    (fe-chain--with-layout-counter n
      (face-extra-chain-stats-reset)
      (dolist (s '(nil 0))
        (setq face-extra-chain-sample s)
        (dotimes (_ 4) (face-extra--line-end-from 5 t)))
      (should (= 0 n))
      (should (= 0 face-extra--chain-checks)))))

(ert-deftest fe-chain/sample-mismatch-is-logged-with-context ()
  (let ((file (make-temp-file "fe-chain-log")))
    (unwind-protect
        (fe-chain--with-providers '((a fe-chain-mode-a (lambda (p) (+ p 4))))
          (fe-chain--with-layout-counter n
            (face-extra-chain-stats-reset)
            (let ((face-extra-chain-log-file file))
              (setq face-extra-chain-sample 1)
              (cl-letf (((symbol-function 'message) #'ignore))
                (face-extra--line-end-from 5 t))
              (should (= 15 (point)))      ; the layout wins
              (should (= 1 face-extra--chain-mismatches))
              (let ((log (with-temp-buffer
                           (insert-file-contents file)
                           (buffer-string))))
                (should (string-match-p "MISMATCH lbeg=5 record-end=9 true-end=15"
                                        log))
                (should (string-match-p "mismatches=1 sample=1" log))
                (should (string-match-p "keys=" log))
                (should (string-match-p "text=\"xxxxxxxxxx" log))
                ;; The summary line follows the first check.
                (should (string-match-p "summary hops=1" log))))))
      (delete-file file))))

(ert-deftest fe-chain/log-summary-is-rate-limited-and-optional ()
  (let ((file (make-temp-file "fe-chain-log")))
    (unwind-protect
        (with-temp-buffer
          (let ((face-extra-chain-log-file file))
            (face-extra--chain-log-summary)
            (face-extra--chain-log-summary) ; within the interval: no line
            (setq face-extra--chain-summary-time
                  (- (float-time) face-extra--chain-summary-interval 1))
            (face-extra--chain-log-summary)
            ;; Two summaries, after the session marker.
            (should (= 3 (with-temp-buffer
                           (insert-file-contents file)
                           (count-lines (point-min) (point-max)))))))
      (delete-file file)))
  ;; No file: nothing is written and nothing fails.
  (with-temp-buffer
    (let ((face-extra-chain-log-file nil))
      (face-extra--chain-log-summary)
      (should-not face-extra--chain-summary-time))))

(ert-deftest fe-chain/log-marks-the-session-once-per-file ()
  (let ((file  (make-temp-file "fe-chain-log"))
        (file2 (make-temp-file "fe-chain-log")))
    (unwind-protect
        (with-temp-buffer
          (let ((face-extra--chain-log-session nil)
                (face-extra-chain-log-file file))
            (face-extra--chain-log "one")
            (face-extra--chain-log "two")
            (let ((log (with-temp-buffer (insert-file-contents file)
                                         (buffer-string))))
              (should (string-match-p
                       (rx bos (* nonl) "=== new Emacs session (pid "
                           (+ digit) ", started " (+ nonl) "\n"
                           (* nonl) "one\n" (* nonl) "two\n" eos)
                       log)))
            ;; Another file is a new log: it gets its own marker.
            (setq face-extra-chain-log-file file2)
            (face-extra--chain-log "three")
            (should (string-match-p
                     "=== new Emacs session"
                     (with-temp-buffer (insert-file-contents file2)
                                       (buffer-string))))))
      (delete-file file)
      (delete-file file2))))

(ert-deftest fe-chain/debug-mark-goes-to-messages-and-log ()
  (let ((file (make-temp-file "fe-chain-log")) (msg nil))
    (unwind-protect
        (with-temp-buffer
          (insert "abc")
          (let ((face-extra--chain-log-session nil)
                (face-extra-chain-log-file file))
            (cl-letf (((symbol-function 'message)
                       (lambda (fmt &rest args)
                         (setq msg (apply #'format fmt args)))))
              (face-extra-debug-mark "typing at end"))
            (should (equal "=== typing at end (pt=4, sample=5)" msg))
            (should (string-match-p
                     "=== typing at end (pt=4, sample=5)\n"
                     (with-temp-buffer (insert-file-contents file)
                                       (buffer-string))))))
      (delete-file file))))

(ert-deftest fe-chain/debug-mark-turns-sampling-on-only-when-it-is-off ()
  (cl-letf (((symbol-function 'message) #'ignore))
    (dolist (case '((nil . 5) (t . 5) (0 . 5) (-3 . 5) (1 . 1) (7 . 7)))
      (with-temp-buffer
        (setq face-extra-chain-sample (car case))
        (face-extra-debug-mark "x")
        (should (equal (cdr case) face-extra-chain-sample))))))

(ert-deftest fe-chain/log-failure-never-breaks-the-walk ()
  (with-temp-buffer
    (let ((face-extra-chain-log-file "/nonexistent-dir/xyz/log"))
      (should-not (face-extra--chain-log "text")))))

(ert-deftest fe-chain/invalidate-cache-bumps-the-layout-generation ()
  (with-temp-buffer
    (let ((g face-extra--layout-gen))
      (face-extra--invalidate-cache)
      (should (/= g face-extra--layout-gen))
      (setq g face-extra--layout-gen)
      (face-extra-bump-layout-gen)
      (should (/= g face-extra--layout-gen)))))

;;; Typing narrowing from the visual-line cache (step 9)

(defmacro fe-narrow--with-grid (var &rest body)
  "Run BODY in a 100-char buffer whose visual lines are 10 chars: 1-11, 11-21...
`vertical-motion' is stubbed accordingly and its calls counted in VAR."
  (declare (indent 1))
  `(with-temp-buffer
     (insert (make-string 100 ?x))
     (let ((,var 0))
       (face-extra-chain-stats-reset)
       (face-extra-vline-invalidate)
       (cl-letf (((symbol-function 'vertical-motion)
                  (lambda (lines &rest _)
                    (setq ,var (1+ ,var))
                    (let ((bol (1+ (* 10 (/ (1- (point)) 10)))))
                      (goto-char (min (point-max) (+ bol (* 10 lines)))))
                    lines)))
         ,@body))))

(ert-deftest fe-narrow/cache-hit-lays-out-the-end-only ()
  (fe-narrow--with-grid n
    (face-extra--vline-set 11 21)
    (should (equal '(11 . 21) (face-extra--narrow-line 15)))
    (should (equal '(11 . 21) (face-extra--narrow-line 11)))
    (should (= 2 n))                    ; one layout per call, not two
    (should (= 2 face-extra--narrow-hits))
    (should (= 0 face-extra--narrow-misses))))

(ert-deftest fe-narrow/stale-cached-end-is-not-used ()
  ;; A word wrapped down: the line is really 11-21, the cache says 11-25.
  (fe-narrow--with-grid n
    (face-extra--vline-set 11 25)
    (should (equal '(11 . 21) (face-extra--narrow-line 15)))
    (should (= 0 face-extra--narrow-mismatches))))

(ert-deftest fe-narrow/no-cache-or-pt-outside-lays-out ()
  (fe-narrow--with-grid n
    ;; No cache.
    (should (equal '(11 . 21) (face-extra--narrow-line 15)))
    (should (= 2 n))
    (should (= 1 face-extra--narrow-misses))
    ;; Cache holds another line: PT at the next BOL (exclusive end) and
    ;; before the line (a backflow edit starts on the previous line).
    (face-extra--vline-set 11 21)
    (should (equal '(21 . 31) (face-extra--narrow-line 21)))
    (should (equal '(1 . 11) (face-extra--narrow-line 5)))
    (should (= 6 n))
    (should (= 3 face-extra--narrow-misses))
    (should (= 0 face-extra--narrow-hits))))

(ert-deftest fe-narrow/sample-agrees-with-the-layout ()
  (fe-narrow--with-grid n
    (face-extra--vline-set 11 21)
    ;; The CUR-COL check has its own tick and would add layouts.
    (setq face-extra-chain-sample 2
          face-extra-cur-col-motion nil)
    (dotimes (_ 4) (face-extra--narrow-line 15))
    (should (= 4 face-extra--narrow-hits))
    (should (= 2 face-extra--narrow-checks))
    (should (= 0 face-extra--narrow-mismatches))
    ;; Two checked calls lay out twice each; the other two once each.
    (should (= 6 n))))

(ert-deftest fe-narrow/sample-mismatch-uses-the-layout-and-is-logged ()
  (let ((file (make-temp-file "fe-narrow-log")))
    (unwind-protect
        (fe-narrow--with-grid n
          (let ((face-extra-chain-log-file file))
            ;; The cached line start is wrong (a word moved up).
            (face-extra--vline-set 13 21)
            (setq face-extra-chain-sample 1)
            (should (equal '(11 . 21)
                           (cl-letf (((symbol-function 'message) #'ignore))
                             (face-extra--narrow-line 15))))
            (should (= 1 face-extra--narrow-mismatches))
            (let ((log (with-temp-buffer
                         (insert-file-contents file)
                         (buffer-string))))
              (should (string-match-p
                       "NARROW-MISMATCH pt=15 cache-beg=13 true-beg=11"
                       log)))))
      (delete-file file))))

(ert-deftest fe-narrow/sample-logs-a-stale-end-with-what-prediction-saw ()
  (let ((file (make-temp-file "fe-narrow-log")))
    (unwind-protect
        (fe-narrow--with-grid n
          (let ((face-extra-chain-log-file file)
                (face-extra--last-wrap nil)
                (face-extra--line-ctx (face-extra--make-line)))
            (setf (face-extra-line-natural face-extra--line-ctx) 750.0
                  (face-extra-line-avail face-extra--line-ctx) 764
                  ;; What a handler noted about the line (the justify ring).
                  (face-extra-line-note face-extra--line-ctx) "refused:sum")
            ;; Right start, cached end one word too long, no wrap predicted.
            (face-extra--vline-set 11 25)
            (setq face-extra-chain-sample 1)
            (should (equal '(11 . 21)
                           (cl-letf (((symbol-function 'message) #'ignore))
                             (face-extra--narrow-line 15))))
            ;; Not a start mismatch; counted separately; logged to the file.
            (should (= 0 face-extra--narrow-mismatches))
            (should (= 1 face-extra--narrow-end-mismatches))
            (let ((log (with-temp-buffer
                         (insert-file-contents file)
                         (buffer-string))))
              (should (string-match-p
                       "NARROW-END pt=15 cache-end=25 true-end=21 wrap=nil predicted=nil natural=750.0 avail=764"
                       log))
              (should (string-match-p "note=refused:sum" log))
              (should (string-match-p "narrow-end-mismatches=1" log)))
            ;; A cached end that is right is not logged.
            (face-extra--vline-set 11 21)
            (face-extra--narrow-line 15)
            (should (= 1 face-extra--narrow-end-mismatches))))
      (delete-file file))))

(ert-deftest fe-narrow/sampling-off-never-validates ()
  (fe-narrow--with-grid n
    (face-extra--vline-set 11 21)
    (dolist (s '(nil 0))
      (setq face-extra-chain-sample s)
      (dotimes (_ 3) (face-extra--narrow-line 15)))
    (should (= 6 n))                    ; the end only, once per call
    (should (= 0 face-extra--narrow-checks))))

;;; No pass 3 inside the reflow's forced fontification (step 14)

(ert-deftest fe-pass3-skip/bound-drops-the-pending-region-and-walks-nothing ()
  (let ((walked nil))
    (cl-letf (((symbol-function 'face-extra--dispatch-pass3-walk)
               (lambda (&rest args) (push args walked))))
      (with-temp-buffer
        (setq face-extra--pass3-pending (cons 3 9))
        (let ((face-extra--pass3-skip t))
          (face-extra--dispatch-pass3 1 5))
        (should (null walked))
        (should (null face-extra--pass3-pending))))))

(ert-deftest fe-pass3-skip/unbound-walks-as-before ()
  (let ((walked nil))
    (cl-letf (((symbol-function 'face-extra--dispatch-pass3-walk)
               (lambda (&rest args) (push args walked))))
      (with-temp-buffer
        (setq face-extra--pass3-pending (cons 3 9))
        (face-extra--dispatch-pass3 1 5)
        (should (equal '((1 5)) walked))
        ;; The walk, not the wrapper, consumes the pending region.
        (should (equal '(3 . 9) face-extra--pass3-pending))))))

;;; -----------------------------------------------------------------------
;;; Observation core (Section 8c)
;;; -----------------------------------------------------------------------

(defvar fe-obs-test-mode nil "Mode variable of the test observer.")

(defvar fe-obs-test-calls nil "Calls (KEY WINDOW ROWS) made by the observer.")

(defmacro fe-obs-test-with-env (&rest body)
  "Run BODY with an empty observer registry, counters and no timer."
  (declare (indent 0))
  `(let ((face-extra--observers nil)
         (face-extra--observe-stats (make-hash-table :test #'equal))
         (face-extra--observe-buffers nil)
         (face-extra--observe-timer nil)
         (fe-obs-test-calls nil)
         (fe-obs-test-mode t)
         (face-extra-observe-read-function
          (lambda (w) (face-extra--make-rows :window w :start 1 :end 10
                                             :bottoms [20 40] :exact-last t))))
     (unwind-protect
         (with-temp-buffer ,@body)
       (when (timerp face-extra--observe-timer)
         (cancel-timer face-extra--observe-timer)))))

(defun fe-obs-test-fn (key window rows)
  (push (list key window rows) fe-obs-test-calls))

(defun fe-obs-test-define (&rest extra)
  (apply #'face-extra-define-observer 'fe-obs
         :mode 'fe-obs-test-mode :function #'fe-obs-test-fn extra))

(ert-deftest fe-observe/define-requires-mode-and-function ()
  (fe-obs-test-with-env
    (should-error (face-extra-define-observer 'x :function #'ignore))
    (should-error (face-extra-define-observer 'x :mode 'fe-obs-test-mode))
    (fe-obs-test-define)
    (should (assq 'fe-obs face-extra--observers))
    (face-extra-remove-observer 'fe-obs)
    (should-not (assq 'fe-obs face-extra--observers))))

(ert-deftest fe-observe/rows-accessors ()
  (let ((r (face-extra--make-rows :bottoms [19 38 57])))
    (should (= (face-extra-rows-count r) 3))
    (should (= (face-extra-rows-height r) 57)))
  (let ((r (face-extra--make-rows :bottoms [])))
    (should (= (face-extra-rows-count r) 0))
    (should (= (face-extra-rows-height r) 0))))

(ert-deftest fe-observe/run-now-reads-each-window-with-key ()
  (fe-obs-test-with-env
    (fe-obs-test-define :windows (lambda () (list (cons 'a (selected-window))
                                                  (selected-window))))
    (face-extra-observe-run-now 'fe-obs)
    (should (= (length fe-obs-test-calls) 2))
    (should (equal (mapcar #'car (reverse fe-obs-test-calls)) '(a nil)))
    (should (face-extra-rows-p (nth 2 (car fe-obs-test-calls))))
    (should (= (face-extra-observe-count 'fe-obs 'runs) 1))
    (should (= (face-extra-observe-count 'fe-obs 'reads) 2))))

(ert-deftest fe-observe/mode-off-runs-nothing ()
  (fe-obs-test-with-env
    (fe-obs-test-define :windows (lambda () (list (selected-window))))
    (let ((fe-obs-test-mode nil))
      (face-extra-observe-run-now 'fe-obs))
    (should-not fe-obs-test-calls)
    (should (= (face-extra-observe-count 'fe-obs 'runs) 0))))

(ert-deftest fe-observe/nil-read-is-counted-and-skipped ()
  (fe-obs-test-with-env
    (fe-obs-test-define :windows (lambda () (list (selected-window))))
    (let ((face-extra-observe-read-function (lambda (_w) nil)))
      (face-extra-observe-run-now 'fe-obs))
    (should-not fe-obs-test-calls)
    (should (= (face-extra-observe-count 'fe-obs 'nil-reads) 1))
    (should (= (face-extra-observe-count 'fe-obs 'reads) 0))))

(ert-deftest fe-observe/run-now-says-whether-a-window-was-unreadable ()
  (fe-obs-test-with-env
    (fe-obs-test-define :windows (lambda () (list (selected-window))))
    (should-not (face-extra-observe-run-now 'fe-obs))
    (let ((face-extra-observe-read-function (lambda (_w) nil)))
      (should (face-extra-observe-run-now 'fe-obs)))))

(ert-deftest fe-observe/unreadable-window-is-retried-a-limited-number-of-times ()
  (fe-obs-test-with-env
    (fe-obs-test-define :windows (lambda () (list (selected-window))))
    (let ((face-extra-observe-read-function (lambda (_w) nil))
          (face-extra-observe-retries 2)
          (face-extra--observe-tries nil)
          (timers nil))
      (cl-letf (((symbol-function 'run-with-idle-timer)
                 (lambda (&rest args)
                   (when (eq (nth 2 args) #'face-extra--observe-retry)
                     (push args timers))
                   'fake)))
        (face-extra-observe-request 'fe-obs)
        (setq face-extra--observe-timer nil)
        (face-extra--observe-run)
        (should (= (length timers) 1))
        ;; The retry asks again; run it twice more.
        (dotimes (_ 2)
          (apply (nth 2 (car timers)) (nthcdr 3 (car timers)))
          (setq face-extra--observe-timer nil)
          (face-extra--observe-run))
        ;; One first try plus two retries, then it gives up.
        (should (= (length timers) 2))
        (should (= (face-extra-observe-count 'fe-obs 'retries) 2))
        (should-not face-extra--observe-tries)))))

(ert-deftest fe-observe/successful-read-clears-the-retry-count ()
  (fe-obs-test-with-env
    (fe-obs-test-define :windows (lambda () (list (selected-window))))
    (let ((face-extra--observe-tries (list (cons 'fe-obs 3))))
      (face-extra-observe-request 'fe-obs)
      (cancel-timer face-extra--observe-timer)
      (setq face-extra--observe-timer nil)
      (face-extra--observe-run)
      (should-not face-extra--observe-tries))))

(ert-deftest fe-observe/function-error-is-contained ()
  (fe-obs-test-with-env
    (face-extra-define-observer
     'fe-obs :mode 'fe-obs-test-mode
     :function (lambda (&rest _) (error "boom"))
     :windows (lambda () (list (selected-window))))
    (let ((inhibit-message t) (debug-on-error nil))
      (face-extra-observe-run-now 'fe-obs))
    (should (= (face-extra-observe-count 'fe-obs 'errors) 1))))

(ert-deftest fe-observe/request-merges-and-runs-from-timer-function ()
  (fe-obs-test-with-env
    (fe-obs-test-define :windows (lambda () (list (selected-window))))
    (let ((buf (current-buffer)))
      (face-extra-observe-request 'fe-obs)
      (face-extra-observe-request 'fe-obs)
      (should (timerp face-extra--observe-timer))
      (should (equal face-extra--observe-pending '(fe-obs)))
      (should (equal face-extra--observe-buffers (list buf)))
      (should (= (face-extra-observe-count 'fe-obs 'requests) 2))
      (cancel-timer face-extra--observe-timer)
      (face-extra--observe-run)
      (should (= (length fe-obs-test-calls) 1))
      (should-not face-extra--observe-pending)
      (should-not face-extra--observe-buffers)
      (should-not face-extra--observe-timer))))

(ert-deftest fe-observe/request-for-unknown-observer-is-ignored ()
  (fe-obs-test-with-env
    (face-extra-observe-request 'nope)
    (should-not face-extra--observe-timer)
    (should-not face-extra--observe-pending)))

(ert-deftest fe-observe/dead-buffer-is-skipped ()
  (fe-obs-test-with-env
    (fe-obs-test-define :windows (lambda () (list (selected-window))))
    (let ((b (generate-new-buffer " *fe-obs*")))
      (with-current-buffer b (face-extra-observe-request 'fe-obs))
      (kill-buffer b)
      (cancel-timer face-extra--observe-timer)
      (face-extra--observe-run)
      (should-not fe-obs-test-calls))))

(ert-deftest fe-observe/event-count-requests-every-nth ()
  (fe-obs-test-with-env
    (fe-obs-test-define :interval 3)
    (dotimes (_ 2) (face-extra-observe-event 'fe-obs))
    (should (= (face-extra-observe-count 'fe-obs 'requests) 0))
    (face-extra-observe-event 'fe-obs)
    (should (= (face-extra-observe-count 'fe-obs 'requests) 1))
    (dotimes (_ 3) (face-extra-observe-event 'fe-obs))
    (should (= (face-extra-observe-count 'fe-obs 'requests) 2))
    (should (= (face-extra-observe-count 'fe-obs 'events) 6))))

(ert-deftest fe-observe/default-interval-from-defcustom ()
  (fe-obs-test-with-env
    (fe-obs-test-define)
    (let ((face-extra-observe-interval 2))
      (face-extra-observe-event 'fe-obs)
      (should (= (face-extra-observe-count 'fe-obs 'requests) 0))
      (face-extra-observe-event 'fe-obs)
      (should (= (face-extra-observe-count 'fe-obs 'requests) 1)))))

(ert-deftest fe-observe/attach-counts-only-real-changes ()
  (fe-obs-test-with-env
    (fe-obs-test-define :interval 100)
    (face-extra-observe-attach 'fe-obs)
    (should (memq #'face-extra--observe-post-command
                  (buffer-local-value 'post-command-hook (current-buffer))))
    ;; No change since attach: no event.
    (face-extra--observe-post-command)
    (should (= (face-extra-observe-count 'fe-obs 'events) 0))
    (insert "a")
    (face-extra--observe-post-command)
    (face-extra--observe-post-command)
    (should (= (face-extra-observe-count 'fe-obs 'events) 1))
    ;; A property-only change is not a change of characters.
    (put-text-property 1 2 'face 'bold)
    (face-extra--observe-post-command)
    (should (= (face-extra-observe-count 'fe-obs 'events) 1))
    (insert "b")
    (face-extra--observe-post-command)
    (should (= (face-extra-observe-count 'fe-obs 'events) 2))))

(ert-deftest fe-observe/detach-removes-hook-and-pending ()
  (fe-obs-test-with-env
    (fe-obs-test-define)
    (face-extra-observe-attach 'fe-obs)
    (face-extra-observe-request 'fe-obs)
    (face-extra-observe-detach 'fe-obs)
    (should-not face-extra--observe-attached)
    (should-not face-extra--observe-pending)
    (should-not (memq #'face-extra--observe-post-command
                      (buffer-local-value 'post-command-hook
                                          (current-buffer))))))

(ert-deftest fe-observe/post-change-hook-passes-ctx-and-wrap ()
  (let ((seen nil))
    (with-temp-buffer
      (let ((face-extra-post-change-functions nil))
        (add-hook 'face-extra-post-change-functions
                  (lambda (ctx wrap) (push (list ctx wrap) seen)))
        (face-extra--observe-notify-change 'ctx 'overflow)
        (face-extra--observe-notify-change 'ctx nil)))
    (should (equal (reverse seen) '((ctx overflow) (ctx nil))))))

(ert-deftest fe-observe/post-change-listener-error-is-contained ()
  (let ((inhibit-message t) (debug-on-error nil))
    (let ((face-extra-post-change-functions
           (list (lambda (&rest _) (error "boom")))))
      ;; Must return normally.
      (face-extra--observe-notify-change 'ctx nil)
      (should t))))

(ert-deftest fe-observe/real-reader-gives-nil-without-a-display ()
  ;; Batch has no glyph matrix: `window-lines-pixel-dimensions' is nil.
  (should-not (face-extra--observe-read-window (selected-window)))
  (should-not (face-extra--observe-read-window nil)))

(ert-deftest fe-text-width/plain-body-width-without-a-graphic-frame ()
  ;; Batch has no window system: nothing is held back.
  (with-temp-buffer
    (set-window-buffer (selected-window) (current-buffer))
    (should (= (window-body-width (selected-window) t)
               (face-extra-window-text-width (selected-window))))))

(ert-deftest fe-text-width/not-a-window-gives-the-body-width ()
  (cl-letf (((symbol-function 'window-body-width) (lambda (&rest _) 800)))
    (should (= 800 (face-extra-window-text-width 'fake-win)))))

(provide 'test-face-extra)
;;; test-face-extra.el ends here
