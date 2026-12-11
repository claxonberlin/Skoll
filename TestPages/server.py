"""Local server for Skoll's test pages.

Serves this folder like `python3 -m http.server`, plus two slow endpoints so transfers last long
enough to watch in the sidebar:

  GET  /slow-download?mb=30&rate=3&name=test.bin   sends `mb` MB at `rate` MB/s as an attachment,
                                                   with Range support so a paused download can resume
  POST /slow-upload?rate=4                          reads the request body at `rate` MB/s
  GET  /basic-auth                                  HTTP Basic login (test user "skoll", password "test")

Run from the project folder:  python3 TestPages/server.py   (port 8765)
"""

import base64
import os
import re
import time
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

CHUNK = 64 * 1024


class Handler(SimpleHTTPRequestHandler):
    def do_GET(self):
        url = urlparse(self.path)
        if url.path == "/slow-download":
            return self.slow_download(parse_qs(url.query))
        if url.path == "/basic-auth":
            return self.basic_auth()
        return super().do_GET()

    def basic_auth(self):
        # Test-only credentials for Skoll's login sheet: user "skoll", password "test".
        expected = "Basic " + base64.b64encode(b"skoll:test").decode()
        if self.headers.get("Authorization") != expected:
            self.send_response(401)
            self.send_header("WWW-Authenticate", 'Basic realm="Skoll test area"')
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        body = b"<!doctype html><title>Logged in</title><h1>Logged in</h1><p>HTTP Basic worked.</p>"
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        url = urlparse(self.path)
        if url.path != "/slow-upload":
            return self.send_error(404)
        rate = float(parse_qs(url.query).get("rate", ["4"])[0]) * 1024 * 1024
        remaining = int(self.headers.get("Content-Length", "0"))
        received = 0
        while remaining > 0:
            data = self.rfile.read(min(CHUNK, remaining))
            if not data:
                break
            remaining -= len(data)
            received += len(data)
            time.sleep(len(data) / rate)
        body = f'{{"received": {received}}}'.encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def slow_download(self, query):
        size = int(float(query.get("mb", ["30"])[0]) * 1024 * 1024)
        rate = float(query.get("rate", ["3"])[0]) * 1024 * 1024
        name = re.sub(r"[^\w.\- ]", "_", query.get("name", ["test.bin"])[0])
        start = 0
        match = re.match(r"bytes=(\d+)-", self.headers.get("Range", ""))
        if match and int(match.group(1)) < size:
            start = int(match.group(1))
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {start}-{size - 1}/{size}")
        else:
            self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Disposition", f'attachment; filename="{name}"')
        self.send_header("Content-Length", str(size - start))
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("ETag", f'"skoll-test-{size}"')
        self.send_header("Last-Modified", "Thu, 01 Jan 2026 00:00:00 GMT")
        self.end_headers()
        sent, block = start, bytes(CHUNK)
        try:
            while sent < size:
                n = min(CHUNK, size - sent)
                self.wfile.write(block[:n])
                sent += n
                time.sleep(n / rate)
        except (BrokenPipeError, ConnectionResetError):
            pass  # paused or cancelled


if __name__ == "__main__":
    folder = os.path.dirname(os.path.abspath(__file__))
    server = ThreadingHTTPServer(("127.0.0.1", 8765), partial(Handler, directory=folder))
    print("Serving Skoll test pages on http://localhost:8765/")
    server.serve_forever()
