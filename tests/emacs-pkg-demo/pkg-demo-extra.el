;;; pkg-demo-extra.el --- Secondary library of pkg-demo  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Daniel Nagy

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Secondary file of the package, so it carries no `Version', `URL' or
;; `Package-Requires' of its own: the main file's header is the only one.  Linting
;; this as a main file fails on exactly those missing fields, which is what makes
;; it the guard for the split.

;;; Code:

(require 'pkg-demo)

(defun pkg-demo-extra-greeting ()
  "Return a louder greeting."
  (concat (pkg-demo-greeting) "!"))

(provide 'pkg-demo-extra)
;;; pkg-demo-extra.el ends here
