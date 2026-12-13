vi.mock('../src/web-document.ts', () => ({ authenticateWebHost: async () => 'test-cookie', serveWebDocument: vi.fn(), forwardWebRequest: vi.fn() }))
/** Welcome startup uses the Host before transitioning to the workspace. */

import { afterEach, expect, it, vi } from 'vitest'
import type { BrowserWindowConstructorOptions } from 'electron'
import type { DesktopLocale } from '../src/locale.ts'
import type { RelayWelcomeState, WelcomeOperations } from '../src/welcome-api.ts'
import { DESKTOP_IPC } from '../src/ipc.ts'

const state = vi.hoisted(() => ({
  appListeners: new Map<string, (...args: unknown[]) => void>(),
  dialogLocale: undefined as (() => DesktopLocale) | undefined,
  beforeRead: vi.fn(async () => {}),
  beforeWelcome: vi.fn(async () => {}),
  copy: vi.fn(),
  relayState: vi.fn<() => Promise<RelayWelcomeState>>(),
  relaySignOut: vi.fn<() => Promise<RelayWelcomeState>>(),
  relayActivate: vi.fn<(cardKey: string) => Promise<{ ok: boolean; message: string }>>(),
  quit: vi.fn(),
  startHost: vi.fn().mockResolvedValue({ url: 'http://127.0.0.1:3080/?token=test', injections: [] }),
  stopHost: vi.fn<() => Promise<void>>().mockResolvedValue(undefined),
  loadWorkspace: vi.fn<(url: string) => Promise<void>>().mockResolvedValue(undefined),
  showWorkspace: vi.fn(),
  showInactiveWorkspace: vi.fn(),
  focusWorkspace: vi.fn(),
  moveTopWorkspace: vi.fn(),
  openDevTools: vi.fn(),
  closeWelcome: vi.fn(),
  welcomeLocale: undefined as DesktopLocale | undefined,
  preference: 'zh',
  relayReady: false,
  handlers: new Map<string, (...args: unknown[]) => unknown>(),
  listeners: new Map<string, (...args: unknown[]) => void>(),
  contents: undefined as { mainFrame: { url: string } } | undefined,
  windowOptions: undefined as BrowserWindowConstructorOptions | undefined,
  menu: vi.fn(),
  operations: undefined as WelcomeOperations | undefined,
  nativeTheme: { themeSource: 'system', shouldUseDarkColors: false },
}))

vi.mock('../src/crash-report.ts', async importOriginal => ({
  ...await importOriginal<typeof import('../src/crash-report.ts')>(),
  writeCrashReport: vi.fn(async () => undefined),
  pruneCrashReports: vi.fn(async () => {}),
}))
vi.mock('electron', () => ({
  clipboard: { writeText: state.copy },
  app: {
    isPackaged: false,
    name: 'Harness',
    requestSingleInstanceLock: () => true,
    setAsDefaultProtocolClient: vi.fn(),
    whenReady: () => Promise.resolve(),
    getLocale: () => 'en',
    getVersion: () => '1.0.0',
    setAboutPanelOptions: vi.fn(),
    getAppPath: () => '/development-app',
    getPath: (name: string) => name === 'userData' ? '/desktop-user-data' : `/development-${name}`,
    setAppLogsPath: vi.fn(),
    getPreferredSystemLanguages: () => ['en-US'],
    on: (name: string, callback: (...args: unknown[]) => void) => { state.appListeners.set(name, callback) },
    quit: state.quit,
    exit: vi.fn(),
  },
  powerMonitor: { on: vi.fn(), off: vi.fn() },
  BrowserWindow: class {
    constructor(options: BrowserWindowConstructorOptions) { state.windowOptions = options }
    private ready: (() => void) | undefined
    webContents = { mainFrame: { url: 'dsh-app://app/' }, setWindowOpenHandler: vi.fn(),
      on: vi.fn(), once: vi.fn(), send: vi.fn(), openDevTools: state.openDevTools }
    static getAllWindows() { return [] }
    once(name: string, callback: () => void) { if (name === 'ready-to-show') this.ready = callback; return this }
    on() { return this }
    isDestroyed() { return false }
    isMinimized() { return false }
    restore = vi.fn()
    focus = state.focusWorkspace
    moveTop = state.moveTopWorkspace
    hide = vi.fn()
    show = state.showWorkspace
    showInactive = state.showInactiveWorkspace
    async loadURL(url: string) { state.contents = this.webContents; await state.loadWorkspace(url); this.ready?.() }
  },
  net: { fetch: vi.fn() },
  nativeTheme: state.nativeTheme,
  session: { defaultSession: {
    setPermissionCheckHandler: vi.fn(), setPermissionRequestHandler: vi.fn(), webRequest: { onBeforeSendHeaders: vi.fn() },
  } },
  protocol: { registerSchemesAsPrivileged: vi.fn(), handle: vi.fn() },
  ipcMain: {
    handle: (name: string, callback: (...args: unknown[]) => unknown) => { state.handlers.set(name, callback) },
    on: (name: string, callback: (...args: unknown[]) => void) => { state.listeners.set(name, callback) },
  },
  dialog: { showErrorBox: vi.fn(), showMessageBox: vi.fn() },
  Menu: { buildFromTemplate: state.menu, setApplicationMenu: vi.fn() },
  nativeImage: { createFromPath: (path: string) => ({ path }) },
}))
// The Windows tray relabels through Menu as well; keep the menu call counts below platform-neutral.
vi.mock('../src/tray.ts', () => ({ DesktopTray: class { relabel() {} dispose() {} } }))

vi.mock('../src/paths.ts', () => ({ resolveDesktopPaths: () => ({ profile: '/profile' }) }))
vi.mock('../src/settings.ts', () => ({ readDesktopSettings: () => ({ updates: { allowTestAuthPopupWindow: false } }) }))
vi.mock('../src/login-shell-environment.ts', async importOriginal => ({
  ...await importOriginal<typeof import('../src/login-shell-environment.ts')>(),
  readDesktopLoginShellEnvironment: async (base: NodeJS.ProcessEnv) => ({ environment: base, failures: [] }),
}))
vi.mock('../src/project-manager.ts', () => ({ DesktopProjectManager: class {
  applyRelease = vi.fn(async () => {})
  canRecoverProfile = vi.fn(() => true)
} }))
vi.mock('../src/host-process.ts', () => ({
  DesktopHostProcess: class {
    start = state.startHost
    stop = state.stopHost
    fetch() { return Promise.resolve(Response.json({ relayReady: state.relayReady, localePreference: state.preference })) }
  },
}))
vi.mock('../src/welcome-backend.ts', () => ({
  connectDesktopWelcome: async () => ({
    analyticsEnabled: async () => false,
    readLocalePreference: async () => state.preference,
    read: async () => {
      await state.beforeRead()
      return { relayReady: state.relayReady, localePreference: state.preference }
    },
    relay: {
      state: state.relayState,
      start: vi.fn(), cancel: vi.fn(async () => state.relayState()), signOut: state.relaySignOut,
      activate: state.relayActivate,
    },
  }),
}))
vi.mock('node:fs/promises', async importOriginal => ({
  ...await importOriginal<typeof import('node:fs/promises')>(),
  readFile: vi.fn(async () => '{}'),
}))
vi.mock('../src/update-dialog.ts', () => ({ DesktopUpdateDialog: class {
  constructor(_preload: string, locale: () => DesktopLocale) { state.dialogLocale = locale }
  dispose() {}
} }))
vi.mock('../src/update-coordinator.ts', () => ({ DesktopUpdateCoordinator: class {
  state = { phase: 'idle' }
  check = vi.fn(async () => this.state)
  dispose = vi.fn()
} }))
vi.mock('../src/welcome-window.ts', () => ({
  openWelcomeWindow: async (locale: DesktopLocale, operations: WelcomeOperations) => {
    state.welcomeLocale = locale
    state.operations = operations
    await state.beforeWelcome()
    const closed: Array<() => void> = []
    let destroyed = false
    state.closeWelcome.mockImplementation(() => {
      destroyed = true
      for (const listener of closed) listener()
    })
    return { once: (_event: 'closed', listener: () => void) => { closed.push(listener) },
      close: state.closeWelcome, isDestroyed: () => destroyed,
      show: vi.fn(), focus: vi.fn(), isVisible: () => true, webContents: { send: vi.fn() } }
  },
}))

afterEach(() => {
  vi.clearAllTimers()
  vi.useRealTimers()
  vi.unstubAllEnvs()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

const relay = (over: Partial<RelayWelcomeState> = {}): RelayWelcomeState => ({
  configured: true, signedIn: false, email: '', signIn: { phase: 'idle' }, licensed: false, licenseMessage: '', ...over,
})

function prepareStartup(updated = false) {
  vi.resetModules()
  vi.clearAllMocks()
  state.preference = 'zh'
  state.relayReady = false
  state.operations = undefined
  state.relayState.mockResolvedValue(relay())
  state.relayActivate.mockResolvedValue({ ok: true, message: 'ok' })
  if (updated) vi.stubGlobal('process', { ...process, platform: 'win32', argv: ['desktop', '--updated'] })
  vi.useFakeTimers()
  vi.stubEnv('DSH_CLIENT_VERSION', '1.2.3')
  vi.stubEnv('DSH_DESKTOP_DEV_PROJECT_DIR', '/development-profile')
  vi.stubEnv('DSH_DESKTOP_NODE_BINARY', '/runtime/node')
  vi.stubEnv('DSH_DESKTOP_PNPM_ENTRY', '/runtime/pnpm')
  vi.stubEnv('DSH_DESKTOP_DSH_DIR', '/runtime/dsh')
  vi.stubEnv('DSH_DESKTOP_PRIMARY_RUNTIME_DIR', '/runtime/primary-runtime')
  vi.stubEnv('DSH_DESKTOP_HOST_INSPECT_PORT', undefined)
  vi.stubEnv('DSH_DESKTOP_OPEN_DEVTOOLS', '0')
  vi.stubEnv('DSH_DESKTOP_MANDATORY_UPDATE_CONFIG', undefined)
  vi.stubEnv('DSH_DESKTOP_UPDATE_JOURNAL_DIR', undefined)
}

it('opens the workspace directly on cold start with a signed-in account and no card', async () => {
  prepareStartup()
  state.relayReady = true
  state.relayState.mockResolvedValue(relay({ signedIn: true }))
  await import('../src/main.ts')
  await vi.waitFor(() => { expect(state.showWorkspace).toHaveBeenCalledOnce() })
  expect(state.beforeWelcome).not.toHaveBeenCalled()
})

it('keeps the unlicensed choice across polls and checks sign-in again when continuing without a card', async () => {
  prepareStartup()
  await import('../src/main.ts')
  await vi.waitFor(() => { expect(state.operations).toBeDefined() })
  state.relayState.mockResolvedValue(relay({ signedIn: true }))
  await vi.advanceTimersByTimeAsync(4500)
  expect(state.closeWelcome).not.toHaveBeenCalled()
  expect(state.showInactiveWorkspace).not.toHaveBeenCalled()
  state.relayState.mockResolvedValueOnce(relay())
  await expect(state.operations!.continueToWorkspace()).rejects.toThrow('sign-in required')
  expect(state.closeWelcome).not.toHaveBeenCalled()
  expect(state.showWorkspace).not.toHaveBeenCalled()
  await state.operations!.continueToWorkspace()
  expect(state.relayActivate).not.toHaveBeenCalled()
  expect(state.showWorkspace).toHaveBeenCalledOnce()
  expect(state.closeWelcome).toHaveBeenCalledOnce()
})

it('discards a licensed poll from before an account switch and pauses polling until sign-out settles', async () => {
  prepareStartup()
  await import('../src/main.ts')
  await vi.waitFor(() => { expect(state.operations).toBeDefined() })
  const stale = Promise.withResolvers<RelayWelcomeState>()
  const signingOut = Promise.withResolvers<RelayWelcomeState>()
  state.relayState.mockClear().mockReturnValueOnce(stale.promise)
  state.relaySignOut.mockReturnValueOnce(signingOut.promise)
  await vi.advanceTimersByTimeAsync(1500)
  expect(state.relayState).toHaveBeenCalledOnce()
  const switched = state.operations!.signOut()
  stale.resolve(relay({ signedIn: true, licensed: true }))
  await vi.advanceTimersByTimeAsync(1500)
  expect(state.relayState).toHaveBeenCalledOnce()
  signingOut.resolve(relay())
  await switched
  await vi.advanceTimersByTimeAsync(1500)
  expect(state.relayState).toHaveBeenCalledTimes(2)
  expect(state.showInactiveWorkspace).not.toHaveBeenCalled()
  expect(state.closeWelcome).not.toHaveBeenCalled()
})

it('ignores a pending continue request after the welcome closes', async () => {
  prepareStartup(true)
  await import('../src/main.ts')
  await vi.waitFor(() => { expect(state.operations).toBeDefined() })
  const reading = Promise.withResolvers<RelayWelcomeState>()
  state.relayState.mockReturnValueOnce(reading.promise)
  const continuing = state.operations!.continueToWorkspace()
  state.closeWelcome()
  reading.resolve(relay({ signedIn: true }))
  await continuing
  expect(state.quit).toHaveBeenCalledOnce()
  expect(state.showWorkspace).not.toHaveBeenCalled()
  expect(state.showInactiveWorkspace).not.toHaveBeenCalled()
})

it.each([false, true])('enters on card activation and only returns to welcome after sign-out (Windows update=%s)', async (updated) => {
  prepareStartup(updated)
  const reading = Promise.withResolvers<undefined>()
  const loading = Promise.withResolvers<undefined>()
  state.beforeRead.mockReturnValueOnce(reading.promise)
  state.beforeWelcome.mockReturnValueOnce(loading.promise)
  const activate = () => {
    state.appListeners.get('second-instance')!()
    state.appListeners.get('open-url')!({ preventDefault: vi.fn() }, 'dsh://open')
  }
  await import('../src/main.ts')
  await vi.waitFor(() => { expect(state.beforeRead).toHaveBeenCalledOnce() })
  try {
    activate()
    expect(state.showWorkspace).not.toHaveBeenCalled()
    reading.resolve(undefined)
    await vi.waitFor(() => { expect(state.beforeWelcome).toHaveBeenCalledOnce() })
    activate()
    expect(state.showWorkspace).not.toHaveBeenCalled()
  } finally {
    reading.resolve(undefined)
    loading.resolve(undefined)
  }
  await vi.waitFor(() => { expect(state.operations).toBeDefined() })
  expect(state.startHost).toHaveBeenCalledOnce()
  expect(state.loadWorkspace).toHaveBeenCalledExactlyOnceWith('dsh-app://app/')
  expect(state.showWorkspace).not.toHaveBeenCalled()
  state.loadWorkspace.mockClear()
  expect(state.welcomeLocale).toMatchObject({ id: 'zh-CN' })
  expect(state.dialogLocale!().id).toBe('zh-CN')

  await expect(state.operations!.copySignInLink()).rejects.toThrow('login link is unavailable')
  state.relayState.mockResolvedValue(relay({ signIn: { phase: 'waiting-browser', authorizeUrl: 'https://example.test/login' } }))
  await state.operations!.copySignInLink()
  expect(state.copy).toHaveBeenCalledExactlyOnceWith('https://example.test/login')
  state.relayState.mockResolvedValue(relay({ signIn: { phase: 'failed', error: 'network' } }))
  await expect(state.operations!.copySignInLink()).rejects.toThrow('login link is unavailable')
  expect(state.copy).toHaveBeenCalledOnce()

  state.relayState.mockResolvedValue(relay({ signedIn: true }))
  await vi.advanceTimersByTimeAsync(1500)
  state.relayActivate.mockResolvedValueOnce({ ok: false, message: 'bad card' })
  expect(await state.operations!.activate('BAD')).toEqual({ ok: false, message: 'bad card' })
  expect(state.showWorkspace).not.toHaveBeenCalled()
  expect(state.closeWelcome).not.toHaveBeenCalled()

  expect(await state.operations!.activate('GOOD-CARD')).toEqual({ ok: true, message: 'ok' })
  expect(state.relayActivate).toHaveBeenLastCalledWith('GOOD-CARD')
  expect(state.loadWorkspace).not.toHaveBeenCalled()
  expect(state.showWorkspace).toHaveBeenCalledOnce()
  expect(state.moveTopWorkspace).not.toHaveBeenCalled()
  expect(state.focusWorkspace).not.toHaveBeenCalled()
  expect(state.windowOptions).toMatchObject({
    ...(process.platform === 'darwin' ? { titleBarStyle: 'hiddenInset', trafficLightPosition: { x: 16, y: 18 }, vibrancy: 'sidebar' } : {}),
    webPreferences: { contextIsolation: true, sandbox: true },
  })
  expect(state.closeWelcome).toHaveBeenCalledOnce()
  activate()
  expect(state.showWorkspace).toHaveBeenCalledTimes(3)
  expect(state.quit).not.toHaveBeenCalled()
  expect(state.stopHost).not.toHaveBeenCalled()
  const contents = state.contents as { mainFrame: { url: string }; send: ReturnType<typeof vi.fn> }
  expect(contents.send).toHaveBeenCalledWith(DESKTOP_IPC.enterWorkspace)
  const event = { sender: contents, senderFrame: contents.mainFrame }
  const bootstrap = state.handlers.get(DESKTOP_IPC.localeBootstrap)!
  expect(await bootstrap(event)).toEqual({ languages: ['en-US'], preference: 'zh' })
  state.preference = 'en'
  expect(await bootstrap(event)).toEqual({ languages: ['en-US'], preference: 'en' })
  const changed = state.listeners.get(DESKTOP_IPC.localeChanged)!
  const initialMenus = state.menu.mock.calls.length
  changed({ ...event, senderFrame: {} }, 'en')
  changed(event, 42)
  expect(state.menu).toHaveBeenCalledTimes(initialMenus)
  changed(event, 'en')
  expect(state.dialogLocale!().id).toBe('en')
  expect(state.menu).toHaveBeenCalledTimes(initialMenus + 1)
  expect(await bootstrap(event)).toEqual({ languages: ['en-US'], preference: 'en' })

  const welcomeCount = state.beforeWelcome.mock.calls.length
  state.relayState.mockResolvedValue(relay({ signedIn: true, licensed: true }))
  await vi.advanceTimersByTimeAsync(1500)
  expect(state.beforeWelcome).toHaveBeenCalledTimes(welcomeCount)
  state.relayState.mockResolvedValue(relay({ signedIn: true, licensed: false, licenseMessage: 'expired' }))
  await vi.advanceTimersByTimeAsync(1500)
  expect(state.beforeWelcome).toHaveBeenCalledTimes(welcomeCount)
  state.relayState.mockResolvedValue(relay({ signedIn: false }))
  await vi.advanceTimersByTimeAsync(1500)
  await vi.waitFor(() => { expect(state.beforeWelcome).toHaveBeenCalledTimes(welcomeCount + 1) })

  state.showWorkspace.mockClear()
  state.focusWorkspace.mockClear()
  vi.stubEnv('DSH_DESKTOP_OPEN_DEVTOOLS', '1')
  state.relayState.mockResolvedValue(relay({ signedIn: true, licensed: true }))
  await vi.advanceTimersByTimeAsync(1500)
  await vi.waitFor(() => { expect(state.showInactiveWorkspace).toHaveBeenCalledOnce() })
  expect(state.showWorkspace).not.toHaveBeenCalled()
  expect(state.focusWorkspace).not.toHaveBeenCalled()
  expect(state.moveTopWorkspace).not.toHaveBeenCalled()
  expect(state.openDevTools).not.toHaveBeenCalled()
  state.appListeners.get('open-url')!({ preventDefault: vi.fn() }, 'dsh://open')
  expect(state.showWorkspace).toHaveBeenCalledOnce()
  expect(state.focusWorkspace).toHaveBeenCalledOnce()
})
