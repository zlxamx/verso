// 手动刷新的唯一入口：侧栏菜单、列表顶栏、快捷键 R 都走这里，进度、失败提示和完成反馈处处一样

import type { Scope } from '@shared/api'
import { useFeeds } from '../stores/feeds'
import { toast, useUi } from '../stores/ui'
import { call, errorMessage, verso } from './api'

/** 这一轮刷新是用户手动触发的（定时刷新不弹「已是最新」） */
let manual = false

export function takeManualRefresh(): boolean {
  const was = manual
  manual = false
  return was
}

/** 刷新当前范围里的订阅；没有订阅、或上一轮还没结束时什么都不做 */
export function refreshScope(scope: Scope): void {
  const ui = useUi.getState()
  const { feeds } = useFeeds.getState()
  if (!feeds.length || ui.refreshing) return

  let target: number[] | undefined
  if (scope.type === 'feed') target = [scope.id]
  else if (scope.type === 'folder') {
    target = feeds.filter((f) => f.folderId === scope.id).map((f) => f.id)
    if (!target.length) {
      toast('这个文件夹里还没有订阅')
      return
    }
  }

  manual = true
  ui.setRefreshing({ done: 0, total: target?.length ?? feeds.length })
  void call(verso.feeds.refresh(target)).catch((e: unknown) => {
    manual = false
    useUi.getState().setRefreshing(null)
    toast(errorMessage(e))
  })
}
