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
  "Saving clears stale overlays and re-arms the cursor timer at same point."
  (with-temp-buffer
    (insert "let x = 1;")
    (set-buffer-modified-p nil)
    (goto-char (+ (point-min) 4))
    (rustowl-eglot-mode 1)
    (unwind-protect
        (let ((analyze-calls 0))
          ;; Simulate stale overlays already rendered with no pending timer.
          (rustowl-eglot--cancel-timer)
          (rustowl-eglot--make-overlay 1 5 'rustowl-eglot-lifetime-face "stale")
          (should (= (length rustowl-eglot--overlays) 1))
          (should (null rustowl-eglot--cursor-timer))
          (cl-letf (((symbol-function 'rustowl-eglot--analyze-request)
                     (lambda (&optional _interactive-p)
                       (cl-incf analyze-calls))))
            (rustowl-eglot--after-save)
            (should (= analyze-calls 1))
            (should (null rustowl-eglot--overlays))
            (should (timerp rustowl-eglot--cursor-timer))
            ;; Even with analyze-on-save disabled, saving still re-arms cursor refresh.
            (rustowl-eglot--cancel-timer)
            (let ((rustowl-eglot-analyze-on-save nil))
              (rustowl-eglot--after-save))
            (should (= analyze-calls 1))
            (should (timerp rustowl-eglot--cursor-timer))))
      (rustowl-eglot-mode -1))))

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
              (should (null rustowl-eglot--cursor-timer)))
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
            (should (timerp rustowl-eglot--cursor-timer)))
        (rustowl-eglot-mode -1)))))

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
