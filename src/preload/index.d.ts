import type { VersoApi } from '../shared/api'

declare global {
  interface Window {
    verso: VersoApi
  }
}

export {}
