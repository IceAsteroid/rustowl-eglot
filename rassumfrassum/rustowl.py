"""Rassumfrassum preset for rust-analyzer + RustOwl.

Launches ``rust-analyzer`` as the primary LSP server and ``rustowl`` as a
secondary LSP server, using ``RustOwlLogic`` to:

1. Route all ``rustowl/*`` requests (``rustowl/cursor``, ``rustowl/analyze``,
   etc.) exclusively to ``rustowl`` so ``rust-analyzer`` never receives them.
2. Preserve empty ``{}`` request params (notably for ``rustowl/analyze``),
   working around ``rassumfrassum`` omitting falsy ``params`` dicts in its
   default forwarding path.
3. Advertise ``capabilities.experimental.rustowl = true`` and include
   ``rustowl`` in merged ``serverInfo.name`` after initialization.
4. Exclude ``rustowl`` from push-diagnostic aggregation completion checks so
   non-streaming clients do not stall waiting for diagnostics that ``rustowl``
   never publishes.

Environment overrides:
- ``RASS_RUST_ANALYZER``: custom command for rust-analyzer (default: ``rust-analyzer``)
- ``RASS_RUSTOWL``: custom command for rustowl (default: ``rustowl``)
"""

import os
import shlex
import shutil
from typing import cast

from rassumfrassum.frassum import DirectResponse, LspDocument, LspLogic, PayloadItem, Server
from rassumfrassum.json import JSON
from rassumfrassum.util import warn


def _server_cmd(env_var: str, default: list[str]) -> list[str]:
    """Return command argv from ENV_VAR (shell-split) or DEFAULT."""
    if value := os.environ.get(env_var):
        parsed = shlex.split(value)
        if parsed:
            return parsed
    return list(default)


def _rustowl_executable_basename() -> str:
    """Return the configured RustOwl executable basename."""
    return os.path.basename(_server_cmd('RASS_RUSTOWL', ['rustowl'])[0])


def _is_rustowl_server(server: Server) -> bool:
    """Return True if SERVER appears to be the RustOwl LSP server."""
    name_lower = server.name.lower()
    if 'rustowl' in name_lower:
        return True
    configured = _rustowl_executable_basename().lower()
    base = name_lower.split('#', 1)[0]
    return bool(configured) and base == configured


class RustOwlLogic(LspLogic):
    """Custom rassumfrassum routing logic for rust-analyzer + RustOwl."""

    def __init__(self, servers: list[Server], *args):
        super().__init__(servers, *args)
        self.rustowl: Server | None = next(
            (s for s in servers if _is_rustowl_server(s)),
            None,
        )
        if self.rustowl is None:
            warn(
                "RustOwlLogic could not identify a 'rustowl' server among: "
                + ", ".join(s.name for s in servers)
            )

    async def on_client_request(
        self, method: str, params: JSON, servers: list[Server]
    ) -> list[Server] | DirectResponse:
        """Route ``rustowl/*`` requests exclusively to the RustOwl server."""
        if method.startswith('rustowl/'):
            if self.rustowl is None or self.rustowl not in servers:
                return []
            # rassum.py omits the 'params' key when `not server_params` (e.g. `{}`),
            # but tower-lsp-server requires `"params": {}` for `AnalyzeRequest {}`.
            # Forward via `request_server` which always preserves `"params": payload`.
            if not params:
                payload: JSON = {} if params is None else params
                is_error, response = await self.request_server(
                    self.rustowl, method, payload
                )
                return DirectResponse(payload=response, is_error=is_error)
            return [self.rustowl]

        return await super().on_client_request(method, params, servers)

    async def on_server_response(
        self,
        method: str | None,
        request_params: JSON,
        payload: JSON,
        is_error: bool,
        server: Server,
    ) -> None:
        """Normalize RustOwl's initialize response with serverInfo."""
        if (
            method == 'initialize'
            and not is_error
            and server is self.rustowl
            and isinstance(payload, dict)
            and not payload.get('serverInfo')
        ):
            payload['serverInfo'] = {'name': 'rustowl'}

        await super().on_server_response(
            method, request_params, payload, is_error, server
        )

    def process_responses(
        self,
        method: str,
        items: list[PayloadItem],
    ) -> tuple[JSON | list, bool]:
        """Advertise ``capabilities.experimental.rustowl`` when RustOwl initialized."""
        res, is_error = super().process_responses(method, items)
        if (
            method == 'initialize'
            and not is_error
            and isinstance(res, dict)
            and self.rustowl is not None
            and any(
                item.server is self.rustowl and not item.is_error
                for item in items
            )
        ):
            caps = cast(JSON, res.setdefault('capabilities', {}))
            experimental = caps.get('experimental')
            if not isinstance(experimental, dict):
                experimental = {}
                caps['experimental'] = experimental
            experimental['rustowl'] = True
        return (res, is_error)

    def get_aggregation_timeout_ms(self, method: str | None) -> int:
        """Allow enough time on `initialize' for RustOwl's `cargo metadata'.

        Older rassumfrassum releases (e.g. 0.3.5) default to 3000ms for all
        requests including `initialize', which can time out while RustOwl runs
        `cargo metadata' on a cold workspace.
        """
        if method == 'initialize':
            return getattr(self.opts, 'initialize_timeout_ms', 20000)
        return super().get_aggregation_timeout_ms(method)

    def _pushdiags_complete(self, state: LspDocument) -> bool:
        """Exclude RustOwl from push-diagnostic aggregation completion.

        RustOwl never publishes ``textDocument/publishDiagnostics`` and does
        not advertise ``diagnosticProvider``.  Excluding it prevents
        non-streaming clients from waiting for the 1000ms aggregation timeout
        before seeing ``rust-analyzer`` diagnostics.
        """
        if not state.inflight_pushes:
            return False
        expected = set(self.servers.keys())
        if self.rustowl is not None:
            expected.discard(id(self.rustowl))
        if not expected:
            return True
        return expected.issubset(
            state.inflight_pushes.keys() | state.inflight_pulls.keys()
        )


def servers() -> list[list[str]]:
    """Return server commands: rust-analyzer (primary) and rustowl (secondary)."""
    ra_cmd = _server_cmd('RASS_RUST_ANALYZER', ['rust-analyzer'])
    owl_cmd = _server_cmd('RASS_RUSTOWL', ['rustowl'])

    if shutil.which(ra_cmd[0]) is None:
        warn(
            f"Cannot find '{ra_cmd[0]}' in PATH. "
            "Install rust-analyzer or set RASS_RUST_ANALYZER."
        )
    if shutil.which(owl_cmd[0]) is None:
        warn(
            f"Cannot find '{owl_cmd[0]}' in PATH. "
            "Install RustOwl (https://github.com/cordx56/rustowl) or set RASS_RUSTOWL."
        )

    return [ra_cmd, owl_cmd]


def logic_class():
    """Return RustOwlLogic for routing rustowl/* requests."""
    return RustOwlLogic
