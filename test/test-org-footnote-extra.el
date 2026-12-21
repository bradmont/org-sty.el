;;; test-org-footnote-extra.el --- ERT tests for org-footnote-extra  -*- lexical-binding: t; -*-

;; Run: emacs --batch -L . -l ert -l test/test-org-footnote-extra.el \
;;        -f ert-run-tests-batch-and-exit

(require 'ert)
(require 'org)
(require 'face-extra)
(require 'horizontal-layout)
(require 'org-footnote-extra)

(ert-deftest ofe/definition-label-suppresses-line-prefix-on-whole-label ()
  "The whole `[fn:N]' label is marked, not just its first character.
`[fn:' is invisible, so redisplay starts the row at the first visible
character and takes `line-prefix' from there; a mark on `[' alone let the
margin prefix show on the label row, which made the row wider than the
justify stamp measured (the one-word overflow)."
  (with-temp-buffer
    (insert "[fn:12] The body text of the definition.\n")
    (goto-char (point-min))
    (org-footnote-extra--fontify-definitions (point-max))
    ;; `[fn:12]' is positions 1..7; the hidden space is 8, the body from 9.
    (dotimes (i 7)
      (should (get-text-property (+ 1 i)
                                 horizontal-layout-suppress-line-prefix)))
    ;; The body keeps its line-prefix (continuation lines have their own
    ;; BOLs; this checks only that the mark stops at the label).
    (should-not (get-text-property 9 horizontal-layout-suppress-line-prefix))))

(provide 'test-org-footnote-extra)
;;; test-org-footnote-extra.el ends here
