;;; greeting-demo.el --- Demo package for the shared flake part  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Daniel Nagy

;; Author: Daniel Nagy <danielnagy@posteo.de>
;; Maintainer: Daniel Nagy <danielnagy@posteo.de>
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

;; NIX-EMACS-PROGRAM: greeting-demo-hello-program hello
(defcustom greeting-demo-hello-program "hello"
  "Program printed by `greeting-demo-hello'.
The Nix build replaces this default with the store path of `pkgs.hello';
elsewhere, install hello and keep the default."
  :type 'string
  :group 'convenience)

(defun greeting-demo-greet (name)
  "Return a greeting for NAME."
  (interactive "sName: ")
  (format "Hello, %s!" name))

(defun greeting-demo-hello ()
  "Return what the hello program prints."
  (string-trim (shell-command-to-string greeting-demo-hello-program)))

(provide 'greeting-demo)
;;; greeting-demo.el ends here
