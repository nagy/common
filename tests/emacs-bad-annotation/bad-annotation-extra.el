;;; bad-annotation-extra.el --- Secondary file with a malformed annotation  -*- lexical-binding: t; -*-

;;; Commentary:

;; The colon is what makes a line an annotation.  This one has none, so the scan
;; has to stop evaluation: an annotation it walks past would ship the bare
;; program name and leave the gate green.

;;; Code:

;; NIX-EMACS-PROGRAM bad-annotation-hello-program hello

(provide 'bad-annotation-extra)
;;; bad-annotation-extra.el ends here
