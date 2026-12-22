#!/usr/bin/env python3
"""Mock BookOrbit server for Margin's tests (python3 stdlib only).

Implements just the routes Margin's service calls (docs/bookorbit-api.md) with
both auth schemes: an API key (Bearer or X-Api-Key) for general /api/v1 routes
and the KOReader sync login (x-auth-user / x-auth-key = md5(password)) for
/api/v1/koreader/... routes. Books are tiny generated EPUBs.

    python3 tools/margin/mock-bookorbit/server.py [--port 0]   # prints the port

Test controls (not part of BookOrbit):
    POST /__mock/reset
    POST /__mock/requests/<id>   {"status": "available", "matchedBookId": 2}
    POST /__mock/annotations/<hash>  {"add": [...]}   queued for the next exchange
    GET  /__mock/state           what the server received (progress, annotations,
                                 page stats, states, sweeps, last request headers)
"""
import argparse
import hashlib
import io
import json
import re
import threading
import time
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

API_KEY = "bok_" + "a" * 49
KO_USER = "reader"
KO_KEY = hashlib.md5(b"correct horse").hexdigest()
DOWNLOAD_VARIANT_ETAG = '"v1"'


def make_epub(title, author, seed):
    """A valid, tiny EPUB (a few KB, so every partial-MD5 sample exists)."""
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml",
                   '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
                   '<rootfiles><rootfile full-path="c.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        z.writestr("c.opf",
                   '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="i">'
                   '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>%s</dc:title><dc:creator>%s</dc:creator>'
                   '<dc:identifier id="i">mock-%d</dc:identifier><dc:language>en</dc:language></metadata>'
                   '<manifest><item id="c" href="c.xhtml" media-type="application/xhtml+xml"/></manifest>'
                   '<spine><itemref idref="c"/></spine></package>' % (title, author, seed))
        text = " ".join("%s line %d." % (title, i) for i in range(400))
        z.writestr("c.xhtml", '<html xmlns="http://www.w3.org/1999/xhtml"><body><p>%s</p></body></html>' % text)
    return out.getvalue()


def partial_md5(data):
    """KOReader's partial MD5: 1 KiB samples at offsets 0 and 1024 << (2*i), i = 0..10."""
    md5 = hashlib.md5()
    for offset in [0] + [1024 << (2 * i) for i in range(11)]:
        sample = data[offset:offset + 1024]
        if not sample:
            break
        md5.update(sample)
    return md5.hexdigest()


class State:
    def __init__(self):
        self.lock = threading.Lock()
        self.books = {}
        for book_id, (title, author) in enumerate([("Mock Book One", "Ann Author"), ("Mock Book Two", "Bob Writer")], 1):
            data = make_epub(title, author, book_id)
            self.books[book_id] = {
                "id": book_id, "title": title, "authors": [author], "data": data,
                "fileId": book_id * 10, "hash": partial_md5(data),
            }
        self.ko = {"progress": {}, "annotations": {}, "inject": {}, "stats": [], "states": [], "sweeps": [],
                   "bulk": [], "last_headers": {}}
        self.requests = {}
        self.next_request = 1

    def book_by_hash(self, h):
        return next((b for b in self.books.values() if b["hash"] == h), None)

    def file_json(self, b):
        return {"id": b["fileId"], "format": "epub", "role": "content", "sizeBytes": len(b["data"]),
                "fileHash": b["hash"], "downloadVariant": "original"}

    def book_json(self, b):
        return {"id": b["id"], "title": b["title"], "authors": b["authors"], "files": [self.file_json(b)]}


STATE = State()
CAPABILITIES = ["catalogBulkManifest", "catalogDashboardSections", "bookmarkSync", "readAloudDeliveryVariants",
                "readAloudDeliverySettings", "catalogListsV2", "catalogPublishedSort", "sidecarState",
                "annotationPendingBooks", "catalogBooksQuery"]


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    # ---- plumbing ---------------------------------------------------------
    def send(self, status, body=None, headers=None, raw=None, ctype="application/json"):
        payload = raw if raw is not None else (b"" if body is None else json.dumps(body).encode())
        self.send_response(status)
        if payload or status not in (204, 304):
            self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(payload)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(payload)

    def error(self, status, message, code=None, headers=None):
        body = {"statusCode": status, "message": message}
        if code:
            body["errorCode"] = code
        self.send(status, body, headers)

    def read_json(self):
        length = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(length) or b"{}") if length else {}

    def authorized(self, scheme):
        if scheme == "key":
            token = self.headers.get("Authorization", "")
            key = token[7:] if token.startswith("Bearer ") else self.headers.get("X-Api-Key")
            if self.headers.get("Authorization") and self.headers.get("X-Api-Key"):
                return False
            return key == API_KEY
        return self.headers.get("x-auth-user") == KO_USER and self.headers.get("x-auth-key") == KO_KEY

    def dispatch(self):
        self.body = self.read_json()  # always drain the body so keep-alive stays in sync
        url = urlparse(self.path)
        query = {k: v[0] for k, v in parse_qs(url.query).items()}
        path = url.path
        if path.startswith("/__mock/"):
            return self.control(path[8:], query)
        if not path.startswith("/api/v1/"):
            return self.error(404, "Not Found")
        path = path[7:]
        if path == "/health":
            return self.send(200, {"status": "ok"})
        scheme = "ko" if path.startswith("/koreader/") else "key"
        if not self.authorized(scheme):
            return self.error(401, "Unauthorized")
        body = self.body
        with STATE.lock:
            if scheme == "ko":
                STATE.ko["last_headers"] = {k.lower(): v for k, v in self.headers.items() if k.lower() != "x-auth-key"}
                return self.koreader(path[9:], query, body)
            return self.general(path, query, body)

    do_GET = do_POST = do_PUT = do_DELETE = dispatch

    # ---- test controls ----------------------------------------------------
    def control(self, path, query):
        global STATE
        body = self.body
        if path == "reset":
            STATE = State()
            return self.send(200, {})
        m = re.fullmatch(r"requests/(\d+)", path)
        if m and m.group(1) in {str(k) for k in STATE.requests}:
            item = STATE.requests[int(m.group(1))]
            item.update(body)
            item["updatedAt"] = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(time.time() + len(str(item))))
            return self.send(200, item)
        m = re.fullmatch(r"annotations/([0-9a-f]{32})", path)
        if m:
            STATE.ko["inject"][m.group(1)] = body
            return self.send(200, {})
        if path == "state":
            ko = dict(STATE.ko)
            ko["requests"] = list(STATE.requests.values())
            return self.send(200, ko)
        return self.error(404, "unknown control")

    # ---- general /api/v1 routes (API key) --------------------------------
    def general(self, path, query, body):
        if path == "/auth/me":
            return self.send(200, {"id": 1, "username": "ann", "name": "Ann Reader", "isSuperuser": False,
                                   "permissions": ["book_request_access"], "authenticationMethod": "api_key"})
        if path == "/metadata-fetch/providers":
            return self.send(200, [{"key": "openlibrary", "label": "Open Library"}])
        if path == "/metadata-fetch/stream":
            return self.search(query)
        if path == "/book-requests/availability":
            out = []
            for item in body.get("items", []):
                existing = next((r for r in STATE.requests.values()
                                 if r["providerId"] == item.get("providerId") and r["status"] not in ("rejected", "cancelled")), None)
                owned = next((b["id"] for b in STATE.books.values() if b["title"] == item.get("title")), None)
                out.append({"ownedBookId": owned, "existingRequestId": existing and existing["id"],
                            "existingRequestStatus": existing and existing["status"], "alreadySubscribed": bool(existing)})
            return self.send(200, out)
        if path == "/book-requests/summary":
            counts = {}
            for r in STATE.requests.values():
                counts[r["status"]] = counts.get(r["status"], 0) + 1
            return self.send(200, counts)
        if path == "/book-requests" and self.command == "POST":
            if not body.get("title") or not body.get("providerId"):
                return self.error(400, "title and providerId are required")
            rid = STATE.next_request
            STATE.next_request += 1
            now = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime())
            item = {"id": rid, "status": "pending", "title": body["title"], "authors": body.get("authors", []),
                    "providerId": body["providerId"], "matchedBookId": None, "createdAt": now, "updatedAt": now,
                    "dismissed": False}
            STATE.requests[rid] = item
            return self.send(201, {"request": item, "subscribed": True})
        if path == "/book-requests":
            limit = int(query.get("limit", 20))
            items = [r for r in sorted(STATE.requests.values(), key=lambda r: -r["id"])
                     if not r["dismissed"] and (not query.get("status") or r["status"] == query["status"])]
            return self.send(200, {"items": items[:limit], "total": len(items)})
        m = re.fullmatch(r"/book-requests/(\d+)(/cancel|/dismiss)?", path)
        if m and int(m.group(1)) in STATE.requests:
            item = STATE.requests[int(m.group(1))]
            if m.group(2) == "/cancel":
                item["status"] = "cancelled"
            elif m.group(2) == "/dismiss":
                item["dismissed"] = True
                return self.send(204)
            return self.send(200, item)
        return self.error(404, "Not Found")

    def search(self, query):
        if not query.get("title") and not query.get("author") and not query.get("isbn"):
            return self.error(400, "a title, author or ISBN is required")
        events = ('event: provider-status\ndata: {"provider":"openlibrary","outcome":"ok"}\n\n'
                  'data: {"provider":"openlibrary","providerId":"OL1","title":"%s","authors":["Some Author"]}\n\n'
                  'data: {"provider":"openlibrary","providerId":"OL2","title":"%s II","authors":["Some Author"]}\n\n'
                  % (query.get("title", "Untitled"), query.get("title", "Untitled")))
        self.send(200, raw=events.encode(), ctype="text/event-stream")

    # ---- /api/v1/koreader routes (sync login) ----------------------------
    def koreader(self, path, query, body):
        ko = STATE.ko
        if path == "/users/auth":
            return self.send(200, {"authorized": "OK", "username": KO_USER})
        if path == "/plugin/version":
            return self.send(200, {"pluginVersion": "2.6.3", "serverVersion": "3.13.0", "capabilities": CAPABILITIES})
        if path == "/plugin/catalog/root":
            return self.send(200, {"sections": ["recent", "all"]})
        if path == "/plugin/catalog/dashboard":
            return self.send(200, {"sections": [{"type": "recent", "books": [STATE.book_json(b) for b in STATE.books.values()]}]})
        if path == "/plugin/catalog/books":
            return self.send(200, {"items": [STATE.book_json(b) for b in STATE.books.values()], "total": len(STATE.books)})
        if path == "/plugin/catalog/manifest":
            return self.send(200, {"manifestVersion": "m1", "hasNext": False,
                                   "items": [STATE.book_json(b) for b in STATE.books.values()]})
        m = re.fullmatch(r"/plugin/catalog/books/(\d+)(/thumbnail|/read-status|/rating)?", path)
        if m and int(m.group(1)) in STATE.books:
            book = STATE.books[int(m.group(1))]
            if m.group(2) == "/thumbnail":
                png = b"\x89PNG\r\n\x1a\n" + book["hash"].encode()
                etag = '"t%d"' % book["id"]
                if self.headers.get("If-None-Match") == etag:
                    return self.send(304, headers={"ETag": etag})
                return self.send(200, raw=png, ctype="image/png", headers={"ETag": etag})
            if m.group(2):
                return self.send(200, {"ok": True})
            return self.send(200, STATE.book_json(book))
        m = re.fullmatch(r"/plugin/catalog/files/(\d+)/download", path)
        if m:
            book = next((b for b in STATE.books.values() if b["fileId"] == int(m.group(1))), None)
            return self.download(book, query) if book else self.error(404, "Not Found")
        if path.startswith("/syncs/progress"):
            return self.kosync(path, body)
        if path == "/plugin/match-check":
            matches = [{"hash": h, "bookId": b["id"], "bookFileId": b["fileId"], "positionCompatible": True}
                       for h in body.get("hashes", []) for b in [STATE.book_by_hash(h)] if b]
            return self.send(200, {"matches": matches, "libraryVersion": "lib1"})
        if path == "/plugin/progress":
            results, unmatched = [], []
            for item in body.get("items", []):
                if STATE.book_by_hash(item["hash"]):
                    ko["progress"][item["hash"]] = dict(item, device=body.get("deviceModel"), device_id=body.get("deviceId"))
                    results.append({"hash": item["hash"], "accepted": True})
                else:
                    unmatched.append(item["hash"])
            ko["bulk"].append(body)
            return self.send(200, {"results": results, "unmatched": unmatched})
        if path == "/plugin/annotations/pending":
            return self.send(200, {"pending": [h for h in body.get("hashes", []) if h in ko["inject"]]})
        if path == "/plugin/annotations/exchange":
            return self.exchange(body)
        if path == "/plugin/annotations/exchange-ack":
            for entry in body.get("books", []):
                ko["inject"].pop(entry["hash"], None)
            return self.send(200, {"ok": True})
        if path == "/plugin/page-stats":
            results, unmatched = [], []
            for entry in body.get("books", []):
                if not STATE.book_by_hash(entry["hash"]):
                    unmatched.append(entry["hash"])
                    continue
                ko["stats"].extend(entry["events"])
                results.append({"hash": entry["hash"], "watermark": max(e["startTime"] for e in entry["events"])})
            return self.send(200, {"results": results, "unmatched": unmatched})
        if path == "/plugin/book-states":
            ko["states"].extend(body.get("books", []))
            return self.send(200, {"results": [], "unmatched": []})
        if path == "/plugin/sweeps":
            ko["sweeps"].append(body)
            return self.send(200, {"ok": True})
        return self.error(404, "Not Found")

    def kosync(self, path, body):
        ko = STATE.ko
        if self.command == "PUT":
            ko["progress"][body["document"]] = body
            return self.send(200, {"document": body["document"], "timestamp": body.get("timestamp")})
        entry = ko["progress"].get(path.rsplit("/", 1)[-1])
        if not entry:
            return self.error(404, "Not Found")
        return self.send(200, {k: entry.get(k) for k in ("document", "percentage", "progress", "device", "device_id", "timestamp")})

    def exchange(self, body):
        ko = STATE.ko
        book = body["books"][0]
        stored = ko["annotations"].setdefault(book["hash"], {})
        for change in book.get("changes", []):
            stored[change["datetime"]] = change
        injected = ko["inject"].get(book["hash"], {})
        to_apply = {"add": injected.get("add", []), "edit": [], "delete": []}
        b = STATE.book_by_hash(book["hash"])
        if not b:
            return self.send(200, {"results": [], "unmatched": [book["hash"]]})
        return self.send(200, {"results": [{"hash": book["hash"], "bookId": b["id"], "toApply": to_apply, "more": False}],
                               "unmatched": []})

    def download(self, book, query):
        data = book["data"]
        headers = {"X-BookOrbit-File-Hash": book["hash"], "ETag": DOWNLOAD_VARIANT_ETAG, "Accept-Ranges": "bytes"}
        rng = self.headers.get("Range")
        m = re.fullmatch(r"bytes=(\d+)-(\d*)", rng or "")
        if not query.get("variant") or not m or self.headers.get("If-Range", DOWNLOAD_VARIANT_ETAG) != DOWNLOAD_VARIANT_ETAG:
            return self.send(200, raw=data, ctype="application/epub+zip", headers=headers)
        first = int(m.group(1))
        if first >= len(data):
            return self.error(416, "Range Not Satisfiable")
        last = min(len(data) - 1, int(m.group(2) or len(data) - 1))
        headers["Content-Range"] = "bytes %d-%d/%d" % (first, last, len(data))
        return self.send(206, raw=data[first:last + 1], ctype="application/epub+zip", headers=headers)


def serve(port=0):
    server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    return server


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=0)
    args = ap.parse_args()
    srv = serve(args.port)
    print(srv.server_address[1], flush=True)
    srv.serve_forever()
