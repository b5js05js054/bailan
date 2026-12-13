/**
 * Framework-free boot page and failure report. It remains available when a
 * client plugin fails because React arrives only with the UI renderer.
 * @module @deepseek-ai/dsh-client-web/src/boot-page
 */
import { BRAND_MARK_HREF } from '@deepseek-ai/dsh-client-ui-primitives'
import { bootMessages } from './boot-locales.ts'
import type { LoaderEntryState } from './loader-status.ts'
import css from './boot-page.module.css'

/** Create a div with one module class and optional text. */
function div(className: string | undefined, text?: string): HTMLDivElement {
  const el = document.createElement('div')
  el.className = className ?? ''
  if (text !== undefined) el.textContent = text
  return el
}

/** Kernel-owned page mounted below the application's root element. */
export class BootPage {
  private readonly root: HTMLDivElement
  private readonly card: HTMLDivElement
  private readonly brand: HTMLDivElement
  private readonly wordmark: HTMLDivElement
  private readonly messages = bootMessages()
  private readonly spinner: HTMLDivElement
  private readonly hint: HTMLDivElement
  private readonly states = new Map<string, LoaderEntryState>()
  private readonly active = new Set<string>()
  private total = 0
  private failure: string | undefined

  /**
   * Build and attach the boot page.
   * @param container - Application mount point.
   */
  constructor(container: HTMLElement) {
    this.root = div(css.boot)
    this.root.dataset.dshBoot = ''
    const landscape = div(css.landscape)
    landscape.setAttribute('aria-hidden', 'true')
    landscape.append(div(css.summit))
    this.card = div(css.card)
    this.brand = div(css.brand)
    const mark = document.createElement('img')
    mark.src = BRAND_MARK_HREF
    mark.alt = ''
    mark.width = 80
    mark.height = 80
    this.wordmark = div(css.wordmark, this.messages.brand)
    this.brand.append(mark, this.wordmark, div(css.tagline, this.messages.tagline))
    this.spinner = div(css.spinner)
    this.spinner.dataset.dshBootSpinner = ''
    this.spinner.setAttribute('role', 'progressbar')
    this.spinner.setAttribute('aria-label', this.messages.loading)
    this.hint = div(css.hint, this.messages.loading)
    this.hint.setAttribute('role', 'status')
    this.card.append(this.brand, this.spinner, this.hint)
    this.root.append(landscape, this.card)
    container.append(this.root)
    this.updateProgress()
  }

  /**
   * Set the number of loader entries represented by the progress track.
   * @param total - Complete boot roster size.
   */
  setTotal(total: number): void {
    this.total = total
    this.updateProgress()
  }

  /**
   * Project one loader entry's fiber state.
   * @param id - Loader entry name.
   * @param state - Projected fiber state.
   */
  setState(id: string, state: LoaderEntryState): void {
    this.states.set(id, state)
    if (state === 'active') this.active.add(id)
    this.updateProgress()
    this.render()
  }

  /**
   * Display the boot failure report.
   * @param message - Failure report text.
   */
  fail(message: string): void {
    this.failure = message
    this.render()
  }

  /** Detach the page before or after the UI renderer takes the mount point. */
  dispose(): void {
    this.root.remove()
  }

  /** Redraw the state-dependent content below the wordmark. */
  private render(): void {
    const failed = [...this.states].filter(([, state]) => state === 'failed').map(([id]) => id)
    if (this.failure === undefined && failed.length === 0) {
      if (this.spinner.parentElement !== this.card) {
        this.card.replaceChildren(this.brand, this.spinner, this.hint)
      }
      return
    }
    const report = div(css.failed)
    report.setAttribute('role', 'alert')
    report.append(div(css.failedTitle, this.messages.failed))
    for (const id of failed) report.append(div(css.failedItem, id))
    if (this.failure !== undefined) report.append(div(css.failedItem, this.failure))
    this.card.replaceChildren(this.brand, report)
  }

  /** Advance the track as loader entries activate; unknown totals stay indeterminate. */
  private updateProgress(): void {
    const ratio = this.total === 0 ? 0 : Math.min(this.active.size / this.total, 1)
    const percent = String(Math.round(ratio * 100))
    this.spinner.toggleAttribute('data-indeterminate', this.total === 0)
    if (this.total === 0) this.spinner.removeAttribute('aria-valuenow')
    else this.spinner.setAttribute('aria-valuenow', percent)
    this.spinner.style.setProperty('--dsh-boot-progress', percent + '%')
  }
}
