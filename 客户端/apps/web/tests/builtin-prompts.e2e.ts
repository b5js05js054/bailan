/** Persist the shipped prompt switches through the real settings and profile pipeline. */
import { mkdir, mkdtemp, readFile, rm, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import yaml from 'js-yaml'
import { chromium, type Page } from 'playwright'
import { expect, it, onTestFinished } from 'vitest'
import { launchWebScaffold, watchConsole, webSnapshotMode } from './scaffold.ts'
import { connectFreshWorkspaceZh, openSettings } from './support.ts'
import { stageDesktopPromptBundle } from '../../desktop/scripts/stage-prompt-bundle.ts'

async function setup(locale: 'en' | 'zh', withModelPicker = false) {
  const root = await mkdtemp(join(tmpdir(), 'builtin-prompts-web-'))
  onTestFinished(() => rm(root, { recursive: true, force: true, maxRetries: 5 }))
  await writeFile(join(root, 'package.json'), '{}')
  const modules = join(root, 'node_modules', '@deepseek-ai')
  await mkdir(modules, { recursive: true })
  const dir = join(root, 'node_modules', stageDesktopPromptBundle(root))
  await symlink(fileURLToPath(new URL('../../../vendor/schemastery', import.meta.url)),
    join(modules, 'schemastery'), process.platform === 'win32' ? 'junction' : 'dir')
  const offline = join(root, 'offline.json')
  await writeFile(offline, JSON.stringify([
    ...(withModelPicker ? [{ id: 'agent-default-model', config: { provider: 'deepseek-official', model: 'deepseek-v4-pro' } }] : []),
    { id: 'llm-relay', disabled: true },
    { id: 'relay-account', config: { apiOrigin: '' } },
    { id: 'media-controller', config: { relayURL: 'http://127.0.0.1:1' } },
  ]))
  const host = await launchWebScaffold({
    profile: { packages: [{ dir, enabled: true }] },
    ...(withModelPicker ? {
      replayFixture: fileURLToPath(new URL('./fixtures/deepseek-model-label-1017/session.v4.jsonl', import.meta.url)),
      replayProvidersOnly: true,
      replayProviders: [{ id: 'deepseek-official', name: 'DeepSeek', models: [
        { id: 'deepseek-v4-pro', name: 'DeepSeek-V4-Pro' }, { id: 'other-model', name: 'Other model' },
      ] }],
    } : {}),
    extraOverlayPath: [fileURLToPath(new URL('./pin-browse-picker.overlay.yml', import.meta.url)), offline],
  })
  onTestFinished(() => host.close())
  const browser = await chromium.launch()
  onTestFinished(() => browser.close())
  const page = await browser.newPage({ locale: locale === 'zh' ? 'zh-CN' : 'en-US', viewport: { width: 1440, height: 1000 } })
  page.setDefaultTimeout(15_000)
  const errors = watchConsole(page)
  await page.goto(host.authenticatedUrl)
  const open = async () => {
    await openSettings(page, locale)
    const dialog = page.getByRole('dialog', { name: locale === 'zh' ? '设置' : 'Settings', exact: true })
    await dialog.getByRole('button', { name: locale === 'zh' ? '通用设置' : 'General', exact: true }).click()
    return dialog
  }
  const stored = async () => {
    const rows = yaml.load(await readFile(join(host.harnessHome, 'profiles/scaffold/cordis.patch.yml'), 'utf8')) as { id?: string; config?: unknown }[]
    return rows.find(row => row.id === 'builtin-prompts')?.config ?? { infiniteGen2Enabled: false, gptInstructEnabled: false }
  }
  return { page, open, stored, errors, workspace: host.workspaceCwd }
}

async function toggle(page: Page, label: string) {
  const control = page.getByRole('switch', { name: label, exact: true })
  await expect.poll(() => control.isEnabled(), { timeout: 15_000 }).toBe(true)
  const [response] = await Promise.all([
    page.waitForResponse((response) => {
      if (response.request().method() !== 'POST' || new URL(response.url()).pathname !== '/api/settings/mutate') return false
      const body = response.request().postDataJSON() as { payload?: { args?: { ns?: string } } }
      return body.payload?.args?.ns === 'builtin-prompts'
    }),
    control.click(),
  ])
  expect(await response.json()).toMatchObject({ result: { ok: true } })
}

it.skipIf(webSnapshotMode() === 'record')('shows the enabled Infinite Gen 2 preset above the actual chat composer', async () => {
  const { page, open, workspace, errors } = await setup('zh', true)
  await connectFreshWorkspaceZh(page, workspace)
  const dock = page.locator('[data-conversation-region="composer"]').getByRole('status', { name: '无限二代', exact: true })
  expect(await dock.count()).toBe(0)
  const dialog = await open()
  await toggle(page, '无限二代')
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'hidden' })
  await dock.waitFor({ timeout: 10_000 })
  const modelPicker = page.getByRole('button', { name: /^选择模型/ })
  async function selectModel(name: string) {
    await modelPicker.click()
    await page.getByRole('menu', { name: '模型', exact: true }).getByRole('menuitemradio', { name, exact: true }).click()
    await expect.poll(() => modelPicker.getAttribute('aria-label')).toContain(name)
  }
  await selectModel('Other model')
  await dock.waitFor({ state: 'detached' })
  await selectModel('DeepSeek-V4-Pro')
  await dock.waitFor()
  await open()
  await toggle(page, '无限二代')
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'hidden' })
  await dock.waitFor({ state: 'detached' })
  expect(errors.pageErrors).toEqual([])
})

for (const locale of ['zh', 'en'] as const) {
  it.skipIf(webSnapshotMode() === 'record')('persists the two independent built-in prompt switches across reloads in ' + locale, async () => {
    const { page, open, stored, errors } = await setup(locale)
    const dialog = await open()
    const infiniteName = locale === 'zh' ? '无限二代' : 'Infinite Gen 2'
    const infinite = dialog.getByRole('switch', { name: infiniteName, exact: true })
    const gpt = dialog.getByRole('switch', { name: 'GPT Instruct', exact: true })
    await expect.poll(() => infinite.isEnabled(), { timeout: 15_000 }).toBe(true)
    expect(await infinite.getAttribute('aria-checked')).toBe('false')
    expect(await gpt.getAttribute('aria-checked')).toBe('false')
    expect(await dialog.getByText('GPT Instruct', { exact: true }).count()).toBe(1)

    await toggle(page, infiniteName)
    await expect.poll(stored).toEqual({ infiniteGen2Enabled: true, gptInstructEnabled: false })
    expect(await gpt.getAttribute('aria-checked')).toBe('false')
    await toggle(page, 'GPT Instruct')
    await expect.poll(stored).toEqual({ infiniteGen2Enabled: true, gptInstructEnabled: true })
    await page.reload({ waitUntil: 'load' })
    await open()
    await expect.poll(() => infinite.getAttribute('aria-checked')).toBe('true')
    expect(await gpt.getAttribute('aria-checked')).toBe('true')
    await toggle(page, infiniteName)
    await expect.poll(stored).toEqual({ infiniteGen2Enabled: false, gptInstructEnabled: true })
    expect(await gpt.getAttribute('aria-checked')).toBe('true')
    if (locale === 'zh' && process.env.DSH_BUILTIN_PROMPTS_SCREENSHOT) {
      await dialog.screenshot({ path: process.env.DSH_BUILTIN_PROMPTS_SCREENSHOT })
    }
    await toggle(page, 'GPT Instruct')
    await expect.poll(stored).toEqual({ infiniteGen2Enabled: false, gptInstructEnabled: false })
    await page.reload({ waitUntil: 'load' })
    await open()
    await expect.poll(() => infinite.getAttribute('aria-checked')).toBe('false')
    expect(await gpt.getAttribute('aria-checked')).toBe('false')
    expect(errors.pageErrors).toEqual([])
  })
}
