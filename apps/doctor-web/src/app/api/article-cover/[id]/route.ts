// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { NextRequest } from 'next/server';
import { handleArticleCover } from '../../../../lib/server';
export const dynamic = 'force-dynamic';
export async function GET(req: NextRequest, { params }: { params: Promise<{ id: string }> }) { return handleArticleCover(req, (await params).id); }
