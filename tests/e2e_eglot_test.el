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
                (eglot-sync-connect t)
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

(defconst rustowl-eglot-e2e--async-owl-script
  "import json, sys, threading, time

def read_msg():
    hdrs = {}
    while True:
        line = sys.stdin.buffer.readline()
        if not line:
            return None
        if line in (b'\\r\\n', b'\\n'):
            break
        k, v = line.decode('ascii').split(':', 1)
        hdrs[k.strip().lower()] = v.strip()
    return json.loads(sys.stdin.buffer.read(int(hdrs['content-length'])))

write_lock = threading.Lock()
def send_msg(msg):
    body = json.dumps(msg).encode('utf-8')
    with write_lock:
        sys.stdout.buffer.write(
            f'Content-Length: {len(body)}\\r\\n\\r\\n'.encode('ascii') + body
        )
        sys.stdout.buffer.flush()

state = {'status': 'finished', 'analyzed': True, 'gen': 0, 'token': 0, 'wdp': False}
state_lock = threading.Lock()

def finish_analysis(gen, token, use_wdp):
    time.sleep(0.35)
    with state_lock:
        if state['gen'] != gen:
            return
        state['analyzed'] = True
        state['status'] = 'finished'
    if use_wdp:
        send_msg({
            'jsonrpc': '2.0',
            'method': '$/progress',
            'params': {'token': token, 'value': {'kind': 'end'}},
        })

while True:
    msg = read_msg()
    if msg is None:
        break
    method = msg.get('method')
    req_id = msg.get('id')
    if method == 'initialize':
        caps = msg.get('params', {}).get('capabilities', {})
        use_wdp = bool(caps.get('window', {}).get('workDoneProgress', False))
        with state_lock:
            state['wdp'] = use_wdp
        send_msg({
            'jsonrpc': '2.0',
            'id': req_id,
            'result': {
                'capabilities': {
                    'textDocumentSync': {'openClose': True, 'change': 2, 'save': True},
                }
            },
        })
    elif method == 'textDocument/didChange':
        with state_lock:
            state['analyzed'] = False
            state['gen'] += 1
    elif method == 'rustowl/analyze':
        with state_lock:
            state['gen'] += 1
            gen = state['gen']
            token = state['token']
            state['token'] += 1
            state['status'] = 'analyzing'
            state['analyzed'] = False
            use_wdp = state['wdp']
        if use_wdp:
            send_msg({
                'jsonrpc': '2.0',
                'method': '$/progress',
                'params': {
                    'token': token,
                    'value': {'kind': 'begin', 'title': 'RustOwl', 'percentage': 0},
                },
            })
        send_msg({'jsonrpc': '2.0', 'id': req_id, 'result': {}})
        threading.Thread(
            target=finish_analysis, args=(gen, token, use_wdp), daemon=True
        ).start()
    elif method == 'rustowl/cursor':
        with state_lock:
            analyzed = state['analyzed']
            status = state['status']
            gen = state['gen']
        decos = []
        if analyzed:
            decos = [{
                'type': 'definitely_live',
                'range': {
                    'start': {'line': 0, 'character': 16},
                    'end': {'line': 0, 'character': 17},
                },
                'hover_text': f'x lives (gen {gen})',
                'overlapped': False,
            }]
        elif status == 'finished':
            status = 'error'
        send_msg({
            'jsonrpc': '2.0',
            'id': req_id,
            'result': {'is_analyzed': analyzed, 'status': status, 'decorations': decos},
        })
    elif method == 'shutdown':
        send_msg({'jsonrpc': '2.0', 'id': req_id, 'result': None})
    elif method == 'exit':
        break
    elif req_id is not None:
        send_msg({'jsonrpc': '2.0', 'id': req_id, 'error': {'code': -32601, 'message': 'nope'}})
"
  "Mock RustOwl server simulating async analysis and optional `$/progress'.")

(defun rustowl-eglot-e2e--run-save-refresh-test (report-progress)
  "Run the save-without-cursor-move E2E test with `eglot-report-progress' set to REPORT-PROGRESS."
  (let* ((python (or (executable-find "python3")
                     (ert-skip "python3 not found")))
         (rass-ok (= 0 (call-process python nil nil nil
                                     "-c" "import rassumfrassum")))
         (_ (unless rass-ok (ert-skip "rassumfrassum not importable in PYTHONPATH")))
         (preset (rustowl-eglot-bundled-preset-file))
         (tmpdir (make-temp-file "rustowl-eglot-e2e-save-" t))
         (ra-bin (expand-file-name "rust-analyzer" tmpdir))
         (owl-bin (expand-file-name "rustowl" tmpdir))
         (rs-file (expand-file-name "main.rs" tmpdir))
         (cargo-file (expand-file-name "Cargo.toml" tmpdir)))
    (unwind-protect
        (progn
          (should
           (= 0 (call-process
                 python nil nil nil "-c"
                 (format
                  "import sys, pathlib; sys.path.insert(0, %S); import test_preset as t; \
p1 = pathlib.Path(%S); p1.write_text('#!' + sys.executable + '\\n' + t.MOCK_RA_SCRIPT); p1.chmod(0o755)"
                  (expand-file-name "tests" (file-name-directory (locate-library "rustowl-eglot")))
                  ra-bin))))
          (with-temp-file owl-bin
            (insert "#!" python "\n" rustowl-eglot-e2e--async-owl-script))
          (set-file-modes owl-bin #o755)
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
                (eglot-sync-connect t)
                (eglot-autoshutdown t)
                (eglot-report-progress report-progress)
                (rustowl-eglot-cursor-timeout 0.1)
                (orig-win-buf (window-buffer (selected-window)))
                (buf nil))
            (unwind-protect
                (progn
                  (setq buf (find-file-noselect rs-file))
                  (set-window-buffer (selected-window) buf)
                  (with-current-buffer buf
                    (prog-mode)
                    (call-interactively #'eglot)
                    (should (eglot-managed-p))
                    (rustowl-eglot-mode 1)
                    ;; Position cursor on `x' (col 16), get initial overlay,
                    ;; then edit without saving: overlays must clear and stay
                    ;; cleared until save (no misaligned on-disk ranges).
                    (goto-char (+ (point-min) 16))
                    (rustowl-eglot-cursor)
                    (should (rustowl-eglot-e2e--wait-for
                             (lambda () (= (length rustowl-eglot--overlays) 1))
                             5.0))
                    (save-excursion
                      (goto-char (+ (point-min) 20))
                      (delete-char 1)
                      (insert "2"))
                    (should (buffer-modified-p))
                    (should (null rustowl-eglot--overlays))
                    (should (null rustowl-eglot--cursor-timer))
                    (should (= (point) (+ (point-min) 16)))

                    ;; Save without moving cursor or switching buffers.
                    ;; The mock server takes 0.35s to analyze (> 0.1s cursor timeout);
                    ;; overlays must appear automatically once analysis finishes.
                    (save-buffer)
                    (should (null rustowl-eglot--overlays))
                    (unless report-progress
                      ;; Wait until `rustowl/analyze' has put the server into
                      ;; `analyzing' state, then simulate the one-shot idle timer
                      ;; firing during analysis (batch Emacs does not run idle
                      ;; timers inside `accept-process-output').
                      (should (rustowl-eglot-e2e--wait-for
                               (lambda ()
                                 (equal rustowl-eglot--status "analyzing"))
                               2.0))
                      (when (timerp rustowl-eglot--cursor-timer)
                        (cancel-timer rustowl-eglot--cursor-timer))
                      (rustowl-eglot--cursor-call-in buf))
                    (should (rustowl-eglot-e2e--wait-for
                             (lambda ()
                               (and (buffer-live-p buf)
                                    (with-current-buffer buf
                                      (and (= (length rustowl-eglot--overlays) 1)
                                           (equal rustowl-eglot--status "finished")))))
                             5.0))
                    (should (= (point) (+ (point-min) 16)))
                    (let ((ov (car rustowl-eglot--overlays)))
                      (should (eq (overlay-get ov 'face) 'rustowl-eglot-lifetime-face))
                      (should (string-prefix-p "x lives" (overlay-get ov 'help-echo))))

                    (rustowl-eglot-mode -1)))
              (when (buffer-live-p orig-win-buf)
                (set-window-buffer (selected-window) orig-win-buf))
              (when (and buf (buffer-live-p buf))
                (with-current-buffer buf
                  (when (eglot-current-server)
                    (ignore-errors (eglot-shutdown (eglot-current-server)))))
                (kill-buffer buf)))))
      (delete-directory tmpdir t))))

(ert-deftest rustowl-eglot-e2e-save-refreshes-via-progress ()
  "Saving refreshes overlays via `$/progress' end without moving cursor."
  (rustowl-eglot-e2e--run-save-refresh-test t))

(ert-deftest rustowl-eglot-e2e-save-refreshes-via-retry-fallback ()
  "Saving refreshes overlays via retry fallback when `eglot-report-progress' is nil."
  (rustowl-eglot-e2e--run-save-refresh-test nil))

(provide 'e2e_eglot_test)
;;; e2e_eglot_test.el ends here
