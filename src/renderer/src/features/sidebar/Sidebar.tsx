// 侧栏（Claude 主线实现）。占位。
import { CornerPlayer } from '../player'

export function Sidebar(): React.JSX.Element {
  return (
    <nav aria-label="订阅" className="flex w-64 shrink-0 flex-col border-r border-line bg-side">
      <div className="drag h-[52px] shrink-0" />
      <div className="flex-1" />
      <CornerPlayer />
    </nav>
  )
}
