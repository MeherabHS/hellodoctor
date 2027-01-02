// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { tr } from '@/lib/i18n';
// Mirrors apps/doctor-web/src/components/DoctorApplication.tsx's `Boundary`
// class + its window-level error/unhandledrejection hooks — the one
// client-crash-reporting pattern already established in this codebase,
// applied here since admin-web was the one app missing it.
import React, { useEffect } from 'react';
import { diagnostic } from '@/lib/diagnostics';

class Boundary extends React.Component<{ children: React.ReactNode }, { failed: boolean }> {
  state = { failed: false };
  static getDerivedStateFromError() { return { failed: true }; }
  componentDidCatch(error: Error) { diagnostic('render-error', error); }
  render() {
    if (!this.state.failed) return this.props.children;
    return (
      <main style={{ minHeight: '100vh', display: 'flex', alignItems: 'center', justifyContent: 'center', background: 'var(--afya-bg)' }}>
        <div style={{ textAlign: 'center', padding: '32px', background: 'var(--afya-card)', border: '1px solid var(--afya-line)', borderRadius: '12px', maxWidth: '360px' }}>
          <p style={{ color: 'var(--afya-ink-2)', fontSize: '14px', marginBottom: '16px' }}>{tr('ui.thisScreenCouldNotBeRendered')}</p>
          <button onClick={() => location.reload()} style={{ padding: '8px 20px', fontSize: '12px', background: 'var(--afya-green)', color: '#fff', borderRadius: '8px', border: 'none', cursor: 'pointer' }}>
            {tr('ui.reload')}
          </button>
        </div>
      </main>
    );
  }
}

export function ErrorBoundary({ children }: { children: React.ReactNode }) {
  useEffect(() => {
    const browserError = (event: ErrorEvent) => diagnostic('browser-error', event.error);
    const rejection = (event: PromiseRejectionEvent) => diagnostic('promise-rejection', event.reason);
    window.addEventListener('error', browserError);
    window.addEventListener('unhandledrejection', rejection);
    return () => {
      window.removeEventListener('error', browserError);
      window.removeEventListener('unhandledrejection', rejection);
    };
  }, []);
  return <Boundary>{children}</Boundary>;
}
