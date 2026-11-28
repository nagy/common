;;; greeting-demo-treesit-test.el --- Grammar test for greeting-demo  -*- lexical-binding: t; -*-

;;; Commentary:

;; Proves that a tree-sitter grammar reaches the ERT run.  A plain Emacs
;; cannot see one: only a wrapped Emacs sets `treesit-extra-load-path'.

;;; Code:

(require 'ert)

(ert-deftest greeting-demo-treesit-grammar-is-available ()
  ;; No DETAIL argument here: with one, the function returns a non-nil
  ;; reason list even when the grammar is missing, and `should' always passes.
  (should (treesit-language-available-p 'json)))

(provide 'greeting-demo-treesit-test)
;;; greeting-demo-treesit-test.el ends here
