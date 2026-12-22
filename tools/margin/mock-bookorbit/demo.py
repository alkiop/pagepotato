"""Builds the --demo library's EPUBs and covers. Needs Pillow; server.py imports this only for --demo."""
import functools
import hashlib
import io
import math
import os
import random
import re
import tempfile
import zipfile
from html import escape
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

from demo_books import BOOKS, CANDIDATES, COLLECTIONS, REQUESTS, SAMPLES  # noqa: F401 (server.py reads them here)

REPO = Path(__file__).resolve().parents[3]
WORDS_PER_CHAPTER = 1500  # about six screens on the Go Color 7
ZIP_DATE = (2026, 1, 1, 0, 0, 0)  # fixed, so a book keeps its hash across server restarts


# ---- covers ----------------------------------------------------------------
W, H = 400, 600
SCALE = 2  # drawn at double size and reduced, for smooth edges

NOTO = str(REPO / "resources/fonts/noto") + "/"
FONTS = {
    "serif": [NOTO + "NotoSerif-Bold.ttf", "LiberationSerif-Bold.ttf", "DejaVuSerif-Bold.ttf"],
    "sans": [NOTO + "NotoSans-Bold.ttf", "LiberationSans-Bold.ttf", "DejaVuSans-Bold.ttf"],
    "cjk": [NOTO + "NotoSansCJKsc-Regular.otf", "ipag.ttf", "wqy-zenhei.ttc"],
}
SANS_STYLES = ("band", "orbit", "split", "type")


@functools.lru_cache(None)
def font(kind, size):
    for name in FONTS[kind]:
        try:
            return ImageFont.truetype(name, size)
        except OSError:
            pass
    return ImageFont.load_default(size)


def is_cjk(text):
    return re.search("[\u3040-\u30ff\u4e00-\u9fff]", text) is not None


def wrap(text, face, width):
    words, joiner = (list(text), "") if is_cjk(text) else (text.split(), " ")
    lines = [""]
    for word in words:
        line = lines[-1] + joiner + word if lines[-1] else word
        if lines[-1] and face.getlength(line) > width:
            lines.append(word)
        else:
            lines[-1] = line
    return lines


def text_block(draw, text, kind, box, color, sizes, align="center"):
    """Draws text at the largest size that fits box = (x0, y0, x1, y1)."""
    x0, y0, x1, y1 = [v * SCALE for v in box]
    kind = "cjk" if is_cjk(text) else kind
    for size in sizes:
        face = font(kind, size * SCALE)
        lines = wrap(text, face, x1 - x0)
        step = size * SCALE * 1.22
        if step * len(lines) <= y1 - y0 and max(map(face.getlength, lines)) <= x1 - x0:
            break
    y = y0 + (y1 - y0 - step * len(lines)) / 2
    for line in lines:
        x = x0 if align == "left" else x0 + (x1 - x0 - face.getlength(line)) / 2
        draw.text((x, y), line, font=face, fill=color)
        y += step


def mix(a, b, t):
    a, b = [[int(c[i:i + 2], 16) for i in (1, 3, 5)] for c in (a, b)]
    return "#" + "".join("%02x" % round(x + (y - x) * t) for x, y in zip(a, b))


def luminance(color):
    return sum(weight * int(color[i:i + 2], 16) for weight, i in ((0.3, 1), (0.59, 3), (0.11, 5)))


def draw_cover(title, author, cover, seed):
    style, bg, fg, accent = cover
    rng = random.Random(seed)
    image = Image.new("RGB", (W * SCALE, H * SCALE), bg)
    draw = ImageDraw.Draw(image)
    s = lambda *values: [v * SCALE for v in values]
    disc = lambda x, y, r, **kw: draw.ellipse(s(x - r, y - r, x + r, y + r), **kw)
    face = "sans" if style in SANS_STYLES else "serif"
    big = range(54, 13, -2)
    small = range(19, 11, -1)
    title_box, author_box, align = (50, 90, 350, 330), (50, 510, 350, 550), "center"

    if style == "frame":
        draw.rectangle(s(18, 18, 382, 582), outline=accent, width=3 * SCALE)
        draw.rectangle(s(27, 27, 373, 573), outline=accent, width=SCALE)
        for x, y in ((27, 27), (373, 27), (27, 573), (373, 573)):
            disc(x, y, 14, fill=bg, outline=accent, width=SCALE)
            disc(x, y, 5, fill=accent)
        for i in range(12):  # rosette
            angle = math.pi * i / 6
            disc(200 + 26 * math.cos(angle), 420 + 26 * math.sin(angle), 22, outline=accent, width=SCALE)
    elif style == "arch":
        for i, tone in enumerate((0.25, 0.5, 0.75, 1)):
            inset = 40 + i * 26
            draw.rounded_rectangle(s(inset, 330 + i * 26, 400 - inset, 760), radius=(200 - inset) * SCALE, fill=mix(bg, accent, tone))
        title_box, author_box = (40, 60, 360, 290), (40, 540, 360, 580)
    elif style == "band":
        draw.rectangle(s(0, 0, 400, 150), fill=accent)
        draw.rectangle(s(0, 450, 400, 600), fill=accent)
        disc(200, 75, 34, outline=bg, width=5 * SCALE)
        draw.line(s(224, 99, 252, 127), fill=bg, width=9 * SCALE)
        title_box, author_box = (35, 165, 365, 435), (35, 500, 365, 550)
    elif style == "sun":
        for i in range(24):
            a, b = math.pi * i / 12, math.pi * (i + 0.5) / 12
            points = [(200, 400)] + [(200 + 700 * math.cos(t), 400 + 700 * math.sin(t)) for t in (a, b)]
            draw.polygon([(x * SCALE, y * SCALE) for x, y in points], fill=mix(bg, accent, 0.18))
        disc(200, 400, 84, fill=accent)
        disc(200, 400, 98, outline=accent, width=2 * SCALE)
        title_box = (35, 45, 365, 280)
    elif style == "orbit":
        for _ in range(60):
            disc(rng.uniform(0, 400), rng.uniform(0, 600), rng.uniform(0.6, 1.6), fill=mix(bg, fg, 0.6))
        for radius in (250, 195, 140):
            disc(310, 470, radius, outline=mix(bg, accent, 0.6), width=2 * SCALE)
        disc(310, 470, 88, fill=accent)
        angle = rng.uniform(3.4, 4.2)
        disc(310 + 195 * math.cos(angle), 470 + 195 * math.sin(angle), 13, fill=fg)
        title_box, author_box, align = (35, 50, 340, 250), (35, 545, 365, 575), "left"
    elif style == "waves":
        for i in range(9):
            y, phase = 350 + i * 30, rng.uniform(0, 6)
            points = [(x, y + 9 * math.sin(x / 38 + phase)) for x in range(0, 405, 5)] + [(400, 600), (0, 600)]
            draw.polygon([(x * SCALE, v * SCALE) for x, v in points], fill=mix(bg, accent, (i + 1) / 9))
        title_box, author_box = (35, 70, 365, 290), (35, 30, 365, 60)
    elif style == "hills":
        disc(290, 285, 44, fill=mix(bg, fg, 0.75))
        for i in range(5):
            y, a, b = 350 + i * 48, rng.uniform(0, 6), rng.uniform(0, 6)
            points = [(x, y + 26 * math.sin(x / 70 + a) + 12 * math.sin(x / 27 + b)) for x in range(0, 405, 5)] + [(400, 600), (0, 600)]
            draw.polygon([(x * SCALE, v * SCALE) for x, v in points], fill=mix(bg, accent, (i + 1) / 5))
        title_box, author_box = (35, 60, 365, 235), (35, 25, 365, 55)
    elif style == "checks":
        for row in range(5):
            for column in range(8):
                tone = accent if rng.random() < 0.15 else fg
                if (row + column) % 2:
                    draw.rectangle(s(column * 50, 350 + row * 50, column * 50 + 50, 400 + row * 50), fill=tone)
        title_box, author_box = (35, 80, 365, 310), (35, 35, 365, 70)
    elif style == "split":
        draw.polygon(s(0, 330, 400, 230, 400, 600, 0, 600), fill=accent)
        draw.line(s(0, 344, 400, 244), fill=fg, width=2 * SCALE)
        title_box, author_box, align = (35, 40, 365, 235), (35, 510, 365, 550), "left"
    else:  # type: lettering only
        draw.rectangle(s(35, 40, 95, 48), fill=accent)
        title_box, author_box, align, big = (35, 65, 365, 500), (35, 535, 365, 570), "left", range(60, 13, -2)

    text_block(draw, title, face, title_box, fg, big, align)
    author_color = fg
    if style in ("arch", "band", "split"):  # the author sits on the accent colour here
        author_color = max((fg, bg), key=lambda c: abs(luminance(c) - luminance(accent)))
    if author:
        text_block(draw, author, face, author_box, author_color, small, align)
    return image.resize((W, H), Image.LANCZOS)


@functools.lru_cache(None)
def cache_dir():
    # Named after this file's contents, so changing the drawing code redraws every cover.
    version = hashlib.md5(Path(__file__).read_bytes()).hexdigest()[:8]
    path = Path(tempfile.gettempdir()) / ("margin-mock-covers-%d" % os.getuid()) / version
    path.mkdir(parents=True, exist_ok=True)
    return path


@functools.lru_cache(None)
def cover_jpeg(title, author, cover):
    key = hashlib.md5(repr((title, author, cover)).encode()).hexdigest()
    path = cache_dir() / (key + ".jpg")
    if not path.exists():
        part = path.with_suffix(".%d.part" % os.getpid())  # several servers may share the cache
        draw_cover(title, author, cover, key).save(part, "JPEG", quality=88)
        part.replace(path)
    return path.read_bytes()


def cover_for(book):
    return book["cover"] and cover_jpeg(book["title"], ", ".join(book["authors"]), book["cover"])


# ---- EPUBs -----------------------------------------------------------------
def sentences(text):
    parts = re.findall(r"[^。]+。", text) if is_cjk(text) else re.split(r'(?<=[a-zа-я][.!?]) (?=["A-ZА-Я])', text)
    return [p for p in parts if p]


ENGLISH = [s for b in BOOKS if b.get("language", "en") == "en" for s in sentences(b["text"])]


def paragraphs(book, number):
    """The book's opening in its first chapter, then genuine sentences from it and its neighbours, reshuffled."""
    rng = random.Random("%s %d" % (book["title"], number))
    own = sentences(book["text"])
    cjk = is_cjk(book["text"])
    joiner = "" if cjk else " "
    pool = own * 3 + (ENGLISH if book.get("language", "en") == "en" else [])
    out = [joiner.join(own[i:i + 4]) for i in range(0, len(own), 4)] if number == 1 else []
    words = 0
    while words < WORDS_PER_CHAPTER:
        paragraph = joiner.join(rng.sample(pool, min(len(pool), rng.randint(2, 6))))
        out.append(paragraph)
        words += len(paragraph) // 2 if cjk else len(paragraph.split())
    return out


def page(title, body, language):
    return ('<?xml version="1.0" encoding="utf-8"?>\n<!DOCTYPE html>\n<html xmlns="http://www.w3.org/1999/xhtml" '
            'xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="%s" lang="%s"><head><title>%s</title>'
            '<link rel="stylesheet" type="text/css" href="style.css"/></head><body>%s</body></html>'
            % (language, language, escape(title), body))


CSS = """h1 { text-align: center; margin: 2em 0 1.5em; font-size: 1.5em; }
h1.part { margin-top: 6em; }
p { margin: 0; text-indent: 1.4em; text-align: justify; }
h1 + p { text-indent: 0; }
.cover { text-align: center; text-indent: 0; }
.cover img { width: 100%; }
"""


@functools.lru_cache(None)
def build(index):
    """BOOKS[index] as (EPUB bytes, chapters); a chapter is {title, part, spine (1-based), paragraphs}."""
    book = BOOKS[index]
    title, language = book["title"], book.get("language", "en")
    jpeg = cover_for(book)
    names = book["chapters"]
    if isinstance(names, int):
        names = ["Chapter %d" % (i + 1) for i in range(names)]
    chapters, files, number = [], {}, 0
    if jpeg:
        files["cover.xhtml"] = page(title, '<p class="cover"><img src="cover.jpg" alt="%s"/></p>' % escape(title), language)
    for name in names:
        part = name.startswith("# ")
        number += not part
        chapter = {"title": name[2:] if part else name, "part": part, "spine": len(files) + 1,
                   "paragraphs": [] if part else paragraphs(book, number)}
        chapters.append(chapter)
        files["c%03d.xhtml" % chapter["spine"]] = page(
            chapter["title"], "<h1%s>%s</h1>" % (' class="part"' if part else "", escape(chapter["title"], quote=False))
            + "".join("<p>%s</p>" % escape(p, quote=False) for p in chapter["paragraphs"]), language)

    # The table of contents, twice: nav for EPUB 3 and NCX for older readers. Chapters nest under their part.
    nav, ncx, in_part = [], [], False
    for order, chapter in enumerate(chapters, 1):
        if chapter["part"] and in_part:
            nav.append("</ol></li>")
            ncx.append("</navPoint>")
        label, href = escape(chapter["title"], quote=False), "c%03d.xhtml" % chapter["spine"]
        nav.append('<li><a href="%s">%s</a>%s' % (href, label, "<ol>" if chapter["part"] else "</li>"))
        ncx.append('<navPoint id="n%d" playOrder="%d"><navLabel><text>%s</text></navLabel><content src="%s"/>%s'
                   % (order, order, label, href, "" if chapter["part"] else "</navPoint>"))
        in_part = in_part or chapter["part"]
    if in_part:
        nav.append("</ol></li>")
        ncx.append("</navPoint>")
    uid = "urn:margin-mock:%d" % (index + 1)
    manifest = ['<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>',
                '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',
                '<item id="css" href="style.css" media-type="text/css"/>']
    if jpeg:
        manifest.append('<item id="img" href="cover.jpg" media-type="image/jpeg" properties="cover-image"/>')
    manifest += ['<item id="%s" href="%s" media-type="application/xhtml+xml"/>' % (name[:-6], name) for name in files]
    opf = ('<?xml version="1.0" encoding="utf-8"?>\n<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">'
           '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="uid">%s</dc:identifier><dc:title>%s</dc:title>'
           '%s<dc:language>%s</dc:language><meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>%s</metadata>'
           '<manifest>%s</manifest><spine toc="ncx">%s</spine></package>'
           % (uid, escape(title), "".join("<dc:creator>%s</dc:creator>" % escape(a) for a in book["authors"]), language,
              '<meta name="cover" content="img"/>' if jpeg else "", "".join(manifest),
              "".join('<itemref idref="%s"/>' % name[:-6] for name in files)))
    files.update({
        "content.opf": opf, "style.css": CSS,
        "nav.xhtml": page("Contents", '<nav epub:type="toc"><h1>Contents</h1><ol>%s</ol></nav>' % "".join(nav), language),
        "toc.ncx": '<?xml version="1.0" encoding="utf-8"?>\n<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head>'
                   '<meta name="dtb:uid" content="%s"/></head><docTitle><text>%s</text></docTitle><navMap>%s</navMap></ncx>'
                   % (uid, escape(title), "".join(ncx)),
    })

    out = io.BytesIO()
    with zipfile.ZipFile(out, "w") as z:
        def add(name, data, method=zipfile.ZIP_DEFLATED):
            z.writestr(zipfile.ZipInfo(name, ZIP_DATE), data, compress_type=method)
        add("mimetype", "application/epub+zip", zipfile.ZIP_STORED)
        add("META-INF/container.xml",
            '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
            '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        for name, data in files.items():
            add("OEBPS/" + name, data)
        if jpeg:
            add("OEBPS/cover.jpg", jpeg, zipfile.ZIP_STORED)
    return out.getvalue(), chapters


def library():
    """Every demo book as (spec, EPUB bytes, chapters or None)."""
    books = [(spec,) + build(i) for i, spec in enumerate(BOOKS)]
    for spec in SAMPLES:
        path = REPO / "test" / spec["file"]
        if path.exists():
            books.append((spec, path.read_bytes(), None))
    return books
