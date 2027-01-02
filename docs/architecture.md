# Architecture & Internals

This document explains how `rustowl-eglot`, **Emacs / Eglot**, **rassumfrassum (`rass`)**, and **RustOwl** work internally and fit together. If you are unfamiliar with how RustOwl or `rassumfrassum` operate under the hood, start from the top and use the [Glossary](#8-glossary) at the end as a quick reference.

## Contents

- [1. Big Picture & Process Topology](#1-big-picture--process-topology)
- [2. How RustOwl Works Internally](#2-how-rustowl-works-internally)
- [3. How `rassumfrassum` Works Internally](#3-how-rassumfrassum-works-internally)
- [4. How `rassumfrassum/rustowl.py` Bridges Them](#4-how-rassumfrassumrustowlpy-bridges-them)
- [5. How Emacs, Eglot, and `rustowl-eglot.el` Fit Together](#5-how-emacs-eglot-and-rustowl-eglotel-fit-together)
- [6. End-to-End Message Flows](#6-end-to-end-message-flows)
- [7. Testing Architecture](#7-testing-architecture)
- [8. Glossary](#8-glossary)

---

## 1. Big Picture & Process Topology

Emacs's built-in LSP client (**Eglot**) attaches **one** LSP server connection (`eglot-lsp-server`) to each managed buffer (one server per language/major-mode group in a project). For Rust development, however, we want two separate LSP servers managing the same Cargo workspace and `.rs` buffers at once:

1. **`rust-analyzer`** — handles standard IDE features (diagnostics, completions, hover, go-to-definition, inlay hints, code actions, formatting).
2. **`rustowl`** — runs a custom `rustc`-backed ownership/lifetime analysis pass and answers custom `rustowl/*` LSP requests (`rustowl/analyze`, `rustowl/cursor`).

To make two (or more) servers look like one to Eglot, `rustowl-eglot` launches **`rassumfrassum` (`rass`)** — an `asyncio` JSON-RPC multiplexer — with the bundled [`rassumfrassum/rustowl.py`](../rassumfrassum/rustowl.py) preset:

```text
+----------------------------------------------------------------------+
| Emacs                                                                |
|                                                                      |
|  Rust buffer (rust-mode / rust-ts-mode / rustic-mode)                |
|   ├── rustowl-eglot-mode   (timers, overlays, analyze-on-save)       |
|   └── eglot-managed-mode   (standard LSP client features)            |
|              │                                                       |
|              ▼                                                       |
|         eglot / jsonrpc    (1 server per buffer / language in proj)  |
+--------------┼───────────────────────────────────────────────────────+
               │  stdin / stdout (JSON-RPC 2.0, Content-Length frames)
               ▼
+----------------------------------------------------------------------+
| rassumfrassum (`rass`) + `rassumfrassum/rustowl.py` (`RustOwlLogic`) |
|   - Routes standard LSP methods to rust-analyzer (primary)           |
|   - Routes `rustowl/*` exclusively to rustowl (secondary)            |
|   - Fans out lifecycle notifications (`didOpen`/`didChange`/...)     |
|   - Merges `initialize` capabilities and `serverInfo`                |
|   - Forwards `$/progress` and remaps server-to-client request IDs    |
+--------------┼────────────────────────────────┼----------------------+
               │ stdio                          │ stdio
               ▼                                ▼
     +-------------------+            +-------------------+
     |   rust-analyzer   |            |      rustowl      |
     |    (primary)      |            |    (secondary)    |
     +-------------------+            +-------------------+
               (plus any optional `rustowl-eglot-extra-servers` via `--`)
```

> **Direct single-server mode:** `rustowl-eglot.el` does not strictly require `rassumfrassum`. If you connect Eglot directly to `rustowl` (without `rust-analyzer`), `rustowl-eglot-mode` still works because `rustowl-eglot-require-capability` defaults to `nil` and all `rustowl/*` requests go over whatever `eglot-current-server` is active.

---

## 2. How RustOwl Works Internally

Unlike `rust-analyzer`, which maintains an incremental in-memory representation of your code, **RustOwl** is built around an actual `rustc` compiler analysis pass exposed over LSP (using `tower-lsp-server`). Several non-obvious behaviors follow directly from that design.

### 2.1 Startup and `didOpen`

- **Workspace discovery (`initialize`):** When RustOwl initializes, it runs `cargo metadata` to discover crates and targets in the workspace. On a cold workspace or large project, this can take several seconds — longer than `rassumfrassum` 0.3.5's default 3-second request aggregation timeout.
- **No `serverInfo`:** RustOwl's `initialize` response omits `serverInfo` and advertises minimal capabilities (`textDocumentSync` with `openClose: true`, `change: 2`, `save: true`, plus workspace folders). It does **not** advertise `diagnosticProvider`, `hoverProvider`, or similar standard IDE capabilities.
- **`languageId` check on `didOpen`:** RustOwl ignores `textDocument/didOpen` unless `textDocument.languageId` is `"rust"`. If a major mode sends another ID (for instance, `rustic-mode` defaults to `"rustic"` in Eglot unless overridden), RustOwl silently ignores the file.

### 2.2 Triggering Analysis (`rustowl/analyze` vs. `didSave`)

RustOwl's analysis trigger changed between v0.3.x and v0.4+:

| RustOwl version | `textDocument/didSave` | `rustowl/analyze` |
| --- | --- | --- |
| **v0.4+** (e.g. v0.4.0) | No-op (does **not** trigger analysis) | Explicit RPC request with `"params": {}` required to start analysis |
| **v0.3.x** | Triggers analysis automatically | Not implemented — returns JSON-RPC `-32601` (`MethodNotFound`) |

Key details of `rustowl/analyze` on **RustOwl v0.4.0**:

1. **Strict empty-object params (`"params": {}`):** RustOwl uses `tower-lsp-server`, which deserializes `rustowl/analyze` parameters into an empty struct (`AnalyzeRequest {}`). The JSON-RPC request **must** include `"params": {}`. Sending `"params": null` or omitting the `"params"` field causes a `-32602` (`Invalid params`) error.
2. **Asynchronous execution:** When `rustowl/analyze` arrives, RustOwl waits ~100 ms (giving `rust-analyzer` a moment to avoid contention), cancels any previously running analysis tasks, replies `{}` to the `rustowl/analyze` request immediately, and runs the actual compiler analysis asynchronously in background tasks per package/target.
3. **Progress notifications (`$/progress`):** If the client advertised `capabilities.window.workDoneProgress`, RustOwl creates progress tokens via server-to-client `window/workDoneProgress/create` requests (UUID v4 string tokens on v0.4.0; incrementing integers on newer upstream `main`) and streams `$/progress` notifications (`kind: "begin"` with `title: "RustOwl"`, `"report"`, and `"end"`).

### 2.3 Querying Lifetimes (`rustowl/cursor`)

To ask for ownership and lifetime spans at the cursor, the client sends:

```json
{
  "jsonrpc": "2.0",
  "id": 42,
  "method": "rustowl/cursor",
  "params": {
    "position": { "line": 10, "character": 8 },
    "document": { "uri": "file:///path/to/src/main.rs" }
  }
}
```

How RustOwl handles `rustowl/cursor`:

- **Reads from disk:** RustOwl reads the **saved file on disk** (`std::fs::read_to_string`) to map `(line, character)` to byte offsets and to map analyzed compiler spans back to line/column ranges. It does **not** analyze unsaved in-memory buffer text.
- **Unicode scalar columns:** RustOwl ignores LSP `positionEncodings` for `rustowl/cursor` and counts `character` columns using Rust `chars()` (Unicode scalar values), not UTF-16 code units. Emacs buffer character offsets (`(- (point) (line-beginning-position))`) also count Unicode scalar values, so `rustowl-eglot.el` sends and maps cursor columns directly rather than using Eglot's UTF-16 conversion helpers.
- **Response shape:**
  ```json
  {
    "is_analyzed": true,
    "status": "finished",
    "decorations": [
      {
        "type": "definitely_live",
        "range": {
          "start": { "line": 10, "character": 4 },
          "end": { "line": 12, "character": 5 }
        },
        "hover_text": "variable `x` definitely lives here",
        "overlapped": false
      }
    ]
  }
  ```
  - `status` is `"analyzing"`, `"finished"`, or `"error"` (v0.3.x may omit `status` and only provide `is_analyzed`).
  - In multi-target workspaces, targets that finish early can already return decorations with `is_analyzed: true` while `status` is still `"analyzing"` for remaining targets.
  - Each decoration carries `overlapped: true | false`; entries with `overlapped: true` are shadowed by a more specific decoration and should not be painted.
- **Decoration types (v0.4+ vs. v0.3.x):**
  - **v0.4+ CFG liveness types:** `definitely_live` (green solid underline), `maybe_initialized` (green wavy underline), plus `imm_borrow`, `mut_borrow`, `move`, `call`, `outlive`, and `shared_mut`. v0.4+ may also still emit legacy `lifetime` entries alongside CFG liveness entries.
  - **v0.3.x:** emits `lifetime` instead of `definitely_live` / `maybe_initialized`.

### 2.4 Buffer Edits (`textDocument/didChange`)

When RustOwl receives `textDocument/didChange`:

1. It aborts any currently running analysis tasks (emitting `$/progress` `end` for cancelled tokens).
2. It clears its cached `analyzed` data **workspace-wide**.
3. Subsequent `rustowl/cursor` calls return `status: "error"`, `is_analyzed: false`, `decorations: []` until the file is saved and re-analyzed.

Taken together with §2.3 (disk-backed `rustowl/cursor`) and Eglot's deferred `didChange` timer (§5.1), this produces two important timing windows for unsaved edits:

- **Before Eglot flushes `didChange`** (~0.5 s by default): RustOwl still holds its previous disk-based analysis, so a `rustowl/cursor` query against an edited buffer computes ranges against the older file on disk.
- **After Eglot flushes `didChange`**: RustOwl wipes its cache workspace-wide and answers `rustowl/cursor` with `status: "error"` until the file is saved and re-analyzed.

### 2.5 Diagnostics

RustOwl never sends `textDocument/publishDiagnostics` and does not advertise `diagnosticProvider`. That matters whenever a multiplexer tries to wait for "all servers" to publish diagnostics.

---

## 3. How `rassumfrassum` Works Internally

`rassumfrassum` (`rass`) is a lightweight Python `asyncio` LSP multiplexer. Understanding four pieces of its internals (`main.py`, `preset.py`, `rassum.py`, and `frassum.py`) makes `rassumfrassum/rustowl.py` completely transparent.

### 3.1 CLI, Presets, and Server Roles (`main.py`, `preset.py`)

When Eglot runs a command like:

```text
rass /path/to/rassumfrassum/rustowl.py [-- extra-server args...]
```

1. `main.py` splits arguments on `--`. Everything before the first `--` holds `rass` flags and an optional preset argument; each `-- ...` segment appends an extra server command.
2. `preset.py` resolves the preset:
   - If the preset argument contains `/`, `rass` loads that Python file directly via `importlib.util`.
   - Otherwise it searches `$XDG_CONFIG_HOME/rassumfrassum/`, `~/.config/rassumfrassum/`, `~/.rassumfrassum/`, and finally `rassumfrassum`'s own built-in presets.
3. The preset exports `servers()` (returning `list[list[str]]`) and optionally `logic_class()` (returning a subclass of `LspLogic`). Extra `--` servers are appended after `servers()`.
4. **Primary vs. secondary servers:** `rass` launches each command as an `InferiorProcess` subprocess with piped `stdin`/`stdout`/`stderr`. The **first** server (`servers[0]`, here `rust-analyzer`) is `LspLogic.primary`; all remaining servers (`rustowl`, plus any extra servers) are secondaries. By default, server names are derived from the executable basename, with `#<index>` appended for secondaries (`rustowl#1`), until overridden by `serverInfo.name` in the `initialize` response.

### 3.2 Message Loop & Concurrency Model (`rassum.py`)

`run_multiplexer()` runs concurrent `asyncio` tasks:

- **`handle_client_messages()`** — reads JSON-RPC messages from Eglot (`stdin`):
  - **Client notifications** (`id` is `None`, e.g. `didOpen`, `didChange`, `didSave`): `await`ed **sequentially** via `logic.on_client_notification(...)`. Because `handle_client_messages()` does not read the next client message until the current notification finishes writing to child servers, this preserves strict ordering across `didChange` → `didSave` → `rustowl/analyze`.
  - **`$/cancelRequest`**: intercepted directly by `rassum.py`, removing the request from `inflight_requests` (so late replies are dropped) and forwarding cancellation to the targeted child servers.
  - **Client requests** (`id` and `method` both present, e.g. `initialize`, `textDocument/hover`, `rustowl/analyze`, `rustowl/cursor`): recorded immediately in `inflight_requests` and dispatched in a spawned `asyncio.create_task(handle_client_request(...))` so a slow request does not block subsequent client messages.
  - **Client responses** (`method` is `None`): matched either against `rass`-originated client requests (`rass_client_request_mapping`) or against remapped server-to-client requests (`server_request_mapping`), remapping the `id` back to the originating child server's original ID before forwarding.
- **`handle_server_messages(proc)`** (one task per child server) — reads from that server's `stdout`:
  - **Server-to-client requests** (both `method` and `id`, e.g. `window/workDoneProgress/create`, `client/registerCapability`, `workspace/configuration`): `rassum.py` allocates a unique remapped integer `id` (`next_remapped_id`), records `(original_id, proc, method, params)` in `server_request_mapping`, and forwards the request to Eglot. That prevents ID collisions between `rust-analyzer` and `rustowl`.
  - **Server notifications** (`method` present, no `id`, e.g. `$/progress`, `textDocument/publishDiagnostics`): passed to `logic.on_server_notification(...)`. Everything except `publishDiagnostics` is forwarded verbatim to Eglot via `notify_client()`.
  - **Server responses** (`method` is `None`): either resolves a `rass`-originated `request_server()` future (`rass_request_mapping`) or feeds client-request forwarding/aggregation.
  - **Unexpected exit:** if either child server closes `stdout` while `shutting_down` is `False`, `rassum.py` raises `RuntimeError` and shuts down the multiplexer.

### 3.3 The Falsy `params` Quirk in `rassum.py`

In `rassum.py`'s normal client-request forwarding path (`handle_client_request`), a routed request is constructed like this:

```python
msg = {
    "jsonrpc": "2.0",
    "id": req_id,
    "method": method,
}
if server_params:
    msg['params'] = server_params
```

Because an empty dict `{}` is **falsy** in Python (`bool({}) == False`), `if server_params:` **drops `"params"` entirely** from the forwarded message!

By contrast, `request_server(server, method, payload)` (the helper callback passed into `LspLogic.__init__`) unconditionally writes:

```python
message = {
    "jsonrpc": "2.0",
    "id": rass_req_id,
    "method": method,
    "params": payload,
}
```

It always preserves `"params": {}`. This is the exact reason `RustOwlLogic` uses `request_server()` + `DirectResponse` for empty-params `rustowl/*` requests.

### 3.4 Routing, Merging, Document Sync, and Diagnostics (`frassum.py`)

`LspLogic` provides the default LSP multiplexing rules:

- **Request routing (`on_client_request`):**
  - `initialize` and `shutdown` fan out to **all** servers. During `initialize`, `frassum.py` also rewrites `capabilities.general.positionEncodings` to `['utf-16']` so standard LSP servers agree on UTF-16 offsets with `rass`'s document mirror.
  - Capability-indexed requests (`codeAction`, `definition`, `typeDefinition`, `implementation`, `declaration`, `references`, `completion`, `diagnostic`, `rename`, `formatting`, `rangeFormatting`, `documentSymbol`) route only to servers advertising the matching capability.
  - **Default fallback:** all remaining methods — including `textDocument/hover`, `inlayHint`, `semanticTokens`, and (without custom logic) `rustowl/*` — route to `[servers[0]]`, the **primary** server (`rust-analyzer`).
- **Response aggregation (`on_server_response` + `process_responses`):**
  - When a request goes to only one server, its response is forwarded straight through.
  - When a request fans out to multiple servers (like `initialize`), the **first** server response starts an aggregation timer of `logic.get_aggregation_timeout_ms(method)` (default `3000` ms in `rass` 0.3.5). `rassum.py` waits until all target servers respond **or** that countdown expires, then calls `process_responses(method, items)` to merge payloads (`capabilities` deep-merged, `serverInfo.name` joined with `+` as `"<primary>+<secondary>"`). Because `rust-analyzer` replies to `initialize` almost immediately while `rustowl` runs `cargo metadata`, the 3000 ms countdown can expire before `rustowl` finishes unless overridden.
- **Document mirror & `didChange` translation (`on_client_notification` / `_forward_did_change`):**
  - `frassum.py` maintains an in-memory `LspDocument` mirror per open URI (`text`, `docver`, diagnostic state).
  - On `didChange`, each child server receives edits matching its advertised `textDocumentSync.change` kind: full-sync (`1`) servers receive the reconstructed full text, while incremental (`2`) servers (both `rust-analyzer` and `rustowl`) receive ranged changes verbatim (or a line-based diff if the client sent a range-less full replacement).
- **Diagnostics — streaming vs. non-streaming mode:**
  - In `rass` 0.3.5, `opts.stream_diagnostics` defaults to `False` on the CLI, unless `--stream-diagnostics` is passed **or** the client advertises `capabilities.textDocument.$streamingDiagnostics` during `initialize` — which **Eglot 1.20+** (bundled in **Emacs 31+**, or installed from GNU ELPA on Emacs 29/30) does, causing `frassum.py` to set `self.opts.stream_diagnostics = True` unconditionally.
  - **Streaming mode (Eglot 1.20+ / Emacs 31+):** `rass` advertises `$streamingDiagnosticsProvider: true` and immediately converts each server's `textDocument/publishDiagnostics` (and pulled `textDocument/diagnostic` responses) into `$/streamDiagnostics` notifications tagged with `token = f"{source.name}-{id(source)}"` — no cross-server waiting occurs.
  - **Non-streaming mode (clients without `$streamingDiagnostics`, such as stock Emacs 29/30 Eglot < 1.20):** `frassum.py` collects `textDocument/publishDiagnostics` in `state.inflight_pushes` and waits until `_pushdiags_complete(state)` sees every server in `self.servers` accounted for (via push or pull), **or** until the `1000` ms `publishDiagnostics` aggregation timeout fires.

---

## 4. How `rassumfrassum/rustowl.py` Bridges Them

[`rassumfrassum/rustowl.py`](../rassumfrassum/rustowl.py) defines `servers()`, `logic_class()`, and `RustOwlLogic(LspLogic)`. Each override directly addresses one specific interaction quirk from Sections 2 and 3:

| `RustOwlLogic` method | Problem it solves | How it works |
| --- | --- | --- |
| `__init__` + `_is_rustowl_server` | Identifying which child server is RustOwl even when `RASS_RUSTOWL` points to a wrapper or custom binary name. | Matches `'rustowl'` in `server.name.lower()`, or compares the `name` prefix before `#` against the basename of `RASS_RUSTOWL` (default `rustowl`). |
| `on_client_request` | 1. Default `LspLogic` would route unknown `rustowl/*` methods to `rust-analyzer`.<br>2. Default forwarding drops falsy `{}` params, breaking `rustowl/analyze` under `tower-lsp-server`. | Intercepts any `method.startswith('rustowl/')`. Returns `[]` if no RustOwl server is present (causing `rassum.py` to reply with `-32601`, which `rustowl-eglot.el` caches silently). When `not params` (e.g. `{}` or `None`), calls `await self.request_server(self.rustowl, method, payload)` so `"params": {}` is preserved on the wire, and returns `DirectResponse(payload=response, is_error=is_error)`. Non-empty params (like `rustowl/cursor`) return `[self.rustowl]`. |
| `on_server_response` | Real RustOwl omits `serverInfo` in its `initialize` reply, so merged `serverInfo.name` would stay `"rust-analyzer"`. | On a successful `initialize` reply from `self.rustowl`, injects `payload['serverInfo'] = {'name': 'rustowl'}` before `super().on_server_response(...)` reads it, resulting in `"rust-analyzer+rustowl"`. |
| `process_responses` | Eglot clients may want to check whether RustOwl actually initialized successfully behind the multiplexer. | On a successful merged `initialize` response where `self.rustowl` succeeded, sets `capabilities.experimental.rustowl = True` (preserving any existing `rust-analyzer` experimental capabilities). |
| `get_aggregation_timeout_ms` | `rass` 0.3.5 defaults to a 3000 ms aggregation timeout starting when `rust-analyzer` responds first, which can expire while RustOwl runs `cargo metadata` on a cold workspace. | Returns `getattr(self.opts, 'initialize_timeout_ms', 20000)` (20 s) when `method == 'initialize'`, delegating all other methods to `super()`. |
| `_pushdiags_complete` | In non-streaming mode (clients without `$streamingDiagnostics`, such as stock Emacs 29/30 Eglot < 1.20), `frassum.py` waits for every server to publish diagnostics, causing a 1000 ms stall because RustOwl never publishes diagnostics. | Builds `expected = set(self.servers.keys())`, removes `id(self.rustowl)`, and marks push aggregation complete as soon as all remaining servers (`rust-analyzer`, plus any extra diagnostic servers) have responded. |

Binary paths default to `rust-analyzer` and `rustowl`, overridable via shell-split `RASS_RUST_ANALYZER` and `RASS_RUSTOWL` environment variables.

---

## 5. How Emacs, Eglot, and `rustowl-eglot.el` Fit Together

### 5.1 Emacs & Eglot Mechanics That Matter

1. **`eglot-server-programs` and `:language-id "rust"`:**
   `rustowl-eglot--eglot-mode-spec` wraps every mode in `rustowl-eglot-rust-modes` (`rust-mode`, `rust-ts-mode`, `rustic-mode`) as `(MODE :language-id "rust")` when registering in `eglot-server-programs`. That guarantees `textDocument/didOpen` always carries `"languageId": "rust"` even in `rustic-mode`.
2. **Deferred `didChange` and `after-save-hook` depth ordering:**
   - Eglot's `eglot--after-change` buffers edits in `eglot--recent-changes` and flushes `textDocument/didChange` on an idle timer (`eglot-send-changes-idle-time`, default `0.5` s; Emacs evaluates equal-delay idle timers in LIFO order).
   - Eglot registers `eglot--signal-textDocument/didSave` on buffer-local `after-save-hook` at default depth `0`. Inside that function, Eglot explicitly calls `(eglot--signal-textDocument/didChange)` **before** sending `textDocument/didSave`.
   - `rustowl-eglot-mode` registers `rustowl-eglot--analyze-request` on buffer-local `after-save-hook` at **depth `90`**, guaranteeing the wire order `textDocument/didChange` → `textDocument/didSave` → `rustowl/analyze`. If `rustowl/analyze` ran before Eglot flushed a pending `didChange` (for example, when saving within 0.5 s of typing), the trailing `didChange` would arrive right after `rustowl/analyze` and immediately cancel the new analysis and wipe RustOwl's cache (§2.4).
3. **`jsonrpc` encoding and decoding quirks:**
   - JSON `false` decodes to the Elisp symbol `:json-false`, which is **truthy** in Lisp conditionals (`(if :json-false ...)` takes the true branch). `rustowl-eglot--json-true-p` strictly checks `(eq value t)` so `:overlapped :json-false` is not misread as overlapped.
   - Elisp `nil` encodes to JSON `null`, not `{}`. `rustowl-eglot--analyze-request` passes `(make-hash-table)` so `jsonrpc` encodes `"params": {}`.
4. **Idle timers vs. wall-clock timers:**
   - `run-with-idle-timer` activates an idle timer with `dont-wait = t` (`timer-activate-when-idle`). That works well when armed from `post-command-hook` (immediately after user input, idle time is ~0), because it fires after `rustowl-eglot-cursor-timeout` seconds of inactivity.
   - By contrast, calling `run-with-idle-timer` from an asynchronous callback when Emacs has *already* been idle longer than the timeout fires immediately; wall-clock delays from async callbacks require `run-with-timer`.
5. **Async callback buffer context:**
   - `jsonrpc-async-request` callbacks execute from the LSP process filter, where `(current-buffer)` may be a process or temporary buffer even while `(window-buffer (selected-window))` is still the user's Rust buffer. Callbacks therefore capture `buf` lexically, verify `(buffer-live-p buf)`, and switch via `(with-current-buffer buf ...)`.
6. **Overlay priority:**
   - Eglot's symbol highlights (`eglot-highlight-symbol-face`) create overlays with default priority (`nil`) covering the identifier token. In themes that underline symbol highlights (e.g. `modus-themes`), those narrower overlays can obscure RustOwl's colored underlines on the identifier itself.
   - `rustowl-eglot--make-overlay` sets `'priority rustowl-eglot-overlay-priority` (default `1`) so RustOwl overlays win over default-priority overlays.

### 5.2 `rustowl-eglot.el` Component Walkthrough

- **Setup & preset resolution (`rustowl-eglot-setup`, `rustowl-eglot-rass-command`, `rustowl-eglot--resolve-preset`):**
  - `rustowl-eglot--resolve-preset` picks the preset in priority order:
    1. Explicit `rustowl-eglot-rass-preset` if non-nil.
    2. `"rustowl"` if a user-installed `rustowl.py` exists in `$XDG_CONFIG_HOME/rassumfrassum/`, `~/.config/rassumfrassum/`, or `~/.rassumfrassum/`.
    3. Absolute path to the bundled `rassumfrassum/rustowl.py` (`rustowl-eglot-bundled-preset-file`).
  - `rustowl-eglot-setup` idempotently registers `rustowl-eglot-rass-command` in `eglot-server-programs` and adds `rustowl-eglot--maybe-enable` to `eglot-managed-mode-hook` so `rustowl-eglot-mode` turns on/off automatically with Eglot in Rust buffers.
- **Cursor idle loop & stale-response protection:**
  - `rustowl-eglot--post-command` (on buffer-local `post-command-hook`) watches `(point)`, `buffer-chars-modified-tick`, and the "no overlays and no active timer" state. Whenever any changes (except right after an explicit `M-x rustowl-eglot-cursor`), it calls `rustowl-eglot--reset-cursor-timer`.
  - `rustowl-eglot--reset-cursor-timer` cancels any pending `rustowl-eglot--cursor-timer`, increments buffer-local `rustowl-eglot--request-id`, clears existing overlays, records `rustowl-eglot--last-point` and `rustowl-eglot--last-tick`, and arms a one-shot idle timer (`rustowl-eglot--cursor-call-in`).
  - When `rustowl-eglot--cursor-call-in` fires, it **always** clears `rustowl-eglot--cursor-timer` for live buffers first — even if another buffer or the minibuffer is active — so returning to the Rust buffer at the same point allows `post-command-hook` to re-arm the timer. If the Rust buffer is active, it invokes `rustowl-eglot-cursor`.
  - `rustowl-eglot--send-cursor` increments `rustowl-eglot--request-id` and captures `(req-id, pt, tick)`. When the async reply arrives, `rustowl-eglot--apply-response` runs **only** if `req-id`, `(point)`, and `(buffer-chars-modified-tick)` all still match and `rustowl-eglot-mode` (or interactive invocation) still holds.
- **Overlay rendering & v0.4+/v0.3.x compatibility (`rustowl-eglot--apply-response`):**
  - Updates `rustowl-eglot--status` from `:status` and refreshes the mode-line lighter (`rustowl-eglot--lighter`: ` RustOwl[...]`, ` RustOwl[!]`, or ` RustOwl`).
  - Inspects whether `:decorations` includes v0.4+ CFG liveness types (`definitely_live` or `maybe_initialized`). Only when none are present does `rustowl-eglot--face-for-type` fall back to mapping legacy `"lifetime"` to `rustowl-eglot-lifetime-face`.
  - Skips entries where `(rustowl-eglot--json-true-p (plist-get deco :overlapped))` is non-nil.
  - Converts 0-based `(line, character)` coordinates via `rustowl-eglot--line-col-to-pos` (widening around narrowing and clamping out-of-range coordinates safely), creating overlays with `help-echo` tooltips and optional ElDoc integration (`rustowl-eglot-eldoc-function`).
- **Graceful server degradation & buffer teardown:**
  - `rustowl-eglot--unsupported-cursor-servers` and `rustowl-eglot--unsupported-analyze-servers` are **weak-key** hash tables (`:test #'eq :weakness 'key`) keyed by the Eglot server object.
  - If a server returns `-32601` (`MethodNotFound`) for `rustowl/analyze` (RustOwl v0.3.x or plain `rust-analyzer`) or `rustowl/cursor` (plain `rust-analyzer`), that server is cached and future automatic requests are skipped silently without leaking memory after Eglot disconnects.
  - `rustowl-eglot--cleanup` runs on `kill-buffer-hook`, `change-major-mode-hook`, and mode disable to cancel pending timers, invalidate in-flight `rustowl-eglot--request-id` callbacks, clear overlays, and reset buffer-local state.

---

## 6. End-to-End Message Flows

### 6.1 Session Startup (`M-x eglot`)

```text
Emacs / Eglot              rass (RustOwlLogic)          rust-analyzer        rustowl
     │                             │                          │                 │
     ├── initialize ──────────────►├── initialize ───────────►│                 │
     │                             ├── initialize ─────────────────────────────►│ (cargo metadata)
     │                             │◄─ result (caps, name) ───┤                 │
     │                             │◄─ result (caps, no name) ──────────────────┤
     │                             │  [inject serverInfo="rustowl",             │
     │                             │   experimental.rustowl=true;               │
     │                             │   20s aggregation timeout]                 │
     │◄─ merged initialize ────────┤                          │                 │
     ├── initialized ─────────────►├── initialized ──────────►│                 │
     │                             ├── initialized ────────────────────────────►│
     ├── didOpen (lang="rust") ───►├── didOpen ──────────────►│                 │
     │                             ├── didOpen ────────────────────────────────►│
     │                             │◄─ publishDiagnostics ────┤                 │
     │◄─ diagnostics (no 1s stall) ┤  [streaming OR _pushdiags_complete skips   │
     │                             │   rustowl]                                 │
```

### 6.2 Cursor Idle → Lifetime Overlays

```text
Emacs (rustowl-eglot)      rass (RustOwlLogic)          rust-analyzer        rustowl
     │                             │                          │                 │
  [post-command-hook               │                          │                 │
   arms idle timer]                │                          │                 │
  [1.0s idle elapses]              │                          │                 │
     ├── rustowl/cursor ──────────►│  [method.startswith("rustowl/"),           │
     │   {position, document}      │   non-empty params -> [self.rustowl]]      │
     │                             ├── rustowl/cursor ─────────────────────────►│ (reads file
     │                             │                          (not contacted)   │  from disk)
     │                             │◄─ {is_analyzed, status, decorations} ──────┤
     │◄─ response ─────────────────┤                          │                 │
  [verify req-id, point, tick;     │                          │                 │
   skip overlapped=t;              │                          │                 │
   paint priority-1 overlays]      │                          │                 │
```

### 6.3 Save Buffer → Re-Analysis (`C-x C-s`)

```text
Emacs (Eglot + rustowl-eglot)   rass (RustOwlLogic)     rust-analyzer        rustowl
     │                                  │                     │                 │
  [after-save-hook depth 0:             │                     │                 │
   eglot--signal-textDocument/didSave]  │                     │                 │
     ├── textDocument/didChange ───────►├── didChange ───────►│                 │
     │   (if edits were pending)        ├── didChange ─────────────────────────►│ (drops cache)
     ├── textDocument/didSave ─────────►├── didSave ─────────►│                 │
     │                                  ├── didSave ───────────────────────────►│ (v0.4 no-op;
     │                                  │                     │                 │  v0.3 analyzes)
  [after-save-hook depth 90:            │                     │                 │
   rustowl-eglot--analyze-request]      │                     │                 │
     ├── rustowl/analyze (params: {}) ─►│  [empty params ->   │                 │
     │                                  │   request_server()  │                 │
     │                                  │   preserves {}]     │                 │
     │                                  ├── rustowl/analyze ({}) ──────────────►│ (waits ~100ms,
     │                                  │                     (not contacted)   │  spawns cargo
     │                                  │◄─ result: {} ─────────────────────────┤  analysis)
     │◄─ DirectResponse({}) ────────────┤                     │                 │
  [mode-line -> " RustOwl[...]"]        │                     │                 │
     │                                  │◄─ window/workDoneProgress/create ─────┤
     │◄─ (remapped id) create ──────────┤                     │                 │
     ├── result: null ─────────────────►├── (original id) ─────────────────────►│
     │◄─ $/progress (begin/report/end) ─┤◄─ $/progress ─────────────────────────┤
```

---

## 7. Testing Architecture

The repository verifies every layer in [`Makefile`](../Makefile) without requiring a full Rust compiler toolchain during test runs:

1. **Emacs Lisp unit tests (`make test-elisp`, [`tests/rustowl-eglot-test.el`](../tests/rustowl-eglot-test.el)):**
   Runs in `emacs -Q --batch` with ERT and requires no `rassumfrassum` or Rust binaries. Covers coordinate conversions, `:json-false` handling, v0.4+ vs. v0.3.x decoration mapping, stale-response discarding, `-32601` weak-hash caching, empty hash-table `{}` encoding, hook depth ordering, inactive-buffer timer reset, overlay priority, ElDoc, and preset installation.
2. **Multiplexer & preset integration tests (`make test-python`, [`tests/test_preset.py`](../tests/test_preset.py)):**
   Spawns real `python3 -m rassumfrassum` with [`rassumfrassum/rustowl.py`](../rassumfrassum/rustowl.py) backed by lightweight mock Python `rust-analyzer` and `rustowl` stdio LSP servers. Verifies `initialize` merging, immediate non-streaming `publishDiagnostics` (no 1000 ms stall), `textDocument/hover` routing to `rust-analyzer`, `rustowl/analyze` `{}` preservation, `rustowl/cursor` routing to `rustowl`, and v0.3.x `-32601` error propagation.
3. **Live Eglot end-to-end test (`make test-e2e`, [`tests/e2e_eglot_test.el`](../tests/e2e_eglot_test.el)):**
   Spawns real Emacs Eglot connected to real `rassumfrassum` + `rassumfrassum/rustowl.py` + the mock servers to exercise the entire JSON-RPC, capability, overlay, analyze, and `rust-analyzer` hover pipeline together.

---

## 8. Glossary

- **`$/progress` (Work-Done Progress)** — Standard LSP server-to-client notification stream (`kind`: `"begin"`, `"report"`, `"end"`) reporting background work. A server first requests a token via `window/workDoneProgress/create` (when the client advertises `capabilities.window.workDoneProgress`). RustOwl uses `title: "RustOwl"` for its per-target analysis progress; `rassumfrassum` remaps the `create` request ID and forwards `$/progress` notifications verbatim.
- **`$/streamDiagnostics`** — Custom non-blocking diagnostic notification used between `rassumfrassum` and modern Eglot (**Eglot 1.20+**, bundled in **Emacs 31+** or available via GNU ELPA on Emacs 29/30). When Eglot advertises `$streamingDiagnostics` during `initialize`, `rass` streams each server's diagnostics immediately with a per-server `token` instead of waiting to aggregate `textDocument/publishDiagnostics` across all servers.
- **`after-save-hook` depth** — Numeric priority argument (`-100` to `100`, default `0`) passed to `add-hook` controlling execution order. Eglot registers `eglot--signal-textDocument/didSave` at depth `0`; `rustowl-eglot` hooks at depth `90` so `didChange` and `didSave` are always sent before `rustowl/analyze`.
- **CFG liveness (`definitely_live`, `maybe_initialized`) vs. legacy `lifetime`** — RustOwl v0.4+ uses control-flow-graph (CFG) liveness analysis to distinguish spans where a variable is definitely live (`definitely_live`, solid green underline) from conditionally initialized spans (`maybe_initialized`, wavy green underline). RustOwl v0.3.x emitted only `"lifetime"`.
- **`DirectResponse`** — A `rassumfrassum.frassum` dataclass returned by `LspLogic.on_client_request` (or `on_server_request`) to reply immediately without going through `rassum.py`'s default request-forwarding path. `RustOwlLogic` uses it together with `request_server()` so `rustowl/analyze` preserves `"params": {}`.
- **Eglot (`eglot-lsp-server`, `eglot-server-programs`, `eglot-managed-mode`)** — Emacs's built-in LSP client (since Emacs 29.1). `eglot-server-programs` maps major modes to server commands; `eglot-managed-mode` is the buffer-local minor mode active in managed buffers; `eglot-lsp-server` is the JSON-RPC connection object managing a language/major-mode group in a project (one active server per managed buffer).
- **Idle timer (`run-with-idle-timer`) vs. wall-clock timer (`run-with-timer`)** — An idle timer runs after Emacs has been continuously idle (no user input) for `N` seconds; if scheduled while Emacs is *already* idle for at least `N` seconds, `run-with-idle-timer` fires immediately (`dont-wait = t`). A wall-clock timer (`run-with-timer`) always waits `N` seconds of real time regardless of user input or prior idle duration.
- **`:json-false`** — The Lisp keyword Emacs's `jsonrpc` (via `json-parse-buffer`) uses to decode JSON `false`. Because every non-`nil` value is truthy in Emacs Lisp, checking JSON booleans requires `(eq value t)` rather than plain truthiness.
- **`languageId`** — String field in `textDocument/didOpen` identifying a document's language (e.g. `"rust"`). RustOwl ignores opened documents whose `languageId` is not `"rust"`.
- **`LspLogic`** — Base Python class in `rassumfrassum/frassum.py` implementing default LSP message routing, document mirroring, capability merging, and diagnostic aggregation. Custom presets subclass it (here, `RustOwlLogic`) to override behavior for specific servers.
- **MethodNotFound (`-32601`)** — Standard JSON-RPC 2.0 error code returned when a server does not implement a requested method (for example, RustOwl v0.3.x receiving `rustowl/analyze`, or plain `rust-analyzer` receiving `rustowl/cursor`). `rustowl-eglot` caches `-32601` per server in weak-key hash tables to avoid repeated errors.
- **Overlay & overlay priority** — An Emacs buffer annotation (`make-overlay`) attaching visual properties (`face`, `help-echo`) to a `[start, end)` region without modifying buffer text. When multiple overlays cover the same characters, higher numeric `priority` wins; `rustowl-eglot-overlay-priority` defaults to `1` so RustOwl underlines win over Eglot's default-priority (`nil`) symbol highlights.
- **Preset (`rassumfrassum` preset)** — A Python module loaded by `rass` (by name from XDG config directories or by file path) exporting `servers()` and optionally `logic_class()`. This repository bundles [`rassumfrassum/rustowl.py`](../rassumfrassum/rustowl.py).
- **Primary vs. secondary server** — In `rassumfrassum`, the first server returned by `servers()` (`rust-analyzer`) is `primary` and receives unrecognized single-server LSP requests by default. Additional servers (`rustowl`, plus any `--` extra servers) are secondaries that participate in broadcast notifications (`didOpen`/`didChange`/`didSave`), capability-matched requests, or custom `LspLogic` routes.
- **`rassumfrassum` (`rass`)** — A Python `asyncio` LSP multiplexer that presents multiple stdio LSP servers as one endpoint to single-connection clients such as Eglot.
- **`request_server`** — Async callback provided by `rassum.py` to `LspLogic` (`await self.request_server(server, method, payload)`) that sends a `rass`-originated JSON-RPC request to one child server and awaits its `(is_error, response)` tuple. Unlike `rassum.py`'s default forwarding path, it always includes `"params": payload` even when `payload` is `{}`.
- **`rustowl/analyze`** — Custom LSP request introduced in RustOwl v0.4+ that triggers asynchronous compiler analysis for the workspace. Must carry `"params": {}` (encoded from `(make-hash-table)` in Elisp and preserved via `request_server()` in `RustOwlLogic`).
- **`rustowl/cursor`** — Custom LSP request querying RustOwl for ownership, borrow, move, and lifetime decorations at a `(line, character)` position in a `file://` document. Reads the saved file from disk and returns `{is_analyzed, status, decorations}`.
- **`textDocument/didOpen`, `didChange`, `didSave`** — Standard LSP document-synchronization notifications sent from client to server. `rassumfrassum` forwards them to all child servers (translating `didChange` according to each server's `textDocumentSync` kind). In RustOwl v0.4+, `didOpen` requires `languageId: "rust"`, `didChange` aborts in-flight analysis and clears cached analysis workspace-wide, and `didSave` is a no-op.
- **`tower-lsp-server`** — The Rust LSP framework used by RustOwl to handle JSON-RPC framing and parameter deserialization. Its strict deserialization of `AnalyzeRequest {}` requires `rustowl/analyze` requests to include `"params": {}`.
