;;; greeting-demo-optional.el --- Optional layer for greeting-demo  -*- lexical-binding: t; -*-

;;; Commentary:

;; The optional layer of the fixture package.  It `require's dash, which the
;; package does not declare in its `Package-Requires' header: a user who never
;; loads this file must not get dash installed.  `nagy.emacs.buildRequires' is
;; what puts dash on the load path of the build, so this file byte-compiles
;; (with warnings as errors) and reaches the installed package without becoming
;; a dependency of it.

;;; Code:

(require 'greeting-demo)
(require 'dash)

(defun greeting-demo-optional-greet-all (names)
  "Return one greeting per entry of NAMES."
  (--map (greeting-demo-greet it) names))

(provide 'greeting-demo-optional)
;;; greeting-demo-optional.el ends here
