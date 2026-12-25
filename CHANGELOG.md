# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Core Emacs Eglot integration (`rustowl-eglot.el`) for Emacs 29.1+ with zero external Elisp dependencies, providing `rustowl-eglot-mode`, `rustowl-eglot-setup`, `rustowl-eglot-cursor`, `rustowl-eglot-analyze`, `rustowl-eglot-clear-overlays`, and `rustowl-eglot-install-rass-preset`.
- Bundled `rassumfrassum` preset (`rassumfrassum/rustowl.py`, `RustOwlLogic`) to run `rust-analyzer` and `rustowl` together behind Eglot's single LSP connection:
  - Routes `rustowl/*` requests exclusively to `rustowl`.
  - Preserves empty `{}` request params for `rustowl/analyze` via `request_server`.
  - Injects `serverInfo.name = "rustowl"` (merged as `"rust-analyzer+rustowl"`) and `capabilities.experimental.rustowl = true`.
  - Excludes `rustowl` from non-streaming push-diagnostic aggregation completion checks so `rust-analyzer` diagnostics are not delayed on non-streaming clients (such as stock Emacs 29/30 with Eglot < 1.20).
  - Supports binary overrides via `RASS_RUST_ANALYZER` and `RASS_RUSTOWL` and extra composed servers via `rustowl-eglot-extra-servers`.
- RustOwl v0.4+ and v0.3.x support: customizable light/dark underline faces for `definitely_live`, `maybe_initialized`, `imm_borrow`, `mut_borrow`, `move`, `call`, `outlive`, and `shared_mut`, automatic v0.3.x `lifetime` fallback, and weak-key caching of `-32601` (`MethodNotFound`) responses for v0.3.x and plain `rust-analyzer` sessions.
- Buffer-local cursor idle timer, stale async response discarding, `help-echo` overlay tooltips, optional ElDoc integration (`rustowl-eglot-eldoc`), mode-line analysis status indicator (`rustowl-eglot-show-status`), and `after-save-hook` (depth 90) `rustowl/analyze` triggering after Eglot flushes `didChange` and `didSave`.
- `rustowl-eglot-overlay-priority` option (default `1`) so RustOwl's colored underlines take precedence over default-priority overlays such as Eglot's symbol highlights (`eglot-highlight-symbol-face`).
- Installation and development documentation (`README.md`, `CONTRIBUTING.md`, `docs/architecture.md`, MPL-2.0 `LICENSE`) and automated test suites (`make all`: byte-compilation, `checkdoc`, ERT unit tests, Python multiplexer tests, and live Eglot end-to-end tests).

### Fixed

- Increased the `initialize` aggregation timeout in `RustOwlLogic` to 20 seconds for `rassumfrassum` 0.3.5 so RustOwl's `cargo metadata` startup does not time out on cold workspaces.
- Cleared expired buffer-local cursor idle timers even when firing while another buffer or the minibuffer is active, so returning to the Rust buffer at the same point re-arms cursor overlays.

[Unreleased]: https://github.com/IceAsteroid/rustowl-eglot/commits/main
