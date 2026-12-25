#!/usr/bin/env python3
"""A small WebDAV server for checks: webdav.py <folder> [delay in ms] [mbit/s]. Prints its port.
Signs in as iris / iris with Digest. Paths containing 'flaky' fail every third read."""
import hashlib, os, re, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import quote, unquote
from xml.sax.saxutils import escape

root = Path(sys.argv[1]).resolve()
delay = float(sys.argv[2]) / 1000 if len(sys.argv) > 2 else 0
rate = float(sys.argv[3]) * 125000 if len(sys.argv) > 3 else 0
reads = 0


def md5(text): return hashlib.md5(text.encode()).hexdigest()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *_): pass

    def reply(self, code, body=b"", **headers):
        self.send_response(code)
        for name, value in headers.items(): self.send_header(name.replace("_", "-"), value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        for at in range(0, len(body), 65536):
            self.wfile.write(body[at:at + 65536])
            if rate: time.sleep(65536 / rate)

    def target(self):
        time.sleep(delay)
        length = int(self.headers.get("Content-Length") or 0)
        if length: self.rfile.read(length)
        given = dict(re.findall(r'(\w+)="?([^",]+)"?', self.headers.get("Authorization", "")))
        a1, a2 = md5("iris:iris:iris"), md5(f"{self.command}:{given.get('uri')}")
        if given.get("response") != md5(":".join([a1, "n", given.get("nc", ""), given.get("cnonce", ""), "auth", a2])):
            self.reply(401, WWW_Authenticate='Digest realm="iris", nonce="n", qop="auth"')
            return None
        path = (root / unquote(self.path).strip("/")).resolve()
        if path != root and root not in path.parents or not path.exists():
            self.reply(404)
            return None
        return path

    def do_PROPFIND(self):
        path = self.target()
        if not path: return
        items = [path] + (sorted(path.iterdir()) if path.is_dir() else [])
        def one(item):
            href = quote("/" + os.path.relpath(item, root).replace(".", "", 1) if item == root else "/" + os.path.relpath(item, root))
            kind = "<D:collection/>" if item.is_dir() else ""
            size = "" if item.is_dir() else f"<D:getcontentlength>{item.stat().st_size}</D:getcontentlength>"
            return f"<D:response><D:href>{escape(href)}</D:href><D:propstat><D:prop><D:resourcetype>{kind}</D:resourcetype>{size}</D:prop></D:propstat></D:response>"
        body = '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:">' + "".join(map(one, items)) + "</D:multistatus>"
        self.reply(207, body.encode(), Content_Type="application/xml")

    def do_GET(self):
        global reads
        path = self.target()
        if not path: return
        if self.path.endswith("/") and path.is_file():
            return self.reply(404)
        reads += 1
        if "flaky" in str(path) and reads % 3 == 0: return self.reply(503)
        size = path.stat().st_size
        first, last = re.match(r"bytes=(\d+)-(\d+)", self.headers["Range"]).groups()
        first, last = int(first), min(int(last), size - 1)
        if path.name == "stalled.m2ts" and first:
            time.sleep(3)
        if path.name == "offline.m2ts" and not (root / "repaired").exists():
            return self.reply(503)
        if path.name == "short.m2ts" and first and not (root / "repaired").exists():
            last -= 1
        if first > last: return self.reply(416)
        with open(path, "rb") as file:
            file.seek(first)
            self.reply(206, file.read(last - first + 1), Content_Range=f"bytes {first}-{last}/{size}")


class Server(ThreadingHTTPServer):
    def handle_error(self, *_): pass     # players drop connections all the time


server = Server(("127.0.0.1", 0), Handler)
print(server.server_port, flush=True)
server.serve_forever()
