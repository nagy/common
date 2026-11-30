;;; pkg-demo.el --- Demo package whose name ends in -pkg  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Daniel Nagy

;; Author: Daniel Nagy <danielnagy@posteo.de>
;; Maintainer: Daniel Nagy <danielnagy@posteo.de>
;; URL: https://github.com/nagy/common
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: convenience
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Fixture for `lint.mainFileCopy'.  The file name matches package-lint's
;; `-pkg.el' pattern, which it reads as an old-style package descriptor, so the
;; lint gate has to rename a copy of this file before linting the tests.

;;; Code:

(defun pkg-demo-greeting ()
  "Return a greeting."
  "hello")

(provide 'pkg-demo)
;;; pkg-demo.el ends here
