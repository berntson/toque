#!/usr/bin/env python3
"""For scripts/drive-check.sh: python3 -I test/bounce.py PORT
/tracked sends every address without a tracking parameter on to one with it, as some shops do;
/file is a download; / links to it in a new tab."""
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
class H(BaseHTTPRequestHandler):
    hits = 0
    def log_message(self, *a): pass
    def do_GET(self):
        body, head = b'<!doctype html><title>landed</title><p>landed', {'Content-Type': 'text/html'}
        code = 200
        if self.path == '/tracked': code, head = 302, {'Location': '/tracked?utm_source=shop'}
        elif self.path == '/file': body, head = b'made up', {'Content-Type': 'application/zip', 'Content-Disposition': 'attachment; filename="made-up.zip"'}
        elif self.path == '/': body = b'<!doctype html><title>links</title><a id="get" target="_blank" href="/file">Get</a>'
        self.send_response(code)
        for k, v in head.items(): self.send_header(k, v)
        self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)
ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1])), H).serve_forever()
