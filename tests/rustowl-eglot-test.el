;;; rustowl-eglot-test.el --- ERT tests for rustowl-eglot.el -*- lexical-binding: t; -*-

;;; Commentary:
;; Unit tests for `rustowl-eglot'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'rustowl-eglot)

(defun rustowl-eglot-test--make-deco (type &optional overlapped hover-text
                                           s-line s-char e-line e-char)
  "Build a plist mimicking a JSON-RPC decoded RustOwl decoration."
  (list :type type
        :range (list :start (list :line (or s-line 0) :character (or s-char 0))
                     :end (list :line (or e-line 0) :character (or e-char 2)))
        :hover_text (or hover-text (format "hover for %s" type))
        :overlapped (if overlapped t :json-false)))

(ert-deftest rustowl-eglot-test-line-and-column ()
  (with-temp-buffer
    (insert "line1\nline2\nαβγ\n")
    (goto-char (point-min))
    (should (= (rustowl-eglot--line-number-at-pos) 0))
    (should (= (rustowl-eglot--current-column) 0))
    (forward-char 3)
    (should (= (rustowl-eglot--current-column) 3))
    (forward-line 1)
    (should (= (rustowl-eglot--line-number-at-pos) 1))
    (should (= (rustowl-eglot--current-column) 0))
    ;; Unicode characters: 1 char per scalar value (matches Rust `chars()')
    (forward-line 1)
    (forward-char 2)
    (should (= (rustowl-eglot--line-number-at-pos) 2))
    (should (= (rustowl-eglot--current-column) 2))))

(ert-deftest rustowl-eglot-test-line-col-to-pos ()
  (with-temp-buffer
    (insert "abc\ndef\nghi")
    (should (= (rustowl-eglot--line-col-to-pos 0 0) (point-min)))
    (let ((pos (rustowl-eglot--line-col-to-pos 1 2)))
      (goto-char pos)
      (should (= (rustowl-eglot--line-number-at-pos) 1))
      (should (= (rustowl-eglot--current-column) 2)))
    ;; Out-of-bounds clamping
    (should (= (rustowl-eglot--line-col-to-pos 99 0) (point-max)))
    (should (= (rustowl-eglot--line-col-to-pos 0 99) (+ (point-min) 3)))
    ;; Negative values error
    (should-error (rustowl-eglot--line-col-to-pos -1 0))
    (should-error (rustowl-eglot--line-col-to-pos 0 -1))))

(ert-deftest rustowl-eglot-test-json-false-overlapped ()
  "Ensure `:json-false' (JSON false in `jsonrpc') is NOT treated as overlapped."
  (with-temp-buffer
    (insert "let x = String::new();")
    (let ((resp (list :is_analyzed t
                      :status "finished"
                      :decorations
                      (vector
                       (rustowl-eglot-test--make-deco
                        "definitely_live" nil "x lives" 0 0 0 5)
                       (rustowl-eglot-test--make-deco
                        "imm_borrow" t "hidden overlapped" 0 6 0 10)))))
      (rustowl-eglot--apply-response resp)
      (should (= (length rustowl-eglot--overlays) 1))
      (let ((ov (car rustowl-eglot--overlays)))
        (should (eq (overlay-get ov 'face) 'rustowl-eglot-lifetime-face))
        (should (equal (overlay-get ov 'help-echo) "x lives"))
        (should (= (overlay-start ov) 1))
        (should (= (overlay-end ov) 6))))))

(ert-deftest rustowl-eglot-test-all-v04-decoration-types ()
  "In v0.4+, legacy `lifetime' is ignored while CFG types are rendered."
  (with-temp-buffer
    (insert "0123456789abcdef")
    (let ((resp
           (list
            :is_analyzed t
            :status "finished"
            :decorations
            (vector
             (rustowl-eglot-test--make-deco "lifetime" nil "legacy" 0 0 0 2)
             (rustowl-eglot-test--make-deco "definitely_live" nil nil 0 0 0 2)
             (rustowl-eglot-test--make-deco "maybe_initialized" nil nil 0 2 0 4)
             (rustowl-eglot-test--make-deco "imm_borrow" nil nil 0 4 0 6)
             (rustowl-eglot-test--make-deco "mut_borrow" nil nil 0 6 0 8)
             (rustowl-eglot-test--make-deco "move" nil nil 0 8 0 10)
             (rustowl-eglot-test--make-deco "call" nil nil 0 10 0 12)
             (rustowl-eglot-test--make-deco "outlive" nil nil 0 12 0 14)
             (rustowl-eglot-test--make-deco "shared_mut" nil nil 0 14 0 16)))))
      (rustowl-eglot--apply-response resp)
      (let ((faces (mapcar (lambda (ov) (overlay-get ov 'face))
                           rustowl-eglot--overlays)))
        (should (= (length faces) 8))
        (should (memq 'rustowl-eglot-lifetime-face faces))
        (should (= (cl-count 'rustowl-eglot-lifetime-face faces) 1))
        (should (memq 'rustowl-eglot-maybe-initialized-face faces))
        (should (memq 'rustowl-eglot-imm-borrow-face faces))
        (should (memq 'rustowl-eglot-mut-borrow-face faces))
        (should (memq 'rustowl-eglot-move-face faces))
        (should (memq 'rustowl-eglot-call-face faces))
        (should (memq 'rustowl-eglot-outlive-face faces))
        (should (memq 'rustowl-eglot-shared-mut-face faces))))))

(ert-deftest rustowl-eglot-test-v03-legacy-lifetime-fallback ()
  "In v0.3.x (no CFG liveness types), `lifetime' renders with lifetime face."
  (with-temp-buffer
    (insert "let x = 1;")
    (let ((resp (list :is_analyzed t
                      :status "finished"
                      :decorations
                      (vector
                       (rustowl-eglot-test--make-deco
                        "lifetime" nil "lifetime of x" 0 0 0 5)))))
      (rustowl-eglot--apply-response resp)
      (should (= (length rustowl-eglot--overlays) 1))
      (should (eq (overlay-get (car rustowl-eglot--overlays) 'face)
                  'rustowl-eglot-lifetime-face)))))

(ert-deftest rustowl-eglot-test-stale-response-discarded ()
  "Async responses arriving after cursor movement must be ignored."
  (with-temp-buffer
    (insert "let x = 1;\nlet y = 2;\n")
    (set-buffer-modified-p nil)
    (goto-char (point-min))
    (let ((rustowl-eglot-mode t)
          (captured-cb nil)
          (fake-server (list 'fake-server)))
      (cl-letf (((symbol-function 'rustowl-eglot--server)
                 (lambda () fake-server))
                ((symbol-function 'jsonrpc-async-request)
                 (lambda (_conn _method _params &rest args)
                   (setq captured-cb (plist-get args :success-fn)))))
        (rustowl-eglot--send-cursor
         '(:position (:line 0 :character 0) :document (:uri "file:///a.rs")))
        (should (functionp captured-cb))
        ;; Move point before callback fires
        (forward-char 5)
        (funcall captured-cb
                 (list :is_analyzed t
                       :status "finished"
                       :decorations
                       (vector (rustowl-eglot-test--make-deco
                                "definitely_live" nil nil 0 0 0 4))))
        (should (null rustowl-eglot--overlays))))))

(ert-deftest rustowl-eglot-test-method-not-found-caching ()
  "Servers rejecting `rustowl/cursor' or `rustowl/analyze' with -32601 are cached."
  (let ((rustowl-eglot--unsupported-cursor-servers
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--unsupported-analyze-servers
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'plain-ra))
        (calls 0))
    (with-temp-buffer
      (insert "fn main() {}")
      (set-buffer-modified-p nil)
      (cl-letf (((symbol-function 'rustowl-eglot--server)
                 (lambda () fake-server))
                ((symbol-function 'jsonrpc-async-request)
                 (lambda (_conn _method _params &rest args)
                   (cl-incf calls)
                   (funcall (plist-get args :error-fn)
                            '(:code -32601 :message "Method not found")))))
        ;; First cursor call hits server and caches unsupported
        (rustowl-eglot--send-cursor
         '(:position (:line 0 :character 0) :document (:uri "file:///a.rs")))
        (should (= calls 1))
        (should (gethash fake-server rustowl-eglot--unsupported-cursor-servers))
        ;; Second cursor call is skipped
        (rustowl-eglot--send-cursor
         '(:position (:line 0 :character 0) :document (:uri "file:///a.rs")))
        (should (= calls 1))
        ;; First analyze call hits server and caches unsupported
        (rustowl-eglot--analyze-request)
        (should (= calls 2))
        (should (gethash fake-server rustowl-eglot--unsupported-analyze-servers))
        ;; Second analyze call is skipped
        (rustowl-eglot--analyze-request)
        (should (= calls 2))))))

(ert-deftest rustowl-eglot-test-analyze-sends-empty-hash-table ()
  "Verify `rustowl/analyze' passes an empty hash-table (serializes to `{}`)."
  (let ((rustowl-eglot--unsupported-analyze-servers
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-srv))
        (sent-method nil)
        (sent-params nil))
    (with-temp-buffer
      (cl-letf (((symbol-function 'rustowl-eglot--server)
                 (lambda () fake-server))
                ((symbol-function 'jsonrpc-async-request)
                 (lambda (_conn method params &rest _args)
                   (setq sent-method method
                         sent-params params))))
        (rustowl-eglot--analyze-request)
        (should (eq sent-method :rustowl/analyze))
        (should (hash-table-p sent-params))
        (should (equal (jsonrpc--json-encode sent-params) "{}"))))))

(ert-deftest rustowl-eglot-test-minor-mode-hooks-and-cleanup ()
  "Enabling/disabling `rustowl-eglot-mode' manages buffer-local hooks cleanly."
  (with-temp-buffer
    (insert "fn main() {}")
    (set-buffer-modified-p nil)
    (rustowl-eglot-mode 1)
    (should (memq #'rustowl-eglot--post-command post-command-hook))
    (should (memq #'rustowl-eglot--after-save after-save-hook))
    (should (memq #'rustowl-eglot--after-change after-change-functions))
    (should (timerp rustowl-eglot--cursor-timer))
    ;; Verify save hook depth places analyze/refresh AFTER default depth-0 eglot didSave
    (add-hook 'after-save-hook #'ignore nil t)
    (let ((pos-eglot (cl-position #'ignore after-save-hook))
          (pos-owl (cl-position #'rustowl-eglot--after-save after-save-hook)))
      (should (< pos-eglot pos-owl)))
    (rustowl-eglot--make-overlay 1 4 'rustowl-eglot-lifetime-face "hi")
    (should (= (length rustowl-eglot--overlays) 1))
    (rustowl-eglot-mode -1)
    (should-not (memq #'rustowl-eglot--post-command post-command-hook))
    (should-not (memq #'rustowl-eglot--after-save after-save-hook))
    (should-not (memq #'rustowl-eglot--after-change after-change-functions))
    (should (null rustowl-eglot--cursor-timer))
    (should (null rustowl-eglot--overlays))))

(ert-deftest rustowl-eglot-test-inactive-buffer-timer-reset ()
  "Clear expired idle timer for inactive buffers so returning re-arms it."
  (with-temp-buffer
    (let ((rust-buf (current-buffer))
          (cursor-calls 0))
      (insert "let x = 1;")
      (set-buffer-modified-p nil)
      (rustowl-eglot-mode 1)
      (unwind-protect
          (cl-letf (((symbol-function 'rustowl-eglot-cursor)
                     (lambda () (cl-incf cursor-calls))))
            ;; Simulate the idle timer firing while another buffer is active.
            (should (timerp rustowl-eglot--cursor-timer))
            (cancel-timer rustowl-eglot--cursor-timer)
            (with-temp-buffer
              (rustowl-eglot--cursor-call-in rust-buf))
            (should (= cursor-calls 0))
            (should (null rustowl-eglot--cursor-timer))
            ;; Returning without moving point should re-arm the idle timer.
            (let ((this-command 'other-window))
              (rustowl-eglot--post-command))
            (should (timerp rustowl-eglot--cursor-timer))
            ;; Firing while active clears the timer and triggers cursor request.
            (cancel-timer rustowl-eglot--cursor-timer)
            (rustowl-eglot--cursor-call-in rust-buf)
            (should (= cursor-calls 1))
            (should (null rustowl-eglot--cursor-timer)))
        (rustowl-eglot-mode -1)))))

(ert-deftest rustowl-eglot-test-save-rearms-cursor-timer ()
  "Saving clears stale state and only arms a timer when analyze is not sent."
  (let ((rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--pending-analyzes
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--unsupported-analyze-servers
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-srv))
        (cur-server nil)
        (rpc-calls 0)
        (last-callbacks nil))
    (setq cur-server fake-server)
    (with-temp-buffer
      (insert "let x = 1;")
      (set-buffer-modified-p nil)
      (goto-char (+ (point-min) 4))
      (rustowl-eglot-mode 1)
      (unwind-protect
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () cur-server))
                    ((symbol-function 'jsonrpc-async-request)
                     (lambda (_conn _method _params &rest args)
                       (cl-incf rpc-calls)
                       (setq last-callbacks
                             (list :success (plist-get args :success-fn)
                                   :error (plist-get args :error-fn)
                                   :timeout (plist-get args :timeout-fn))))))
            ;; Case 1: `rustowl/analyze' dispatched on save.
            ;; Old timer, overlays, retry-count, and stale error status are cleared,
            ;; request-id is bumped, last-point/tick reset, and NO doomed idle timer
            ;; is armed up front (nor re-armed by `post-command-hook').
            (let ((old-timer rustowl-eglot--cursor-timer)
                  (old-req-id rustowl-eglot--request-id))
              (rustowl-eglot--make-overlay
               1 5 'rustowl-eglot-lifetime-face "stale")
              (setq rustowl-eglot--retry-count 7
                    rustowl-eglot--last-point 1
                    rustowl-eglot--last-tick -1
                    rustowl-eglot--status "error")
              (rustowl-eglot--after-save)
              (should (= rpc-calls 1))
              (should-not (memq old-timer timer-idle-list))
              (should-not (memq old-timer timer-list))
              (should (> rustowl-eglot--request-id old-req-id))
              (should (null rustowl-eglot--overlays))
              (should (= rustowl-eglot--retry-count 0))
              (should (= rustowl-eglot--last-point (point)))
              (should (= rustowl-eglot--last-tick (buffer-chars-modified-tick)))
              (should (null rustowl-eglot--status))
              (should (null rustowl-eglot--cursor-timer))
              (should (rustowl-eglot--server-analyze-pending-p fake-server))
              ;; `post-command-hook' right after `save-buffer' must not arm a doomed timer.
              (let ((this-command 'save-buffer))
                (rustowl-eglot--post-command))
              (should (null rustowl-eglot--cursor-timer)))

            ;; Analyze `:success-fn' without `$/progress' schedules wall-clock refresh.
            (funcall (plist-get last-callbacks :success) (make-hash-table))
            (should (timerp rustowl-eglot--cursor-timer))
            (should (memq rustowl-eglot--cursor-timer timer-list))
            (should-not (memq rustowl-eglot--cursor-timer timer-idle-list))
            (rustowl-eglot--cancel-timer)

            ;; Stale `"analyzing"' status is also cleared on save; `:timeout-fn'
            ;; schedules the single wall-clock fallback refresh.
            (setq rustowl-eglot--status "analyzing")
            (rustowl-eglot--after-save)
            (should (= rpc-calls 2))
            (should (null rustowl-eglot--status))
            (should (null rustowl-eglot--cursor-timer))
            (funcall (plist-get last-callbacks :timeout))
            (should (timerp rustowl-eglot--cursor-timer))
            (should (memq rustowl-eglot--cursor-timer timer-list))
            (rustowl-eglot--cancel-timer)

            ;; Non-`-32601' `:error-fn' also schedules the single wall-clock fallback.
            (rustowl-eglot--after-save)
            (should (= rpc-calls 3))
            (should (null rustowl-eglot--cursor-timer))
            (funcall (plist-get last-callbacks :error)
                     '(:code -32603 :message "internal error"))
            (should (timerp rustowl-eglot--cursor-timer))
            (should (memq rustowl-eglot--cursor-timer timer-list))
            (rustowl-eglot--cancel-timer)

            ;; If `$/progress' is active when analyze completes, no fallback timer is armed,
            ;; and a non-moving `post-command' also avoids arming a doomed idle timer.
            (rustowl-eglot--after-save)
            (should (= rpc-calls 4))
            (puthash fake-server '("tok-active") rustowl-eglot--progress-tokens)
            (funcall (plist-get last-callbacks :success) (make-hash-table))
            (should (null rustowl-eglot--cursor-timer))
            (let ((this-command 'recenter-top-bottom))
              (rustowl-eglot--post-command))
            (should (null rustowl-eglot--cursor-timer))
            ;; Moving point during active progress still arms an idle timer.
            (forward-char 1)
            (let ((this-command 'forward-char))
              (rustowl-eglot--post-command))
            (should (timerp rustowl-eglot--cursor-timer))
            (should (memq rustowl-eglot--cursor-timer timer-idle-list))
            (rustowl-eglot--cancel-timer)
            (remhash fake-server rustowl-eglot--progress-tokens)

            ;; Case 2: `rustowl-eglot-analyze-on-save' nil arms directly:
            ;; idle timer when not idle, wall-clock timer when already idle.
            (let ((rustowl-eglot-analyze-on-save nil))
              (cl-letf (((symbol-function 'current-idle-time) (lambda () nil)))
                (rustowl-eglot--after-save)
                (should (= rpc-calls 4))
                (should (timerp rustowl-eglot--cursor-timer))
                (should (memq rustowl-eglot--cursor-timer timer-idle-list))
                (should-not (memq rustowl-eglot--cursor-timer timer-list)))
              (cl-letf (((symbol-function 'current-idle-time)
                         (lambda () '(0 2 0 0))))
                (rustowl-eglot--after-save)
                (should (= rpc-calls 4))
                (should (timerp rustowl-eglot--cursor-timer))
                (should (memq rustowl-eglot--cursor-timer timer-list))
                (should-not (memq rustowl-eglot--cursor-timer timer-idle-list))))
            (rustowl-eglot--cancel-timer)

            ;; Case 3: server already cached as unsupported for `rustowl/analyze'
            ;; skips RPC and arms directly (idle vs wall-clock by `current-idle-time').
            (puthash fake-server t rustowl-eglot--unsupported-analyze-servers)
            (cl-letf (((symbol-function 'current-idle-time) (lambda () nil)))
              (rustowl-eglot--after-save)
              (should (= rpc-calls 4))
              (should (timerp rustowl-eglot--cursor-timer))
              (should (memq rustowl-eglot--cursor-timer timer-idle-list)))
            (cl-letf (((symbol-function 'current-idle-time)
                       (lambda () '(0 1 0 0))))
              (rustowl-eglot--after-save)
              (should (= rpc-calls 4))
              (should (timerp rustowl-eglot--cursor-timer))
              (should (memq rustowl-eglot--cursor-timer timer-list)))
            (rustowl-eglot--cancel-timer)
            (remhash fake-server rustowl-eglot--unsupported-analyze-servers)

            ;; Case 4: no live server skips RPC and arms directly.
            (setq cur-server nil)
            (cl-letf (((symbol-function 'current-idle-time) (lambda () nil)))
              (rustowl-eglot--after-save)
              (should (= rpc-calls 4))
              (should (timerp rustowl-eglot--cursor-timer))
              (should (memq rustowl-eglot--cursor-timer timer-idle-list)))
            (rustowl-eglot--cancel-timer))
        (rustowl-eglot-mode -1)))))

(ert-deftest rustowl-eglot-test-analyze-success-schedules-refresh ()
  "Successful `rustowl/analyze' schedules refresh if timer already expired."
  (let ((rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--unsupported-analyze-servers
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-srv))
        (captured-cb nil))
    (with-temp-buffer
      (insert "let x = 1;")
      (set-buffer-modified-p nil)
      (rustowl-eglot-mode 1)
      (unwind-protect
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () fake-server))
                    ((symbol-function 'jsonrpc-async-request)
                     (lambda (_conn _method _params &rest args)
                       (setq captured-cb (plist-get args :success-fn)))))
            (rustowl-eglot--cancel-timer)
            (rustowl-eglot--analyze-request)
            (should (functionp captured-cb))
            (funcall captured-cb (make-hash-table))
            (should (equal rustowl-eglot--status "analyzing"))
            (should (timerp rustowl-eglot--cursor-timer)))
        (rustowl-eglot-mode -1)))))

(ert-deftest rustowl-eglot-test-progress-end-triggers-refresh ()
  "Track RustOwl `$/progress' tokens, avoid polling, and refresh on `end'."
  (let ((rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-srv))
        (captured-cb nil)
        (cursor-calls 0)
        (eglot-report-progress nil))
    (with-temp-buffer
      (let ((rust-buf (current-buffer)))
        (insert "let x = 1;")
        (set-buffer-modified-p nil)
        (rustowl-eglot-mode 1)
        (rustowl-eglot--cancel-timer)
        (unwind-protect
            (cl-letf (((symbol-function 'rustowl-eglot--server)
                       (lambda () fake-server))
                      ((symbol-function 'jsonrpc-async-request)
                       (lambda (_conn _method _params &rest args)
                         (setq captured-cb (plist-get args :success-fn)))))
              ;; Non-RustOwl progress notifications (e.g. rust-analyzer) are ignored.
              (eglot-handle-notification
               fake-server '$/progress
               :token "rustAnalyzer/Indexing"
               :value '(:kind "begin" :title "Indexing"))
              (should-not (rustowl-eglot--server-progress-active-p fake-server))
              (eglot-handle-notification
               fake-server '$/progress
               :token "rustAnalyzer/Indexing"
               :value '(:kind "end"))
              (should (null rustowl-eglot--cursor-timer))

              ;; RustOwl progress begin with integer token 0 is tracked.
              (eglot-handle-notification
               fake-server '$/progress
               :token 0
               :value '(:kind "begin" :title "RustOwl" :percentage 0))
              (should (rustowl-eglot--server-progress-active-p fake-server))

              ;; While RustOwl progress is active, an `analyzing' cursor reply
              ;; does not start a polling retry timer.
              (rustowl-eglot--send-cursor
               '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
              (funcall captured-cb
                       (list :is_analyzed :json-false
                             :status "analyzing"
                             :decorations []))
              (should (equal rustowl-eglot--status "analyzing"))
              (should (null rustowl-eglot--cursor-timer))
              (should (= rustowl-eglot--retry-count 0))

              ;; Progress end while buffer has unsaved edits (cancellation) is ignored.
              (set-buffer-modified-p t)
              (eglot-handle-notification
               fake-server '$/progress
               :token 0
               :value '(:kind "end"))
              (should-not (rustowl-eglot--server-progress-active-p fake-server))
              (should (null rustowl-eglot--cursor-timer))

              ;; Progress end while buffer is saved schedules a refresh timer.
              (set-buffer-modified-p nil)
              (eglot-handle-notification
               fake-server '$/progress
               :token 1
               :value '(:kind "begin" :title "RustOwl" :percentage 0))
              (eglot-handle-notification
               fake-server '$/progress
               :token 1
               :value '(:kind "end"))
              (should-not (rustowl-eglot--server-progress-active-p fake-server))
              (should (timerp rustowl-eglot--cursor-timer))

              ;; Firing the scheduled timer invokes `rustowl-eglot-cursor'.
              (cancel-timer rustowl-eglot--cursor-timer)
              (cl-letf (((symbol-function 'rustowl-eglot-cursor)
                         (lambda () (cl-incf cursor-calls))))
                (rustowl-eglot--cursor-call-in rust-buf))
              (should (= cursor-calls 1))
              (should (null rustowl-eglot--cursor-timer))

              ;; RustOwl v0.4.0 UUID v4 string tokens with `report' notifications
              ;; also track cleanly and refresh only on `end'.
              (let ((uuid-tok "550e8400-e29b-41d4-a716-446655440000"))
                (eglot-handle-notification
                 fake-server '$/progress
                 :token uuid-tok
                 :value '(:kind "begin" :title "RustOwl" :percentage 0))
                (should (rustowl-eglot--server-progress-active-p fake-server))
                (should (equal rustowl-eglot--status "analyzing"))
                (eglot-handle-notification
                 fake-server '$/progress
                 :token uuid-tok
                 :value '(:kind "report" :message "analyzing demo" :percentage 50))
                (should (rustowl-eglot--server-progress-active-p fake-server))
                (should (equal rustowl-eglot--status "analyzing"))
                (should (null rustowl-eglot--cursor-timer))
                (eglot-handle-notification
                 fake-server '$/progress
                 :token uuid-tok
                 :value '(:kind "end"))
                (should-not (rustowl-eglot--server-progress-active-p fake-server))
                (should (null rustowl-eglot--status))
                (should (timerp rustowl-eglot--cursor-timer))
                (rustowl-eglot--cancel-timer)))
          (rustowl-eglot-mode -1))))))

(ert-deftest rustowl-eglot-test-analyzing-retry-fallback ()
  "Retry `rustowl/cursor' while analyzing when no `$/progress' token is active."
  (let ((rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-srv))
        (captured-cb nil))
    (with-temp-buffer
      (insert "let x = 1;")
      (set-buffer-modified-p nil)
      (rustowl-eglot-mode 1)
      (rustowl-eglot--cancel-timer)
      (unwind-protect
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () fake-server))
                    ((symbol-function 'jsonrpc-async-request)
                     (lambda (_conn _method _params &rest args)
                       (setq captured-cb (plist-get args :success-fn)))))
            ;; Analyzing reply without progress token schedules a bounded retry.
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
            (funcall captured-cb
                     (list :is_analyzed :json-false
                           :status "analyzing"
                           :decorations []))
            (should (timerp rustowl-eglot--cursor-timer))
            (should (= rustowl-eglot--retry-count 1))
            (rustowl-eglot--cancel-timer)

            ;; Finished reply renders overlays, resets retry count, and stops retrying.
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
            (funcall captured-cb
                     (list :is_analyzed t
                           :status "finished"
                           :decorations
                           (vector (rustowl-eglot-test--make-deco
                                    "definitely_live" nil "x lives" 0 0 0 5))))
            (should (= (length rustowl-eglot--overlays) 1))
            (should (null rustowl-eglot--cursor-timer))
            (should (= rustowl-eglot--retry-count 0))

            ;; Error reply does not retry.
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
            (funcall captured-cb
                     (list :is_analyzed :json-false
                           :status "error"
                           :decorations []))
            (should (null rustowl-eglot--cursor-timer))
            (should (= rustowl-eglot--retry-count 0))

            ;; Retry count stops at `rustowl-eglot--max-retries'.
            (setq rustowl-eglot--retry-count rustowl-eglot--max-retries)
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
            (funcall captured-cb
                     (list :is_analyzed :json-false
                           :status "analyzing"
                           :decorations []))
            (should (null rustowl-eglot--cursor-timer))

            ;; RustOwl v0.3.x (no `:status', `:is_analyzed :json-false') retries when saved,
            ;; but not when buffer has unsaved edits.
            (setq rustowl-eglot--retry-count 0)
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
            (funcall captured-cb
                     (list :is_analyzed :json-false :decorations []))
            (should (timerp rustowl-eglot--cursor-timer))
            (should (= rustowl-eglot--retry-count 1))
            (rustowl-eglot--cancel-timer)

            (set-buffer-modified-p t)
            (should-not (rustowl-eglot--response-analyzing-p
                         (list :is_analyzed :json-false :decorations []))))
        (rustowl-eglot-mode -1)))))

(ert-deftest rustowl-eglot-test-unsaved-edits-suppress-overlays ()
  "Editing a buffer clears overlays immediately and skips cursor queries until saved."
  (with-temp-buffer
    (let ((fake-server (list 'rustowl-srv))
          (rpc-calls 0)
          (captured-cb nil))
      (insert "let foo = 1;\n")
      (set-buffer-modified-p nil)
      (goto-char (+ (point-min) 4))
      (rustowl-eglot-mode 1)
      (unwind-protect
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () fake-server))
                    ((symbol-function 'jsonrpc-async-request)
                     (lambda (_conn _method _params &rest args)
                       (cl-incf rpc-calls)
                       (setq captured-cb (plist-get args :success-fn)))))
            ;; Render an overlay and simulate an in-flight cursor request before editing.
            (rustowl-eglot--cancel-timer)
            (rustowl-eglot--make-overlay 5 8 'rustowl-eglot-lifetime-face "foo lives")
            (setq rustowl-eglot--status "analyzing")
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
            (should (= rpc-calls 1))
            (should (functionp captured-cb))

            ;; Insert spaces before `foo' without saving: `after-change-functions'
            ;; must clear overlays/timer/analyzing status immediately.
            (insert "  ")
            (should (buffer-modified-p))
            (should (null rustowl-eglot--overlays))
            (should (null rustowl-eglot--cursor-timer))
            (should (null rustowl-eglot--status))

            ;; A late in-flight response arriving after the edit must be ignored.
            (funcall captured-cb
                     (list :is_analyzed t
                           :status "finished"
                           :decorations
                           (vector (rustowl-eglot-test--make-deco
                                    "definitely_live" nil "foo lives" 0 4 0 7))))
            (should (null rustowl-eglot--overlays))

            ;; `post-command-hook', timer firing, and direct cursor requests must
            ;; not arm timers or query the server while the buffer is modified.
            (let ((this-command 'self-insert-command))
              (rustowl-eglot--post-command))
            (should (null rustowl-eglot--cursor-timer))
            (rustowl-eglot--cursor-call-in (current-buffer))
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 6) :document (:uri "file:///a.rs")))
            (should (= rpc-calls 1))
            (should (null rustowl-eglot--overlays))

            ;; Insert a character inside `foo' as well: still no timer or overlays.
            (forward-char 1)
            (insert "x")
            (let ((this-command 'self-insert-command))
              (rustowl-eglot--post-command))
            (should (null rustowl-eglot--cursor-timer))
            (should (null rustowl-eglot--overlays))

            ;; Once saved / marked unmodified, `post-command-hook' re-arms the timer.
            (set-buffer-modified-p nil)
            (let ((this-command 'undo))
              (rustowl-eglot--post-command))
            (should (timerp rustowl-eglot--cursor-timer))

            ;; Editing also clears stale `"error"' status immediately even when
            ;; no overlays or timer are active.
            (rustowl-eglot--cancel-timer)
            (rustowl-eglot-clear-overlays)
            (setq rustowl-eglot--status "error")
            (should (equal (rustowl-eglot--lighter) " RustOwl[!]"))
            (insert " ")
            (should (null rustowl-eglot--status))
            (should (equal (rustowl-eglot--lighter) " RustOwl")))
        (rustowl-eglot-mode -1)))))

(ert-deftest rustowl-eglot-test-cursor-call-in-selected-window-active ()
  "Timer firing while another buffer is temporarily current still refreshes selected-window buffer."
  (let ((rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--pending-analyzes
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-srv))
        (orig-win-buf (window-buffer (selected-window)))
        (rust-buf (generate-new-buffer " *rustowl-selected-win-test*"))
        (other-buf (generate-new-buffer " *rustowl-other-buf-test*"))
        (cursor-calls 0)
        (seen-cur-buf nil))
    (unwind-protect
        (progn
          (with-current-buffer rust-buf
            (insert "let x = 1;")
            (set-buffer-modified-p nil)
            (rustowl-eglot-mode 1))
          (set-window-buffer (selected-window) rust-buf)
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () fake-server))
                    ((symbol-function 'rustowl-eglot-cursor)
                     (lambda ()
                       (setq seen-cur-buf (current-buffer))
                       (cl-incf cursor-calls))))
            ;; Real timer firing while `(current-buffer)' is `other-buf' (during
            ;; `accept-process-output'), while `(selected-window)' still shows `rust-buf'.
            (with-current-buffer rust-buf
              (rustowl-eglot--schedule-cursor-refresh 0.02 t)
              (should (timerp rustowl-eglot--cursor-timer)))
            (with-current-buffer other-buf
              (should-not (eq (current-buffer) rust-buf))
              (should (eq (window-buffer (selected-window)) rust-buf))
              (accept-process-output nil 0.08))
            (should (= cursor-calls 1))
            (should (eq seen-cur-buf rust-buf))
            (with-current-buffer rust-buf
              (should (null rustowl-eglot--cursor-timer))
              (should-not rustowl-eglot--progress-refresh-pending))

            ;; When neither `(current-buffer)' nor `(selected-window)' is `rust-buf',
            ;; timer clears itself without querying and clears stale `analyzing'
            ;; status when no `$/progress' token is active.
            (set-window-buffer (selected-window) other-buf)
            (with-current-buffer rust-buf
              (setq rustowl-eglot--status "analyzing")
              (rustowl-eglot--reset-cursor-timer)
              (should (timerp rustowl-eglot--cursor-timer))
              (cancel-timer rustowl-eglot--cursor-timer))
            (with-current-buffer other-buf
              (rustowl-eglot--cursor-call-in rust-buf))
            (should (= cursor-calls 1))
            (with-current-buffer rust-buf
              (should (null rustowl-eglot--cursor-timer))
              (should (null rustowl-eglot--status)))

            ;; When `$/progress' IS active on the server, inactive timer expiration
            ;; preserves `analyzing' until the final `$/progress' end clears it.
            (puthash fake-server '("tok-active") rustowl-eglot--progress-tokens)
            (with-current-buffer rust-buf
              (setq rustowl-eglot--status "analyzing")
              (rustowl-eglot--reset-cursor-timer)
              (cancel-timer rustowl-eglot--cursor-timer))
            (with-current-buffer other-buf
              (rustowl-eglot--cursor-call-in rust-buf))
            (should (= cursor-calls 1))
            (with-current-buffer rust-buf
              (should (null rustowl-eglot--cursor-timer))
              (should (equal rustowl-eglot--status "analyzing")))))
      (when (buffer-live-p orig-win-buf)
        (set-window-buffer (selected-window) orig-win-buf))
      (when (buffer-live-p rust-buf)
        (with-current-buffer rust-buf (rustowl-eglot-mode -1))
        (kill-buffer rust-buf))
      (when (buffer-live-p other-buf)
        (kill-buffer other-buf)))))

(ert-deftest rustowl-eglot-test-progress-end-suppressed-during-pending-analyze ()
  "Cancellation `$/progress' end while `rustowl/analyze' is pending does not trigger refresh."
  (let ((rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--pending-analyzes
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--unsupported-analyze-servers
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-srv))
        (eglot-report-progress nil)
        (callbacks nil))
    (with-temp-buffer
      (insert "let x = 1;")
      (set-buffer-modified-p nil)
      (rustowl-eglot-mode 1)
      (rustowl-eglot--cancel-timer)
      (unwind-protect
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () fake-server))
                    ((symbol-function 'jsonrpc-async-request)
                     (lambda (_conn _method _params &rest args)
                       (push (list :success (plist-get args :success-fn)
                                   :error (plist-get args :error-fn)
                                   :timeout (plist-get args :timeout-fn))
                             callbacks))))
            ;; Analysis #1 is active.
            (eglot-handle-notification
             fake-server '$/progress
             :token "tok-1"
             :value '(:kind "begin" :title "RustOwl" :percentage 0))
            (should (rustowl-eglot--server-progress-active-p fake-server))

            ;; Rapid save triggers `rustowl/analyze' #2 and arms normal idle timer.
            (rustowl-eglot--analyze-request)
            (should (rustowl-eglot--server-analyze-pending-p fake-server))
            (rustowl-eglot--reset-cursor-timer)
            (let ((idle-timer rustowl-eglot--cursor-timer))
              (should (timerp idle-timer))
              (should-not rustowl-eglot--progress-refresh-pending)

              ;; Cancellation `$/progress' end from analysis #1 arrives during
              ;; `rustowl/analyze' #2's startup sleep: must NOT schedule a 0.05s
              ;; refresh or overwrite the existing idle timer.
              (eglot-handle-notification
               fake-server '$/progress
               :token "tok-1"
               :value '(:kind "end"))
              (should-not (rustowl-eglot--server-progress-active-p fake-server))
              (should (eq rustowl-eglot--cursor-timer idle-timer))
              (should-not rustowl-eglot--progress-refresh-pending))

            ;; With no existing timer, cancellation `end' still schedules nothing.
            (rustowl-eglot--cancel-timer)
            (eglot-handle-notification
             fake-server '$/progress
             :token "tok-1b"
             :value '(:kind "begin" :title "RustOwl" :percentage 0))
            (eglot-handle-notification
             fake-server '$/progress
             :token "tok-1b"
             :value '(:kind "end"))
            (should (null rustowl-eglot--cursor-timer))

            ;; A second overlapping `rustowl/analyze' raises count to 2.
            (rustowl-eglot--analyze-request)
            (let ((cb2 (car callbacks))
                  (cb1 (cadr callbacks)))
              ;; Finishing #1 leaves #2 pending (count = 1), so `end' is still suppressed.
              (funcall (plist-get cb1 :success) (make-hash-table))
              (should (rustowl-eglot--server-analyze-pending-p fake-server))
              (should (null rustowl-eglot--cursor-timer))
              (eglot-handle-notification
               fake-server '$/progress
               :token "tok-2a"
               :value '(:kind "begin" :title "RustOwl" :percentage 0))
              (eglot-handle-notification
               fake-server '$/progress
               :token "tok-2a"
               :value '(:kind "end"))
              (should (null rustowl-eglot--cursor-timer))

              ;; Timeout decrements count back to 0 cleanly and schedules fallback.
              (funcall (plist-get cb2 :timeout))
              (should-not (rustowl-eglot--server-analyze-pending-p fake-server))
              (should (timerp rustowl-eglot--cursor-timer))
              (should (memq rustowl-eglot--cursor-timer timer-list))
              (rustowl-eglot--cancel-timer))

            ;; Error callback also decrements count cleanly and schedules fallback.
            (rustowl-eglot--analyze-request)
            (should (rustowl-eglot--server-analyze-pending-p fake-server))
            (funcall (plist-get (car callbacks) :error)
                     '(:code -32603 :message "internal error"))
            (should-not (rustowl-eglot--server-analyze-pending-p fake-server))
            (should (timerp rustowl-eglot--cursor-timer))
            (should (memq rustowl-eglot--cursor-timer timer-list))
            (rustowl-eglot--cancel-timer)

            ;; Synchronous error from `jsonrpc-async-request' does not leak count.
            (cl-letf (((symbol-function 'jsonrpc-async-request)
                       (lambda (&rest _args) (error "boom"))))
              (should-error (rustowl-eglot--analyze-request)))
            (should-not (rustowl-eglot--server-analyze-pending-p fake-server))

            ;; Once no analyze is pending, normal `$/progress' end refreshes again.
            (eglot-handle-notification
             fake-server '$/progress
             :token "tok-final"
             :value '(:kind "begin" :title "RustOwl" :percentage 0))
            (eglot-handle-notification
             fake-server '$/progress
             :token "tok-final"
             :value '(:kind "end"))
            (should (timerp rustowl-eglot--cursor-timer))
            (should rustowl-eglot--progress-refresh-pending)
            (rustowl-eglot--cancel-timer)

            ;; Short cursor timer firing while `rustowl/analyze' is pending
            ;; skips querying during the startup sleep and recovers once
            ;; `rustowl/analyze' returns (both on success and v0.3.x -32601).
            (let ((cursor-calls 0)
                  (rust-buf (current-buffer)))
              (cl-letf (((symbol-function 'rustowl-eglot-cursor)
                         (lambda () (cl-incf cursor-calls))))
                (rustowl-eglot--analyze-request)
                (rustowl-eglot--cursor-call-in rust-buf)
                (should (= cursor-calls 0))
                (should (null rustowl-eglot--cursor-timer))
                (funcall (plist-get (car callbacks) :success) (make-hash-table))
                (should (timerp rustowl-eglot--cursor-timer))
                (rustowl-eglot--cancel-timer)

                (rustowl-eglot--analyze-request)
                (rustowl-eglot--cursor-call-in rust-buf)
                (should (= cursor-calls 0))
                (funcall (plist-get (car callbacks) :error)
                         '(:code -32601 :message "Method not found"))
                (should (timerp rustowl-eglot--cursor-timer))
                (rustowl-eglot--cancel-timer))))
        (rustowl-eglot-mode -1)))))

(ert-deftest rustowl-eglot-test-progress-begin-cancels-queued-end-refresh ()
  "New RustOwl `$/progress' begin cancels queued post-`end' refresh timers."
  (let ((rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--pending-analyzes
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-srv))
        (eglot-report-progress nil))
    (with-temp-buffer
      (insert "let x = 1;")
      (set-buffer-modified-p nil)
      (rustowl-eglot-mode 1)
      (rustowl-eglot--cancel-timer)
      (unwind-protect
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () fake-server)))
            ;; Back-to-back `end' -> `begin': queued 0.05s refresh timer is cancelled.
            (eglot-handle-notification
             fake-server '$/progress
             :token "tok-old"
             :value '(:kind "begin" :title "RustOwl" :percentage 0))
            (eglot-handle-notification
             fake-server '$/progress
             :token "tok-old"
             :value '(:kind "end"))
            (let ((queued-timer rustowl-eglot--cursor-timer))
              (should (timerp queued-timer))
              (should rustowl-eglot--progress-refresh-pending)

              ;; Non-RustOwl `$/progress' begin must NOT cancel the queued refresh.
              (eglot-handle-notification
               fake-server '$/progress
               :token "rustAnalyzer/Indexing"
               :value '(:kind "begin" :title "Indexing"))
              (should (eq rustowl-eglot--cursor-timer queued-timer))
              (should rustowl-eglot--progress-refresh-pending)

              ;; RustOwl `$/progress' begin cancels the queued post-`end' timer.
              (eglot-handle-notification
               fake-server '$/progress
               :token "tok-new"
               :value '(:kind "begin" :title "RustOwl" :percentage 0))
              (should (null rustowl-eglot--cursor-timer))
              (should-not rustowl-eglot--progress-refresh-pending)
              (should-not (memq queued-timer timer-list)))

            ;; Post-analyze fallback timer (e.g. `rustowl/analyze' replies `{}'
            ;; before `$/progress' `begin') is also cancelled by `begin'.
            (remhash fake-server rustowl-eglot--progress-tokens)
            (rustowl-eglot--maybe-schedule-post-analyze-refresh fake-server t)
            (let ((fallback-timer rustowl-eglot--cursor-timer))
              (should (timerp fallback-timer))
              (should rustowl-eglot--progress-refresh-pending)
              (eglot-handle-notification
               fake-server '$/progress
               :token "tok-post-analyze"
               :value '(:kind "begin" :title "RustOwl" :percentage 0))
              (should (null rustowl-eglot--cursor-timer))
              (should-not rustowl-eglot--progress-refresh-pending)
              (should-not (memq fallback-timer timer-list)))

            ;; Fallback retry timer is likewise cancelled if `$/progress' `begin' arrives.
            (remhash fake-server rustowl-eglot--progress-tokens)
            (rustowl-eglot--maybe-retry-cursor
             fake-server '(:is_analyzed :json-false :status "analyzing") t)
            (let ((retry-timer rustowl-eglot--cursor-timer))
              (should (timerp retry-timer))
              (should rustowl-eglot--progress-refresh-pending)
              (eglot-handle-notification
               fake-server '$/progress
               :token "tok-retry"
               :value '(:kind "begin" :title "RustOwl" :percentage 0))
              (should (null rustowl-eglot--cursor-timer))
              (should-not rustowl-eglot--progress-refresh-pending)
              (should-not (memq retry-timer timer-list)))

            ;; Normal idle timer (not an automatic refresh) is NOT cancelled by `begin'.
            (rustowl-eglot--reset-cursor-timer)
            (let ((idle-timer rustowl-eglot--cursor-timer))
              (should (timerp idle-timer))
              (should-not rustowl-eglot--progress-refresh-pending)
              (eglot-handle-notification
               fake-server '$/progress
               :token "tok-other"
               :value '(:kind "begin" :title "RustOwl" :percentage 0))
              (should (eq rustowl-eglot--cursor-timer idle-timer))
              (should-not rustowl-eglot--progress-refresh-pending)))
        (rustowl-eglot-mode -1)))))

(ert-deftest rustowl-eglot-test-multi-target-progress-refreshes-per-token ()
  "Ending one target token refreshes immediately while keeping analyzing status until last ends."
  (let ((rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--pending-analyzes
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-srv))
        (eglot-report-progress nil))
    (with-temp-buffer
      (insert "let x = 1;")
      (set-buffer-modified-p nil)
      (rustowl-eglot-mode 1)
      (rustowl-eglot--cancel-timer)
      (unwind-protect
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () fake-server)))
            (eglot-handle-notification
             fake-server '$/progress
             :token "uuid-target-a"
             :value '(:kind "begin" :title "RustOwl" :percentage 0))
            (eglot-handle-notification
             fake-server '$/progress
             :token "uuid-target-b"
             :value '(:kind "begin" :title "RustOwl" :percentage 0))
            (should (equal rustowl-eglot--status "analyzing"))

            ;; First target finishes while second is still running:
            ;; keep `analyzing' status, but STILL schedule immediate refresh.
            (eglot-handle-notification
             fake-server '$/progress
             :token "uuid-target-a"
             :value '(:kind "end"))
            (should (rustowl-eglot--server-progress-active-p fake-server))
            (should (equal rustowl-eglot--status "analyzing"))
            (should (timerp rustowl-eglot--cursor-timer))
            (should rustowl-eglot--progress-refresh-pending)
            (rustowl-eglot--cancel-timer)

            ;; Last target finishes: clear `analyzing' status and schedule refresh.
            (eglot-handle-notification
             fake-server '$/progress
             :token "uuid-target-b"
             :value '(:kind "end"))
            (should-not (rustowl-eglot--server-progress-active-p fake-server))
            (should (null rustowl-eglot--status))
            (should (timerp rustowl-eglot--cursor-timer))
            (should rustowl-eglot--progress-refresh-pending))
        (rustowl-eglot-mode -1)))))

(ert-deftest rustowl-eglot-test-analyze-success-guards-modified-and-disabled ()
  "`rustowl/analyze' `:success-fn' does not set `analyzing' on modified, disabled, or killed buffers."
  (let ((rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--pending-analyzes
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--unsupported-analyze-servers
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-srv))
        (captured-cb nil))
    (cl-letf (((symbol-function 'rustowl-eglot--server)
               (lambda () fake-server))
              ((symbol-function 'jsonrpc-async-request)
               (lambda (_conn _method _params &rest args)
                 (setq captured-cb (plist-get args :success-fn)))))
      ;; Case 1: buffer edited before `rustowl/analyze' replies.
      (with-temp-buffer
        (insert "let x = 1;")
        (set-buffer-modified-p nil)
        (rustowl-eglot-mode 1)
        (rustowl-eglot--cancel-timer)
        (unwind-protect
            (progn
              (rustowl-eglot--analyze-request)
              (insert " ")
              (should (buffer-modified-p))
              (funcall captured-cb (make-hash-table))
              (should (null rustowl-eglot--status))
              (should (null rustowl-eglot--cursor-timer))
              (should-not (rustowl-eglot--server-analyze-pending-p fake-server)))
          (rustowl-eglot-mode -1)))

      ;; Case 2: minor mode disabled before `rustowl/analyze' replies.
      (with-temp-buffer
        (insert "let x = 1;")
        (set-buffer-modified-p nil)
        (rustowl-eglot-mode 1)
        (rustowl-eglot--cancel-timer)
        (rustowl-eglot--analyze-request)
        (rustowl-eglot-mode -1)
        (funcall captured-cb (make-hash-table))
        (should (null rustowl-eglot--status))
        (should (null rustowl-eglot--cursor-timer))
        (should-not (rustowl-eglot--server-analyze-pending-p fake-server)))

      ;; Case 3: buffer killed before `rustowl/analyze' replies.
      (let ((tmp-buf (generate-new-buffer " *rustowl-killed-analyze*")))
        (with-current-buffer tmp-buf
          (insert "let x = 1;")
          (set-buffer-modified-p nil)
          (rustowl-eglot-mode 1)
          (rustowl-eglot--analyze-request))
        (kill-buffer tmp-buf)
        (funcall captured-cb (make-hash-table))
        (should-not (rustowl-eglot--server-analyze-pending-p fake-server)))

      ;; Case 4: user saves and switches to another buffer before `rustowl/analyze'
      ;; replies, with no active `$/progress' (e.g. `eglot-report-progress' nil
      ;; or cancelled by another file's `didChange'): inactive buffer must not
      ;; stay stuck on `analyzing'.
      (let ((orig-win-buf (window-buffer (selected-window)))
            (buf-a (generate-new-buffer " *rustowl-switch-a*"))
            (buf-b (generate-new-buffer " *rustowl-switch-b*")))
        (unwind-protect
            (progn
              (with-current-buffer buf-a
                (insert "let x = 1;")
                (set-buffer-modified-p nil)
                (rustowl-eglot-mode 1)
                (rustowl-eglot--cancel-timer))
              (set-window-buffer (selected-window) buf-a)
              (with-current-buffer buf-a
                (rustowl-eglot--analyze-request))
              (set-window-buffer (selected-window) buf-b)
              (with-current-buffer buf-b
                (funcall captured-cb (make-hash-table)))
              (should (null (buffer-local-value 'rustowl-eglot--status buf-a)))
              (should (null (buffer-local-value 'rustowl-eglot--cursor-timer buf-a))))
          (when (buffer-live-p orig-win-buf)
            (set-window-buffer (selected-window) orig-win-buf))
          (when (buffer-live-p buf-a)
            (with-current-buffer buf-a (rustowl-eglot-mode -1))
            (kill-buffer buf-a))
          (when (buffer-live-p buf-b)
            (kill-buffer buf-b))))

      ;; Case 5: `rustowl-eglot-enable-cursor' nil with no active `$/progress'
      ;; does not leave buffer stuck on `analyzing'.
      (with-temp-buffer
        (insert "let x = 1;")
        (set-buffer-modified-p nil)
        (setq-local rustowl-eglot-enable-cursor nil)
        (rustowl-eglot-mode 1)
        (unwind-protect
            (progn
              (rustowl-eglot--analyze-request)
              (funcall captured-cb (make-hash-table))
              (should (null rustowl-eglot--status))
              (should (null rustowl-eglot--cursor-timer)))
          (rustowl-eglot-mode -1)))

      ;; Case 6: buffer reconnected to a different server before `rustowl/analyze' replies.
      (let ((cur-srv fake-server)
            (other-srv (list 'rustowl-srv-2)))
        (cl-letf (((symbol-function 'rustowl-eglot--server)
                   (lambda () cur-srv)))
          (with-temp-buffer
            (insert "let x = 1;")
            (set-buffer-modified-p nil)
            (rustowl-eglot-mode 1)
            (rustowl-eglot--cancel-timer)
            (unwind-protect
                (progn
                  (rustowl-eglot--analyze-request)
                  (setq cur-srv other-srv)
                  (funcall captured-cb (make-hash-table))
                  (should (null rustowl-eglot--status))
                  (should (null rustowl-eglot--cursor-timer))
                  (should-not (rustowl-eglot--server-analyze-pending-p fake-server)))
              (rustowl-eglot-mode -1))))))))

(ert-deftest rustowl-eglot-test-late-cursor-analyzing-on-inactive-buffer ()
  "Late `analyzing' cursor reply on inactive or reconnected buffer does not stick status."
  (let ((rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (server-1 (list 'rustowl-srv-1))
        (server-2 (list 'rustowl-srv-2))
        (eglot-report-progress nil)
        (orig-win-buf (window-buffer (selected-window)))
        (buf-a (generate-new-buffer " *rustowl-late-a*"))
        (buf-b (generate-new-buffer " *rustowl-late-b*"))
        (cur-srv nil)
        (cursor-cb nil))
    (setq cur-srv server-1)
    (unwind-protect
        (progn
          (with-current-buffer buf-a
            (insert "let x = 1;")
            (set-buffer-modified-p nil)
            (goto-char (+ (point-min) 4))
            (rustowl-eglot-mode 1)
            (rustowl-eglot--cancel-timer))
          (set-window-buffer (selected-window) buf-a)
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () cur-srv))
                    ((symbol-function 'jsonrpc-async-request)
                     (lambda (_conn _method _params &rest args)
                       (setq cursor-cb (plist-get args :success-fn)))))
            ;; Request sent while `buf-a' is active and progress is running.
            (with-current-buffer buf-a
              (eglot-handle-notification
               server-1 '$/progress
               :token "t1"
               :value '(:kind "begin" :title "RustOwl" :percentage 0))
              (rustowl-eglot--send-cursor
               '(:position (:line 0 :character 4) :document (:uri "file:///a.rs"))))

            ;; Switch to `buf-b'; progress ends and clears `buf-a' status.
            (set-window-buffer (selected-window) buf-b)
            (with-current-buffer buf-b
              (eglot-handle-notification
               server-1 '$/progress
               :token "t1"
               :value '(:kind "end"))
              (should (null (buffer-local-value 'rustowl-eglot--status buf-a)))
              ;; Late `analyzing' cursor reply for inactive `buf-a' arrives after end:
              ;; must NOT revert `buf-a' back to `analyzing' (no retry will clear it).
              (funcall cursor-cb
                       (list :is_analyzed :json-false
                             :status "analyzing"
                             :decorations [])))
            (should (null (buffer-local-value 'rustowl-eglot--status buf-a)))
            (should (null (buffer-local-value 'rustowl-eglot--cursor-timer buf-a)))

            ;; Same for multi-target reply carrying valid decorations + `analyzing'
            ;; after progress already ended: overlays still apply, status stays cleared.
            (set-window-buffer (selected-window) buf-a)
            (with-current-buffer buf-a
              (rustowl-eglot--send-cursor
               '(:position (:line 0 :character 4) :document (:uri "file:///a.rs"))))
            (set-window-buffer (selected-window) buf-b)
            (with-current-buffer buf-b
              (funcall cursor-cb
                       (list :is_analyzed t
                             :status "analyzing"
                             :decorations
                             (vector (rustowl-eglot-test--make-deco
                                      "definitely_live" nil "x lives" 0 4 0 5)))))
            (should (= (length (buffer-local-value 'rustowl-eglot--overlays buf-a)) 1))
            (should (null (buffer-local-value 'rustowl-eglot--status buf-a)))

            ;; Stale reply from a disconnected/replaced server is ignored entirely.
            (set-window-buffer (selected-window) buf-a)
            (with-current-buffer buf-a
              (rustowl-eglot-clear-overlays)
              (rustowl-eglot--send-cursor
               '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
              (setq cur-srv server-2)
              (funcall cursor-cb
                       (list :is_analyzed t
                             :status "finished"
                             :decorations
                             (vector (rustowl-eglot-test--make-deco
                                      "definitely_live" nil "stale" 0 4 0 5))))
              (should (null rustowl-eglot--overlays))
              (should (null rustowl-eglot--status)))))
      (when (buffer-live-p orig-win-buf)
        (set-window-buffer (selected-window) orig-win-buf))
      (when (buffer-live-p buf-a)
        (with-current-buffer buf-a (rustowl-eglot-mode -1))
        (kill-buffer buf-a))
      (when (buffer-live-p buf-b)
        (kill-buffer buf-b)))))

(ert-deftest rustowl-eglot-test-progress-syncs-and-clears-status-across-buffers ()
  "Sync `analyzing' on `$/progress' begin and clear across all buffers on last `end'."
  (let ((rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--pending-analyzes
         (make-hash-table :test #'eq :weakness 'key))
        (server-1 (list 'rustowl-srv-1))
        (server-2 (list 'rustowl-srv-2))
        (eglot-report-progress nil)
        (buf-a (generate-new-buffer " *rustowl-sync-a*"))
        (buf-b (generate-new-buffer " *rustowl-sync-b*"))
        (buf-c (generate-new-buffer " *rustowl-sync-c*"))
        (buf-d (generate-new-buffer " *rustowl-sync-d*"))
        (buf-e (generate-new-buffer " *rustowl-sync-e*"))
        (buf-f (generate-new-buffer " *rustowl-sync-f*"))
        (buf-err (generate-new-buffer " *rustowl-sync-err*")))
    (unwind-protect
        (let ((srv-map (list (cons buf-a server-1)
                             (cons buf-b server-1)
                             (cons buf-c server-1)
                             (cons buf-d server-1)
                             (cons buf-e server-2)
                             (cons buf-f server-1)
                             (cons buf-err server-1))))
          ;; Configure each buffer's state.
          (dolist (b (list buf-a buf-b buf-c buf-d buf-e buf-f buf-err))
            (with-current-buffer b
              (insert "let x = 1;")
              (set-buffer-modified-p nil)))
          (with-current-buffer buf-a
            (rustowl-eglot-mode 1)
            (rustowl-eglot--cancel-timer))
          (with-current-buffer buf-b
            (rustowl-eglot-mode 1)
            (rustowl-eglot--cancel-timer))
          (with-current-buffer buf-c
            (setq-local rustowl-eglot-enable-cursor nil)
            (rustowl-eglot-mode 1))
          (with-current-buffer buf-d
            (rustowl-eglot-mode 1)
            (rustowl-eglot--cancel-timer)
            (set-buffer-modified-p t))
          (with-current-buffer buf-e
            (rustowl-eglot-mode 1)
            (rustowl-eglot--cancel-timer)
            (setq rustowl-eglot--status "analyzing"))
          ;; buf-f keeps `rustowl-eglot-mode' disabled.
          (with-current-buffer buf-err
            (rustowl-eglot-mode 1)
            (rustowl-eglot--cancel-timer))

          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () (cdr (assq (current-buffer) srv-map)))))
            ;; Begin on server-1: unmodified enabled buffers on server-1 get `analyzing';
            ;; modified, disabled, and other-server buffers are untouched.
            (with-current-buffer buf-a
              (eglot-handle-notification
               server-1 '$/progress
               :token "t1"
               :value '(:kind "begin" :title "RustOwl" :percentage 0)))
            (should (equal (buffer-local-value 'rustowl-eglot--status buf-a) "analyzing"))
            (should (equal (buffer-local-value 'rustowl-eglot--status buf-b) "analyzing"))
            (should (equal (buffer-local-value 'rustowl-eglot--status buf-c) "analyzing"))
            (should (null (buffer-local-value 'rustowl-eglot--status buf-d)))
            (should (equal (buffer-local-value 'rustowl-eglot--status buf-e) "analyzing"))
            (should (null (buffer-local-value 'rustowl-eglot--status buf-f)))

            ;; Simulate `buf-err' receiving an explicit `error' status before last end:
            ;; last end must only clear `analyzing', not clobber `error'.
            (with-current-buffer buf-err
              (setq rustowl-eglot--status "error"))

            ;; Also test cross-buffer post-end cancellation: queue a post-end refresh
            ;; on `buf-a', then switch to `buf-b' before a new `begin' arrives.
            (with-current-buffer buf-a
              (eglot-handle-notification
               server-1 '$/progress
               :token "t1"
               :value '(:kind "end")))
            ;; Last token ended: `buf-a', inactive `buf-b', and cursor-disabled `buf-c'
            ;; all cleared `analyzing'; `buf-e' (other server) and `buf-err' preserved.
            (should (null (buffer-local-value 'rustowl-eglot--status buf-a)))
            (should (null (buffer-local-value 'rustowl-eglot--status buf-b)))
            (should (null (buffer-local-value 'rustowl-eglot--status buf-c)))
            (should (null (buffer-local-value 'rustowl-eglot--cursor-timer buf-c)))
            (should (equal (buffer-local-value 'rustowl-eglot--status buf-e) "analyzing"))
            (should (equal (buffer-local-value 'rustowl-eglot--status buf-err) "error"))
            (should (timerp (buffer-local-value 'rustowl-eglot--cursor-timer buf-a)))
            (should (buffer-local-value 'rustowl-eglot--progress-refresh-pending buf-a))

            ;; New `begin' arriving while in `buf-b' still cancels `buf-a''s queued refresh.
            (with-current-buffer buf-b
              (eglot-handle-notification
               server-1 '$/progress
               :token "t2"
               :value '(:kind "begin" :title "RustOwl" :percentage 0)))
            (should (null (buffer-local-value 'rustowl-eglot--cursor-timer buf-a)))
            (should-not (buffer-local-value 'rustowl-eglot--progress-refresh-pending buf-a))
            (should (equal (buffer-local-value 'rustowl-eglot--status buf-a) "analyzing"))
            (should (equal (buffer-local-value 'rustowl-eglot--status buf-b) "analyzing"))

            ;; Editing `buf-b' cancels workspace analysis -> `t2' ends -> inactive `buf-a'
            ;; also clears `analyzing', and modified `buf-b' schedules no cursor timer.
            (with-current-buffer buf-b
              (insert " ")
              (should (null rustowl-eglot--status))
              (eglot-handle-notification
               server-1 '$/progress
               :token "t2"
               :value '(:kind "end"))
              (should (null rustowl-eglot--cursor-timer)))
            (should (null (buffer-local-value 'rustowl-eglot--status buf-a)))))
      (dolist (b (list buf-a buf-b buf-c buf-d buf-e buf-f buf-err))
        (when (buffer-live-p b)
          (with-current-buffer b (rustowl-eglot-mode -1))
          (kill-buffer b))))))

(ert-deftest rustowl-eglot-test-finished-cursor-self-heals-orphaned-progress ()
  "A `finished' cursor reply clears orphaned `$/progress' tokens and sibling status."
  (let ((rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--progress-seq
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--pending-analyzes
         (make-hash-table :test #'eq :weakness 'key))
        (eglot-report-progress nil)
        (orig-win-buf (window-buffer (selected-window)))
        (server-1 (list 'rustowl-srv-1))
        (server-2 (list 'rustowl-srv-2))
        (buf-a (generate-new-buffer " *rustowl-heal-a*"))
        (buf-b (generate-new-buffer " *rustowl-heal-b*"))
        (buf-c (generate-new-buffer " *rustowl-heal-c*"))
        (buf-err (generate-new-buffer " *rustowl-heal-err*"))
        (buf-other (generate-new-buffer " *rustowl-heal-other*"))
        (cursor-cb nil))
    (unwind-protect
        (let ((srv-map (list (cons buf-a server-1)
                             (cons buf-b server-1)
                             (cons buf-c server-1)
                             (cons buf-err server-1)
                             (cons buf-other server-2))))
          (dolist (b (list buf-a buf-b buf-c buf-err buf-other))
            (with-current-buffer b
              (insert "let x = 1;")
              (set-buffer-modified-p nil)
              (goto-char (+ (point-min) 4))))
          (with-current-buffer buf-a
            (rustowl-eglot-mode 1)
            (rustowl-eglot--cancel-timer)
            (setq rustowl-eglot--status "analyzing"))
          (with-current-buffer buf-b
            (rustowl-eglot-mode 1)
            (rustowl-eglot--cancel-timer)
            (setq rustowl-eglot--status "analyzing"))
          (with-current-buffer buf-c
            (setq-local rustowl-eglot-enable-cursor nil)
            (rustowl-eglot-mode 1)
            (setq rustowl-eglot--status "analyzing"))
          (with-current-buffer buf-err
            (rustowl-eglot-mode 1)
            (rustowl-eglot--cancel-timer)
            (setq rustowl-eglot--status "error"))
          (with-current-buffer buf-other
            (rustowl-eglot-mode 1)
            (rustowl-eglot--cancel-timer)
            (setq rustowl-eglot--status "analyzing"))
          (puthash server-1 '("orphan-1" "orphan-2") rustowl-eglot--progress-tokens)
          (puthash server-2 '("other-tok") rustowl-eglot--progress-tokens)

          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () (cdr (assq (current-buffer) srv-map))))
                    ((symbol-function 'jsonrpc-async-request)
                     (lambda (_conn _method _params &rest args)
                       (setq cursor-cb (plist-get args :success-fn)))))
            ;; Multi-target reply with decorations + `"analyzing"' does NOT clear tokens.
            (with-current-buffer buf-a
              (rustowl-eglot--send-cursor
               '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
              (funcall cursor-cb
                       (list :is_analyzed t
                             :status "analyzing"
                             :decorations
                             (vector (rustowl-eglot-test--make-deco
                                      "definitely_live" nil "x lives" 0 4 0 5)))))
            (should (rustowl-eglot--server-progress-active-p server-1))
            (should (equal (buffer-local-value 'rustowl-eglot--status buf-b)
                           "analyzing"))

            ;; `"error"' reply does NOT clear tokens.
            (with-current-buffer buf-a
              (rustowl-eglot--send-cursor
               '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
              (funcall cursor-cb
                       (list :is_analyzed :json-false
                             :status "error"
                             :decorations [])))
            (should (rustowl-eglot--server-progress-active-p server-1))
            (should (equal (buffer-local-value 'rustowl-eglot--status buf-b)
                           "analyzing"))

            ;; `"finished"' reply while a new `rustowl/analyze' is pending does NOT
            ;; prematurely wipe progress tokens.
            (puthash server-1 1 rustowl-eglot--pending-analyzes)
            (with-current-buffer buf-a
              (rustowl-eglot--send-cursor
               '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
              (funcall cursor-cb
                       (list :is_analyzed t
                             :status "finished"
                             :decorations [])))
            (should (rustowl-eglot--server-progress-active-p server-1))
            (should (equal (buffer-local-value 'rustowl-eglot--status buf-b)
                           "analyzing"))
            (remhash server-1 rustowl-eglot--pending-analyzes)

            ;; `"finished"' reply with no pending analyze self-heals orphaned tokens
            ;; on `server-1' and clears `"analyzing"' across sibling buffers.
            (with-current-buffer buf-a
              (rustowl-eglot--send-cursor
               '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
              (funcall cursor-cb
                       (list :is_analyzed t
                             :status "finished"
                             :decorations
                             (vector (rustowl-eglot-test--make-deco
                                      "definitely_live" nil "x lives" 0 4 0 5)))))
            (should-not (rustowl-eglot--server-progress-active-p server-1))
            (should (= (length (buffer-local-value 'rustowl-eglot--overlays buf-a)) 1))
            (should (equal (buffer-local-value 'rustowl-eglot--status buf-a)
                           "finished"))
            (should (null (buffer-local-value 'rustowl-eglot--status buf-b)))
            (should (null (buffer-local-value 'rustowl-eglot--status buf-c)))
            ;; Explicit `"error"' on sibling and other server's state are preserved.
            (should (equal (buffer-local-value 'rustowl-eglot--status buf-err)
                           "error"))
            (should (rustowl-eglot--server-progress-active-p server-2))
            (should (equal (buffer-local-value 'rustowl-eglot--status buf-other)
                           "analyzing"))

            ;; Request sent while NO progress was active must NOT wipe a brand-new
            ;; `$/progress' token started before the old cursor reply arrives.
            (with-current-buffer buf-a
              (rustowl-eglot--send-cursor
               '(:position (:line 0 :character 4) :document (:uri "file:///a.rs"))))
            (with-current-buffer buf-b
              (eglot-handle-notification
               server-1 '$/progress
               :token "tok-fresh"
               :value '(:kind "begin" :title "RustOwl" :percentage 0))
              (funcall cursor-cb
                       (list :is_analyzed t
                             :status "finished"
                             :decorations [])))
            (should (rustowl-eglot--server-progress-active-p server-1))
            (should (equal (buffer-local-value 'rustowl-eglot--status buf-b)
                           "analyzing"))

            ;; `"finished"' reply whose request was sent during `"tok-fresh"' BEFORE
            ;; a newer `$/progress' `begin' (`"tok-newer"') arrived must NOT wipe out
            ;; the live tokens either.
            (with-current-buffer buf-a
              (rustowl-eglot--send-cursor
               '(:position (:line 0 :character 4) :document (:uri "file:///a.rs"))))
            (with-current-buffer buf-b
              (eglot-handle-notification
               server-1 '$/progress
               :token "tok-newer"
               :value '(:kind "begin" :title "RustOwl" :percentage 0))
              (funcall cursor-cb
                       (list :is_analyzed t
                             :status "finished"
                             :decorations [])))
            (should (rustowl-eglot--server-progress-active-p server-1))
            (should (member "tok-newer"
                            (gethash server-1 rustowl-eglot--progress-tokens)))
            (should (equal (buffer-local-value 'rustowl-eglot--status buf-b)
                           "analyzing"))

            ;; Inactive `buf-a' self-healing an orphaned/early-finished token also
            ;; triggers a refresh on active sibling `buf-b'.
            (set-window-buffer (selected-window) buf-a)
            (with-current-buffer buf-a
              (rustowl-eglot--send-cursor
               '(:position (:line 0 :character 4) :document (:uri "file:///a.rs"))))
            (set-window-buffer (selected-window) buf-b)
            (with-current-buffer buf-b
              (rustowl-eglot--cancel-timer)
              (funcall cursor-cb
                       (list :is_analyzed t
                             :status "finished"
                             :decorations []))
              (should-not (rustowl-eglot--server-progress-active-p server-1))
              (should (null rustowl-eglot--status))
              (should (timerp rustowl-eglot--cursor-timer))
              (should rustowl-eglot--progress-refresh-pending))))
      (when (buffer-live-p orig-win-buf)
        (set-window-buffer (selected-window) orig-win-buf))
      (dolist (b (list buf-a buf-b buf-c buf-err buf-other))
        (when (buffer-live-p b)
          (with-current-buffer b (rustowl-eglot-mode -1))
          (kill-buffer b))))))

(ert-deftest rustowl-eglot-test-analyze-error-timeout-inactive-clears-analyzing ()
  "Error or timeout on inactive buffer clears stale `analyzing' status."
  (let ((rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--pending-analyzes
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--unsupported-analyze-servers
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-srv))
        (orig-win-buf (window-buffer (selected-window)))
        (buf-a (generate-new-buffer " *rustowl-err-inact-a*"))
        (buf-b (generate-new-buffer " *rustowl-err-inact-b*"))
        (callbacks nil))
    (unwind-protect
        (progn
          (with-current-buffer buf-a
            (insert "let x = 1;")
            (set-buffer-modified-p nil)
            (rustowl-eglot-mode 1)
            (rustowl-eglot--cancel-timer))
          (set-window-buffer (selected-window) buf-a)
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () fake-server))
                    ((symbol-function 'jsonrpc-async-request)
                     (lambda (_conn _method _params &rest args)
                       (setq callbacks
                             (list :error (plist-get args :error-fn)
                                   :timeout (plist-get args :timeout-fn))))))
            ;; Inactive buffer with stale `"analyzing"' clears on `:error-fn'.
            (with-current-buffer buf-a
              (setq rustowl-eglot--status "analyzing")
              (rustowl-eglot--analyze-request))
            (set-window-buffer (selected-window) buf-b)
            (with-current-buffer buf-b
              (funcall (plist-get callbacks :error)
                       '(:code -32603 :message "internal error")))
            (should (null (buffer-local-value 'rustowl-eglot--status buf-a)))
            (should (null (buffer-local-value 'rustowl-eglot--cursor-timer buf-a)))

            ;; Same for `:timeout-fn'.
            (set-window-buffer (selected-window) buf-a)
            (with-current-buffer buf-a
              (setq rustowl-eglot--status "analyzing")
              (rustowl-eglot--analyze-request))
            (set-window-buffer (selected-window) buf-b)
            (with-current-buffer buf-b
              (funcall (plist-get callbacks :timeout)))
            (should (null (buffer-local-value 'rustowl-eglot--status buf-a)))
            (should (null (buffer-local-value 'rustowl-eglot--cursor-timer buf-a)))))
      (when (buffer-live-p orig-win-buf)
        (set-window-buffer (selected-window) orig-win-buf))
      (when (buffer-live-p buf-a)
        (with-current-buffer buf-a (rustowl-eglot-mode -1))
        (kill-buffer buf-a))
      (when (buffer-live-p buf-b)
        (kill-buffer buf-b)))))

(ert-deftest rustowl-eglot-test-save-then-switch-to-sibling-refreshes-active ()
  "Switching to a sibling buffer while `rustowl/analyze' is pending refreshes it on completion."
  (let ((rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--pending-analyzes
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--unsupported-analyze-servers
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-srv))
        (orig-win-buf (window-buffer (selected-window)))
        (buf-a (generate-new-buffer " *rustowl-sib-a*"))
        (buf-b (generate-new-buffer " *rustowl-sib-b*"))
        (callbacks nil))
    (unwind-protect
        (progn
          (dolist (b (list buf-a buf-b))
            (with-current-buffer b
              (insert "let x = 1;")
              (set-buffer-modified-p nil)
              (rustowl-eglot-mode 1)
              (rustowl-eglot--cancel-timer)))
          (set-window-buffer (selected-window) buf-a)
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () fake-server))
                    ((symbol-function 'jsonrpc-async-request)
                     (lambda (_conn _method _params &rest args)
                       (setq callbacks
                             (list :success (plist-get args :success-fn)
                                   :error (plist-get args :error-fn)
                                   :timeout (plist-get args :timeout-fn))))))
            ;; Save in `buf-a' dispatches `rustowl/analyze' without arming a timer.
            (with-current-buffer buf-a
              (rustowl-eglot--after-save)
              (should (null rustowl-eglot--cursor-timer)))
            ;; Switch to sibling `buf-b' on the same server before analyze replies:
            ;; `post-command-hook' sees pending analyze and does not arm a doomed timer.
            (set-window-buffer (selected-window) buf-b)
            (with-current-buffer buf-b
              (let ((this-command 'other-window))
                (rustowl-eglot--post-command))
              (should (null rustowl-eglot--cursor-timer))
              ;; When `rustowl/analyze' completes without `$/progress', active `buf-b'
              ;; gets the wall-clock fallback refresh and inactive `buf-a' does not stick.
              (funcall (plist-get callbacks :success) (make-hash-table))
              (should (timerp rustowl-eglot--cursor-timer))
              (should (memq rustowl-eglot--cursor-timer timer-list))
              (rustowl-eglot--cancel-timer))
            (should (null (buffer-local-value 'rustowl-eglot--status buf-a)))
            (should (null (buffer-local-value 'rustowl-eglot--cursor-timer buf-a)))

            ;; Even if `:success-fn' fires while `(current-buffer)' is `buf-a'
            ;; (selected window shows `buf-b'), `buf-b' gets the timer and `buf-a'
            ;; does not stick on `"analyzing"' (and clears any stale `"analyzing"').
            (with-current-buffer buf-a
              (rustowl-eglot--after-save)
              (setq rustowl-eglot--status "analyzing")
              (funcall (plist-get callbacks :success) (make-hash-table))
              (should (null rustowl-eglot--status))
              (should (null rustowl-eglot--cursor-timer)))
            (should (timerp (buffer-local-value 'rustowl-eglot--cursor-timer buf-b)))))
      (when (buffer-live-p orig-win-buf)
        (set-window-buffer (selected-window) orig-win-buf))
      (dolist (b (list buf-a buf-b))
        (when (buffer-live-p b)
          (with-current-buffer b (rustowl-eglot-mode -1))
          (kill-buffer b))))))

(ert-deftest rustowl-eglot-test-cursor-error-timeout-clears-analyzing ()
  "Cursor RPC error/timeout or cursor-disabled timer clears stale `analyzing'."
  (let ((rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--progress-seq
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--pending-analyzes
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--unsupported-cursor-servers
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-srv))
        (callbacks nil))
    (with-temp-buffer
      (insert "let x = 1;")
      (set-buffer-modified-p nil)
      (rustowl-eglot-mode 1)
      (rustowl-eglot--cancel-timer)
      (unwind-protect
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () fake-server))
                    ((symbol-function 'jsonrpc-async-request)
                     (lambda (_conn _method _params &rest args)
                       (setq callbacks
                             (list :error (plist-get args :error-fn)
                                   :timeout (plist-get args :timeout-fn))))))
            ;; Timeout on current cursor request clears stale `"analyzing"'.
            (setq rustowl-eglot--status "analyzing")
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 0) :document (:uri "file:///a.rs")))
            (funcall (plist-get callbacks :timeout))
            (should (null rustowl-eglot--status))

            ;; Non-`-32601' RPC error also clears stale `"analyzing"'.
            (setq rustowl-eglot--status "analyzing")
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 0) :document (:uri "file:///a.rs")))
            (funcall (plist-get callbacks :error)
                     '(:code -32603 :message "internal error"))
            (should (null rustowl-eglot--status))

            ;; Stale timeout from a superseded `req-id' does NOT clear `"analyzing"'.
            (setq rustowl-eglot--status "analyzing")
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 0) :document (:uri "file:///a.rs")))
            (let ((old-timeout (plist-get callbacks :timeout)))
              (rustowl-eglot--send-cursor
               '(:position (:line 0 :character 0) :document (:uri "file:///a.rs")))
              (funcall old-timeout)
              (should (equal rustowl-eglot--status "analyzing")))

            ;; Timer firing on an active buffer after `rustowl-eglot-enable-cursor'
            ;; was toggled to nil clears stale `"analyzing"' when no analyze is pending.
            (let ((rustowl-eglot-enable-cursor nil))
              (rustowl-eglot--cursor-call-in (current-buffer))
              (should (null rustowl-eglot--status))))
        (rustowl-eglot-mode -1)))))

(ert-deftest rustowl-eglot-test-send-cursor-passes-deferred ()
  "Verify `rustowl/cursor' passes `:deferred :rustowl/cursor' to `jsonrpc-async-request'."
  (let ((rustowl-eglot--unsupported-cursor-servers
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-srv))
        (sent-method nil)
        (sent-deferred nil))
    (with-temp-buffer
      (insert "let x = 1;")
      (set-buffer-modified-p nil)
      (cl-letf (((symbol-function 'rustowl-eglot--server)
                 (lambda () fake-server))
                ((symbol-function 'jsonrpc-async-request)
                 (lambda (_conn method _params &rest args)
                   (setq sent-method method
                         sent-deferred (plist-get args :deferred)))))
        (rustowl-eglot--send-cursor
         '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
        (should (eq sent-method :rustowl/cursor))
        (should (eq sent-deferred :rustowl/cursor))))))

(ert-deftest rustowl-eglot-test-after-change-unconditional-req-id-and-dirty ()
  "`rustowl-eglot--after-change' always bumps `request-id' and marks the server dirty."
  (let ((rustowl-eglot--dirty-servers
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--pending-analyzes
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--unsupported-analyze-servers
         (make-hash-table :test #'eq :weakness 'key))
        (server-1 (list 'rustowl-srv-1))
        (server-2 (list 'rustowl-srv-2))
        (cursor-cb nil))
    (with-temp-buffer
      (insert "let x = 1;")
      (set-buffer-modified-p nil)
      (goto-char (+ (point-min) 4))
      (rustowl-eglot-mode 1)
      (rustowl-eglot--cancel-timer)
      (unwind-protect
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () server-1))
                    ((symbol-function 'jsonrpc-async-request)
                     (lambda (_conn method _params &rest args)
                       (when (eq method :rustowl/cursor)
                         (setq cursor-cb (plist-get args :success-fn))))))
            ;; Even with no overlays and no active timer, an edit bumps request-id
            ;; and marks `server-1' dirty.
            (should (null rustowl-eglot--overlays))
            (should (null rustowl-eglot--cursor-timer))
            (should-not (gethash server-1 rustowl-eglot--dirty-servers))
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
            (let ((req-before rustowl-eglot--request-id)
                  (tick-before (buffer-chars-modified-tick)))
              ;; Text-property edit does NOT change `buffer-chars-modified-tick',
              ;; yet must still bump `request-id' and mark `server-1' dirty to
              ;; stay synced with Eglot's `eglot--after-change'.
              (put-text-property 1 4 'rustowl-test-prop t)
              (should (eql (buffer-chars-modified-tick) tick-before))
              (should (> rustowl-eglot--request-id req-before))
              (should (gethash server-1 rustowl-eglot--dirty-servers))
              ;; Even if buffer is marked unmodified with same point and tick,
              ;; the pre-edit cursor reply is discarded via the bumped request-id.
              (set-buffer-modified-p nil)
              (funcall cursor-cb
                       (list :is_analyzed t
                             :status "finished"
                             :decorations
                             (vector (rustowl-eglot-test--make-deco
                                      "definitely_live" nil "stale" 0 4 0 5))))
              (should (null rustowl-eglot--overlays)))

            ;; `rustowl/analyze' dispatch clears only `server-1' dirty flag.
            (puthash server-2 t rustowl-eglot--dirty-servers)
            (rustowl-eglot--analyze-request)
            (should-not (gethash server-1 rustowl-eglot--dirty-servers))
            (should (gethash server-2 rustowl-eglot--dirty-servers))

            ;; Synchronous error during `rustowl/analyze' dispatch preserves dirty flag.
            (puthash server-1 t rustowl-eglot--dirty-servers)
            (cl-letf (((symbol-function 'jsonrpc-async-request)
                       (lambda (&rest _args) (error "broken pipe"))))
              (should-error (rustowl-eglot--analyze-request)))
            (should (gethash server-1 rustowl-eglot--dirty-servers)))
        (rustowl-eglot-mode -1)))))

(ert-deftest rustowl-eglot-test-insert-undo-recovery ()
  "Insert + Undo back to saved state triggers one-shot recovery `rustowl/analyze'."
  (let ((rustowl-eglot--dirty-servers
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--pending-analyzes
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--unsupported-analyze-servers
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-srv))
        (cursor-cb nil)
        (analyze-calls 0)
        (analyze-cb nil))
    (with-temp-buffer
      (insert "let x = 1;\n")
      (set-buffer-modified-p nil)
      (setq buffer-undo-list nil)
      (goto-char (+ (point-min) 4))
      (rustowl-eglot-mode 1)
      (rustowl-eglot--cancel-timer)
      (unwind-protect
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () fake-server))
                    ((symbol-function 'jsonrpc-async-request)
                     (lambda (_conn method _params &rest args)
                       (pcase method
                         (:rustowl/cursor
                          (setq cursor-cb (plist-get args :success-fn)))
                         (:rustowl/analyze
                          (cl-incf analyze-calls)
                          (setq analyze-cb (plist-get args :success-fn)))))))
            ;; Edit and undo back to unmodified state.
            (undo-boundary)
            (save-excursion
              (goto-char (point-max))
              (insert " "))
            (should (buffer-modified-p))
            (should (gethash fake-server rustowl-eglot--dirty-servers))
            (undo-boundary)
            (undo)
            (should-not (buffer-modified-p))
            (should (gethash fake-server rustowl-eglot--dirty-servers))

            ;; A `"finished"' cursor reply (e.g., before delayed didChange) does
            ;; NOT clear the dirty flag.
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
            (funcall cursor-cb
                     (list :is_analyzed t
                           :status "finished"
                           :decorations
                           (vector (rustowl-eglot-test--make-deco
                                    "definitely_live" nil "x lives" 0 4 0 5))))
            (should (gethash fake-server rustowl-eglot--dirty-servers))
            (should (= analyze-calls 0))

            ;; Now `rustowl/cursor' receives `status: "error"' (cache wiped by
            ;; didChange): recovery dispatches `rustowl/analyze', clears dirty
            ;; flag and stale overlays/timer, and does NOT flash `"error"'.
            (rustowl-eglot--reset-cursor-timer)
            (should (timerp rustowl-eglot--cursor-timer))
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
            (funcall cursor-cb
                     (list :is_analyzed :json-false
                           :status "error"
                           :decorations []))
            (should (= analyze-calls 1))
            (should-not (gethash fake-server rustowl-eglot--dirty-servers))
            (should (null rustowl-eglot--overlays))
            (should (null rustowl-eglot--cursor-timer))
            (should-not (equal rustowl-eglot--status "error"))
            (should-not (equal (rustowl-eglot--lighter) " RustOwl[!]"))
            (should (functionp analyze-cb))
            (funcall analyze-cb (make-hash-table))
            (rustowl-eglot--cancel-timer)

            ;; When `rustowl-eglot-analyze-on-save' is nil, recovery is disabled:
            ;; `"error"' is applied normally and dirty flag stays set.
            (puthash fake-server t rustowl-eglot--dirty-servers)
            (let ((rustowl-eglot-analyze-on-save nil))
              (rustowl-eglot--send-cursor
               '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
              (funcall cursor-cb
                       (list :is_analyzed :json-false
                             :status "error"
                             :decorations [])))
            (should (= analyze-calls 1))
            (should (equal rustowl-eglot--status "error"))
            (should (gethash fake-server rustowl-eglot--dirty-servers))

            ;; When server is unsupported for `rustowl/analyze', dirty flag is
            ;; cleared one-shot and `"error"' is applied cleanly.
            (setq rustowl-eglot--status nil)
            (puthash fake-server t rustowl-eglot--unsupported-analyze-servers)
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
            (funcall cursor-cb
                     (list :is_analyzed :json-false
                           :status "error"
                           :decorations []))
            (should (= analyze-calls 1))
            (should-not (gethash fake-server rustowl-eglot--dirty-servers))
            (should (equal rustowl-eglot--status "error"))
            (remhash fake-server rustowl-eglot--unsupported-analyze-servers)

            ;; Without dirty flag, `"error"' never triggers recovery.
            (setq rustowl-eglot--status nil)
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
            (funcall cursor-cb
                     (list :is_analyzed :json-false
                           :status "error"
                           :decorations []))
            (should (= analyze-calls 1))
            (should (equal rustowl-eglot--status "error")))
        (rustowl-eglot-mode -1)))))

(ert-deftest rustowl-eglot-test-sibling-recovery-and-modified-guard ()
  "Block recovery while a sibling buffer is modified; recover once all are clean."
  (let ((rustowl-eglot--dirty-servers
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--pending-analyzes
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--unsupported-analyze-servers
         (make-hash-table :test #'eq :weakness 'key))
        (server-1 (list 'rustowl-srv-1))
        (server-2 (list 'rustowl-srv-2))
        (buf-a (generate-new-buffer " *rustowl-undo-a*"))
        (buf-b (generate-new-buffer " *rustowl-undo-b*"))
        (buf-disabled (generate-new-buffer " *rustowl-undo-disabled*"))
        (buf-other (generate-new-buffer " *rustowl-undo-other*"))
        (cursor-cb nil)
        (analyze-calls 0))
    (unwind-protect
        (let ((srv-map (list (cons buf-a server-1)
                             (cons buf-b server-1)
                             (cons buf-disabled server-1)
                             (cons buf-other server-2))))
          (dolist (b (list buf-a buf-b buf-disabled buf-other))
            (with-current-buffer b
              (insert "let x = 1;\n")
              (set-buffer-modified-p nil)
              (setq buffer-undo-list nil)
              (goto-char (+ (point-min) 4))))
          (dolist (b (list buf-a buf-b buf-other))
            (with-current-buffer b
              (rustowl-eglot-mode 1)
              (rustowl-eglot--cancel-timer)))
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () (cdr (assq (current-buffer) srv-map))))
                    ((symbol-function 'jsonrpc-async-request)
                     (lambda (_conn method _params &rest args)
                       (pcase method
                         (:rustowl/cursor
                          (setq cursor-cb (plist-get args :success-fn)))
                         (:rustowl/analyze
                          (cl-incf analyze-calls))))))
            ;; Edit `buf-a' without undoing or saving: `server-1' is dirty and
            ;; `buf-a' is modified.
            (with-current-buffer buf-a
              (undo-boundary)
              (save-excursion
                (goto-char (point-max))
                (insert " "))
              (should (buffer-modified-p)))
            (should (gethash server-1 rustowl-eglot--dirty-servers))

            ;; Clean sibling `buf-b' gets `"error"' while `buf-a' is still
            ;; modified: must NOT recover, and `server-1' must stay dirty.
            (with-current-buffer buf-b
              (rustowl-eglot--send-cursor
               '(:position (:line 0 :character 4) :document (:uri "file:///b.rs")))
              (funcall cursor-cb
                       (list :is_analyzed :json-false
                             :status "error"
                             :decorations []))
              (should (= analyze-calls 0))
              (should (equal rustowl-eglot--status "error"))
              (should (gethash server-1 rustowl-eglot--dirty-servers)))

            ;; Undo `buf-a' back to saved state.  Modified buffers on another
            ;; server (`buf-other') or with `rustowl-eglot-mode' disabled
            ;; (`buf-disabled') must NOT block recovery on `server-1'.
            (with-current-buffer buf-a
              (undo-boundary)
              (undo)
              (should-not (buffer-modified-p)))
            (with-current-buffer buf-other
              (insert " ")
              (should (buffer-modified-p)))
            (with-current-buffer buf-disabled
              (insert " ")
              (should (buffer-modified-p)))

            ;; Sibling `buf-b' now recovers on `"error"' and clears stale error status.
            (with-current-buffer buf-b
              (rustowl-eglot--send-cursor
               '(:position (:line 0 :character 4) :document (:uri "file:///b.rs")))
              (funcall cursor-cb
                       (list :is_analyzed :json-false
                             :status "error"
                             :decorations []))
              (should (= analyze-calls 1))
              (should-not (gethash server-1 rustowl-eglot--dirty-servers))
              (should (null rustowl-eglot--status)))))
      (dolist (b (list buf-a buf-b buf-disabled buf-other))
        (when (buffer-live-p b)
          (with-current-buffer b (rustowl-eglot-mode -1))
          (kill-buffer b))))))

(ert-deftest rustowl-eglot-test-no-retry-loop-on-compile-error ()
  "Genuine compile errors do not loop recovery `rustowl/analyze' requests."
  (let ((rustowl-eglot--dirty-servers
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--pending-analyzes
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--unsupported-analyze-servers
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-srv))
        (cursor-cb nil)
        (analyze-cb nil)
        (analyze-calls 0))
    (with-temp-buffer
      (insert "fn main() { let x: i32 = \"bad\"; }\n")
      (set-buffer-modified-p nil)
      (setq buffer-undo-list nil)
      (goto-char (+ (point-min) 16))
      (rustowl-eglot-mode 1)
      (rustowl-eglot--cancel-timer)
      (unwind-protect
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () fake-server))
                    ((symbol-function 'jsonrpc-async-request)
                     (lambda (_conn method _params &rest args)
                       (pcase method
                         (:rustowl/cursor
                          (setq cursor-cb (plist-get args :success-fn)))
                         (:rustowl/analyze
                          (cl-incf analyze-calls)
                          (setq analyze-cb (plist-get args :success-fn)))))))
            ;; Case 1: Edit + Save with genuine compile error clears dirty on save,
            ;; so subsequent `"error"' reply dispatches no extra analyze.
            (undo-boundary)
            (save-excursion
              (goto-char (point-max))
              (insert " "))
            (should (gethash fake-server rustowl-eglot--dirty-servers))
            (set-buffer-modified-p nil)
            (rustowl-eglot--after-save)
            (should (= analyze-calls 1))
            (should-not (gethash fake-server rustowl-eglot--dirty-servers))
            (funcall analyze-cb (make-hash-table))
            (rustowl-eglot--cancel-timer)
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 16) :document (:uri "file:///a.rs")))
            (funcall cursor-cb
                     (list :is_analyzed :json-false
                           :status "error"
                           :decorations []))
            (should (= analyze-calls 1))
            (should (equal rustowl-eglot--status "error"))

            ;; Case 2: Insert + Undo on an already-broken file triggers at most
            ;; ONE recovery analyze, then settles on `"error"' without looping.
            (undo-boundary)
            (save-excursion
              (goto-char (point-max))
              (insert " "))
            (undo-boundary)
            (undo)
            (should-not (buffer-modified-p))
            (should (gethash fake-server rustowl-eglot--dirty-servers))

            ;; First `"error"' triggers one-shot recovery.
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 16) :document (:uri "file:///a.rs")))
            (funcall cursor-cb
                     (list :is_analyzed :json-false
                           :status "error"
                           :decorations []))
            (should (= analyze-calls 2))
            (should-not (gethash fake-server rustowl-eglot--dirty-servers))
            (should-not (equal rustowl-eglot--status "error"))
            (funcall analyze-cb (make-hash-table))
            (rustowl-eglot--cancel-timer)

            ;; Second and third `"error"' replies after recovery finishes do NOT
            ;; trigger another analyze.
            (dotimes (_ 2)
              (rustowl-eglot--send-cursor
               '(:position (:line 0 :character 16) :document (:uri "file:///a.rs")))
              (funcall cursor-cb
                       (list :is_analyzed :json-false
                             :status "error"
                             :decorations []))
              (should (= analyze-calls 2))
              (should (equal rustowl-eglot--status "error"))
              (should (null rustowl-eglot--cursor-timer))))
        (rustowl-eglot-mode -1)))))

(ert-deftest rustowl-eglot-test-recovery-v03-analyze-method-not-found ()
  "First-time recovery hitting v0.3.x `-32601' caches unsupported and settles cleanly."
  (let ((rustowl-eglot--dirty-servers
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--progress-tokens
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--pending-analyzes
         (make-hash-table :test #'eq :weakness 'key))
        (rustowl-eglot--unsupported-analyze-servers
         (make-hash-table :test #'eq :weakness 'key))
        (fake-server (list 'rustowl-v03-srv))
        (cursor-cb nil)
        (analyze-err-cb nil)
        (analyze-calls 0))
    (with-temp-buffer
      (insert "let x = 1;\n")
      (set-buffer-modified-p nil)
      (setq buffer-undo-list nil)
      (goto-char (+ (point-min) 4))
      (rustowl-eglot-mode 1)
      (rustowl-eglot--cancel-timer)
      (unwind-protect
          (cl-letf (((symbol-function 'rustowl-eglot--server)
                     (lambda () fake-server))
                    ((symbol-function 'rustowl-eglot--buffer-active-p)
                     (lambda (b) (eq b (current-buffer))))
                    ((symbol-function 'rustowl-eglot--active-server-buffer)
                     (lambda (_srv) (current-buffer)))
                    ((symbol-function 'jsonrpc-async-request)
                     (lambda (_conn method _params &rest args)
                       (pcase method
                         (:rustowl/cursor
                          (setq cursor-cb (plist-get args :success-fn)))
                         (:rustowl/analyze
                          (cl-incf analyze-calls)
                          (setq analyze-err-cb (plist-get args :error-fn)))))))
            ;; Insert + Undo on an uncached v0.3.x server.
            (undo-boundary)
            (save-excursion
              (goto-char (point-max))
              (insert " "))
            (undo-boundary)
            (undo)
            (should-not (buffer-modified-p))
            (should (gethash fake-server rustowl-eglot--dirty-servers))

            ;; First `"error"' dispatches recovery `rustowl/analyze' and avoids
            ;; flashing `"error"' while in flight.
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
            (funcall cursor-cb
                     (list :is_analyzed :json-false
                           :status "error"
                           :decorations []))
            (should (= analyze-calls 1))
            (should-not (gethash fake-server rustowl-eglot--dirty-servers))
            (should (null rustowl-eglot--status))
            (should (functionp analyze-err-cb))

            ;; Server replies asynchronously with -32601 MethodNotFound:
            ;; caches unsupported, clears pending-analyzes, and schedules a
            ;; follow-up cursor refresh.
            (funcall analyze-err-cb
                     '(:code -32601 :message "Method not found"))
            (should (gethash fake-server rustowl-eglot--unsupported-analyze-servers))
            (should-not (rustowl-eglot--server-analyze-pending-p fake-server))
            (should (timerp rustowl-eglot--cursor-timer))
            (rustowl-eglot--cancel-timer)

            ;; Follow-up cursor `"error"' applies cleanly without looping.
            (rustowl-eglot--send-cursor
             '(:position (:line 0 :character 4) :document (:uri "file:///a.rs")))
            (funcall cursor-cb
                     (list :is_analyzed :json-false
                           :status "error"
                           :decorations []))
            (should (= analyze-calls 1))
            (should (equal rustowl-eglot--status "error")))
        (rustowl-eglot-mode -1)))))

(ert-deftest rustowl-eglot-test-did-change-send-marks-server-dirty ()
  "Outgoing `textDocument/didChange' re-marks a RustOwl Eglot server dirty."
  (let* ((rustowl-eglot--dirty-servers
          (make-hash-table :test #'eq :weakness 'key))
         (proc-rust (make-pipe-process :name "rustowl-test-rust"
                                       :buffer nil :noquery t))
         (proc-other (make-pipe-process :name "rustowl-test-other"
                                        :buffer nil :noquery t))
         (srv-rust (make-instance 'eglot-lsp-server
                                  :name "rust" :process proc-rust))
         (srv-other (make-instance 'eglot-lsp-server
                                   :name "other" :process proc-other)))
    (unwind-protect
        (with-temp-buffer
          (insert "let x = 1;\n")
          (set-buffer-modified-p nil)
          (rustowl-eglot-mode 1)
          (rustowl-eglot--cancel-timer)
          (unwind-protect
              (cl-letf (((symbol-function 'rustowl-eglot--server)
                         (lambda () srv-rust))
                        ((symbol-function 'process-send-string)
                         (lambda (&rest _)))
                        ((symbol-function 'jsonrpc--event)
                         (lambda (&rest _))))
                ;; Non-didChange messages do NOT mark `srv-rust' dirty.
                (jsonrpc-connection-send srv-rust :id 1 :result nil)
                (jsonrpc-connection-send srv-rust :id 2 :method :rustowl/analyze
                                         :params (make-hash-table))
                (jsonrpc-notify srv-rust :textDocument/didSave
                                '(:textDocument (:uri "file:///a.rs")))
                (should-not (gethash srv-rust rustowl-eglot--dirty-servers))

                ;; `didChange' on an Eglot server with no `rustowl-eglot-mode'
                ;; buffers does NOT pollute `rustowl-eglot--dirty-servers'.
                (jsonrpc-notify srv-other :textDocument/didChange
                                '(:textDocument (:uri "file:///x.py" :version 1)
                                  :contentChanges []))
                (should-not (gethash srv-other rustowl-eglot--dirty-servers))

                ;; Keyword `:textDocument/didChange' marks `srv-rust' dirty.
                (jsonrpc-notify srv-rust :textDocument/didChange
                                '(:textDocument (:uri "file:///a.rs" :version 1)
                                  :contentChanges []))
                (should (gethash srv-rust rustowl-eglot--dirty-servers))

                ;; String `"textDocument/didChange"' also marks `srv-rust' dirty.
                (remhash srv-rust rustowl-eglot--dirty-servers)
                (jsonrpc-notify srv-rust "textDocument/didChange"
                                '(:textDocument (:uri "file:///a.rs" :version 2)
                                  :contentChanges []))
                (should (gethash srv-rust rustowl-eglot--dirty-servers)))
            (rustowl-eglot-mode -1)))
      (when (process-live-p proc-rust) (delete-process proc-rust))
      (when (process-live-p proc-other) (delete-process proc-other)))))

(ert-deftest rustowl-eglot-test-eldoc-function ()
  "Verify `rustowl-eglot-eldoc-function' reports overlay hover text at point."
  (with-temp-buffer
    (insert "let x = 1;")
    (goto-char 2)
    (let ((rustowl-eglot-mode t)
          (reported nil))
      (rustowl-eglot--make-overlay 1 6 'rustowl-eglot-lifetime-face
                                   "variable `x' definitely lives here")
      (rustowl-eglot-eldoc-function
       (lambda (doc &rest _props) (setq reported doc)))
      (should (equal reported "variable `x' definitely lives here")))))

(ert-deftest rustowl-eglot-test-overlay-priority ()
  "Verify RustOwl overlays outrank narrower default-priority overlays."
  (with-temp-buffer
    (insert "let x = String::new();\nlet r = &x;\n")
    (let ((eglot-ov (make-overlay 5 6))
          (owl-ov (rustowl-eglot--make-overlay
                   1 22 'rustowl-eglot-lifetime-face "x lives")))
      (overlay-put eglot-ov 'face 'eglot-highlight-symbol-face)
      (should (eql (overlay-get owl-ov 'priority) 1))
      (should (eq (car (overlays-at 5 t)) owl-ov)))
    (rustowl-eglot-clear-overlays)
    (let* ((rustowl-eglot-overlay-priority nil)
           (owl-ov (rustowl-eglot--make-overlay
                    1 22 'rustowl-eglot-lifetime-face)))
      (should (null (overlay-get owl-ov 'priority))))))

(ert-deftest rustowl-eglot-test-rass-command-and-setup ()
  "Verify `rustowl-eglot-rass-command' and idempotent `rustowl-eglot-setup'."
  (let ((rustowl-eglot-rass-program "rass")
        (rustowl-eglot-rass-preset "/tmp/rustowl.py")
        (rustowl-eglot-rass-options '("--quiet-server"))
        (rustowl-eglot-extra-servers '(("typos-lsp")))
        (eglot-server-programs (copy-sequence eglot-server-programs))
        (eglot-managed-mode-hook nil))
    (should (equal (rustowl-eglot-rass-command)
                   '("rass" "--quiet-server" "/tmp/rustowl.py" "--" "typos-lsp")))
    (rustowl-eglot-setup)
    (rustowl-eglot-setup)
    (let ((expected-modes (rustowl-eglot--eglot-mode-spec)))
      (should (= (cl-count-if
                  (lambda (e) (equal (car e) expected-modes))
                  eglot-server-programs)
                 1))
      (should (equal (cdr (assoc expected-modes eglot-server-programs))
                     '("rass" "--quiet-server" "/tmp/rustowl.py" "--" "typos-lsp"))))
    (should (memq #'rustowl-eglot--maybe-enable eglot-managed-mode-hook))))

(ert-deftest rustowl-eglot-test-bundled-preset-exists ()
  (let ((preset (rustowl-eglot-bundled-preset-file)))
    (should (stringp preset))
    (should (file-exists-p preset))
    (should (string-suffix-p "rassumfrassum/rustowl.py" preset))))

(ert-deftest rustowl-eglot-test-install-rass-preset ()
  (let ((tmpdir (make-temp-file "rustowl-preset-install-" t)))
    (unwind-protect
        (progn
          ;; Copy mode
          (let ((dest (rustowl-eglot-install-rass-preset tmpdir nil)))
            (should (file-exists-p dest))
            (should-not (file-symlink-p dest)))
          ;; Symlink mode
          (let ((dest (rustowl-eglot-install-rass-preset tmpdir t)))
            (should (file-symlink-p dest))
            (should (equal (file-truename dest)
                           (file-truename (rustowl-eglot-bundled-preset-file))))))
      (delete-directory tmpdir t))))

(provide 'rustowl-eglot-test)
;;; rustowl-eglot-test.el ends here
