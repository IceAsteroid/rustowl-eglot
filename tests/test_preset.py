"""Unit and multiplexer integration tests for rassumfrassum/rustowl.py."""

import json
import os
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
import uuid
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
PRESET_PATH = REPO_ROOT / "rassumfrassum" / "rustowl.py"


def _write_lsp(stream, msg: dict) -> None:
    body = json.dumps(msg).encode("utf-8")
    stream.write(f"Content-Length: {len(body)}\r\n\r\n".encode("ascii") + body)
    stream.flush()


def _read_lsp(stream) -> dict | None:
    headers: dict[str, str] = {}
    while True:
        line = stream.readline()
        if not line:
            return None
        if line in (b"\r\n", b"\n"):
            break
        k, v = line.decode("ascii").split(":", 1)
        headers[k.strip().lower()] = v.strip()
    length = int(headers["content-length"])
    return json.loads(stream.read(length).decode("utf-8"))


MOCK_RA_SCRIPT = textwrap.dedent(
    """\
    import json, sys

    def read_msg():
        hdrs = {}
        while True:
            line = sys.stdin.buffer.readline()
            if not line:
                return None
            if line in (b"\\r\\n", b"\\n"):
                break
            k, v = line.decode("ascii").split(":", 1)
            hdrs[k.strip().lower()] = v.strip()
        return json.loads(sys.stdin.buffer.read(int(hdrs["content-length"])))

    def send_msg(msg):
        body = json.dumps(msg).encode("utf-8")
        sys.stdout.buffer.write(
            f"Content-Length: {len(body)}\\r\\n\\r\\n".encode("ascii") + body
        )
        sys.stdout.buffer.flush()

    while True:
        msg = read_msg()
        if msg is None:
            break
        method = msg.get("method")
        req_id = msg.get("id")
        if method == "initialize":
            send_msg({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "serverInfo": {"name": "rust-analyzer", "version": "mock"},
                    "capabilities": {
                        "textDocumentSync": {"openClose": True, "change": 2, "save": {}},
                        "hoverProvider": True,
                        "experimental": {"parentModule": True},
                    },
                },
            })
        elif method == "textDocument/hover":
            send_msg({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {"contents": {"kind": "markdown", "value": "mock ra hover"}},
            })
        elif method == "textDocument/didOpen":
            uri = msg["params"]["textDocument"]["uri"]
            send_msg({
                "jsonrpc": "2.0",
                "method": "textDocument/publishDiagnostics",
                "params": {
                    "uri": uri,
                    "version": msg["params"]["textDocument"].get("version", 0),
                    "diagnostics": [{
                        "range": {"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 2}},
                        "severity": 2,
                        "message": "mock ra warning",
                    }],
                },
            })
        elif method == "shutdown":
            send_msg({"jsonrpc": "2.0", "id": req_id, "result": None})
        elif method == "exit":
            break
        elif req_id is not None:
            # Should NEVER receive rustowl/* requests!
            send_msg({
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32601, "message": f"ra unexpected: {method}"},
            })
    """
)

MOCK_RUSTOWL_SCRIPT = textwrap.dedent(
    """\
    import json, sys

    def read_msg():
        hdrs = {}
        while True:
            line = sys.stdin.buffer.readline()
            if not line:
                return None
            if line in (b"\\r\\n", b"\\n"):
                break
            k, v = line.decode("ascii").split(":", 1)
            hdrs[k.strip().lower()] = v.strip()
        return json.loads(sys.stdin.buffer.read(int(hdrs["content-length"])))

    def send_msg(msg):
        body = json.dumps(msg).encode("utf-8")
        sys.stdout.buffer.write(
            f"Content-Length: {len(body)}\\r\\n\\r\\n".encode("ascii") + body
        )
        sys.stdout.buffer.flush()

    while True:
        msg = read_msg()
        if msg is None:
            break
        method = msg.get("method")
        req_id = msg.get("id")
        if method == "initialize":
            # Matches real RustOwl: no serverInfo, minimal capabilities
            send_msg({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "capabilities": {
                        "textDocumentSync": {"openClose": True, "change": 2, "save": True},
                        "workspace": {
                            "workspaceFolders": {"supported": True, "changeNotifications": True}
                        },
                    }
                },
            })
        elif method == "rustowl/analyze":
            # Strictly verify `"params"` key is present as `{}` (like tower-lsp-server!)
            if "params" not in msg or not isinstance(msg["params"], dict):
                send_msg({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {
                        "code": -32602,
                        "message": "Invalid params: expected struct AnalyzeRequest",
                    },
                })
            else:
                send_msg({"jsonrpc": "2.0", "id": req_id, "result": {}})
        elif method == "rustowl/cursor":
            send_msg({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "is_analyzed": True,
                    "status": "finished",
                    "decorations": [
                        {
                            "type": "definitely_live",
                            "range": {
                                "start": {"line": 0, "character": 4},
                                "end": {"line": 0, "character": 5},
                            },
                            "hover_text": "variable `x` definitely lives here",
                            "overlapped": False,
                        }
                    ],
                },
            })
        elif method == "shutdown":
            send_msg({"jsonrpc": "2.0", "id": req_id, "result": None})
        elif method == "exit":
            break
        elif req_id is not None:
            send_msg({
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32601, "message": f"rustowl unexpected: {method}"},
            })
    """
)


class TestRustOwlPreset(unittest.TestCase):
    def setUp(self):
        try:
            import rassumfrassum  # noqa: F401
        except ImportError:
            self.skipTest("rassumfrassum not importable in PYTHONPATH")

    def test_preset_loads(self):
        from rassumfrassum.preset import load_preset

        srvs, lclass = load_preset(str(PRESET_PATH))
        self.assertEqual(len(srvs), 2)
        self.assertIsNotNone(lclass)
        self.assertEqual(lclass.__name__, "RustOwlLogic")

    def test_multiplexer_end_to_end_with_mock_servers(self):
        with tempfile.TemporaryDirectory() as tmp:
            ra_bin = Path(tmp) / "rust-analyzer"
            owl_bin = Path(tmp) / "rustowl"
            ra_bin.write_text(f"#!{sys.executable}\n" + MOCK_RA_SCRIPT)
            owl_bin.write_text(f"#!{sys.executable}\n" + MOCK_RUSTOWL_SCRIPT)
            ra_bin.chmod(0o755)
            owl_bin.chmod(0o755)

            env = os.environ.copy()
            env["RASS_RUST_ANALYZER"] = str(ra_bin)
            env["RASS_RUSTOWL"] = str(owl_bin)

            proc = subprocess.Popen(
                [
                    sys.executable,
                    "-m",
                    "rassumfrassum",
                    "--log-level",
                    "warn",
                    "--no-stream-diagnostics",
                    str(PRESET_PATH),
                ],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                env=env,
            )
            try:
                # 1. initialize
                _write_lsp(
                    proc.stdin,
                    {
                        "jsonrpc": "2.0",
                        "id": 1,
                        "method": "initialize",
                        "params": {
                            "processId": None,
                            "rootUri": f"file://{tmp}",
                            "capabilities": {"textDocument": {}},
                            "workspaceFolders": [{"uri": f"file://{tmp}", "name": "tmp"}],
                        },
                    },
                )
                init_resp = _read_lsp(proc.stdout)
                self.assertIsNotNone(init_resp)
                self.assertEqual(init_resp["id"], 1)
                result = init_resp["result"]
                self.assertEqual(result["serverInfo"]["name"], "rust-analyzer+rustowl")
                self.assertTrue(result["capabilities"]["experimental"]["rustowl"])
                self.assertTrue(result["capabilities"]["experimental"]["parentModule"])
                self.assertTrue(result["capabilities"]["hoverProvider"])

                _write_lsp(proc.stdin, {"jsonrpc": "2.0", "method": "initialized", "params": {}})

                # 2. didOpen -> non-streaming publishDiagnostics from rust-analyzer arrives immediately
                t0 = time.monotonic()
                _write_lsp(
                    proc.stdin,
                    {
                        "jsonrpc": "2.0",
                        "method": "textDocument/didOpen",
                        "params": {
                            "textDocument": {
                                "uri": f"file://{tmp}/main.rs",
                                "languageId": "rust",
                                "version": 1,
                                "text": "fn main() { let x = 1; }\n",
                            }
                        },
                    },
                )
                diag_notif = _read_lsp(proc.stdout)
                elapsed = time.monotonic() - t0
                self.assertEqual(diag_notif["method"], "textDocument/publishDiagnostics")
                self.assertEqual(len(diag_notif["params"]["diagnostics"]), 1)
                # Must NOT stall for the 1000ms non-streaming aggregation timeout!
                self.assertLess(elapsed, 0.5)

                # 3. textDocument/hover routes to rust-analyzer
                _write_lsp(
                    proc.stdin,
                    {
                        "jsonrpc": "2.0",
                        "id": 2,
                        "method": "textDocument/hover",
                        "params": {
                            "textDocument": {"uri": f"file://{tmp}/main.rs"},
                            "position": {"line": 0, "character": 4},
                        },
                    },
                )
                hover_resp = _read_lsp(proc.stdout)
                self.assertEqual(hover_resp["id"], 2)
                self.assertEqual(hover_resp["result"]["contents"]["value"], "mock ra hover")

                # 4. rustowl/analyze with {} routes exclusively to rustowl and preserves params={}
                _write_lsp(
                    proc.stdin,
                    {"jsonrpc": "2.0", "id": 3, "method": "rustowl/analyze", "params": {}},
                )
                analyze_resp = _read_lsp(proc.stdout)
                self.assertEqual(analyze_resp["id"], 3)
                self.assertIn("result", analyze_resp, f"Unexpected error: {analyze_resp}")
                self.assertEqual(analyze_resp["result"], {})

                # 5. rustowl/cursor routes exclusively to rustowl
                _write_lsp(
                    proc.stdin,
                    {
                        "jsonrpc": "2.0",
                        "id": 4,
                        "method": "rustowl/cursor",
                        "params": {
                            "position": {"line": 0, "character": 4},
                            "document": {"uri": f"file://{tmp}/main.rs"},
                        },
                    },
                )
                cursor_resp = _read_lsp(proc.stdout)
                self.assertEqual(cursor_resp["id"], 4)
                self.assertTrue(cursor_resp["result"]["is_analyzed"])
                self.assertEqual(
                    cursor_resp["result"]["decorations"][0]["type"],
                    "definitely_live",
                )

                # 6. shutdown + exit
                _write_lsp(proc.stdin, {"jsonrpc": "2.0", "id": 5, "method": "shutdown", "params": None})
                shutdown_resp = _read_lsp(proc.stdout)
                self.assertEqual(shutdown_resp["id"], 5)
                _write_lsp(proc.stdin, {"jsonrpc": "2.0", "method": "exit", "params": None})
                proc.stdin.close()
                proc.wait(timeout=5)
            finally:
                if proc.poll() is None:
                    proc.terminate()
                    proc.wait(timeout=3)
                for stream in (proc.stdin, proc.stdout, proc.stderr):
                    if stream is not None and not stream.closed:
                        stream.close()

    def test_v03_analyze_method_not_found_propagates_cleanly(self):
        """RustOwl v0.3.x returning -32601 on rustowl/analyze propagates cleanly."""
        v03_script = MOCK_RUSTOWL_SCRIPT.replace(
            'send_msg({"jsonrpc": "2.0", "id": req_id, "result": {}})',
            'send_msg({"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": "Method not found"}})',
        )
        with tempfile.TemporaryDirectory() as tmp:
            ra_bin = Path(tmp) / "rust-analyzer"
            owl_bin = Path(tmp) / "rustowl"
            ra_bin.write_text(f"#!{sys.executable}\n" + MOCK_RA_SCRIPT)
            owl_bin.write_text(f"#!{sys.executable}\n" + v03_script)
            ra_bin.chmod(0o755)
            owl_bin.chmod(0o755)

            env = os.environ.copy()
            env["RASS_RUST_ANALYZER"] = str(ra_bin)
            env["RASS_RUSTOWL"] = str(owl_bin)

            proc = subprocess.Popen(
                [
                    sys.executable,
                    "-m",
                    "rassumfrassum",
                    "--log-level",
                    "warn",
                    str(PRESET_PATH),
                ],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                env=env,
            )
            try:
                _write_lsp(
                    proc.stdin,
                    {
                        "jsonrpc": "2.0",
                        "id": 1,
                        "method": "initialize",
                        "params": {
                            "processId": None,
                            "rootUri": f"file://{tmp}",
                            "capabilities": {"textDocument": {}},
                            "workspaceFolders": [{"uri": f"file://{tmp}", "name": "tmp"}],
                        },
                    },
                )
                init_resp = _read_lsp(proc.stdout)
                self.assertEqual(init_resp["id"], 1)
                _write_lsp(proc.stdin, {"jsonrpc": "2.0", "method": "initialized", "params": {}})

                _write_lsp(
                    proc.stdin,
                    {"jsonrpc": "2.0", "id": 2, "method": "rustowl/analyze", "params": {}},
                )
                resp = _read_lsp(proc.stdout)
                self.assertEqual(resp["id"], 2)
                self.assertIn("error", resp)
                self.assertEqual(resp["error"]["code"], -32601)

                # Subsequent rustowl/cursor still succeeds
                _write_lsp(
                    proc.stdin,
                    {
                        "jsonrpc": "2.0",
                        "id": 3,
                        "method": "rustowl/cursor",
                        "params": {
                            "position": {"line": 0, "character": 4},
                            "document": {"uri": f"file://{tmp}/main.rs"},
                        },
                    },
                )
                cursor_resp = _read_lsp(proc.stdout)
                self.assertEqual(cursor_resp["id"], 3)
                self.assertTrue(cursor_resp["result"]["is_analyzed"])

                _write_lsp(proc.stdin, {"jsonrpc": "2.0", "id": 4, "method": "shutdown", "params": None})
                _read_lsp(proc.stdout)
                _write_lsp(proc.stdin, {"jsonrpc": "2.0", "method": "exit", "params": None})
                proc.stdin.close()
                proc.wait(timeout=5)
            finally:
                if proc.poll() is None:
                    proc.terminate()
                    proc.wait(timeout=3)
                for stream in (proc.stdin, proc.stdout, proc.stderr):
                    if stream is not None and not stream.closed:
                        stream.close()

    def test_rustowl_progress_notifications_forwarded(self):
        """RustOwl v0.4.0 `window/workDoneProgress/create` and `$/progress` pass through intact."""
        progress_script = MOCK_RUSTOWL_SCRIPT.replace(
            "import json, sys",
            "import json, sys, uuid",
        ).replace(
            '            send_msg({"jsonrpc": "2.0", "id": req_id, "result": {}})',
            (
                '            send_msg({"jsonrpc": "2.0", "id": req_id, "result": {}})\n'
                '            token = str(uuid.uuid4())\n'
                '            send_msg({\n'
                '                "jsonrpc": "2.0",\n'
                '                "id": 1,\n'
                '                "method": "window/workDoneProgress/create",\n'
                '                "params": {"token": token},\n'
                '            })\n'
                '            wdp_reply = read_msg()\n'
                '            if wdp_reply is None or wdp_reply.get("id") != 1 or "error" in wdp_reply:\n'
                '                raise RuntimeError(f"unexpected workDoneProgress/create reply: {wdp_reply}")\n'
                '            send_msg({"jsonrpc": "2.0", "method": "$/progress", '
                '"params": {"token": token, "value": {"kind": "begin", "title": "RustOwl", "percentage": 0}}})\n'
                '            send_msg({"jsonrpc": "2.0", "method": "$/progress", '
                '"params": {"token": token, "value": {"kind": "report", "message": "analyzing demo", "percentage": 50}}})\n'
                '            send_msg({"jsonrpc": "2.0", "method": "$/progress", '
                '"params": {"token": token, "value": {"kind": "end"}}})'
            ),
        )
        with tempfile.TemporaryDirectory() as tmp:
            ra_bin = Path(tmp) / "rust-analyzer"
            owl_bin = Path(tmp) / "rustowl"
            ra_bin.write_text(f"#!{sys.executable}\n" + MOCK_RA_SCRIPT)
            owl_bin.write_text(f"#!{sys.executable}\n" + progress_script)
            ra_bin.chmod(0o755)
            owl_bin.chmod(0o755)

            env = os.environ.copy()
            env["RASS_RUST_ANALYZER"] = str(ra_bin)
            env["RASS_RUSTOWL"] = str(owl_bin)

            proc = subprocess.Popen(
                [
                    sys.executable,
                    "-m",
                    "rassumfrassum",
                    "--log-level",
                    "warn",
                    str(PRESET_PATH),
                ],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                env=env,
            )
            try:
                _write_lsp(
                    proc.stdin,
                    {
                        "jsonrpc": "2.0",
                        "id": 1,
                        "method": "initialize",
                        "params": {
                            "processId": None,
                            "rootUri": f"file://{tmp}",
                            "capabilities": {
                                "textDocument": {},
                                "window": {"workDoneProgress": True},
                            },
                            "workspaceFolders": [{"uri": f"file://{tmp}", "name": "tmp"}],
                        },
                    },
                )
                init_resp = _read_lsp(proc.stdout)
                self.assertEqual(init_resp["id"], 1)
                _write_lsp(proc.stdin, {"jsonrpc": "2.0", "method": "initialized", "params": {}})

                _write_lsp(
                    proc.stdin,
                    {"jsonrpc": "2.0", "id": 2, "method": "rustowl/analyze", "params": {}},
                )
                # Real RustOwl v0.4.0 replies `{}` first, then requests
                # `window/workDoneProgress/create` with a UUID v4 string token.
                first_two = [_read_lsp(proc.stdout), _read_lsp(proc.stdout)]
                replies = [m for m in first_two if m and m.get("id") == 2 and "method" not in m]
                wdp_reqs = [
                    m
                    for m in first_two
                    if m and m.get("method") == "window/workDoneProgress/create"
                ]
                self.assertEqual(len(replies), 1)
                self.assertEqual(replies[0]["result"], {})
                self.assertEqual(len(wdp_reqs), 1)
                wdp_req = wdp_reqs[0]
                self.assertIsNotNone(wdp_req.get("id"))
                token = wdp_req["params"]["token"]
                self.assertIsInstance(token, str)
                self.assertEqual(uuid.UUID(token).version, 4)

                # Acknowledge `window/workDoneProgress/create`; RustOwl then emits
                # `$/progress` begin, report, and end with the same UUID token.
                _write_lsp(
                    proc.stdin,
                    {"jsonrpc": "2.0", "id": wdp_req["id"], "result": None},
                )
                progress = [_read_lsp(proc.stdout) for _ in range(3)]
                self.assertTrue(
                    all(m and m.get("method") == "$/progress" for m in progress),
                    f"Unexpected progress messages: {progress}",
                )
                self.assertEqual(progress[0]["params"]["token"], token)
                self.assertEqual(progress[0]["params"]["value"]["kind"], "begin")
                self.assertEqual(progress[0]["params"]["value"]["title"], "RustOwl")
                self.assertEqual(progress[1]["params"]["token"], token)
                self.assertEqual(progress[1]["params"]["value"]["kind"], "report")
                self.assertEqual(progress[1]["params"]["value"]["percentage"], 50)
                self.assertEqual(progress[2]["params"]["token"], token)
                self.assertEqual(progress[2]["params"]["value"]["kind"], "end")

                _write_lsp(proc.stdin, {"jsonrpc": "2.0", "id": 3, "method": "shutdown", "params": None})
                _read_lsp(proc.stdout)
                _write_lsp(proc.stdin, {"jsonrpc": "2.0", "method": "exit", "params": None})
                proc.stdin.close()
                proc.wait(timeout=5)
            finally:
                if proc.poll() is None:
                    proc.terminate()
                    proc.wait(timeout=3)
                for stream in (proc.stdin, proc.stdout, proc.stderr):
                    if stream is not None and not stream.closed:
                        stream.close()


if __name__ == "__main__":
    unittest.main()
