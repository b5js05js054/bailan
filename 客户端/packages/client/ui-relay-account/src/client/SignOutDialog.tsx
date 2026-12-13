/** Local confirmation for signing out of the relay on this device. */
import { useState } from 'react'
import { Button, Modal } from '@deepseek-ai/dsh-client-ui-primitives'
import type { RelayAccountSectionProps } from './RelayAccountSection.tsx'
import css from './RelayAccountSection.module.css'

/** @param props - localized labels, confirmed sign-out action, and dismissal for this request. @returns the account dialog. */
export function SignOutDialog({ t, logout, dismiss }: Pick<RelayAccountSectionProps, 't' | 'logout'> & { dismiss: () => void }) {
  const [phase, setPhase] = useState<'confirm' | 'pending' | 'failed'>('confirm')
  const pending = phase === 'pending'
  const close = () => { if (!pending) dismiss() }
  const confirm = async () => {
    if (pending) return
    setPhase('pending')
    try {
      await logout()
    } catch {
      setPhase('failed')
      return
    }
    dismiss()
  }
  return (
    <Modal open onClose={close} closeLabel={t('close')} title={t('signOutTitle')} description={t('signOutDescription')}
      footer={<>
        <Button variant="outline" data-modal-autofocus disabled={pending} onClick={close}>{t('browserCancel')}</Button>
        <Button variant="primary" disabled={pending} onClick={() => { void confirm() }}>{t(pending ? 'working' : 'signOut')}</Button>
      </>}>
      {phase === 'failed' ? <p className={css.error} role="alert">{t('signOutFailed')}</p> : undefined}
    </Modal>
  )
}
