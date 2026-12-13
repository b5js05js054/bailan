import { useEffect, useState } from 'react'
import { IconCheckOutlineRegular, IconRefreshOutlineRegular } from './icons/index.tsx'
import { StateDot } from './StateDot.tsx'
import css from './ConnectionIndicator.module.css'

/** Visual state rendered by {@link ConnectionIndicator}. */
export type ConnectionIndicatorState =
  | 'disconnected'
  | 'connecting'
  | 'recovered'

/** Exit-transition length; keep equal to the `.leaving` transition duration in the stylesheet. */
const EXIT_MS = 150

/**
 * Render an inline connection-recovery control. The outage and retry-attempt
 * states are one button whose static label already names the retry action;
 * clicking it requests an immediate reconnect. A dismissed indicator becomes
 * inert immediately and keeps its last appearance for the exit transition.
 * @param props.state - visible outage, retry-attempt, or recovered state.
 * @param props.disconnectedLabel - localized outage text naming the retry action.
 * @param props.connectingLabel - localized retry text followed by the attempt dots.
 * @param props.recoveredLabel - localized recovery confirmation.
 * @param props.reconnectActionLabel - accessible label for the outage action.
 * @param props.restartActionLabel - accessible label for replacing an active attempt.
 * @param props.onReconnect - request an immediate reconnect attempt.
 * @returns the indicator, or null when no connection feedback is active.
 */
export function ConnectionIndicator({
  state,
  disconnectedLabel,
  connectingLabel,
  recoveredLabel,
  reconnectActionLabel,
  restartActionLabel,
  onReconnect,
}: {
  state: ConnectionIndicatorState | undefined
  disconnectedLabel: string
  connectingLabel: string
  recoveredLabel: string
  reconnectActionLabel: string
  restartActionLabel: string
  onReconnect: () => void
}) {
  const [lastVisible, setLastVisible] = useState(state)
  if (state !== undefined && state !== lastVisible) setLastVisible(state)
  const rendered = state ?? lastVisible
  const leaving = state === undefined && rendered !== undefined
  useEffect(() => {
    if (!leaving) return
    const timeout = window.setTimeout(() => { setLastVisible(undefined) }, EXIT_MS)
    return () => { window.clearTimeout(timeout) }
  }, [leaving])

  if (rendered === undefined) return null
  const leavingClass = leaving ? ` ${css.leaving}` : ''
  if (rendered === 'recovered') {
    return (
      <div
        className={`${css.indicator} ${css.success}${leavingClass}`}
        role="status"
        aria-hidden={leaving || undefined}
        aria-label={recoveredLabel}
      >
        <span className={css.icon} aria-hidden="true"><IconCheckOutlineRegular size={14} /></span>
        <span className={css.label}>{recoveredLabel}</span>
      </div>
    )
  }

  const connecting = rendered === 'connecting'
  return (
    <button
      type="button"
      className={`${css.indicator} ${css.warning}${leavingClass}`}
      data-phase={rendered}
      disabled={leaving}
      aria-hidden={leaving || undefined}
      aria-label={connecting ? restartActionLabel : reconnectActionLabel}
      onClick={onReconnect}
    >
      <span className={css.icon} aria-hidden="true">
        {connecting
          ? <StateDot state="ongoing" />
          : <IconRefreshOutlineRegular size={14} />}
      </span>
      <span className={css.label}>
        {connecting
          ? (
            <>
              {connectingLabel}
              <span className={css.dots} aria-hidden="true">
                <span>.</span>
                <span className={css.secondDot}>.</span>
                <span className={css.thirdDot}>.</span>
              </span>
            </>
          )
          : disconnectedLabel}
      </span>
    </button>
  )
}
