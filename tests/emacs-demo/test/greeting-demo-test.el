;;; greeting-demo-test.el --- Tests for greeting-demo  -*- lexical-binding: t; -*-

;;; Commentary:

;; ERT tests for greeting-demo.  One file per source file, so a new test file
;; needs no flake edit: the build globs test/*-test.el.

;;; Code:

(require 'greeting-demo)
(require 'ert)

(ert-deftest greeting-demo-greet-returns-greeting ()
  (should (equal (greeting-demo-greet "world") "Hello, world!")))

(provide 'greeting-demo-test)
;;; greeting-demo-test.el ends here
