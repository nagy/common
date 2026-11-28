;;; greeting-demo.el --- Demo package for the shared flake part  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 The Author

;; Author: The Author <author@example.com>
;; URL: https://github.com/nagy/common
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: convenience
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Demo package for the shared flake part.  It exists so that
;; `nix flake check' in this repository builds a package, runs the ERT tests,
;; and passes the package-lint and checkdoc gate.

;;; Code:

(defun greeting-demo-greet (name)
  "Return a greeting for NAME."
  (interactive "sName: ")
  (format "Hello, %s!" name))

(provide 'greeting-demo)
;;; greeting-demo.el ends here
