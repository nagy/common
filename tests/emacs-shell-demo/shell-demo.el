;;; shell-demo.el --- Demo package with a runtime dependency  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Daniel Nagy

;; Author: Daniel Nagy <danielnagy@posteo.de>
;; Maintainer: Daniel Nagy <danielnagy@posteo.de>
;; URL: https://github.com/nagy/common
;; Version: 0.1.0
;; Package-Requires: ((emacs "31.1") (magit-section "3.0.0"))
;; Keywords: convenience
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:

;; Fixture for the dev-shell side of `packageRequires'.  `greeting-demo' keeps
;; its optional layer in `buildRequires' and deliberately declares nothing, so
;; the shell that carries a runtime dependency needs a package of its own: a
;; human hacks on the package together with the dependencies it declares, while
;; a dependency the package does not declare stays out of the shell's closure
;; until it joins `buildRequires'.

;;; Code:

(require 'magit-section)

(defun shell-demo-section ()
  "Return the `magit-section' at point, or nil."
  (magit-current-section))

(provide 'shell-demo)
;;; shell-demo.el ends here
