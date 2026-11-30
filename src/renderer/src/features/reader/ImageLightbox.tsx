// 正文图片全屏预览：加载原图、滚轮 / 双击缩放、拖动平移（对齐 Folo PreviewMediaContent），并允许 HDR 显示

import * as RDialog from '@radix-ui/react-dialog'
import { X } from 'lucide-react'
import { useState } from 'react'
import { TransformComponent, TransformWrapper } from 'react-zoom-pan-pinch'

export interface LightboxImage {
  src: string
  fallback: string
}

export function ImageLightbox({ image, onClose }: { image: LightboxImage | null; onClose: () => void }): React.JSX.Element {
  return (
    <RDialog.Root open={image !== null} onOpenChange={(o) => !o && onClose()}>
      <RDialog.Portal>
        <RDialog.Overlay className="verso-overlay fixed inset-0 z-50 bg-black/80 backdrop-blur-xs" />
        <RDialog.Content
          aria-describedby={undefined}
          onClick={(e) => {
            // 点图片本身（含拖动、双击缩放）不关闭，点空白处关闭。
            // 缩放库给 img 设了 pointer-events: none，事件目标拿不到 img，只能按位置判断
            const rect = e.currentTarget.querySelector('img')?.getBoundingClientRect()
            const onImage =
              rect && e.clientX >= rect.left && e.clientX <= rect.right && e.clientY >= rect.top && e.clientY <= rect.bottom
            if (!onImage) onClose()
          }}
          className="verso-dialog fixed inset-0 z-50 outline-none"
        >
          <RDialog.Title className="sr-only">图片预览</RDialog.Title>
          {image && <ZoomableImage key={image.src} image={image} />}
          <RDialog.Close asChild>
            <button
              type="button"
              aria-label="关闭图片预览"
              onClick={(e) => {
                e.stopPropagation()
                onClose()
              }}
              className="fixed right-5 top-5 z-10 flex size-9 cursor-pointer items-center justify-center rounded-full border-0 bg-white/15 text-white backdrop-blur-md transition-colors hover:bg-white/25"
            >
              <X size={18} />
            </button>
          </RDialog.Close>
        </RDialog.Content>
      </RDialog.Portal>
    </RDialog.Root>
  )
}

function ZoomableImage({ image }: { image: LightboxImage }): React.JSX.Element {
  const [src, setSrc] = useState(image.src)
  // Folo 最大放大 2 倍；原图比窗口大很多时，放宽到能看到 1:1 像素
  const [maxScale, setMaxScale] = useState(2)

  return (
    <TransformWrapper
      minScale={1}
      maxScale={maxScale}
      wheel={{ step: 0.1 }}
      doubleClick={{ step: 2, mode: 'toggle', animationTime: 200 }}
      limitToBounds
      centerOnInit
      centerZoomedOut
    >
      <TransformComponent
        wrapperStyle={{ width: '100%', height: '100%' }}
        contentStyle={{ width: '100%', height: '100%', display: 'flex', alignItems: 'center', justifyContent: 'center' }}
      >
        <img
          src={src}
          alt=""
          referrerPolicy="no-referrer"
          onLoad={(e) => {
            const el = e.currentTarget
            if (el.clientWidth > 0) setMaxScale(Math.max(2, el.naturalWidth / el.clientWidth))
          }}
          onError={() => {
            // 原图加载失败（防盗链、地址猜错等）时退回正文里那张
            if (src !== image.fallback) setSrc(image.fallback)
          }}
          className="max-h-[90vh] max-w-[92vw] rounded-lg object-contain shadow-2xl [dynamic-range-limit:no-limit]"
        />
      </TransformComponent>
    </TransformWrapper>
  )
}
