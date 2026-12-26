#!/usr/bin/env python3
"""造测试用的书（内容都是现编的）：
  make-book.py sample <out.epub>   图片、注释、书内链接、远程图片、脚本都有的小书（make smoke-book 用）
  make-book.py big <out.epub>      约 50 万字、100 章（量导入和打开时间）
  make-book.py big-txt <out.txt>   同样内容的 TXT（GB18030）
"""
import random
import struct
import sys
import zipfile
import zlib

CONTAINER = '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>'


def png(w, h, rgb):
    raw = b"".join(b"\0" + bytes(rgb) * w for _ in range(h))
    chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


def page(title, body):
    return f'<?xml version="1.0" encoding="utf-8"?><!DOCTYPE html><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>{title}</title><link rel="stylesheet" href="s.css"/></head><body>{body}</body></html>'


def epub(path, title, author, files, nav, images=()):
    items = "".join(f'<item id="f{i}" href="{n}" media-type="application/xhtml+xml"/>' for i, (n, _) in enumerate(files))
    items += "".join(f'<item id="i{i}" href="{n}" media-type="image/png"{p}/>' for i, (n, _, p) in enumerate(images))
    refs = "".join(f'<itemref idref="f{i}"/>' for i in range(len(files)))
    opf = f'<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title><dc:creator>{author}</dc:creator><dc:language>zh</dc:language></metadata><manifest><item id="nav" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/>{items}</manifest><spine>{refs}</spine></package>'
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", CONTAINER)
        z.writestr("OEBPS/content.opf", opf)
        z.writestr("OEBPS/nav.xhtml", page("目录", f'<nav epub:type="toc"><ol>{nav}</ol></nav>'))
        for n, b in files:
            z.writestr("OEBPS/" + n, b)
        for n, d, _ in images:
            z.writestr("OEBPS/" + n, d)


def sample(path):
    long = "".join(f'<p id="p{i}">Paragraph number {i} talks about the tide and the harbour in plain words.</p>' for i in range(60))
    one = (
        '<h1>Low Tide</h1><p>The sea has left<a epub:type="noteref" href="notes.xhtml#n1" id="r1"><sup>1</sup></a>, but not entirely.</p>'
        '<p><img src="images/a%20b.png" alt="harbour"/></p><p><img src="http://127.0.0.1:8768/evil.png" alt="remote"/></p>'
        '<script>window.__pwned = 1</script><p onclick="window.__pwned = 2">See <a href="two.xhtml#p40">paragraph forty</a> later.</p>'
    )
    files = [
        ("one.xhtml", page("Low Tide", one)),
        ("two.xhtml", page("High Tide", "<h1>High Tide</h1>" + long)),
        ("notes.xhtml", page("Notes", '<h1>Notes</h1><ol><li id="n1"><p><a href="one.xhtml#r1">1</a> A phrase used by local fishermen.</p></li></ol>')),
    ]
    nav = '<li><a href="one.xhtml">Low Tide</a></li><li><a href="two.xhtml">High Tide</a><ol><li><a href="two.xhtml#p30">Halfway</a></li></ol></li>'
    epub(path, "Tide Tables", "A. Writer", files, nav, [("images/a b.png", png(40, 30, (200, 30, 30)), ""), ("images/cover.png", png(60, 90, (30, 80, 160)), ' properties="cover-image"')])


CHARS = "的一是不了在人有我他这中大来上个国到说们为子和你地出道也时年得就那要下以生会自着去之过家学对可她里后小么心多天而能好都然没日于起还发成事只作当想看文无开手十用主行方又如前所本见经头面公同三已老从动两长"


def chapters():
    r = random.Random(7)
    for n in range(1, 101):
        paras = []
        for _ in range(50):
            s = "".join(r.choice(CHARS) for _ in range(98))
            paras.append(s[:40] + "，" + s[40:] + "。")
        yield f"第{n}章 潮汐之{CHARS[n % 40]}", paras


def big(path):
    files, nav = [], ""
    for i, (t, ps) in enumerate(chapters(), 1):
        files.append((f"c{i}.xhtml", page(t, f"<h1>{t}</h1>" + "".join(f"<p>{p}</p>" for p in ps))))
        nav += f'<li><a href="c{i}.xhtml">{t}</a></li>'
    epub(path, "五十万字的书", "测试", files, nav)


def big_txt(path):
    with open(path, "wb") as f:
        for t, ps in chapters():
            f.write((t + "\r\n" + "\r\n".join("　　" + p for p in ps) + "\r\n\r\n").encode("gb18030"))


{"sample": sample, "big": big, "big-txt": big_txt}[sys.argv[1]](sys.argv[2])
