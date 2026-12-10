;;; rust-simple.el --- Elisp package that shares a crate's name  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Daniel Nagy

;; Author: Daniel Nagy <danielnagy@posteo.de>
;; Maintainer: Daniel Nagy <danielnagy@posteo.de>
;; URL: https://github.com/nagy/common
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: convenience
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Fixture for `nagy.emacs.attributeName'.  Its MELPA name is the name of the
;; Rust fixture crate, which is the one case where the flake attribute the
;; package would land under is already taken by another part.  Nothing here is
;; interesting: the package has to build, run its ERT test and land on the
;; attribute the option names.

;;; Code:

(defun rust-simple-answer ()
  "Return the answer."
  42)

(provide 'rust-simple)
;;; rust-simple.el ends here
