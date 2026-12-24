// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

/// Lists simply stop at their ends. Android's stretch there redraws the whole
/// page through a special effect: measured on 2026-12-24, it doubled the time
/// to paint every frame and froze the first one for over half a second. Pull
/// to refresh is separate and stays.
class CalmScrollBehavior extends MaterialScrollBehavior {
  const CalmScrollBehavior();

  @override
  Widget buildOverscrollIndicator(
          BuildContext context, Widget child, ScrollableDetails details) =>
      child;
}
