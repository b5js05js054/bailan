/** Initial-page copy, available before the locale plugin activates. */
const en = {
  brand: 'DevinHub',
  tagline: 'Bring your ideas to life.',
  loading: 'Loading plugins…',
  failed: 'Failed to load plugins',
} as const

type BootMessages = { readonly [Key in keyof typeof en]: string }

const zh = {
  brand: 'DevinHub',
  tagline: '让想法，成为现实。',
  loading: '正在准备工作区…',
  failed: '工作区加载失败',
} as const satisfies BootMessages

/** Select initial copy from browser language preferences before plugins activate.
 * @returns Chinese or English initialization messages.
 */
export function bootMessages(): BootMessages {
  const language = [...navigator.languages, navigator.language].find(tag => /^(?:zh|en)(?:-|$)/i.test(tag))
    ?? document.documentElement.lang
  return language.toLowerCase().startsWith('zh') ? zh : en
}
