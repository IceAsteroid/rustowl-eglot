# Contributing to rustowl-eglot

Thank you for your interest in contributing to `rustowl-eglot`! For an overview of how RustOwl, `rassumfrassum`, and Eglot interact internally, see [docs/architecture.md](docs/architecture.md).

## Development Setup

Prerequisites for running the full test suite:

- GNU Emacs 29.1+ (Emacs 30+ / 31+ recommended)
- Python 3.10+
- [`rassumfrassum`](https://github.com/joaotavora/rassumfrassum) (`pip install rassumfrassum`) for multiplexer and end-to-end tests

## Running Checks

Before opening a pull request, please ensure all checks pass:

```bash
make compile      # Byte-compile rustowl-eglot.el with warnings treated as errors
make checkdoc     # Verify Emacs Lisp docstrings and formatting
make test         # Run ERT unit tests, Python preset tests, and live Eglot E2E test
```

Or run everything at once:

```bash
make all
```

`make test` runs three test suites that can also be invoked individually:

```bash
make test-elisp   # Run ERT unit tests (no rassumfrassum required)
make test-python  # Run Python preset & multiplexer tests
make test-e2e     # Run live Emacs Eglot + rassumfrassum E2E test
```

If `rassumfrassum` is not installed in your active Python environment, you can point `RASS_DIR` at a local Git clone:

```bash
make test RASS_DIR=/path/to/rassumfrassum
```

## Coding Guidelines

- **Emacs Lisp (`rustowl-eglot.el`):**
  - Keep `lexical-binding: t` and maintain compatibility with Emacs 29.1+ built-in `eglot` and `jsonrpc` (zero external Elisp dependencies).
  - Avoid byte-compiler and `checkdoc` warnings.
  - Remember that Emacs `jsonrpc` decodes JSON `false` as `:json-false` (which is truthy in Lisp) and encodes `nil` as `null` rather than `{}`.
  - Add ERT tests in `tests/rustowl-eglot-test.el` for new behavior or bug fixes.
- **Rassumfrassum preset (`rassumfrassum/rustowl.py`):**
  - Keep dependencies limited to the Python 3.10+ standard library and `rassumfrassum` itself.
  - Add or update multiplexer tests in `tests/test_preset.py` (and `tests/e2e_eglot_test.el` when changing client/server interactions).

## AI-Assisted Contributions

AI-assisted contributions are welcome, provided that:

1. **Human review and accountability:** You have reviewed, understood, and tested every change yourself. Do not submit unverified AI-generated patches.
2. **Transparent disclosure in commits:** Please disclose substantial AI assistance in commit trailers:
   - Prefer `Co-Authored-By:` with a safe **`noreply` address** so GitHub does not accidentally link an unrelated user's profile:
     ```text
     Co-Authored-By: Antigravity <noreply@google.com>
     ```
     Avoid generic addresses like `antigravity@google.com` or `gemini@google.com`, which may collide with real GitHub accounts.
   - Alternatively, `Assisted-by: <Tool>` (e.g., `Assisted-by: Antigravity (Gemini)`) is also acceptable.
