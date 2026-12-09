#!/usr/bin/env python3
"""Read-only localhost fixture for Android family E2E; no medical data or writes."""
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

HOST = "127.0.0.1"
PORT = 8892
EMPTY_COLLECTIONS = frozenset({
    "/api/v1/entries.json",
    "/api/v1/treatments.json",
    "/api/v1/devicestatus.json",
    "/api/v1/base.json",
})


class Handler(BaseHTTPRequestHandler):
    def reply(self, status, value):
        payload = json.dumps(value).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/api/v1/status.json":
            self.reply(200, {"status": "ok", "fixture": "local-read-only"})
        elif path in EMPTY_COLLECTIONS:
            self.reply(200, [])
        else:
            self.reply(404, {"error": "not part of this fixture"})

    def reject_write(self):
        self.reply(405, {"error": "read-only test fixture"})

    do_POST = do_PUT = do_PATCH = do_DELETE = reject_write

    def log_message(self, *_args):
        # The actual URL can contain credentials or personal query values.
        return


if __name__ == "__main__":
    with ThreadingHTTPServer((HOST, PORT), Handler) as server:
        print(f"Local read-only Nightscout fixture: http://{HOST}:{PORT}", flush=True)
        server.serve_forever()
