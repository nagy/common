;;; greeting-demo-script-test.el --- Tests for the shebang patch  -*- lexical-binding: t; -*-

;;; Commentary:

;; Guards the ERT phase's `patchShebangs': the fixture script next to this file
;; carries a portable `#!/usr/bin/env bash' line, which a build sandbox cannot
;; execute because it has no /usr/bin/env, plus a `[[' that a POSIX sh would
;; reject.  The suite fails here unless the phase rewrote the shebang of the
;; copied test tree, so this test cannot go green on a phase that stopped
;; patching.

;;; Code:

(require 'ert)
(require 'subr-x)

(defconst greeting-demo-script-test--script
  (expand-file-name "hello-script"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "Absolute path of the fixture script that the suite spawns.")

(ert-deftest greeting-demo-script-runs-with-its-patched-interpreter ()
  "Spawn the fixture script and read its answer."
  (with-temp-buffer
    (should (zerop (call-process greeting-demo-script-test--script
                                nil t nil "nix")))
    (should (equal (string-trim (buffer-string)) "Hello, nix!"))))

(provide 'greeting-demo-script-test)
;;; greeting-demo-script-test.el ends here
