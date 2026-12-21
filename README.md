# rustowl-eglot

Emacs **Eglot** integration for [RustOwl](https://github.com/cordx56/rustowl) — visualize Rust variable lifetimes, ownership moves, and borrows directly in Emacs alongside `rust-analyzer` via [rassumfrassum](https://github.com/joaotavora/rassumfrassum).

## Features

- **Native Eglot + `jsonrpc` client** (Emacs 29.1+, zero external Elisp dependencies).
- **Bundled `rassumfrassum` preset** ([`rassumfrassum/rustowl.py`](rassumfrassum/rustowl.py)) running `rust-analyzer` and `rustowl` together:
  - Routes `rustowl/*` requests (`rustowl/cursor`, `rustowl/analyze`) exclusively to `rustowl` without hitting `rust-analyzer`.
  - Preserves empty `{}` params for `rustowl/analyze` (required by `tower-lsp-server`).
  - Excludes `rustowl` from non-streaming diagnostic aggregation so `rust-analyzer` diagnostics are never delayed on Emacs 29/30.
  - Advertises `capabilities.experimental.rustowl = true` and `serverInfo.name = "rust-analyzer+rustowl"`.
- **Full RustOwl v0.4+ and v0.3.x compatibility**:
  - Supports `definitely_live`, `maybe_initialized`, `imm_borrow`, `mut_borrow`, `move`, `call`, `outlive`, and `shared_mut`, with automatic fallback to `lifetime` for RustOwl v0.3.x.
  - Gracefully handles RustOwl v0.3.x servers (which analyze on `didSave` and return `-32601` for `rustowl/analyze`) and plain `rust-analyzer` sessions without error spam.
- **Buffer-local timers, overlays, and stale-response protection**:
  - Customizable `defface`s with light and dark theme defaults.
  - Attaches RustOwl's `hover_text` as overlay `help-echo` (and optional ElDoc integration).
  - Runs `rustowl/analyze` on `after-save-hook` *after* Eglot flushes `didChange`/`didSave`.

## Prerequisites

1. **Emacs 29.1+** (Emacs 30+ / 31+ recommended for Eglot's `$streamingDiagnostics` support).
2. **`rust-analyzer`** in `PATH`.
3. **`rustowl`** in `PATH` (see [RustOwl installation](https://github.com/cordx56/rustowl/blob/main/docs/installation.md)).
4. **`rassumfrassum`** (`rass`) in `PATH` (only needed to run `rust-analyzer` and `rustowl` simultaneously):
   ```bash
   pip install rassumfrassum
   ```

## Installation & Quick Start

### `use-package` with `:vc` (Emacs 30+)

`package-vc` clones the full repository (including `rassumfrassum/rustowl.py`), so no `:files` specification is needed. `:rev :newest` tracks the latest commit on the default branch (`:vc` otherwise defaults to `:last-release`):

```elisp
(use-package rustowl-eglot
  :vc (:url "https://github.com/IceAsteroid/rustowl-eglot" :rev :newest)
  :after eglot
  :config
  (rustowl-eglot-setup))
```

On Emacs 29.1+, you can also install via `M-x package-vc-install RET https://github.com/IceAsteroid/rustowl-eglot RET` and configure it with `(use-package rustowl-eglot :after eglot :config (rustowl-eglot-setup))`.

### Local checkout (Emacs 29.1+)

Clone the repository first:

```bash
git clone https://github.com/IceAsteroid/rustowl-eglot.git /path/to/rustowl-eglot
```

Then add it to your Emacs configuration:

```elisp
(use-package rustowl-eglot
  :load-path "/path/to/rustowl-eglot"
  :after eglot
  :config
  (rustowl-eglot-setup))
```

### `elpaca` / `straight.el`

Make sure `rassumfrassum/rustowl.py` is preserved in its subdirectory via `:files` so `rustowl-eglot-bundled-preset-file` can locate it in the build directory.

With `elpaca` (and `elpaca-use-package-mode`):

```elisp
(use-package rustowl-eglot
  :ensure (:host github :repo "IceAsteroid/rustowl-eglot"
           :files ("*.el" ("rassumfrassum" "rassumfrassum/*.py")))
  :after eglot
  :config
  (rustowl-eglot-setup))
```

With `straight.el`:

```elisp
(use-package rustowl-eglot
  :straight (:host github :repo "IceAsteroid/rustowl-eglot"
             :files ("*.el" ("rassumfrassum" "rassumfrassum/*.py")))
  :after eglot
  :config
  (rustowl-eglot-setup))
```

### Installing the `rassumfrassum` preset globally (optional)

`rustowl-eglot-setup` automatically passes the path to the bundled `rassumfrassum/rustowl.py` to `rass`, so no manual copy is required.

If you also want to invoke `rass rustowl` from the command line or `C-u M-x eglot RET rass rustowl RET`, install the preset into `~/.config/rassumfrassum/rustowl.py`:

```elisp
M-x rustowl-eglot-install-rass-preset
```

(Pass a prefix arg `C-u M-x rustowl-eglot-install-rass-preset` to symlink instead of copying.)

### Manual `eglot-server-programs` configuration

If you prefer not to call `(rustowl-eglot-setup)`:

```elisp
(with-eval-after-load 'eglot
  (add-to-list 'eglot-server-programs
               `((rust-ts-mode rust-mode rustic-mode)
                 . ,(rustowl-eglot-rass-command))))

(add-hook 'eglot-managed-mode-hook #'rustowl-eglot--maybe-enable)
```

Or to compose additional servers on top of `rust-analyzer` + `rustowl` (such as `typos-lsp`):

```elisp
(setq rustowl-eglot-extra-servers '(("typos-lsp")))
(rustowl-eglot-setup)
```

### Passing `rust-analyzer` settings via `eglot-workspace-configuration`

`rassumfrassum` forwards `workspace/configuration` and `initializationOptions` to `rust-analyzer` (and supports per-server overrides under a `"rass"` key if needed), so standard Eglot `rust-analyzer` configuration continues to work unchanged:

```elisp
(setq-default eglot-workspace-configuration
              '(:rust-analyzer (:check (:command "clippy"))))
```

### Custom executable paths in the preset

The `rassumfrassum/rustowl.py` preset honors two optional environment variables:

- `RASS_RUST_ANALYZER` — override `rust-analyzer` command (default: `rust-analyzer`).
- `RASS_RUSTOWL` — override `rustowl` command (default: `rustowl`).

## Commands

| Command | Description |
| --- | --- |
| `rustowl-eglot-mode` | Toggle RustOwl overlays and analyze-on-save in the current buffer. |
| `rustowl-eglot-cursor` | Immediately request and display lifetime/borrow overlays at point. |
| `rustowl-eglot-analyze` | Immediately trigger `rustowl/analyze` for the workspace. |
| `rustowl-eglot-clear-overlays` | Clear all RustOwl overlays in the current buffer. |
| `rustowl-eglot-setup` | Register `rass` + RustOwl in `eglot-server-programs` and hook into `eglot-managed-mode-hook`. |
| `rustowl-eglot-install-rass-preset` | Copy (or symlink with `C-u`) `rassumfrassum/rustowl.py` to `~/.config/rassumfrassum/rustowl.py`. |

## Customization

| Variable | Default | Description |
| --- | --- | --- |
| `rustowl-eglot-cursor-timeout` | `1.0` | Idle seconds before requesting overlays at point. |
| `rustowl-eglot-enable-cursor` | `t` | Automatically request overlays on cursor idle. |
| `rustowl-eglot-analyze-on-save` | `t` | Send `rustowl/analyze` on buffer save. |
| `rustowl-eglot-eldoc` | `nil` | Contribute overlay hover text to ElDoc at point. |
| `rustowl-eglot-show-status` | `t` | Show analysis status (`[...]`, `[!]`) in mode-line lighter. |
| `rustowl-eglot-require-capability` | `nil` | Require `experimental.rustowl` capability before sending requests. |
| `rustowl-eglot-rass-program` | `"rass"` | Path or name of the `rassumfrassum` executable. |
| `rustowl-eglot-rass-preset` | `nil` | Explicit preset name or file path (auto-detected when `nil`). |
| `rustowl-eglot-rass-options` | `nil` | Extra flags passed to `rass` before the preset. |
| `rustowl-eglot-extra-servers` | `nil` | Additional server command lists appended via `--`. |

### Faces

All decoration categories have customizable faces under `M-x customize-group RET rustowl-eglot`:

- `rustowl-eglot-lifetime-face` (`definitely_live` / legacy `lifetime`) — green solid underline
- `rustowl-eglot-maybe-initialized-face` (`maybe_initialized`) — green wavy underline
- `rustowl-eglot-imm-borrow-face` (`imm_borrow`) — blue solid underline
- `rustowl-eglot-mut-borrow-face` (`mut_borrow`) — magenta solid underline
- `rustowl-eglot-move-face` (`move`) — yellow solid underline
- `rustowl-eglot-call-face` (`call`) — inherits `rustowl-eglot-move-face`
- `rustowl-eglot-outlive-face` (`outlive`) — red wavy underline
- `rustowl-eglot-shared-mut-face` (`shared_mut`) — inherits `rustowl-eglot-outlive-face`

## Development & Testing

```bash
make compile
make checkdoc
make test-elisp
make test-python RASS_DIR=/path/to/rassumfrassum
make test-e2e RASS_DIR=/path/to/rassumfrassum
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for coding guidelines and AI-assisted contribution disclosure conventions.

## License

MPL-2.0
