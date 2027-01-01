// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { useEffect, useRef, useState } from 'react';
import { ApiError, errorText, request } from '../lib/client';
import { useSecondsLeft, waitTime } from '../lib/code-step';
import type { WaitingCode } from '../lib/waiting-code';
import { keepSessionKey, newSessionKey } from '../lib/session-key';
import { State } from './Common';
import { Icon, type IconName } from './Icons';
import { BotChallenge } from './BotChallenge';
import { filterDoctorApplicableDocuments } from '../lib/legalConsent';
import { EARLIEST_DATE_OF_BIRTH, KENYA_COUNTIES, PASSWORD_RULE, REGISTRATION_FIELDS, STRONG_PASSWORD, dateOfBirthProblem, documentLabel, latestDateOfBirth, legalWebPagesFor, readableList, registrationBody, registrationFailure, registrationProblem } from '../lib/doctorRegistration';

/** Doctor sign-up fields, all required, in the Care app's order
 *  (src/lib/doctorRegistration.ts). */
const MAX_LENGTH: Record<string, number> = { full_name: 120, password: 128, confirm_password: 128, license_number: 150, current_hospital: 200, primary_specialty: 80, qualifications: 1500, residential_address: 500, email: 255, phone_number: 20 };

// Fetched from the backend's public registry (GET /legal/documents); the
// document_type/version pairs echoed back on submit are exactly what it returned.
type LegalDocument = { document_type: string; version: string; title: string; body: string; required: boolean };

function Art() {
  const points: [IconName, string][] = [['video', 'Secure video and chat consultations'], ['shield', 'KMPDC-verified professionals only'], ['heart', 'Care for patients across Kenya']];
  return <aside className="am-auth-art" aria-hidden="true">
    <div className="am-row" style={{ gap: 12, position: 'relative', zIndex: 1 }}><span className="am-brand-mark"><img src="/brand/afya_logo.png" alt=""/></span><span><strong style={{ fontSize: 20, display: 'block' }}>AfyaMkononi</strong><span style={{ opacity: .8 }}>Doctor Portal</span></span></div>
    <div><h1>Care for your patients, wherever they are.</h1><p>Your consultations, schedule and patient conversations in one calm, secure workspace.</p></div>
    <div className="am-auth-points">{points.map(([icon, text]) => <div key={text} className="am-auth-point"><span><Icon name={icon} size={19}/></span>{text}</div>)}</div>
  </aside>;
}

/** Starts empty. The browser shows its message at the field, as for the other
 *  fields, but in our words; a half-typed date has no value yet (badInput). */
function BirthDateInput({ name }: { name: string }) {
  return <input className="am-input" id={name} name={name} type="date" autoComplete="bday" required aria-required="true" min={EARLIEST_DATE_OF_BIRTH} max={latestDateOfBirth()}
    onInvalid={({ currentTarget: input }) => input.setCustomValidity(dateOfBirthProblem(input.validity.badInput ? 'half-typed' : input.value) ?? '')}
    onInput={event => event.currentTarget.setCustomValidity('')}/>;
}

/** Why it did not work. After too many tries the wait is counted down; a
 * screen reader says the rest once, not every second. `locked`: too many wrong
 * passwords, which a new password ends. */
function Problem({ error, until, locked = false }: { error: string; until: number; locked?: boolean }) {
  const left = useSecondsLeft(until);
  if (error && left > 0) return <p className="am-error-text" role="timer">{locked
    ? <>We paused sign-in for a short while to keep your account safe. You can try again in {waitTime(left)}. Can’t remember your password? Choose “Forgot password?” to set a new one now.</>
    : <>Let’s take a short break to keep your account safe. You can try again in {waitTime(left)}.</>}</p>;
  return <State compact error={error && until ? 'Thank you for waiting. You can try again now.' : error}/>;
}

/** The page was refreshed on the code step, and the code still works. */
function StillWorks({ until }: { until: number }) {
  return useSecondsLeft(until) > 0 ? <p className="am-ok-text" role="status" style={{ marginTop: 14 }}>We already sent you a code. It still works.</p> : null;
}

const waitOf = (error: unknown) => error instanceof ApiError ? error.waitUntil : 0;
type Waiting = WaitingCode & { ends: number };
/** "Use a different account": a refresh then starts at the sign-in page. */
const forgetWaiting = () => { void request('/api/auth/waiting', { method: 'POST', body: '{"forget":true}' }).catch(() => undefined); };

export function Auth({ onSignedIn, onBoundary, sessionError, onRetry }: { onSignedIn: () => void; onBoundary: () => void; sessionError?: string; onRetry?: () => void }) {
  const [mode, setMode] = useState<'signin' | 'register' | 'mfa' | 'pending' | 'forgot'>('signin');
  const [busy, setBusy] = useState(false); const [error, setError] = useState(''); const [waiting, setWaiting] = useState(0); const [locked, setLocked] = useState(false);
  const [developmentCode, setDevelopmentCode] = useState<string | null>(null);
  const [challengeToken, setChallengeToken] = useState<string | null>(null); const [challengeReset, setChallengeReset] = useState(0);
  // The page was refreshed or opened again on a code or a new password. The
  // sign-in itself is in its sealed cookie, and this browser's key is the same.
  const [waitingCode, setWaitingCode] = useState<Waiting | null>(null);
  useEffect(() => {
    void request<Waiting | null>('/api/auth/waiting', { method: 'POST', body: '{}' }).then(waiting => {
      if (waiting) { setWaitingCode(waiting); setMode(waiting.kind === 'sign-in' ? 'mfa' : 'forgot'); }
    }).catch(() => undefined);
  }, []);
  const [legalDocs, setLegalDocs] = useState<LegalDocument[] | null>(null); const [legalDocsError, setLegalDocsError] = useState('');
  const [agreed, setAgreed] = useState(false); const [openDocType, setOpenDocType] = useState<string | null>(null);
  const dialogRef = useRef<HTMLDialogElement>(null);
  useEffect(() => { if (openDocType) dialogRef.current?.showModal(); else dialogRef.current?.close(); }, [openDocType]);
  const [legalDocsLoading, setLegalDocsLoading] = useState(false); const [legalDocsRetry, setLegalDocsRetry] = useState(0);
  useEffect(() => {
    if (mode !== 'register' || legalDocs !== null) return;
    let cancelled = false; setLegalDocsLoading(true); setLegalDocsError('');
    // `request<T>` already unwraps {success,data}. The registry is role-agnostic, so
    // Patient-only documents are filtered out with the Doctor allow-list.
    request<LegalDocument[]>('/api/auth/legal-documents')
      .then(documents => { if (!cancelled) setLegalDocs(filterDoctorApplicableDocuments(documents)); })
      .catch(() => { if (!cancelled) setLegalDocsError('Unable to load the required legal documents.'); })
      .finally(() => { if (!cancelled) setLegalDocsLoading(false); });
    return () => { cancelled = true; };
  }, [mode, legalDocs, legalDocsRetry]);
  async function submit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (busy || ((mode === 'signin' || mode === 'register') && challengeToken === null)) return;
    const values = Object.fromEntries(new FormData(event.currentTarget)) as Record<string, string>;
    if (mode === 'register') {
      if (requiredDocs.length === 0) { setError('The required legal documents have not loaded yet. Please wait and try again.'); return; }
      const problem = registrationProblem(values, agreed);
      if (problem) { setError(problem); return; }
    }
    setBusy(true); setError(''); setWaiting(0);
    if (mode === 'signin' || mode === 'register') values.turnstile_token = challengeToken ?? '';
    try {
      if (mode === 'register') {
        await request('/api/auth/register', { method: 'POST', body: JSON.stringify(registrationBody(values, requiredDocs)) });
        setMode('pending');
      } else if (mode === 'mfa') {
        await request('/api/auth/verify', { method: 'POST', body: JSON.stringify(values) });
        setDevelopmentCode(null); onBoundary(); onSignedIn();
      } else {
        onBoundary();
        // This session will only work with this browser's new key.
        await keepSessionKey(await newSessionKey());
        const data = await request<{ development_otp: string | null }>('/api/auth/login', { method: 'POST', body: JSON.stringify(values) });
        setWaitingCode(null);
        setDevelopmentCode(data.development_otp); setMode('mfa');
      }
    } catch (e) {
      const said = mode === 'register' && e instanceof ApiError ? registrationFailure(e.status, e.code, navigator.onLine) : null;
      setError(said ?? errorText(e));
      if (mode === 'mfa') setWaitingCode(null); else { setWaiting(waitOf(e)); setLocked(mode === 'signin' && e instanceof ApiError && e.code === 'ACCOUNT_LOCKED'); }
    }
    finally { setBusy(false); setChallengeToken(null); setChallengeReset(value => value + 1); }
  }
  function change(next: 'signin' | 'register') { if (!busy) { if (mode === 'mfa' || mode === 'forgot') forgetWaiting(); setWaitingCode(null); setChallengeToken(null); setMode(next); setError(''); setWaiting(0); setDevelopmentCode(null); setAgreed(false); } }

  // Like the Care app: only the required Doctor documents, accepted with one tick.
  const requiredDocs = (legalDocs ?? []).filter(doc => doc.required);
  const openDoc = requiredDocs.find(doc => doc.document_type === openDocType);
  return <main className="am-auth">
    <Art/>
    <div className="am-auth-panel">
      <div className={`am-auth-card${mode === 'register' ? ' wide' : ''}`}>
        {mode === 'forgot' ? <ForgotPassword waiting={waitingCode} onDone={() => change('signin')}/> : mode === 'pending' ? <div className="am-success">
          <span className="am-success-mark"><Icon name="check" size={38} stroke={2.6}/></span>
          <h2>Application submitted</h2>
          <p className="am-muted">Thank you. AfyaMkononi will review your KMPDC registration, usually within one to two business days. Sign in any time to check your status.</p>
          <button className="am-btn primary lg block" onClick={() => change('signin')}>Back to sign in</button>
        </div> : mode === 'mfa' ? <>
          <span className="am-stat-icon" style={{ marginBottom: 16 }}><Icon name="shield" size={22}/></span>
          <h2>Verify it&apos;s you</h2><p>Enter the 6-digit code sent to your registered contact.</p>
          <StillWorks key={waitingCode?.ends ?? 0} until={waitingCode?.ends ?? 0}/>
          {developmentCode && <div className="am-callout amber" role="status" style={{ marginTop: 16 }}><Icon name="info"/><span>Development code: <strong>{developmentCode}</strong></span></div>}
          <form className="am-form" style={{ marginTop: 22 }} onSubmit={submit}>
            <label className="am-field" htmlFor="otp"><span>Verification code</span><input className="am-input" id="otp" name="otp_code" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]{6}" maxLength={6} required autoFocus style={{ fontSize: 22, letterSpacing: '0.4em', textAlign: 'center' }}/></label>
            <button className="am-btn primary lg block" disabled={busy}>{busy ? 'Verifying…' : 'Verify & sign in'}</button>
            <button type="button" className="am-btn ghost block" disabled={busy} onClick={() => change('signin')}>Use a different account</button>
          </form>
        </> : <>
          <div className="am-row" style={{ gap: 10, marginBottom: 18 }}><img src="/brand/afya_logo.png" alt="" width={36} height={36}/><strong className="am-strong" style={{ fontSize: 17 }}>AfyaMkononi Doctor Portal</strong></div>
          <h2>{mode === 'signin' ? 'Welcome back, Doctor' : 'Join AfyaMkononi'}</h2>
          <p>{mode === 'signin' ? 'Sign in to see your consultations for today.' : 'Apply as a licensed practitioner. Every application is reviewed against the KMPDC register.'}</p>
          <div className="am-tabs" style={{ marginTop: 20, width: '100%' }} role="tablist">
            <button className="am-tab am-grow" role="tab" aria-selected={mode === 'signin'} disabled={busy} onClick={() => change('signin')}>Sign in</button>
            <button className="am-tab am-grow" role="tab" aria-selected={mode === 'register'} disabled={busy} onClick={() => change('register')}>Apply to join</button>
          </div>
          {mode === 'signin' ? <form className="am-form" style={{ marginTop: 22 }} onSubmit={submit}>
            <label className="am-field" htmlFor="email"><span>Email address</span><input className="am-input" id="email" name="email" type="email" autoComplete="username" placeholder="you@hospital.co.ke" required/></label>
            <label className="am-field" htmlFor="password"><span className="am-row between"><span>Password</span><button type="button" className="am-link" style={{ fontSize: 13 }} disabled={busy} onClick={() => { setError(''); setMode('forgot'); }}>Forgot password?</button></span><input className="am-input" id="password" name="password" type="password" autoComplete="current-password" required/></label>
            <BotChallenge action="doctor_login" reset={challengeReset} onToken={setChallengeToken}/>
            <button className="am-btn primary lg block" type="submit" disabled={busy || challengeToken === null}>{busy ? 'Signing in…' : 'Sign in securely'}<Icon name="arrowRight" size={17}/></button>
          </form> : <form className="am-form" style={{ marginTop: 22 }} onSubmit={submit}>
            <p className="am-faint" style={{ margin: '0 0 6px' }}>All fields are required (<span className="am-required" aria-hidden>*</span>).</p>
            <div className="am-form-grid">{REGISTRATION_FIELDS.map(({ name, label, type, hint }) => <label key={name} className="am-field" htmlFor={name}><span>{label} <span className="am-required" aria-hidden>*</span></span>
              {type === 'county'
                ? <select className="am-input" id={name} name={name} required aria-required="true" defaultValue=""><option value="" disabled>Select your county</option>{KENYA_COUNTIES.map(county => <option key={county} value={county}>{county}</option>)}</select>
                : type === 'date' ? <BirthDateInput name={name}/>
                : <input className="am-input" id={name} name={name} type={type} placeholder={hint} required aria-required="true" min={type === 'number' ? 0 : undefined} max={type === 'number' ? 100 : undefined} step={type === 'number' ? 1 : undefined} minLength={name === 'license_number' ? 3 : type === 'password' ? 8 : undefined} pattern={name === 'password' ? STRONG_PASSWORD : undefined} title={name === 'password' ? PASSWORD_RULE : undefined} maxLength={MAX_LENGTH[name]} autoComplete={type === 'password' ? 'new-password' : undefined}/>}
            </label>)}</div>
            <div className="am-stack" style={{ gap: 8 }}>
              <span className="am-label">Agreements</span>
              {legalDocsError && <p role="alert" className="am-error-text">{legalDocsError} <button type="button" className="am-link" onClick={() => setLegalDocsRetry(value => value + 1)}>Retry</button></p>}
              {!legalDocsError && legalDocsLoading && <p className="am-faint" role="status">Loading required documents…</p>}
              {requiredDocs.map(doc => <div key={doc.document_type} className="am-legal-row">
                <span>{documentLabel(doc)}</span>
                <button type="button" className="am-link" onClick={() => setOpenDocType(doc.document_type)}>Read</button>
              </div>)}
              <label className="am-check" htmlFor="legal-agree"><input type="checkbox" id="legal-agree" checked={agreed} disabled={requiredDocs.length === 0} onChange={event => setAgreed(event.target.checked)}/><span>I have read and agree to the {requiredDocs.length ? readableList(requiredDocs.map(documentLabel)) : 'Doctor legal terms and notices'}.</span></label>
            </div>
            <dialog ref={dialogRef} className="am-legal-dialog" onClose={() => setOpenDocType(null)}>
              {openDoc && <><div className="am-dialog-head"><h2>{documentLabel(openDoc)}</h2><button type="button" className="am-close" aria-label="Close" onClick={() => setOpenDocType(null)}><Icon name="close"/></button></div>
                <div className="am-dialog-body" style={{ maxHeight: '60vh', overflowY: 'auto' }}>
                  <div className="am-pre">{openDoc.body}</div>
                  {legalWebPagesFor(openDoc.document_type).length > 0 && <p className="am-faint" style={{ marginTop: 16 }}>Full version: {legalWebPagesFor(openDoc.document_type).map((webPage, index) => <span key={webPage.url}>{index > 0 ? ' · ' : ''}<a className="am-link" href={webPage.url} target="_blank" rel="noopener noreferrer">{webPage.url.replace('https://', '')}</a></span>)}</p>}
                </div></>}
            </dialog>
            <BotChallenge action="doctor_register" reset={challengeReset} onToken={setChallengeToken}/>
            <button className="am-btn primary lg block" type="submit" disabled={busy || challengeToken === null}>{busy ? 'Submitting…' : 'Submit application'}<Icon name="arrowRight" size={17}/></button>
          </form>}
        </>}
        <div style={{ marginTop: 14 }}><Problem key={waiting} error={error} until={waiting} locked={locked}/></div>
        {sessionError && mode === 'signin' && <div className="am-callout amber" style={{ marginTop: 12 }}><Icon name="info"/><span className="am-grow">{sessionError}</span>{onRetry && <button className="am-btn ghost sm" onClick={onRetry}>Restore session</button>}</div>}
        <p className="am-faint" style={{ marginTop: 24, textAlign: 'center' }}>Protected access for licensed practitioners in Kenya.</p>
      </div>
    </div>
  </main>;
}

/** Forgot password: email a code, verify it, set a new password. The reset
 * authorization never reaches the browser (HttpOnly cookie in the BFF). */
function ForgotPassword({ waiting: kept, onDone }: { waiting: Waiting | null; onDone: () => void }) {
  const [step, setStep] = useState<'email' | 'code' | 'password' | 'done'>(kept ? kept.kind === 'new-password' ? 'password' : 'code' : 'email');
  const [email, setEmail] = useState(kept?.email ?? ''); const [busy, setBusy] = useState(false); const [error, setError] = useState('');
  const [waiting, setWaiting] = useState(0); const [reopened, setReopened] = useState(kept?.ends ?? 0);
  const [developmentCode, setDevelopmentCode] = useState<string | null>(null);
  const [challengeToken, setChallengeToken] = useState<string | null>(null); const [challengeReset, setChallengeReset] = useState(0);
  const [password, setPassword] = useState(''); const [confirm, setConfirm] = useState('');
  async function run(task: () => Promise<void>) { setBusy(true); setError(''); setWaiting(0); try { await task(); } catch (e) { setError(errorText(e)); if (step === 'email') setWaiting(waitOf(e)); else setReopened(0); if (step === 'password' && e instanceof ApiError && e.status === 401) setStep('email'); } finally { setBusy(false); } }
  const requestCode = (event?: React.FormEvent) => { event?.preventDefault(); void run(async () => {
    const data = await request<{ development_otp: string | null }>('/api/auth/reset-request', { method: 'POST', body: JSON.stringify({ email, turnstile_token: challengeToken ?? '' }) });
    setReopened(0);
    setDevelopmentCode(data.development_otp); setStep('code');
  }).finally(() => { setChallengeToken(null); setChallengeReset(v => v + 1); }); };
  const steps: [string, string][] = [['email', 'Email'], ['code', 'Code'], ['password', 'New password']];
  const index = steps.findIndex(([key]) => key === step);
  if (step === 'done') return <div className="am-success">
    <span className="am-success-mark"><Icon name="check" size={38} stroke={2.6}/></span>
    <h2>Password updated</h2>
    <p className="am-muted">Your password has been changed. Sign in with your new password.</p>
    <button className="am-btn primary lg block" onClick={onDone}>Back to sign in</button>
  </div>;
  return <>
    <button type="button" className="am-crumb" onClick={onDone} disabled={busy}><Icon name="arrowLeft" size={15}/>Back to sign in</button>
    <span className="am-stat-icon" style={{ margin: '10px 0 16px' }}><Icon name="key" size={22}/></span>
    <h2>Reset your password</h2>
    <p>{step === 'email' ? "Enter your registered email and we'll send you a 6-digit code." : step === 'code' ? `If an account exists for ${email}, a code is on its way. Enter it below.` : 'Choose a new password you have not used before.'}</p>
    <div className="am-row" style={{ gap: 6, margin: '18px 0 4px' }}>{steps.map(([key, label], i) => <span key={key} className={`am-badge ${i < index ? 'green' : i === index ? 'teal' : ''}`}>{i < index ? <Icon name="check" size={12}/> : `${i + 1}.`} {label}</span>)}</div>
    {step === 'email' && <form className="am-form" style={{ marginTop: 18 }} onSubmit={requestCode}>
      <label className="am-field" htmlFor="resetEmail"><span>Email address</span><input className="am-input" id="resetEmail" type="email" autoComplete="username" required value={email} disabled={busy} placeholder="you@hospital.co.ke" onChange={e => setEmail(e.target.value)} autoFocus/></label>
      <BotChallenge action="doctor_password_reset" reset={challengeReset} onToken={setChallengeToken}/>
      <button className="am-btn primary lg block" disabled={busy || challengeToken === null || !email.trim()}>{busy ? 'Sending…' : 'Send reset code'}<Icon name="arrowRight" size={17}/></button>
    </form>}
    {step === 'code' && <form className="am-form" style={{ marginTop: 18 }} onSubmit={e => { e.preventDefault(); const code = String(new FormData(e.currentTarget).get('otp_code') ?? ''); void run(async () => { await keepSessionKey(await newSessionKey()); await request('/api/auth/reset-verify', { method: 'POST', body: JSON.stringify({ email, otp_code: code }) }); setStep('password'); }); }}>
      <StillWorks key={reopened} until={reopened}/>
      {developmentCode && <div className="am-callout amber" role="status"><Icon name="info"/><span>Development code: <strong>{developmentCode}</strong></span></div>}
      <label className="am-field" htmlFor="resetCode"><span>Verification code</span><input className="am-input" id="resetCode" name="otp_code" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]{6}" maxLength={6} required autoFocus style={{ fontSize: 22, letterSpacing: '0.4em', textAlign: 'center' }}/></label>
      <button className="am-btn primary lg block" disabled={busy}>{busy ? 'Checking…' : 'Verify code'}</button>
      <button type="button" className="am-btn ghost block" disabled={busy} onClick={() => { forgetWaiting(); setStep('email'); setDevelopmentCode(null); }}>Use a different email or resend</button>
    </form>}
    {step === 'password' && <form className="am-form" style={{ marginTop: 18 }} onSubmit={e => { e.preventDefault(); if (password !== confirm) { setError('The passwords do not match.'); return; } void run(async () => { await request('/api/auth/reset-complete', { method: 'POST', body: JSON.stringify({ new_password: password }) }); setStep('done'); }); }}>
      <label className="am-field" htmlFor="resetPassword"><span>New password</span><input className="am-input" id="resetPassword" type="password" autoComplete="new-password" required minLength={8} maxLength={128} value={password} disabled={busy} onChange={e => setPassword(e.target.value)} autoFocus/><small>{PASSWORD_RULE}</small></label>
      <label className="am-field" htmlFor="resetConfirm"><span>Confirm new password</span><input className="am-input" id="resetConfirm" type="password" autoComplete="new-password" required value={confirm} disabled={busy} onChange={e => setConfirm(e.target.value)}/></label>
      <button className="am-btn primary lg block" disabled={busy || !password || !confirm}><Icon name="key" size={17}/>{busy ? 'Updating…' : 'Set new password'}</button>
    </form>}
    <div style={{ marginTop: 14 }}><Problem key={waiting} error={error} until={waiting}/></div>
  </>;
}
