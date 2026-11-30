;;; greeting-demo-check-input-test.el --- Tests for the check inputs  -*- lexical-binding: t; -*-

;;; Commentary:

;; Guards `nagy.emacs.checkInputs': the fixture's flake puts git there, and
;; nothing else does.  The ERT phase runs in a sandbox whose `PATH' holds the
;; build inputs only, so this test fails without the option, which is what makes
;; it a guard rather than a restatement of the fixture.

;;; Code:

(require 'ert)

(ert-deftest greeting-demo-check-input-git-is-on-path ()
  (should (executable-find "git"))
  (should (zerop (call-process "git" nil nil nil "--version"))))

(provide 'greeting-demo-check-input-test)
;;; greeting-demo-check-input-test.el ends here
