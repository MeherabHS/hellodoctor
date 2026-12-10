// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { useEffect } from 'react';
import { diagnostic } from '../lib/client';
import { ErrorScreen } from '../components/ErrorScreen';

/** Route-level 5xx screen. The error is reported through the sanitised diagnostics
 * channel only (category and digest), never rendered. */
export default function RouteError({ error, reset }: { error: Error & { digest?: string }; reset: () => void }) {
  useEffect(() => { diagnostic('render-error', error); }, [error]);
  return <ErrorScreen code="" icon="alert" title="Network error"
    message="We could not load this screen. Nothing you entered has been shared. Please check your connection and try again."
    actions={<><button className="am-btn primary lg" onClick={reset}>Try again</button><a className="am-btn ghost lg" href="/">Go to dashboard</a></>}/>;
}
