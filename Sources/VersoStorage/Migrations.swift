// v1、v2 由脚本从 src/main/db/migrations.ts 逐字复制（契约 §6.1：冻结，不能改）。
// MigrationTests 会把这两版和历史基准逐字节比对。v3 起只新增表、列、索引（Electron 版看到更高的 user_version 会跳过迁移）。

enum Migrations {
  static let all: [String] = [v1, v2, v3, v4, v5, v6, v7, v8, v9]

  static let v1 = #"""

  CREATE TABLE folders (
    id          INTEGER PRIMARY KEY,
    name        TEXT NOT NULL UNIQUE,
    sort_order  INTEGER NOT NULL DEFAULT 0
  );

  CREATE TABLE feeds (
    id               INTEGER PRIMARY KEY,
    folder_id        INTEGER REFERENCES folders(id) ON DELETE SET NULL,
    title            TEXT NOT NULL,
    feed_url         TEXT NOT NULL UNIQUE,
    site_url         TEXT,
    icon_url         TEXT,
    always_full_text INTEGER NOT NULL DEFAULT 0,
    etag             TEXT,
    last_modified    TEXT,
    last_fetched_at  INTEGER,
    last_error       TEXT,              -- VersoError 的 JSON
    sort_order       INTEGER NOT NULL DEFAULT 0,
    created_at       INTEGER NOT NULL
  );

  CREATE TABLE articles (
    id                INTEGER PRIMARY KEY,
    feed_id           INTEGER NOT NULL REFERENCES feeds(id) ON DELETE CASCADE,
    guid              TEXT NOT NULL,     -- 缺失时依次回退：link → sha256(title + 日期)
    title             TEXT NOT NULL,
    title_zh          TEXT,
    url               TEXT,
    author            TEXT,
    snippet           TEXT NOT NULL DEFAULT '',
    content_html      TEXT NOT NULL DEFAULT '',
    is_full_text      INTEGER NOT NULL DEFAULT 0,
    word_count        INTEGER NOT NULL DEFAULT 0,
    published_at      INTEGER NOT NULL,
    fetched_at        INTEGER NOT NULL,
    is_read           INTEGER NOT NULL DEFAULT 0,
    is_starred        INTEGER NOT NULL DEFAULT 0,
    translation_state TEXT NOT NULL DEFAULT 'none',   -- none | partial | done
    audio_url         TEXT,
    audio_duration    INTEGER,
    cover_url         TEXT,
    UNIQUE (feed_id, guid)
  );
  CREATE INDEX idx_articles_feed_pub ON articles (feed_id, published_at DESC);
  CREATE INDEX idx_articles_unread ON articles (is_read, published_at DESC);
  CREATE INDEX idx_articles_starred ON articles (is_starred, published_at DESC);

  -- 段落级译文缓存：没有记录的段就是还没翻 / 翻失败
  CREATE TABLE translations (
    article_id      INTEGER NOT NULL REFERENCES articles(id) ON DELETE CASCADE,
    para_hash       TEXT NOT NULL,
    translated_html TEXT NOT NULL,
    model           TEXT NOT NULL,
    created_at      INTEGER NOT NULL,
    PRIMARY KEY (article_id, para_hash)
  );

  CREATE TABLE usage_log (
    id                INTEGER PRIMARY KEY,
    article_id        INTEGER,
    model             TEXT NOT NULL,
    prompt_tokens     INTEGER NOT NULL,
    completion_tokens INTEGER NOT NULL,
    created_at        INTEGER NOT NULL
  );
  CREATE INDEX idx_usage_created ON usage_log (created_at);

  CREATE TABLE settings (
    key   TEXT PRIMARY KEY,
    value TEXT NOT NULL                 -- JSON；API Key 存 safeStorage 加密后的 base64
  );
  
"""#

  static let v2 = #"""

  CREATE TABLE article_bodies (
    article_id   INTEGER PRIMARY KEY REFERENCES articles(id) ON DELETE CASCADE,
    content_html TEXT NOT NULL DEFAULT ''
  );

  INSERT INTO article_bodies (article_id, content_html)
  SELECT id, content_html FROM articles WHERE content_html != '';

  UPDATE articles SET content_html = '' WHERE content_html != '';

  DROP INDEX IF EXISTS idx_articles_feed_pub;
  DROP INDEX IF EXISTS idx_articles_unread;
  DROP INDEX IF EXISTS idx_articles_starred;

  CREATE INDEX idx_articles_pub_id ON articles (published_at DESC, id DESC);
  CREATE INDEX idx_articles_feed_pub ON articles (feed_id, published_at DESC, id DESC);
  CREATE INDEX idx_articles_unread ON articles (is_read, published_at DESC, id DESC);
  CREATE INDEX idx_articles_starred ON articles (is_starred, published_at DESC, id DESC);

  -- 兼容直接向 articles.content_html 写入的场景（如旧调用或单元测试）：自动转存冷表并清空热表列
  CREATE TRIGGER trg_articles_body_insert
  AFTER INSERT ON articles
  WHEN NEW.content_html != ''
  BEGIN
    INSERT OR REPLACE INTO article_bodies (article_id, content_html) VALUES (NEW.id, NEW.content_html);
    UPDATE articles SET content_html = '' WHERE id = NEW.id;
  END;

  CREATE TRIGGER trg_articles_body_update
  AFTER UPDATE OF content_html ON articles
  WHEN NEW.content_html != ''
  BEGIN
    INSERT OR REPLACE INTO article_bodies (article_id, content_html) VALUES (NEW.id, NEW.content_html);
    UPDATE articles SET content_html = '' WHERE id = NEW.id;
  END;
  
"""#

  /// v3：记录每篇文章最近一次被打开的时间，用于侧栏「最常读」排序。新表，不改已有表。
  static let v3 = #"""
  CREATE TABLE article_opens (
    article_id INTEGER PRIMARY KEY REFERENCES articles(id) ON DELETE CASCADE,
    opened_at  INTEGER NOT NULL
  );
  CREATE INDEX idx_article_opens_at ON article_opens (opened_at);

  -- 老库回填：翻译过、加过星标的文章都算真读过，升级当天「最常读」就有依据
  INSERT OR IGNORE INTO article_opens (article_id, opened_at)
  SELECT article_id, MAX(created_at) FROM translations GROUP BY article_id;
  INSERT OR IGNORE INTO article_opens (article_id, opened_at)
  SELECT id, fetched_at FROM articles WHERE is_starred = 1;
"""#

  /// v4：笔记与卡片库（设计方案 §2.2）。只新增表和索引；摘录对文章 ON DELETE SET NULL，删文章、删源后摘录靠快照字段保留出处。
  static let v4 = #"""
  CREATE TABLE excerpts (
    id               INTEGER PRIMARY KEY,
    article_id       INTEGER REFERENCES articles(id) ON DELETE SET NULL,
    source_title     TEXT NOT NULL,
    source_url       TEXT,
    feed_title       TEXT NOT NULL DEFAULT '',
    quote_text       TEXT NOT NULL DEFAULT '',
    quote_translated TEXT,
    note             TEXT NOT NULL DEFAULT '',
    color            TEXT NOT NULL DEFAULT 'yellow',
    status           TEXT NOT NULL DEFAULT 'inbox',
    prefix_text      TEXT NOT NULL DEFAULT '',
    suffix_text      TEXT NOT NULL DEFAULT '',
    start_block_hash TEXT,
    start_offset     INTEGER,
    end_block_hash   TEXT,
    end_offset       INTEGER,
    created_at       INTEGER NOT NULL,
    updated_at       INTEGER NOT NULL,
    CHECK (quote_text != '' OR COALESCE(quote_translated, '') != '')
  );
  CREATE INDEX idx_excerpts_article ON excerpts (article_id, created_at ASC);
  CREATE INDEX idx_excerpts_status ON excerpts (status, updated_at DESC, id DESC);
  CREATE INDEX idx_excerpts_updated ON excerpts (updated_at DESC, id DESC);

  CREATE TABLE cards (
    id          INTEGER PRIMARY KEY,
    title       TEXT NOT NULL UNIQUE COLLATE NOCASE,
    body        TEXT NOT NULL DEFAULT '',
    created_at  INTEGER NOT NULL,
    updated_at  INTEGER NOT NULL
  );
  CREATE INDEX idx_cards_updated ON cards (updated_at DESC, id DESC);

  CREATE TABLE card_excerpts (
    card_id     INTEGER NOT NULL REFERENCES cards(id) ON DELETE CASCADE,
    excerpt_id  INTEGER NOT NULL REFERENCES excerpts(id) ON DELETE CASCADE,
    linked_at   INTEGER NOT NULL,
    PRIMARY KEY (card_id, excerpt_id)
  );
  CREATE INDEX idx_card_excerpts_excerpt ON card_excerpts (excerpt_id);

  CREATE TABLE card_links (
    source_card_id INTEGER NOT NULL REFERENCES cards(id) ON DELETE CASCADE,
    target_card_id INTEGER NOT NULL REFERENCES cards(id) ON DELETE CASCADE,
    PRIMARY KEY (source_card_id, target_card_id)
  );
  CREATE INDEX idx_card_links_target ON card_links (target_card_id);
"""#

  static let v5 = #"""
  -- 卡片手动关联（与正文 [[…]] 解析的出链区分，重建出链时不删手动关联）
  ALTER TABLE card_links ADD COLUMN manual INTEGER NOT NULL DEFAULT 0;
"""#

  static let v6 = #"""
  -- 摘录划在哪一侧（2026-12-17）：original = 原文，translation = 译文。划译文时只在译文上画高亮、列表显示译文；
  -- 旧库分不出当时划的是哪一侧，一律按原文，只有译文、没有原文的旧摘录按译文
  ALTER TABLE excerpts ADD COLUMN quote_side TEXT NOT NULL DEFAULT 'original';
  UPDATE excerpts SET quote_side = 'translation' WHERE quote_text = '';
"""#

  /// v7：阅读位置，一篇一行；读完或手动标为已读时删掉
  static let v7 = #"""
  CREATE TABLE article_progress (
    article_id   INTEGER PRIMARY KEY REFERENCES articles(id) ON DELETE CASCADE,
    percent      REAL NOT NULL,         -- 0–100
    block_hash   TEXT,                  -- 屏幕顶部那一段的内容 hash
    block_offset REAL NOT NULL DEFAULT 0,
    updated_at   INTEGER NOT NULL
  );
"""#

  /// v8：电子书。只新增表和索引；正文不进库，按 book_chapters.source 从 books/<uid>/ 里的原文件解析
  static let v8 = #"""
  CREATE TABLE books (
    id             INTEGER PRIMARY KEY,
    uid            TEXT NOT NULL UNIQUE,   -- books/ 下的目录名
    format         TEXT NOT NULL,          -- epub | txt
    title          TEXT NOT NULL,
    author         TEXT NOT NULL DEFAULT '',
    language       TEXT,
    file_name      TEXT NOT NULL,          -- books/<uid>/ 里的文件名
    file_hash      TEXT NOT NULL,          -- 原文件的 sha256
    text_encoding  TEXT,                   -- TXT 导入时认出的编码，重新解析时照用
    cover_file     TEXT,
    parser_version INTEGER NOT NULL,
    state          TEXT NOT NULL DEFAULT 'unread',   -- unread | reading | finished
    added_at       INTEGER NOT NULL,
    last_read_at   INTEGER
  );
  CREATE INDEX idx_books_hash ON books (file_hash);

  CREATE TABLE book_chapters (
    id         INTEGER PRIMARY KEY,
    book_id    INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    idx        INTEGER NOT NULL,           -- 从 0 起
    title      TEXT NOT NULL,
    source     TEXT NOT NULL,              -- 在原文件里的起止位置（JSON）
    char_count INTEGER NOT NULL,           -- 不算空白
    word_count INTEGER NOT NULL,
    linear     INTEGER NOT NULL DEFAULT 1, -- 0 = 书末注释等附属内容
    UNIQUE (book_id, idx)
  );

  CREATE TABLE book_toc (
    book_id    INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    idx        INTEGER NOT NULL,
    level      INTEGER NOT NULL,
    title      TEXT NOT NULL,
    chapter_id INTEGER NOT NULL REFERENCES book_chapters(id) ON DELETE CASCADE,
    anchor     TEXT,
    is_part    INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (book_id, idx)
  );
  CREATE INDEX idx_book_toc_chapter ON book_toc (chapter_id);

  -- 一本书一行：读到哪一章的哪里
  CREATE TABLE book_progress (
    book_id      INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
    chapter_id   INTEGER NOT NULL REFERENCES book_chapters(id) ON DELETE CASCADE,
    percent      REAL NOT NULL,            -- 章内 0–100
    block_hash   TEXT,
    block_offset REAL NOT NULL DEFAULT 0,
    updated_at   INTEGER NOT NULL
  );
  CREATE INDEX idx_book_progress_chapter ON book_progress (chapter_id);

  -- 与 translations 相同，只是按章存
  CREATE TABLE chapter_translations (
    chapter_id      INTEGER NOT NULL REFERENCES book_chapters(id) ON DELETE CASCADE,
    para_hash       TEXT NOT NULL,
    translated_html TEXT NOT NULL,
    model           TEXT NOT NULL,
    created_at      INTEGER NOT NULL,
    PRIMARY KEY (chapter_id, para_hash)
  );

  -- 书里的摘录多一行：来自哪本书哪一章。书删掉后 id 变空，快照还在
  CREATE TABLE book_excerpts (
    excerpt_id    INTEGER PRIMARY KEY REFERENCES excerpts(id) ON DELETE CASCADE,
    book_id       INTEGER REFERENCES books(id) ON DELETE SET NULL,
    chapter_id    INTEGER REFERENCES book_chapters(id) ON DELETE SET NULL,
    book_uid      TEXT NOT NULL,
    book_title    TEXT NOT NULL,
    book_author   TEXT NOT NULL DEFAULT '',
    chapter_title TEXT NOT NULL,
    chapter_index INTEGER NOT NULL,
    block_index   INTEGER                  -- 从第几段开始，章内排序用
  );
  CREATE INDEX idx_book_excerpts_book ON book_excerpts (book_id);
  CREATE INDEX idx_book_excerpts_uid ON book_excerpts (book_uid);
  CREATE INDEX idx_book_excerpts_chapter ON book_excerpts (chapter_id);
"""#

  /// v9：划线的样子（fill 涂色 | line 横线 | wave 波浪线）。以前的都是涂色
  static let v9 = #"""
  ALTER TABLE excerpts ADD COLUMN mark_style TEXT NOT NULL DEFAULT 'fill';
"""#
}
