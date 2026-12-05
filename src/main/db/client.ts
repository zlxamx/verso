import { DatabaseSync } from 'node:sqlite'
import { MIGRATIONS } from './migrations'

export type Db = DatabaseSync

/** 打开数据库并执行迁移。测试里传 ':memory:'。 */
export function openDb(path: string): Db {
  const db = new DatabaseSync(path)
  db.exec(
    'PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA temp_store = MEMORY; PRAGMA mmap_size = 67108864; PRAGMA foreign_keys = ON; PRAGMA busy_timeout = 3000;'
  )
  const migratedFrom = migrate(db)
  // 从 v1 升级到 v2 拆出冷表后做一次紧凑重排，让 articles 热表连续存放
  if (migratedFrom !== null && migratedFrom < 2 && path !== ':memory:') {
    try {
      db.exec('VACUUM;')
    } catch {
      // 空间不足或忙时跳过，不影响数据正确性
    }
  }
  return db
}

function migrate(db: Db): number | null {
  const row = db.prepare('PRAGMA user_version').get() as { user_version: number }
  if (row.user_version >= MIGRATIONS.length) return null
  const startVersion = row.user_version
  for (let v = startVersion; v < MIGRATIONS.length; v++) {
    db.exec('BEGIN')
    try {
      db.exec(MIGRATIONS[v]!)
      db.exec(`PRAGMA user_version = ${v + 1}`)
      db.exec('COMMIT')
    } catch (err) {
      db.exec('ROLLBACK')
      throw err
    }
  }
  return startVersion
}

/** 在一个事务里执行，出错自动回滚 */
export function tx<T>(db: Db, fn: () => T): T {
  db.exec('BEGIN')
  try {
    const out = fn()
    db.exec('COMMIT')
    return out
  } catch (err) {
    db.exec('ROLLBACK')
    throw err
  }
}
