"""Exercise a built Studio helper with a disposable bridge and no running app."""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
BINARY = Path(os.environ.get(
    "OHMYSHOT_MCP_BINARY",
    ROOT / "build/Build/Products/Release/OhMyShot.app/Contents/MacOS/ohmyshot-mcp",
))


@unittest.skipUnless(BINARY.is_file(), "Build ohmyshot-mcp or set OHMYSHOT_MCP_BINARY")
class StudioTransportTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory(dir="/tmp")))
        self.path = self.home / "test.sock"
        self.env = dict(os.environ, HOME=str(self.home), CFFIXED_USER_HOME=str(self.home),
                        OHMYSHOT_MCP_SOCKET=str(self.path))

    def submit(self, request, *, framed=False):
        data = json.dumps(request, indent=2 if framed else None).encode()
        packet = b"Content-Length: %d\r\n\r\n" % len(data) + data if framed else data + b"\n"
        reply = subprocess.run([BINARY], env=self.env, input=packet, capture_output=True,
                               timeout=10, check=True).stdout
        if framed:
            header, reply = reply.split(b"\r\n\r\n", 1)
            self.assertEqual(header, b"Content-Length: %d" % len(reply))
        return json.loads(reply)

    def exchange(self, request, reply=None):
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as server:
            server.settimeout(5)
            server.bind(str(self.path))
            server.listen()

            def receive():
                client, _ = server.accept()
                with client:
                    client.settimeout(5)
                    with client.makefile("rb") as stream:
                        line = stream.readline()
                    if reply is not None:
                        client.sendall(json.dumps(reply).encode() + b"\n")
                    return json.loads(line)

            with ThreadPoolExecutor(max_workers=1) as pool:
                received = pool.submit(receive)
                answer = self.submit(request, framed=True)
                self.assertEqual(received.result(), request)
                return answer

    def test_length_framed_json_crosses_the_single_line_bridge_intact(self):
        request = {"jsonrpc": "2.0", "id": "one", "method": "tools/call",
                   "params": {"name": "apply_edits", "arguments": {"label": "A\nB"}}}
        reply = {"jsonrpc": "2.0", "id": "one", "result": {"content": []}}
        self.assertEqual(self.exchange(request, reply), reply)

    def test_lost_reply_is_not_retried_as_a_headless_edit(self):
        request = {"jsonrpc": "2.0", "id": 7, "method": "tools/call",
                   "params": {"name": "apply_edits", "arguments": {
                       "project_path": str(self.home / "never-open.omsstudio"),
                       "operations": [{"op": "add_title", "text": "Once"}]}}}
        reply = self.exchange(request)
        self.assertEqual(reply["id"], 7)
        self.assertEqual(reply["error"]["code"], -32603)
        self.assertIn("may have been applied", reply["error"]["message"])

    def test_protocol_errors_are_available_without_a_bridge(self):
        for method, code in (("resources/list", -32601), ("tools/call", -32602)):
            with self.subTest(method=method):
                answer = self.submit({"jsonrpc": "2.0", "id": 9, "method": method})
                self.assertEqual(answer["id"], 9)
                self.assertEqual(answer["error"]["code"], code)
