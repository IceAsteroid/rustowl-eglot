# rustowl-eglot

Emacs **Eglot** integration for [RustOwl](https://github.com/cordx56/rustowl) — visualize Rust variable lifetimes, ownership moves, and borrows alongside `rust-analyzer` via [rassumfrassum](https://github.com/joaotavora/rassumfrassum).

## Features

- **Built for Eglot** (Emacs 29.1+, using built-in `eglot` and `jsonrpc` with zero external Elisp dependencies).
- **Bundled `rassumfrassum` preset** ([`rassumfrassum/rustowl.py`](rassumfrassum/rustowl.py)) to run `rust-analyzer` and `rustowl` together behind Eglot's single LSP connection:
  - Routes `rustowl/*` requests (`rustowl/cursor`, `rustowl/analyze`) exclusively to `rustowl` without hitting `rust-analyzer`.
  - Preserves empty `{}` params for `rustowl/analyze` (required by `tower-lsp-server` in RustOwl).
  - Excludes `rustowl` from non-streaming diagnostic aggregation so `rust-analyzer` diagnostics are never delayed on Emacs 29/30.
  - Advertises `capabilities.experimental.rustowl = true` and `serverInfo.name = "rust-analyzer+rustowl"`.
- **Full RustOwl v0.4+ and v0.3.x compatibility**:
  - Visualizes all RustOwl v0.4+ lifetime, borrow, move, call, and error highlights (see [Faces](#faces)), with automatic fallback for RustOwl v0.3.x.
  - Gracefully handles RustOwl v0.3.x servers (which analyze on `didSave` and do not implement `rustowl/analyze`) and plain `rust-analyzer` sessions without error spam.
- **Buffer-local timers, overlays, and stale-response protection**:
  - Customizable faces with light and dark theme defaults, plus an optional mode-line analysis status indicator.
  - Attaches RustOwl hover descriptions as overlay `help-echo` tooltips (and optional ElDoc integration).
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

Include `rassumfrassum/rustowl.py` in `:files` so it is preserved in the build directory.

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

### Usage

Open a Rust file in a Cargo workspace and start Eglot (`M-x eglot` or `eglot-ensure`). `rustowl-eglot-mode` activates automatically: rest point on a variable for ~1 second to see ownership/lifetime underlines, and save the buffer to re-run analysis.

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

Each underline style corresponds to a RustOwl ownership/lifetime category and can be customized under `M-x customize-group RET rustowl-eglot`:

| Meaning | Default style | Face |
| --- | --- | --- |
| Live variable | Green solid underline | `rustowl-eglot-lifetime-face` |
| Conditionally initialized | Green wavy underline | `rustowl-eglot-maybe-initialized-face` |
| Immutable borrow | Blue solid underline | `rustowl-eglot-imm-borrow-face` |
| Mutable borrow | Magenta solid underline | `rustowl-eglot-mut-borrow-face` |
| Ownership move | Yellow solid underline | `rustowl-eglot-move-face` |
| Function call | Inherits move face | `rustowl-eglot-call-face` |
| Lifetime error | Red wavy underline | `rustowl-eglot-outlive-face` |
| Borrow conflict | Inherits outlive face | `rustowl-eglot-shared-mut-face` |

## Advanced Configuration

Everything below is optional and not required for standard setups.

- **Install the preset globally**: `rustowl-eglot-setup` already passes the bundled preset path to `rass`. Run `M-x rustowl-eglot-install-rass-preset` (with `C-u` to symlink) only if you want to invoke `rass rustowl` from the shell / `C-u M-x eglot`, or customize a copy in `~/.config/rassumfrassum/rustowl.py` (which `rustowl-eglot` automatically prefers once present).
- **Configure `rust-analyzer`**: Standard `eglot-workspace-configuration` settings are forwarded by `rassumfrassum` unchanged:
  ```elisp
  (setq-default eglot-workspace-configuration
                '(:rust-analyzer (:check (:command "clippy"))))
  ```
- **Compose extra servers**: Set `rustowl-eglot-extra-servers` before calling `(rustowl-eglot-setup)` (e.g. `(setq rustowl-eglot-extra-servers '(("typos-lsp")))`).
- **Override binary paths**: The preset honors `RASS_RUST_ANALYZER` and `RASS_RUSTOWL` environment variables (defaulting to `rust-analyzer` and `rustowl`).
- **Manual `eglot-server-programs`**: If you skip `(rustowl-eglot-setup)`, register `((rust-ts-mode :language-id "rust") (rust-mode :language-id "rust") (rustic-mode :language-id "rust"))` with `(rustowl-eglot-rass-command)` and add `rustowl-eglot--maybe-enable` to `eglot-managed-mode-hook`.

## Development & Testing

```bash
make all
```

To test against a local `rassumfrassum` Git clone instead of an installed package, pass `make all RASS_DIR=/path/to/rassumfrassum`. See [docs/architecture.md](docs/architecture.md) for how RustOwl, `rassumfrassum`, and Eglot interact internally, [CONTRIBUTING.md](CONTRIBUTING.md) for contribution guidelines, and [CHANGELOG.md](CHANGELOG.md) for notable changes.

## License

MPL-2.0
