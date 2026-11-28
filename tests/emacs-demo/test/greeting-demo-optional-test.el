;;; greeting-demo-optional-test.el --- Tests for greeting-demo-optional  -*- lexical-binding: t; -*-

;;; Commentary:

;; ERT tests for the optional layer.  Loading it pulls in dash, which the
;; package does not declare, so this file fails unless the test run has the
;; `buildRequires' packages on its load path.

;;; Code:

(require 'greeting-demo-optional)
(require 'ert)

(ert-deftest greeting-demo-optional-greet-all-returns-greetings ()
  (should (equal (greeting-demo-optional-greet-all '("a" "b"))
                 '("Hello, a!" "Hello, b!"))))

(provide 'greeting-demo-optional-test)
;;; greeting-demo-optional-test.el ends here
