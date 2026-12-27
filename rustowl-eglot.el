;;; rustowl-eglot.el --- Visualize Rust ownership and lifetimes with Eglot -*- lexical-binding: t; -*-

;; Copyright (C) 2026 IceAsteroid

;; Author: IceAsteroid
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: languages, tools, rust
;; URL: https://github.com/IceAsteroid/rustowl-eglot

;; SPDX-License-Identifier: MPL-2.0

;;; Commentary:

;; Visualize Rust variable lifetimes, ownership moves, and borrows in Emacs
;; using Eglot and RustOwl (https://github.com/cordx56/rustowl).
;;
;; Because Eglot connects to one LSP endpoint per project, running RustOwl
;; alongside `rust-analyzer' uses `rassumfrassum' (`rass') with the bundled
;; `rassumfrassum/rustowl.py' preset.  Direct single-server connections to
;; `rustowl' are also supported.
;;
;; Quick start:
;;
;;   (require 'rustowl-eglot)
;;   (rustowl-eglot-setup)
;;
;; Or configure `eglot-server-programs' manually using
;; `rustowl-eglot-rass-command' and enable `rustowl-eglot-mode' in Rust
;; buffers.

;;; Code:

(require 'cl-lib)
(require 'eglot)
(require 'jsonrpc)

(declare-function eglot--path-to-uri "eglot" (path &rest args))

;;; Customization

(defgroup rustowl-eglot nil
  "Visualize Rust ownership and lifetimes with Eglot."
  :group 'eglot
  :group 'tools
  :prefix "rustowl-eglot-"
  :link '(url-link :tag "RustOwl" "https://github.com/cordx56/rustowl"))

(defcustom rustowl-eglot-cursor-timeout 1.0
  "Idle time in seconds before requesting RustOwl cursor overlays."
  :type 'number
  :group 'rustowl-eglot)

(defcustom rustowl-eglot-enable-cursor t
  "When non-nil, automatically request cursor overlays after idle time."
  :type 'boolean
  :group 'rustowl-eglot)

(defcustom rustowl-eglot-analyze-on-save t
  "When non-nil, send `rustowl/analyze' after saving a Rust buffer."
  :type 'boolean
  :group 'rustowl-eglot)

(defcustom rustowl-eglot-require-capability nil
  "When non-nil, only query servers advertising `experimental.rustowl'.
Leave nil to also support direct `rustowl' sessions or multiplexers
that do not inject the custom capability."
  :type 'boolean
  :group 'rustowl-eglot)

(defcustom rustowl-eglot-show-status t
  "When non-nil, display RustOwl analysis status in the mode-line lighter."
  :type 'boolean
  :group 'rustowl-eglot)

(defcustom rustowl-eglot-lighter " RustOwl"
  "Base mode-line lighter for `rustowl-eglot-mode'."
  :type '(choice (const :tag "None" nil) string)
  :group 'rustowl-eglot)

(defcustom rustowl-eglot-eldoc nil
  "When non-nil, contribute RustOwl hover text to ElDoc at point."
  :type 'boolean
  :group 'rustowl-eglot)

(defcustom rustowl-eglot-overlay-priority 1
  "Priority for RustOwl overlays, or nil to leave unset.
A positive integer ensures RustOwl's colored underlines take precedence
over default-priority overlays such as Eglot's symbol highlights."
  :type '(choice (const :tag "Default (none)" nil) integer)
  :group 'rustowl-eglot)

(defcustom rustowl-eglot-rust-modes '(rust-mode rust-ts-mode rustic-mode)
  "List of Rust major modes supported by `rustowl-eglot'."
  :type '(repeat symbol)
  :group 'rustowl-eglot)

(defcustom rustowl-eglot-rass-program "rass"
  "Name or path of the `rassumfrassum' executable."
  :type 'string
  :group 'rustowl-eglot)

(defcustom rustowl-eglot-rass-preset nil
  "Preset name or file path passed to `rassumfrassum'.
When nil, `rustowl-eglot-rass-command' uses `\"rustowl\"' if a user preset
is installed in the rassumfrassum config directory, or falls back to the
bundled `rassumfrassum/rustowl.py' file."
  :type '(choice (const :tag "Auto-detect" nil) string)
  :group 'rustowl-eglot)

(defcustom rustowl-eglot-rass-options nil
  "Extra CLI options passed to `rassumfrassum' before the preset name.
For example, `(\"--quiet-server\")'."
  :type '(repeat string)
  :group 'rustowl-eglot)

(defcustom rustowl-eglot-extra-servers nil
  "Additional LSP server commands appended after the preset via `--'.
Each element is a list of strings representing one server command, e.g.
`((\"typos-lsp\") (\"codebook-lsp\" \"serve\"))'."
  :type '(repeat (repeat string))
  :group 'rustowl-eglot)

;;; Faces

(defface rustowl-eglot-lifetime-face
  '((((background dark))  (:underline (:color "#00cc00" :style line)))
    (((background light)) (:underline (:color "#008800" :style line)))
    (t                    (:underline (:color "#00cc00" :style line))))
  "Face for `definitely_live' (and legacy `lifetime') spans."
  :group 'rustowl-eglot)

(defface rustowl-eglot-maybe-initialized-face
  '((((background dark))  (:underline (:color "#00cc00" :style wave)))
    (((background light)) (:underline (:color "#008800" :style wave)))
    (t                    (:underline (:color "#00cc00" :style wave))))
  "Face for `maybe_initialized' spans."
  :group 'rustowl-eglot)

(defface rustowl-eglot-imm-borrow-face
  '((((background dark))  (:underline (:color "#4d94ff" :style line)))
    (((background light)) (:underline (:color "#0000cc" :style line)))
    (t                    (:underline (:color "#0000cc" :style line))))
  "Face for immutable borrow (`imm_borrow') spans."
  :group 'rustowl-eglot)

(defface rustowl-eglot-mut-borrow-face
  '((((background dark))  (:underline (:color "#e066ff" :style line)))
    (((background light)) (:underline (:color "#cc00cc" :style line)))
    (t                    (:underline (:color "#cc00cc" :style line))))
  "Face for mutable borrow (`mut_borrow') spans."
  :group 'rustowl-eglot)

(defface rustowl-eglot-move-face
  '((((background dark))  (:underline (:color "#e6cc00" :style line)))
    (((background light)) (:underline (:color "#b8860b" :style line)))
    (t                    (:underline (:color "#cccc00" :style line))))
  "Face for ownership move (`move') spans."
  :group 'rustowl-eglot)

(defface rustowl-eglot-call-face
  '((t :inherit rustowl-eglot-move-face))
  "Face for function call (`call') spans."
  :group 'rustowl-eglot)

(defface rustowl-eglot-outlive-face
  '((((background dark))  (:underline (:color "#ff4d4d" :style wave)))
    (((background light)) (:underline (:color "#cc0000" :style wave)))
    (t                    (:underline (:color "#cc0000" :style wave))))
  "Face for lifetime error (`outlive') spans."
  :group 'rustowl-eglot)

(defface rustowl-eglot-shared-mut-face
  '((t :inherit rustowl-eglot-outlive-face))
  "Face for shared/mutable borrow conflict (`shared_mut') spans."
  :group 'rustowl-eglot)

;;; Internal state

(defvar rustowl-eglot-mode)

(defconst rustowl-eglot--package-dir
  (file-name-directory (or load-file-name buffer-file-name default-directory))
  "Directory containing `rustowl-eglot.el'.")

(defconst rustowl-eglot--progress-refresh-delay 0.05
  "Seconds to wait after a RustOwl `$/progress' end before refreshing.
Allows RustOwl's backend to finish updating its status after completing
work-done progress.")

(defconst rustowl-eglot--retry-interval 0.5
  "Seconds between fallback `rustowl/cursor' retries while analyzing.")

(defconst rustowl-eglot--max-retries 120
  "Maximum number of fallback `rustowl/cursor' retries per analysis.")

(defvar rustowl-eglot--unsupported-cursor-servers
  (make-hash-table :test #'eq :weakness 'key)
  "Eglot servers known to reject `rustowl/cursor' with MethodNotFound.")

(defvar rustowl-eglot--unsupported-analyze-servers
  (make-hash-table :test #'eq :weakness 'key)
  "Eglot servers known to reject `rustowl/analyze' with MethodNotFound.")

(defvar rustowl-eglot--progress-tokens
  (make-hash-table :test #'eq :weakness 'key)
  "Eglot servers mapped to lists of active RustOwl `$/progress' tokens.")

(defvar rustowl-eglot--progress-seq
  (make-hash-table :test #'eq :weakness 'key)
  "Eglot servers mapped to monotonic RustOwl `$/progress' begin counts.")

(defvar rustowl-eglot--pending-analyzes
  (make-hash-table :test #'eq :weakness 'key)
  "Eglot servers mapped to counts of in-flight `rustowl/analyze' requests.")

(defvar rustowl-eglot--dirty-servers
  (make-hash-table :test #'eq :weakness 'key)
  "Eglot servers whose RustOwl cache may have been invalidated by edits.")

(defvar-local rustowl-eglot--overlays nil
  "List of currently active RustOwl overlays in this buffer.")

(defvar-local rustowl-eglot--cursor-timer nil
  "Timer for triggering `rustowl/cursor' in this buffer.")

(defvar-local rustowl-eglot--progress-refresh-pending nil
  "Non-nil when `rustowl-eglot--cursor-timer' is an automatic refresh timer.
Cancelled when a new RustOwl `$/progress' begin arrives.")

(defvar-local rustowl-eglot--request-id 0
  "Monotonic counter used to discard stale async `rustowl/cursor' replies.")

(defvar-local rustowl-eglot--retry-count 0
  "Number of fallback `rustowl/cursor' retries performed at current position.")

(defvar-local rustowl-eglot--last-point nil
  "Point at the time overlays or timer were last updated.")

(defvar-local rustowl-eglot--last-tick nil
  "Value of `buffer-chars-modified-tick' when overlays were last updated.")

(defvar-local rustowl-eglot--status nil
  "Last analysis status string reported by RustOwl in this buffer.")

;;; Position and URI helpers

(defun rustowl-eglot--buffer-uri ()
  "Return the LSP `file://' URI for the current buffer, or nil."
  (when-let* ((path (buffer-file-name)))
    (if (fboundp 'eglot-path-to-uri)
        (eglot-path-to-uri path)
      (with-suppressed-warnings ((obsolete eglot--path-to-uri))
        (eglot--path-to-uri path)))))

(defun rustowl-eglot--line-number-at-pos ()
  "Return the 0-based line number at point (ignoring narrowing)."
  (save-restriction
    (widen)
    (save-excursion
      (let ((inhibit-field-text-motion t))
        (1- (line-number-at-pos))))))

(defun rustowl-eglot--current-column ()
  "Return the 0-based character column at point (matching Rust `chars()')."
  (save-restriction
    (widen)
    (let ((inhibit-field-text-motion t))
      (- (point) (line-beginning-position)))))

(defun rustowl-eglot--line-col-to-pos (line col)
  "Convert 0-based LINE and character COL to a buffer position.
Signal an error if LINE or COL is negative.  Positions past the end of
the buffer or end of a line are clamped."
  (when (or (< line 0) (< col 0))
    (error "Negative line or column: %s %s" line col))
  (save-restriction
    (widen)
    (save-excursion
      (let ((inhibit-field-text-motion t))
        (goto-char (point-min))
        (let ((max-line (line-number-at-pos (point-max))))
          (if (>= line max-line)
              (point-max)
            (forward-line line)
            (let ((bol (point))
                  (eol (line-end-position)))
              (goto-char bol)
              (forward-char (min col (- eol bol)))
              (point))))))))

;;; Server & capability helpers

(defun rustowl-eglot--server ()
  "Return the live Eglot server for the current buffer, or nil."
  (when (eglot-managed-p)
    (when-let* ((server (eglot-current-server)))
      (when (jsonrpc-running-p server)
        (unless (and rustowl-eglot-require-capability
                     (not (eglot-server-capable :experimental :rustowl)))
          server)))))

(defun rustowl-eglot--method-not-found-p (error-obj)
  "Return non-nil if JSON-RPC ERROR-OBJ indicates MethodNotFound (-32601)."
  (and (listp error-obj)
       (eql (plist-get error-obj :code) -32601)))

(defun rustowl-eglot--json-true-p (value)
  "Return non-nil if decoded JSON VALUE is boolean true.
In Emacs `jsonrpc', JSON `false' decodes to `:json-false', which is
truthy in Lisp, so this checks strictly for t."
  (eq value t))

;;; Overlay rendering

(defun rustowl-eglot--face-for-type (type &optional allow-legacy-lifetime)
  "Return the face symbol for RustOwl decoration TYPE, or nil.
When ALLOW-LEGACY-LIFETIME is non-nil, map `\"lifetime\"' to
`rustowl-eglot-lifetime-face' for compatibility with RustOwl v0.3.x."
  (pcase type
    ("definitely_live" 'rustowl-eglot-lifetime-face)
    ("maybe_initialized" 'rustowl-eglot-maybe-initialized-face)
    ("lifetime" (when allow-legacy-lifetime 'rustowl-eglot-lifetime-face))
    ("imm_borrow" 'rustowl-eglot-imm-borrow-face)
    ("mut_borrow" 'rustowl-eglot-mut-borrow-face)
    ("move" 'rustowl-eglot-move-face)
    ("call" 'rustowl-eglot-call-face)
    ("outlive" 'rustowl-eglot-outlive-face)
    ("shared_mut" 'rustowl-eglot-shared-mut-face)
    (_ nil)))

(defun rustowl-eglot--make-overlay (start end face &optional hover-text type)
  "Create and record a RustOwl overlay between START and END with FACE.
Optional HOVER-TEXT is attached as `help-echo' and TYPE is recorded on
the overlay."
  (let ((ov (make-overlay start end)))
    (overlay-put ov 'category 'rustowl-eglot)
    (overlay-put ov 'rustowl-eglot t)
    (overlay-put ov 'face face)
    (when rustowl-eglot-overlay-priority
      (overlay-put ov 'priority rustowl-eglot-overlay-priority))
    (when (and (stringp hover-text) (not (string-empty-p hover-text)))
      (overlay-put ov 'help-echo hover-text)
      (overlay-put ov 'rustowl-eglot-hover-text hover-text))
    (when type
      (overlay-put ov 'rustowl-eglot-type type))
    (push ov rustowl-eglot--overlays)
    ov))

;;;###autoload
(defun rustowl-eglot-clear-overlays ()
  "Remove all RustOwl overlays in the current buffer."
  (interactive)
  (when rustowl-eglot--overlays
    (mapc #'delete-overlay rustowl-eglot--overlays)
    (setq rustowl-eglot--overlays nil)))

(defun rustowl-eglot--has-cfg-liveness-p (decorations)
  "Return non-nil if DECORATIONS contains v0.4+ CFG liveness entries."
  (cl-some (lambda (deco)
             (member (plist-get deco :type)
                     '("definitely_live" "maybe_initialized")))
           decorations))

(defun rustowl-eglot--apply-response (response)
  "Render RustOwl overlays in the current buffer from RESPONSE."
  (rustowl-eglot-clear-overlays)
  (when (listp response)
    (when-let* ((status (plist-get response :status)))
      (when (stringp status)
        (setq rustowl-eglot--status status)
        (force-mode-line-update)))
    (let* ((decorations (plist-get response :decorations))
           (legacy-lifetime (and decorations
                                 (not (rustowl-eglot--has-cfg-liveness-p
                                       decorations)))))
      (seq-doseq (deco decorations)
        (unless (rustowl-eglot--json-true-p (plist-get deco :overlapped))
          (let* ((type (plist-get deco :type))
                 (face (rustowl-eglot--face-for-type type legacy-lifetime))
                 (range (plist-get deco :range))
                 (start (plist-get range :start))
                 (end (plist-get range :end))
                 (hover-text (plist-get deco :hover_text)))
            (when (and face start end)
              (let ((start-pos (rustowl-eglot--line-col-to-pos
                                (plist-get start :line)
                                (plist-get start :character)))
                    (end-pos (rustowl-eglot--line-col-to-pos
                              (plist-get end :line)
                              (plist-get end :character))))
                (rustowl-eglot--make-overlay
                 start-pos end-pos face hover-text type)))))))))

;;; LSP requests

(defun rustowl-eglot--maybe-recover-after-error (server response)
  "Trigger a one-shot recovery `rustowl/analyze' on SERVER after cache wipe.
When `rustowl-eglot-mode' and `rustowl-eglot-analyze-on-save' are
enabled, SERVER is marked dirty from prior edits, RESPONSE reports
`\"error\"', and no live `rustowl-eglot-mode' buffer on SERVER is
currently modified, clear SERVER's dirty flag and dispatch
`rustowl/analyze'.  Return non-nil when recovery was dispatched."
  (when (and rustowl-eglot-mode
             rustowl-eglot-analyze-on-save
             (gethash server rustowl-eglot--dirty-servers)
             (listp response)
             (equal (plist-get response :status) "error")
             (not (rustowl-eglot--server-any-buffer-modified-p server)))
    (remhash server rustowl-eglot--dirty-servers)
    (unless (gethash server rustowl-eglot--unsupported-analyze-servers)
      (rustowl-eglot--cancel-timer)
      (cl-incf rustowl-eglot--request-id)
      (rustowl-eglot-clear-overlays)
      (setq rustowl-eglot--retry-count 0)
      (when (member rustowl-eglot--status '("analyzing" "error"))
        (setq rustowl-eglot--status nil)
        (force-mode-line-update))
      (rustowl-eglot--analyze-request))))

(defun rustowl-eglot--send-cursor (params &optional interactive-p)
  "Send a `rustowl/cursor' request with PARAMS for the current buffer.
When INTERACTIVE-P is non-nil, report informative messages if no server
is available or if the server rejects the method."
  (let ((server (rustowl-eglot--server)))
    (cond
     ((null server)
      (when interactive-p
        (user-error "No active Eglot server in current buffer")))
     ((gethash server rustowl-eglot--unsupported-cursor-servers)
      (when interactive-p
        (message "Current Eglot server does not support `rustowl/cursor'")))
     ((buffer-modified-p)
      ;; RustOwl computes `rustowl/cursor' spans against the file on disk, so
      ;; querying an unsaved buffer would yield misaligned ranges (if Eglot's
      ;; deferred `didChange' has not landed yet) or a spurious `error' status.
      (rustowl-eglot-clear-overlays)
      (when interactive-p
        (message "Buffer has unsaved changes; save to update RustOwl overlays")))
     (t
      (let* ((buf (current-buffer))
             (req-id (cl-incf rustowl-eglot--request-id))
             (pt (point))
             (tick (buffer-chars-modified-tick))
             (sent-progress-active
              (rustowl-eglot--server-progress-active-p server))
             (sent-progress-seq
              (gethash server rustowl-eglot--progress-seq 0)))
        (setq rustowl-eglot--last-point pt
              rustowl-eglot--last-tick tick)
        (jsonrpc-async-request
         server
         :rustowl/cursor
         params
         :deferred :rustowl/cursor
         :success-fn
         (lambda (response)
           (when (buffer-live-p buf)
             (let ((active (rustowl-eglot--buffer-active-p buf)))
               (with-current-buffer buf
                 (when (and (= req-id rustowl-eglot--request-id)
                            (= pt (point))
                            (= tick (buffer-chars-modified-tick))
                            (not (buffer-modified-p))
                            (eq (rustowl-eglot--server) server)
                            (or rustowl-eglot-mode interactive-p))
                   (unless (rustowl-eglot--maybe-recover-after-error
                            server response)
                     (rustowl-eglot--apply-response response)
                     ;; Self-heal orphaned `$/progress' tokens if RustOwl
                     ;; already reports `finished' (e.g. a dropped `end')
                     ;; and no newer `$/progress' begin arrived since this
                     ;; request was sent.
                     (when (and (listp response)
                                (equal (plist-get response :status) "finished")
                                sent-progress-active
                                (rustowl-eglot--server-progress-active-p server)
                                (eql sent-progress-seq
                                     (gethash server rustowl-eglot--progress-seq 0))
                                (not (rustowl-eglot--server-analyze-pending-p
                                      server)))
                       (remhash server rustowl-eglot--progress-tokens)
                       (rustowl-eglot--clear-server-analyzing-status server)
                       (when-let* ((active-buf
                                    (rustowl-eglot--active-server-buffer server)))
                         (unless (eq active-buf buf)
                           (rustowl-eglot--on-progress-end server))))
                     (rustowl-eglot--maybe-retry-cursor
                      server response active)
                     ;; Never leave a buffer stuck on `RustOwl[...]' when neither
                     ;; an active `$/progress' token nor an active retry timer can
                     ;; clear it (e.g. a late cursor reply arriving on an inactive
                     ;; buffer after `$/progress' already ended).
                     (when (and (equal rustowl-eglot--status "analyzing")
                                (not (rustowl-eglot--server-progress-active-p
                                      server))
                                (not (and active
                                          rustowl-eglot-mode
                                          rustowl-eglot-enable-cursor
                                          (timerp rustowl-eglot--cursor-timer))))
                       (setq rustowl-eglot--status nil)
                       (force-mode-line-update))))))))
         :error-fn
         (lambda (err)
           (when (rustowl-eglot--method-not-found-p err)
             (puthash server t rustowl-eglot--unsupported-cursor-servers)
             (when interactive-p
               (message "Current Eglot server does not support `rustowl/cursor'")))
           (when (and (buffer-live-p buf)
                      (with-current-buffer buf
                        (= req-id rustowl-eglot--request-id)))
             (rustowl-eglot--clear-stale-analyzing buf server)))
         :timeout-fn
         (lambda ()
           (when (and (buffer-live-p buf)
                      (with-current-buffer buf
                        (= req-id rustowl-eglot--request-id)))
             (rustowl-eglot--clear-stale-analyzing buf server)))))))))

;;;###autoload
(defun rustowl-eglot-cursor ()
  "Request and display RustOwl ownership/lifetime overlays at point."
  (interactive)
  (let ((uri (rustowl-eglot--buffer-uri)))
    (cond
     ((null uri)
      (when (called-interactively-p 'any)
        (user-error "Buffer is not visiting a file")))
     (t
      (let ((line (rustowl-eglot--line-number-at-pos))
            (col (rustowl-eglot--current-column)))
        (rustowl-eglot--send-cursor
         (list :position (list :line line :character col)
               :document (list :uri uri))
         (called-interactively-p 'any)))))))

(defun rustowl-eglot--analyze-request (&optional interactive-p)
  "Send a `rustowl/analyze' request for the current buffer.
Return non-nil if a request was dispatched, nil otherwise.
When INTERACTIVE-P is non-nil, message the user if unavailable."
  (let ((server (rustowl-eglot--server)))
    (cond
     ((null server)
      (when interactive-p
        (user-error "No active Eglot server in current buffer"))
      nil)
     ((gethash server rustowl-eglot--unsupported-analyze-servers)
      (when interactive-p
        (message "Current Eglot server does not support `rustowl/analyze'"))
      nil)
     (t
      (let* ((buf (current-buffer))
             (done nil)
             (was-dirty (gethash server rustowl-eglot--dirty-servers))
             (finish
              (lambda ()
                (unless done
                  (setq done t)
                  (rustowl-eglot--dec-pending-analyze server))))
             (schedule-active-refresh
              (lambda ()
                (when-let* ((active-buf
                             (rustowl-eglot--active-server-buffer server)))
                  (with-current-buffer active-buf
                    (rustowl-eglot--maybe-schedule-post-analyze-refresh
                     server t))))))
        (cl-incf (gethash server rustowl-eglot--pending-analyzes 0))
        (remhash server rustowl-eglot--dirty-servers)
        (condition-case err
            (progn
              (jsonrpc-async-request
               server
               :rustowl/analyze
               ;; Empty hash-table encodes to `{}` (whereas `nil' encodes to `null').
               (make-hash-table)
               :success-fn
               (lambda (_response)
                 (funcall finish)
                 (funcall schedule-active-refresh)
                 (when (buffer-live-p buf)
                   (with-current-buffer buf
                     ;; Only mark `analyzing' when `$/progress' is already
                     ;; active (so its final `end' will clear all server
                     ;; buffers), the user invoked `rustowl-eglot-analyze'
                     ;; explicitly, or this buffer has a live cursor timer
                     ;; (which will clear or update the status on firing).
                     (if (and rustowl-eglot-mode
                              (eq (rustowl-eglot--server) server)
                              (not (buffer-modified-p))
                              (or (rustowl-eglot--server-progress-active-p
                                   server)
                                  interactive-p
                                  (timerp rustowl-eglot--cursor-timer)))
                         (progn
                           (setq rustowl-eglot--status "analyzing")
                           (force-mode-line-update))
                       (rustowl-eglot--clear-stale-analyzing buf server)))))
               :error-fn
               (lambda (rpc-err)
                 (funcall finish)
                 (when (rustowl-eglot--method-not-found-p rpc-err)
                   ;; RustOwl v0.3.x triggers analysis on didSave and does not
                   ;; implement `rustowl/analyze'; remember and stay silent.
                   (puthash server t rustowl-eglot--unsupported-analyze-servers)
                   (when interactive-p
                     (message "Current Eglot server does not support `rustowl/analyze'")))
                 (funcall schedule-active-refresh)
                 (rustowl-eglot--clear-stale-analyzing buf server))
               :timeout-fn
               (lambda ()
                 (funcall finish)
                 (funcall schedule-active-refresh)
                 (rustowl-eglot--clear-stale-analyzing buf server)))
              t)
          (error
           (when was-dirty
             (puthash server t rustowl-eglot--dirty-servers))
           (funcall finish)
           (signal (car err) (cdr err)))))))))

;;;###autoload
(defun rustowl-eglot-analyze ()
  "Trigger a `rustowl/analyze' request for the current buffer."
  (interactive)
  (rustowl-eglot--analyze-request t))

;;; Timer, progress & lifecycle hooks

(defun rustowl-eglot--buffer-active-p (buffer)
  "Return non-nil if BUFFER is the currently active buffer."
  (or (eq buffer (current-buffer))
      (eq buffer (window-buffer (selected-window)))))

(defun rustowl-eglot--server-progress-active-p (server)
  "Return non-nil if SERVER has an active RustOwl `$/progress' token."
  (and server (not (null (gethash server rustowl-eglot--progress-tokens)))))

(defun rustowl-eglot--server-analyze-pending-p (server)
  "Return non-nil if SERVER has an in-flight `rustowl/analyze' request."
  (and server (> (gethash server rustowl-eglot--pending-analyzes 0) 0)))

(defun rustowl-eglot--dec-pending-analyze (server)
  "Decrement the in-flight `rustowl/analyze' count for SERVER."
  (when server
    (let ((remaining (1- (gethash server rustowl-eglot--pending-analyzes 0))))
      (if (> remaining 0)
          (puthash server remaining rustowl-eglot--pending-analyzes)
        (remhash server rustowl-eglot--pending-analyzes)))))

(defun rustowl-eglot--response-analyzing-p (response)
  "Return non-nil if cursor RESPONSE indicates analysis is still running."
  (when (listp response)
    (let ((status (plist-get response :status)))
      (if (stringp status)
          (equal status "analyzing")
        ;; RustOwl v0.3.x may omit `:status' and only report `:is_analyzed'.
        (and (plist-member response :is_analyzed)
             (not (rustowl-eglot--json-true-p
                   (plist-get response :is_analyzed)))
             (not (buffer-modified-p)))))))

(defun rustowl-eglot--cancel-timer ()
  "Cancel the buffer-local RustOwl cursor timer, if active."
  (when (timerp rustowl-eglot--cursor-timer)
    (cancel-timer rustowl-eglot--cursor-timer))
  (setq rustowl-eglot--cursor-timer nil
        rustowl-eglot--progress-refresh-pending nil))

(defun rustowl-eglot--clear-stale-analyzing (buffer server)
  "Clear stale `\"analyzing\"' status in BUFFER when nothing can clear it.
Clears status only when BUFFER is live, still in `rustowl-eglot-mode' on
SERVER, has `\"analyzing\"' status, and neither RustOwl `$/progress', an
in-flight `rustowl/analyze', nor a buffer cursor timer is active."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (and rustowl-eglot-mode
                 (eq (rustowl-eglot--server) server)
                 (equal rustowl-eglot--status "analyzing")
                 (not (rustowl-eglot--server-progress-active-p server))
                 (not (rustowl-eglot--server-analyze-pending-p server))
                 (not (timerp rustowl-eglot--cursor-timer)))
        (setq rustowl-eglot--status nil)
        (force-mode-line-update)))))

(defun rustowl-eglot--cursor-call-in (buffer)
  "Trigger `rustowl-eglot-cursor' in BUFFER when it is still active."
  (when (buffer-live-p buffer)
    (let ((active (rustowl-eglot--buffer-active-p buffer)))
      (with-current-buffer buffer
        (setq rustowl-eglot--cursor-timer nil
              rustowl-eglot--progress-refresh-pending nil)
        (let ((server (rustowl-eglot--server)))
          (cond
           ((and active
                 rustowl-eglot-mode
                 rustowl-eglot-enable-cursor
                 (not (buffer-modified-p))
                 (not (rustowl-eglot--server-analyze-pending-p server)))
            (rustowl-eglot-cursor))
           ((and (equal rustowl-eglot--status "analyzing")
                 (not (rustowl-eglot--server-progress-active-p server))
                 (or (not active)
                     (not (rustowl-eglot--server-analyze-pending-p server))))
            (setq rustowl-eglot--status nil)
            (force-mode-line-update))))))))

(defun rustowl-eglot--schedule-cursor-refresh (delay &optional progress-refresh-p)
  "Schedule a wall-clock `rustowl/cursor' refresh after DELAY seconds.
Uses `run-with-timer' rather than `run-with-idle-timer' because async
callbacks may fire while Emacs is already idle.  When
PROGRESS-REFRESH-P is non-nil, mark the timer as an automatic refresh
that a subsequent RustOwl `$/progress' begin should cancel."
  (rustowl-eglot--cancel-timer)
  (cl-incf rustowl-eglot--request-id)
  (setq rustowl-eglot--last-point (point)
        rustowl-eglot--last-tick (buffer-chars-modified-tick))
  (when (and rustowl-eglot-mode
             rustowl-eglot-enable-cursor
             (not (buffer-modified-p)))
    (setq rustowl-eglot--progress-refresh-pending (and progress-refresh-p t)
          rustowl-eglot--cursor-timer
          (run-with-timer
           delay
           nil
           #'rustowl-eglot--cursor-call-in
           (current-buffer)))))

(defun rustowl-eglot--maybe-schedule-post-analyze-refresh (server active)
  "Schedule a fallback cursor refresh after `rustowl/analyze' on SERVER.
Runs when ACTIVE is non-nil, `rustowl-eglot-mode' and cursor refresh are
enabled, the buffer is unmodified, no cursor timer is armed, no RustOwl
`$/progress' token is active, and no other `rustowl/analyze' request is
still pending."
  (when (and active
             rustowl-eglot-mode
             rustowl-eglot-enable-cursor
             (not (buffer-modified-p))
             (null rustowl-eglot--cursor-timer)
             (not (rustowl-eglot--server-progress-active-p server))
             (not (rustowl-eglot--server-analyze-pending-p server)))
    (setq rustowl-eglot--retry-count 0)
    (rustowl-eglot--schedule-cursor-refresh
     (max rustowl-eglot-cursor-timeout
          rustowl-eglot--retry-interval)
     t)))

(defun rustowl-eglot--maybe-retry-cursor (server response active)
  "Schedule a fallback cursor retry for SERVER when RESPONSE is analyzing.
Only retries when ACTIVE is non-nil, no RustOwl `$/progress' token is
active on SERVER, and `rustowl-eglot--max-retries' has not been reached."
  (if (not (rustowl-eglot--response-analyzing-p response))
      (setq rustowl-eglot--retry-count 0)
    (when (and active
               rustowl-eglot-mode
               rustowl-eglot-enable-cursor
               (null rustowl-eglot--cursor-timer)
               (not (rustowl-eglot--server-progress-active-p server))
               (< rustowl-eglot--retry-count rustowl-eglot--max-retries))
      (cl-incf rustowl-eglot--retry-count)
      (rustowl-eglot--schedule-cursor-refresh
       rustowl-eglot--retry-interval t))))

(defun rustowl-eglot--server-buffers (server)
  "Return live `rustowl-eglot-mode' buffers associated with SERVER."
  (when server
    (let (buffers)
      (dolist (buf (buffer-list))
        (when (buffer-live-p buf)
          (with-current-buffer buf
            (when (and rustowl-eglot-mode
                       (eq (rustowl-eglot--server) server))
              (push buf buffers)))))
      buffers)))

(defun rustowl-eglot--server-any-buffer-modified-p (server)
  "Return non-nil if any live `rustowl-eglot-mode' buffer on SERVER is modified."
  (cl-some #'buffer-modified-p (rustowl-eglot--server-buffers server)))

(defun rustowl-eglot--active-server-buffer (server)
  "Return the active `rustowl-eglot-mode' buffer associated with SERVER."
  (let* ((win-buf (window-buffer (selected-window)))
         (cur-buf (current-buffer))
         (candidates (if (eq win-buf cur-buf)
                         (list win-buf)
                       (list win-buf cur-buf))))
    (cl-find-if
     (lambda (buf)
       (and (buffer-live-p buf)
            (with-current-buffer buf
              (and rustowl-eglot-mode
                   rustowl-eglot-enable-cursor
                   (eq (rustowl-eglot--server) server)))))
     candidates)))

(defun rustowl-eglot--on-progress-begin (server)
  "Handle a RustOwl `$/progress' begin notification from SERVER.
Cancel any queued post-end refresh timer and mark unmodified
`rustowl-eglot-mode' buffers sharing SERVER as analyzing."
  (let ((updated nil))
    (dolist (buf (rustowl-eglot--server-buffers server))
      (with-current-buffer buf
        (when rustowl-eglot--progress-refresh-pending
          (rustowl-eglot--cancel-timer))
        (when (and (not (buffer-modified-p))
                   (not (equal rustowl-eglot--status "analyzing")))
          (setq rustowl-eglot--status "analyzing"
                updated t))))
    (when updated
      (force-mode-line-update t))))

(defun rustowl-eglot--clear-server-analyzing-status (server)
  "Clear `\"analyzing\"' status in `rustowl-eglot-mode' buffers on SERVER."
  (let ((updated nil))
    (dolist (buf (rustowl-eglot--server-buffers server))
      (with-current-buffer buf
        (when (equal rustowl-eglot--status "analyzing")
          (setq rustowl-eglot--status nil
                updated t))))
    (when updated
      (force-mode-line-update t))))

(defun rustowl-eglot--on-progress-end (server)
  "Refresh cursor overlays in the active buffer after SERVER finishes."
  (unless (rustowl-eglot--server-analyze-pending-p server)
    (when-let* ((buf (rustowl-eglot--active-server-buffer server)))
      (with-current-buffer buf
        ;; Ignore progress cancellations emitted when `didChange' drops an
        ;; in-flight analysis while the buffer has unsaved edits.
        (unless (buffer-modified-p)
          (setq rustowl-eglot--retry-count 0)
          (rustowl-eglot--schedule-cursor-refresh
           rustowl-eglot--progress-refresh-delay t))))))

(cl-defmethod jsonrpc-connection-send :after
  ((server eglot-lsp-server) &key method &allow-other-keys)
  "Mark SERVER dirty when outgoing METHOD is `textDocument/didChange'."
  (when (and (member method '(:textDocument/didChange
                              "textDocument/didChange"
                              textDocument/didChange))
             (rustowl-eglot--server-buffers server))
    (puthash server t rustowl-eglot--dirty-servers)))

(cl-defmethod eglot-handle-notification :after
  (server (_method (eql $/progress)) &key token value &allow-other-keys)
  "Track RustOwl `$/progress' notifications from SERVER.
Refresh cursor overlays when a tracked RustOwl progress token ends.
TOKEN and VALUE are the standard LSP `$/progress' fields."
  (when (and (not (null token)) (listp value))
    (pcase (plist-get value :kind)
      ("begin"
       (when (equal (plist-get value :title) "RustOwl")
         (cl-incf (gethash server rustowl-eglot--progress-seq 0))
         (cl-pushnew token (gethash server rustowl-eglot--progress-tokens)
                     :test #'equal)
         (rustowl-eglot--on-progress-begin server)))
      ("end"
       (let ((tokens (gethash server rustowl-eglot--progress-tokens)))
         (when (member token tokens)
           (let ((remaining (cl-remove token tokens :test #'equal)))
             (if remaining
                 (puthash server remaining rustowl-eglot--progress-tokens)
               (remhash server rustowl-eglot--progress-tokens)
               (rustowl-eglot--clear-server-analyzing-status server)))
           (rustowl-eglot--on-progress-end server)))))))

(defun rustowl-eglot--reset-cursor-timer ()
  "Reset RustOwl's buffer-local idle timer and clear stale overlays."
  (rustowl-eglot--cancel-timer)
  (cl-incf rustowl-eglot--request-id)
  (rustowl-eglot-clear-overlays)
  (setq rustowl-eglot--retry-count 0
        rustowl-eglot--last-point (point)
        rustowl-eglot--last-tick (buffer-chars-modified-tick))
  (when (and rustowl-eglot-mode
             rustowl-eglot-enable-cursor
             (not (buffer-modified-p)))
    (setq rustowl-eglot--cursor-timer
          (run-with-idle-timer
           rustowl-eglot-cursor-timeout
           nil
           #'rustowl-eglot--cursor-call-in
           (current-buffer)))))

(defun rustowl-eglot--after-change (_beg _end _len)
  "Invalidate stale RustOwl state and mark the server dirty on edits."
  (cl-incf rustowl-eglot--request-id)
  (when-let* ((server (rustowl-eglot--server)))
    (puthash server t rustowl-eglot--dirty-servers))
  (when (or rustowl-eglot--overlays rustowl-eglot--cursor-timer)
    (rustowl-eglot--cancel-timer)
    (rustowl-eglot-clear-overlays))
  (when (member rustowl-eglot--status '("analyzing" "error"))
    (setq rustowl-eglot--status nil)
    (force-mode-line-update)))

(defun rustowl-eglot--after-save ()
  "Trigger analysis and refresh cursor overlays after saving a Rust buffer."
  (when rustowl-eglot-mode
    (rustowl-eglot--cancel-timer)
    (cl-incf rustowl-eglot--request-id)
    (rustowl-eglot-clear-overlays)
    (setq rustowl-eglot--retry-count 0
          rustowl-eglot--last-point (point)
          rustowl-eglot--last-tick (buffer-chars-modified-tick))
    (when (member rustowl-eglot--status '("analyzing" "error"))
      (setq rustowl-eglot--status nil)
      (force-mode-line-update))
    (let ((dispatched (and rustowl-eglot-analyze-on-save
                           (rustowl-eglot--analyze-request))))
      (when (and rustowl-eglot-enable-cursor
                 (not dispatched)
                 (not (buffer-modified-p)))
        (setq rustowl-eglot--cursor-timer
              (if (current-idle-time)
                  (run-with-timer
                   rustowl-eglot-cursor-timeout
                   nil
                   #'rustowl-eglot--cursor-call-in
                   (current-buffer))
                (run-with-idle-timer
                 rustowl-eglot-cursor-timeout
                 nil
                 #'rustowl-eglot--cursor-call-in
                 (current-buffer))))))))

(defun rustowl-eglot--post-command ()
  "Update overlays and idle timer after a command in a RustOwl buffer."
  (when (and rustowl-eglot-mode
             rustowl-eglot-enable-cursor
             (not (eq this-command #'rustowl-eglot-cursor)))
    (let ((pt (point))
          (tick (buffer-chars-modified-tick)))
      (when (or (not (eql pt rustowl-eglot--last-point))
                (not (eql tick rustowl-eglot--last-tick))
                (and (not (buffer-modified-p))
                     (null rustowl-eglot--overlays)
                     (null rustowl-eglot--cursor-timer)
                     (let ((server (rustowl-eglot--server)))
                       (and (not (rustowl-eglot--server-analyze-pending-p
                                  server))
                            (not (rustowl-eglot--server-progress-active-p
                                  server))))))
        (rustowl-eglot--reset-cursor-timer)))))

(defun rustowl-eglot--cleanup ()
  "Cancel timers and remove overlays for the current buffer."
  (rustowl-eglot--cancel-timer)
  (cl-incf rustowl-eglot--request-id)
  (rustowl-eglot-clear-overlays)
  (setq rustowl-eglot--retry-count 0
        rustowl-eglot--last-point nil
        rustowl-eglot--last-tick nil
        rustowl-eglot--status nil))

;;; ElDoc integration

(defun rustowl-eglot-eldoc-function (callback &rest _ignored)
  "Contribute RustOwl overlay hover text at point to ElDoc via CALLBACK."
  (when rustowl-eglot-mode
    (let ((msgs (delete-dups
                 (delq nil
                       (mapcar (lambda (ov)
                                 (overlay-get ov 'rustowl-eglot-hover-text))
                               (overlays-at (point)))))))
      (when msgs
        (funcall callback (mapconcat #'identity msgs "; ")
                 :thing "RustOwl"
                 :face 'font-lock-comment-face)))))

;;; Mode-line lighter

(defun rustowl-eglot--lighter ()
  "Compute the mode-line lighter for `rustowl-eglot-mode'."
  (when rustowl-eglot-lighter
    (if (and rustowl-eglot-show-status rustowl-eglot--status)
        (pcase rustowl-eglot--status
          ("analyzing" (concat rustowl-eglot-lighter "[...]"))
          ("error"     (concat rustowl-eglot-lighter "[!]"))
          (_           rustowl-eglot-lighter))
      rustowl-eglot-lighter)))

;;; Minor mode

;;;###autoload
(define-minor-mode rustowl-eglot-mode
  "Minor mode to visualize Rust ownership and lifetimes via Eglot."
  :lighter (:eval (rustowl-eglot--lighter))
  :group 'rustowl-eglot
  (if rustowl-eglot-mode
      (progn
        (when rustowl-eglot-enable-cursor
          (add-hook 'post-command-hook #'rustowl-eglot--post-command nil t))
        (when (or rustowl-eglot-analyze-on-save rustowl-eglot-enable-cursor)
          ;; Depth 90 ensures `eglot--signal-textDocument/didSave' (which
          ;; flushes pending `didChange' notifications first) runs before
          ;; `rustowl/analyze' and cursor refresh.
          (add-hook 'after-save-hook #'rustowl-eglot--after-save 90 t))
        (when rustowl-eglot-eldoc
          (add-hook 'eldoc-documentation-functions
                    #'rustowl-eglot-eldoc-function nil t))
        (add-hook 'after-change-functions #'rustowl-eglot--after-change nil t)
        (add-hook 'kill-buffer-hook #'rustowl-eglot--cleanup nil t)
        (add-hook 'change-major-mode-hook #'rustowl-eglot--cleanup nil t)
        (when rustowl-eglot-enable-cursor
          (rustowl-eglot--reset-cursor-timer)))
    (remove-hook 'post-command-hook #'rustowl-eglot--post-command t)
    (remove-hook 'after-save-hook #'rustowl-eglot--after-save t)
    (remove-hook 'eldoc-documentation-functions
                 #'rustowl-eglot-eldoc-function t)
    (remove-hook 'after-change-functions #'rustowl-eglot--after-change t)
    (remove-hook 'kill-buffer-hook #'rustowl-eglot--cleanup t)
    (remove-hook 'change-major-mode-hook #'rustowl-eglot--cleanup t)
    (rustowl-eglot--cleanup)))

;;; Rassumfrassum preset & Eglot setup helpers

(defun rustowl-eglot--user-preset-dirs ()
  "Return rassumfrassum user preset directories in XDG priority order."
  (let ((dirs nil))
    (when-let* ((xdg (getenv "XDG_CONFIG_HOME")))
      (unless (string-empty-p xdg)
        (push (expand-file-name "rassumfrassum" xdg) dirs)))
    (push (expand-file-name ".config/rassumfrassum" (getenv "HOME")) dirs)
    (push (expand-file-name ".rassumfrassum" (getenv "HOME")) dirs)
    (nreverse dirs)))

(defun rustowl-eglot-bundled-preset-file ()
  "Return the absolute path to the bundled `rassumfrassum/rustowl.py', or nil."
  (let* ((base (or rustowl-eglot--package-dir
                   (when-let* ((lib (locate-library "rustowl-eglot")))
                     (file-name-directory lib))))
         (path (and base (expand-file-name "rassumfrassum/rustowl.py" base))))
    (when (and path (file-exists-p path))
      path)))

(defun rustowl-eglot--resolve-preset ()
  "Resolve the rassumfrassum preset argument (name or absolute file path)."
  (or rustowl-eglot-rass-preset
      (if (cl-some (lambda (dir)
                     (file-exists-p (expand-file-name "rustowl.py" dir)))
                   (rustowl-eglot--user-preset-dirs))
          "rustowl"
        (or (rustowl-eglot-bundled-preset-file)
            "rustowl"))))

;;;###autoload
(defun rustowl-eglot-rass-command ()
  "Return the `eglot-server-programs' command list for `rass' + RustOwl."
  (append
   (list rustowl-eglot-rass-program)
   rustowl-eglot-rass-options
   (list (rustowl-eglot--resolve-preset))
   (cl-mapcan (lambda (srv) (cons "--" srv)) rustowl-eglot-extra-servers)))

;;;###autoload
(defun rustowl-eglot-install-rass-preset (&optional directory symlink)
  "Install the bundled `rassumfrassum/rustowl.py' preset into DIRECTORY.
DIRECTORY defaults to `$XDG_CONFIG_HOME/rassumfrassum' or
`~/.config/rassumfrassum'.  With prefix argument SYMLINK, create a
symbolic link instead of copying the file."
  (interactive
   (list nil current-prefix-arg))
  (let* ((src (or (rustowl-eglot-bundled-preset-file)
                  (user-error "Cannot locate bundled rassumfrassum/rustowl.py")))
         (dir (or directory
                  (car (rustowl-eglot--user-preset-dirs))))
         (dest (expand-file-name "rustowl.py" dir)))
    (make-directory dir t)
    (if symlink
        (make-symbolic-link src dest t)
      (copy-file src dest t))
    (message "Installed rassumfrassum preset to %s" dest)
    dest))

(defun rustowl-eglot--maybe-enable ()
  "Enable or disable `rustowl-eglot-mode' according to `eglot-managed-mode'."
  (when (apply #'derived-mode-p rustowl-eglot-rust-modes)
    (rustowl-eglot-mode (if (eglot-managed-p) 1 -1))))

(defun rustowl-eglot--eglot-mode-spec ()
  "Return the `eglot-server-programs' mode specifier for Rust modes.
Ensures every configured mode (including `rustic-mode') advertises
`languageId' `\"rust\"' as required by RustOwl."
  (mapcar (lambda (mode) (list mode :language-id "rust"))
          rustowl-eglot-rust-modes))

;;;###autoload
(defun rustowl-eglot-setup ()
  "Configure Eglot to launch `rust-analyzer' + `rustowl' via `rassumfrassum'.
Registers an entry in `eglot-server-programs' for
`rustowl-eglot-rust-modes' and hooks `rustowl-eglot-mode' into
`eglot-managed-mode-hook'."
  (interactive)
  (let ((modes (rustowl-eglot--eglot-mode-spec))
        (cmd (rustowl-eglot-rass-command)))
    ;; Remove any previous entry registered by `rustowl-eglot-setup'.
    (setq eglot-server-programs
          (cl-remove-if (lambda (entry)
                          (or (equal (car entry) modes)
                              (equal (car entry) rustowl-eglot-rust-modes)))
                        eglot-server-programs))
    (add-to-list 'eglot-server-programs
                 (cons modes cmd)))
  (add-hook 'eglot-managed-mode-hook #'rustowl-eglot--maybe-enable))

(provide 'rustowl-eglot)
;;; rustowl-eglot.el ends here
