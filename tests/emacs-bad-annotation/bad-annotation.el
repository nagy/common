;;; bad-annotation.el --- Fixture whose secondary file carries a malformed marker  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Daniel Nagy

;; Author: Daniel Nagy <danielnagy@posteo.de>
;; URL: https://github.com/nagy/common
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: convenience
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The control for `checks.emacs-malformed-annotation'.  This file has to
;; evaluate; `bad-annotation-extra.el' beside it holds the marker in a shape the
;; part rejects, and the two instances the check evaluates differ in that file
;; alone.

;;; Code:

(defun bad-annotation-greet ()
  "Return a greeting."
  "Hello!")

(provide 'bad-annotation)
;;; bad-annotation.el ends here
