;;; rust-simple-test.el --- Tests for the name-clash fixture  -*- lexical-binding: t; -*-

;;; Commentary:

;; ERT test for the fixture whose name collides with the Rust crate.  It is
;; here so the nested instance's `checks.<attributeName>' carries a real run
;; rather than only a build.

;;; Code:

(require 'rust-simple)
(require 'ert)

(ert-deftest rust-simple-answer-is-42 ()
  (should (= (rust-simple-answer) 42)))

(provide 'rust-simple-test)
;;; rust-simple-test.el ends here
