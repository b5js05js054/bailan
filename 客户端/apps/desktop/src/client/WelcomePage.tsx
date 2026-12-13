/** Desktop welcome presentation; relay account operations stay in the preload. */
import { useEffect, useRef, useState } from 'react'
import type { FormEvent } from 'react'
import { StateDot } from '@deepseek-ai/dsh-client-ui-primitives/src/StateDot.tsx'
import type { RelayWelcomeState, WelcomeApi } from '../welcome-api.ts'

const IDLE: RelayWelcomeState = { configured: true, signedIn: false, email: '', signIn: { phase: 'idle' }, licensed: false, licenseMessage: '' }

/**
 * Render browser sign-in, then offer activation only to accounts without a valid card.
 * The page follows the relay snapshot pushed by the shell, so a callback landing in the browser advances it.
 * @param props.api - isolated preload API; no tokens reach the renderer.
 * @returns welcome pages with fixed bottom actions.
 */
export function Welcome({ api }: { api: WelcomeApi }) {
  const { messages: m } = api
  const [relay, setRelay] = useState<RelayWelcomeState>(IDLE)
  const [pending, setPending] = useState<'start' | 'cancel' | null>(null)
  const revision = useRef(0)
  const retry = useRef<HTMLButtonElement>(null)

  useEffect(() => {
    document.documentElement.lang = api.id
    document.title = m.welcomeTitle
    // A browser callback can arrive before the initial read or a command resolves.
    const initial = ++revision.current
    const stop = api.onRelayState((state) => {
      revision.current++
      setRelay(state)
      setPending(null)
    })
    void api.readRelay().then((state) => {
      if (initial === revision.current) setRelay(state)
    }).catch(() => undefined)
    return () => { revision.current++; stop() }
  }, [api, m.welcomeTitle])

  const starting = pending === 'start'
  const phase = relay.signIn.phase
  const page = relay.signedIn
    ? relay.licensed ? 'entering' : 'choice'
    : starting || phase !== 'idle' ? 'auth' : 'entry'

  async function signIn(action: 'start' | 'cancel') {
    if (pending !== null) return
    const request = ++revision.current
    setPending(action)
    if (action === 'start') void api.analytics?.('auth_page_click', { button_name: 'sign_in' })
    try {
      const state = await (action === 'start' ? api.startSignIn() : api.cancelSignIn())
      if (request === revision.current) setRelay(state)
    } catch {
      // Failed cancellation keeps the current attempt available for another try.
      if (action === 'start' && request === revision.current) setRelay({ ...IDLE, signIn: { phase: 'failed', error: 'failed' } })
    } finally {
      if (request === revision.current) setPending(null)
    }
  }

  const failed = page === 'auth' && !starting && phase === 'failed'
  useEffect(() => { if (failed) retry.current?.focus() }, [failed])
  const expired = failed && relay.signIn.error === 'expired'
  const waiting = page === 'auth' && !starting && phase === 'waiting-browser'
  const failure = relay.signIn.error === 'not-configured' ? m.welcomeNotConfigured
    : relay.signIn.error === 'rejected' ? m.welcomeAuthRejected
      : expired ? m.welcomeAuthExpired : m.welcomeAuthFailed
  const title = page === 'entering' ? m.welcomeEntering : starting ? m.welcomeAuthStarting
    : waiting ? m.welcomeAuthWaiting : failed ? failure : m.welcomeAuthExchanging
  const heading = page === 'entry' ? 'welcome-heading' : page === 'choice' ? 'key-title' : 'auth-status'

  return <>
    <div className="titlebar" aria-hidden="true" />
    <main className="welcome" aria-labelledby={heading}>
      <img className="brand" src="assets/welcome-brand.svg" alt="" width="600" height="280" />
      <div id="tagline" className="tagline" hidden={page !== 'entry'}>
        <h1 id="welcome-heading"><span>{m.welcomeTaglineBefore}</span><em>{m.welcomeTaglineBrand}</em><span>{m.welcomeTaglineAfter}</span></h1>
        <p id="welcome-description">{m.welcomeDescription}</p>
      </div>
      {page === 'choice' && <OptionalActivation key={relay.email} api={api} email={relay.email} onSignOut={setRelay} />}
      <section id="auth-page" className={`key-heading ${waiting ? 'auth-waiting' : expired ? 'auth-expired' : ''}`}
        hidden={page !== 'auth' && page !== 'entering'} aria-live="polite">
        <h1 id="auth-status">{title}</h1>
        <p id="auth-description" hidden={!waiting && !expired}>{expired ? m.welcomeAuthExpiredDescription : m.welcomeAuthWaitingDescription}</p>
        {waiting && <SignInLink key={relay.signIn.authorizeUrl} api={api} />}
      </section>
      <div id="auth-actions" className="actions" hidden={page !== 'auth'}>
        <button id="auth-loading" className="primary" type="button" hidden={failed} disabled aria-label={m.welcomeAuthExchanging}>
          <StateDot state="ongoing" size={16} className="welcome-loading" />
        </button>
        <button ref={retry} id="auth-retry" className="primary" type="button" hidden={!failed} disabled={pending !== null} onClick={() => { void signIn('start') }}>{m.welcomeAuthRetry}</button>
        <button id="auth-cancel" className="secondary" type="button" hidden={expired} disabled={pending !== null || phase === 'exchanging'}
          onClick={() => { void signIn('cancel') }}>{m.welcomeAuthCancel}</button>
      </div>
      <div id="entry-actions" className="actions" hidden={page !== 'entry'}>
        <button id="sign-in" className="primary" type="button" onClick={() => { void signIn('start') }}>{m.welcomeSignIn}</button>
        <p className="browser-hint">{m.welcomeBrowserHint}</p>
      </div>
    </main>
  </>
}

function SignInLink({ api }: { api: WelcomeApi }) {
  const { messages: m } = api
  const [copyState, setCopyState] = useState<'idle' | 'busy' | 'copied' | 'failed'>('idle')
  const disabled = copyState === 'busy' || copyState === 'copied'
  useEffect(() => {
    if (copyState !== 'copied' && copyState !== 'failed') return
    const timer = setTimeout(() => { setCopyState('idle') }, 2000)
    return () => { clearTimeout(timer) }
  }, [copyState])

  async function copyLink() {
    if (disabled) return
    setCopyState('busy')
    try {
      await api.copySignInLink()
      setCopyState('copied')
    } catch {
      setCopyState('failed')
    }
  }

  return <button id="auth-copy" className="copy-link" type="button" disabled={disabled} onClick={() => { void copyLink() }}>
    {copyState === 'copied' ? m.welcomeAuthCopied : copyState === 'failed' ? m.welcomeAuthCopyFailed : m.welcomeAuthCopyLink}
  </button>
}

function OptionalActivation({ api, email, onSignOut }: {
  api: WelcomeApi
  email: string
  onSignOut: (state: RelayWelcomeState) => void
}) {
  const { messages: m } = api
  const [activating, setActivating] = useState(false)
  const [card, setCard] = useState('')
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const [continueFailed, setContinueFailed] = useState(false)
  const input = useRef<HTMLInputElement>(null)
  const continueButton = useRef<HTMLButtonElement>(null)
  useEffect(() => {
    if (busy) return
    if (activating && !continueFailed) input.current?.focus()
    else continueButton.current?.focus()
  }, [activating, busy, continueFailed])

  async function proceed() {
    if (busy) return
    setBusy(true)
    setContinueFailed(false)
    try {
      await api.continueToWorkspace()
    } catch {
      setContinueFailed(true)
    } finally {
      setBusy(false)
    }
  }
  async function activate(event: FormEvent) {
    event.preventDefault()
    const value = card.trim()
    if (busy || value === '') return
    setBusy(true)
    setError('')
    setContinueFailed(false)
    try {
      const outcome = await api.activate(value)
      if (outcome.ok) setCard('')
      else setError(outcome.message || m.welcomeActivateFailed)
    } catch {
      setError(m.welcomeActivateFailed)
    } finally {
      setBusy(false)
    }
  }
  async function signOut() {
    if (busy) return
    setBusy(true)
    setError('')
    setContinueFailed(false)
    try {
      const state = await api.signOut()
      onSignOut(state)
    } catch { /* The account stays signed in; the button remains available. */ } finally {
      setBusy(false)
    }
  }

  return <>
    {activating ? (
      <form id="key-form" className="key-form" noValidate onSubmit={(event) => { void activate(event) }} aria-busy={busy}>
        <header className="key-heading">
          <h1 id="key-title">{m.welcomeActivateTitle}</h1>
          <p id="key-description">{m.welcomeActivateDescription.replace('{email}', email)}</p>
        </header>
        <div className="key-field">
          <label className="visually-hidden" htmlFor="key-input">{m.welcomeActivatePlaceholder}</label>
          <input ref={input} id="key-input" type="text" autoComplete="off" autoCapitalize="off" spellCheck={false} required
            aria-describedby="key-description key-error" aria-invalid={error !== ''} placeholder={m.welcomeActivatePlaceholder}
            value={card} disabled={busy} onChange={(event) => { setCard(event.target.value); setError('') }} />
          <p id="key-error" className="key-error" role="alert" hidden={error === ''}>{error}</p>
        </div>
      </form>
    ) : (
      <section className="key-form" aria-live="polite">
        <header className="key-heading">
          <h1 id="key-title">{m.welcomeSignedIn.replace('{email}', email)}</h1>
          <p id="choice-description">{m.welcomeChoice}</p>
        </header>
      </section>
    )}
    <div id="key-actions" className="actions">
      {continueFailed && <p id="continue-error" className="key-error" role="alert">{m.welcomeContinueFailed}</p>}
      {activating && (
        <button id="save-key" className="primary" type="submit" form="key-form" disabled={busy || card.trim() === ''}>{m.welcomeActivate}</button>
      )}
      <button ref={continueButton} id="continue-workspace" className={activating ? 'secondary' : 'primary'} type="button" disabled={busy}
        onClick={() => { void proceed() }}>{m.welcomeContinue}</button>
      {!activating && (
        <button id="choose-activation" className="secondary" type="button" disabled={busy}
          onClick={() => { setActivating(true); setContinueFailed(false) }}>{m.welcomeChooseActivation}</button>
      )}
      <button id="back-to-login" className="back" type="button" disabled={busy} onClick={() => { void signOut() }}>{m.welcomeSignOut}</button>
    </div>
  </>
}
