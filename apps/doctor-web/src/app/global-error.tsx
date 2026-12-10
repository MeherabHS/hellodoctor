// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import './fonts.css';
import './web.css';
import { ErrorScreen } from '../components/ErrorScreen';

/** Last-resort 5xx screen when the root layout itself fails. Renders its own document. */
export default function GlobalError({ reset }: { error: Error & { digest?: string }; reset: () => void }) {
  return <html lang="en"><body>
    <ErrorScreen code="" icon="alert" title="Network error"
      message="We could not reach the portal. Please check your connection and try again. If this continues, contact AfyaMkononi support."
      actions={<button className="am-btn primary lg" onClick={reset}>Try again</button>}/>
  </body></html>;
}
