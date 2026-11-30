;;; pkg-demo-test.el --- Tests for pkg-demo  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Daniel Nagy

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; ERT tests for pkg-demo.  This file lints as a secondary file of a main file
;; whose stem is not the package name, which is what `lint.mainFileCopy' exists
;; for.

;;; Code:

(require 'ert)
(require 'pkg-demo)

(ert-deftest pkg-demo-greeting-test ()
  "The greeting is a string."
  (should (equal (pkg-demo-greeting) "hello")))

(provide 'pkg-demo-test)
;;; pkg-demo-test.el ends here
