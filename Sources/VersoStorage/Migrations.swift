// 由脚本从 src/main/db/migrations.ts 逐字复制（契约 §6.1：v1、v2 冻结，不能改）。
// MigrationTests 会把这里和 TS 源文件逐字节比对。

enum Migrations {
  static let all: [String] = [v1, v2]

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
}
