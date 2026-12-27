#!/usr/bin/env python3
"""造测试用的书（内容都是现编的）：
  make-book.py sample <out.epub>   图片、注释、书内链接、远程图片、脚本都有的小书（make smoke-book 用）
  make-book.py novel-en|novel-zh <out.epub>   有分部、多级目录、注释、插图、书末注释的小书（make smoke-book-reader 用）
  make-book.py novel-listed <out.epub>   同 novel-en，书末注释列在目录里（make smoke-books 用）
  make-book.py big <out.epub>      约 50 万字、100 章（量导入和打开时间）
  make-book.py big-txt <out.txt>   同样内容的 TXT（GB18030）
  make-book.py spread-zh|spread-en <out.epub>   双页用：标题、列表、引用、图、代码、表、跨几页的长段；中文那本还有约 17 万字的一章（make smoke-book-spread 用）
  make-book.py shelf <out 目录>    一批书和坏文件（make smoke-shelf 用）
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


EN = ["The room was so small that the bed and the desk had to take turns. In the morning the desk came down and the bed went up against the wall.",
      "She liked it that way. Nothing in the room was there by accident, and nothing had been put away and forgotten.",
      "Visitors always asked the same question, and she always gave the same answer: you do not live in a room, you live in the hours you spend there.",
      "Three books and a cup stood on the windowsill. The cup moved every evening; the books moved only when one of them was finished."]
ZH = ["她把那本潮汐表翻到最后一页。表格早已过期，数字却还是整整齐齐地排着，像一队不肯散去的人。",
      "退潮之后，滩涂上留下许多细小的水洼。每个水洼里都有一小片天空，风一吹，天空就皱起来。",
      "“你看，”他说，“海走了，但没有全走。”",
      "她没有回答，只是把裤脚又往上卷了一道，朝更远的地方走去。泥很软，每一步都要多花一点力气，像在和什么东西商量。",
      "他们先是看见一截船桨，后来是半只陶罐，再往前，是一排木桩，整整齐齐，像有人刚刚离开。"]


def novel(path, zh, listed=False):
    """书名页（目录里没有）· 第一部（两章，第二章有小节）· 第二部（一章长的、一章只有几句）· 书末注释（也不在目录里，算附属内容）"""
    text, count = (ZH, 60) if zh else (EN, 40)
    titles = ["第一章 潮汐表", "第二章 渡口", "第三章 退潮之后", "第四章 涨潮以前"] if zh else ["The Folding Desk", "Other Windows", "A Borrowed Coat", "The Last Boat"]
    parts, section, notes = (["第一部 涨潮", "第二部 退潮"], "夜里的船", "注释") if zh else (["Part One", "Part Two"], "At Night", "Notes")
    note = ("大干", "大干：当地渔民的说法，指一年里潮水退得最低的几天，多在春分和秋分前后。") if zh else ("a dry spell", "A phrase used by local fishermen for the few days when the tide goes out furthest.")
    body = lambda seed, n: "".join(f'<p id="p{i}">{text[(i * 7 + seed) % len(text)]}</p>' for i in range(n))
    mark = f'<p>{text[0]} {note[0]}<a epub:type="noteref" href="notes.xhtml#n1" id="r1"><sup>1</sup></a>。</p>' if zh else f'<p>They called it {note[0]}<a epub:type="noteref" href="notes.xhtml#n1" id="r1"><sup>1</sup></a>, and nobody asked why.</p>'
    see = '<p>参见<a href="c3.xhtml#p20">后面那一段</a>。</p>' if zh else '<p>See <a href="c3.xhtml#p20">a later passage</a>.</p>'
    files = [
        ("title.xhtml", page("t", "<p>" + ("潮汐表" if zh else "Small Rooms") + "</p>")),
        ("c1.xhtml", page(titles[0], f"<h1>{titles[0]}</h1>" + mark + see + '<p><img src="images/a.png" alt=""/></p>' + body(1, count))),
        ("c2.xhtml", page(titles[1], f"<h1>{titles[1]}</h1>" + body(2, count // 2) + f'<h2 id="s2">{section}</h2>' + body(3, count // 2))),
        ("c3.xhtml", page(titles[2], f"<h1>{titles[2]}</h1>" + body(4, count))),
        ("c4.xhtml", page(titles[3], f"<h1>{titles[3]}</h1>" + body(5, 3))),
        ("notes.xhtml", page(notes, f'<h1>{notes}</h1><ol><li id="n1"><p><a href="c1.xhtml#r1">1</a> {note[1]}</p></li></ol>')),
    ]
    row = lambda i: f'<li><a href="c{i + 1}.xhtml">{titles[i]}</a></li>'
    nav = (f'<li><span>{parts[0]}</span><ol>{row(0)}<li><a href="c2.xhtml">{titles[1]}</a><ol><li><a href="c2.xhtml#s2">{section}</a></li></ol></li></ol></li>'
           f'<li><span>{parts[1]}</span><ol>{row(2)}{row(3)}</ol></li>' + (f'<li><a href="notes.xhtml">{notes}</a></li>' if listed else ''))
    epub(path, "潮汐表" if zh else "Small Rooms", "林舟" if zh else "A. Writer", files, nav, [("images/a.png", png(480, 200, (120, 150, 170)), "")])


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


def small(path, title, author, n, cover=None):
    files = [(f"c{i}.xhtml", page(f"第{i}章", f"<h1>第{i}章</h1>" + f"<p>{title}，第 {i} 章的正文，内容是现编的。</p>" * 40)) for i in range(1, n + 1)]
    nav = "".join(f'<li><a href="c{i}.xhtml">第{i}章</a></li>' for i in range(1, n + 1))
    epub(path, title, author, files, nav, [("images/cover.png", png(60, 90, cover), ' properties="cover-image"')] if cover else ())


def spread(path, zh):
    """第一章什么都有（注释、书内链接、小节、横图、比一页还高的竖图、跨几页的长段）· 第二章普通 · 第三章很长（中文）· 最后一章只有几句 · 书末注释"""
    text = ZH if zh else EN
    titles = ["退潮之后", "渡口", "很长的一章", "涨潮以前"] if zh else ["The Folding Desk", "Other Windows", "A Borrowed Coat", "The Last Boat"]
    body = lambda seed, n: "".join(f'<p id="p{seed}-{i}">{text[(i * 7 + seed) % len(text)]}</p>' for i in range(n))
    mark = f'<p>{text[0]}{"大干" if zh else " A dry spell"}<a epub:type="noteref" href="notes.xhtml#n1" id="r1"><sup>1</sup></a>{"。" if zh else "."} <a href="c2.xhtml#p2-20">{"后面那一段" if zh else "a later passage"}</a></p>'
    odd = (f'<ul><li>{text[1]}</li><li>{text[2]}</li></ul><blockquote><p>{text[3]}</p><p>{text[1]}</p></blockquote>'
           f'<pre><code>tide = [3, 1, 4]\nfor t in tide:\n    print(t)</code></pre>'
           + '<table>' + "".join(f"<tr><td>{i} : 40</td><td>{text[i % 3 + 1]}</td></tr>" for i in range(4)) + '</table>')
    one = (f"<h1>{titles[0]}</h1>" + mark + body(1, 9) + '<p><img src="images/wide.png" alt=""/></p>' + body(4, 7) + f'<h2 id="s1">{"夜里的船" if zh else "At Night"}</h2>' + body(2, 6) + odd
           + body(3, 5) + '<p><img src="images/tall.png" alt=""/></p>' + body(1, 4) + f'<p id="long">{" ".join(text) * (14 if zh else 9)}</p>' + f'<h2 id="s2">{"木桩" if zh else "Morning"}</h2>' + body(5, 12))
    long = "".join(f'<p>{"".join(text[(i + k) % len(text)] for k in range(1 + i % 3))}</p>' + (f"<h2>{i // 40 + 1}</h2>" if i % 40 == 20 else "") for i in range(2000 if zh else 40))
    files = [("c1.xhtml", page(titles[0], one)), ("c2.xhtml", page(titles[1], f"<h1>{titles[1]}</h1>" + body(2, 60))), ("c3.xhtml", page(titles[2], f"<h1>{titles[2]}</h1>" + long)),
             ("c4.xhtml", page(titles[3], f"<h1>{titles[3]}</h1>" + body(5, 3))),
             ("notes.xhtml", page("n", f'<h1>{"注释" if zh else "Notes"}</h1><ol><li id="n1"><p><a href="c1.xhtml#r1">1</a> {"大干：当地渔民的说法，指一年里潮水退得最低的几天，多在春分和秋分前后。" if zh else "A phrase used by local fishermen for the few days when the tide goes out furthest."}</p></li></ol>'))]
    nav = "".join(f'<li><a href="c{i + 1}.xhtml">{t}</a>' + (f'<ol><li><a href="c1.xhtml#s1">{"夜里的船" if zh else "At Night"}</a></li><li><a href="c1.xhtml#s2">{"木桩" if zh else "Morning"}</a></li></ol>' if i == 0 else "") + "</li>" for i, t in enumerate(titles))
    epub(path, "潮汐表" if zh else "Small Rooms", "林舟" if zh else "A. Writer", files, nav, [("images/wide.png", png(480, 170, (120, 150, 170)), ""), ("images/tall.png", png(500, 1500, (150, 170, 120)), "")])


def shelf(out):
    small(f"{out}/长夜行船.epub", "长夜行船", "顾南", 24)
    small(f"{out}/潮汐表.epub", "潮汐表", "林舟", 12)
    small(f"{out}/潮汐表 副本.epub", "潮汐表", "林舟", 12)
    small(f"{out}/small-rooms.epub", "Small Rooms", "E. Marlow", 9, (240, 236, 224))
    with open(f"{out}/旧城故事.txt", "w", encoding="utf-8") as f:
        f.write("".join(f"第{i}章 旧城{i}\n" + "　　这一章的正文是现编的，说的是旧城里的一条街。\n" * 30 for i in range(1, 49)))
    with open(f"{out}/雨夜札记.txt", "wb") as f:
        f.write(("雨落在屋檐上，声音很轻，没有章节标题的随笔就这样一直写下去。\n" * 3000).encode("gb18030"))
    with open(f"{out}/损坏.epub", "wb") as f:
        f.write(b"PK\x03\x04 broken")
    with open(f"{out}/订阅.opml", "w") as f:
        f.write('<opml version="2.0"><body/></opml>')
    for i, (t, a) in enumerate([("厨房里的时间", "沈一粟"), ("山中手记", "周禾"), ("机器简史", "何砚"), ("The Quiet Map", "A. Lind"), ("慢慢来", "方野")]):
        small(f"{out}/more-{i}.epub", t, a, 6)


{"sample": sample, "novel-en": lambda p: novel(p, False), "novel-listed": lambda p: novel(p, False, True), "novel-zh": lambda p: novel(p, True), "big": big, "big-txt": big_txt, "spread-zh": lambda p: spread(p, True), "spread-en": lambda p: spread(p, False), "shelf": shelf}[sys.argv[1]](sys.argv[2])
