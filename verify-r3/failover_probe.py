#!/usr/bin/env python3
"""Probe kora's RPC failover against a mock primary and a mock secondary endpoint."""
import json
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

KORA = sys.argv[1]
CFG = sys.argv[2]

ENDPOINT_FAULT_STATUSES = {401, 402, 403, 404, 408, 429, 500, 503}
REQUEST_FAULT_STATUSES = {400, 405}


class Recorder:
    def __init__(self, status, body=None):
        self.status = status
        self.body = body
        self.hits = []
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), self._handler())
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}"
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def _handler(self):
        recorder = self

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length)
                recorder.hits.append(raw.decode("utf-8", "replace"))
                if recorder.body is not None:
                    payload = recorder.body.encode()
                    self.send_response(200)
                elif recorder.status == 200:
                    try:
                        request_id = json.loads(raw).get("id", 1)
                    except ValueError:
                        request_id = 1
                    result = {"jsonrpc": "2.0", "id": request_id,
                              "result": {"context": {"slot": 1}, "value": None}}
                    payload = json.dumps(result).encode()
                    self.send_response(200)
                else:
                    payload = f"mock status {recorder.status}".encode()
                    self.send_response(recorder.status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)

            def log_message(self, *args):
                pass

        return Handler

    def close(self):
        self.server.shutdown()
        self.server.server_close()


def run(status, body=None):
    primary = Recorder(status, body)
    secondary = Recorder(200)
    try:
        cmd = [KORA, "--config", CFG, "--rpc-url", f"{primary.url},{secondary.url}",
               "config", "validate-with-rpc"]
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
        output = (proc.stdout + proc.stderr).strip()
        return len(primary.hits), len(secondary.hits), proc.returncode, output
    finally:
        primary.close()
        secondary.close()


def main():
    failed = False
    cases = [(status, None) for status in sorted(ENDPOINT_FAULT_STATUSES)]
    cases += [(status, None) for status in sorted(REQUEST_FAULT_STATUSES)]
    cases.append((200, "<html>maintenance</html>"))
    for status, body in cases:
        primary_hits, secondary_hits, rc, output = run(status, body)
        failover = secondary_hits > 0
        expected = True if body is not None else status in ENDPOINT_FAULT_STATUSES
        verdict = "OK" if failover == expected else "MISMATCH"
        if verdict != "OK":
            failed = True
        print(f"R3PROBE failover status={status} body={body!r} "
              f"primary_hits={primary_hits} secondary_hits={secondary_hits} rc={rc} "
              f"failover={'yes' if failover else 'no'} expected={'yes' if expected else 'no'}")
        print(f"R3PROBE RESULT status-{status} {verdict}")
        for line in output.splitlines():
            print(f"  | {line}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
