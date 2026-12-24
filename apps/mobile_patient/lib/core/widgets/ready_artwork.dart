// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Unpacks the app's own pictures in [folders] one after the other, once the
/// first screen is showing, so a page has its artwork in its first frame.
/// Unpacked on opening, a picture came in a moment after its page.
///
/// They stay in Flutter's picture memory (100 MB; the app's artwork takes a
/// third of that) for as long as the app runs. [dark] picks the dark versions
/// where there are two.
Future<void> readyArtwork(BuildContext context,
    {required List<String> folders, required bool dark}) async {
  try {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final all = manifest.listAssets().toSet();
    for (final asset in all) {
      if (!asset.endsWith('.webp') || !folders.any(asset.startsWith)) continue;
      final isDark = asset.endsWith('_dark.webp');
      final other = isDark
          ? asset.replaceFirst('_dark.webp', '.webp')
          : asset.replaceFirst('.webp', '_dark.webp');
      if (isDark != dark && all.contains(other)) continue;
      if (!context.mounted) return;
      await precacheImage(AssetImage(asset), context, onError: (_, __) {});
    }
  } catch (_) {/* a page unpacks its own pictures then */}
}
