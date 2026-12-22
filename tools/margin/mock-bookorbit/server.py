#!/usr/bin/env python3
"""Mock BookOrbit server for Margin's tests (python3 stdlib only).

Implements just the routes Margin's service calls (docs/bookorbit-api.md) with
both auth schemes: an API key (Bearer or X-Api-Key) for general /api/v1 routes
and the KOReader sync login (x-auth-user / x-auth-key = md5(password)) for
/api/v1/koreader/... routes. Reader 1 can also sign in with the password PASSWORD,
which opens a session (Bearer) that makes API keys and the sync login. Books are two tiny generated EPUBs, or with --demo
about 30 public-domain books with covers, series, collections and requests
(demo.py, needs Pillow). Fields the doc only names follow BookOrbit v3.13.0's
packages/types/src/koreader.ts and book-request.ts. Like the real server, list
routes answer 400 to query parameters they don't know.

    python3 tools/margin/mock-bookorbit/server.py [--port 0] [--demo]   # prints the port

Test controls (not part of BookOrbit):
    POST /__mock/reset
    POST /__mock/requests/<id>   {"status": "available", "matchedBookId": 2}
    POST /__mock/account         {"defaultPassword": true}   changes what signing in with a password finds, see State.account
    POST /__mock/failing         {"providers": ["google"]}   sources that fail in every search
    POST /__mock/permissions     {"user": 3, "permissions": ["book_request_access"]}   changes that user's keys
    POST /__mock/copies          {"delay": 5, "releases": [], "sources": 0, "silent": false}   what release searches answer
    POST /__mock/libraries       {"names": ["Books"], "default": null}   where requested books can go
    POST /__mock/annotations/<hash>  {"add": [...]}   queued for the next exchange
    GET  /__mock/covers/<name>   a --demo cover, where search results and requests point coverUrl
    GET  /__mock/state           what the server received (progress, annotations,
                                 page stats, states, sweeps, last request headers)
"""
import argparse
import datetime
import hashlib
import io
import json
import random
import re
import secrets
import sys
import threading
import time
import unicodedata
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, quote, unquote, urlencode, urlparse

API_KEY = "bok_" + "a" * 49
# key -> user id, can write, permissions. The default key, a read-only one, one without the permission, and another reader's.
KEYS = {API_KEY: (1, True, ["koreader_sync", "book_request_access"]), "bok_" + "r" * 49: (1, False, ["koreader_sync", "book_request_access"]),
        "bok_" + "n" * 49: (1, True, ["koreader_sync"]), "bok_" + "b" * 49: (2, True, ["book_request_access"]),
        # Someone who approves, someone who chooses copies for their own requests, and an owner who may do both.
        "bok_" + "p" * 49: (3, True, ["book_request_access", "manage_book_requests"]),
        "bok_" + "s" * 49: (4, True, ["book_request_access", "book_request_self_fulfill"]),
        "bok_" + "w" * 49: (1, True, ["book_request_access", "manage_book_requests", "book_request_self_fulfill"])}
USERS = {1: ("reader", "Ann Reader"), 2: ("bob", "Bob Reader"), 3: ("cam", "Cam Keeper"), 4: ("dee", "Dee Chooser")}
PASSWORD = "correct horse"  # of reader 1's account and, as it happens, of their sync login
KO_USER = "reader"
KO_KEY = hashlib.md5(PASSWORD.encode()).hexdigest()
DOWNLOAD_VARIANT_ETAG = '"v1"'
CATALOG_BASE = "/api/v1/koreader/plugin/catalog"
READING, FINISHED = ("reading", "rereading", "on_hold"), ("read", "skimmed", "abandoned")
READ_STATUSES = ("unread", "want_to_read", "reading", "on_hold", "read", "abandoned")
# KOReader's sidecar statuses and BookOrbit's (server: koreader-plugin.service.ts).
FROM_DEVICE = {"reading": "reading", "complete": "read", "abandoned": "abandoned"}
TO_DEVICE = {"read": "complete", "skimmed": "complete", "on_hold": "abandoned", "abandoned": "abandoned"}
ACTIVE_REQUESTS = ("pending", "approved", "searching", "grabbed", "downloading", "importing", "needs_review")
REQUEST_FIELDS = {"mediaKind", "title", "subtitle", "authors", "seriesName", "seriesIndex", "isbn10", "isbn13", "publishedYear",
                  "language", "coverUrl", "providerKey", "providerId", "metadataSources", "note", "preferredFormats",
                  "targetLibraryId", "targetFolderId", "targetBookId", "selfServe"}  # userId is for approvers; Potato never sends it
FILTERS = {"q", "readStatus", "format", "ids", "libraryId", "collectionId", "smartScopeId", "author", "series", "seriesId"}
BOOK_PARAMS = FILTERS | {"page", "offset", "size", "sort", "order", "buckets"}
DEMO = None  # the demo module, when running with --demo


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


def plugin_package(origin, sync):
    """BookOrbit's KOReader plugin with the reader's sync login in it (server: koreader-package.service.ts)."""
    quoted = lambda v: '"%s"' % v.replace("\\", "\\\\").replace('"', '\\"').replace("\r", "\\r").replace("\n", "\\n")
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("bookorbit.koplugin/main.lua", 'local PLUGIN_VERSION = "2.6.3"\n')
        z.writestr("bookorbit.koplugin/bookorbit_provision.lua", "\n".join([
            "-- Generated by BookOrbit. Applied automatically when KOReader starts, then removed.", "return {",
            "    server_url = %s," % quoted(origin), "    username = %s," % quoted(sync["username"]),
            "    userkey = %s," % quoted(sync["key"]), "    generated_at = %s," % quoted(iso(time.time())), "}", ""]))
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


def iso(t):
    return time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(t))


def fold(text):
    """Case- and accent-insensitive form, for search and sorting."""
    return "".join(c for c in unicodedata.normalize("NFKD", text or "") if not unicodedata.combining(c)).casefold()


def sort_name(author):
    first, _, last = author.rpartition(" ")
    return fold(last + " " + first)


def bucket(status):
    return "reading" if status in READING else "finished" if status in FINISHED else "unread"


def letter(text):
    initial = fold(text)[:1].upper()
    return initial if "A" <= initial <= "Z" else "#"


def jump_buckets(names):
    first = {}
    for index, name in enumerate(names):
        first.setdefault(letter(name), index)
    return [{"key": key, "index": index} for key, index in first.items()]


class BadRequest(Exception):
    pass


def number(query, key, default=None, low=1, high=2 ** 31):
    try:
        value = int(query.get(key, default)) if query.get(key, default) is not None else None
    except (TypeError, ValueError):
        raise BadRequest("%s must be an integer number" % key)
    if value is not None and not low <= value <= high:
        raise BadRequest("%s must be between %d and %d" % (key, low, high))
    return value


def choice(query, key, allowed, default=None):
    value = query.get(key, default)
    if value is not None and value not in allowed:
        raise BadRequest("%s must be one of the following values: %s" % (key, ", ".join(allowed)))
    return value


def only(query, allowed):
    unknown = sorted(set(query) - set(allowed))
    if unknown:
        raise BadRequest("property %s should not exist" % unknown[0])


def id_list(value):
    return [int(v) for v in (value.split(",") if isinstance(value, str) else value) if str(v).strip().isdigit()]


class State:
    def __init__(self):
        self.lock = threading.Lock()
        self.now = time.time()
        self.books, self.collections, self.series, self.authors = {}, [], [], []
        self.ko = {"progress": {}, "annotations": {}, "inject": {}, "stats": [], "states": [], "sweeps": [],
                   "bulk": [], "last_headers": {}}
        self.requests = {}
        self.hidden = set()  # (request id, user id)
        self.failing = []
        self.permissions = {}  # user id -> what a test changed them to
        self.libraries, self.default_library = ["Books", "Children"], 1
        self.copies = {"delay": 0, "releases": None, "sources": 3, "silent": True}
        self.found, self.attempts = {}, {}  # request id -> the last release list, and what was tried
        self.settings = {}
        self.account = {
            "permissions": ["koreader_sync", "api_keys", "book_request_access"], "superuser": False, "defaultPassword": False,
            "passwordLogin": True, "singleSignOn": False, "locked": 0,  # seconds
            "keysEnabled": True, "keyLimit": 25, "keyDays": None,  # the server's cap on a key's life
            # The sync login, or None. "packable" is False for one from before BookOrbit kept its md5.
            "sync": {"username": KO_USER, "key": KO_KEY, "packable": True, "enabled": True}, "takenNames": []}
        self.keys = dict(KEYS)
        self.made_keys, self.sessions, self.logins = {}, {}, []  # key id -> record, access token -> refresh token
        self.next_request = 1
        if DEMO:
            self.seed_demo()
        else:
            for title, author in [("Mock Book One", "Ann Author"), ("Mock Book Two", "Bob Writer")]:
                data = make_epub(title, author, len(self.books) + 1)
                self.add_book({"title": title, "authors": [author], "added": 2 - len(self.books)}, data)

    def add_book(self, spec, data):
        book_id = len(self.books) + 1
        added = self.now - spec["added"] * 86400
        percent = spec.get("percent")
        if spec.get("series") and spec["series"] not in self.series:
            self.series.append(spec["series"])
        self.authors += [a for a in spec["authors"] if a not in self.authors]
        self.books[book_id] = {
            "id": book_id, "title": spec["title"], "authors": spec["authors"], "data": data,
            "fileId": book_id * 10, "hash": partial_md5(data), "added": added, "updated": added,
            "series": spec.get("series"), "index": spec.get("index"), "status": spec.get("status"), "percent": percent,
            "read": None if percent is None else max(added, self.now - spec.get("read_days", spec["added"] * 0.5) * 86400),
            "rating": spec.get("rating"), "review": None, "about": spec.get("about"), "year": spec.get("year"),
            "genres": spec.get("genres", []), "collections": spec.get("collections", []),
            "language": spec.get("language", "en"), "cover": spec.get("cover", True), "spec": spec,
        }
        return self.books[book_id]

    def seed_demo(self):
        self.collections = DEMO.COLLECTIONS
        for spec, data, chapters in DEMO.library():
            book = self.add_book(spec, data)
            if chapters:
                self.seed_position(book, [c for c in chapters if not c["part"]])
        works = {w["title"]: w for w in DEMO.BOOKS + DEMO.CANDIDATES}
        for title, status, asked, changed, note in reversed(DEMO.REQUESTS):  # oldest first, so ids follow dates
            item = self.add_request(dict(self.candidate(works[title]), title=title), status)
            decided = iso(self.now - changed * 86400) if status != "pending" else None
            item.update(createdAt=iso(self.now - asked * 86400), updatedAt=iso(self.now - changed * 86400), decidedAt=decided)
            item[{"rejected": "decisionNote", "pending": "note"}.get(status, "statusReason")] = note
            if status == "failed":
                item["failureCode"] = "ALL_TRIED"
            if status == "available":
                item["matchedBookId"] = next(b["id"] for b in self.books.values() if b["title"] == title)

    def seed_position(self, book, chapters):
        """A position (and two highlights) made elsewhere, for books in progress."""
        if book["status"] != "reading":
            return
        fraction = book["percent"] / 100
        at = chapters[min(len(chapters) - 1, int(fraction * len(chapters)))]
        self.ko["progress"][book["hash"]] = {
            "document": book["hash"], "percentage": fraction, "device": "web", "device_id": "bookorbit-web",
            "progress": "/body/DocFragment[%d]/body/p[%d]/text().0" % (at["spine"], len(at["paragraphs"]) // 2),
            "timestamp": int(book["read"])}
        first, adds = chapters[0], []
        for n, (color, note) in enumerate([("yellow", None), ("blue", "Worth coming back to.")], 1):
            text = first["paragraphs"][n - 1]
            text = text[:max(text.find(". ") + 1, 0) or 80]
            pos = "/body/DocFragment[%d]/body/p[%d]/text()." % (first["spine"], n)
            made = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(book["read"] - 3600 + n * 60))
            adds.append({"serverId": book["id"] * 100 + n, "version": 1, "datetime": made, "datetimeUpdated": made,
                         "drawer": "lighten", "color": color, "text": text, "note": note, "chapter": first["title"],
                         "posFormat": "xpointer", "pos0": pos + "0", "pos1": pos + str(len(text)), "pageno": None})
        self.ko["inject"][book["hash"]] = {"add": adds}

    # ---- requests ----
    def candidate(self, work):
        """A metadata search result. coverUrl is a path until the handler knows the host."""
        fields = {"provider": "openLibrary",
                  "providerId": "mock-" + hashlib.md5((work["title"] + work.get("language", "")).encode()).hexdigest()[:8],
                  "title": work["title"], "authors": work["authors"], "description": work.get("about"),
                  "publishedYear": work["year"], "language": work.get("language", "en"), "seriesName": work.get("series"),
                  "seriesIndex": work.get("index"), "genres": work.get("genres"),
                  "coverUrl": work["cover"] and "/__mock/covers/" + quote(work["title"], safe="")}
        return {k: v for k, v in fields.items() if v is not None}

    def add_request(self, body, status="pending", user=1):
        now = iso(time.time())
        index = body.get("seriesIndex")
        item = {"id": self.next_request, "userId": user, "requesterUsername": USERS[user][0], "requesterName": USERS[user][1],
                "mediaKind": body.get("mediaKind", "ebook"), "status": status, "title": body["title"],
                "authors": body.get("authors") or [], "seriesIndex": int(index) if index is not None else None,
                "providerKey": body.get("providerKey") or body.get("provider"), "providerId": body.get("providerId"),
                "metadataSources": body.get("metadataSources") or [], "preferredFormats": body.get("preferredFormats") or ["epub"],
                "matchedBookId": None, "targetBookId": None, "statusReason": None, "failureCode": None, "failureMeta": None,
                "decisionNote": None, "decidedAt": None, "decidedByUserId": None, "decidedByUsername": None, "decidedByName": None,
                "targetLibraryId": None, "targetLibraryName": None, "targetFolderId": None, "bookDockFileId": None,
                "selfServe": False, "fulfillerUserId": None, "subscribers": [], "download": None,
                "companionRequestId": None, "createdAt": now, "updatedAt": now}
        for key in ("subtitle", "seriesName", "isbn10", "isbn13", "publishedYear", "language", "coverUrl", "note"):
            item[key] = body.get(key)
        self.requests[self.next_request] = item
        self.next_request += 1
        return item

    def releases(self, title, author):
        """What the made-up sources have for a book, scored the way BookOrbit scores. Best first."""
        slug = fold(title).replace(" ", "-")

        def one(guid, name, score, match, **fields):
            size, seeders = fields.get("sizeBytes", 600000), fields.get("seeders")
            formats = fields.pop("formats", ["epub"])
            reasons = [{"code": "authorMatch" if match > 40 else "titleMatch", "points": match}]
            reasons.append({"code": "knownFormat", "points": 6, "detail": formats[0]} if formats else {"code": "unknownFormat", "points": 2})
            if size:
                reasons.append({"code": "expectedSize", "points": 10} if size > 20000 else
                               {"code": "suspiciousSize", "points": -25, "detail": "%d KB" % (size // 1000)})
            if seeders:
                reasons.append({"code": "seeders", "points": 5, "detail": str(seeders)})
            if fields.get("fileCount", 1) > 12:
                reasons.append({"code": "likelySeveralBooks", "points": -5, "detail": str(fields["fileCount"])})
            return dict({"indexerId": 1, "indexerName": "Source one", "guid": slug + "~" + guid, "title": name, "infoUrl": None,
                         "sizeBytes": size, "seeders": seeders, "leechers": None, "format": formats[0] if formats else None,
                         "formats": formats, "language": "en", "narrators": [], "series": [], "abridged": None, "dramatized": False,
                         "grabs": None, "hasCover": False, "fileCount": 1, "freeleech": False, "vipOnly": False,
                         "alreadyGrabbed": False, "publishedAt": None, "audio": None, "score": score, "tier": None, "tierName": None,
                         "profileMismatch": None, "reasons": reasons}, **fields)
        three = {"indexerId": 3, "indexerName": "The third source, which has a rather long name of its own"}
        return [
            one("best", "%s - %s (epub)" % (title, author), 88, 61, seeders=40, grabs=210),
            one("paid", "%s - %s, illustrated edition with a foreword and notes (epub, mobi)" % (title, author), 88, 61, seeders=8,
                vipOnly=True, freeleech=True, formats=["epub", "mobi", "azw3", "pdf"], **three),
            one("scan", "%s - %s scanned" % (title, author), 84, 61, seeders=12, formats=["pdf"], sizeBytes=38000000),
            one("few", "%s by %s" % (title, author), 81, 61, seeders=3, **three),
            one("quiet", "%s (%s)" % (title, author), 79, 61, language=None, sizeBytes=None),
            one("other", "Another Book - %s (epub)" % author, 41, 18, seeders=9),
            one("tiny", "%s - %s" % (title, author), 40, 61, formats=[], sizeBytes=4000, language=None, seeders=9),
            one("pack", "%s collected works" % author, 39, 18, seeders=25, fileCount=31, sizeBytes=22000000),
        ]

    def goals(self):
        """Goals data; --demo adds a year of made-up reading that ends in a six-day streak."""
        today = datetime.date.today()
        start = today - datetime.timedelta(days=370)
        minutes = [0] * 371
        if DEMO:
            rng = random.Random(7)
            for i in range(371):
                month = (start + datetime.timedelta(days=i)).month
                if rng.random() < 0.35 + 0.05 * (month % 6):
                    minutes[i] = rng.randint(8, 30 + 6 * (month % 5))
            minutes[-7:] = [0, 35, 18, 41, 26, 33, 22]
        seconds = [0] * 371
        for event in self.ko["stats"]:
            index = (datetime.date.fromtimestamp(event["startTime"]) - start).days
            if 0 <= index < 371:
                seconds[index] += event["durationSeconds"]
        minutes = [m + round(s / 60) for m, s in zip(minutes, seconds)]
        streak = longest = run = 0
        for count in minutes:
            run = run + 1 if count else 0
            longest = max(longest, run)
        for count in reversed(minutes[:-1] if not minutes[-1] else minutes):
            if not count:
                break
            streak += 1
        finished = self.ordered([b for b in self.books.values() if b["status"] == "read"], "recently_updated", None)
        next_badge = {"key": "genres_5", "groupKey": "genres", "name": "Genre Curious", "description": "Read books in 5 genres",
                      "rarity": "common", "iconName": "compass", "threshold": 5, "currentProgress": 4, "awardedAt": None}
        latest = {"key": "abandoned_1", "groupKey": None, "name": "It's Not You, It's Me", "description": "Abandon a book",
                  "rarity": "common", "iconName": "heart-crack", "threshold": None, "currentProgress": None,
                  "awardedAt": iso(self.now - 7 * 86400)}
        return {
            "readingGoal": {"goalBooks": self.settings.get("dashboardConfig", {}).get("readingGoal"),
                            "completedBooks": len(finished), "year": today.year},
            "readingStreak": {"currentStreak": streak, "longestStreak": longest, "lastSevenDays": [m > 0 for m in minutes[-7:]]},
            "readingYear": {"startDate": start.isoformat(), "minutes": minutes},
            "finishedThisYear": [dict(self.book_json(b), finishedOn=today.isoformat()) for b in finished],
            "achievements": {"earned": 12 if DEMO else 0, "total": 87, "next": next_badge, "latest": latest if DEMO else None}}

    # ---- catalogue ----
    def genres(self):
        names = list(dict.fromkeys(g for b in self.books.values() for g in b["genres"]))
        out = []
        for i, name in enumerate(names, 1):
            books = self.ordered([b for b in self.books.values() if name in b["genres"]], "recently_added", None)
            states = [bucket(b["status"]) for b in books]
            out.append({"id": i, "name": name, "bookCount": len(books), "readCount": states.count("finished"),
                        "readingCount": states.count("reading"), "libraryCount": 1, "lastAddedAt": iso(books[0]["added"]),
                        "coverBookIds": [b["id"] for b in books if b["cover"]][:3]})
        return out

    def book_by_hash(self, h):
        return next((b for b in self.books.values() if b["hash"] == h), None)

    def move(self, book, fraction):
        """A device pushed a position: the catalogue follows it."""
        book["percent"], book["read"] = round(fraction * 100, 2), time.time()
        if bucket(book["status"]) == "unread":
            book["status"] = "reading"

    def filtered(self, query):
        only(query, BOOK_PARAMS | {"excludeIds", "cursor", "deviceId", "variant"})
        books = list(self.books.values())
        status = choice(query, "readStatus", ("unread", "reading", "finished"))
        if status:
            books = [b for b in books if bucket(b["status"]) == status]
        if query.get("q"):
            q = fold(str(query["q"]).strip())
            books = [b for b in books if any(q in fold(t) for t in [b["title"], b["series"]] + b["authors"])]
        if query.get("format") and query["format"].strip().lower() != "epub":
            books = []
        if query.get("ids") not in (None, ""):
            wanted = id_list(query["ids"])
            books = [b for b in books if b["id"] in wanted]
        if query.get("excludeIds"):
            dropped = set(id_list(query["excludeIds"]))
            books = [b for b in books if b["id"] not in dropped]
        if number(query, "libraryId", 1) != 1 or number(query, "smartScopeId"):
            books = []
        collection = number(query, "collectionId")
        if collection:
            name = self.collections[collection - 1] if collection <= len(self.collections) else None
            books = [b for b in books if name in b["collections"]]
        if query.get("author"):
            books = [b for b in books if query["author"] in b["authors"]]
        series = number(query, "seriesId")
        if series:
            query = dict(query, series=self.series[series - 1] if series <= len(self.series) else "\0")
        if query.get("series"):
            books = [b for b in books if b["series"] == query["series"]]
        return books

    def ordered(self, books, sort, order):
        keys = {
            "title": lambda b: fold(b["title"]),
            "author": lambda b: (sort_name(b["authors"][0]) if b["authors"] else None),
            "published": lambda b: b["year"],
            "series": lambda b: b["series"] and fold(b["series"]),
            "recently_added": lambda b: b["added"], "recently_updated": lambda b: b["updated"], "recently_read": lambda b: b["read"],
        }
        key = keys[sort]
        down = (order or ("desc" if sort.startswith("recently") else "asc")) == "desc"
        ties = sorted(books, key=lambda b: (fold(b["title"]) if sort in ("author", "published") else "", b["id"]))
        if sort == "series":
            ties = sorted(books, key=lambda b: float(b["index"] or 0), reverse=down)
        return (sorted((b for b in ties if key(b) is not None), key=key, reverse=down)
                + [b for b in ties if key(b) is None])  # books without the value go last either way

    def page(self, query, linkable=True):
        size, page = number(query, "size", 20, 1, 100), number(query, "page", 1)
        sort = choice(query, "sort", ("title", "author", "published", "recently_added", "recently_updated", "recently_read",
                                      "series"), "recently_added")
        order = choice(query, "order", ("asc", "desc"))
        by_offset = query.get("offset") is not None
        offset = number(query, "offset", (page - 1) * size, 0)
        books = self.ordered(self.filtered(query), sort, order)
        out = dict({"items": [self.book_json(b) for b in books[offset:offset + size]], "total": len(books)},
                   **self.links(CATALOG_BASE + "/books", query, page, size, offset, by_offset, len(books), linkable))
        out["seriesSummary"] = None
        if query.get("series") or query.get("seriesId"):
            out["seriesSummary"] = {"total": len(books), "finished": sum(bucket(b["status"]) == "finished" for b in books),
                                    "reading": sum(bucket(b["status"]) == "reading" for b in books)}
        if query.get("author"):
            found = query["author"] in self.authors
            out["authorSummary"] = {
                "id": self.authors.index(query["author"]) + 1, "name": query["author"], "description": None, "birthYear": None,
                "deathYear": None, "hasPhoto": False, "photoUrl": None} if found else None
        if query.get("buckets") in ("1", "true", True) and sort in ("title", "author"):
            names = [b["title"] if sort == "title" else sort_name(b["authors"][0]) if b["authors"] else "" for b in books]
            out["buckets"] = jump_buckets(names)
        return out

    def links(self, base, query, page, size, offset, by_offset, total, linkable=True):
        def link(change):
            params = {k: v for k, v in dict(query, **change).items() if v not in (None, "")}
            return base + "?" + urlencode(params) if linkable else None
        out = {"page": offset // size + 1, "size": size, "hasNext": offset + size < total, "hasPrevious": offset > 0}
        if by_offset:
            out["offset"] = offset
        back = {"offset": max(0, offset - size)} if by_offset else {"page": page - 1}
        ahead = {"offset": offset + size} if by_offset else {"page": page + 1}
        out["nextUrl"] = link(ahead) if out["hasNext"] else None
        out["previousUrl"] = link(back) if out["hasPrevious"] else None
        return out

    def root(self):
        def entry(key, title, **target):
            return dict({"id": key, "title": title, "section": key}, **target)
        section = lambda key, title: entry(key, title, href="%s/sections/%s" % (CATALOG_BASE, key))
        return [entry("continue-reading", "Continue reading", booksHref=CATALOG_BASE + "/books?sort=recently_read&readStatus=reading"),
                entry("recent", "Recently added", booksHref=CATALOG_BASE + "/books?sort=recently_added"),
                section("libraries", "Libraries"), section("collections", "Collections"), section("smart-scopes", "SmartScopes"),
                section("authors", "Authors"), section("series", "Series"),
                entry("all-books", "All Books", booksHref=CATALOG_BASE + "/books?sort=title")]

    def preview_json(self, b):
        item = self.book_json(b)
        return {k: item[k] for k in ("id", "title", "hasCover", "thumbnailUrl", "seriesIndex", "progressPercentage", "readStatus",
                                     "lastReadAt", "addedAt", "updatedAt")}

    def shelf(self, section, entry_id, title, books, href, **extra):
        newest = self.ordered(books, "recently_added", None)[:3]
        return dict({"id": entry_id, "title": title, "section": section, "count": len(books),
                     "booksHref": CATALOG_BASE + "/books?" + urlencode(href),
                     "readingCount": sum(bucket(b["status"]) == "reading" for b in books),
                     "previewBooks": [self.preview_json(b) for b in newest]}, **extra)

    def section(self, section, query):
        only(query, {"page", "offset", "size", "q", "sort", "filter"})
        books = list(self.books.values())
        if section == "libraries":
            return {"section": section, "items": [self.shelf(section, "1", "Books", books, {"libraryId": 1, "sort": "title"})]}
        if section == "collections":
            return {"section": section, "items": [
                self.shelf(section, str(i), name, [b for b in books if name in b["collections"]], {"collectionId": i, "sort": "title"})
                for i, name in enumerate(self.collections, 1)]}
        if section == "smart-scopes":
            return {"section": section, "items": []}
        if section not in ("authors", "series"):
            raise BadRequest("Unknown catalog section")
        items = []
        for i, name in enumerate(self.authors if section == "authors" else self.series, 1):
            mine = [b for b in books if (name in b["authors"] if section == "authors" else name == b["series"])]
            states = [bucket(b["status"]) for b in mine]
            extra = {"finishedCount": states.count("finished"), "letter": letter(sort_name(name) if section == "authors" else name)}
            if section == "authors":
                names = {b["series"] for b in mine if b["series"]}
                extra.update(authorId=i, hasPhoto=False, photoUrl=None, seriesName=min(names) if names else None)
                items.append(self.shelf(section, name, name, mine, {"author": name, "sort": "title"}, **extra))
            else:
                mine = self.ordered(mine, "series", None)
                extra.update(seriesId=i, authorNames=list(dict.fromkeys(b["authors"][0] for b in mine if b["authors"]))[:2],
                             memberStates=[bucket(b["status"]) for b in mine], expectedCount=None)
                items.append(self.shelf(section, "series:%d" % i, name, mine, {"seriesId": i, "sort": "series"}, **extra))
        q, wanted = (query.get("q") or "").strip(), choice(query, "filter", ("reading", "finished"))
        if q:
            items = [e for e in items if fold(q) in fold(e["title"])]
        if wanted == "finished":
            items = [e for e in items if e["finishedCount"] == e["count"] or (section == "authors" and e["finishedCount"])]
        elif wanted == "reading":
            items = [e for e in items if e["readingCount"] or (section == "series" and 0 < e["finishedCount"] < e["count"])]
        sort = choice(query, "sort", ("name", "name_desc", "books"), "name")
        by_name = lambda e: sort_name(e["title"]) if section == "authors" else fold(e["title"])
        items.sort(key=by_name, reverse=sort == "name_desc")
        if sort == "books":
            items.sort(key=lambda e: -e["count"])
        size, page = number(query, "size", 60, 1, 100), number(query, "page", 1)
        offset = number(query, "offset", (page - 1) * size, 0)
        out = dict({"section": section, "items": items[offset:offset + size], "total": len(items), "query": q or None, "sort": sort,
                    "filter": wanted},
                   **self.links("%s/sections/%s" % (CATALOG_BASE, section), query, page, size, offset,
                                query.get("offset") is not None, len(items)))
        if sort != "books":
            out["buckets"] = jump_buckets([by_name(e) for e in items])
        return out

    def dashboard_section(self, kind):
        books = list(self.books.values())
        if kind == "random":
            books = random.sample(books, min(12, len(books)))
        elif kind == "recently-added":
            books = self.ordered(books, "recently_added", None)
        elif kind == "want-to-read":
            books = self.ordered([b for b in books if b["status"] == "want_to_read"], "recently_updated", None)
        elif kind == "up-next-in-series":
            series = [self.ordered([b for b in books if b["series"] == name], "series", None) for name in self.series]
            series = [members for members in series if any(bucket(b["status"]) != "unread" for b in members)]
            books = [b for b in (next((b for b in members if bucket(b["status"]) == "unread"), None) for members in series) if b]
        elif kind == "smart-scope":
            books = []
        else:
            raise BadRequest("Unknown dashboard section")
        return {"type": kind, "smartScopeId": None, "books": [self.book_json(b) for b in books[:12]]}

    def dashboard(self, query):
        only(query, {"section", "smartScopeId"})
        books = list(self.books.values())
        reading = [b for b in books if bucket(b["status"]) == "reading"]
        out = {
            "generatedAt": iso(time.time()), "username": USERS[1][0], "displayName": "Ann Reader", "totalBooks": len(books),
            "browseCounts": {"inProgress": len(reading), "libraries": 1, "authors": len(self.authors), "series": len(self.series),
                             "collections": len(self.collections), "smartScopes": 0},
            "sections": self.root(),
            "continueReading": [self.book_json(b) for b in self.ordered(reading, "recently_read", None)[:5]],
            "discover": [] if query.get("section") else self.dashboard_section("random")["books"],
            "highlightOfTheDay": None, "yearAgo": None}
        out.update(self.goals())
        if query.get("section"):
            out["section"] = self.dashboard_section(query["section"])
        return out

    def file_json(self, b, manifest=False):
        folder = "Series/%s/%05.2f - " % (b["series"], float(b["index"])) if b["series"] else \
            "Standalone/" + (b["authors"][0] + " - " if b["authors"] else "")
        out = {"id": b["fileId"], "format": "epub", "sizeBytes": len(b["data"]), "fileHash": b["hash"], "downloadVariant": "original",
               "contentVersion": iso(b["added"]), "downloadUrl": "%s/files/%d/download" % (CATALOG_BASE, b["fileId"]),
               "devicePath": folder + re.sub(r'[\\/:*?"<>|]', "_", b["title"])[:200] + ".epub",
               "sourceMediaOverlayAvailable": False, "narrationPlaybackAvailable": False}
        if not manifest:
            out.update(role="primary", sourceSizeBytes=len(b["data"]), durationSeconds=None)
        return out

    def book_json(self, b):
        url = "%s/books/%d" % (CATALOG_BASE, b["id"])
        return {"id": b["id"], "title": b["title"], "authors": b["authors"],
                "seriesId": self.series.index(b["series"]) + 1 if b["series"] else None, "seriesName": b["series"],
                "seriesIndex": b["index"], "progressPercentage": b["percent"], "lastReadAt": b["read"] and iso(b["read"]),
                "readStatus": b["status"], "formats": ["epub"], "hasCover": bool(b["cover"]),
                "thumbnailUrl": url + "/thumbnail" if b["cover"] else None, "detailUrl": url,
                "addedAt": iso(b["added"]), "updatedAt": iso(b["updated"])}

    def manifest_json(self, b):
        return {"id": b["id"], "title": b["title"], "authors": b["authors"], "seriesName": b["series"], "seriesIndex": b["index"],
                "formats": ["epub"], "files": [self.file_json(b, manifest=True)]}

    def detail_json(self, b):
        related = lambda o: {k: v for k, v in self.book_json(o).items()
                             if k in ("id", "title", "authors", "seriesIndex", "hasCover", "thumbnailUrl", "detailUrl", "updatedAt")}
        books = self.ordered(self.books.values(), "series", None)
        members = [o for o in books if b["series"] and o["series"] == b["series"]]
        others = [o for o in books if o is not b]
        shelves = [("series", "More in series", [o for o in others if o in members]),
                   ("author", "Also by this author", [o for o in others if set(o["authors"]) & set(b["authors"])]),
                   ("similar", "Similar books", [o for o in others if o not in members and not set(o["authors"]) & set(b["authors"])
                                                 and set(o["genres"]) & set(b["genres"])])]
        position = self.ko["progress"].get(b["hash"])
        return dict(self.book_json(b), **{
            "subtitle": None, "description": b["about"], "publisher": None, "publishedDate": None, "publishedYear": b["year"],
            "language": b["language"], "isbn10": None, "isbn13": None, "libraryId": 1, "libraryName": "Books", "rating": b["rating"],
            "pageCount": None, "collections": [{"id": i, "name": n} for i, n in enumerate(self.collections, 1) if n in b["collections"]],
            "genres": b["genres"], "tags": [],
            "progress": None if b["percent"] is None else {
                "fileId": b["fileId"], "percentage": b["percent"], "koreaderProgress": position and position.get("progress"),
                "updatedAt": iso(b["read"])},
            "files": [self.file_json(b)],
            "relatedSections": [{"id": key, "title": title, "books": [related(o) for o in shelf[:8]]}
                                for key, title, shelf in shelves if shelf],
            "seriesMembers": [{"id": o["id"], "title": o["title"], "seriesIndex": o["index"], "readStatus": o["status"]} for o in members]})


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
            self.session = key if key in STATE.sessions else None
            if self.session:
                self.user, self.can_write, self.permissions = 1, True, list(STATE.account["permissions"])
                return self.user
            self.user, self.can_write, self.permissions = STATE.keys.get(key, (None, False, []))
            self.permissions = [p for p in self.permissions if p in STATE.permissions.get(self.user, self.permissions)]
            return self.user
        sync = STATE.account["sync"]
        return bool(sync) and self.headers.get("x-auth-user") == sync["username"] and self.headers.get("x-auth-key") == sync["key"]

    def dispatch(self):
        self.body = self.read_json()  # always drain the body so keep-alive stays in sync
        url = urlparse(self.path)
        query = {k: v[0] for k, v in parse_qs(url.query).items()}
        path = url.path
        try:
            self.route(path, query)
        except BadRequest as e:
            self.error(400, str(e))

    def route(self, path, query):
        if path.startswith("/__mock/"):
            return self.control(path[8:], query)
        if not path.startswith("/api/v1/"):
            return self.error(404, "Not Found")
        path = path[7:]
        if path == "/health":
            return self.send(200, {"status": "ok"})
        body = self.body
        if path in ("/auth/login-options", "/auth/login", "/auth/logout"):
            with STATE.lock:
                return self.sign_in(path, body)
        managing = path in ("/koreader/credentials", "/koreader/plugin-package")
        scheme = "ko" if path.startswith("/koreader/") and not managing else "key"
        if not self.authorized(scheme):
            return self.error(401, "Unauthorized")
        if scheme == "ko" and not STATE.account["sync"]["enabled"]:
            return self.error(403, "Sync is disabled")
        with STATE.lock:
            if managing or path.startswith("/api-keys"):
                return self.credentials(path, query, body)
            if scheme == "ko":
                STATE.ko["last_headers"] = {k.lower(): v for k, v in self.headers.items() if k.lower() != "x-auth-key"}
                return self.koreader(path[9:], query, body)
            return self.general(path, query, body)

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = dispatch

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
        if path == "account":
            only(body, STATE.account)
            STATE.account.update(body)
            return self.send(200, {})
        if path == "failing":
            STATE.failing = body["providers"]
            return self.send(200, {})
        if path == "permissions":
            STATE.permissions[body["user"]] = body["permissions"]
            return self.send(200, {})
        if path == "copies":
            STATE.copies.update(body)
            return self.send(200, {})
        if path == "libraries":
            STATE.libraries, STATE.default_library = body["names"], body["default"]
            return self.send(200, {})
        m = re.fullmatch(r"annotations/([0-9a-f]{32})", path)
        if m:
            STATE.ko["inject"][m.group(1)] = body
            return self.send(200, {})
        m = re.fullmatch(r"covers/(.+)", path)
        if m and DEMO:
            work = next((w for w in DEMO.BOOKS + DEMO.CANDIDATES if w["title"] == unquote(m.group(1)) and w["cover"]), None)
            if work:
                return self.send(200, raw=DEMO.cover_for(work), ctype="image/jpeg")
        if path == "state":
            ko = dict(STATE.ko)
            ko["requests"] = list(STATE.requests.values())
            ko.update(keys=list(STATE.made_keys.values()), openSessions=len(STATE.sessions), logins=STATE.logins,
                      syncUsername=STATE.account["sync"] and STATE.account["sync"]["username"])
            return self.send(200, ko)
        return self.error(404, "unknown control")

    # ---- signing in with a password ---------------------------------------
    def sign_in(self, path, body):
        account = STATE.account
        if path == "/auth/login-options":
            provider = {"slug": "home", "displayName": "Home", "enabled": True, "iconUrl": None, "clientId": "x", "scopes": "openid"}
            return self.send(200, {"passwordLoginEnabled": account["passwordLogin"], "magicLinkTurnstileSiteKey": None,
                                   "allowRegistration": False, "oidcProviders": [provider] if account["singleSignOn"] else []})
        if path == "/auth/logout":
            only(body, {"refreshToken", "clientKind", "deviceLabel"})
            STATE.sessions = {k: v for k, v in STATE.sessions.items() if v != body.get("refreshToken")}
            return self.send(200, {})
        only(body, {"username", "password", "clientKind", "deviceLabel"})
        STATE.logins.append({k: v for k, v in body.items() if k != "password"})
        if not account["passwordLogin"]:
            return self.error(403, "Password authentication is disabled", "password_auth_disabled")
        username, name = USERS[1]
        if str(body.get("username", "")).lower() != username or body.get("password") != PASSWORD:
            return self.error(401, "Invalid credentials")
        if account["locked"]:
            return self.send(401, {"statusCode": 401, "message": "Account temporarily locked after too many failed sign-in attempts",
                                   "errorCode": "account_locked", "retryAfterSeconds": account["locked"]})
        access, refresh = "jwt." + secrets.token_hex(16), secrets.token_hex(32)
        STATE.sessions[access] = refresh
        out = {"accessToken": access, "accessTokenExpiresAt": iso(time.time() + 900), "sessionId": len(STATE.logins),
               "user": {"id": 1, "username": username, "name": name, "active": True, "isSuperuser": account["superuser"],
                        "isDefaultPassword": account["defaultPassword"], "settings": STATE.settings, "authenticationMethod": "password",
                        "permissions": ["*"] if account["superuser"] else account["permissions"]}}
        if body.get("clientKind") == "native":  # a browser gets it as a cookie
            out.update(refreshToken=refresh, refreshTokenExpiresAt=iso(time.time() + 30 * 86400))
        return self.send(200, out)

    def credentials(self, path, query, body):
        """API keys and the sync login, for a session; the sync login also for an API key."""
        account = STATE.account
        if self.session and account["defaultPassword"]:
            return self.error(403, "Password change required")
        superuser = self.session and account["superuser"]
        if path.startswith("/api-keys"):
            if not self.session:
                return self.error(403, "API keys cannot use this route", "API_KEY_ROUTE_FORBIDDEN")
            if self.command == "DELETE":
                record = STATE.made_keys.get(int(path[10:]) if path[10:].isdigit() else None)
                if not record:
                    return self.error(404, "API key not found")
                STATE.keys.pop(record["token"], None)
                record["revoked"] = True
                return self.send(204)
            if "api_keys" not in self.permissions and not superuser:
                return self.error(403, "Missing permission: api_keys")
            only(body, {"name", "expiresInDays", "access", "permissions", "admin", "libraryIds"})
            if not account["keysEnabled"]:
                return self.error(403, "API keys are turned off on this server", "API_KEYS_DISABLED")
            lacking = [p for p in body.get("permissions", []) if p not in self.permissions and not superuser]
            if lacking:
                return self.error(400, "The owner does not hold: " + ", ".join(lacking), "API_KEY_SCOPE_EXCEEDS_OWNER")
            if account["keyDays"] and (body.get("expiresInDays") or 10 ** 6) > account["keyDays"]:
                return self.error(400, "Keys on this server can last at most %d days" % account["keyDays"], "API_KEY_EXPIRY_EXCEEDS_CAP")
            if sum(not k["revoked"] for k in STATE.made_keys.values()) >= account["keyLimit"]:
                return self.error(409, "A user can have at most %d active API keys" % account["keyLimit"], "API_KEY_LIMIT_REACHED")
            key_id, token = len(STATE.made_keys) + 1, "bok_" + secrets.token_hex(25)[:49]
            STATE.made_keys[key_id] = dict(body, token=token, revoked=False)
            STATE.keys[token] = (1, body.get("access") == "write", body.get("permissions", []))
            return self.send(201, {"key": {"id": key_id, "name": body["name"], "hint": token[-4:], "access": body.get("access", "read"),
                                           "permissions": body.get("permissions", []), "expiresAt": None}, "token": token})
        if "koreader_sync" not in self.permissions and not superuser:
            return self.error(403, "Missing permission: koreader_sync")
        if self.command == "POST" and not self.can_write:
            return self.error(403, "This API key is read-only", "API_KEY_READ_ONLY")
        sync = account["sync"]
        if path == "/koreader/plugin-package":
            origin = re.match(r"https?://[^/]+", query.get("origin", ""))
            if not origin:
                return self.error(400, "origin must be a valid http(s) URL")
            if not sync:
                return self.error(404, "Create KOReader sync credentials first")
            if not sync["packable"]:
                return self.error(400, "Update your KOReader password once to enable the preconfigured download")
            return self.send(200, raw=plugin_package(origin.group(0), sync), ctype="application/zip", headers={"Cache-Control": "no-store"})
        if self.command == "GET":  # an account without one gets an empty answer
            return self.send(200, sync and {"username": sync["username"], "syncEnabled": sync["enabled"], "hideAudioOnlyBooks": False,
                                            "createdAt": iso(STATE.now), "readAloudDelivery": None})
        only(body, {"username", "password", "readAloudDelivery"})
        if not 3 <= len(body.get("username", "")) <= 100 or not 6 <= len(body.get("password", "")) <= 128:
            return self.error(400, "username must be longer than or equal to 3 characters")
        if sync:
            return self.error(409, "KOReader credentials already exist")
        if body["username"] in account["takenNames"]:
            return self.error(409, "Username already taken")
        account["sync"] = {"username": body["username"], "key": hashlib.md5(body["password"].encode()).hexdigest(),
                           "packable": True, "enabled": True}
        return self.send(201, {"success": True})

    # ---- general /api/v1 routes (API key) --------------------------------
    def general(self, path, query, body):
        if self.command != "GET" and not self.can_write:
            return self.error(403, "This API key is read-only", "API_KEY_READ_ONLY")
        if path.startswith("/book-requests") and "book_request_access" not in self.permissions:
            return self.error(403, "Missing permission: book_request_access")
        for base, permission in (("/admin/book-requests", "manage_book_requests"), ("/book-request-fulfilment", "book_request_self_fulfill")):
            if path.startswith(base):
                if permission not in self.permissions:
                    return self.error(403, "Missing permission: " + permission)
                return self.handle_requests(base[1] == "a", path[len(base):], query, body)
        username, name = USERS[self.user]
        if path == "/libraries":
            return self.send(200, [{"id": i, "name": n, "readOnly": False, "bookCount": 0} for i, n in enumerate(STATE.libraries, 1)])
        if path == "/book-requests/default-destinations":
            library = STATE.default_library
            return self.send(200, {"ebook": {"libraryId": library, "libraryName": library and STATE.libraries[library - 1], "folderId": None},
                                   "audiobook": {"libraryId": None, "libraryName": None, "folderId": None}})
        if path == "/auth/me":
            return self.send(200, {"id": self.user, "username": username, "name": name, "isSuperuser": False,
                                   "permissions": self.permissions, "authenticationMethod": "api_key", "settings": STATE.settings})
        if path == "/users/me/settings" and self.command == "PATCH":
            STATE.settings.update(body["settings"])  # shallow, like the real server
            return self.send(200, {"id": 1, "username": USERS[1][0], "name": "Ann Reader", "settings": STATE.settings})
        if path == "/uploads/capabilities":
            return self.send(200, {"maxFileSizeBytes": 4294967296, "chunkSizeBytes": 16777216, "supportedFormats": ["epub", "pdf"],
                                   "canUploadToLibrary": False, "canUseBookDock": False, "libraries": []})
        if path == "/genres":
            only(query, {"q", "page", "size", "sort", "order", "libraryId"})
            choice(query, "sort", ("name", "bookCount", "readProgress", "libraryCount", "lastAddedAt"))
            genres = STATE.genres()
            page, size = number(query, "page", 0, 0), number(query, "size", 50, 1, 200)
            key = (lambda g: g["bookCount"]) if query.get("sort") == "bookCount" else (lambda g: fold(g["name"]))
            genres.sort(key=lambda g: fold(g["name"]))
            genres.sort(key=key, reverse=query.get("order") == "desc")
            return self.send(200, {"items": genres[page * size:(page + 1) * size], "total": len(genres), "page": page, "size": size,
                                   "totals": {"genre": len(genres), "tag": 0}})
        m = re.fullmatch(r"/genres/(\d+)/books/query", path)
        if m:
            name = next((g["name"] for g in STATE.genres() if g["id"] == int(m.group(1))), None)
            if not name:
                return self.error(404, "Genre not found")
            pagination = body.get("pagination", {})
            page, size = number(pagination, "page", 0, 0), number(pagination, "size", 50, 1, 200)
            books = STATE.ordered([b for b in STATE.books.values() if name in b["genres"]], "recently_added", None)
            items = [{"id": b["id"], "title": b["title"], "authors": b["authors"], "genres": b["genres"], "hasCover": bool(b["cover"])}
                     for b in books[page * size:(page + 1) * size]]
            return self.send(200, {"items": items, "total": len(books), "page": page, "size": size})
        if path == "/metadata-fetch/providers":
            return self.send(200, [{"key": "openLibrary", "label": "Open Library"}])
        if path == "/metadata-fetch/stream":
            return self.search(query)
        if path == "/user-preferences/book-requests":
            return self.send(200, {"settings": {"defaultLanguage": None}})
        if path == "/book-requests/availability":
            out = []
            for item in body.get("items", []):
                existing = self.active_request(item)
                joined = bool(existing) and existing in self.my_requests()
                owned = next((b["id"] for b in STATE.books.values() if b["title"] == item.get("title")), None)
                out.append({"ownedBookId": owned, "existingRequestId": existing and existing["id"],
                            "existingRequestStatus": existing and existing["status"], "alreadySubscribed": joined})
            return self.send(200, out)
        if path == "/book-requests/summary":
            statuses = [r["status"] for r in self.my_requests() if not self.hides(r)]
            active = sum(s in ACTIVE_REQUESTS for s in statuses)
            return self.send(200, {"pending": statuses.count("pending"), "active": active, "mine": active,
                                   "mineTotal": len(statuses), "allTotal": len(statuses)})
        if path == "/book-requests" and self.command == "POST":
            only(body, REQUEST_FIELDS)
            if not body.get("title") or body.get("mediaKind") not in ("ebook", "audiobook"):
                return self.error(400, "title and mediaKind are required")
            if not isinstance(body.get("seriesIndex", 0), int):
                return self.error(400, "seriesIndex must be an integer number")
            library = body.get("targetLibraryId") or STATE.default_library
            if body.get("selfServe"):
                if "book_request_self_fulfill" not in self.permissions:
                    return self.error(403, "You cannot fulfil your own book requests", "SUBMIT_SELF_FULFIL_FORBIDDEN")
                if not library:
                    return self.error(400, "Pick a destination library", "SUBMIT_DESTINATION_REQUIRED")
                if sum(r["selfServe"] and r["userId"] == self.user and r["status"] in ACTIVE_REQUESTS for r in STATE.requests.values()) >= 10:
                    return self.error(403, "Finish or cancel some downloads first", "SUBMIT_SELF_SERVE_LIMIT")
            existing = self.active_request(body)
            if existing and existing not in self.my_requests():
                existing["subscribers"].append({"userId": self.user, "username": username, "name": name})
            item = existing or STATE.add_request(body, user=self.user)
            if body.get("selfServe") and not existing:
                item.update(selfServe=True, status="approved", targetLibraryId=library, targetLibraryName=STATE.libraries[library - 1])
            return self.send(201, {"request": self.request_json(item), "subscribed": bool(existing)})
        if path == "/book-requests":
            only(query, {"page", "limit", "status", "mediaKind", "sortBy", "sortDir", "includeDismissed", "q"})
            limit, page = number(query, "limit", 20, 1, 100), number(query, "page", 1)
            q = fold(query.get("q", "").strip())
            items = [r for r in self.my_requests()
                     if (query.get("includeDismissed") == "true" or not self.hides(r))
                     and query.get("status", r["status"]) == r["status"] and query.get("mediaKind", r["mediaKind"]) == r["mediaKind"]
                     and any(q in fold(t) for t in [r["title"]] + r["authors"])]
            field = choice(query, "sortBy", ("createdAt", "title", "status"), "createdAt")
            items.sort(key=lambda r: (fold(r[field]), r["id"]), reverse=query.get("sortDir", "desc") == "desc")
            start = (page - 1) * limit
            return self.send(200, {"items": [self.request_json(r) for r in items[start:start + limit]], "total": len(items)})
        m = re.fullmatch(r"/book-requests/(\d+)(/cancel|/dismiss|/subscription)?", path)
        if m and int(m.group(1)) in STATE.requests:
            item = STATE.requests[int(m.group(1))]
            if item not in self.my_requests():
                return self.error(403, "You cannot view this book request")
            if m.group(2) == "/cancel":
                if item["userId"] != self.user:
                    return self.error(403, "You cannot cancel this book request", "BOOK_REQUEST_ACTION_FORBIDDEN")
                if item["status"] in ("available", "rejected", "cancelled"):
                    return self.error(400, "A request that is %s can no longer be cancelled" % item["status"], "BOOK_REQUEST_NOT_CANCELLABLE")
                item.update(status="cancelled", updatedAt=iso(time.time()))
            elif m.group(2) == "/subscription":
                if item["userId"] == self.user:
                    return self.error(400, "This is your own request, so cancel or hide it rather than leaving it")
                item["subscribers"] = [s for s in item["subscribers"] if s["userId"] != self.user]
                return self.send(204)
            elif m.group(2) == "/dismiss":
                if item["status"] in ACTIVE_REQUESTS:
                    return self.error(400, "A request that is %s is still being worked on; cancel it instead" % item["status"])
                STATE.hidden.add((item["id"], self.user))
            return self.send(200, self.request_json(item))
        return self.error(404, "Not Found")

    def handle_requests(self, approver, path, query, body):
        """/admin/book-requests for approvers; /book-request-fulfilment, with fewer routes, for one's own requests."""
        if path == "" and approver:
            only(query, {"page", "limit", "status", "mediaKind", "sortBy", "sortDir", "includeDismissed", "q", "view", "selfServe"})
            choice(query, "view", ("needs_action", "in_progress", "finished", "closed", "hidden"))
            items = [r for r in STATE.requests.values() if not self.hides(r)
                     and (query.get("view") != "needs_action" or r["status"] in ("pending", "approved", "needs_review", "failed"))
                     and query.get("selfServe") in (None, str(r["selfServe"]).lower())]
            items.sort(key=lambda r: (r["createdAt"], r["id"]), reverse=query.get("sortDir", "desc") == "desc")
            return self.send(200, {"items": [self.request_json(r) for r in items[:number(query, "limit", 20, 1, 100)]], "total": len(items)})
        m = re.fullmatch(r"/(\d+)/([a-z/-]+)", path)
        item = m and STATE.requests.get(int(m.group(1)))
        if not item:
            return self.error(404, "Book request not found")
        if not approver and (item["fulfillerUserId"] or item["userId"]) != self.user:
            return self.error(403, "You cannot fulfil this book request")
        action, status, title = m.group(2), item["status"], item["title"]
        if action in ("approve", "reject") and approver:
            only(body, {"decisionNote", "targetLibraryId", "targetFolderId"} if action == "approve" else {"decisionNote"})
            if status != "pending":
                return self.error(400, "Only a pending request can be %sd; this one is %s" % (action, status), "BOOK_REQUEST_NOT_PENDING")
            library = body.get("targetLibraryId") or item["targetLibraryId"] or STATE.default_library
            if action == "approve":
                if not library:
                    return self.error(400, "Pick a destination library before approving this request", "BOOK_REQUEST_DESTINATION_REQUIRED")
                if library > len(STATE.libraries):
                    return self.error(403, "No access to this library")
                item.update(targetLibraryId=library, targetLibraryName=STATE.libraries[library - 1])
            username, name = USERS[self.user]
            item.update(status="approved" if action == "approve" else "rejected", decisionNote=body.get("decisionNote"),
                        decidedAt=iso(time.time()), decidedByUserId=self.user, decidedByUsername=username, decidedByName=name)
        elif action in ("releases", "releases/search"):
            if status in ("rejected", "cancelled"):
                return self.error(400, "A request that is %s cannot be searched for" % status)
            only(body, {"title", "authors", "isbn", "language", "preferredFormats"})
            only(query, {"refresh"})
            if self.command == "POST" or query.get("refresh") == "true" or item["id"] not in STATE.found:
                time.sleep(STATE.copies["delay"])
                made = STATE.copies["releases"]
                if made is None:
                    made = STATE.releases(body.get("title", title), (item["authors"] or ["Unknown"])[0])
                STATE.found[item["id"]] = made if STATE.copies["sources"] else []
            sources = [{"indexerId": i, "indexerName": "Source %d" % i, "ok": ok, "count": 0, "filtered": 0, "seedsBack": True,
                        "delivery": "torrent", **({} if ok else {"failure": "timeout"})}
                       for i in range(1, STATE.copies["sources"] + 1) for ok in [i != 2 or not STATE.copies["silent"]]]
            return self.send(200, {"releases": STATE.found[item["id"]], "indexers": sources, "uncoveredIndexerCount": 0,
                                   "enabledIndexerCount": len(sources), "configuredIndexerCount": len(sources), "profileActive": False,
                                   "criteria": {"title": body.get("title", title), "authors": item["authors"], "language": item["language"]},
                                   "searchedAt": iso(time.time()), "cached": False})
        elif action == "attempts":
            return self.send(200, STATE.attempts.get(item["id"], []))
        elif action == "grab":
            only(body, {"indexerId", "releaseGuid"})
            if status not in ("approved", "searching", "failed"):
                return self.error(400, "A request that is %s cannot be sent to a download client" % status)
            release = next((r for r in STATE.found.get(item["id"], []) if r["guid"] == body["releaseGuid"]), None)
            if not release:
                return self.error(400, "That release is no longer in the search results.", "GRAB_RELEASE_REFUSED")
            download = {"id": sum(map(len, STATE.attempts.values())) + 1, "requestId": item["id"], "status": "queued", "progressPercent": 0,
                        "releaseTitle": release["title"], "indexerId": release["indexerId"], "indexerName": release["indexerName"],
                        "automated": False, "errorMessage": None, "releaseUnits": None}
            STATE.attempts.setdefault(item["id"], []).insert(0, download)
            item["download"] = download
            code = release["vipOnly"] and "GRAB_VIP_REQUIRED" or release["guid"].endswith("~pack") and "GRAB_RELEASE_REFUSED"
            if code:
                download.update(status="failed", errorMessage="/srv/path: refused")
                return self.error(400, "%s: refused" % release["indexerName"], code)
            item.update(status="grabbed")
        elif status != "needs_review":
            return self.error(400, "This request is not waiting for review")
        elif action == "review":
            rows = [{"field": "title", "requested": title, "imported": "Another Book", "verdict": "mismatch"},
                    {"field": "authors", "requested": ", ".join(item["authors"]), "imported": ", ".join(item["authors"]), "verdict": "match"}]
            return self.send(200, dict({"requestId": item["id"], "bookDockFileId": 1, "canFile": True, "heldOnRequest": False,
                                        "verification": {"score": 30, "threshold": 70, "passed": False, "reason": "below_threshold", "rows": rows}},
                                       **item.get("review", {})))
        elif action == "force-file":
            item.update(status="available", matchedBookId=1)
        elif action == "discard-import":
            item.update(status="failed", statusReason="The imported file was discarded during review")
        else:
            return self.error(404, "Not Found")
        item["updatedAt"] = iso(time.time())
        return self.send(200, self.request_json(item))

    def active_request(self, wanted):
        """The live request for the same work, by provider id or by title and author."""
        author = wanted.get("author") or (wanted.get("authors") or [None])[0]
        for r in STATE.requests.values():
            same_id = wanted.get("providerId") and r["providerId"] == wanted["providerId"]
            same_work = fold(r["title"]) == fold(wanted.get("title")) and author in r["authors"]
            if r["status"] in ACTIVE_REQUESTS and (same_id or same_work):
                return r

    def my_requests(self):
        """The ones this user filed or joined."""
        return [r for r in STATE.requests.values() if self.user in [r["userId"]] + [s["userId"] for s in r["subscribers"]]]

    def hides(self, item):
        return (item["id"], self.user) in STATE.hidden

    def with_cover(self, item):
        """Turns a mock cover path into a URL on this server."""
        url = item.get("coverUrl")
        return dict(item, coverUrl="http://%s%s" % (self.headers.get("Host"), url)) if url and url.startswith("/") else item

    def request_json(self, item):
        return dict(self.with_cover(item), dismissed=self.hides(item))

    def search(self, query):
        if not query.get("title") and not query.get("author") and not query.get("isbn"):
            return self.error(400, "a title, author or ISBN is required")
        if DEMO:
            # Like the real server, a title search never matches an author's name.
            title, author = (fold(query.get(k, "")).split() for k in ("title", "author"))
            found = [STATE.candidate(w) for w in DEMO.CANDIDATES + DEMO.BOOKS
                     if all(word in fold(w["title"] + " " + (w.get("series") or "")) for word in title)
                     and all(word in fold(" ".join(w["authors"])) for word in author)]
        else:
            title = query.get("title", "Untitled")
            found = [{"provider": "openLibrary", "providerId": "OL%d" % i, "title": t, "authors": ["Some Author"]}
                     for i, t in enumerate((title, title + " II"), 1)]
        found = found[:number(query, "resultsPerProvider", 20)]
        events = "".join('event: provider-status\ndata: {"provider":"%s","outcome":"failed"}\n\n' % p for p in STATE.failing)
        events += "".join("data: %s\n\n" % json.dumps(self.with_cover(c)) for c in found)
        self.send(200, raw=events.encode(), ctype="text/event-stream")

    # ---- /api/v1/koreader routes (sync login) ----------------------------
    def koreader(self, path, query, body):
        ko = STATE.ko
        if path == "/users/auth":
            return self.send(200, {"authorized": "OK", "username": STATE.account["sync"]["username"]})
        if path == "/plugin/version":
            return self.send(200, {"pluginVersion": "unknown", "serverVersion": "v3.13.0", "capabilities": CAPABILITIES})
        if path.startswith("/plugin/catalog/") and not path.startswith("/plugin/catalog/files/"):
            return self.catalog(path[15:], query, body)
        m = re.fullmatch(r"/plugin/catalog/files/(\d+)/download", path)
        if m:
            book = next((b for b in STATE.books.values() if b["fileId"] == int(m.group(1))), None)
            return self.download(book, query) if book else self.error(404, "Not Found")
        if path.startswith("/syncs/progress"):
            return self.kosync(path, body)
        if path == "/plugin/match-check":
            matches = [{"hash": h, "bookId": b["id"], "bookFileId": b["fileId"]}
                       for h in body.get("hashes", []) for b in [STATE.book_by_hash(h)] if b]
            return self.send(200, {"matches": matches, "libraryVersion": "lib1"})
        if path == "/plugin/progress":
            results, unmatched = [], []
            for item in body.get("items", []):
                book = STATE.book_by_hash(item["hash"])
                if book:
                    STATE.move(book, item["percentage"])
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
            books = body.get("books", [])
            ko["states"].extend(books)
            return self.send(200, {"results": [self.book_state(c) for c in books if STATE.book_by_hash(c["hash"])],
                                   "unmatched": [c["hash"] for c in books if not STATE.book_by_hash(c["hash"])]})
        if path == "/plugin/sweeps":
            ko["sweeps"].append(body)
            return self.send(200, {"ok": True})
        return self.error(404, "Not Found")

    def catalog(self, path, query, body):
        if path == "/root":
            return self.send(200, {"sections": STATE.root()})
        if path == "/dashboard":
            return self.send(200, STATE.dashboard(query))
        if path == "/dashboard/discover":
            return self.send(200, {"discover": STATE.dashboard_section("random")["books"]})
        m = re.fullmatch(r"/dashboard/sections/([a-z-]+)", path)
        if m:
            return self.send(200, {"section": STATE.dashboard_section(m.group(1))})
        m = re.fullmatch(r"/sections/([a-z-]+)", path)
        if m:
            return self.send(200, STATE.section(m.group(1), query))
        if path == "/books":
            only(query, BOOK_PARAMS)
            return self.send(200, STATE.page(query))
        if path == "/books/query" and self.command == "POST":
            only(body, BOOK_PARAMS | {"excludeIds"})
            return self.send(200, STATE.page(body, linkable=not body.get("excludeIds")))
        if path == "/manifest":
            only(query, FILTERS | {"cursor", "size", "deviceId", "variant"})
            size = number(query, "size", 100, 1, 200)
            books = [b for b in STATE.filtered(query) if b["id"] > number(query, "cursor", 0, 0)]
            more = len(books) > size
            return self.send(200, {"items": [STATE.manifest_json(b) for b in books[:size]], "hasNext": more,
                                   "nextCursor": str(books[size - 1]["id"]) if more else None, "manifestVersion": "m1",
                                   "restartRequired": False})
        m = re.fullmatch(r"/books/(\d+)(/thumbnail|/read-status|/rating)?", path)
        book = m and STATE.books.get(int(m.group(1)))
        if not book:
            return self.error(404, "Not Found")
        if m.group(2) == "/thumbnail":
            return self.thumbnail(book)
        if m.group(2) == "/read-status":
            book.update(status=choice(body, "status", READ_STATUSES, ""), updated=time.time())
            return self.send(200, {"readStatus": book["status"]})
        if m.group(2) == "/rating":
            book.update(rating=number(body, "rating", None, 0, 5), updated=time.time())
            return self.send(200, {"rating": book["rating"]})
        return self.send(200, STATE.detail_json(book))

    def thumbnail(self, book):
        if not book["cover"]:
            return self.error(404, "No thumbnail")
        if DEMO:
            data, ctype = DEMO.cover_for(book["spec"]), "image/jpeg"
        else:
            data, ctype = b"\x89PNG\r\n\x1a\n" + book["hash"].encode(), "image/png"
        headers = {"ETag": '"%s"' % hashlib.md5(data).hexdigest(), "Cache-Control": "no-cache"}
        if self.headers.get("If-None-Match") == headers["ETag"]:
            return self.send(304, headers=headers)
        return self.send(200, raw=data, ctype=ctype, headers=headers)

    def book_state(self, change):
        """Applies one device status, rating and review; answers with what the server now holds."""
        book = STATE.book_by_hash(change["hash"])
        status_applied = bool(change.get("status"))
        rating_applied = "rating" in change or bool(change.get("ratingCleared"))
        review_applied = "reviewNote" in change or bool(change.get("reviewCleared"))
        if status_applied:
            book["status"] = FROM_DEVICE[change["status"]]
        if rating_applied:
            book["rating"] = change.get("rating")
        if review_applied:
            book["review"] = change.get("reviewNote")
        if status_applied or rating_applied or review_applied:
            book["updated"] = time.time()
        updated = iso(book["updated"])
        has = {k: book[k] is not None for k in ("status", "rating", "review")}
        return {"hash": change["hash"], "statusApplied": status_applied, "statusSet": has["status"],
                "status": TO_DEVICE.get(book["status"], "reading") if has["status"] else None,
                "statusUpdatedAt": updated if has["status"] else None,
                "ratingApplied": rating_applied, "rating": book["rating"], "ratingSet": has["rating"],
                "ratingUpdatedAt": updated if has["rating"] else None,
                "reviewApplied": review_applied, "reviewNote": book["review"], "reviewNoteSet": has["review"],
                "reviewUpdatedAt": updated if has["review"] else None}

    def kosync(self, path, body):
        ko = STATE.ko
        if self.command == "PUT":
            ko["progress"][body["document"]] = body
            book = STATE.book_by_hash(body["document"])
            if book:
                STATE.move(book, body["percentage"])
            return self.send(200, {"document": body["document"], "timestamp": body.get("timestamp")})
        entry = ko["progress"].get(path.rsplit("/", 1)[-1])
        if not entry:
            return self.error(404, "Not Found")
        return self.send(200, {k: entry.get(k) for k in ("document", "percentage", "progress", "device", "device_id", "timestamp")})

    def exchange(self, body):
        ko = STATE.ko
        book = body["books"][0]
        stored = ko["annotations"].setdefault(book["hash"], {})
        present = {entry["k"] for entry in book.get("keys", [])}
        gone = [dt for dt, a in stored.items()
                if hashlib.md5((dt + "|" + a["pos0"]).encode()).hexdigest() not in present]
        offered = []
        if book.get("sidecarState") == "new":  # a fresh copy: nothing was deleted there, it gets everything again
            offered = [dict(stored[dt], serverId=9000 + i, version=1) for i, dt in enumerate(gone)]
        elif book.get("keysComplete"):
            for dt in gone:
                del stored[dt]
        for change in book.get("changes", []):
            stored[change["datetime"]] = change
        injected = ko["inject"].get(book["hash"], {})
        to_apply = {"add": injected.get("add", []) + offered, "edit": [], "delete": []}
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
    ap.add_argument("--demo", action="store_true", help="serve about 30 public-domain books with covers (needs Pillow)")
    args = ap.parse_args()
    if args.demo:
        sys.dont_write_bytecode = True
        try:
            import demo
        except ImportError as e:
            sys.exit("--demo needs Pillow to draw its covers: pip install Pillow (%s)" % e)
        DEMO = demo
        STATE = State()
    srv = serve(args.port)
    print(srv.server_address[1], flush=True)
    srv.serve_forever()
