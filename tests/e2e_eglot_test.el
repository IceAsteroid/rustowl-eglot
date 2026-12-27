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
  "import json, sys, threading, time, uuid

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

state = {
    'status': 'finished',
    'analyzed': True,
    'gen': 0,
    'wdp': False,
    'wdp_created': 0,
    'srv_req_id': 1,
    'analyzing_queries': 0,
}
state_lock = threading.Lock()
pending_client_replies = {}

def create_wdp_token():
    token = str(uuid.uuid4())
    ev = threading.Event()
    entry = [ev, None]
    with state_lock:
        req_id = state['srv_req_id']
        state['srv_req_id'] += 1
        pending_client_replies[req_id] = entry
    send_msg({
        'jsonrpc': '2.0',
        'id': req_id,
        'method': 'window/workDoneProgress/create',
        'params': {'token': token},
    })
    ok = ev.wait(timeout=5.0)
    with state_lock:
        pending_client_replies.pop(req_id, None)
        if ok and entry[1] is not None and 'error' not in entry[1]:
            state['wdp_created'] += 1
    return token

def run_analysis(gen, use_wdp):
    # Without `$/progress', sleep longer than `rustowl-eglot--retry-interval'
    # (0.5s) so the real wall-clock post-analyze timer fires while analyzing
    # and exercises the retry loop end-to-end.
    if use_wdp:
        token = create_wdp_token()
        with state_lock:
            if state['gen'] != gen:
                return
        send_msg({
            'jsonrpc': '2.0',
            'method': '$/progress',
            'params': {
                'token': token,
                'value': {'kind': 'begin', 'title': 'RustOwl', 'percentage': 0},
            },
        })
        time.sleep(0.15)
        with state_lock:
            still_current = state['gen'] == gen
        if still_current:
            send_msg({
                'jsonrpc': '2.0',
                'method': '$/progress',
                'params': {
                    'token': token,
                    'value': {
                        'kind': 'report',
                        'message': 'analyzing demo',
                        'percentage': 50,
                    },
                },
            })
        time.sleep(0.20)
        with state_lock:
            if state['gen'] == gen:
                state['analyzed'] = True
                state['status'] = 'finished'
        send_msg({
            'jsonrpc': '2.0',
            'method': '$/progress',
            'params': {'token': token, 'value': {'kind': 'end'}},
        })
    else:
        time.sleep(0.75)
        with state_lock:
            if state['gen'] != gen:
                return
            state['analyzed'] = True
            state['status'] = 'finished'

while True:
    msg = read_msg()
    if msg is None:
        break
    method = msg.get('method')
    req_id = msg.get('id')
    if method is None and req_id is not None:
        with state_lock:
            entry = pending_client_replies.get(req_id)
        if entry is not None:
            entry[1] = msg
            entry[0].set()
        continue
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
            state['status'] = 'analyzing'
            state['analyzed'] = False
            use_wdp = state['wdp']
        send_msg({'jsonrpc': '2.0', 'id': req_id, 'result': {}})
        threading.Thread(
            target=run_analysis, args=(gen, use_wdp), daemon=True
        ).start()
    elif method == 'rustowl/cursor':
        with state_lock:
            analyzed = state['analyzed']
            status = state['status']
            gen = state['gen']
            if status == 'analyzing':
                state['analyzing_queries'] += 1
            an_q = state['analyzing_queries']
            wdp_cnt = state['wdp_created']
        decos = []
        if analyzed:
            decos = [{
                'type': 'definitely_live',
                'range': {
                    'start': {'line': 0, 'character': 16},
                    'end': {'line': 0, 'character': 17},
                },
                'hover_text': f'x lives (gen {gen}, analyzing {an_q}, wdp {wdp_cnt})',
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
  "Mock RustOwl v0.4.0 server simulating async analysis and optional `$/progress'.")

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
                    ;; `--after-save' dispatches `rustowl/analyze' without arming
                    ;; a doomed idle timer; overlays must appear automatically
                    ;; via `$/progress' end or the wall-clock fallback + retry.
                    (save-buffer)
                    (let ((this-command 'save-buffer))
                      (run-hooks 'post-command-hook))
                    (should (null rustowl-eglot--overlays))
                    (should (null rustowl-eglot--cursor-timer))
                    (unless report-progress
                      ;; Wait until `rustowl/analyze' sets `analyzing' and arms
                      ;; the real wall-clock post-analyze fallback timer.
                      (should (rustowl-eglot-e2e--wait-for
                               (lambda ()
                                 (and (equal rustowl-eglot--status "analyzing")
                                      (timerp rustowl-eglot--cursor-timer)
                                      (memq rustowl-eglot--cursor-timer
                                            timer-list)))
                               2.0)))
                    (should (rustowl-eglot-e2e--wait-for
                             (lambda ()
                               (and (buffer-live-p buf)
                                    (with-current-buffer buf
                                      (and (= (length rustowl-eglot--overlays) 1)
                                           (equal rustowl-eglot--status "finished")))))
                             5.0))
                    (should (= (point) (+ (point-min) 16)))
                    (let* ((ov (car rustowl-eglot--overlays))
                           (hover (overlay-get ov 'help-echo)))
                      (should (eq (overlay-get ov 'face) 'rustowl-eglot-lifetime-face))
                      (should (string-prefix-p "x lives" hover))
                      (if report-progress
                          (progn
                            (should (string-match-p "analyzing 0" hover))
                            (should (string-match-p "wdp 1" hover)))
                        (should (string-match-p "analyzing [1-9]" hover))
                        (should (string-match-p "wdp 0" hover))))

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

(defconst rustowl-eglot-e2e--cancel-race-owl-script
  "import json, sys, threading, time, uuid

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

state = {
    'status': 'error',
    'analyzed': False,
    'gen': 0,
    'active_tokens': set(),
    'error_cursor_replies': 0,
    'cancel_count': 0,
    'wdp_created': 0,
    'srv_req_id': 1,
}
state_lock = threading.Lock()
pending_client_replies = {}

def create_wdp_token():
    token = str(uuid.uuid4())
    ev = threading.Event()
    entry = [ev, None]
    with state_lock:
        req_id = state['srv_req_id']
        state['srv_req_id'] += 1
        pending_client_replies[req_id] = entry
    send_msg({
        'jsonrpc': '2.0',
        'id': req_id,
        'method': 'window/workDoneProgress/create',
        'params': {'token': token},
    })
    ok = ev.wait(timeout=5.0)
    with state_lock:
        pending_client_replies.pop(req_id, None)
        if ok and entry[1] is not None and 'error' not in entry[1]:
            state['wdp_created'] += 1
    return token

def run_analyze(req_id):
    # Simulate RustOwl v0.4.0's ~100ms startup sleep before spawning analysis.
    time.sleep(0.15)
    with state_lock:
        state['gen'] += 1
        gen = state['gen']
        state['status'] = 'analyzing'
        state['analyzed'] = False
    send_msg({'jsonrpc': '2.0', 'id': req_id, 'result': {}})
    token = create_wdp_token()
    with state_lock:
        if state['gen'] != gen:
            return
        state['active_tokens'].add(token)
    send_msg({
        'jsonrpc': '2.0',
        'method': '$/progress',
        'params': {
            'token': token,
            'value': {'kind': 'begin', 'title': 'RustOwl', 'percentage': 0},
        },
    })
    time.sleep(0.20)
    with state_lock:
        still_active = token in state['active_tokens']
    if still_active:
        send_msg({
            'jsonrpc': '2.0',
            'method': '$/progress',
            'params': {
                'token': token,
                'value': {
                    'kind': 'report',
                    'message': 'analyzing demo',
                    'percentage': 50,
                },
            },
        })
    time.sleep(0.25)
    should_end = False
    with state_lock:
        if token in state['active_tokens']:
            state['active_tokens'].remove(token)
            if not state['active_tokens']:
                state['analyzed'] = True
                state['status'] = 'finished'
            should_end = True
    if should_end:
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
    if method is None and req_id is not None:
        with state_lock:
            entry = pending_client_replies.get(req_id)
        if entry is not None:
            entry[1] = msg
            entry[0].set()
        continue
    if method == 'initialize':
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
            cancelled = list(state['active_tokens'])
            state['active_tokens'].clear()
            state['analyzed'] = False
            state['status'] = 'error'
            state['gen'] += 1
            if cancelled:
                state['cancel_count'] += len(cancelled)
        for tok in cancelled:
            send_msg({
                'jsonrpc': '2.0',
                'method': '$/progress',
                'params': {'token': tok, 'value': {'kind': 'end'}},
            })
    elif method == 'rustowl/analyze':
        threading.Thread(target=run_analyze, args=(req_id,), daemon=True).start()
    elif method == 'rustowl/cursor':
        with state_lock:
            analyzed = state['analyzed']
            status = state['status']
            gen = state['gen']
            if status == 'error':
                state['error_cursor_replies'] += 1
            err_cnt = state['error_cursor_replies']
            cancel_cnt = state['cancel_count']
            wdp_cnt = state['wdp_created']
        decos = []
        if analyzed:
            decos = [{
                'type': 'definitely_live',
                'range': {
                    'start': {'line': 0, 'character': 16},
                    'end': {'line': 0, 'character': 17},
                },
                'hover_text': f'x lives (gen {gen}, errors {err_cnt}, cancels {cancel_cnt}, wdp {wdp_cnt})',
                'overlapped': False,
            }]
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
  "Mock RustOwl v0.4.0 server for cancel-race `$/progress' end during sleep.")

(ert-deftest rustowl-eglot-e2e-cancel-race-and-cross-buffer-status ()
  "Rapid edit+save during analysis avoids `error' status and syncs/clears inactive buffer status."
  (let* ((python (or (executable-find "python3")
                     (ert-skip "python3 not found")))
         (rass-ok (= 0 (call-process python nil nil nil
                                     "-c" "import rassumfrassum")))
         (_ (unless rass-ok (ert-skip "rassumfrassum not importable in PYTHONPATH")))
         (preset (rustowl-eglot-bundled-preset-file))
         (tmpdir (make-temp-file "rustowl-eglot-e2e-race-" t))
         (ra-bin (expand-file-name "rust-analyzer" tmpdir))
         (owl-bin (expand-file-name "rustowl" tmpdir))
         (main-file (expand-file-name "main.rs" tmpdir))
         (lib-file (expand-file-name "lib.rs" tmpdir))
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
            (insert "#!" python "\n" rustowl-eglot-e2e--cancel-race-owl-script))
          (set-file-modes owl-bin #o755)
          (with-temp-file cargo-file
            (insert "[package]\nname = \"demo\"\nversion = \"0.1.0\"\nedition = \"2021\"\n"))
          (with-temp-file main-file
            (insert "fn main() { let x = 1; }\n"))
          (with-temp-file lib-file
            (insert "pub fn helper() { let y = 1; }\n"))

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
                (eglot-report-progress t)
                (rustowl-eglot-cursor-timeout 1.0)
                (orig-win-buf (window-buffer (selected-window)))
                (buf-main nil)
                (buf-lib nil)
                (saw-error-status nil))
            (unwind-protect
                (progn
                  (setq buf-main (find-file-noselect main-file))
                  (setq buf-lib (find-file-noselect lib-file))
                  (set-window-buffer (selected-window) buf-main)
                  (with-current-buffer buf-main
                    (prog-mode)
                    (call-interactively #'eglot)
                    (should (eglot-managed-p))
                    (rustowl-eglot-mode 1)
                    (goto-char (+ (point-min) 16)))
                  (with-current-buffer buf-lib
                    (prog-mode)
                    (should (eglot-managed-p))
                    (rustowl-eglot-mode 1))

                  ;; Start analysis #1 and wait until BOTH buffers show `analyzing'.
                  (with-current-buffer buf-main
                    (rustowl-eglot-analyze))
                  (should (rustowl-eglot-e2e--wait-for
                           (lambda ()
                             (and (equal (buffer-local-value
                                          'rustowl-eglot--status buf-main)
                                         "analyzing")
                                  (equal (buffer-local-value
                                          'rustowl-eglot--status buf-lib)
                                         "analyzing")))
                           5.0))

                  ;; Rapid edit + save while analysis #1 is in flight:
                  ;; `didChange' cancels token 0 and emits `$/progress' end while
                  ;; `rustowl/analyze' #2 is sleeping 150ms.
                  (with-current-buffer buf-main
                    (save-excursion
                      (goto-char (+ (point-min) 20))
                      (delete-char 1)
                      (insert "2"))
                    (save-buffer))

                  ;; Wait for analysis #2 to complete and refresh overlays without
                  ;; ever seeing `status: "error"'.
                  (should (rustowl-eglot-e2e--wait-for
                           (lambda ()
                             (when (equal (buffer-local-value
                                           'rustowl-eglot--status buf-main)
                                          "error")
                               (setq saw-error-status t))
                             (with-current-buffer buf-main
                               (and (= (length rustowl-eglot--overlays) 1)
                                    (equal rustowl-eglot--status "finished"))))
                           5.0))
                  (should-not saw-error-status)
                  (with-current-buffer buf-main
                    (let ((hover (overlay-get (car rustowl-eglot--overlays) 'help-echo)))
                      (should (string-match-p "errors 0" hover))
                      (should (string-match-p "cancels 1" hover))
                      (should (string-match-p "wdp 2" hover))))
                  ;; Inactive sibling buffer must NOT remain stuck on `analyzing'.
                  (should (null (buffer-local-value 'rustowl-eglot--status buf-lib)))

                  (with-current-buffer buf-main (rustowl-eglot-mode -1))
                  (with-current-buffer buf-lib (rustowl-eglot-mode -1)))
              (when (buffer-live-p orig-win-buf)
                (set-window-buffer (selected-window) orig-win-buf))
              (when (and buf-main (buffer-live-p buf-main))
                (with-current-buffer buf-main
                  (when (eglot-current-server)
                    (ignore-errors (eglot-shutdown (eglot-current-server)))))
                (kill-buffer buf-main))
              (when (and buf-lib (buffer-live-p buf-lib))
                (kill-buffer buf-lib)))))
      (delete-directory tmpdir t))))

(defconst rustowl-eglot-e2e--mode-2b-owl-script
  "import json, sys, threading, time, uuid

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

state = {
    'status': 'error',
    'analyzed': False,
    'active_token': None,
    'pending_cancel': None,
    'analyzing_cursor_queries': 0,
    'error_cursor_queries': 0,
    'wdp_created': 0,
    'srv_req_id': 1,
}
state_lock = threading.Lock()
pending_client_replies = {}

def create_wdp_token():
    token = str(uuid.uuid4())
    ev = threading.Event()
    entry = [ev, None]
    with state_lock:
        req_id = state['srv_req_id']
        state['srv_req_id'] += 1
        pending_client_replies[req_id] = entry
    send_msg({
        'jsonrpc': '2.0',
        'id': req_id,
        'method': 'window/workDoneProgress/create',
        'params': {'token': token},
    })
    ok = ev.wait(timeout=5.0)
    with state_lock:
        pending_client_replies.pop(req_id, None)
        if ok and entry[1] is not None and 'error' not in entry[1]:
            state['wdp_created'] += 1
    return token

def run_analyze(req_id):
    # Reply to `rustowl/analyze' first so client pending-analyze count drops to 0,
    # then emit the cancelled token's `$/progress' end shortly before creating
    # and starting the new UUID v4 token (Mode 2b back-to-back `end' -> `begin').
    send_msg({'jsonrpc': '2.0', 'id': req_id, 'result': {}})
    time.sleep(0.03)
    with state_lock:
        cancel_tok = state['pending_cancel']
        state['pending_cancel'] = None
        state['analyzed'] = False
        state['status'] = 'error'
    if cancel_tok is not None:
        send_msg({
            'jsonrpc': '2.0',
            'method': '$/progress',
            'params': {'token': cancel_tok, 'value': {'kind': 'end'}},
        })
    tok = create_wdp_token()
    with state_lock:
        state['active_token'] = tok
        state['status'] = 'analyzing'
    send_msg({
        'jsonrpc': '2.0',
        'method': '$/progress',
        'params': {
            'token': tok,
            'value': {'kind': 'begin', 'title': 'RustOwl', 'percentage': 0},
        },
    })
    # Sleep longer than `(max rustowl-eglot-cursor-timeout rustowl-eglot--retry-interval)'
    # (0.5s) so an uncancelled post-analyze fallback timer would fire mid-analysis.
    time.sleep(0.30)
    with state_lock:
        still_active = state['active_token'] == tok
    if still_active:
        send_msg({
            'jsonrpc': '2.0',
            'method': '$/progress',
            'params': {
                'token': tok,
                'value': {
                    'kind': 'report',
                    'message': 'analyzing demo',
                    'percentage': 50,
                },
            },
        })
    time.sleep(0.35)
    should_end = False
    with state_lock:
        if state['active_token'] == tok:
            state['active_token'] = None
            state['analyzed'] = True
            state['status'] = 'finished'
            should_end = True
    if should_end:
        send_msg({
            'jsonrpc': '2.0',
            'method': '$/progress',
            'params': {'token': tok, 'value': {'kind': 'end'}},
        })

while True:
    msg = read_msg()
    if msg is None:
        break
    method = msg.get('method')
    req_id = msg.get('id')
    if method is None and req_id is not None:
        with state_lock:
            entry = pending_client_replies.get(req_id)
        if entry is not None:
            entry[1] = msg
            entry[0].set()
        continue
    if method == 'initialize':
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
            if state['active_token'] is not None:
                state['pending_cancel'] = state['active_token']
                state['active_token'] = None
            state['analyzed'] = False
            state['status'] = 'error'
    elif method == 'rustowl/analyze':
        threading.Thread(target=run_analyze, args=(req_id,), daemon=True).start()
    elif method == 'rustowl/cursor':
        with state_lock:
            analyzed = state['analyzed']
            status = state['status']
            if status == 'analyzing':
                state['analyzing_cursor_queries'] += 1
            elif status == 'error':
                state['error_cursor_queries'] += 1
            an_cnt = state['analyzing_cursor_queries']
            err_cnt = state['error_cursor_queries']
            wdp_cnt = state['wdp_created']
        decos = []
        if analyzed:
            decos = [{
                'type': 'definitely_live',
                'range': {
                    'start': {'line': 0, 'character': 16},
                    'end': {'line': 0, 'character': 17},
                },
                'hover_text': f'x lives (analyzing {an_cnt}, errors {err_cnt}, wdp {wdp_cnt})',
                'overlapped': False,
            }]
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
  "Mock RustOwl v0.4.0 server simulating Mode 2b back-to-back `end' -> `begin'.")

(ert-deftest rustowl-eglot-e2e-mode-2b-end-then-begin-cancels-refresh ()
  "Back-to-back cancellation `$/progress' end -> new `begin' cancels queued refresh."
  (let* ((python (or (executable-find "python3")
                     (ert-skip "python3 not found")))
         (rass-ok (= 0 (call-process python nil nil nil
                                     "-c" "import rassumfrassum")))
         (_ (unless rass-ok (ert-skip "rassumfrassum not importable in PYTHONPATH")))
         (preset (rustowl-eglot-bundled-preset-file))
         (tmpdir (make-temp-file "rustowl-eglot-e2e-2b-" t))
         (ra-bin (expand-file-name "rust-analyzer" tmpdir))
         (owl-bin (expand-file-name "rustowl" tmpdir))
         (main-file (expand-file-name "main.rs" tmpdir))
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
            (insert "#!" python "\n" rustowl-eglot-e2e--mode-2b-owl-script))
          (set-file-modes owl-bin #o755)
          (with-temp-file cargo-file
            (insert "[package]\nname = \"demo\"\nversion = \"0.1.0\"\nedition = \"2021\"\n"))
          (with-temp-file main-file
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
                (eglot-report-progress t)
                (rustowl-eglot-cursor-timeout 0.1)
                (orig-win-buf (window-buffer (selected-window)))
                (buf nil))
            (unwind-protect
                (progn
                  (setq buf (find-file-noselect main-file))
                  (set-window-buffer (selected-window) buf)
                  (with-current-buffer buf
                    (prog-mode)
                    (call-interactively #'eglot)
                    (should (eglot-managed-p))
                    (rustowl-eglot-mode 1)
                    (goto-char (+ (point-min) 16))
                    ;; Cancel the initial idle timer so `rustowl/analyze' replying
                    ;; `{}' before `$/progress' `begin' arms the 0.5s post-analyze
                    ;; fallback timer, which `begin' must cancel.
                    (rustowl-eglot--cancel-timer)
                    (rustowl-eglot-analyze))
                  (should (rustowl-eglot-e2e--wait-for
                           (lambda ()
                             (with-current-buffer buf
                               (rustowl-eglot--server-progress-active-p
                                (rustowl-eglot--server))))
                           5.0))
                  (with-current-buffer buf
                    (should (null rustowl-eglot--cursor-timer)))
                  ;; Edit and save while analysis #1 is active -> Mode 2b
                  ;; `end(tok-0)' arrives ~10ms before `begin(tok-1)' after
                  ;; `rustowl/analyze' #2 has already replied `{}`.
                  (with-current-buffer buf
                    (save-excursion
                      (goto-char (+ (point-min) 20))
                      (delete-char 1)
                      (insert "2"))
                    (save-buffer)
                    (let ((this-command 'save-buffer))
                      (run-hooks 'post-command-hook)))
                  (should (rustowl-eglot-e2e--wait-for
                           (lambda ()
                             (with-current-buffer buf
                               (and (= (length rustowl-eglot--overlays) 1)
                                    (equal rustowl-eglot--status "finished"))))
                           5.0))
                  (with-current-buffer buf
                    (let ((hover (overlay-get (car rustowl-eglot--overlays) 'help-echo)))
                      (should (string-match-p "analyzing 0" hover))
                      (should (string-match-p "errors 0" hover))
                      (should (string-match-p "wdp 2" hover)))
                    (rustowl-eglot-mode -1)))
              (when (buffer-live-p orig-win-buf)
                (set-window-buffer (selected-window) orig-win-buf))
              (when (and buf (buffer-live-p buf))
                (with-current-buffer buf
                  (when (eglot-current-server)
                    (ignore-errors (eglot-shutdown (eglot-current-server)))))
                (kill-buffer buf)))))
      (delete-directory tmpdir t))))

(defconst rustowl-eglot-e2e--undo-recovery-owl-script
  "import json, pathlib, sys, threading, time, urllib.parse, uuid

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

state = {
    'root_dir': None,
    'status': 'finished',
    'analyzed': True,
    'gen': 0,
    'wdp': False,
    'wdp_created': 0,
    'srv_req_id': 1,
    'active_tokens': set(),
    'analyze_count': 0,
    'did_change_count': 0,
    'cursor_count': 0,
}
state_lock = threading.Lock()
pending_client_replies = {}

def workspace_has_compile_error(root_dir):
    if not root_dir:
        return False
    for rs in pathlib.Path(root_dir).glob('*.rs'):
        if 'COMPILE_ERROR' in rs.read_text(encoding='utf-8'):
            return True
    return False

def create_wdp_token():
    token = str(uuid.uuid4())
    ev = threading.Event()
    entry = [ev, None]
    with state_lock:
        req_id = state['srv_req_id']
        state['srv_req_id'] += 1
        pending_client_replies[req_id] = entry
    send_msg({
        'jsonrpc': '2.0',
        'id': req_id,
        'method': 'window/workDoneProgress/create',
        'params': {'token': token},
    })
    ok = ev.wait(timeout=5.0)
    with state_lock:
        pending_client_replies.pop(req_id, None)
        if ok and entry[1] is not None and 'error' not in entry[1]:
            state['wdp_created'] += 1
    return token

def run_analysis(gen, use_wdp, root_dir):
    token = None
    if use_wdp:
        token = create_wdp_token()
        with state_lock:
            if state['gen'] != gen:
                return
            state['active_tokens'].add(token)
        send_msg({
            'jsonrpc': '2.0',
            'method': '$/progress',
            'params': {
                'token': token,
                'value': {'kind': 'begin', 'title': 'RustOwl', 'percentage': 0},
            },
        })
    time.sleep(0.08)
    if use_wdp:
        with state_lock:
            still_active = token in state['active_tokens']
        if still_active:
            send_msg({
                'jsonrpc': '2.0',
                'method': '$/progress',
                'params': {
                    'token': token,
                    'value': {
                        'kind': 'report',
                        'message': 'analyzing demo',
                        'percentage': 50,
                    },
                },
            })
    time.sleep(0.08)
    has_err = workspace_has_compile_error(root_dir)
    should_end = False
    with state_lock:
        if state['gen'] == gen:
            if token is not None and token in state['active_tokens']:
                state['active_tokens'].remove(token)
                should_end = True
            if has_err:
                state['analyzed'] = False
                state['status'] = 'error'
            else:
                state['analyzed'] = True
                state['status'] = 'finished'
    if should_end:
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
    if method is None and req_id is not None:
        with state_lock:
            entry = pending_client_replies.get(req_id)
        if entry is not None:
            entry[1] = msg
            entry[0].set()
        continue
    if method == 'initialize':
        params = msg.get('params', {})
        caps = params.get('capabilities', {})
        use_wdp = bool(caps.get('window', {}).get('workDoneProgress', False))
        root_uri = params.get('rootUri')
        root_dir = urllib.parse.unquote(urllib.parse.urlparse(root_uri).path) if root_uri else None
        has_err = workspace_has_compile_error(root_dir)
        with state_lock:
            state['root_dir'] = root_dir
            state['wdp'] = use_wdp
            state['analyzed'] = not has_err
            state['status'] = 'error' if has_err else 'finished'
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
            cancelled = list(state['active_tokens'])
            state['active_tokens'].clear()
            state['did_change_count'] += 1
            state['gen'] += 1
            state['analyzed'] = False
            state['status'] = 'error'
        for tok in cancelled:
            send_msg({
                'jsonrpc': '2.0',
                'method': '$/progress',
                'params': {'token': tok, 'value': {'kind': 'end'}},
            })
    elif method == 'rustowl/analyze':
        with state_lock:
            state['analyze_count'] += 1
            state['gen'] += 1
            gen = state['gen']
            state['status'] = 'analyzing'
            state['analyzed'] = False
            use_wdp = state['wdp']
            root_dir = state['root_dir']
        send_msg({'jsonrpc': '2.0', 'id': req_id, 'result': {}})
        threading.Thread(
            target=run_analysis, args=(gen, use_wdp, root_dir), daemon=True
        ).start()
    elif method == 'rustowl/cursor':
        with state_lock:
            state['cursor_count'] += 1
            analyzed = state['analyzed']
            status = state['status']
            an_cnt = state['analyze_count']
            dc_cnt = state['did_change_count']
            wdp_cnt = state['wdp_created']
            cur_cnt = state['cursor_count']
        decos = []
        if analyzed:
            decos = [{
                'type': 'definitely_live',
                'range': {
                    'start': {'line': 0, 'character': 0},
                    'end': {'line': 0, 'character': 2},
                },
                'hover_text': f'ok (analyzes {an_cnt}, didChanges {dc_cnt}, wdp {wdp_cnt}, cursors {cur_cnt})',
                'overlapped': False,
            }]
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
  "Mock RustOwl v0.4.0 server wiping cache on `didChange' and checking disk.")

(defun rustowl-eglot-e2e--flush-did-change ()
  "Flush pending Eglot `didChange' notifications in the current buffer.
Emacs batch mode does not run `run-with-idle-timer' callbacks automatically,
so E2E tests flush `eglot--change-idle-timer' explicitly."
  (when (and (boundp 'eglot--change-idle-timer)
             (timerp eglot--change-idle-timer))
    (cancel-timer eglot--change-idle-timer)
    (setq eglot--change-idle-timer nil))
  (eglot--signal-textDocument/didChange))

(defun rustowl-eglot-e2e--run-insert-undo-recovery-test (report-progress)
  "Run Insert + Undo recovery E2E test with REPORT-PROGRESS."
  (let* ((python (or (executable-find "python3")
                     (ert-skip "python3 not found")))
         (rass-ok (= 0 (call-process python nil nil nil
                                     "-c" "import rassumfrassum")))
         (_ (unless rass-ok (ert-skip "rassumfrassum not importable in PYTHONPATH")))
         (preset (rustowl-eglot-bundled-preset-file))
         (tmpdir (make-temp-file "rustowl-eglot-e2e-undo-" t))
         (ra-bin (expand-file-name "rust-analyzer" tmpdir))
         (owl-bin (expand-file-name "rustowl" tmpdir))
         (main-file (expand-file-name "main.rs" tmpdir))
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
            (insert "#!" python "\n" rustowl-eglot-e2e--undo-recovery-owl-script))
          (set-file-modes owl-bin #o755)
          (with-temp-file cargo-file
            (insert "[package]\nname = \"demo\"\nversion = \"0.1.0\"\nedition = \"2021\"\n"))
          (with-temp-file main-file
            (insert "fn main() { let x = 1; }\n"))

          (let* ((process-environment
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
                 (buf nil)
                 (saw-error-status nil)
                 (status-watcher
                  (lambda (_sym newval op where)
                    (when (and (eq op 'set)
                               (eq where buf)
                               (equal newval "error"))
                      (setq saw-error-status t)))))
            (add-variable-watcher 'rustowl-eglot--status status-watcher)
            (unwind-protect
                (progn
                  (setq buf (find-file-noselect main-file))
                  (set-window-buffer (selected-window) buf)
                  (with-current-buffer buf
                    (prog-mode)
                    (call-interactively #'eglot)
                    (should (eglot-managed-p))
                    (rustowl-eglot-mode 1)
                    (rustowl-eglot--cancel-timer)
                    (goto-char (point-min))
                    ;; Initial overlays work before any edits.
                    (rustowl-eglot-cursor)
                    (should (rustowl-eglot-e2e--wait-for
                             (lambda () (= (length rustowl-eglot--overlays) 1))
                             5.0))
                    (should (string-match-p
                             "analyzes 0"
                             (overlay-get (car rustowl-eglot--overlays) 'help-echo)))

                    ;; Insert + Undo returns `(buffer-modified-p)' to nil while
                    ;; leaving pending Eglot `didChange' queued.
                    (undo-boundary)
                    (save-excursion
                      (goto-char (+ (point-min) 20))
                      (insert " "))
                    (should (buffer-modified-p))
                    (should (null rustowl-eglot--overlays))
                    (undo-boundary)
                    (undo)
                    (should-not (buffer-modified-p))
                    (should-not (jsonrpc-connection-ready-p
                                 (eglot-current-server) :rustowl/cursor))

                    ;; Calling `rustowl-eglot-cursor' before `didChange' flushes
                    ;; must defer rather than returning stale pre-wipe overlays.
                    (rustowl-eglot-cursor)
                    (accept-process-output nil 0.15)
                    (should (null rustowl-eglot--overlays))

                    ;; Flushing `didChange' wipes server cache, then releases the
                    ;; deferred `rustowl/cursor' -> `"error"' -> recovery
                    ;; `rustowl/analyze' -> fresh overlays without flashing `"error"'.
                    (rustowl-eglot-e2e--flush-did-change)
                    (should (rustowl-eglot-e2e--wait-for
                             (lambda ()
                               (and (= (length rustowl-eglot--overlays) 1)
                                    (equal rustowl-eglot--status "finished")))
                             5.0))
                    (should-not saw-error-status)
                    (let ((hover (overlay-get (car rustowl-eglot--overlays) 'help-echo)))
                      (should (string-match-p "analyzes 1" hover))
                      (should (string-match-p "didChanges 1" hover))
                      (should (string-match-p
                               (if report-progress "wdp 1" "wdp 0")
                               hover)))
                    (rustowl-eglot-mode -1)))
              (remove-variable-watcher 'rustowl-eglot--status status-watcher)
              (when (buffer-live-p orig-win-buf)
                (set-window-buffer (selected-window) orig-win-buf))
              (when (and buf (buffer-live-p buf))
                (with-current-buffer buf
                  (when (eglot-current-server)
                    (ignore-errors (eglot-shutdown (eglot-current-server)))))
                (kill-buffer buf)))))
      (delete-directory tmpdir t))))

(ert-deftest rustowl-eglot-e2e-insert-undo-recovery ()
  "Insert + Undo defers `rustowl/cursor' behind `didChange' and recovers via progress."
  (rustowl-eglot-e2e--run-insert-undo-recovery-test t))

(ert-deftest rustowl-eglot-e2e-insert-undo-recovery-without-progress ()
  "Insert + Undo recovers via fallback timer when `eglot-report-progress' is nil."
  (rustowl-eglot-e2e--run-insert-undo-recovery-test nil))

(ert-deftest rustowl-eglot-e2e-sibling-recovery-and-modified-guard ()
  "Sibling buffer does not recover while another buffer is modified, and recovers once undone."
  (let* ((python (or (executable-find "python3")
                     (ert-skip "python3 not found")))
         (rass-ok (= 0 (call-process python nil nil nil
                                     "-c" "import rassumfrassum")))
         (_ (unless rass-ok (ert-skip "rassumfrassum not importable in PYTHONPATH")))
         (preset (rustowl-eglot-bundled-preset-file))
         (tmpdir (make-temp-file "rustowl-eglot-e2e-sib-undo-" t))
         (ra-bin (expand-file-name "rust-analyzer" tmpdir))
         (owl-bin (expand-file-name "rustowl" tmpdir))
         (main-file (expand-file-name "main.rs" tmpdir))
         (lib-file (expand-file-name "lib.rs" tmpdir))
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
            (insert "#!" python "\n" rustowl-eglot-e2e--undo-recovery-owl-script))
          (set-file-modes owl-bin #o755)
          (with-temp-file cargo-file
            (insert "[package]\nname = \"demo\"\nversion = \"0.1.0\"\nedition = \"2021\"\n"))
          (with-temp-file main-file
            (insert "fn main() { let x = 1; }\n"))
          (with-temp-file lib-file
            (insert "pub fn helper() { let y = 1; }\n"))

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
                (eglot-report-progress t)
                (orig-win-buf (window-buffer (selected-window)))
                (buf-main nil)
                (buf-lib nil))
            (unwind-protect
                (progn
                  (setq buf-main (find-file-noselect main-file))
                  (setq buf-lib (find-file-noselect lib-file))
                  (set-window-buffer (selected-window) buf-main)
                  (with-current-buffer buf-main
                    (prog-mode)
                    (call-interactively #'eglot)
                    (should (eglot-managed-p))
                    (rustowl-eglot-mode 1)
                    (rustowl-eglot--cancel-timer))
                  (with-current-buffer buf-lib
                    (prog-mode)
                    (should (eglot-managed-p))
                    (rustowl-eglot-mode 1)
                    (rustowl-eglot--cancel-timer)
                    (goto-char (point-min)))

                  ;; Edit `buf-main' (leaving it modified) and flush `didChange'
                  ;; so RustOwl wipes its workspace-wide cache.
                  (with-current-buffer buf-main
                    (undo-boundary)
                    (save-excursion
                      (goto-char (+ (point-min) 20))
                      (insert " "))
                    (should (buffer-modified-p))
                    (rustowl-eglot-e2e--flush-did-change))

                  ;; Clean sibling `buf-lib' queries cursor while `buf-main' is
                  ;; still modified: must receive `"error"' and NOT recover.
                  (set-window-buffer (selected-window) buf-lib)
                  (with-current-buffer buf-lib
                    (rustowl-eglot-cursor)
                    (should (rustowl-eglot-e2e--wait-for
                             (lambda () (equal rustowl-eglot--status "error"))
                             5.0))
                    (accept-process-output nil 0.25)
                    (should (equal rustowl-eglot--status "error"))
                    (should (null rustowl-eglot--overlays))
                    (should-not (rustowl-eglot--server-progress-active-p
                                 (rustowl-eglot--server)))
                    (should-not (rustowl-eglot--server-analyze-pending-p
                                 (rustowl-eglot--server)))
                    (should (gethash (rustowl-eglot--server)
                                     rustowl-eglot--dirty-servers)))

                  ;; Undo `buf-main' back to unmodified and flush `didChange'.
                  (with-current-buffer buf-main
                    (undo-boundary)
                    (undo)
                    (should-not (buffer-modified-p))
                    (rustowl-eglot-e2e--flush-did-change))

                  ;; Now sibling `buf-lib' recovers via one-shot `rustowl/analyze'.
                  (set-window-buffer (selected-window) buf-lib)
                  (with-current-buffer buf-lib
                    (rustowl-eglot-cursor)
                    (should (rustowl-eglot-e2e--wait-for
                             (lambda ()
                               (and (= (length rustowl-eglot--overlays) 1)
                                    (equal rustowl-eglot--status "finished")))
                             5.0))
                    (let ((hover (overlay-get (car rustowl-eglot--overlays) 'help-echo)))
                      (should (string-match-p "analyzes 1" hover))
                      (should (string-match-p "wdp 1" hover))))

                  (with-current-buffer buf-main (rustowl-eglot-mode -1))
                  (with-current-buffer buf-lib (rustowl-eglot-mode -1)))
              (when (buffer-live-p orig-win-buf)
                (set-window-buffer (selected-window) orig-win-buf))
              (when (and buf-main (buffer-live-p buf-main))
                (with-current-buffer buf-main
                  (when (eglot-current-server)
                    (ignore-errors (eglot-shutdown (eglot-current-server)))))
                (kill-buffer buf-main))
              (when (and buf-lib (buffer-live-p buf-lib))
                (kill-buffer buf-lib)))))
      (delete-directory tmpdir t))))

(ert-deftest rustowl-eglot-e2e-no-retry-loop-on-compile-error ()
  "Genuine compile error runs at most one recovery analyze after Insert + Undo."
  (let* ((python (or (executable-find "python3")
                     (ert-skip "python3 not found")))
         (rass-ok (= 0 (call-process python nil nil nil
                                     "-c" "import rassumfrassum")))
         (_ (unless rass-ok (ert-skip "rassumfrassum not importable in PYTHONPATH")))
         (preset (rustowl-eglot-bundled-preset-file))
         (tmpdir (make-temp-file "rustowl-eglot-e2e-err-" t))
         (ra-bin (expand-file-name "rust-analyzer" tmpdir))
         (owl-bin (expand-file-name "rustowl" tmpdir))
         (main-file (expand-file-name "main.rs" tmpdir))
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
            (insert "#!" python "\n" rustowl-eglot-e2e--undo-recovery-owl-script))
          (set-file-modes owl-bin #o755)
          (with-temp-file cargo-file
            (insert "[package]\nname = \"demo\"\nversion = \"0.1.0\"\nedition = \"2021\"\n"))
          (with-temp-file main-file
            (insert "fn main() { COMPILE_ERROR; let x = 1; }\n"))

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
                (eglot-report-progress t)
                (orig-win-buf (window-buffer (selected-window)))
                (buf nil))
            (unwind-protect
                (progn
                  (setq buf (find-file-noselect main-file))
                  (set-window-buffer (selected-window) buf)
                  (with-current-buffer buf
                    (prog-mode)
                    (call-interactively #'eglot)
                    (should (eglot-managed-p))
                    (rustowl-eglot-mode 1)
                    (rustowl-eglot--cancel-timer)
                    (goto-char (point-min))

                    ;; Insert + Undo on broken file marks server dirty.
                    (undo-boundary)
                    (save-excursion
                      (goto-char (point-max))
                      (insert " "))
                    (undo-boundary)
                    (undo)
                    (should-not (buffer-modified-p))
                    (rustowl-eglot-e2e--flush-did-change)

                    ;; First cursor triggers ONE-SHOT recovery analyze #1, which
                    ;; fails compilation on disk; post-`end' cursor then receives
                    ;; `"error"' and must NOT trigger a second recovery analyze.
                    (rustowl-eglot-cursor)
                    (should (rustowl-eglot-e2e--wait-for
                             (lambda ()
                               (and (equal rustowl-eglot--status "error")
                                    (not (rustowl-eglot--server-progress-active-p
                                          (rustowl-eglot--server)))
                                    (not (rustowl-eglot--server-analyze-pending-p
                                          (rustowl-eglot--server)))
                                    (null rustowl-eglot--cursor-timer)))
                             5.0))
                    (should-not (gethash (rustowl-eglot--server)
                                         rustowl-eglot--dirty-servers))

                    ;; Another cursor query still stays `"error"' with no loop.
                    (rustowl-eglot-cursor)
                    (accept-process-output nil 0.30)
                    (should (equal rustowl-eglot--status "error"))
                    (should (null rustowl-eglot--overlays))
                    (should-not (rustowl-eglot--server-progress-active-p
                                 (rustowl-eglot--server)))

                    ;; Fix the compile error and save (analyze #2) to prove total
                    ;; analyzes on the server equals exactly 2 (1 recovery + 1 save).
                    (save-excursion
                      (goto-char (point-min))
                      (should (search-forward "COMPILE_ERROR; " nil t))
                      (replace-match ""))
                    (save-buffer)
                    (should (rustowl-eglot-e2e--wait-for
                             (lambda ()
                               (and (= (length rustowl-eglot--overlays) 1)
                                    (equal rustowl-eglot--status "finished")))
                             5.0))
                    (let ((hover (overlay-get (car rustowl-eglot--overlays) 'help-echo)))
                      (should (string-match-p "analyzes 2" hover))
                      (should (string-match-p "wdp 2" hover)))
                    (rustowl-eglot-mode -1)))
              (when (buffer-live-p orig-win-buf)
                (set-window-buffer (selected-window) orig-win-buf))
              (when (and buf (buffer-live-p buf))
                (with-current-buffer buf
                  (when (eglot-current-server)
                    (ignore-errors (eglot-shutdown (eglot-current-server)))))
                (kill-buffer buf)))))
      (delete-directory tmpdir t))))

(ert-deftest rustowl-eglot-e2e-delayed-did-change-cross-buffer-recovery ()
  "Delayed sibling `didChange' re-marks server dirty and recovers after cancellation."
  (let* ((python (or (executable-find "python3")
                     (ert-skip "python3 not found")))
         (rass-ok (= 0 (call-process python nil nil nil
                                     "-c" "import rassumfrassum")))
         (_ (unless rass-ok (ert-skip "rassumfrassum not importable in PYTHONPATH")))
         (preset (rustowl-eglot-bundled-preset-file))
         (tmpdir (make-temp-file "rustowl-eglot-e2e-xbuf-" t))
         (ra-bin (expand-file-name "rust-analyzer" tmpdir))
         (owl-bin (expand-file-name "rustowl" tmpdir))
         (main-file (expand-file-name "main.rs" tmpdir))
         (lib-file (expand-file-name "lib.rs" tmpdir))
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
            (insert "#!" python "\n" rustowl-eglot-e2e--undo-recovery-owl-script))
          (set-file-modes owl-bin #o755)
          (with-temp-file cargo-file
            (insert "[package]\nname = \"demo\"\nversion = \"0.1.0\"\nedition = \"2021\"\n"))
          (with-temp-file main-file
            (insert "fn main() { let x = 1; }\n"))
          (with-temp-file lib-file
            (insert "pub fn helper() { let y = 1; }\n"))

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
                (eglot-report-progress t)
                (orig-win-buf (window-buffer (selected-window)))
                (buf-main nil)
                (buf-lib nil))
            (unwind-protect
                (progn
                  (setq buf-main (find-file-noselect main-file))
                  (setq buf-lib (find-file-noselect lib-file))
                  (set-window-buffer (selected-window) buf-main)
                  (with-current-buffer buf-main
                    (prog-mode)
                    (call-interactively #'eglot)
                    (should (eglot-managed-p))
                    (rustowl-eglot-mode 1)
                    (rustowl-eglot--cancel-timer))
                  (with-current-buffer buf-lib
                    (prog-mode)
                    (should (eglot-managed-p))
                    (rustowl-eglot-mode 1)
                    (rustowl-eglot--cancel-timer)
                    (goto-char (point-min)))

                  ;; Case 1: `buf-main' flushes `didChange' #1, then undoes
                  ;; (queuing `didChange' #2); `buf-lib' starts recovery before
                  ;; `didChange' #2 flushes and cancels it.  Outgoing `didChange'
                  ;; #2 re-marks the server dirty so `buf-lib' recovers cleanly.
                  (with-current-buffer buf-main
                    (undo-boundary)
                    (save-excursion
                      (goto-char (+ (point-min) 20))
                      (insert " "))
                    (rustowl-eglot-e2e--flush-did-change)
                    (undo-boundary)
                    (undo)
                    (should-not (buffer-modified-p)))
                  (set-window-buffer (selected-window) buf-lib)
                  (with-current-buffer buf-lib
                    (rustowl-eglot-cursor))
                  (should (rustowl-eglot-e2e--wait-for
                           (lambda ()
                             (with-current-buffer buf-lib
                               (rustowl-eglot--server-progress-active-p
                                (rustowl-eglot--server))))
                           5.0))
                  (with-current-buffer buf-main
                    (rustowl-eglot-e2e--flush-did-change))
                  (should (rustowl-eglot-e2e--wait-for
                           (lambda ()
                             (with-current-buffer buf-lib
                               (and (= (length rustowl-eglot--overlays) 1)
                                    (equal rustowl-eglot--status "finished"))))
                           5.0))
                  (with-current-buffer buf-lib
                    (should-not (gethash (rustowl-eglot--server)
                                         rustowl-eglot--dirty-servers))
                    (let ((hover (overlay-get (car rustowl-eglot--overlays) 'help-echo)))
                      (should (string-match-p "analyzes 2" hover))
                      (should (string-match-p "didChanges 2" hover))))

                  ;; Case 2: `buf-lib' saves while `buf-main' has a pending undo
                  ;; `didChange'; `buf-main' flushes mid-analysis and cancels
                  ;; `buf-lib''s analyze.  Outgoing `didChange' re-marks the
                  ;; server dirty so `buf-lib' recovers instead of sticking.
                  (with-current-buffer buf-lib
                    (save-excursion
                      (goto-char (point-max))
                      (insert " ")))
                  (with-current-buffer buf-main
                    (undo-boundary)
                    (save-excursion
                      (goto-char (+ (point-min) 20))
                      (insert " "))
                    (undo-boundary)
                    (undo)
                    (should-not (buffer-modified-p)))
                  (set-window-buffer (selected-window) buf-lib)
                  (with-current-buffer buf-lib
                    (save-buffer))
                  (should (rustowl-eglot-e2e--wait-for
                           (lambda ()
                             (with-current-buffer buf-lib
                               (rustowl-eglot--server-progress-active-p
                                (rustowl-eglot--server))))
                           5.0))
                  (with-current-buffer buf-main
                    (rustowl-eglot-e2e--flush-did-change))
                  (should (rustowl-eglot-e2e--wait-for
                           (lambda ()
                             (with-current-buffer buf-lib
                               (and (= (length rustowl-eglot--overlays) 1)
                                    (equal rustowl-eglot--status "finished"))))
                           5.0))
                  (with-current-buffer buf-lib
                    (should-not (gethash (rustowl-eglot--server)
                                         rustowl-eglot--dirty-servers))
                    (let ((hover (overlay-get (car rustowl-eglot--overlays) 'help-echo)))
                      (should (string-match-p "analyzes 4" hover))
                      (should (string-match-p "wdp 4" hover))))

                  (with-current-buffer buf-main (rustowl-eglot-mode -1))
                  (with-current-buffer buf-lib (rustowl-eglot-mode -1)))
              (when (buffer-live-p orig-win-buf)
                (set-window-buffer (selected-window) orig-win-buf))
              (when (and buf-main (buffer-live-p buf-main))
                (with-current-buffer buf-main
                  (when (eglot-current-server)
                    (ignore-errors (eglot-shutdown (eglot-current-server)))))
                (kill-buffer buf-main))
              (when (and buf-lib (buffer-live-p buf-lib))
                (kill-buffer buf-lib)))))
      (delete-directory tmpdir t))))

(provide 'e2e_eglot_test)
;;; e2e_eglot_test.el ends here
