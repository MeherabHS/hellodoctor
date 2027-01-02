// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';

import { tr, LanguageSwitch, useT, type MessageKey } from '@/lib/i18n';
import { authPost } from '@/lib/authPost';
import { keepSessionKey, newSessionKey, sessionProof, signedFetch } from '@/lib/session-key';
import React, { useEffect, useRef, useState } from 'react';
import { BotChallenge } from '@/components/BotChallenge';

// Public page for accepting an Admin invitation. The token arrives in the
// emailed link (?token=…). It is read once, removed from the address bar and
// history straight away and sent once, in a POST body, to this origin, which
// keeps it in a sealed cookie for this browser's key (waiting-code.ts), so a
// refresh does not lose the page. React escapes every rendered value.
const TOKEN_PATTERN = /^[0-9a-f]{64}$/i;
const RULES: [MessageKey, (p: string) => boolean][] = [
  ['extra.pwLength', (p) => p.length >= 8],
  ['extra.pwUpper', (p) => /[A-Z]/.test(p)],
  ['extra.pwLower', (p) => /[a-z]/.test(p)],
  ['extra.pwDigit', (p) => /[0-9]/.test(p)],
  ['extra.pwSpecial', (p) => /[^A-Za-z0-9]/.test(p)],
];

type Stage = 'checking' | 'invalid' | 'reopen' | 'used' | 'unreachable' | 'form' | 'done';

const post = (path: string, body: Record<string, unknown>) =>
  authPost(path, body, (address, init) => signedFetch(String(address), init));
/** A key for this browser; the one of an Admin who is signed in here stays. */
async function haveBrowserKey() {
  if (!await sessionProof('POST', '/api/invite/lookup')) await keepSessionKey(await newSessionKey());
}

export default function AcceptInvitationPage() {
  useT(); // re-render this screen when the language changes
  const [stage, setStage] = useState<Stage>('checking');
  const [email, setEmail] = useState('');
  const [phone, setPhone] = useState('');
  const [password, setPassword] = useState('');
  const [confirm, setConfirm] = useState('');
  const [error, setError] = useState('');
  const [submitting, setSubmitting] = useState(false);
  const [challengeToken, setChallengeToken] = useState<string | null>(null);
  const [challengeReset, setChallengeReset] = useState(0);
  const [attempt, setAttempt] = useState(0);
  // Read the token exactly once: the effect below can run twice (React
  // StrictMode), and the address bar is already cleaned on the second run.
  const tokenRef = useRef<string | null>(null);
  const keyRef = useRef<Promise<void> | null>(null);

  useEffect(() => {
    if (tokenRef.current === null) {
      tokenRef.current = new URLSearchParams(window.location.search).get('token') ?? '';
      // Drop the secret from the address bar and history immediately.
      window.history.replaceState(null, '', '/invite');
    }
    const raw = tokenRef.current;
    let active = true;
    (async () => {
      if (raw && !TOKEN_PATTERN.test(raw)) { if (active) setStage('invalid'); return; }
      await (keyRef.current ??= haveBrowserKey());
      const result = await post('/api/invite/lookup', { token: raw });
      if (!active) return;
      if (result.ok && typeof result.data?.email === 'string') { setEmail(result.data.email); setStage('form'); }
      // No answer is not an invalid invitation: offer a retry with the same link.
      else if (result.unreachable) { setError(result.error); setStage('unreachable'); }
      else if (result.status === 404) setStage('reopen');
      else if (result.status === 409) setStage('used');
      else { setError(result.error); setStage('invalid'); }
    })();
    return () => { active = false; };
  }, [attempt]);

  const rulesMet = RULES.every(([, test]) => test(password));
  const canSubmit = !submitting && challengeToken !== null && rulesMet && password === confirm && phone.trim().length >= 9;

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    if (!canSubmit) return;
    setSubmitting(true); setError('');
    const result = await post('/api/invite/accept', { phone_number: phone.trim(), password, turnstile_token: challengeToken });
    setChallengeToken(null); setChallengeReset((v) => v + 1);
    if (result.ok) { setPassword(''); setConfirm(''); setStage('done'); }
    else setError(result.error);
    setSubmitting(false);
  }

  return (
    <div className="afya-login">
      <section className="afya-login-brand" aria-hidden="true">
        <div className="afya-login-brand-top">
          {/* eslint-disable-next-line @next/next/no-img-element -- static same-origin asset */}
          <img src="/brand/afya_logo_white.png" alt="" />
          <div><div className="afya-login-brand-name">AfyaMkononi</div><div className="afya-login-brand-sub">{tr('ui.healthForYou')}</div></div>
        </div>
        <div><h2>{tr('ui.joinTheAdminTeam')}</h2><p>{tr('ui.setUpYourAccountToManage')}</p></div>
        <p className="afya-login-brand-foot">{tr('ui.kenyaDeploymentEnglishAndKiswahili')}</p>
      </section>
      <main className="afya-login-main">
        <LanguageSwitch className="afya-login-lang" />
        <div className="afya-login-card">
          {stage === 'checking' && <div className="afya-login-head"><h1>{tr('ui.checkingYourInvitation')}</h1><p>{tr('ui.oneMoment')}</p></div>}
          {stage === 'unreachable' && (
            <div className="afya-login-head">
              <h1>{tr('ui.checkingYourInvitation')}</h1>
              <p role="alert">{error}</p>
              <button type="button" className="afya-btn-secondary" onClick={() => { setError(''); setStage('checking'); setAttempt((a) => a + 1); }}>{tr('ui.retry')}</button>
            </div>
          )}
          {stage === 'invalid' && (
            <div className="afya-login-head">
              <h1>{tr('ui.invitationNotValid')}</h1>
              <p>{error || tr('ui2.thisInvitationLinkIsInvalidOr')}{tr('mix.askNewInvitation')}</p>
              <a className="afya-btn-secondary" href="/login" style={{ textDecoration: 'none' }}>{tr('ui.goToSignIn')}</a>
            </div>
          )}
          {stage === 'reopen' && (
            <div className="afya-login-head">
              <h1>{tr('ui.openYourInvitationAgain')}</h1>
              <p>{tr('ui.openTheLinkInYourInvitation')}</p>
            </div>
          )}
          {stage === 'used' && (
            <div className="afya-login-head">
              <h1>{tr('ui.yourAdminAccountIsReady')}</h1>
              <p>{tr('ui.thisInvitationWasAlreadyUsed')}</p>
              <a className="afya-btn-primary afya-login-submit" href="/login" style={{ textDecoration: 'none' }}>{tr('ui.goToSignIn')}</a>
            </div>
          )}
          {stage === 'done' && (
            <div className="afya-login-head">
              <h1>{tr('ui.yourAdminAccountIsReady')}</h1>
              <p>{tr('ui.signInWith')} <strong>{email}</strong> {tr('ui.andYourNewPasswordWeWill')}</p>
              <a className="afya-btn-primary afya-login-submit" href="/login" style={{ textDecoration: 'none' }}>{tr('ui.goToSignIn')}</a>
            </div>
          )}
          {stage === 'form' && (
            <>
              <div className="afya-login-head">
                <h1>{tr('ui.acceptYourInvitation')}</h1>
                <p>{tr('ui.youWereInvitedAsAnAdmin')} <strong>{email}</strong>{tr('ui.setYourPhoneNumberAndPassword')}</p>
              </div>
              <form onSubmit={submit} className="afya-login-form">
                {error && <div className="afya-login-error" role="alert">{error}</div>}
                <label htmlFor="inv-phone">{tr('ui.phoneNumberKenya')}</label>
                <input id="inv-phone" type="tel" inputMode="tel" autoComplete="tel" required maxLength={20} placeholder="0712 345 678" value={phone} onChange={(e) => setPhone(e.target.value)} />
                <label htmlFor="inv-password">{tr('ui.password')}</label>
                <input id="inv-password" type="password" autoComplete="new-password" required maxLength={128} value={password} onChange={(e) => setPassword(e.target.value)} />
                <ul className="afya-check-list" style={{ margin: '4px 0 2px', gap: 4, fontSize: 12.5 }} aria-label={tr('ui.passwordRequirements')}>
                  {RULES.map(([label, test]) => <li key={label} style={{ color: test(password) ? 'var(--afya-success-fg)' : 'var(--afya-muted)' }}>{tr(label)}</li>)}
                </ul>
                <label htmlFor="inv-confirm">{tr('ui.confirmPassword')}</label>
                <input id="inv-confirm" type="password" autoComplete="new-password" required maxLength={128} value={confirm} onChange={(e) => setConfirm(e.target.value)} />
                {confirm && password !== confirm && <span className="afya-stat-note" role="alert">{tr('ui.passwordsDoNotMatch')}</span>}
                <BotChallenge action="admin_invite" reset={challengeReset} onToken={setChallengeToken} />
                <button type="submit" className="afya-btn-primary afya-login-submit" disabled={!canSubmit}>{submitting ? tr('ui2.creatingAccount') : tr('ui2.createAdminAccount')}</button>
              </form>
            </>
          )}
          <p className="afya-login-note">{tr('ui.invitationsAreSingleUseAndExpire')}</p>
        </div>
      </main>
    </div>
  );
}
