// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { handlePhoto } from '../../../lib/server';
export const dynamic = 'force-dynamic';
export async function GET() { return handlePhoto(); }
