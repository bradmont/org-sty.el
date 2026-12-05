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

(defun fe-test--register-prop (sym pass)
  "Register SYM as a test property at PASS, clobbering any prior entry."
  (puthash sym (list :pass pass :after nil
                     :apply #'fe-test--apply
                     :clear #'fe-test--clear)
           face-extra--registry)
  (face-extra--sort-pass pass)
  (face-extra--invalidate-all-caches))

(defmacro with-clean-registry (&rest body)
  "Run BODY with a fresh face-extra registry and pass-order tables.
Restores original values on exit."
  (declare (indent 0))
  `(let ((face-extra--registry  (make-hash-table :test #'eq))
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
    (face-extra-define-property 'test-prop :pass 1
                                :apply #'fe-test--apply
                                :clear #'fe-test--clear)
    (let ((entry (gethash 'test-prop face-extra--registry)))
      (should entry)
      (should (eql 1 (plist-get entry :pass)))
      (should (eq #'fe-test--apply (plist-get entry :apply))))))

(ert-deftest fe-registry/invalid-pass-errors ()
  "face-extra-define-property signals on invalid :pass."
  (with-clean-registry
    (should-error
     (face-extra-define-property 'test-bad :pass 4
                                 :apply #'fe-test--apply
                                 :clear #'fe-test--clear))))

(ert-deftest fe-registry/cross-pass-after-rejected ()
  "face-extra-define-property rejects :after referencing a different pass."
  (with-clean-registry
    ;; Register prop-a at pass 1.
    (face-extra-define-property 'test-prop-a :pass 1
                                :apply #'fe-test--apply :clear #'fe-test--clear)
    ;; prop-b at pass 2 with :after test-prop-a (pass 1) — must error.
    (should-error
     (face-extra-define-property 'test-prop-b :pass 2
                                 :after '(test-prop-a)
                                 :apply #'fe-test--apply :clear #'fe-test--clear))))

(ert-deftest fe-registry/topo-sort-respects-after ()
  "Pass order after registration respects :after constraints."
  (with-clean-registry
    ;; prop-b must run after prop-a (both pass 1).
    (face-extra-define-property 'prop-a :pass 1
                                :apply #'fe-test--apply :clear #'fe-test--clear)
    (face-extra-define-property 'prop-b :pass 1 :after '(prop-a)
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

(ert-deftest fe-dispatch/collect-spans-basic ()
  "collect-spans returns triples for faces that carry a registered property."
  (with-clean-registry
    (fe-test--register-prop 'span-prop 1)
    (unwind-protect
        (progn
          (put 'fe-test-face-a 'span-prop 1.5))
      (with-test-buffer
        (insert "hello world")
        ;; Stamp font-lock-face over positions 1-6 ("hello ").
        (put-text-property 1 6 'font-lock-face 'fe-test-face-a)
        (let ((spans-table (face-extra--collect-spans 1 (point-max))))
          (let ((spans (gethash 'span-prop spans-table)))
            (should spans)
            ;; Should have at least one triple covering [1,6).
            (should (cl-some (lambda (s) (and (= (nth 0 s) 1) (= (nth 1 s) 6)))
                             spans)))))
      (setplist 'fe-test-face-a
                (cl-loop for (k v) on (symbol-plist 'fe-test-face-a) by #'cddr
                         unless (eq k 'span-prop) append (list k v))))))

(ert-deftest fe-dispatch/collect-spans-no-face-no-entry ()
  "collect-spans produces no entry for positions with no face."
  (with-clean-registry
    (fe-test--register-prop 'nospan-prop 1)
    (with-test-buffer
      (insert "plain text")
      ;; No face properties set.
      (let ((spans-table (face-extra--collect-spans 1 (point-max))))
        (should (null (gethash 'nospan-prop spans-table)))))))

;;; -----------------------------------------------------------------------
;;; Dispatch guard
;;; -----------------------------------------------------------------------

(ert-deftest fe-dispatch/guard-no-local-no-backend ()
  "face-extra--dispatch is a no-op when local-properties is nil and no backend."
  (with-clean-registry
    (fe-test--register-prop 'guard-prop 1)
    (with-test-buffer
      (let ((face-extra--backend-alist nil)
            (fe-test--apply-calls nil))
        (put-text-property 1 1 'font-lock-face 'fe-test-face-a) ; noop on empty buf
        (face-extra--dispatch 1 1)
        ;; apply should not have been called.
        (should (null fe-test--apply-calls))))))

(ert-deftest fe-dispatch/guard-runs-with-local-properties ()
  "face-extra--dispatch runs when face-extra--local-properties is non-nil."
  (with-clean-registry
    (fe-test--register-prop 'run-prop 1)
    (unwind-protect
        (progn
          (put 'fe-test-face-a 'run-prop 1.0))
      (with-test-buffer
        (let ((face-extra--backend-alist nil)
              (fe-test--apply-calls nil))
          (setq face-extra--local-properties (make-hash-table :test #'equal))
          (insert "hi")
          (put-text-property 1 3 'font-lock-face 'fe-test-face-a)
          (face-extra--dispatch 1 3)
          ;; apply was called (even if with empty spans for faces not in local-props,
          ;; it should have been invoked if there are spans).
          ;; Verify dispatch ran by checking apply-calls accumulated something.
          (should (not (null fe-test--apply-calls)))))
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
;;; Run
;;; -----------------------------------------------------------------------

(provide 'test-face-extra)
;;; test-face-extra.el ends here
