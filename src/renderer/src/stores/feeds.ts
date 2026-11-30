import { useEffect } from 'react'
import { create } from 'zustand'
import type { Counts, Feed, Folder } from '@shared/api'
import { call, verso } from '../lib/api'
import { useUi } from './ui'

interface FeedsState {
  loaded: boolean
  folders: Folder[]
  feeds: Feed[]
  counts: Counts
  load(): Promise<void>
  loadCounts(): Promise<void>
}

export const useFeeds = create<FeedsState>((set) => ({
  loaded: false,
  folders: [],
  feeds: [],
  counts: { unread: 0, starred: 0, byFeed: {}, byFolder: {} },
  async load() {
    const [{ folders, feeds }, counts] = await Promise.all([call(verso.feeds.list()), call(verso.counts.get())])
    set({ loaded: true, folders, feeds, counts })
  },
  async loadCounts() {
    set({ counts: await call(verso.counts.get()) })
  }
}))

/** 在 App 里挂一次：数据版本变了就重新读取订阅和计数 */
export function useFeedsSync(): void {
  const dataVersion = useUi((s) => s.dataVersion)
  const countsVersion = useUi((s) => s.countsVersion)
  useEffect(() => {
    void useFeeds.getState().load()
  }, [dataVersion])
  useEffect(() => {
    if (countsVersion) void useFeeds.getState().loadCounts()
  }, [countsVersion])
}

export const feedById = (id: number): Feed | undefined => useFeeds.getState().feeds.find((f) => f.id === id)
