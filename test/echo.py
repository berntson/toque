#!/usr/bin/env python3
"""Serves test/privacy.html and records the headers of every request (docs/PRIVACY.md).
   python3 -I test/echo.py [PORT]   then open http://localhost:PORT/privacy.html
GET /headers returns the headers of the last few requests as JSON; /log all of them; POST /report
(privacy.html?report=1) keeps a page's readout, listed by GET /reports."""
import json, os, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
HERE = os.path.dirname(os.path.abspath(__file__))
LOG = []
REPORTS = []
GIF = b'GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff!\xf9\x04\x01\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;'
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        LOG.append({'path': self.path, 'host': self.headers.get('Host'), 'headers': list(self.headers.items())})
        p = self.path.split('?')[0]
        if p == '/reports':
            body, kind = json.dumps(REPORTS, indent=1).encode(), 'application/json'
        elif p in ('/headers', '/log'):
            body, kind = json.dumps(LOG[-12:] if p == '/headers' else LOG, indent=1).encode(), 'application/json'
        elif p == '/px.gif':
            body, kind = GIF, 'image/gif'
        elif p == '/privacy.html':
            body, kind = open(os.path.join(HERE, 'privacy.html'), 'rb').read(), 'text/html; charset=utf-8'
        else:
            body, kind = b'<!doctype html><title>landing</title><p>landing', 'text/html'
        self.send_response(200); self.send_header('Content-Type', kind); self.send_header('Cache-Control', 'no-store')
        self.send_header('Access-Control-Allow-Origin', '*'); self.end_headers(); self.wfile.write(body)
    def do_POST(self):
        n = int(self.headers.get('Content-Length') or 0)
        REPORTS.append({'ua': self.headers.get('User-Agent'), 'report': json.loads(self.rfile.read(n) or b'null')})
        self.send_response(204); self.end_headers()
ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1]) if len(sys.argv) > 1 else 8766), H).serve_forever()
