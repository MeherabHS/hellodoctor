// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { NextRequest } from 'next/server';
import { handlePhoto } from '../../../lib/server';
export const dynamic = 'force-dynamic';
export async function GET(req: NextRequest) { return handlePhoto(req); }
