;;; e2e_eglot_test.el --- Live Eglot + rassumfrassum end-to-end test -*- lexical-binding: t; -*-

;;; Commentary:
;; Spawns real Emacs Eglot against real `rassumfrassum' + `rassumfrassum/rustowl.py'
;; backed by mock `rust-analyzer' and `rustowl' stdio servers to verify the full
;; JSON-RPC / Eglot / overlay / save-analyze pipeline end-to-end.

;;; Code:

(require 'ert)
(require 'eglot)
(require 'rustowl-eglot)

(defun rustowl-eglot-e2e--wait-for (pred &optional timeout)
  "Poll `accept-process-output' until PRED returns non-nil or TIMEOUT expires."
  (let ((deadline (+ (float-time) (or timeout 10.0))))
    (while (and (not (funcall pred)) (< (float-time) deadline))
      (accept-process-output nil 0.05))
    (funcall pred)))

(ert-deftest rustowl-eglot-e2e-eglot-with-rassumfrassum ()
  (let* ((python (or (executable-find "python3")
                     (ert-skip "python3 not found")))
         (rass-ok (= 0 (call-process python nil nil nil
                                     "-c" "import rassumfrassum")))
         (_ (unless rass-ok (ert-skip "rassumfrassum not importable in PYTHONPATH")))
         (preset (rustowl-eglot-bundled-preset-file))
         (tmpdir (make-temp-file "rustowl-eglot-e2e-" t))
         (ra-bin (expand-file-name "rust-analyzer" tmpdir))
         (owl-bin (expand-file-name "rustowl" tmpdir))
         (rs-file (expand-file-name "main.rs" tmpdir))
         (cargo-file (expand-file-name "Cargo.toml" tmpdir)))
    (unwind-protect
        (progn
          ;; Extract mock server scripts from tests/test_preset.py
          (should
           (= 0 (call-process
                 python nil nil nil "-c"
                 (format
                  "import sys, pathlib; sys.path.insert(0, %S); import test_preset as t; \
p1 = pathlib.Path(%S); p1.write_text('#!' + sys.executable + '\\n' + t.MOCK_RA_SCRIPT); p1.chmod(0o755); \
p2 = pathlib.Path(%S); p2.write_text('#!' + sys.executable + '\\n' + t.MOCK_RUSTOWL_SCRIPT); p2.chmod(0o755)"
                  (expand-file-name "tests" (file-name-directory (locate-library "rustowl-eglot")))
                  ra-bin owl-bin))))
          (with-temp-file cargo-file
            (insert "[package]\nname = \"demo\"\nversion = \"0.1.0\"\nedition = \"2021\"\n"))
          (with-temp-file rs-file
            (insert "fn main() { let x = 1; }\n"))

          (let ((process-environment
                 (append (list (format "RASS_RUST_ANALYZER=%s" ra-bin)
                               (format "RASS_RUSTOWL=%s" owl-bin))
                         process-environment))
                (eglot-server-programs
                 (list (cons '(prog-mode text-mode)
                             (list python "-m" "rassumfrassum"
                                   "--log-level" "warn"
                                   preset))))
                (eglot-sync-connect 10)
                (eglot-autoshutdown t)
                (buf nil))
            (unwind-protect
                (progn
                  (setq buf (find-file-noselect rs-file))
                  (with-current-buffer buf
                    (prog-mode)
                    (call-interactively #'eglot)
                    (should (eglot-managed-p))
                    (should (eglot-server-capable :experimental :rustowl))
                    (should (eglot-server-capable :hoverProvider))

                    ;; Enable rustowl-eglot-mode and trigger cursor request
                    (rustowl-eglot-mode 1)
                    (goto-char (+ (point-min) 4))
                    (rustowl-eglot-cursor)
                    (should (rustowl-eglot-e2e--wait-for
                             (lambda () (and (buffer-live-p buf)
                                             (with-current-buffer buf
                                               (= (length rustowl-eglot--overlays) 1))))
                             5.0))
                    (let ((ov (car rustowl-eglot--overlays)))
                      (should (eq (overlay-get ov 'face) 'rustowl-eglot-lifetime-face))
                      (should (equal (overlay-get ov 'help-echo)
                                     "variable `x` definitely lives here")))

                    ;; Trigger rustowl/analyze and verify status transitions
                    (setq rustowl-eglot--status nil)
                    (rustowl-eglot-analyze)
                    (should (rustowl-eglot-e2e--wait-for
                             (lambda () (equal rustowl-eglot--status "analyzing"))
                             5.0))

                    ;; Verify rust-analyzer hover still works through the same Eglot server
                    (let ((hover (jsonrpc-request
                                  (eglot-current-server)
                                  :textDocument/hover
                                  (list :textDocument (list :uri (rustowl-eglot--buffer-uri))
                                        :position (list :line 0 :character 4)))))
                      (should (equal (plist-get (plist-get hover :contents) :value)
                                     "mock ra hover")))

                    (rustowl-eglot-mode -1)
                    (should (null rustowl-eglot--overlays))))
              (when (and buf (buffer-live-p buf))
                (with-current-buffer buf
                  (when (eglot-current-server)
                    (ignore-errors (eglot-shutdown (eglot-current-server)))))
                (kill-buffer buf)))))
      (delete-directory tmpdir t))))

(provide 'e2e_eglot_test)
;;; e2e_eglot_test.el ends here
